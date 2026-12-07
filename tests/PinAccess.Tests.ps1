#Requires -Version 5.1
# Runs extracted functions with mocks. Does not start the agent or touch Windows/UWF.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
function Assert($Value, [string]$Message) { if (-not $Value) { throw $Message } }
function Assert-Throws([scriptblock]$Action, [string]$Message) {
    $thrown = $false
    try { & $Action | Out-Null } catch { $thrown = $true }
    Assert $thrown $Message
}
function Import-TestFunctions([string]$File, [string[]]$Names) {
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $root $File), [ref]$null, [ref]$errors)
    if ($errors) { throw ($errors | Out-String) }
    foreach ($fn in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in $Names }, $true)) {
        $source = $fn.Extent.Text
        # Replace only verifier configuration in the test copy. Production PIN never belongs in CI.
        if ($fn.Name -eq 'Test-LauncherPin' -and -not $env:SIMRACE_TEST_PIN) {
            $fixtureSalt = [byte[]](1..16)
            $derive = [Security.Cryptography.Rfc2898DeriveBytes]::new('7319', $fixtureSalt, 100000)
            try { $fixtureHash = $derive.GetBytes(32) } finally { $derive.Dispose() }
            $saltLine = '$salt = [Convert]::FromBase64String("' + [Convert]::ToBase64String($fixtureSalt) + '")'
            $hashLine = '$expected = [byte[]]@(' + (($fixtureHash | ForEach-Object { '0x{0:x2}' -f $_ }) -join ',') + ')'
            $source = [regex]::Replace($source, '(?m)^\s*\$salt = [^\r\n]+', [Text.RegularExpressions.MatchEvaluator]{param($m) $saltLine})
            $source = [regex]::Replace($source, '(?m)^\s*\$expected = [^\r\n]+', [Text.RegularExpressions.MatchEvaluator]{param($m) $hashLine})
        }
        Invoke-Expression ($source -replace '^function\s+', 'function script:')
    }
}
Add-Type @'
public static class SimraceAgentNative {
    public static bool Allowed = false;
    public static bool IsAdminPassword(string user, string password) { return Allowed; }
    public static int StartOnConsole(string command, string root) { return 0; }
}
'@
Import-TestFunctions 'SimraceAgent.ps1' @('Get-LauncherPinConfig', 'Test-LauncherPin', 'Test-Token', 'Invoke-Request')
function Write-Log($Text) { $script:Logs += @($Text) }
function Start-Sleep { } # Existing Windows-password error delay is irrelevant to these tests.
function Get-UwfFilter { [pscustomobject]@{ CurrentEnabled = $script:Protected } }
function Set-Uwf($Value) { $script:UwfCalls++; $script:LastUwf = $Value }
function Restart-Pc { $script:Reboots++ }
function Set-Pending($Value) { $script:Pending = $Value }
function Start-Update { $script:Updates++ }
function Get-InstalledVersion { 'test' }
$script:PinLoaded = $true; $script:PinConfig = $null
$script:Root = $root
$script:Logs = @()
$script:Token = $null
$script:TokenUntil = [datetime]::MinValue
$script:UwfCalls = 0
$script:Reboots = 0
$script:Updates = 0
$script:Pending = ''
$script:Protected = $true
# Windows crypto resolves provider DLLs through SystemRoot; never replace the real Windows path.
if (-not $env:SystemRoot) { $env:SystemRoot = [System.IO.Path]::GetTempPath() }
$pin = $(if ($env:SIMRACE_TEST_PIN) { $env:SIMRACE_TEST_PIN } else { '7319' }) # synthetic fixture, not a deployed credential
Assert ($pin -match '^\d{4}$') 'Set SIMRACE_TEST_PIN to the configured four-digit PIN.'
Assert (Test-LauncherPin $pin) 'Configured PIN rejected'
foreach ($wrong in @('', 'abcd', '12345', '0000')) { Assert (-not (Test-LauncherPin $wrong)) 'Invalid PIN accepted' }
for ($i = 0; $i -lt 8; $i++) { Assert (-not (Invoke-Request ([pscustomobject]@{action='auth-pin';pin='0000'})).ok) 'Bad PIN authenticated' }
$login = Invoke-Request ([pscustomobject]@{action='auth-pin';pin=$pin})
Assert ($login.ok -and $login.token) 'Correct PIN rejected after failed attempts'
$pinToken = $login.token
$null = Invoke-Request ([pscustomobject]@{action='uwf';token=$pinToken;enable=$false})
Assert ($script:UwfCalls -eq 1 -and $script:LastUwf -eq $false -and $script:Reboots -eq 1) 'PIN did not disable UWF directly'
$null = Invoke-Request ([pscustomobject]@{action='uwf';token=$pinToken;enable=$true})
Assert ($script:LastUwf -eq $true) 'PIN did not enable UWF'
$answer = Invoke-Request ([pscustomobject]@{action='update';token=$pinToken})
Assert ($answer.ok -and $script:Pending -eq 'update') 'PIN did not allow update under UWF'
foreach ($file in 'UwfPanel.ps1','LauncherSettings.ps1','Fleet.ps1','Stats.ps1','taskmgr') {
    Assert ((Invoke-Request ([pscustomobject]@{action='open';token=$pinToken;file=$file})).ok) 'PIN did not open system window'
}
Assert-Throws { Invoke-Request ([pscustomobject]@{action='uwf';token='fake';enable=$false}) } 'Fake token accepted'
Assert-Throws { Invoke-Request ([pscustomobject]@{action='open';token=$pinToken;file='arbitrary.ps1'}) } 'Unknown executable accepted'
$script:TokenUntil = (Get-Date).AddSeconds(-1)
Assert-Throws { Invoke-Request ([pscustomobject]@{action='reboot';token=$pinToken}) } 'Expired token accepted'
$script:TokenUntil = (Get-Date).AddMinutes(1)
$null = Invoke-Request ([pscustomobject]@{action='reboot';token=$pinToken})
Assert-Throws { Invoke-Request ([pscustomobject]@{action='logout';token='fake'}) } 'Unauthenticated logout accepted'
$null = Invoke-Request ([pscustomobject]@{action='logout';token=$pinToken})
Assert (-not $script:Token) 'Logout did not revoke token'
Assert (-not ($script:Logs -match [regex]::Escape($pin))) 'PIN leaked to logs'
'PASS: correct/invalid PIN, no lockout, direct UWF and update access, allowed SYSTEM tools, token validation, expiry and logout'

