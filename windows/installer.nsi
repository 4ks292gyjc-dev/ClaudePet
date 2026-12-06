; ClaudePet Windows installer. Installs per-user to %LOCALAPPDATA%\ClaudePet, no admin needed.
Unicode true
!include "MUI2.nsh"
!include "FileFunc.nsh"
!include "LogicLib.nsh"
!ifndef VERSION
  !define VERSION "0.0.0"
!endif

Name "ClaudePet ${VERSION}"
OutFile "../dist/ClaudePet-Setup.exe"
InstallDir "$LOCALAPPDATA\ClaudePet"
RequestExecutionLevel user
InstallDirRegKey HKCU "Software\ClaudePet" "InstallDir"
SetCompressor /SOLID lzma

!define UNINST_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\ClaudePet"
!define MUI_FINISHPAGE_RUN "$INSTDIR\ClaudePet.exe"
!define MUI_COMPONENTSPAGE_SMALLDESC

!insertmacro MUI_PAGE_COMPONENTS
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"
!insertmacro MUI_LANGUAGE "Korean"
!insertmacro MUI_LANGUAGE "Japanese"

Section "ClaudePet" SecMain
  SectionIn RO
  ; Stop a running copy so the exe can be replaced
  nsExec::Exec 'taskkill /IM ClaudePet.exe /F'
  SetOutPath "$INSTDIR"
  File "../dist/win/ClaudePet.exe"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
  CreateDirectory "$SMPROGRAMS\ClaudePet"
  CreateShortcut "$SMPROGRAMS\ClaudePet\ClaudePet.lnk" "$INSTDIR\ClaudePet.exe"
  CreateShortcut "$SMPROGRAMS\ClaudePet\ClaudePet Settings.lnk" "$INSTDIR\ClaudePet.exe" "--settings"
  CreateShortcut "$SMPROGRAMS\ClaudePet\Uninstall ClaudePet.lnk" "$INSTDIR\Uninstall.exe"
  WriteRegStr HKCU "Software\ClaudePet" "InstallDir" "$INSTDIR"
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayName" "ClaudePet"
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayIcon" "$INSTDIR\ClaudePet.exe"
  WriteRegStr HKCU "${UNINST_KEY}" "Publisher" "ClaudePet"
  WriteRegStr HKCU "${UNINST_KEY}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegDWORD HKCU "${UNINST_KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINST_KEY}" "NoRepair" 1
SectionEnd

Section "React to Claude Code (adds hooks)" SecHooks
  ; Adds hooks to ~/.claude/settings.json (original backed up to settings.json.bak-claudepet)
  ExecWait '"$INSTDIR\ClaudePet.exe" --install-hooks'
SectionEnd

Section "Start with Windows" SecStartup
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "ClaudePet" '"$INSTDIR\ClaudePet.exe"'
SectionEnd

!insertmacro MUI_FUNCTION_DESCRIPTION_BEGIN
  !insertmacro MUI_DESCRIPTION_TEXT ${SecMain} "The desktop pet itself."
  !insertmacro MUI_DESCRIPTION_TEXT ${SecHooks} "Lets the pet react when Claude Code is thinking, waiting for you, or done. Edits ~/.claude/settings.json (backed up first)."
  !insertmacro MUI_DESCRIPTION_TEXT ${SecStartup} "Launch ClaudePet when you sign in."
!insertmacro MUI_FUNCTION_DESCRIPTION_END

; Silent update from inside the app (/S /UPDATE): keep the user's earlier choices
; (hooks and start-with-Windows are already set or were declined), then restart the pet.
Function .onInit
  ${GetParameters} $0
  ClearErrors
  ${GetOptions} $0 "/UPDATE" $1
  ${IfNot} ${Errors}
    SectionSetFlags ${SecHooks} 0
    SectionSetFlags ${SecStartup} 0
  ${EndIf}
FunctionEnd

Section "-Relaunch"
  IfSilent 0 +2
    Exec '"$INSTDIR\ClaudePet.exe"'
SectionEnd

Section "Uninstall"
  nsExec::Exec 'taskkill /IM ClaudePet.exe /F'
  ExecWait '"$INSTDIR\ClaudePet.exe" --uninstall-hooks'
  DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "ClaudePet"
  Delete "$INSTDIR\ClaudePet.exe"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
  Delete "$SMPROGRAMS\ClaudePet\*.lnk"
  RMDir "$SMPROGRAMS\ClaudePet"
  DeleteRegKey HKCU "${UNINST_KEY}"
  DeleteRegKey HKCU "Software\ClaudePet"
SectionEnd
