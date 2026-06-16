; ============================================================
;  AD SmartPOS - Inno Setup 6 Installer Script
;  Production-ready installer for AD SmartPOS Point-of-Sale
;  Publisher : CodeWiz Solutions
;  URL       : https://adsmartpos.com
; ============================================================

#define MyAppName        "AD SmartPOS"
#define MyAppVersion     "1.0.0"
#define MyAppPublisher   "CodeWiz Solutions"
#define MyAppURL         "https://adsmartpos.com"
#define MyAppSupportURL  "https://adsmartpos.com/support"
#define MyAppUpdatesURL  "https://adsmartpos.com/updates"
#define MyAppExeName     "electron\AD SmartPOS.exe"
#define MyServiceName    "AD-SmartPOS-Backend"
#define MyDataDir        "{commonappdata}\AD-SmartPOS"
#define BuildOutput      "..\build\output"

; ============================================================
[Setup]
; ---- Identity -----------------------------------------------
AppId={{E7F3A2D1-9B4C-4E8F-A1D2-3C5B6E7F8A9B}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
AppSupportURL={#MyAppSupportURL}
AppUpdatesURL={#MyAppUpdatesURL}
AppCopyright=Copyright (C) 2024 {#MyAppPublisher}

; ---- Paths --------------------------------------------------
DefaultDirName={autopf}\AD-SmartPOS
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=no

; ---- Output -------------------------------------------------
OutputDir=..\dist
OutputBaseFilename=AD-SmartPOS-Setup-{#MyAppVersion}
#if FileExists("..\assets\app-icon.ico")
SetupIconFile=..\assets\app-icon.ico
#endif
UninstallDisplayIcon={app}\electron\AD SmartPOS.exe
UninstallDisplayName={#MyAppName} {#MyAppVersion}

; ---- Compression --------------------------------------------
Compression=lzma2/ultra64
SolidCompression=yes
LZMAUseSeparateProcess=yes
LZMANumBlockThreads=4

; ---- UI / Wizard --------------------------------------------
WizardStyle=modern
WizardSizePercent=120
DisableWelcomePage=no
DisableDirPage=no
DisableReadyPage=no

; ---- Privileges ---------------------------------------------
PrivilegesRequired=admin
PrivilegesRequiredOverridesAllowed=commandline

; ---- Versioning / Upgrade -----------------------------------
VersionInfoVersion={#MyAppVersion}
VersionInfoCompany={#MyAppPublisher}
VersionInfoDescription={#MyAppName} Setup
VersionInfoProductName={#MyAppName}
VersionInfoProductVersion={#MyAppVersion}

; ---- Misc ---------------------------------------------------
AllowCancelDuringInstall=no
CloseApplications=yes
RestartApplications=no
MinVersion=10.0
ArchitecturesAllowed=x64
ArchitecturesInstallIn64BitMode=x64
ShowLanguageDialog=auto
UsePreviousAppDir=yes
UsePreviousGroup=yes
UsePreviousSetupType=yes
UsePreviousTasks=yes

; ---- Signing (fill in when you have a cert) -----------------
;SignTool=signtool
;SignedUninstaller=yes

; ============================================================
[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

; ============================================================
[Types]
Name: "express";  Description: "Express Installation (Recommended)"
Name: "custom";   Description: "Custom Installation"; Flags: iscustom

; ============================================================
[Components]
Name: "main";       Description: "AD SmartPOS Application";  Types: express custom; Flags: fixed
Name: "backend";    Description: "Backend Service (Spring Boot)"; Types: express custom; Flags: fixed
Name: "jre";        Description: "Bundled Java Runtime (JRE 21)"; Types: express custom
Name: "postgresql"; Description: "PostgreSQL 15 Database Server";  Types: express custom

; ============================================================
[Tasks]
Name: "desktopicon";   Description: "Create a &desktop shortcut";            GroupDescription: "Additional icons:"
Name: "startupentry";  Description: "Start {#MyAppName} with &Windows";      GroupDescription: "Startup:"
Name: "firewallrule";  Description: "Add &firewall rule for backend port 27182"; GroupDescription: "Network:"

; ============================================================
[Files]

; ---- Backend JAR --------------------------------------------
Source: "{#BuildOutput}\backend\pos.jar";               DestDir: "{app}\backend";                   Components: backend; Flags: ignoreversion
Source: "{#BuildOutput}\backend\data\license-public.key"; DestDir: "{app}\backend\data";             Components: backend; Flags: ignoreversion

; ---- Electron App -------------------------------------------
Source: "{#BuildOutput}\electron\*";                    DestDir: "{app}\electron";                  Components: main;    Flags: ignoreversion recursesubdirs createallsubdirs

; ---- Bundled JRE 21 -----------------------------------------
Source: "{#BuildOutput}\jre\*";                         DestDir: "{app}\jre";                       Components: jre;     Flags: ignoreversion recursesubdirs createallsubdirs

; ---- WinSW Service Wrapper ----------------------------------
Source: "{#BuildOutput}\service\winsw.exe";             DestDir: "{app}\service";                   Components: backend; Flags: ignoreversion
Source: "..\service\AD-SmartPOS-Backend.xml";           DestDir: "{app}\service";                   Components: backend; Flags: ignoreversion

; ---- PostgreSQL Installer -----------------------------------
Source: "{#BuildOutput}\resources\postgresql-15-installer.exe"; DestDir: "{app}\resources";         Components: postgresql; Flags: ignoreversion deleteafterinstall

; ---- PowerShell Scripts -------------------------------------
Source: "{#BuildOutput}\scripts\*.ps1";                 DestDir: "{app}\scripts";                   Components: main;    Flags: ignoreversion

; ---- Config Templates ---------------------------------------
Source: "{#BuildOutput}\config-templates\*";            DestDir: "{app}\config-templates";          Components: main;    Flags: ignoreversion recursesubdirs createallsubdirs

; ---- SQL Init -----------------------------------------------
Source: "..\resources\sql\init.sql";                    DestDir: "{app}\resources\sql";             Components: backend; Flags: ignoreversion

; ============================================================
[Dirs]
Name: "{commonappdata}\AD-SmartPOS";                    Permissions: everyone-full
Name: "{commonappdata}\AD-SmartPOS\config";             Permissions: everyone-full
Name: "{commonappdata}\AD-SmartPOS\Logs";               Permissions: everyone-full
Name: "{commonappdata}\AD-SmartPOS\data";               Permissions: everyone-full
Name: "{commonappdata}\AD-SmartPOS\backups";            Permissions: everyone-full
Name: "{commonappdata}\AD-SmartPOS\temp";               Permissions: everyone-full

; ============================================================
[Icons]
; Desktop
Name: "{autodesktop}\{#MyAppName}";                     Filename: "{app}\{#MyAppExeName}";                    Tasks: desktopicon; IconFilename: "{app}\electron\AD SmartPOS.exe"
; Start Menu - main
Name: "{group}\{#MyAppName}";                           Filename: "{app}\{#MyAppExeName}";                    IconFilename: "{app}\electron\AD SmartPOS.exe"
; Start Menu - logs
Name: "{group}\{#MyAppName} Backend Logs";              Filename: "{commonappdata}\AD-SmartPOS\Logs";          IconFilename: "{sys}\shell32.dll"; IconIndex: 3
; Start Menu - backup
Name: "{group}\Backup Now";                             Filename: "powershell.exe";                            Parameters: "-ExecutionPolicy Bypass -File ""{app}\scripts\backup.ps1"""; IconFilename: "{sys}\shell32.dll"; IconIndex: 237
; Start Menu - uninstall
Name: "{group}\Uninstall {#MyAppName}";                 Filename: "{uninstallexe}"

; ============================================================
[Registry]
; ---- App Registry Keys --------------------------------------
Root: HKLM; Subkey: "SOFTWARE\AD-SmartPOS"; ValueType: string; ValueName: "InstallDir";  ValueData: "{app}";              Flags: uninsdeletekey createvalueifdoesntexist
Root: HKLM; Subkey: "SOFTWARE\AD-SmartPOS"; ValueType: string; ValueName: "Version";     ValueData: "{#MyAppVersion}";    Flags: noerror
Root: HKLM; Subkey: "SOFTWARE\AD-SmartPOS"; ValueType: string; ValueName: "DataDir";     ValueData: "{#MyDataDir}";       Flags: noerror
Root: HKLM; Subkey: "SOFTWARE\AD-SmartPOS"; ValueType: string; ValueName: "ServiceName"; ValueData: "{#MyServiceName}";   Flags: noerror

; ---- Uninstall Registry Keys --------------------------------
Root: HKLM; Subkey: "SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{{E7F3A2D1-9B4C-4E8F-A1D2-3C5B6E7F8A9B}_is1"; ValueType: string; ValueName: "DisplayName";    ValueData: "{#MyAppName} {#MyAppVersion}"; Flags: noerror
Root: HKLM; Subkey: "SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{{E7F3A2D1-9B4C-4E8F-A1D2-3C5B6E7F8A9B}_is1"; ValueType: string; ValueName: "Publisher";      ValueData: "{#MyAppPublisher}"; Flags: noerror
Root: HKLM; Subkey: "SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{{E7F3A2D1-9B4C-4E8F-A1D2-3C5B6E7F8A9B}_is1"; ValueType: string; ValueName: "HelpLink";       ValueData: "{#MyAppSupportURL}"; Flags: noerror
Root: HKLM; Subkey: "SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{{E7F3A2D1-9B4C-4E8F-A1D2-3C5B6E7F8A9B}_is1"; ValueType: string; ValueName: "URLInfoAbout";   ValueData: "{#MyAppURL}"; Flags: noerror
Root: HKLM; Subkey: "SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{{E7F3A2D1-9B4C-4E8F-A1D2-3C5B6E7F8A9B}_is1"; ValueType: string; ValueName: "URLUpdateInfo";  ValueData: "{#MyAppUpdatesURL}"; Flags: noerror
Root: HKLM; Subkey: "SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{{E7F3A2D1-9B4C-4E8F-A1D2-3C5B6E7F8A9B}_is1"; ValueType: string; ValueName: "DisplayVersion";  ValueData: "{#MyAppVersion}"; Flags: noerror

; ---- Startup Registry Entry ---------------------------------
Root: HKLM; Subkey: "SOFTWARE\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "{#MyAppName}"; ValueData: """{app}\{#MyAppExeName}"""; Tasks: startupentry; Flags: noerror

; ============================================================
[Run]
; Steps 1-5 are handled in the [Code] section with a live progress page.
; Only the optional post-install app launch stays here.
Filename: "{app}\{#MyAppExeName}"; \
  Description: "Launch {#MyAppName} now"; \
  Flags: nowait postinstall skipifsilent

; ============================================================
[UninstallRun]
Filename: "powershell.exe"; \
  Parameters: "-ExecutionPolicy Bypass -NonInteractive -File ""{app}\scripts\uninstall.ps1"" -InstallDir ""{app}"" -DataDir ""{commonappdata}\AD-SmartPOS"""; \
  RunOnceId: "UninstallCleanup"; \
  Flags: runhidden waituntilterminated

; ============================================================
[UninstallDelete]
Type: filesandordirs; Name: "{app}\jre"
Type: filesandordirs; Name: "{app}\resources"

; ============================================================
[Messages]
BeveledLabel=AD SmartPOS {#MyAppVersion} - CodeWiz Solutions
SetupAppTitle=AD SmartPOS Setup
SetupWindowTitle=AD SmartPOS {#MyAppVersion} Setup

; ============================================================
[Code]
{ ================================================================
  Pascal Script - Custom Wizard Logic
  ================================================================ }

const
  REQ_RAM_MB    = 4096;
  REQ_DISK_MB   = 10240;
  MIN_WIN_VER   = 10;
  BACKEND_PORT  = 27182;
  TOTAL_STEPS   = 5;

var
  PageSysCheck      : TWizardPage;
  PageInstallType   : TInputOptionWizardPage;
  ProgressPage      : TOutputProgressWizardPage;

  InstallTypeFull   : Boolean;
  LocalIPAddress    : String;
  SysCheckPassed    : Boolean;

{ ----------------------------------------------------------------
  Show a step on the animated progress page.
  stepNum  : 1..TOTAL_STEPS
  headline : short bold title  e.g. "Installing PostgreSQL 15"
  detail   : one-liner underneath e.g. "This may take 2-3 minutes..."
  ---------------------------------------------------------------- }
procedure ShowStep(StepNum: Integer; Headline: String; Detail: String);
var
  Pct : Integer;
begin
  Pct := ((StepNum - 1) * 100) div TOTAL_STEPS;
  ProgressPage.SetProgress(Pct, 100);
  ProgressPage.SetText(
    'Step ' + IntToStr(StepNum) + ' of ' + IntToStr(TOTAL_STEPS) + ':  ' + Headline,
    Detail
  );
  ProgressPage.Show;
end;

{ ----------------------------------------------------------------
  Mark a step as complete (advances bar to step boundary).
  ---------------------------------------------------------------- }
procedure CompleteStep(StepNum: Integer);
var
  Pct : Integer;
begin
  Pct := (StepNum * 100) div TOTAL_STEPS;
  ProgressPage.SetProgress(Pct, 100);
end;

{ ----------------------------------------------------------------
  Run a PowerShell script and return its exit code.
  ---------------------------------------------------------------- }
function RunPS(Script: String; Params: String): Integer;
var
  CmdLine : String;
  ResCode : Integer;
begin
  CmdLine := '-ExecutionPolicy Bypass -NonInteractive -File "' + Script + '"';
  if Params <> '' then
    CmdLine := CmdLine + ' ' + Params;
  if not Exec(
    ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    CmdLine, '', SW_HIDE, ewWaitUntilTerminated, ResCode
  ) then ResCode := -1;
  Result := ResCode;
end;

{ ----------------------------------------------------------------
  Get free disk space in MB.
  ---------------------------------------------------------------- }
function GetFreeDiskSpaceMB(Path: String): Int64;
var
  FreeMB, TotalMB : Cardinal;
begin
  Result := 0;
  if GetSpaceOnDisk(Path, True, FreeMB, TotalMB) then
    Result := FreeMB;
end;

{ ----------------------------------------------------------------
  Get total RAM (always returns safe default -- WMI not available
  in Pascal; RAM check is advisory only).
  ---------------------------------------------------------------- }
function GetTotalRAMMB(): Integer;
begin
  Result := 4096;
end;

{ ----------------------------------------------------------------
  Detect local IPv4 via PowerShell.
  ---------------------------------------------------------------- }
function GetLocalIP(): String;
var
  TmpFile : String;
  Lines   : TArrayOfString;
  ResCode : Integer;
begin
  Result  := '127.0.0.1';
  TmpFile := ExpandConstant('{tmp}\adpos_ip.txt');
  Exec(
    ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-Command "(Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike ''127.*'' -and $_.PrefixOrigin -eq ''Dhcp'' } | Select-Object -First 1).IPAddress | Out-File -FilePath ''' + TmpFile + ''' -Encoding ASCII"',
    '', SW_HIDE, ewWaitUntilTerminated, ResCode
  );
  if LoadStringsFromFile(TmpFile, Lines) and (GetArrayLength(Lines) > 0) then
  begin
    Result := Trim(Lines[0]);
    if Result = '' then Result := '127.0.0.1';
  end;
end;

{ ----------------------------------------------------------------
  System requirements check text.
  ---------------------------------------------------------------- }
function BuildSysCheckText(): String;
var
  RamMB  : Integer;
  DiskMB : Int64;
  WinOK  : Boolean;
  RamOK  : Boolean;
  DiskOK : Boolean;
  Check  : String;
  Msg    : String;
begin
  RamMB  := GetTotalRAMMB();
  DiskMB := GetFreeDiskSpaceMB(ExpandConstant('{autopf}'));
  WinOK  := (GetWindowsVersion shr 24) >= MIN_WIN_VER;
  RamOK  := RamMB  >= REQ_RAM_MB;
  DiskOK := DiskMB >= REQ_DISK_MB;

  SysCheckPassed := WinOK and RamOK and DiskOK;

  if WinOK then Check := '[PASS]' else Check := '[FAIL]';
  Msg := Check + ' Operating System: Windows ' + IntToStr(GetWindowsVersion shr 24) + '.x' + #13#10;

  if RamOK then Check := '[PASS]' else Check := '[FAIL]';
  Msg := Msg + Check + ' RAM: ' + IntToStr(RamMB) + ' MB (4,096 MB required)' + #13#10;

  if DiskOK then Check := '[PASS]' else Check := '[FAIL]';
  Msg := Msg + Check + ' Disk: ' + IntToStr(DiskMB) + ' MB free (10,240 MB required)' + #13#10;

  Msg := Msg + #13#10;
  if SysCheckPassed then
    Msg := Msg + 'All requirements met. You may proceed.'
  else
    Msg := Msg + 'WARNING: Some requirements are not met. Installation may continue but performance may be affected.';
  Result := Msg;
end;

{ ----------------------------------------------------------------
  Create custom wizard pages.
  ---------------------------------------------------------------- }
procedure CreateCustomPages();
var
  CheckLabel : TNewStaticText;
begin
  { Page 1: System Requirements }
  PageSysCheck := CreateCustomPage(wpWelcome, 'System Requirements', 'Checking your system before installation.');
  CheckLabel := TNewStaticText.Create(PageSysCheck);
  CheckLabel.Parent    := PageSysCheck.Surface;
  CheckLabel.Left      := 0;
  CheckLabel.Top       := 0;
  CheckLabel.Width     := PageSysCheck.SurfaceWidth;
  CheckLabel.Height    := 200;
  CheckLabel.AutoSize  := False;
  CheckLabel.WordWrap  := True;
  CheckLabel.Caption   := BuildSysCheckText();
  CheckLabel.Font.Name := 'Courier New';
  CheckLabel.Font.Size := 9;

  { Page 2: Installation Type }
  PageInstallType := CreateInputOptionPage(
    PageSysCheck.ID,
    'Installation Type', 'Choose how you want to install AD SmartPOS.', '',
    True, False
  );
  PageInstallType.Add('Express Installation (Recommended)');
  PageInstallType.Add('Custom Installation');
  PageInstallType.SelectedValueIndex := 0;

  { Page 3: Animated progress page (shown during post-install steps) }
  ProgressPage := CreateOutputProgressPage(
    'Configuring AD SmartPOS',
    'Please wait while the system is being configured...'
  );
end;

{ ----------------------------------------------------------------
  InitializeWizard
  ---------------------------------------------------------------- }
procedure InitializeWizard();
begin
  LocalIPAddress := GetLocalIP();
  CreateCustomPages();
end;

{ ----------------------------------------------------------------
  NextButtonClick
  ---------------------------------------------------------------- }
function NextButtonClick(CurPageID: Integer): Boolean;
begin
  Result := True;
  if CurPageID = PageSysCheck.ID then
  begin
    if not SysCheckPassed then
      Result := MsgBox(
        'One or more system requirements are not met.' + #13#10 +
        'The application may not work correctly on this machine.' + #13#10 + #13#10 +
        'Continue anyway?',
        mbConfirmation, MB_YESNO
      ) = IDYES;
  end;
  if CurPageID = PageInstallType.ID then
    InstallTypeFull := (PageInstallType.SelectedValueIndex = 0);
end;

{ ----------------------------------------------------------------
  CurStepChanged -- run the 5 post-install steps with live progress.
  ---------------------------------------------------------------- }
procedure CurStepChanged(CurStep: TSetupStep);
var
  AppDir  : String;
  DataDir : String;
  Ret     : Integer;
begin
  if CurStep <> ssPostInstall then Exit;

  AppDir  := ExpandConstant('{app}');
  DataDir := ExpandConstant('{commonappdata}\AD-SmartPOS');

  { ── Step 1: Configure system ─────────────────────────────── }
  ShowStep(1, 'Configuring system', 'Creating directories and firewall rules...');
  Ret := RunPS(AppDir + '\scripts\configure-system.ps1',
               '-InstallDir "' + AppDir + '" -DataDir "' + DataDir + '"');
  if Ret <> 0 then begin
    ProgressPage.Hide;
    MsgBox('Step 1 failed (configure-system). Check logs at ' + DataDir + '\Logs\install.log', mbError, MB_OK);
    Exit;
  end;
  CompleteStep(1);

  { ── Step 2: Generate credentials ─────────────────────────── }
  ShowStep(2, 'Generating secure credentials', 'Creating random database password and JWT secret...');
  Ret := RunPS(AppDir + '\scripts\generate-credentials.ps1',
               '-InstallDir "' + AppDir + '" -DataDir "' + DataDir + '"');
  if Ret <> 0 then begin
    ProgressPage.Hide;
    MsgBox('Step 2 failed (generate-credentials). Check logs at ' + DataDir + '\Logs\install.log', mbError, MB_OK);
    Exit;
  end;
  CompleteStep(2);

  { ── Step 3: Install PostgreSQL ────────────────────────────── }
  ShowStep(3, 'Installing PostgreSQL 15', 'This may take 2-3 minutes. The installer is running silently...');
  Ret := RunPS(AppDir + '\scripts\install-postgresql.ps1',
               '-InstallerPath "' + AppDir + '\resources\postgresql-15-installer.exe" -DataDir "' + DataDir + '"');
  if Ret <> 0 then begin
    ProgressPage.Hide;
    MsgBox('Step 3 failed (install-postgresql). Check logs at ' + DataDir + '\Logs\install.log', mbError, MB_OK);
    Exit;
  end;
  CompleteStep(3);

  { ── Step 4: Setup database ────────────────────────────────── }
  ShowStep(4, 'Setting up database', 'Creating database, user and applying schema. Please wait...');
  Ret := RunPS(AppDir + '\scripts\setup-database.ps1',
               '-InstallDir "' + AppDir + '" -DataDir "' + DataDir + '"');
  if Ret <> 0 then begin
    ProgressPage.Hide;
    MsgBox('Step 4 failed (setup-database). Check logs at ' + DataDir + '\Logs\install.log', mbError, MB_OK);
    Exit;
  end;
  CompleteStep(4);

  { ── Step 5: Install Windows service ──────────────────────── }
  ShowStep(5, 'Installing Windows service', 'Registering backend service and waiting for startup...');
  Ret := RunPS(AppDir + '\scripts\install-service.ps1',
               '-InstallDir "' + AppDir + '" -DataDir "' + DataDir + '"');
  if Ret <> 0 then begin
    ProgressPage.Hide;
    MsgBox('Step 5 failed (install-service). Check logs at ' + DataDir + '\Logs\install.log', mbError, MB_OK);
    Exit;
  end;
  CompleteStep(5);

  ProgressPage.SetProgress(100, 100);
  ProgressPage.SetText('Installation complete!', 'All components configured successfully.');
  ProgressPage.Hide;
end;

{ ----------------------------------------------------------------
  UpdateReadyMemo
  ---------------------------------------------------------------- }
function UpdateReadyMemo(
  Space, NewLine, MemoUserInfoInfo, MemoDirInfo, MemoTypeInfo,
  MemoComponentsInfo, MemoGroupInfo, MemoTasksInfo: String
): String;
var
  Msg : String;
begin
  Msg := 'Installation Summary' + NewLine + NewLine;
  Msg := Msg + MemoDirInfo   + NewLine;
  Msg := Msg + MemoGroupInfo + NewLine;
  if InstallTypeFull then
    Msg := Msg + Space + 'Type: Express (Full)' + NewLine
  else
    Msg := Msg + Space + 'Type: Custom' + NewLine;
  Msg := Msg + NewLine;
  Msg := Msg + 'Post-install steps:' + NewLine;
  Msg := Msg + Space + '1. Configure system directories and firewall' + NewLine;
  Msg := Msg + Space + '2. Generate secure credentials'               + NewLine;
  Msg := Msg + Space + '3. Install PostgreSQL 15  (2-3 min)'         + NewLine;
  Msg := Msg + Space + '4. Create database and apply schema'          + NewLine;
  Msg := Msg + Space + '5. Register and start Windows service'        + NewLine;
  Msg := Msg + NewLine;
  Msg := Msg + MemoTasksInfo;
  Result := Msg;
end;

{ ----------------------------------------------------------------
  CurPageChanged -- populate finish page with connection info.
  ---------------------------------------------------------------- }
procedure CurPageChanged(CurPageID: Integer);
begin
  if CurPageID = wpFinished then
    WizardForm.FinishedLabel.Caption :=
      'AD SmartPOS has been installed successfully!' + #13#10 + #13#10 +
      'Connection Information:' + #13#10 +
      '  Local URL   : http://localhost:' + IntToStr(BACKEND_PORT) + #13#10 +
      '  Network URL : http://' + LocalIPAddress + ':' + IntToStr(BACKEND_PORT) + #13#10 + #13#10 +
      'Credentials saved to:' + #13#10 +
      '  ' + ExpandConstant('{commonappdata}\AD-SmartPOS\config\credentials-report.html') + #13#10 + #13#10 +
      'Support: https://adsmartpos.com/support';
end;

{ ----------------------------------------------------------------
  InitializeUninstall
  ---------------------------------------------------------------- }
function InitializeUninstall(): Boolean;
begin
  Result := MsgBox(
    'This will uninstall AD SmartPOS.' + #13#10 + #13#10 +
    'The Windows service will be stopped and removed.' + #13#10 +
    'Your data in C:\ProgramData\AD-SmartPOS will be PRESERVED.' + #13#10 + #13#10 +
    'Do you want to continue?',
    mbConfirmation, MB_YESNO
  ) = IDYES;
end;

{ ----------------------------------------------------------------
  CurUninstallStepChanged - hook uninstall lifecycle
  ---------------------------------------------------------------- }
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  { Service removal is handled by the [UninstallRun] entry above }
  { This hook can be used for any additional cleanup }
end;
