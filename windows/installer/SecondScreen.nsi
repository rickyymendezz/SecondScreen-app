; Builds the installer: makensis SecondScreen.nsi, with SecondScreen.exe one folder up.
Unicode true
ManifestDPIAware true
RequestExecutionLevel admin   ; Windows allows display drivers only with administrator rights
SetCompressor /SOLID lzma

!include MUI2.nsh
!include x64.nsh
!include WinVer.nsh
!include LogicLib.nsh
!include FileFunc.nsh

!define NAME "SecondScreen"
!define VERSION "1.1.2"
!define UNINSTALL "Software\Microsoft\Windows\CurrentVersion\Uninstall\${NAME}"
!define DRIVER "SOFTWARE\MikeTheTech\VirtualDisplayDriver"

Name "${NAME}"
OutFile "SecondScreen-${VERSION}-Setup.exe"
InstallDir "$PROGRAMFILES64\${NAME}"
BrandingText "${NAME} ${VERSION}"
VIProductVersion "${VERSION}.0"
VIAddVersionKey ProductName "${NAME}"
VIAddVersionKey FileDescription "${NAME} Setup"
VIAddVersionKey FileVersion "${VERSION}"
VIAddVersionKey ProductVersion "${VERSION}"
VIAddVersionKey LegalCopyright ""

!define MUI_ICON "..\icon.ico"
!define MUI_UNICON "..\icon.ico"
!define MUI_WELCOMEFINISHPAGE_BITMAP "side.bmp"
!define MUI_UNWELCOMEFINISHPAGE_BITMAP "side.bmp"
!define MUI_ABORTWARNING
!define MUI_WELCOMEPAGE_TITLE "Install ${NAME}"
!define MUI_WELCOMEPAGE_TEXT "${NAME} makes your iPad a touch screen for this PC, over a USB-C cable.$\r$\n$\r$\nTo find the iPad, it needs the free Apple Devices app from the Microsoft Store."
!define MUI_COMPONENTSPAGE_SMALLDESC
!define MUI_FINISHPAGE_TITLE "${NAME} is installed"
!define MUI_FINISHPAGE_TEXT "Connect the iPad with a USB-C cable and open ${NAME} on it."
!define MUI_FINISHPAGE_RUN
!define MUI_FINISHPAGE_RUN_TEXT "Open ${NAME}"
!define MUI_FINISHPAGE_RUN_FUNCTION openProgram

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_COMPONENTS
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Function .onInit
	${IfNot} ${RunningX64}
	${OrIf} ${IsNativeARM64}
	${OrIfNot} ${AtLeastWin10}
		MessageBox MB_ICONSTOP "${NAME} needs 64-bit Windows 10 or 11 on an Intel or AMD processor." /SD IDOK
		Abort
	${EndIf}
	SetRegView 64
	SetShellVarContext all
FunctionEnd

Function un.onInit
	SetRegView 64
	SetShellVarContext all
FunctionEnd

; Through Explorer, so that the program doesn't get the installer's administrator rights.
Function openProgram
	Exec '"$WINDIR\explorer.exe" "$INSTDIR\SecondScreen.exe"'
FunctionEnd

Section "${NAME}" sectionProgram
	SectionIn RO
	SetOutPath "$INSTDIR"
	; An older SecondScreen may still be open. This also asks the ones that weren't installed.
	SetOverwrite on
	File /oname=SecondScreen.new.exe "..\SecondScreen.exe"
	ExecWait '"$INSTDIR\SecondScreen.new.exe" -quit' $0
	ClearErrors
	${If} $0 != 0
		SetErrors
	${Else}
		Delete "$INSTDIR\SecondScreen.exe"
		Rename "$INSTDIR\SecondScreen.new.exe" "$INSTDIR\SecondScreen.exe"
	${EndIf}
	${If} ${Errors}
		Delete "$INSTDIR\SecondScreen.new.exe"
		MessageBox MB_ICONSTOP "${NAME} is still open. Quit it from its icon next to the clock, then run this installer again." /SD IDOK
		SetErrorLevel 2
		Abort "${NAME} is still open."
	${EndIf}
	File /oname=LICENSE.txt "..\..\LICENSE"
	File "..\NOTICES.txt"
	CreateShortcut "$SMPROGRAMS\${NAME}.lnk" "$INSTDIR\SecondScreen.exe"
	WriteUninstaller "$INSTDIR\Uninstall.exe"
	WriteRegStr HKLM "${UNINSTALL}" "DisplayName" "${NAME}"
	WriteRegStr HKLM "${UNINSTALL}" "DisplayVersion" "${VERSION}"
	WriteRegStr HKLM "${UNINSTALL}" "DisplayIcon" "$INSTDIR\SecondScreen.exe"
	WriteRegStr HKLM "${UNINSTALL}" "InstallLocation" "$INSTDIR"
	WriteRegStr HKLM "${UNINSTALL}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
	WriteRegStr HKLM "${UNINSTALL}" "QuietUninstallString" '"$INSTDIR\Uninstall.exe" /S'
	WriteRegDWORD HKLM "${UNINSTALL}" "NoModify" 1
	WriteRegDWORD HKLM "${UNINSTALL}" "NoRepair" 1
