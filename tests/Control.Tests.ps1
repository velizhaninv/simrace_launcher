#Requires -Version 5.1
$ErrorActionPreference='Stop'
function Assert($test,$reason){if(!$test){throw $reason}}
$root=Split-Path $PSScriptRoot -Parent
. "$root\Control.ps1" -Check
foreach($key in 'gameRunning','startingSession','launchingGame','pendingLaunchId','busy','pending'){
 $sample=@{session=@{active=$false};state='idle'}
 $sample[$key]=$true
 Assert (Get-ControlBusyLabel $sample) "False idle: $key"
}
Assert (Get-ControlBusyLabel @{state='updating'}) 'False idle during update'
Assert (!(Get-ControlBusyLabel @{session=@{active=$false};state='idle'})) 'Idle PC marked busy'
Assert ($rows.Count -eq $club.computers) 'Missing rows'
Assert ($null -ne $rows[0].PSObject.Properties['ClockHint']) 'Missing clock hint'
foreach($section in 'assetto-corsa','acc','ets2','ams2','GraphicsTab','HudTab','CarTab','DiskTab','UndoTab','OverviewTab'){
 Select-Section $section
 $win.Content.Measure([Windows.Size]::new(1080,720))
 $win.Content.Arrange([Windows.Rect]::new(0,0,1080,720))
 Assert ((View Fleet).ActualHeight -gt 100) "Missing cockpit list: $section"
}
Assert ((View Source).Items.Count -eq $rows.Count -and $script:gameButtons.Count -ge 11 -and !$script:gameButtons.ContainsKey('iracing')) 'Source selection'
$rows[0].Mark=$true
$rows[0].Data=[pscustomobject]@{sizes=[pscustomobject]@{gpu=3GB;dx=1GB}}
(View Choices).Children[0].IsChecked=$true
Recount
Assert ($rows[0].Bytes -eq 3GB) 'Category selection'
$dir=Join-Path ([IO.Path]::GetTempPath()) ('sr-control-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($dir)
try{
 Add-Type -Path "$root\DiskUsage.cs"
 $libraries=@("$dir\lib1","$dir\lib2")
 foreach($lib in $libraries){
  [void][IO.Directory]::CreateDirectory("$lib\common\AC")
  [void][IO.Directory]::CreateDirectory("$lib\common\iRacing")
  [IO.File]::WriteAllText("$lib\common\AC\test.txt",'123')
  [IO.File]::WriteAllText("$lib\appmanifest_244210.acf",'"installdir" "AC"')
 }
 $inventory=@(Get-ControlGames $libraries)
 Assert ($inventory.Count -eq 2 -and $inventory[1].bytes -eq 3 -and $inventory[0].appId -eq '244210') 'Steam inventory'
 $rows[0].Inventory=$inventory
 Select-Section 'assetto-corsa'
 Assert ($rows[0].GameInfo -and (View Game).SelectedItem.Content -eq 'AC' -and (View Capture).Visibility -eq 'Visible') 'AC profile'
 Select-Section 'ams2'
 Assert ((View Capture).Visibility -eq 'Collapsed' -and (View Clean).Visibility -eq 'Collapsed') 'Inventory only'
 Select-Section OverviewTab
 Copy-Item "$root\Maintenance.ps1" $dir
 $script:library=Join-Path $dir 'Presets'
 $fake=@{ACC=@{ccff=@{gain='0.8'};ccm=@{volume='1'};cch=@{scale='1'}}}
 $bundle=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($fake|ConvertTo-Json -Depth 6)))
 $path=Save-ControlBundle 'SIMRACE-1' @{bundle=$bundle} 'ACC'
 Assert (Test-Path -LiteralPath $path) 'Central preset missing'
 $declined=$false
 try{Save-ControlBundle 'SIMRACE-1' @{bundle=$bundle} 'AC'}catch{$declined=$true}
 Assert $declined 'Unexpected game in response'
 & "$root\LocalService.ps1" -SmokeTest -Library $script:library
 # Fixture checks the real lookup and preview, without access to game folders.
 @'
