#Requires -Version 5.1
<#
  Кокпиты SIMRACE: состояние всех компьютеров клуба и обновление лаунчера по локальной сети.
  Запускается на администраторском компьютере SIMRACE-14. Права администратора не нужны.
  Обновление ставит только официальную версию с GitHub и начинается, когда на кокпите закончился сеанс.
#>
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

$script:Port = 47615
# Настройки клуба из apps.json: управляющий компьютер, число кокпитов, ряды
$script:Club = $null
try { $script:Club = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'apps.json') -Raw -Encoding UTF8 | ConvertFrom-Json).club } catch { }
$script:AdminComputer = $(if ($script:Club -and $script:Club.adminComputer) { [string]$script:Club.adminComputer } else { 'SIMRACE-14' })
$script:Names = @(1..$(if ($script:Club -and $script:Club.computers) { [int]$script:Club.computers } else { 14 }) | ForEach-Object { "SIMRACE-$_" })
$script:VersionUrl = 'https://raw.githubusercontent.com/velizhaninv/simrace_launcher/main/version.txt'

# Опрос в фоне: имена ПК, затем резервные адреса; каждый этап подключений ждёт до 2,5 секунды
$script:AddressFile = $(if (Test-Path 'Z:\') { 'Z:\SIMRACE\fleet-addresses.json' } else { Join-Path $env:ProgramData 'SIMRACE\fleet-addresses.json' })
$script:NetworkProfileFile = Join-Path $PSScriptRoot 'cockpit-networks.json'
$script:NetworkClubCount = $(if ($script:Club.computers) { [int]$script:Club.computers } else { 14 })
$script:QueryScript = {
    param($Names, $Port, $Line, $VersionUrl, $Lines, $AddressFile, $ProfileFile, $AdminComputer, $ClubCount)
    $encoding = New-Object System.Text.UTF8Encoding($false)
    # Each batch has only one connection per cockpit. Send all requests before reading replies:
    # the agent processes connections serially and must never wait for an unused parallel socket.
    function Invoke-TargetBatch($Targets, [bool]$Probe) {
        $items = @(foreach ($target in $Targets) {
            $client = New-Object System.Net.Sockets.TcpClient
            $task = $null; $failure = ''
            try { $task = $client.ConnectAsync([string]$target.Host, $Port) }
            catch { $failure = $_.Exception.GetBaseException().Message }
            [pscustomobject]@{ Target = $target; Client = $client; Task = $task; Reader = $null; Writer = $null; Failure = $failure }
        })
        $result = @{}
        $deadline = (Get-Date).AddMilliseconds(2500)
        try {
            foreach ($item in $items) {
                try {
                    if (-not $item.Task) { throw $item.Failure }
                    $left = [int][Math]::Max(0, ($deadline - (Get-Date)).TotalMilliseconds)
                    if (-not $item.Task.Wait($left)) { throw 'TCP-порт службы не ответил за 2,5 секунды.' }
                    $stream = $item.Client.GetStream()
                    $stream.ReadTimeout = 4000; $stream.WriteTimeout = 3000
                    $item.Writer = [IO.StreamWriter]::new($stream, $encoding, 4096, $true)
                    $item.Writer.AutoFlush = $true
                    $item.Writer.WriteLine([string]$item.Target.Line)
                    $item.Reader = [IO.StreamReader]::new($stream, $encoding, $false, 4096, $true)
                }
                catch {
                    $cause = $_.Exception.GetBaseException()
                    $item.Failure = $(if ($cause -is [Net.Sockets.SocketException] -and $cause.SocketErrorCode -in 'HostNotFound','NoData','TryAgain') { 'Windows не определила адрес по имени ПК.' } else { $cause.Message })
                    $item.Client.Close()
                }
            }
            foreach ($item in $items) {
                try {
                    if ($item.Failure) { throw $item.Failure }
                    $answer = $item.Reader.ReadLine()
                    if (-not $answer) { throw 'Служба закрыла соединение без ответа.' }
                    $data = $answer | ConvertFrom-Json -ErrorAction Stop
                    if ($Probe -and (-not $data.ok -or [string]$data.computer -ine [string]$item.Target.Name)) {
                        throw 'Адрес отвечает другим именем ПК или некорректным статусом. Команда не отправлена.'
                    }
                    $result[$item.Target.Name] = @{ Reply = $answer; Address = $item.Client.Client.RemoteEndPoint.Address; Verified = $Probe }
                }
                catch {
                    $result[$item.Target.Name] = @{ Reply = (@{ ok = $false; error = $_.Exception.GetBaseException().Message } | ConvertTo-Json -Compress); Verified = $false }
                }
            }
        }
        finally {
            foreach ($item in $items) {
                if ($item.Reader) { $item.Reader.Dispose() }
                if ($item.Writer) { try { $item.Writer.Dispose() } catch { } }
                $item.Client.Close()
            }
        }
        return $result
    }
    $addresses = @{}
    if ($ProfileFile) { try {
        $profiles = (Get-Content $ProfileFile -Raw -Encoding UTF8 | ConvertFrom-Json).profiles
        $profile = @($profiles | Where-Object { $_.adminComputer -eq $AdminComputer -and $_.computers -eq $ClubCount }) | Select-Object -First 1
        foreach ($p in $profile.addresses.PSObject.Properties) {
            $ip = $null
            if ([Net.IPAddress]::TryParse([string]$p.Value,[ref]$ip) -and $ip.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetwork) { $addresses[$p.Name] = $ip.ToString() }
        }
    } catch { } }
    if ($AddressFile) { try {
        $json = Get-Content $AddressFile -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $json.PSObject.Properties) {
            $ip = $null
            if ([Net.IPAddress]::TryParse([string]$p.Value,[ref]$ip) -and $ip.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetwork) { $addresses[$p.Name] = $ip.ToString() }
        }
    } catch { } }
    # Keep computer names as the primary route; use configured addresses only after a failed probe.
    $primary = @(foreach ($name in $Names) {
        @{ Name = $name; Host = $(if ($name -ieq $env:COMPUTERNAME) { '127.0.0.1' } else { $name }); Line = '{"action":"status"}' }
    })
    $probes = Invoke-TargetBatch $primary $true
    $fallback = @(foreach ($name in $Names) {
        if (-not $probes[$name].Verified -and $addresses[$name]) {
            @{ Name = $name; Host = $addresses[$name]; Line = '{"action":"status"}' }
        }
    })
    if ($fallback.Count) {
        $retry = Invoke-TargetBatch $fallback $true
        foreach ($name in $retry.Keys) { $probes[$name] = $retry[$name] }
    }
    $results = @{}; $commands = @()
    foreach ($name in $Names) {
        $results[$name] = $probes[$name].Reply
        if (-not $probes[$name].Verified) { continue }
        try {
            $command = $(if ($Lines -and $Lines.ContainsKey($name)) { [string]$Lines[$name] } else { [string]$Line })
            if (($command | ConvertFrom-Json -ErrorAction Stop).action -ne 'status') {
                $commands += @{ Name = $name; Host = $probes[$name].Address.ToString(); Line = $command }
            }
        }
        catch { $results[$name] = (@{ ok = $false; error = 'Некорректная команда.' } | ConvertTo-Json -Compress) }
    }
    if ($commands.Count) {
        # A command is sent once to the verified address. Never retry it via another route on lost acknowledgement.
        $sent = Invoke-TargetBatch $commands $false
        foreach ($name in $sent.Keys) { $results[$name] = $sent[$name].Reply }
    }
    $latest = ''
    if ($VersionUrl) {
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            $latest = ([string](Invoke-WebRequest -Uri "$VersionUrl`?t=$([DateTime]::UtcNow.Ticks)" -UseBasicParsing -TimeoutSec 6).Content).Trim()
        } catch { }
    }
    @{ Results = $results; Latest = $latest }
}

