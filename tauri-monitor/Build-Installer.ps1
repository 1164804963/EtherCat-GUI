param([string]$TauriCliScript)

$ErrorActionPreference = 'Stop'
$repository = Split-Path -Parent $PSScriptRoot
$buildDirectory = Join-Path $repository 'dist/TauriInstallerBuild'
$releaseDirectory = Join-Path $repository 'dist/TauriInstaller'
$target = 'x86_64-pc-windows-msvc'
$config = Join-Path $PSScriptRoot 'src-tauri/tauri.installer.conf.json'

if ($TauriCliScript) {
    $TauriCliScript = (Resolve-Path -LiteralPath $TauriCliScript).Path
}

& (Join-Path $repository 'Build.ps1') -OutputDirectory $buildDirectory

$upstreamTemplate = Join-Path $buildDirectory 'tauri-nsis-2.12.5.upstream.nsi'
if (!(Test-Path -LiteralPath $upstreamTemplate)) {
    $templateUrl = 'https://raw.githubusercontent.com/tauri-apps/tauri/tauri-cli-v2.12.5/crates/tauri-bundler/src/bundle/windows/nsis/installer.nsi'
    Invoke-WebRequest -Uri $templateUrl -OutFile $upstreamTemplate -TimeoutSec 60
}
if ((Get-FileHash -LiteralPath $upstreamTemplate).Hash -ne 'D00089D3B1A2C4A30D7B6E098079100CB8F25E980F84D4515ACA4597B95E967D') {
    throw "Unexpected Tauri NSIS template checksum. Remove '$upstreamTemplate' to download it again."
}

# Use an ASCII directory in both the browse dialog and the current-user default.
# Keep Tauri's restore logic for existing installations and explicit /D paths.
$template = [IO.File]::ReadAllText($upstreamTemplate)
$template = $template.Replace('placeholder\${PRODUCTNAME}', 'placeholder\EtherCATBench')
$template = $template.Replace('$LOCALAPPDATA\${PRODUCTNAME}', '$LOCALAPPDATA\EtherCATBench')
[IO.File]::WriteAllText((Join-Path $buildDirectory 'installer.nsi'), $template)

Push-Location -LiteralPath $PSScriptRoot
try {
    $arguments = @('build', '--target', $target, '--config', $config, '--', '--locked')
    if ($TauriCliScript) {
        & node $TauriCliScript @arguments
    } else {
        & cargo tauri @arguments
    }
    if ($LASTEXITCODE -ne 0) { throw "Tauri installer build failed ($LASTEXITCODE)." }

    $manifest = Join-Path $PSScriptRoot 'src-tauri/Cargo.toml'
    $metadata = & cargo metadata --locked --no-deps --format-version 1 --manifest-path $manifest
    if ($LASTEXITCODE -ne 0) { throw 'Could not locate the Cargo build output.' }
    $targetDirectory = ($metadata | ConvertFrom-Json).target_directory
    $appConfig = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'src-tauri/tauri.conf.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $bundleDirectory = Join-Path $targetDirectory "$target/release/bundle/nsis"
    $bundle = Join-Path $bundleDirectory "$($appConfig.productName)_$($appConfig.version)_x64-setup.exe"
    $destination = Join-Path $releaseDirectory "EtherCAT-Bench-$($appConfig.version)-x64-Dependency-Setup.exe"
    New-Item -ItemType Directory -Path $releaseDirectory -Force | Out-Null
    Copy-Item -LiteralPath $bundle -Destination $destination -Force
    # Generate the one-file Npcap launcher from the same PowerShell source.
    $launcher = @'
@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "ETHERCAT_NPCAP_LAUNCHER=%~f0"
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -Command "$lines = @(Get-Content -LiteralPath $env:ETHERCAT_NPCAP_LAUNCHER -Encoding UTF8); $marker = [Array]::IndexOf($lines, '# BEGIN NPCAP INSTALL SCRIPT'); if ($marker -lt 0) { exit 1 }; & ([ScriptBlock]::Create(($lines | Select-Object -Skip ($marker + 1)) -join [Environment]::NewLine))"
set "NPCAP_EXIT=%ERRORLEVEL%"
if not "%NPCAP_EXIT%"=="0" pause
exit /b %NPCAP_EXIT%
# BEGIN NPCAP INSTALL SCRIPT
'@
    $npcapScript = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Install-Npcap.ps1'))
    $launcherText = ($launcher.TrimEnd() + "`n" + $npcapScript) -replace "`r?`n", "`r`n"
    [IO.File]::WriteAllText((Join-Path $releaseDirectory 'Install-Npcap.cmd'), $launcherText, [Text.UTF8Encoding]::new($false))
    Get-Item -LiteralPath $destination
} finally {
    Pop-Location
}