$vault=$PSScriptRoot
function Assert-AcPlainPath($p){}
function Read-Record($p){@{Rows=@(@{Game='AC'})}}
function Plan-Restore($dir){@{Label='AC test'}}
'@ | Set-Content "$dir\ServiceEngine.ps1" -Encoding UTF8
 $backup=Join-Path $dir '20261220-014512456_AC_aadbbc'
 [void][IO.Directory]::CreateDirectory($backup)
 [IO.File]::WriteAllText("$backup\index.sim",'test')
 $store=@{}
 . "$dir\Maintenance.ps1"
 $preview=Invoke-ControlWork @{mode='rollback';choice='AC';id='fixture'} $store
 Assert ($store.kind -eq 'rollback' -and $preview.preview -eq 'fixture' -and $preview.changes[0] -eq 'AC test') 'Rollback preview'
 $rsa=[Security.Cryptography.RSA]::Create()
 $req=[Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=Control Test',$rsa,[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
 $cert=$req.CreateSelfSigned([DateTimeOffset]::Now.AddMinutes(-1),[DateTimeOffset]::Now.AddDays(1))
 [IO.File]::WriteAllText("$dir\ControlPublic.txt",[Convert]::ToBase64String($cert.RawData))
 $r=@{action='maintenance';id=[guid]::NewGuid().ToString('N');target=[Environment]::MachineName;until=[string][datetime]::UtcNow.AddSeconds(60).Ticks;mode='scan';preview='';choice='';payload=''}
 $r.signature=[Convert]::ToBase64String($rsa.SignData([Text.Encoding]::UTF8.GetBytes((Get-ControlText $r)),[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1))
 $r=$r|ConvertTo-Json -Compress|ConvertFrom-Json
 Assert (Test-ControlRequest $r) 'Valid signature rejected'
 $r.mode='clean';Assert (!(Test-ControlRequest $r)) 'Tampering accepted';$r.mode='scan'
 $ast=[Management.Automation.Language.Parser]::ParseFile("$root\SimraceAgent.ps1",[ref]$null,[ref]$null)
 foreach($fnName in 'Invoke-NetRequest','Get-ControlPending','Get-BusyReason','Get-SessionReport','Get-ReportPercent'){
  $fn=$ast.Find({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $fnName},$true)
  . ([scriptblock]::Create($fn.Extent.Text))
 }
 function Write-Log($text){}
 function Test-AdminSource($addr){$addr.Equals([ipaddress]::Loopback)}
 function Get-Pending {''}
 $script:controlSeen=@{}
 $script:State='idle'
 $script:LauncherReport=@{session=$true;maintenanceReady=$true}
 $script:LauncherSeen=Get-Date
 Assert (!(Invoke-NetRequest $r ([ipaddress]::Loopback)).ok) 'Busy agent accepted command'
 $script:LauncherReport.session=$false
 Assert (!(Invoke-NetRequest $r ([ipaddress]::Any)).ok) 'Unexpected source accepted'
 Assert ((Invoke-NetRequest $r ([ipaddress]::Loopback)).ok) 'Agent declined signed preview'
 Assert ((Get-ControlPending).id -eq $r.id) 'Pending request missing'
 $script:LauncherReport.maintenance=@{id=$r.id;state='done'}
 Assert (!(Get-ControlPending)) 'Acknowledged command repeated'
 Assert (!(Invoke-NetRequest $r ([ipaddress]::Loopback)).ok) 'Repeated request'
 $script:TimerState='running'
 Update-ControlWorker $r
 Assert ($script:controlReport.state -eq 'error' -and !$script:controlWorker) 'Busy PC not protected'
 $script:TimerState='idle'
 $script:controlReport=$null
 function Write-Log($text){}
 Add-Content "$dir\Maintenance.ps1" -Encoding UTF8 -Value 'function Invoke-ControlWork($r,$store){$store.id=$r.id;return @{message="OK"}}'
 Update-ControlWorker $r
 for($t=0;$t -lt 100 -and $script:controlWorker;$t++){Start-Sleep -Milliseconds 50;Update-ControlWorker $r}
 Assert ($script:controlReport.state -eq 'done' -and $script:controlStore.id -eq $r.id) "Worker: $($script:controlReport.message)"
 $s=@{id='different';expiry=(Get-Date).AddMinutes(1)}
 $caught=$false
 try{Invoke-ControlWork @{mode='clean';preview='bad'} $s}catch{$caught=$true}
 Assert $caught 'Unmatched preview'
 Add-Type -Path "$root\CleanSet.cs"
 $fixture=Join-Path $dir 'replay'
 [void][IO.Directory]::CreateDirectory($fixture)
 [IO.File]::WriteAllText("$fixture\test.rpy",'demo')
 [IO.File]::WriteAllText("$fixture\save.ini",'keep')
 $item=[CleanSet]::new('acc',$fixture,'.rpy');$item.Scan()
 [IO.File]::WriteAllText("$fixture\new.rpy",'new')
 $result=[CleanSet]::Run(@($item),$true).GetAwaiter().GetResult()
 Assert ($result[0] -eq 1 -and !(Test-Path "$fixture\test.rpy") -and (Test-Path "$fixture\new.rpy") -and (Test-Path "$fixture\save.ini")) 'Replay scope'
 'PASS Control UI, categories, signature, busy session, worker, snapshot and replay filtering'
}finally{
 if((Split-Path $dir -Leaf) -match '^sr-control-[a-f0-9]{32}$'){Remove-Item -LiteralPath $dir -Recurse -Force}
}
