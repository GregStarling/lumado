Unicode true
; Keep this file ASCII. scripts/installer.cjs supplies VERSION and SETUP.
!ifdef LUMADO_SIGNED
  !define PRODUCT "Lumado"
  !define INTRO "Install Lumado for your account."
  OutFile "../dist/signed-pending/${SETUP}"
  !define PAYLOAD "windows-x64-signed"
  !uninstfinalize 'node signing.cjs uninstaller "%1"' = 0
!else
  !define PRODUCT "Lumado (Windows preview)"
  !define INTRO "Install this private preview for your account."
  OutFile "../dist/${SETUP}"
  !define PAYLOAD "windows-x64"
!endif
Name "${PRODUCT}"
RequestExecutionLevel user
InstallDir "$LOCALAPPDATA\Programs\Lumado"
Icon "../dist/Lumado.ico"
UninstallIcon "../dist/Lumado.ico"
SetCompressor zlib
ShowInstDetails show
!include "x64.nsh"
!include "LogicLib.nsh"
!include "MUI2.nsh"
!define MUI_WELCOMEPAGE_TITLE "Lumado for Windows"
!define MUI_WELCOMEPAGE_TEXT "${INTRO} Quit Lumado before updating. Existing captures and settings stay on this PC."
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_INSTFILES
!define MUI_FINISHPAGE_RUN "$INSTDIR\Lumado.exe"
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Function .onInit
  StrCpy $INSTDIR "$LOCALAPPDATA\Programs\Lumado"
  ${IfNot} ${RunningX64}
    MessageBox MB_OK "Lumado requires 64-bit Windows."
    Abort
  ${EndIf}
FunctionEnd
!define Key "Software\Microsoft\Windows\CurrentVersion\Uninstall\Lumado"
Section
  SetShellVarContext current
  IfFileExists "$INSTDIR\Lumado.exe" 0 install
  ClearErrors
  FileOpen $0 "$INSTDIR\Lumado.exe" a
  IfErrors inuse
  FileClose $0
  Goto install
  inuse:
    MessageBox MB_OK "Quit Lumado from its tray menu before installing the update."
    Abort
  install:
  SetOutPath "$INSTDIR"
  File /r "../dist/${PAYLOAD}/*"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
  CreateShortcut "$SMPROGRAMS\Lumado.lnk" "$INSTDIR\Lumado.exe"
  WriteRegStr HKCU "Software\Classes\Applications\Lumado.exe\SupportedTypes" ".png" ""
  WriteRegStr HKCU "Software\Classes\Applications\Lumado.exe\SupportedTypes" ".jpg" ""
  WriteRegStr HKCU "Software\Classes\Applications\Lumado.exe\SupportedTypes" ".jpeg" ""
  WriteRegStr HKCU "Software\Classes\Applications\Lumado.exe\SupportedTypes" ".bmp" ""
  WriteRegStr HKCU "Software\Classes\Applications\Lumado.exe\SupportedTypes" ".tif" ""
  WriteRegStr HKCU "Software\Classes\Applications\Lumado.exe\SupportedTypes" ".tiff" ""
  WriteRegStr HKCU "Software\Classes\Applications\Lumado.exe\SupportedTypes" ".heic" ""
  WriteRegStr HKCU "Software\Classes\Applications\Lumado.exe\SupportedTypes" ".webp" ""
  WriteRegStr HKCU "Software\Classes\Applications\Lumado.exe\SupportedTypes" ".gif" ""
  WriteRegStr HKCU "Software\Classes\Applications\Lumado.exe\SupportedTypes" ".mov" ""
  WriteRegStr HKCU "Software\Classes\Applications\Lumado.exe\SupportedTypes" ".mp4" ""
  WriteRegStr HKCU "Software\Classes\Applications\Lumado.exe\shell\open\command" "" '"$INSTDIR\Lumado.exe" "%1"'
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\Lumado" "DisplayName" "${PRODUCT}"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\Lumado" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\Lumado" "Publisher" "Active Brains LLC"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\Lumado" "DisplayIcon" "$INSTDIR\Lumado.exe"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\Lumado" "UninstallString" '"$INSTDIR\Uninstall.exe"'
SectionEnd
Section "Uninstall"
  SetShellVarContext current
  IfFileExists "$INSTDIR\Lumado.exe" 0 uninstall
  ClearErrors
  FileOpen $0 "$INSTDIR\Lumado.exe" a
  IfErrors inuse
  FileClose $0
  Goto uninstall
  inuse:
    MessageBox MB_OK "Quit Lumado from its tray menu before uninstalling."
    Abort
  uninstall:
  Delete "$SMPROGRAMS\Lumado.lnk"
  DeleteRegKey HKCU "Software\Classes\Applications\Lumado.exe"
  DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\Lumado"
  DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "Lumado"
  !include "../dist/remove.nsh"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
SectionEnd
