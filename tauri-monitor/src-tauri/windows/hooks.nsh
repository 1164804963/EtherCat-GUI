!include "LogicLib.nsh"
!include "x64.nsh"

!define NPCAP_SETUP_FILE "npcap-1.90.exe"
!define NPCAP_SETUP_URL "https://npcap.com/dist/${NPCAP_SETUP_FILE}"
!define NPCAP_SETUP_SHA256 "682B57E1C05EF375931975C9D6DED40888F4BFDF9F4B11571E654F962F1199B6"

Function CheckNpcap
  Push $0
  Push $1
  StrCpy $0 "0"
  ReadRegStr $1 HKLM "SYSTEM\CurrentControlSet\Services\npcap" "ImagePath"
  ${If} $1 != ""
    ${DisableX64FSRedirection}
    ${If} ${FileExists} "$WINDIR\System32\Npcap\wpcap.dll"
    ${AndIf} ${FileExists} "$WINDIR\System32\Npcap\Packet.dll"
      StrCpy $0 "1"
    ${EndIf}
    ${EnableX64FSRedirection}
  ${EndIf}
  Pop $1
  Exch $0
FunctionEnd

Function InstallNpcap
  Push $0
  InitPluginsDir
  System::Call 'kernel32::SetEnvironmentVariableW(w "ETHERCAT_NPCAP_INSTALLER", w "$PLUGINSDIR\${NPCAP_SETUP_FILE}")'
  DetailPrint "正在从 Npcap 官网下载安装程序…"
  nsExec::ExecToLog '"$SYSDIR\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -Command "$$ErrorActionPreference = $\'Stop$\'; try { $$p = $$env:ETHERCAT_NPCAP_INSTALLER; Invoke-WebRequest -UseBasicParsing -Uri $\'${NPCAP_SETUP_URL}$\' -OutFile $$p -TimeoutSec 90; $$sha256 = [Security.Cryptography.SHA256]::Create(); try { $$hash = [BitConverter]::ToString($$sha256.ComputeHash([IO.File]::ReadAllBytes($$p))).Replace($\'-$\', $\'$\') } finally { $$sha256.Dispose() }; if ($$hash -ne $\'${NPCAP_SETUP_SHA256}$\') { throw $\'Npcap SHA-256 mismatch$\' }; exit (Start-Process -FilePath $$p -Verb RunAs -Wait -PassThru).ExitCode } catch { Write-Error -ErrorAction Continue $$_; exit 2 }"'
  Pop $0
  System::Call 'kernel32::SetEnvironmentVariableW(w "ETHERCAT_NPCAP_INSTALLER", p 0)'
  Delete "$PLUGINSDIR\${NPCAP_SETUP_FILE}"
  Exch $0
FunctionEnd

!macro NSIS_HOOK_PREINSTALL
  Push $0
  Call CheckNpcap
  Pop $0
  ${If} $0 != "1"
    IfSilent npcap_required
    Call InstallNpcap
    Pop $0
    ${If} $0 == "3010"
      MessageBox MB_OK|MB_ICONINFORMATION "Npcap 需要重启。请重启电脑后重新运行此安装包。"
      Pop $0
      SetErrorLevel 3010
      Quit
    ${EndIf}
    ${If} $0 == "0"
      Call CheckNpcap
      Pop $0
      StrCmp $0 "1" npcap_done
    ${EndIf}
    MessageBox MB_YESNO|MB_ICONQUESTION "未完成 Npcap 自动安装。是否打开官网手动安装？" IDNO npcap_required
    ExecShell "open" "https://npcap.com/#download"
  npcap_retry:
    MessageBox MB_RETRYCANCEL|MB_ICONINFORMATION "安装 Npcap 后点击「重试」。若安装器要求重启，请重启后再运行此安装包。" IDCANCEL npcap_required
    Call CheckNpcap
    Pop $0
    StrCmp $0 "1" npcap_done
    Goto npcap_retry
  npcap_required:
    DetailPrint "Npcap 尚未安装。"
    Pop $0
    SetErrorLevel 2
    Quit
  ${EndIf}
  npcap_done:
  Pop $0
!macroend
