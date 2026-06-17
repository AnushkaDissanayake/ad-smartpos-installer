; ============================================================
;  AD SmartPOS Client Installer
;  Lightweight client app (~15MB) that connects to the POS server.
;  No PostgreSQL, no JRE, no backend -- just the Tauri desktop wrapper.
; ============================================================

#ifndef MyAppVersion
  #define MyAppVersion "1.2.2"
#endif

#define MyAppName       "AD SmartPOS Client"
#define MyAppPublisher  "CodeWiz Solutions"
#define MyAppExeName    "AD SmartPOS Client.exe"
#define BuildOutput     "..\build\output-client"

; ============================================================
[Setup]
AppId={{F8A3B2D1-9C4E-4F8A-B2D3-4C6B7E8F9A0C}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL=https://adsmartpos.com
AppSupportURL=https://adsmartpos.com/support

DefaultDirName={autopf}\AD-SmartPOS-Client
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=no

OutputDir=..\dist
OutputBaseFilename=AD-SmartPOS-Client-Setup-{#MyAppVersion}
#if FileExists("..\assets\app-icon.ico")
SetupIconFile=..\assets\app-icon.ico
#endif
UninstallDisplayIcon={app}\{#MyAppExeName}
UninstallDisplayName={#MyAppName} {#MyAppVersion}

Compression=lzma2/ultra64
SolidCompression=yes

WizardStyle=modern
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=commandline

VersionInfoVersion={#MyAppVersion}
VersionInfoCompany={#MyAppPublisher}
VersionInfoDescription={#MyAppName} Setup
VersionInfoProductName={#MyAppName}

AllowCancelDuringInstall=no
CloseApplications=yes
MinVersion=10.0
ArchitecturesAllowed=x64
ArchitecturesInstallIn64BitMode=x64

; ============================================================
[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

; ============================================================
[Tasks]
Name: "desktopicon"; Description: "Create a &desktop shortcut"; GroupDescription: "Additional icons:"
Name: "startupentry"; Description: "Start with &Windows"; GroupDescription: "Startup:"

; ============================================================
[Files]
Source: "{#BuildOutput}\{#MyAppExeName}"; DestDir: "{app}"; Flags: ignoreversion

; WebView2 runtime bootstrap (small downloader -- installs Edge WebView2 if missing)
Source: "{#BuildOutput}\WebView2Bootstrapper.exe"; DestDir: "{tmp}"; Flags: ignoreversion deleteafterinstall; Check: not WebView2IsInstalled

; ============================================================
[Icons]
Name: "{autodesktop}\{#MyAppName}";  Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon
Name: "{group}\{#MyAppName}";         Filename: "{app}\{#MyAppExeName}"
Name: "{group}\Uninstall {#MyAppName}"; Filename: "{uninstallexe}"

; ============================================================
[Registry]
Root: HKCU; Subkey: "SOFTWARE\AD-SmartPOS-Client"; ValueType: string; ValueName: "InstallDir"; ValueData: "{app}"; Flags: uninsdeletekey
Root: HKLM; Subkey: "SOFTWARE\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "AD SmartPOS Client"; ValueData: """{app}\{#MyAppExeName}"""; Tasks: startupentry; Flags: noerror

; ============================================================
[Run]
; Install WebView2 if missing
Filename: "{tmp}\WebView2Bootstrapper.exe"; Parameters: "/silent /install"; Flags: waituntilterminated runhidden; Check: not WebView2IsInstalled; StatusMsg: "Installing WebView2 runtime..."

; Launch after install
Filename: "{app}\{#MyAppExeName}"; Description: "Launch {#MyAppName} now"; Flags: nowait postinstall skipifsilent

; ============================================================
[UninstallRun]
Filename: "powershell.exe"; Parameters: "-Command ""Remove-Item 'C:\ProgramData\AD-SmartPOS-Client' -Recurse -Force -ErrorAction SilentlyContinue"""; Flags: runhidden waituntilterminated

; ============================================================
[Code]
function WebView2IsInstalled(): Boolean;
var
  Version: String;
begin
  Result := RegQueryStringValue(HKEY_LOCAL_MACHINE,
    'SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}',
    'pv', Version) and (Version <> '0.0.0.0') and (Version <> '');
  if not Result then
    Result := RegQueryStringValue(HKEY_CURRENT_USER,
      'SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}',
      'pv', Version) and (Version <> '0.0.0.0') and (Version <> '');
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  if CurPageID = wpFinished then
    WizardForm.FinishedLabel.Caption :=
      'AD SmartPOS Client has been installed!' + #13#10 + #13#10 +
      'When you launch the app for the first time,' + #13#10 +
      'enter the IP address of your POS server.' + #13#10 + #13#10 +
      'Example: 192.168.1.10' + #13#10 + #13#10 +
      'You only need to do this once.';
end;
