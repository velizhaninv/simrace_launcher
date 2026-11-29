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
        Invoke-Expression ($fn.Extent.Text -replace '^function\s+', 'function script:')
    }
}
Add-Type @'
public static class SimraceAgentNative {
    public static bool Allowed = false;
    public static bool IsAdminPassword(string user, string password) { return Allowed; }
    public static int StartOnConsole(string command, string root) { return 0; }
}
'@
Import-TestFunctions 'SimraceAgent.ps1' @('Test-LauncherPin', 'Test-Token', 'Get-WindowsAuthRequired', 'Invoke-Request')
function Write-Log($Text) { $script:Logs += @($Text) }
function Start-Sleep { } # Existing Windows-password error delay is irrelevant to these tests.
function Get-UwfFilter { [pscustomobject]@{ CurrentEnabled = $script:Protected } }
function Set-Uwf($Value) { $script:UwfCalls++; $script:LastUwf = $Value }
function Restart-Pc { $script:Reboots++ }
function Set-Pending($Value) { $script:Pending = $Value }
function Start-Update { $script:Updates++ }
function Get-InstalledVersion { 'test' }
$script:Root = $root
$script:Logs = @()
$script:Token = $null
$script:TokenRole = ''
$script:PinFailures = 0
$script:PinLockedUntil = [datetime]::MinValue
$script:TokenUntil = [datetime]::MinValue
$script:UwfCalls = 0
$script:Reboots = 0
$script:Updates = 0
$script:Pending = ''
$script:Protected = $true
# The PIN is supplied externally so it is not committed in plaintext.
$pin = $env:SIMRACE_TEST_PIN
Assert ($pin -match '^\d{4}$') 'Set SIMRACE_TEST_PIN to the configured four-digit PIN.'
Assert (Test-LauncherPin $pin) 'Configured PIN rejected'
foreach ($wrong in @('', 'abcd', '12345', '0000')) { Assert (-not (Test-LauncherPin $wrong)) 'Invalid PIN accepted' }
for ($i = 0; $i -lt 5; $i++) { Assert (-not (Invoke-Request ([pscustomobject]@{action='auth-pin';pin='0000'})).ok) 'Bad PIN authenticated' }
Assert (-not (Invoke-Request ([pscustomobject]@{action='auth-pin';pin=$pin})).ok) 'Lockout ignored'
Assert (-not $script:Token) 'Bad PIN issued a token'
$script:PinLockedUntil = (Get-Date).AddSeconds(-1)
$login = Invoke-Request ([pscustomobject]@{action='auth-pin';pin=$pin;role='admin'})
Assert ($login.ok -and $login.role -eq 'pin' -and $script:TokenRole -eq 'pin') 'PIN scope invalid'
$pinToken = $login.token
foreach ($request in @(
    @{action='uwf';enable=$false}, @{action='update'},
    @{action='open';file='UwfPanel.ps1'}, @{action='open';file='Fleet.ps1'},
    @{action='open';file='LauncherSettings.ps1'}, @{action='open';file='taskmgr'}
)) {
    $request.token = $pinToken
    $request.role = 'admin'
    $answer = Invoke-Request ([pscustomobject]$request)
    Assert (-not $answer.ok -and $answer.requiresWindowsAuth) 'PIN bypassed Windows authorization'
}
Assert ($script:UwfCalls -eq 0 -and $script:Reboots -eq 0 -and -not $script:Pending -and $script:Updates -eq 0) 'Denied request had side effects'
Assert-Throws { Invoke-Request ([pscustomobject]@{action='uwf';token='fake';enable=$false}) } 'Fake token accepted'
$script:TokenUntil = (Get-Date).AddSeconds(-1)
Assert-Throws { Invoke-Request ([pscustomobject]@{action='reboot';token=$pinToken}) } 'Expired token accepted'
$script:TokenUntil = (Get-Date).AddMinutes(1)
$answer = Invoke-Request ([pscustomobject]@{action='auth';user='test';password='wrong'})
Assert (-not $answer.ok -and $script:TokenRole -eq 'pin' -and $script:Token -eq $pinToken) 'Bad Windows password elevated or lost PIN session'
$null = Invoke-Request ([pscustomobject]@{action='uwf';token=$pinToken;enable=$true})
Assert ($script:LastUwf -eq $true -and $script:Reboots -eq 1) 'PIN could not enable UWF'
$null = Invoke-Request ([pscustomobject]@{action='reboot';token=$pinToken})
Assert ($script:Reboots -eq 2) 'PIN could not reboot'
$script:Protected = $false
$null = Invoke-Request ([pscustomobject]@{action='update';token=$pinToken})
Assert ($script:Updates -eq 1) 'PIN could not update an already unprotected PC'
[SimraceAgentNative]::Allowed = $true
$admin = Invoke-Request ([pscustomobject]@{action='auth';user='test';password='valid'})
Assert ($admin.ok -and $script:TokenRole -eq 'admin' -and $admin.token -ne $pinToken) 'Windows login did not elevate'
Assert-Throws { Invoke-Request ([pscustomobject]@{action='reboot';token=$pinToken}) } 'Old PIN token still works'
$null = Invoke-Request ([pscustomobject]@{action='uwf';token=$admin.token;enable=$false})
Assert ($script:LastUwf -eq $false -and $script:Reboots -eq 3) 'Windows authorization could not disable UWF'
Assert-Throws { Invoke-Request ([pscustomobject]@{action='logout';token='fake'}) } 'Unauthenticated logout accepted'
$null = Invoke-Request ([pscustomobject]@{action='logout';token=$admin.token})
Assert (-not $script:Token -and -not $script:TokenRole) 'Logout did not revoke access'
Assert (-not ($script:Logs -match [regex]::Escape($pin))) 'PIN leaked to logs'
'PASS: PIN verifier, invalid input, lockout, scoped tokens, UWF and SYSTEM-window guards, no denied side effects, token expiry, Windows elevation, logout'

