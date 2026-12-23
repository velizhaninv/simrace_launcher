# No UI shown. Check profile lookup and fallback independently.
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework
. "$PSScriptRoot\..\GuestDialog.ps1"
$dialog=[Microsoft.Win32.OpenFileDialog]::new()
Set-PlayerDialog $dialog '' $env:TEMP
if($dialog.InitialDirectory -ne $env:TEMP){throw 'Missing fallback directory'}
function Get-PlayerDesktop($GuestUser){if($GuestUser -eq 'player'){return $env:PUBLIC}}
$dialog=[Microsoft.Win32.OpenFileDialog]::new()
Set-PlayerDialog $dialog 'player' $env:TEMP
if($dialog.InitialDirectory -ne $env:PUBLIC -or $dialog.CustomPlaces.Path -notcontains $env:TEMP){throw 'Missing desktop or library'}
'PASS player file dialog'
