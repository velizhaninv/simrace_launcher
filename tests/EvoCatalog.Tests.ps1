#Requires -Version 5.1
# No installer, Steam, game or real account is started.
$ErrorActionPreference='Stop'
function Assert($v,$m){if(-not $v){throw $m}}
$root=Split-Path $PSScriptRoot -Parent
function Import-Functions($File,$Names){
 $errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root $File),[ref]$null,[ref]$errors)
 if($errors){throw ($errors|Out-String)}
 foreach($fn in $ast.FindAll({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in $Names},$true)){Invoke-Expression ($fn.Extent.Text -replace '^function\s+','function script:')}
}
Import-Functions 'Install-Launcher.ps1' @('Add-MissingProperties','Add-AssettoEvo')
$defaults=Get-Content (Join-Path $root 'apps.json') -Raw -Encoding UTF8|ConvertFrom-Json
$evo=@($defaults.apps|Where-Object{$_.id -eq 'assetto-corsa-evo'})
Assert ($evo.Count -eq 1 -and $evo[0].steamAppId -ceq '3058630' -and $evo[0].category -ceq 'pro') 'EVO missing or wrong Steam/category identity'
$newLabel=[string]([char]0x041d)+[char]0x041e+[char]0x0412+[char]0x0418+[char]0x041d+[char]0x041a+[char]0x0410
Assert ($evo[0].tileBadge -ceq $newLabel) 'New-game ribbon text missing'
$config='{"club":{"adminComputer":"fixture-admin","computers":14},"apps":[{"id":"custom-fun","category":"fun","paths":["C:\\Fixture\\custom.exe"]},{"id":"custom-pro","category":"pro","account":"keep-local"}],"categories":[{"id":"fun","name":"FUN"},{"id":"pro","name":"PRO","notice":"keep-local-notice"}]}'|ConvertFrom-Json
Add-AssettoEvo $config $defaults;Add-AssettoEvo $config $defaults
Assert ($config.apps.Count -eq 3 -and $config.apps[1].id -ceq 'assetto-corsa-evo') 'Saved config migration duplicated game or misplaced PRO tile'
Assert ($config.apps[0].paths[0] -ceq 'C:\Fixture\custom.exe' -and $config.apps[2].account -ceq 'keep-local' -and $config.club.adminComputer -ceq 'fixture-admin' -and $config.categories[1].notice -ceq 'keep-local-notice') 'Migration reset local settings'
$existing=$config.apps[1];$existing.category='racing';$existing.enabled=$false
Add-AssettoEvo $config $defaults
Assert ($existing.category -ceq 'pro' -and $existing.enabled -and $config.apps.Count -eq 3) 'Existing EVO not enabled in PRO or duplicated'
$empty='{"apps":[],"categories":[]}'|ConvertFrom-Json
Add-AssettoEvo $empty $defaults
Assert ($empty.apps.Count -eq 1 -and $empty.categories[0].id -ceq 'pro') 'Missing PRO category not installed'
$cover=Join-Path $root 'images/assetto-corsa-evo.jpg';$bytes=[IO.File]::ReadAllBytes($cover)
Assert ($bytes.Length -gt 10000 -and $bytes[0] -eq 255 -and $bytes[1] -eq 216) 'Bundled Steam cover missing or invalid'
'PASS: EVO Steam identity/PRO/ribbon, saved/empty config migration, idempotence, local settings preserved, bundled JPEG'
if($env:OS -eq 'Windows_NT'){
 Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase
 Import-Functions 'SimraceLauncher.ps1' @('New-TileRibbon','New-CoverImage')
 $ribbon=New-TileRibbon $newLabel
 $ribbon.Measure([Windows.Size]::new(220,330));$ribbon.Arrange([Windows.Rect]::new(0,0,132,112));$ribbon.UpdateLayout()
 $label=$ribbon.Children[0].Child
 $bounds=$label.TransformToAncestor($ribbon).TransformBounds([Windows.Rect]::new(0,0,$label.ActualWidth,$label.ActualHeight))
 Assert ($ribbon.IsHitTestVisible -eq $false -and $label.Text -ceq $newLabel) 'Ribbon blocks tile clicks or wrong text'
 Assert ($bounds.X -ge 0 -and $bounds.Y -ge 0 -and $bounds.Right -le 132 -and $bounds.Bottom -le 112) 'Ribbon text is clipped'
 $image=New-CoverImage $cover
 Assert ($image.Source.PixelWidth -eq 600 -and $image.Source.PixelHeight -eq 900) 'Steam cover cannot be decoded as 2:3 artwork'
 'PASS: actual WPF ribbon layout, click-through and Steam JPEG decode'
}