Import-TestFunctions 'SimraceLauncher.ps1' @('Set-AdminPage','Set-AdminAuthMode','Submit-AdminLogin','Show-AdminNote','Invoke-AdminPending')
foreach ($name in 'AdminUserInput','AdminUserLabel','AdminUserBox','AdminLoginHint','AdminPasswordLabel','BtnAdminAuthMode','BtnLayout','LampCaps','PasswordInput','TxtAdminError','AdminLogin','AdminMenu','AdminConfirm','TxtAdminNote','AdminPanel') {
    $control = [pscustomobject]@{Text='';Content='';Visibility='Collapsed';MaxLength=0;Password='';Foreground=''}
    $control | Add-Member ScriptMethod Clear { $this.Password = '' }
    $control | Add-Member ScriptMethod Focus { return $true }
    Set-Variable -Name $name -Value $control
}
$Window = [pscustomobject]@{}
$Window | Add-Member ScriptMethod FindResource { param($Name) return $Name }
function Invoke-Agent($Request, $ConnectMs) {
    if ($script:AgentUnavailable) { return $null }
    if ($Request.action -eq 'auth') { throw 'Unexpected Windows password request' }
    return Invoke-Request ([pscustomobject]$Request)
}
function Set-UwfDisplay($State) { }
function Show-Waiting($Title,$Text,$Extra) { }
$script:AdminToken=$null
$script:UpdateAvailable=$false
Set-AdminAuthMode 'pin'
Assert ($PasswordInput.MaxLength -eq 4 -and $AdminUserBox.Visibility -eq 'Collapsed') 'PIN form incorrect'
$PasswordInput.Password=$pin
Submit-AdminLogin
Assert ($AdminMenu.Visibility -eq 'Visible' -and $script:AdminToken -and -not $PasswordInput.Password) 'PIN UI login failed'
$script:AdminPending='uwf-off'
$beforeUwf=$script:UwfCalls
Invoke-AdminPending
Assert ($script:UwfCalls -eq ($beforeUwf+1) -and $script:LastUwf -eq $false -and $AdminPanel.Visibility -eq 'Collapsed') 'UWF action did not complete directly after PIN'
$script:AdminToken=$null
$script:AgentUnavailable=$true
Set-AdminAuthMode 'pin'
Set-AdminPage 'login'
$PasswordInput.Password=$pin
Submit-AdminLogin
Assert (-not $script:AdminToken -and $AdminLogin.Visibility -eq 'Visible' -and $TxtAdminError.Visibility -eq 'Visible') 'PIN accepted without agent'
'PASS: PIN form, credential clearing, UWF action without Windows password, unavailable agent denial'