# UI flow uses extracted service functions and lightweight controls instead of WPF.
Import-TestFunctions 'SimraceLauncher.ps1' @('Set-AdminPage','Set-AdminAuthMode','Show-WindowsAdminLogin','Submit-AdminLogin','Show-AdminNote','Invoke-AdminPending','Open-AdminWindow','Open-TaskManager')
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
    return Invoke-Request ([pscustomobject]$Request)
}
function Set-UwfDisplay($State) { }
function Show-Waiting($Title,$Text,$Extra) { $script:WaitingTitle=$Title }
function Get-DefaultAdminName { 'test' }
$AdminUserInput.Text='test'
$script:AdminAfterAuth=$null
$script:AdminToken=$null
$script:UpdateAvailable=$false
Set-AdminAuthMode 'pin'
Assert ($PasswordInput.MaxLength -eq 4 -and $AdminUserBox.Visibility -eq 'Collapsed' -and $BtnLayout.Visibility -eq 'Collapsed') 'PIN form layout incorrect'
$PasswordInput.Password=$pin
Submit-AdminLogin
Assert ($AdminMenu.Visibility -eq 'Visible' -and $script:AdminToken -and $script:TokenRole -eq 'pin' -and -not $PasswordInput.Password) 'PIN UI login failed'
$script:AdminPending='uwf-off'
Invoke-AdminPending
Assert ($script:AdminAfterAuth.Kind -eq 'pending' -and $AdminLogin.Visibility -eq 'Visible' -and $script:AdminAuthMode -eq 'windows' -and $PasswordInput.MaxLength -eq 0 -and $AdminUserBox.Visibility -eq 'Visible') 'UWF did not ask for Windows credentials'
[SimraceAgentNative]::Allowed=$false
$PasswordInput.Password='wrong'
$beforeUwf=$script:UwfCalls
Submit-AdminLogin
Assert ($TxtAdminError.Visibility -eq 'Visible' -and $script:AdminAfterAuth.Kind -eq 'pending' -and $script:UwfCalls -eq $beforeUwf -and $script:TokenRole -eq 'pin') 'Wrong Windows password resumed action'
$ui=[System.Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'SimraceLauncher.ps1'),[ref]$null,[ref]$null)
$click=$ui.Find({param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $n.Expression.Extent.Text -eq '$BtnAdminAuthMode' -and $n.Member.Extent.Text -eq 'Add_Click'},$true)
Assert ($null -ne $click) 'Missing auth mode handler'
& ([scriptblock]::Create($click.Arguments[0].ScriptBlock.Extent.Text.TrimStart('{').TrimEnd('}')))
Assert (-not $script:AdminAfterAuth -and $AdminMenu.Visibility -eq 'Visible' -and $script:AdminToken) 'Cancel lost PIN session or retained pending action'
Invoke-AdminPending
[SimraceAgentNative]::Allowed=$true
$PasswordInput.Password='valid'
Submit-AdminLogin
Assert ($script:UwfCalls -eq ($beforeUwf+1) -and $script:LastUwf -eq $false -and $AdminPanel.Visibility -eq 'Collapsed' -and -not $script:AdminAfterAuth) 'Successful Windows login did not resume pending action'
$script:AdminToken=$null
$script:AgentUnavailable=$true
Set-AdminAuthMode 'pin'
Set-AdminPage 'login'
$PasswordInput.Password=$pin
Submit-AdminLogin
Assert (-not $script:AdminToken -and $AdminLogin.Visibility -eq 'Visible' -and $TxtAdminError.Visibility -eq 'Visible') 'PIN accepted without agent'
$script:AgentUnavailable=$false
'PASS: PIN UI login, credential clearing, UWF escalation, bad Windows password, cancel back to PIN menu, successful continuation, unavailable agent denial'
