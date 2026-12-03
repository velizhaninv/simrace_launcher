#Requires -Version 5.1
# Shared, bounded cockpit transport. Dot-source from the management UI only.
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
            [pscustomobject]@{ Target = $target; Client = $client; Task = $task; Reader = $null; Writer = $null; ReadTask = $null; Failure = $failure }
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
                    $item.ReadTask = $item.Reader.ReadLineAsync()
                }
                catch {
                    $cause = $_.Exception.GetBaseException()
                    $item.Failure = $(if ($cause -is [Net.Sockets.SocketException] -and $cause.SocketErrorCode -in 'HostNotFound','NoData','TryAgain') { 'Windows не определила адрес по имени ПК.' } else { $cause.Message })
                    $item.Client.Close()
                }
            }
            $readDeadline = (Get-Date).AddSeconds(4)
            foreach ($item in $items) {
                try {
                    if ($item.Failure) { throw $item.Failure }
                    $left = [int][Math]::Max(0, ($readDeadline - (Get-Date)).TotalMilliseconds)
                    if (-not $item.ReadTask.Wait($left)) { throw 'Служба не ответила за общий срок опроса.' }
                    $answer = $item.ReadTask.Result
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
                $item.Client.Close()
                if ($item.Reader) { try { $item.Reader.Dispose() } catch { } }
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