SectionEnd

Section "Extra screen (display driver)" sectionDriver
	${If} ${FileExists} "$INSTDIR\driver-installed"
		DetailPrint "The display driver is already installed."
		Goto done
	${EndIf}
	; The driver reads its settings as it starts, so they have to be there first.
	; The settings of someone who already uses this driver stay as they are.
	ReadRegStr $1 HKLM "${DRIVER}" "VDDPATH"
	SetOutPath "$INSTDIR\display"
	File "display\MttVDD.dll"
	File "display\MttVDD.inf"
	File "display\mttvdd.cat"
	File "display\LICENSE.txt"
	StrCpy $2 0
	${If} $1 == ""
	${AndIfNot} ${FileExists} "C:\VirtualDisplayDriver\vdd_settings.xml"
		File "display\vdd_settings.xml"
		WriteRegStr HKLM "${DRIVER}" "VDDPATH" "$INSTDIR\display"
		StrCpy $2 1
	${EndIf}
	DetailPrint "Installing the display driver. Windows may ask whether you trust it."
	ExecWait '"$INSTDIR\SecondScreen.exe" -install-driver "$INSTDIR\display\MttVDD.inf"' $0
	${If} $0 == 0
	${OrIf} $0 == 3010
		FileOpen $3 "$INSTDIR\driver-installed" w
		FileClose $3
		${If} $0 == 3010
			SetRebootFlag true
		${EndIf}
	${Else}
		${If} $2 == 1
			DeleteRegValue HKLM "${DRIVER}" "VDDPATH"
			DeleteRegKey /ifempty HKLM "${DRIVER}"
			DeleteRegKey /ifempty HKLM "SOFTWARE\MikeTheTech"
		${EndIf}
		SetOutPath "$INSTDIR"
		Delete "$INSTDIR\display\MttVDD.dll"
		Delete "$INSTDIR\display\MttVDD.inf"
		Delete "$INSTDIR\display\mttvdd.cat"
		Delete "$INSTDIR\display\LICENSE.txt"
		${If} $2 == 1
			Delete "$INSTDIR\display\vdd_settings.xml"
		${EndIf}
		RMDir "$INSTDIR\display"
		${If} $0 == 183
			DetailPrint "This PC already has the display driver. It stays as it is."
		${Else}
			DetailPrint "The display driver wasn't installed (code $0)."
			MessageBox MB_ICONINFORMATION "The display driver wasn't installed (code $0).$\r$\n$\r$\nMirror works without it. For Extend, run this installer again." /SD IDOK
		${EndIf}
	${EndIf}
	done:
SectionEnd

!insertmacro MUI_FUNCTION_DESCRIPTION_BEGIN
	!insertmacro MUI_DESCRIPTION_TEXT ${sectionProgram} "The program itself. It shows this PC's screen on the iPad."
	!insertmacro MUI_DESCRIPTION_TEXT ${sectionDriver} "Lets the iPad be an extra screen. Uses the open source Virtual Display Driver."
!insertmacro MUI_FUNCTION_DESCRIPTION_END

Section "Uninstall"
	ExecWait '"$INSTDIR\SecondScreen.exe" -quit' $0
	${If} $0 != 0
		MessageBox MB_ICONSTOP "${NAME} is still open. Quit it from its icon next to the clock, then try again." /SD IDOK
		SetErrorLevel 2
		Abort "${NAME} is still open."
	${EndIf}
	${If} ${FileExists} "$INSTDIR\driver-installed"
		ExecWait '"$INSTDIR\SecondScreen.exe" -remove-driver' $0
		${If} $0 == 3010
			SetRebootFlag true
		${ElseIf} $0 != 0
			MessageBox MB_ICONEXCLAMATION "Windows couldn't remove the display driver (code $0). You can remove Virtual Display Driver in Device Manager." /SD IDOK
		${EndIf}
		ReadRegStr $1 HKLM "${DRIVER}" "VDDPATH"
		${If} $1 == "$INSTDIR\display"
			DeleteRegValue HKLM "${DRIVER}" "VDDPATH"
			DeleteRegKey /ifempty HKLM "${DRIVER}"
			DeleteRegKey /ifempty HKLM "SOFTWARE\MikeTheTech"
		${EndIf}
		Delete "$INSTDIR\driver-installed"
	${EndIf}
	Delete "$INSTDIR\display\MttVDD.dll"
	Delete "$INSTDIR\display\MttVDD.inf"
	Delete "$INSTDIR\display\mttvdd.cat"
	Delete "$INSTDIR\display\LICENSE.txt"
	Delete "$INSTDIR\display\vdd_settings.xml"
	RMDir "$INSTDIR\display"
	Delete "$INSTDIR\SecondScreen.exe"
	Delete "$INSTDIR\LICENSE.txt"
	Delete "$INSTDIR\NOTICES.txt"
	Delete "$INSTDIR\Uninstall.exe"
	RMDir "$INSTDIR"
	Delete "$SMPROGRAMS\${NAME}.lnk"
	DeleteRegKey HKLM "${UNINSTALL}"
SectionEnd
