# Installs the official Npcap driver only when it is missing.
# Exit codes: 0 = ready, 1 = failed or cancelled, 3010 = restart required.
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

function Test-NpcapInstalled {
    $systemDirectory = if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
        Join-Path $env:WINDIR 'Sysnative'
    } else {
        Join-Path $env:WINDIR 'System32'
    }

    (Test-Path -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Services\npcap') -and
        (Test-Path -LiteralPath (Join-Path $systemDirectory 'Npcap\wpcap.dll') -PathType Leaf) -and
        (Test-Path -LiteralPath (Join-Path $systemDirectory 'Npcap\Packet.dll') -PathType Leaf)
}

if (Test-NpcapInstalled) {
    Write-Host '已检测到 Npcap，无需安装。'
    exit 0
}

# Keep the pinned release in sync with src-tauri/windows/hooks.nsh.
$downloadUrl = 'https://npcap.com/dist/npcap-1.90.exe'
$expectedHash = '682B57E1C05EF375931975C9D6DED40888F4BFDF9F4B11571E654F962F1199B6'
$downloadDirectory = Join-Path ([IO.Path]::GetTempPath()) ('EtherCATBench-Npcap-' + [Guid]::NewGuid().ToString('N'))
$installerPath = Join-Path $downloadDirectory 'npcap-1.90.exe'

try {
    New-Item -Path $downloadDirectory -ItemType Directory | Out-Null
    Write-Host '正在从 Npcap 官网下载安装器…'
    Invoke-WebRequest -UseBasicParsing -Uri $downloadUrl -OutFile $installerPath -TimeoutSec 90

    $sha256 = [Security.Cryptography.SHA256]::Create()
    try {
        $downloadHash = [BitConverter]::ToString($sha256.ComputeHash([IO.File]::ReadAllBytes($installerPath))).Replace('-', '')
    } finally {
        $sha256.Dispose()
    }
    if ($downloadHash -ne $expectedHash) {
        throw '安装器的 SHA-256 校验失败。'
    }

    Write-Host '校验通过。请在打开的 Npcap 向导中确认安装。'
    $installer = Start-Process -FilePath $installerPath -Verb RunAs -Wait -PassThru
    if ($installer.ExitCode -in 1641, 3010) {
        Write-Host 'Npcap 需要重启。请重启后再使用上位机。'
        exit 3010
    }
    if ($installer.ExitCode -ne 0 -or -not (Test-NpcapInstalled)) {
        throw "Npcap 尚未安装完成（安装器退出码 $($installer.ExitCode)）。"
    }

    Write-Host 'Npcap 安装完成。'
    exit 0
} catch {
    Write-Error -ErrorAction Continue "Npcap 安装未完成：$($_.Exception.Message)"
    exit 1
} finally {
    if (Test-Path -LiteralPath $installerPath -PathType Leaf) {
        Remove-Item -LiteralPath $installerPath -ErrorAction SilentlyContinue
    }
    if ((Test-Path -LiteralPath $downloadDirectory -PathType Container) -and
        -not (Get-ChildItem -LiteralPath $downloadDirectory -Force | Select-Object -First 1)) {
        Remove-Item -LiteralPath $downloadDirectory -ErrorAction SilentlyContinue
    }
}
