$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
. "$root\SystemManagement.ps1"
. "$root\NetBird13.ps1"
if((Start-SystemOperation @{operation='netbird13';requestId='netbird13-test01';parameters=@{}} 'unsigned').ok){throw 'Unsigned operation'}
$denied=$false
try{Assert-NetBirdPackage $PSCommandPath}catch{$denied=$true}
if(!$denied){throw 'Wrong package accepted'}
. "$root\Control.ps1" -Check
Select-Section ProgramsTab
if((View ProgramTools).Visibility -ne 'Visible'){throw 'Missing program panel'}
Select-Section OverviewTab
if((View ProgramTools).Visibility -ne 'Collapsed'){throw 'Panel still shown'}
'PASS NetBird target UI, unsigned request and hash rejection'
