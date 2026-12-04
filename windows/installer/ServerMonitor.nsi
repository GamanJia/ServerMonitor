Unicode true
Name "ServerMonitor"
OutFile "${INSTALLER_PATH}"
InstallDir "$LOCALAPPDATA\Programs\ServerMonitor"
RequestExecutionLevel user
SetCompressor /SOLID lzma
CRCCheck force
VIProductVersion "${VERSION}.0"
VIAddVersionKey "ProductName" "ServerMonitor"
VIAddVersionKey "FileDescription" "ServerMonitor Setup"
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "ProductVersion" "${VERSION}"
VIAddVersionKey "LegalCopyright" "ServerMonitor contributors"

!include "MUI2.nsh"
!include "x64.nsh"

!ifdef ICON_FILE
  !define MUI_ICON "${ICON_FILE}"
  !define MUI_UNICON "${ICON_FILE}"
!endif

!define MUI_ABORTWARNING
!define MUI_FINISHPAGE_RUN "$INSTDIR\ServerMonitor.exe"
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"
!insertmacro MUI_LANGUAGE "SimpChinese"

!define UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\ServerMonitor"
LangString Windows64Required ${LANG_ENGLISH} "ServerMonitor requires 64-bit Windows."
LangString Windows64Required ${LANG_SIMPCHINESE} "ServerMonitor 需要 64 位 Windows。"
LangString CloseServerMonitor ${LANG_ENGLISH} "Close ServerMonitor before continuing."
LangString CloseServerMonitor ${LANG_SIMPCHINESE} "请关闭 ServerMonitor 后再继续。"

Function .onInit
  ${IfNot} ${RunningX64}
    MessageBox MB_ICONSTOP|MB_OK "$(Windows64Required)" /SD IDOK
    SetErrorLevel 1
    Quit
  ${EndIf}
  SetRegView 64
  StrCpy $INSTDIR "$LOCALAPPDATA\Programs\ServerMonitor"
  IfFileExists "$INSTDIR\ServerMonitor.exe" 0 done
  ClearErrors
  FileOpen $0 "$INSTDIR\ServerMonitor.exe" a
  IfErrors busy
  FileClose $0
  Goto done
busy:
  MessageBox MB_ICONSTOP|MB_OK "$(CloseServerMonitor)" /SD IDOK
  SetErrorLevel 1
  Quit
done:
FunctionEnd

Section
  SetShellVarContext current
  SetOutPath "$INSTDIR"
  File "${PUBLISH_DIR}/ServerMonitor.exe"
  File "${PUBLISH_DIR}/LICENSE.txt"
  File "${PUBLISH_DIR}/THIRD-PARTY-NOTICES.txt"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
  CreateShortCut "$SMPROGRAMS\ServerMonitor.lnk" "$INSTDIR\ServerMonitor.exe"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayName" "ServerMonitor"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "Publisher" "ServerMonitor contributors"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayIcon" "$INSTDIR\ServerMonitor.exe"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoRepair" 1
SectionEnd

Section "Uninstall"
  SetShellVarContext current
  SetRegView 64
  StrCpy $INSTDIR "$LOCALAPPDATA\Programs\ServerMonitor"
  ClearErrors
  Delete "$INSTDIR\ServerMonitor.exe"
  IfErrors busy
  Delete "$INSTDIR\LICENSE.txt"
  Delete "$INSTDIR\THIRD-PARTY-NOTICES.txt"
  Delete "$INSTDIR\Uninstall.exe"
  Delete "$SMPROGRAMS\ServerMonitor.lnk"
  DeleteRegKey HKCU "${UNINSTALL_KEY}"
  RMDir "$INSTDIR"
  Goto done
busy:
  MessageBox MB_ICONSTOP|MB_OK "$(CloseServerMonitor)" /SD IDOK
  SetErrorLevel 1
  Quit
done:
SectionEnd
