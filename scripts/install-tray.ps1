# StickTracker for Windows (tray app) installer.
#   irm https://raw.githubusercontent.com/yxod/iqos_cli/main/scripts/install-tray.ps1 | iex
# Installs to %LOCALAPPDATA%\StickTracker, adds a Start menu shortcut and starts the app.
# Option: $env:IQOS_CLI_VERSION = "v1.0.0"
$ErrorActionPreference = "Stop"
$Repo = "yxod/iqos_cli"
$Version = if ($env:IQOS_CLI_VERSION) { $env:IQOS_CLI_VERSION } else { "latest" }
$Asset = "StickTracker-windows-x86_64.zip"
$Base = if ($Version -eq "latest") { "https://github.com/$Repo/releases/latest/download" } else { "https://github.com/$Repo/releases/download/$Version" }
$Dir = Join-Path $env:LOCALAPPDATA "StickTracker"

$Tmp = Join-Path ([IO.Path]::GetTempPath()) ("sticktracker_" + [Guid]::NewGuid())
New-Item -ItemType Directory -Force $Tmp | Out-Null
try {
    Write-Host "Downloading $Asset ($Version)..."
    Invoke-WebRequest "$Base/$Asset" -OutFile "$Tmp\$Asset" -UseBasicParsing
    try {
        Invoke-WebRequest "$Base/SHA256SUMS.txt" -OutFile "$Tmp\SHA256SUMS.txt" -UseBasicParsing
        $line = Select-String -Path "$Tmp\SHA256SUMS.txt" -Pattern " $Asset$" | Select-Object -First 1
        if ($line) {
            $expected = ($line.Line -split '\s+')[0]
            $actual = (Get-FileHash "$Tmp\$Asset" -Algorithm SHA256).Hash.ToLower()
            if ($expected -ne $actual) { throw "Checksum mismatch for $Asset" }
        }
    } catch [System.Net.WebException] { }
    Get-Process StickTracker -ErrorAction SilentlyContinue | Stop-Process -Force
    Expand-Archive "$Tmp\$Asset" -DestinationPath "$Tmp\pkg" -Force
    New-Item -ItemType Directory -Force $Dir | Out-Null
    Copy-Item "$Tmp\pkg\*" $Dir -Force
    $Exe = Join-Path $Dir "StickTracker.exe"
    Unblock-File $Exe
    $Shortcut = Join-Path ([Environment]::GetFolderPath("Programs")) "StickTracker.lnk"
    $s = (New-Object -ComObject WScript.Shell).CreateShortcut($Shortcut)
    $s.TargetPath = $Exe; $s.WorkingDirectory = $Dir; $s.Save()
    Start-Process $Exe
    Write-Host "Installed: $Exe — look for the icon in the notification area (^)."
} finally {
    Remove-Item -Recurse -Force $Tmp
}
