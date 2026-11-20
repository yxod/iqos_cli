# iqos_cli installer for Windows.
#   irm https://raw.githubusercontent.com/yxod/iqos_cli/main/scripts/install.ps1 | iex
# Options: $env:IQOS_CLI_VERSION = "v1.0.0"; $env:IQOS_CLI_INSTALL_DIR = "C:\tools"
$ErrorActionPreference = "Stop"
$Repo = "yxod/iqos_cli"
$Version = if ($env:IQOS_CLI_VERSION) { $env:IQOS_CLI_VERSION } else { "latest" }
$Asset = "iqos_cli-windows-x86_64.zip"
$Base = if ($Version -eq "latest") { "https://github.com/$Repo/releases/latest/download" } else { "https://github.com/$Repo/releases/download/$Version" }
$Dir = if ($env:IQOS_CLI_INSTALL_DIR) { $env:IQOS_CLI_INSTALL_DIR } else { Join-Path $env:LOCALAPPDATA "iqos_cli" }

$Tmp = Join-Path ([IO.Path]::GetTempPath()) ("iqos_cli_" + [Guid]::NewGuid())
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
    Expand-Archive "$Tmp\$Asset" -DestinationPath "$Tmp\pkg" -Force
    New-Item -ItemType Directory -Force $Dir | Out-Null
    Copy-Item "$Tmp\pkg\iqos_cli.exe" $Dir -Force
    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    if (-not ($userPath -split ";" | Where-Object { $_ -eq $Dir })) {
        [Environment]::SetEnvironmentVariable("Path", "$userPath;$Dir", "User")
        Write-Host "Added $Dir to your PATH (open a new terminal)."
    }
    Write-Host "Installed: $Dir\iqos_cli.exe"
} finally {
    Remove-Item -Recurse -Force $Tmp
}
