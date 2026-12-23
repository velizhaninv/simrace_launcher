# Resolve the configured local player's profile, even in an elevated process.
function Get-PlayerDesktop([string]$GuestUser) {
    if (!$GuestUser) { return }
    try {
        $account = [Security.Principal.NTAccount]::new($env:COMPUTERNAME, ($GuestUser -split '\\')[-1])
        $sid = $account.Translate([Security.Principal.SecurityIdentifier]).Value
        $profileKey = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$sid"
        $homeDir = (Get-ItemProperty -LiteralPath $profileKey -ErrorAction Stop).ProfileImagePath
        if (!$homeDir) { return }
        $shell = "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Explorer\Shell Folders"
        $desktop = (Get-ItemProperty -LiteralPath $shell -ErrorAction SilentlyContinue).Desktop
        foreach ($path in @($desktop, (Join-Path $homeDir 'Desktop'))) {
            if ($path -match '^[A-Za-z]:\\' -and [IO.Directory]::Exists($path)) { return $path }
        }
    } catch { return }
}

function Set-PlayerDialog($Dialog, [string]$GuestUser, [string]$Library) {
    $places = @((Get-PlayerDesktop $GuestUser), $Library, "$env:PUBLIC\Desktop", "$env:PUBLIC\Documents") |
        Where-Object { $_ -and [IO.Directory]::Exists($_) } | Select-Object -Unique
    foreach ($path in $places) {
        $Dialog.CustomPlaces.Add([Microsoft.Win32.FileDialogCustomPlace]::new($path))
    }
    if ($places) { $Dialog.InitialDirectory = @($places)[0] }
}