[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Кокпиты SIMRACE" Width="1480" Height="880" MinWidth="1240" MinHeight="600" WindowStartupLocation="CenterScreen"
        Background="#0E0F11" Foreground="White" FontFamily="Segoe UI" FontSize="16">
  <Window.Resources>
    <!-- Команды внизу: одинаковые по размеру -->
    <Style x:Key="Btn" TargetType="Button">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="FontSize" Value="15"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Margin" Value="0,0,10,0"/>
      <Setter Property="Height" Value="46"/>
      <Setter Property="ContentTemplate">
        <Setter.Value>
          <DataTemplate><TextBlock Text="{Binding}" TextAlignment="Center" TextWrapping="Wrap"/></DataTemplate>
        </Setter.Value>
      </Setter>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Box" Background="#1C1E21" BorderBrush="#2E3135" BorderThickness="1" CornerRadius="10" Padding="14,0">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="#E2450F"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Primary" TargetType="Button" BasedOn="{StaticResource Btn}">
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Box" Background="#D23F0D" CornerRadius="10" Padding="14,0">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="Background" Value="#E8501B"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <!-- Разблокировка снимает защиту: текст красноватый, чтобы не нажать по ошибке -->
    <Style x:Key="Danger" TargetType="Button" BasedOn="{StaticResource Btn}">
      <Setter Property="Foreground" Value="#FF6A55"/>
    </Style>
    <!-- Выбор над списком: лёгкие текстовые кнопки -->
    <Style x:Key="Link" TargetType="Button">
      <Setter Property="Foreground" Value="#C9CCD0"/>
      <Setter Property="FontSize" Value="15"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Margin" Value="0,0,4,0"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Box" Background="Transparent" CornerRadius="8" Padding="12,6">
              <ContentPresenter VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="Background" Value="#1C1E21"/><Setter Property="Foreground" Value="White"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <DockPanel Margin="28,16,28,18">
    <!-- Над списком: выбор кокпитов и обновление списка -->
    <DockPanel DockPanel.Dock="Top" Margin="0,0,0,10">
      <Button x:Name="BtnRefresh" DockPanel.Dock="Right" Content="↻  Обновить список" Style="{StaticResource Link}" Margin="0"/>
      <Button x:Name="BtnStats" DockPanel.Dock="Right" Content="Статистика сеансов" Style="{StaticResource Link}" Margin="0,0,6,0"/>
      <TextBlock x:Name="TxtLatest" DockPanel.Dock="Right" FontSize="14" Foreground="#7C8085" VerticalAlignment="Center" Margin="0,0,14,0"/>
      <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
        <TextBlock Text="Выбрать:" Foreground="#7C8085" FontSize="15" VerticalAlignment="Center" Margin="2,0,6,0"/>
        <Button x:Name="BtnSelectAll" Content="все на связи" Style="{StaticResource Link}"/>
        <Button x:Name="BtnSelectOffline" Content="все выключенные" Style="{StaticResource Link}" ToolTip="Выбрать кокпиты, которые не отвечают по сети"/>
        <Button x:Name="BtnSelectOld" Content="устаревшие" Style="{StaticResource Link}"/>
        <Button x:Name="BtnSelectNone" Content="снять выбор" Style="{StaticResource Link}"/>
      </StackPanel>
    </DockPanel>
    <!-- Внизу: статус и команды для отмеченных кокпитов, все кнопки одного размера -->
    <StackPanel DockPanel.Dock="Bottom" Margin="0,14,0,0">
      <TextBlock x:Name="TxtStatus" Foreground="#A2A6AB" TextWrapping="Wrap" Margin="2,0,0,12"/>
      <UniformGrid Rows="1" Margin="0,0,-10,0">
        <Button x:Name="BtnUpdate" Content="Обновить лаунчер" Style="{StaticResource Primary}"/>
        <Button x:Name="BtnUpdateGames" Content="Обновить игры Steam" Style="{StaticResource Btn}" ToolTip="Обновить игры Steam на свободных выбранных кокпитах"/>
        <Button x:Name="BtnMinimizeLaunchers" Content="Свернуть лаунчер" Style="{StaticResource Btn}" ToolTip="Свернуть окно лаунчера на отмеченных кокпитах"/>
        <Button x:Name="BtnEndSessions" Content="Завершить сеанс" Style="{StaticResource Danger}" ToolTip="Закрыть игру и завершить сеанс на отмеченных кокпитах"/>
        <Button x:Name="BtnStartSessions" Content="Начать сеанс" Style="{StaticResource Btn}" ToolTip="Начать сеанс на выбранных свободных кокпитах"/>
        <Button x:Name="BtnLock" Content="Заблокировать" Style="{StaticResource Btn}"/>
        <Button x:Name="BtnUnlock" Content="Разблокировать" Style="{StaticResource Danger}"/>
        <Button x:Name="BtnReboot" Content="Перезагрузить" Style="{StaticResource Btn}"/>
        <Button x:Name="BtnWake" Content="Включить" Style="{StaticResource Btn}" ToolTip="Включить выключенные кокпиты по сети (Wake-on-LAN)"/>
        <Button x:Name="BtnShutdown" Content="Выключить" Style="{StaticResource Btn}"/>
      </UniformGrid>
    </StackPanel>
    <Border Background="#141518" BorderBrush="#2A2D31" BorderThickness="1" CornerRadius="14" Padding="10,6">
      <DockPanel>
        <!-- Заголовки столбцов не прокручиваются вместе со списком -->
        <ContentControl x:Name="HeaderHost" DockPanel.Dock="Top"/>
        <ScrollViewer x:Name="RowsScroll" VerticalScrollBarVisibility="Auto">
          <StackPanel x:Name="Rows"/>
        </ScrollViewer>
      </DockPanel>
    </Border>
  </DockPanel>
</Window>
'@
$Window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
foreach ($name in 'TxtLatest', 'TxtStatus', 'BtnUpdate', 'BtnUpdateGames', 'BtnMinimizeLaunchers', 'BtnEndSessions', 'BtnStartSessions', 'BtnLock', 'BtnUnlock', 'BtnReboot', 'BtnShutdown', 'BtnWake', 'BtnStats', 'BtnSelectOld', 'BtnSelectOffline', 'BtnSelectAll', 'BtnSelectNone', 'BtnRefresh', 'Rows', 'HeaderHost', 'RowsScroll') {
    Set-Variable -Name $name -Value $Window.FindName($name) -Scope Script
}

# Галочка, кокпит, связь, версия, защита, overlay, файл подкачки, сеанс, сейчас, громкость
$script:Widths = @(40, 130, 150, 130, 110, 130, 140, 190, 0, 60)
# Значки состояния, сетка 22×22
$script:HealthIcons = @{
    internet = 'M11,3 A8,8 0 1 0 11.01,3 Z M3,11 H19 M11,3 C7.5,6.5 7.5,15.5 11,19 M11,3 C14.5,6.5 14.5,15.5 11,19'
    net = 'M3,5 H19 V15 H15 V18.5 H7 V15 H3 Z M7,8.5 V11 M10,8.5 V11 M12,8.5 V11 M15,8.5 V11'
    wifi = 'M2,8.5 C6.8,4 15.2,4 20,8.5 M5,11.6 C8.3,8.7 13.7,8.7 17,11.6 M8,14.7 C9.7,13.4 12.3,13.4 14,14.7 M10.3,18 A0.7,0.7 0 1 1 11.7,18 A0.7,0.7 0 1 1 10.3,18'
    base = 'M11,3 A8,8 0 1 0 11.01,3 Z M11,9 A2,2 0 1 0 11.01,9 Z M3.2,10 L9,11 M18.8,10 L13,11 M11,13 V19'
    vpn = 'M11,2.5 L18,5.5 V10.5 C18,14.8 15,18 11,19.5 C7,18 4,14.8 4,10.5 V5.5 Z'
}

function New-Brush([string]$Color) { return (New-Object System.Windows.Media.BrushConverter).ConvertFromString($Color) }

function New-Cell([System.Windows.Controls.Grid]$Grid, [int]$Column, [string]$Text, [string]$Color = '#FFFFFF', [bool]$Bold = $false) {
    $block = New-Object System.Windows.Controls.TextBlock
    $block.Text = $Text
    $block.Foreground = New-Brush $Color
    $block.VerticalAlignment = 'Center'
    $block.TextTrimming = 'CharacterEllipsis'
    $block.Margin = New-Object System.Windows.Thickness(6, 0, 6, 0)
    if ($Bold) { $block.FontWeight = [System.Windows.FontWeights]::SemiBold }
    [System.Windows.Controls.Grid]::SetColumn($block, $Column)
    [void]$Grid.Children.Add($block)
    return $block
}

function New-RowGrid {
    $grid = New-Object System.Windows.Controls.Grid
    foreach ($width in $script:Widths) {
        $column = New-Object System.Windows.Controls.ColumnDefinition
        $column.Width = $(if ($width -gt 0) { New-Object System.Windows.GridLength($width) } else { New-Object System.Windows.GridLength(1, 'Star') })
        [void]$grid.ColumnDefinitions.Add($column)
    }
    return $grid
}

# Заголовок таблицы
$header = New-RowGrid
$header.Margin = New-Object System.Windows.Thickness(0, 6, 0, 8)
$column = 1
foreach ($title in 'КОКПИТ', 'СОСТОЯНИЕ', 'ВЕРСИЯ', 'ЗАЩИТА', 'OVERLAY', 'ФАЙЛ ПОДКАЧКИ', 'СЕАНС', 'СЕЙЧАС', 'ЗВУК') {
    $cell = New-Cell $header $column $title '#7C8085' $true
    $cell.FontSize = 12
    $column++
}
$HeaderHost.Content = $header
# Когда у списка появляется полоса прокрутки, сдвигаем заголовки на её ширину, чтобы столбцы совпадали
$RowsScroll.Add_ScrollChanged({
    $right = $(if ($RowsScroll.ComputedVerticalScrollBarVisibility -eq 'Visible') { [System.Windows.SystemParameters]::VerticalScrollBarWidth } else { 0 })
    $header.Margin = New-Object System.Windows.Thickness(0, 6, $right, 8)
})

# Строки создаются один раз, чтобы выбор не сбрасывался при обновлении списка
$script:RowMap = @{}
# Кокпиты стоят в два ряда: 1–8 и 9–14. Перед каждым рядом небольшая подпись и отступ.
$script:RowGroups = @{}
foreach ($group in @($script:Club.groups | Where-Object { $_ })) { $script:RowGroups["SIMRACE-$([int]$group.from)"] = [string]$group.title }
foreach ($name in $script:Names) {
    if ($script:RowGroups.ContainsKey($name)) {
        $group = New-Object System.Windows.Controls.TextBlock
        $group.Text = $script:RowGroups[$name]
        $group.FontSize = 12
        $group.FontWeight = [System.Windows.FontWeights]::SemiBold
        $group.Foreground = New-Brush '#E2450F'
        $group.Margin = New-Object System.Windows.Thickness(8, $(if ($name -eq $script:Names[0]) { 2 } else { 16 }), 0, 4)
        [void]$Rows.Children.Add($group)
    }
    $border = New-Object System.Windows.Controls.Border
    $border.BorderBrush = New-Brush '#22FFFFFF'
    $border.BorderThickness = New-Object System.Windows.Thickness(0, 1, 0, 0)
    $border.Padding = New-Object System.Windows.Thickness(0, 7, 0, 7)
    $grid = New-RowGrid
    $check = New-Object System.Windows.Controls.CheckBox
    $check.VerticalAlignment = 'Center'
    $check.HorizontalAlignment = 'Center'
    $check.LayoutTransform = New-Object System.Windows.Media.ScaleTransform(1.3, 1.3)
    [void]$grid.Children.Add($check)
    $row = [pscustomobject]@{
        Name = $name; Check = $check; Online = $false; Version = ''; Busy = $false; State = ''; Pending = ''; BusyText = ''
        Link = (New-Cell $grid 2 '...' '#A2A6AB')
        Health = $null
        Ver = (New-Cell $grid 3 '')
        Uwf = (New-Cell $grid 4 '')
        Over = (New-Cell $grid 5 '')
        Page = (New-Cell $grid 6 '')
        Session = (New-Cell $grid 7 '')
        Now = (New-Cell $grid 8 '')
        Volumes = $null
    }
    # Кнопка громкости: открывает ползунки для этого кокпита
    $volumeButton = New-Object System.Windows.Controls.Button
    $volumeButton.Style = $Window.FindResource('Link')
    $volumeButton.HorizontalAlignment = 'Center'
    $volumeButton.ToolTip = "Громкость на $name"
    $volumeButton.Content = [System.Windows.Markup.XamlReader]::Parse('<Canvas xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Width="22" Height="22"><Path Data="M3,9 H7 L12,5 V17 L7,13 H3 Z" Fill="#C9CCD0"/><Path Data="M15,8 Q17.5,11 15,14 M17.5,5.5 Q21.5,11 17.5,16.5" Stroke="#C9CCD0" StrokeThickness="1.8" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/></Canvas>')
    $volumeButton.Tag = $name
    $volumeButton.IsEnabled = $false
    $volumeButton.Add_Click({
        param($sender)
        try { Show-VolumePopup $script:RowMap[[string]$sender.Tag] $sender }
        catch {
            $TxtStatus.Text = "Окно громкости не открылось: $($_.Exception.Message)"
            try { Add-Content -LiteralPath $script:FleetLog -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') Громкость: $($_ | Out-String)" -Encoding UTF8 } catch { }
        }
    })
    [System.Windows.Controls.Grid]::SetColumn($volumeButton, 9)
    [void]$grid.Children.Add($volumeButton)
    $row | Add-Member -NotePropertyName VolumeButton -NotePropertyValue $volumeButton
    # Значки состояния: интернет, кабель или Wi-Fi, база MOZA, VPN. Видны, когда кокпит на связи.
    $health = New-Object System.Windows.Controls.StackPanel
    $health.Orientation = 'Horizontal'
    $health.Margin = New-Object System.Windows.Thickness(6, 0, 0, 0)
    $health.VerticalAlignment = 'Center'
    $health.Visibility = 'Collapsed'
    $icons = @{}
    foreach ($key in 'internet', 'net', 'base', 'vpn') {
        $icon = New-Object System.Windows.Shapes.Path
        $icon.Width = 22
        $icon.Height = 22
        $icon.Stretch = 'None'
        $icon.StrokeThickness = 1.7
        $icon.StrokeStartLineCap = 'Round'
        $icon.StrokeEndLineCap = 'Round'
        $icon.StrokeLineJoin = 'Round'
        $icon.Margin = New-Object System.Windows.Thickness(0, 0, 8, 0)
        $icon.Data = [System.Windows.Media.Geometry]::Parse($script:HealthIcons[$key])
        $icon.Stroke = New-Brush '#5A5E63'
        $holder = New-Object System.Windows.Controls.Border
        $holder.Background = [System.Windows.Media.Brushes]::Transparent
        $holder.Child = $icon
        [void]$health.Children.Add($holder)
        $icons[$key] = $holder
    }
    [System.Windows.Controls.Grid]::SetColumn($health, 2)
    [void]$grid.Children.Add($health)
    $row.Health = @{ Panel = $health; Icons = $icons }
    # Имя кокпита краснеет, когда защита выключена: такой кокпит нужно заблокировать обратно
    $row | Add-Member -NotePropertyName NameCell -NotePropertyValue (New-Cell $grid 1 $name '#FFFFFF' $true)
    $border.Child = $grid
    [void]$Rows.Children.Add($border)
    $script:RowMap[$name] = $row
}

# Значки состояния: зелёный в порядке, красный проблема, серый выключено или неизвестно
function Show-Health($Row, $Data) {
    $session = $Data.session
    $Row.Link.Visibility = 'Collapsed'
    $Row.Health.Panel.Visibility = 'Visible'
    $green = '#37C552'; $red = '#E5301A'; $yellow = '#E9C62A'; $grey = '#5A5E63'
    $icons = $Row.Health.Icons
    function Set-HealthIcon($Holder, [string]$Color, [string]$Tip, [string]$Shape = '') {
        $Holder.Child.Stroke = New-Brush $Color
        if ($Shape) { $Holder.Child.Data = [System.Windows.Media.Geometry]::Parse($script:HealthIcons[$Shape]) }
        $Holder.ToolTip = $Tip
    }
    if (-not $session) {
        # Лаунчер не отвечает: служба на связи, но состояние неизвестно
        foreach ($key in $icons.Keys) { Set-HealthIcon $icons[$key] $grey 'Лаунчер не запущен: состояние неизвестно' }
        return
    }
    if ($null -eq $session.internet) { Set-HealthIcon $icons['internet'] $grey 'Интернет: ещё не проверен' }
    elseif ($session.internet) { Set-HealthIcon $icons['internet'] $green 'Интернет есть' }
    else { Set-HealthIcon $icons['internet'] $red 'Интернета нет' }
    switch ([string]$session.net) {
        'ethernet' { Set-HealthIcon $icons['net'] $green 'Подключено по кабелю' 'net' }
        'wifi' { Set-HealthIcon $icons['net'] $yellow 'Подключено по Wi-Fi: включение по сети не сработает' 'wifi' }
        'none' { Set-HealthIcon $icons['net'] $red 'Нет подключения к сети' 'net' }
        default { Set-HealthIcon $icons['net'] $grey 'Подключение: ещё не проверено' 'net' }
    }
    if ($null -eq $session.base) { Set-HealthIcon $icons['base'] $grey 'База MOZA: ещё не проверена' }
    elseif ($session.base) { Set-HealthIcon $icons['base'] $green 'База MOZA подключена' }
    else { Set-HealthIcon $icons['base'] $red 'База MOZA не найдена' }
    switch ([string]$session.vpn) {
        'on' { Set-HealthIcon $icons['vpn'] $green 'VPN включён' }
        'idle' { Set-HealthIcon $icons['vpn'] $yellow 'VPN запущен, но не подключён' }
        'off' { Set-HealthIcon $icons['vpn'] $grey 'VPN выключен' }
        default { Set-HealthIcon $icons['vpn'] $grey 'VPN: ещё не проверен' }
    }
}

# ---------- Включение по сети ----------

$script:MacFile = $(if (Test-Path -LiteralPath 'Z:\') { 'Z:\SIMRACE\fleet-macs.json' } else { Join-Path $env:ProgramData 'SIMRACE\fleet-macs.json' })
$script:Macs = @{}
try {
    if (Test-Path -LiteralPath $script:MacFile) {
        $saved = Get-Content -LiteralPath $script:MacFile -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($property in $saved.PSObject.Properties) { $script:Macs[$property.Name] = @($property.Value) }
    }
}
catch { }

function Save-Macs {
    try {
        $folder = Split-Path -Parent $script:MacFile
        if (-not (Test-Path -LiteralPath $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
        Set-Content -LiteralPath $script:MacFile -Value ($script:Macs | ConvertTo-Json -Compress) -Encoding UTF8
    }
    catch { }
}

# «Магический пакет»: 6 байт 0xFF и 16 раз MAC. Шлём на широковещательные адреса всех проводных и беспроводных сетей.
function Send-WakePacket([string]$Mac) {
    $bytes = [byte[]]@($Mac -split '[-:]' | ForEach-Object { [Convert]::ToByte($_, 16) })
    if ($bytes.Count -ne 6) { throw "Неверный MAC: $Mac" }
    $packet = [byte[]](@(0xFF) * 6 + (@($bytes) * 16))
    $targets = @('255.255.255.255')
    foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($nic.OperationalStatus -ne 'Up' -or $nic.NetworkInterfaceType -eq 'Loopback') { continue }
        foreach ($address in $nic.GetIPProperties().UnicastAddresses) {
            if ($address.Address.AddressFamily -ne 'InterNetwork' -or -not $address.IPv4Mask) { continue }
            $ip = $address.Address.GetAddressBytes()
            $mask = $address.IPv4Mask.GetAddressBytes()
            $broadcast = for ($i = 0; $i -lt 4; $i++) { $ip[$i] -bor ($mask[$i] -bxor 255) }
            $targets += ($broadcast -join '.')
        }
    }
    $client = New-Object System.Net.Sockets.UdpClient
    try {
        $client.EnableBroadcast = $true
        foreach ($target in @($targets | Sort-Object -Unique)) {
            foreach ($port in 9, 7) { [void]$client.Send($packet, $packet.Length, $target, $port) }
        }
    }
    finally { $client.Close() }
}

function Start-Wake {
    $selected = @($script:Names | Where-Object { $script:RowMap[$_].Check.IsChecked })
    if ($selected.Count -eq 0) {
        $TxtStatus.Text = 'Отметь выключенные кокпиты галочками.'
        return
    }
    $sent = @(); $online = @(); $unknown = @()
    foreach ($name in $selected) {
        if ($script:RowMap[$name].Online) { $online += $name; continue }
        $macs = @($script:Macs[$name] | Where-Object { $_ })
        if ($macs.Count -eq 0) { $unknown += $name; continue }
        try {
            foreach ($mac in $macs) { Send-WakePacket $mac }
            $sent += $name
        }
        catch { $unknown += "$name ($($_.Exception.Message))" }
    }
    $parts = @()
    if ($sent.Count -gt 0) { $parts += "Сигнал включения отправлен: $($sent -join ', '). Кокпиты появятся на связи через 1–2 минуты." }
    if ($online.Count -gt 0) { $parts += "Уже включены: $($online -join ', ')." }
    if ($unknown.Count -gt 0) { $parts += "Адрес сетевой карты неизвестен: $($unknown -join ', '). Включи их один раз вручную, при следующем опросе адрес запомнится." }
    $TxtStatus.Text = $parts -join ' '
    $script:StatusHold = (Get-Date).AddSeconds(30)
    foreach ($name in $sent) { $script:RowMap[$name].Check.IsChecked = $false }
}

function Show-Result($Row, $Answer, [string]$Latest) {
    $data = $null
    if ($Answer) { try { $data = $Answer | ConvertFrom-Json } catch { } }
    if (-not $data -or -not $data.ok) {
        $Row.Online = $false
        $Row.Health.Panel.Visibility = 'Collapsed'
        $Row.Link.Visibility = 'Visible'
        $Row.Link.Text = 'нет связи'
        $Row.Link.Foreground = New-Brush '#E5301A'
        foreach ($cell in $Row.Ver, $Row.Uwf, $Row.Over, $Row.Page, $Row.Session, $Row.Now) { $cell.Text = '' }
        $Row.VolumeButton.IsEnabled = $false
        $Row.Volumes = $null
        $Row.NameCell.Foreground = New-Brush '#FFFFFF'
        $Row.Now.Text = $(if ($data.error) { [string]$data.error } else { 'Нет ответа службы.' })
        $Row.Now.ToolTip = $Row.Now.Text
        $Row.Now.Foreground = New-Brush '#7C8085'
        return
    }
    $Row.Online = $true
    $Row.Version = [string]$data.version
    Show-Health $Row $data
    # MAC-адреса для включения по сети запоминаем: выключенный кокпит их уже не сообщит
    $macs = @($data.macs | Where-Object { $_ })
    if ($macs.Count -gt 0 -and (@($script:Macs[$Row.Name]) -join ',') -ne ($macs -join ',')) {
        $script:Macs[$Row.Name] = $macs
        Save-Macs
    }
    $Row.Ver.Text = $Row.Version
    $Row.Ver.Foreground = New-Brush $(if ($Latest -and $Row.Version -ne $Latest) { '#FFB020' } else { '#FFFFFF' })

    $now = $(if ($data.uwfNow) { 'включена' } else { 'выключена' })
    if ([bool]$data.uwfNow -ne [bool]$data.uwfNext) { $now += $(if ($data.uwfNext) { ' → вкл' } else { ' → выкл' }) }
    $Row.Uwf.Text = $now
    $Row.Uwf.Foreground = New-Brush $(if ($data.uwfNow) { '#37C552' } else { '#E5301A' })
    $Row.NameCell.Foreground = New-Brush $(if ($data.uwfNow) { '#FFFFFF' } else { '#FF6A55' })
    $Row.NameCell.ToolTip = $(if ($data.uwfNow) { $null } else { 'Защита выключена' })
    if ($data.uwfKnown -eq $false) { $Row.Uwf.Text = 'проверяется'; $Row.Uwf.Foreground = New-Brush '#A2A6AB'; $Row.NameCell.Foreground = New-Brush '#FFFFFF'; $Row.NameCell.ToolTip = 'Получение телеметрии UWF' }

    $total = [double]$data.usedMb + [double]$data.freeMb
    if ($data.uwfNow -and $total -gt 0) {
        $part = [double]$data.usedMb / $total
        $Row.Over.Text = '{0:0.0} / {1:0} ГБ' -f ($data.usedMb / 1024), ($total / 1024)
        $Row.Over.Foreground = New-Brush $(if ($part -ge 0.9) { '#E5301A' } elseif ($part -ge 0.75) { '#FFB020' } else { '#FFFFFF' })
    }
    else {
        $Row.Over.Text = '—'
        $Row.Over.Foreground = New-Brush '#7C8085'
    }

    $pages = @($data.pages | Where-Object { $_ } | ForEach-Object {
        $parts = ([string]$_).Split('|')
        [pscustomobject]@{ Name = $parts[0]; Mb = [double]$parts[1] }
    } | Where-Object { $_.Mb -gt 0 })
    if ($pages.Count -eq 0) {
        $Row.Page.Text = 'не работает'
        $Row.Page.Foreground = New-Brush '#E5301A'
    }
    else {
        $Row.Page.Text = (@($pages | ForEach-Object { '{0} {1:0.0} ГБ' -f $_.Name.Substring(0, 2), ($_.Mb / 1024) }) -join ', ')
        $Row.Page.Foreground = New-Brush $(if (@($pages | Where-Object { $_.Name -like 'Z:*' }).Count -gt 0) { '#37C552' } else { '#FFB020' })
    }

    # Сеанс по отчёту лаунчера: начало и длительность. Без сеанса прочерк.
    $session = $data.session
    $Row.Volumes = $session
    $Row.VolumeButton.IsEnabled = [bool]$session
    if ($session -and $session.active) {
        $span = [TimeSpan]::FromSeconds([int]$session.elapsed)
        $Row.Session.Text = "с $($session.start) · " + ('{0}:{1:00}' -f [int][Math]::Floor($span.TotalHours), $span.Minutes) + $(if ($session.paused) { ' · пауза' } else { '' })
        $Row.Session.Foreground = New-Brush $(if ($session.paused) { '#FFB020' } else { '#FFFFFF' })
    }
    else {
        $Row.Session.Text = '—'
        $Row.Session.Foreground = New-Brush '#7C8085'
    }
    $game = $(if ($session -and $session.game) { [string]$session.game } else { '' })

    $Row.Busy = [bool]$data.busy
    $Row.State = [string]$data.state
    $Row.Pending = [string]$data.pending
    $Row.BusyText = [string]$data.busy
    $text = switch ([string]$data.state) {
        'waiting-idle' {
            $verb = $(switch ([string]$data.pending) { 'lock' { 'заблокируется' } 'unlock' { 'разблокируется' } 'reboot' { 'перезагрузится' } 'shutdown' { 'выключится' } default { 'обновится' } })
            $(if ($data.busy) { "$verb после сеанса ($($data.busy))" } else { "$verb через несколько секунд" })
        }
        'updating' { 'обновляется' }
        'steam-games' { [string]$data.message }
        'rebooting' { 'перезагружается' }
        'shutdown' { 'выключается' }
        'await-decision' { 'ждёт ответа на экране' }
        # Без команд в работе: запущенная игра, иначе сеанс или «свободен»
        default { $(if ($game) { "игра: $game" } elseif ($data.busy) { [string]$data.busy } elseif ($data.steamResult -and $data.uwfNow) { [string]$data.steamResult } else { 'свободен' }) }
    }
    $color = $(if ($data.state -and $data.state -ne 'idle') { '#FFB020' } elseif ($game) { '#FFFFFF' } elseif ($data.busy) { '#B4B8BC' } else { '#37C552' })
    if ($data.launcherMinimizing) {
        $text = 'сворачивается лаунчер'
        $color = '#FFB020'
    }
    elseif ($data.minimizeError) {
        $text = [string]$data.minimizeError
        $color = '#FF6A55'
    }
    elseif ($data.launcherMinimized) {
        $text = $(if ($text -eq 'свободен') { 'лаунчер свёрнут' } else { "$text · лаунчер свёрнут" })
    }
    if ($data.endingSession) {
        $text = 'завершается сеанс'
        $color = '#FFB020'
    }
    elseif ($data.startingSession) {
        $text = 'начинается сеанс'
        $color = '#FFB020'
    }
    elseif ($data.startSessionError) {
        $text = [string]$data.startSessionError
        $color = '#FF6A55'
    }
    if ($data.message -and $data.updateOk -eq $false) {
        $text = [string]$data.message
        $color = '#FF6A55'
    }
    $Row.Now.Text = $text
    $Row.Now.ToolTip = $text
    $Row.Now.Foreground = New-Brush $color
}

# ---------- Запросы ----------

$script:Running = $null
$script:Latest = ''

function Start-Query([string[]]$Names, [string]$Line, [bool]$WithVersion, [scriptblock]$Done, [hashtable]$Lines = @{}) {
    if ($script:Running) { return $false }
    $ps = [powershell]::Create()
    [void]$ps.AddScript($script:QueryScript).AddArgument($Names).AddArgument($script:Port).AddArgument($Line).AddArgument($(if ($WithVersion) { $script:VersionUrl } else { '' })).AddArgument($Lines).AddArgument($script:AddressFile).AddArgument($script:NetworkProfileFile).AddArgument($script:AdminComputer).AddArgument($script:NetworkClubCount)
    $script:Running = @{ Ps = $ps; Async = $ps.BeginInvoke(); Done = $Done }
    foreach ($button in $BtnRefresh, $BtnUpdate, $BtnUpdateGames, $BtnMinimizeLaunchers, $BtnStartSessions, $BtnEndSessions, $BtnLock, $BtnUnlock, $BtnReboot, $BtnShutdown) { $button.IsEnabled = $false }
    return $true
}

function Update-Query {
    if (-not $script:Running -or -not $script:Running.Async.IsCompleted) { return }
    $job = $script:Running
    $script:Running = $null
    foreach ($button in $BtnRefresh, $BtnUpdate, $BtnUpdateGames, $BtnMinimizeLaunchers, $BtnStartSessions, $BtnEndSessions, $BtnLock, $BtnUnlock, $BtnReboot, $BtnShutdown) { $button.IsEnabled = $true }
    $output = $null
    try { $output = @($job.Ps.EndInvoke($job.Async))[0] } catch { $TxtStatus.Text = "Ошибка опроса: $_" }
    $job.Ps.Dispose()
    if ($output) { & $job.Done $output }
}

function Start-Refresh {
    [void](Start-Query $script:Names '{"action":"status"}' $true {
        param($Output)
        if ($Output.Latest) { $script:Latest = $Output.Latest }
        $TxtLatest.Text = $(if ($script:Latest) { "Последняя версия на GitHub: $($script:Latest)" } else { 'Версию на GitHub проверить не удалось' })
        foreach ($name in $script:Names) { Show-Result $script:RowMap[$name] $Output.Results[$name] $script:Latest }
        $online = @($script:RowMap.Values | Where-Object { $_.Online }).Count
        if (-not $script:StatusHold -or (Get-Date) -gt $script:StatusHold) { $TxtStatus.Text = "На связи: $online из $($script:Names.Count). Обновлено в $((Get-Date).ToString('HH:mm:ss'))" }
    })
}

# Тексты подтверждения для команд по сети
$script:Commands = @{
    update = @{ Verb = 'Обновить лаунчер на'; Now = 'Обновить их сразу'; Note = 'Защита UWF будет выключена на время обновления и включена обратно, компьютеры перезагрузятся.'; Done = 'обновятся' }
    'steam-games' = @{ Verb = 'Обновить игры Steam на'; Note = 'Занятые кокпиты пропустятся. Свободные перезагрузятся для обновления игр и возврата защиты.'; Immediate = $true }
    'end-session' = @{ Verb = 'Завершить сеанс на'; Note = 'Запущенная игра закроется. Уже поставленная в очередь команда продолжится после завершения.'; Immediate = $true }
    'start-session' = @{ Verb = 'Начать сеанс на'; Note = 'На свободных кокпитах запустится таймер. Уже начатые сеансы продолжатся с прежним временем.'; Immediate = $true }
    'minimize-launcher' = @{ Verb = 'Свернуть лаунчер на'; Note = 'Лаунчер свернётся сразу. Текущий сеанс и запущенная игра продолжатся.'; Immediate = $true }
    lock   = @{ Verb = 'Заблокировать'; Now = 'Заблокировать их сразу'; Note = 'Включится защита UWF, компьютеры перезагрузятся. Разблокировать можно только на месте, в панели администратора.'; Done = 'заблокируются' }
    unlock = @{ Verb = 'РАЗБЛОКИРОВАТЬ'; Now = 'Разблокировать их сразу'; Note = 'Защита UWF выключится, компьютеры перезагрузятся. Пока защита выключена, всё, что сделают на компьютере, сохранится. Не забудь заблокировать их обратно.'; Done = 'разблокируются' }
    shutdown = @{ Verb = 'Выключить'; Now = 'Выключить их сразу'; Note = 'Компьютеры выключатся. Включить их обратно можно только кнопкой на корпусе.'; Done = 'выключатся' }
    reboot = @{ Verb = 'Перезагрузить'; Now = 'Перезагрузить их сразу'; Note = 'Компьютеры перезагрузятся.'; Done = 'перезагрузятся' }
}

function Start-RemoteCommand([string]$Action) {
    $text = $script:Commands[$Action]
    $selected = @($script:Names | Where-Object { $script:RowMap[$_].Check.IsChecked })
    if ($selected.Count -eq 0) {
        $TxtStatus.Text = 'Отметь кокпиты галочками.'
        return
    }
    if ($Action -ne 'update' -and $env:COMPUTERNAME -ne $script:AdminComputer) {
        $TxtStatus.Text = "Эта команда доступна только с $($script:AdminComputer)."
        return
    }
    $lines = @{}
    $line = "{`"action`":`"$Action`"}"
    $forceLine = "{`"action`":`"$Action`",`"force`":true}"
    # Кокпит уже ждёт конца сеанса с этой же командой: можно выполнить сразу
    $waiting = @($selected | Where-Object { $script:RowMap[$_].State -eq 'waiting-idle' -and $script:RowMap[$_].Pending -eq $Action })
    if ($waiting.Count -gt 0) {
        $reasons = @($waiting | ForEach-Object { $busyText = $script:RowMap[$_].BusyText; "$_" + $(if ($busyText) { " ($busyText)" } else { '' }) }) -join "`n"
        $question = "Эти кокпиты уже ждут конца сеанса:`n$reasons`n`n$($text.Now), не дожидаясь? Если там идёт игра, она закроется при перезагрузке."
        $answer = [System.Windows.MessageBox]::Show($Window, $question, 'Кокпиты SIMRACE', 'YesNoCancel', 'Warning')
        if ($answer -eq 'Cancel') { return }
        if ($answer -eq 'Yes') { foreach ($name in $waiting) { $lines[$name] = $forceLine } }
        $selected = @($selected | Where-Object { $waiting -notcontains $_ -or $lines.ContainsKey($_) })
        if ($selected.Count -eq 0) { return }
    }
    $fresh = @($selected | Where-Object { -not $lines.ContainsKey($_) })
    if ($fresh.Count -gt 0) {
        $busy = @($fresh | Where-Object { $script:RowMap[$_].Busy })
        $question = "$($text.Verb): $($fresh -join ', ')?`n`n$($text.Note)"
        if (-not $text.Immediate -and $busy.Count -gt 0) { $question += "`n`nСейчас заняты: $($busy -join ', '). Они $($text.Done), когда закончится сеанс." }
        $icon = $(if ($Action -in 'unlock', 'end-session') { 'Warning' } else { 'Question' })
        if ([System.Windows.MessageBox]::Show($Window, $question, 'Кокпиты SIMRACE', 'YesNo', $icon) -ne 'Yes') { $selected = @($selected | Where-Object { $lines.ContainsKey($_) }) }
        if ($selected.Count -eq 0) { return }
    }
    if ($Action -eq 'steam-games') { $selected = @($selected | Sort-Object { $_ -eq $script:AdminComputer }) }
    $started = Start-Query $selected $line $false {
        param($Output)
        $silent = @()
        $refused = @()
        foreach ($name in ($Output.Results.Keys | Sort-Object)) {
            $answer = $Output.Results[$name]
            if (-not $answer) { $silent += $name; continue }
            try { $data = $answer | ConvertFrom-Json } catch { $data = $null }
            if (-not $data -or -not $data.ok) { $refused += "$name ($(if ($data) { $data.error } else { 'непонятный ответ' }))" }
        }
        $parts = @('Команда отправлена.')
        if ($silent.Count -gt 0) { $parts += "Не ответили: $($silent -join ', ')." }
        if ($refused.Count -gt 0) { $parts += "Отказ: $($refused -join '; ')." }
        if ($silent.Count + $refused.Count -eq 0) { $parts += 'Ход выполнения видно в столбце «Сейчас».' }
        $TxtStatus.Text = $parts -join ' '
        $script:StatusHold = (Get-Date).AddSeconds(30)
        $script:NextRefresh = (Get-Date).AddSeconds(3)
    } $lines
    if (-not $started) { $TxtStatus.Text = 'Дождись окончания опроса и нажми ещё раз.' }
}

# ---------- Громкость отдельного кокпита ----------

$script:VolumePopup = $null

function New-VolumeSlider([System.Windows.Controls.Panel]$Panel, [string]$Title, $Value) {
    $head = New-Object System.Windows.Controls.DockPanel
    $head.Margin = New-Object System.Windows.Thickness(0, 10, 0, 2)
    $label = New-Object System.Windows.Controls.TextBlock
    $label.Text = $Title
    $label.Foreground = New-Brush '#C9CCD0'
    $number = New-Object System.Windows.Controls.TextBlock
    $number.Foreground = New-Brush '#FFFFFF'
    $number.FontWeight = [System.Windows.FontWeights]::SemiBold
    [System.Windows.Controls.DockPanel]::SetDock($number, 'Right')
    [void]$head.Children.Add($number)
    [void]$head.Children.Add($label)
    $slider = New-Object System.Windows.Controls.Slider
    $slider.Minimum = 0
    $slider.Maximum = 100
    $slider.SmallChange = 1
    $slider.LargeChange = 10
    $slider.IsSnapToTickEnabled = $true
    $slider.TickFrequency = 1
    # Пусто: программа не звучит и громкость ещё не выбирали. Ползунок стоит на 100, применится при изменении.
    $known = $null -ne $Value -and "$Value" -ne ''
    $slider.Value = $(if ($known) { [int]$Value } else { 100 })
    $slider.Tag = $known
    $number.Text = $(if ($known) { "$([int]$slider.Value)%" } else { 'не звучит' })
    $slider.Add_ValueChanged({ param($sender) $sender.Tag = $true; $sender.DataContext.Text = "$([int]$sender.Value)%" })
    $slider.DataContext = $number
    [void]$Panel.Children.Add($head)
    [void]$Panel.Children.Add($slider)
    return $slider
}

function Show-VolumePopup($Row, $Anchor) {
    if (-not $Row -or -not $Row.Volumes) { return }
    if ($env:COMPUTERNAME -ne $script:AdminComputer) {
        $TxtStatus.Text = "Громкость кокпитов меняется только с $($script:AdminComputer)."
        return
    }
    if ($script:VolumePopup) { $script:VolumePopup.IsOpen = $false }
    $volumes = $Row.Volumes
    $panel = New-Object System.Windows.Controls.StackPanel
    $title = New-Object System.Windows.Controls.TextBlock
    $title.Text = "Громкость · $($Row.Name)"
    $title.FontSize = 17
    $title.FontWeight = [System.Windows.FontWeights]::SemiBold
    $title.Foreground = New-Brush '#FFFFFF'
    [void]$panel.Children.Add($title)
    $system = New-VolumeSlider $panel 'Система' $volumes.system
    $game = New-VolumeSlider $panel 'Игра' $volumes.gameVolume
    $mumble = New-VolumeSlider $panel 'Mumble' $volumes.mumble
    $note = New-Object System.Windows.Controls.TextBlock
    $note.Text = 'Если игра или Mumble сейчас молчат, громкость применится, когда они зазвучат.'
    $note.TextWrapping = 'Wrap'
    $note.FontSize = 13
    $note.Foreground = New-Brush '#7C8085'
    $note.Margin = New-Object System.Windows.Thickness(0, 12, 0, 12)
    [void]$panel.Children.Add($note)
    $buttons = New-Object System.Windows.Controls.UniformGrid
    $buttons.Rows = 1
    $buttons.Margin = New-Object System.Windows.Thickness(0, 0, -10, 0)
    $apply = New-Object System.Windows.Controls.Button
    $apply.Content = 'Применить'
    $apply.Style = $Window.FindResource('Primary')
    $cancel = New-Object System.Windows.Controls.Button
    $cancel.Content = 'Отмена'
    $cancel.Style = $Window.FindResource('Btn')
    [void]$buttons.Children.Add($apply)
    [void]$buttons.Children.Add($cancel)
    [void]$panel.Children.Add($buttons)
    $box = New-Object System.Windows.Controls.Border
    $box.Background = New-Brush '#F2141518'
    $box.BorderBrush = New-Brush '#3A3D42'
    $box.BorderThickness = New-Object System.Windows.Thickness(1)
    $box.CornerRadius = New-Object System.Windows.CornerRadius(14)
    $box.Padding = New-Object System.Windows.Thickness(20, 16, 20, 18)
    $box.Width = 330
    $box.Child = $panel
    $popup = New-Object System.Windows.Controls.Primitives.Popup
    $popup.Child = $box
    $popup.PlacementTarget = $Anchor
    $popup.Placement = 'Bottom'
    $popup.HorizontalOffset = -270
    $popup.StaysOpen = $false
    $popup.AllowsTransparency = $true
    $script:VolumePopup = $popup
    $cancel.Add_Click({ $script:VolumePopup.IsOpen = $false })
    $apply.Tag = @{ Name = $Row.Name; System = $system; Game = $game; Mumble = $mumble }
    $apply.Add_Click({
        param($sender)
        $data = $sender.Tag
        # Отправляем только те громкости, которые известны или были изменены
        $command = [ordered]@{ action = 'volume' }
        foreach ($pair in @(@('system', $data.System), @('game', $data.Game), @('mumble', $data.Mumble))) {
            if ($pair[1].Tag) { $command[$pair[0]] = [int]$pair[1].Value }
        }
        $name = $data.Name
        $started = Start-Query @($name) ($command | ConvertTo-Json -Compress) $false {
            param($Output)
            # Блок выполняется позже, после опроса: имя берём из результата, а не из переменной
            $name = @($Output.Results.Keys)[0]
            $answer = $Output.Results[$name]
            $result = $null
            if ($answer) { try { $result = $answer | ConvertFrom-Json } catch { } }
            $TxtStatus.Text = $(if ($result -and $result.ok) { "Громкость на $name изменена." } elseif ($result) { "$name`: $($result.error)" } else { "$name не ответил." })
            $script:StatusHold = (Get-Date).AddSeconds(15)
            $script:NextRefresh = (Get-Date).AddSeconds(3)
        }
        if ($started) { $script:VolumePopup.IsOpen = $false }
        else { $TxtStatus.Text = 'Дождись окончания опроса и нажми ещё раз.' }
    })
    $popup.IsOpen = $true
}

$BtnRefresh.Add_Click({ Start-Refresh })
$BtnUpdate.Add_Click({ Start-RemoteCommand 'update' })
$BtnEndSessions.Add_Click({ Start-RemoteCommand 'end-session' })
$BtnStartSessions.Add_Click({ Start-RemoteCommand 'start-session' })
$BtnUpdateGames.Add_Click({ Start-RemoteCommand 'steam-games' })
$BtnMinimizeLaunchers.Add_Click({ Start-RemoteCommand 'minimize-launcher' })
$BtnLock.Add_Click({ Start-RemoteCommand 'lock' })
$BtnWake.Add_Click({ Start-Wake })
$BtnStats.Add_Click({
    $file = Join-Path $PSScriptRoot 'Stats.ps1'
    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$file`"")
})
$BtnShutdown.Add_Click({ Start-RemoteCommand 'shutdown' })
$BtnUnlock.Add_Click({ Start-RemoteCommand 'unlock' })
$BtnReboot.Add_Click({ Start-RemoteCommand 'reboot' })
$BtnSelectAll.Add_Click({ foreach ($row in $script:RowMap.Values) { $row.Check.IsChecked = [bool]$row.Online } })
$BtnSelectOffline.Add_Click({ foreach ($row in $script:RowMap.Values) { $row.Check.IsChecked = -not $row.Online } })
$BtnSelectNone.Add_Click({ foreach ($row in $script:RowMap.Values) { $row.Check.IsChecked = $false } })
$BtnSelectOld.Add_Click({
    foreach ($row in $script:RowMap.Values) { $row.Check.IsChecked = [bool]($row.Online -and $script:Latest -and $row.Version -ne $script:Latest) }
})

$script:NextRefresh = [datetime]::MinValue
$script:StatusHold = $null
$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(300)
$timer.Add_Tick({
    try {
        Update-Query
        if (-not $script:Running -and (Get-Date) -ge $script:NextRefresh) {
            $script:NextRefresh = (Get-Date).AddSeconds(10)
            Start-Refresh
        }
    }
    catch { $TxtStatus.Text = "Ошибка: $_" }
})
$timer.Start()
$script:FleetLog = $(if (Test-Path -LiteralPath 'Z:\SIMRACE\Logs') { "Z:\SIMRACE\Logs\$env:COMPUTERNAME-fleet.log" } else { Join-Path $env:TEMP 'simrace-fleet.log' })
$Window.Dispatcher.Add_UnhandledException({
    param($sender, $e)
    $e.Handled = $true
    $TxtStatus.Text = "Ошибка: $($e.Exception.Message)"
    try { Add-Content -LiteralPath $script:FleetLog -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $($e.Exception)" -Encoding UTF8 } catch { }
})
[void]$Window.ShowDialog()
$timer.Stop()
