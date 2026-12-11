#Requires -Version 5.1
# Real file operations in a temporary directory. Windows additionally exercises a private
# HKCU fixture key and a temporary boot task that points to a nonexistent executable.
$ErrorActionPreference='Stop'
function Assert($v,$m){if(-not $v){throw $m}}
function Throws([scriptblock]$f,$m){$thrown=$false;try{&$f|Out-Null}catch{$thrown=$true};Assert $thrown $m}
$root=Split-Path $PSScriptRoot -Parent
. (Join-Path $root 'StartupManagement.ps1')
$temp=Join-Path $(if($env:OS -eq 'Windows_NT'){[IO.Path]::GetTempPath()}else{'/private/tmp'}) ('startup-fixture-'+[guid]::NewGuid().ToString('N'));New-Item $temp -ItemType Directory|Out-Null
$script:SystemStore=Join-Path $temp 'store'
$computerBefore=$env:COMPUTERNAME;if(-not $env:COMPUTERNAME){$env:COMPUTERNAME='TEST-SYSTEM'}
$windows=$env:OS -eq 'Windows_NT';$keyPath='Software\SIMRACE.Tests\'+[guid]::NewGuid().ToString('N')+'\Run'
$taskName='SIMRACE-TEST-'+[guid]::NewGuid().ToString('N');$script:TaskAdded=$false
if(-not $windows){function Initialize-SystemStore {New-Item $script:SystemStore -ItemType Directory -Force|Out-Null}}
function Get-FixtureEntry($Source){
 switch($Source){
  Startup {
   $path=Join-Path $temp 'fixture.exe'
   if(Test-Path -LiteralPath $path){return New-StartupEntry @{source='Startup';location=$path;name='fixture.exe';command=$path;program=$path;state='enabled';supported=$true;reason='';signature=(Get-FileHash $path -Algorithm SHA256).Hash}}
  }
  Run {
   if(-not $windows){return}
   $key=[Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($keyPath)
   try{if($key -and $key.GetValueNames() -contains 'Synthetic'){
    $value=$key.GetValue('Synthetic',$null,'DoNotExpandEnvironmentNames')
    return New-StartupEntry @{source='Run';location="CurrentUser/Registry64/$keyPath";name='Synthetic';command=[string]$value;program='C:\Fixture\app.exe';state='enabled';supported=$true;reason='';signature=$key.GetValueKind('Synthetic').ToString();hive='CurrentUser';view='Registry64';key=$keyPath;value=$value}
   }}finally{if($key){$key.Dispose()}}
  }
  Task {
   if(-not $script:TaskAdded){return}
   $task=Get-ScheduledTask -TaskName $taskName -TaskPath '\';$xml=Export-ScheduledTask -TaskName $taskName -TaskPath '\'
   return New-StartupEntry @{source='Task';location="\$taskName";name=$taskName;command=('"'+$task.Actions[0].Execute+'" '+$task.Actions[0].Arguments);program=$task.Actions[0].Execute;state=$(if($task.Settings.Enabled){'enabled'}else{'disabled'});supported=$true;reason='';signature=(Get-StartupTaskSignature $xml);taskName=$taskName;taskPath='\';xml=$xml}
  }
 }
}
function Get-StartupInventory {
 $entries=@(foreach($source in 'Startup','Run','Task'){Get-FixtureEntry $source})
 if(Test-Path $script:SystemStore){foreach($file in Get-ChildItem $script:SystemStore -Filter 'startup-*.clixml'){
  $saved=Import-Clixml $file.FullName
  if($saved.phase -in 'prepared','disabled' -and -not @($entries|Where-Object{$_.id -ceq $saved.entry.id}).Count){$e=$saved.entry;$e.state='disabled';$e.fingerprint=Get-SystemHash "$($e.id)|disabled|$($e.signature)";$entries+=$e}
 }}
 @{entries=$entries;warnings=@()}
}
try{
 Initialize-SystemStore
 if($windows){Assert (Get-Acl $script:SystemStore).AreAccessRulesProtected 'Backup directory inherits user write access'}
 Set-Content (Join-Path $temp 'fixture.exe') 'Non-executable fixture content'
 $entry=Get-FixtureEntry 'Startup';$original=(Get-FileHash $entry.location -Algorithm SHA256).Hash
 $bad=$entry.PSObject.Copy();$bad.fingerprint='wrong';Throws {Set-StartupEntryState $bad $false} 'Changed entry accepted'
 # A prior attempt may have saved a snapshot and failed before changing the file.
 Save-StartupBackup ([pscustomobject]@{computer=$env:COMPUTERNAME;entry=$entry;phase='prepared';savedAt=[datetime]::UtcNow.ToString('o')})
 $null=Set-StartupEntryState $entry $false
 Assert (-not (Test-Path $entry.location)) 'Startup fixture was not disabled'
 $disabled=@((Get-StartupInventory).entries|Where-Object{$_.source -eq 'Startup'})[0]
 Assert (Get-PublicStartupEntry $disabled).canRestore 'Restorable backup not shown'
 Set-Content $entry.location 'Foreign replacement'
 $replacement=Get-FixtureEntry 'Startup'
 Throws {Set-StartupEntryState $replacement $true} 'Restore overwrote foreign Startup file'
 Assert ((Get-Content $entry.location -Raw) -match 'Foreign') 'Foreign file was changed'
 Remove-Item $entry.location
 $null=Set-StartupEntryState $disabled $true
 Assert ((Get-FileHash $entry.location -Algorithm SHA256).Hash -ceq $original) 'Startup bytes not restored exactly'
 'PASS: temporary Startup file round trip verified'
 $xml1='<Task><Settings><Enabled>true</Enabled></Settings><Triggers><BootTrigger><Enabled>true</Enabled></BootTrigger></Triggers></Task>'
 $xml2=$xml1.Replace('<Settings><Enabled>true','<Settings><Enabled>false')
 Assert ((Get-StartupTaskSignature $xml1) -ceq (Get-StartupTaskSignature $xml2)) 'Settings state changed task identity'
 Assert ((Get-StartupTaskSignature $xml1) -cne (Get-StartupTaskSignature ($xml1.Replace('<BootTrigger><Enabled>true','<BootTrigger><Enabled>false')))) 'Trigger drift ignored'
 if($windows){
  $key=[Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($keyPath)
  $value='"%USERPROFILE%\Fixture\app.exe" --synthetic'
  $key.SetValue('Synthetic',$value,[Microsoft.Win32.RegistryValueKind]::ExpandString);$key.Dispose()
  'CHECK: private Run value round trip'
  $run=Get-FixtureEntry 'Run';$null=Set-StartupEntryState $run $false
  Assert (-not (Get-FixtureEntry 'Run')) 'Run value not removed'
  $disabledRun=@((Get-StartupInventory).entries|Where-Object{$_.source -eq 'Run'})[0]
  $null=Set-StartupEntryState $disabledRun $true
  $restored=Get-FixtureEntry 'Run';Assert ($restored.value -ceq $value -and $restored.signature -eq 'ExpandString') 'Run kind/value not restored'
  $action=New-ScheduledTaskAction -Execute 'C:\SIMRACE-fixture-does-not-exist\app.exe' -Argument '--fixture'
  Register-ScheduledTask -TaskName $taskName -TaskPath '\' -Action $action -Trigger (New-ScheduledTaskTrigger -AtStartup) -Force|Out-Null;$script:TaskAdded=$true
  'CHECK: temporary task round trip'
  $task=Get-FixtureEntry 'Task';$null=Set-StartupEntryState $task $false
  Assert (-not (Get-ScheduledTask $taskName).Settings.Enabled) 'Task not disabled'
  $disabledTask=Get-FixtureEntry 'Task';$null=Set-StartupEntryState $disabledTask $true
  Assert (Get-ScheduledTask $taskName).Settings.Enabled 'Task not restored'
  Assert ((Get-FixtureEntry 'Task').signature -ceq $task.signature) 'Task configuration changed'
  'PASS: actual Windows private Run value and temporary task disable/restore, registry kind and task XML preserved'
 }else{'SKIP: actual Registry/ScheduledTasks checks require Windows'}
 'PASS: real temporary Startup file disable/restore, occupied-path refusal, fingerprint guard and task-signature boundaries'
}finally{
 if($script:TaskAdded){Unregister-ScheduledTask -TaskName $taskName -TaskPath '\' -Confirm:$false}
 if($windows){[Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree((Split-Path $keyPath -Parent),$false)}
 $env:COMPUTERNAME=$computerBefore;Remove-Item $temp -Recurse -Force
}
