$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
. "$root\SystemManagement.ps1"
. "$root\NetBird13.ps1"
if((Start-SystemOperation @{operation='birdenroll13';requestId='netbird13-test02';parameters=@{}} 'unsigned').ok){throw 'Unsigned enrollment'}
if((Start-SystemOperation @{operation='netbird13';requestId='netbird13-test01';parameters=@{}} 'unsigned').ok){throw 'Unsigned operation'}
$denied=$false
try{Assert-NetBirdPackage $PSCommandPath}catch{$denied=$true}
if(!$denied){throw 'Wrong package accepted'}
. "$root\Control.ps1" -Check
Select-Section ProgramsTab
if(!(View BirdLogin13)){throw 'Missing login button'}
$rejected=$false
try{Invoke-ControlWork @{mode='birdlogin13';target='SIMRACE-14'} @{}}catch{$rejected=$_.Exception.Message -like '*13*'}
if(!$rejected){throw 'Wrong target accepted'}
if((Get-BirdLoginUrl "https://login.netbird.io/activate?test=1 ") -ne 'https://login.netbird.io/activate?test=1'){throw 'Missing login URL'}
foreach($bad in 'https://login.netbird.io.example.org/','https://foo@netbird.io/','https://example.org/'){
 $reject=$false
 try{Get-BirdLoginUrl $bad}catch{$reject=$true}
 if(!$reject){throw 'Invalid login host accepted'}
}
if((View ProgramTools).Visibility -ne 'Visible'){throw 'Missing program panel'}
Select-Section OverviewTab
if((View ProgramTools).Visibility -ne 'Collapsed'){throw 'Panel still shown'}
'PASS NetBird target UI, unsigned request and hash rejection'
