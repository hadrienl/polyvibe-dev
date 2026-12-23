; Polyvibe's Windows installer (#513): for the current user, without administrator rights. Compiled by
; installer.ps1, which gives Source, WebView2Setup, Version, FileVersion, Build, HostProtocol and
; Compression.
;
; - Installing over a version replaces the program and never touches the user's data, which is not in
;   its folder (%LOCALAPPDATA%\com.hadrienl.VibeManager). Polyvibe's window must be closed first. The
;   agents left running are not stopped: their terminal host runs from Polyvibe.exe, which is renamed
;   rather than written over, and the new version takes them back (ExecutablePeerVerifier).
; - Polyvibe runs it for an update (#515), as the last thing it does: /VERYSILENT /UPDATE, which waits
;   for that window to be gone, and /RELAUNCH=<program>, which opens Polyvibe again, that program if the
;   installation failed.
; - Uninstalling removes the program and keeps the data. Agents still running are stopped, once the
;   user has agreed.

#define Mutex "Polyvibe-first-instance-com.hadrienl.VibeManager"

[Setup]
AppId={{0E80CD9A-6703-46CE-83D5-B6986CCA3603}
AppName=Polyvibe
AppVersion={#Version}
AppVerName=Polyvibe {#Version}
AppPublisher=Hadrien Lanneau
AppPublisherURL=https://github.com/hadrienl/polyvibe
VersionInfoVersion={#FileVersion}
; Read by the version before (WinSparkleInstaller). The product's version stays Polyvibe.exe's, which
; the code signature asks for (#514).
VersionInfoTextVersion={#Build}+host.{#HostProtocol}
VersionInfoProductTextVersion={#Version}
PrivilegesRequired=lowest
DefaultDirName={autopf}\Polyvibe
; The program stays at one path: the agents' hooks and tools name it.
DisableDirPage=yes
DisableProgramGroupPage=yes
; Windows 10 1809, the first with ConPTY.
MinVersion=10.0.17763
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; Held by Polyvibe's window on the usual data folder (WinUIApartment.choose). Restart Manager, which
; would close the terminal host and its agents with it, is left out.
AppMutex={#Mutex}
CloseApplications=no
Compression={#Compression}
SolidCompression=yes
; Asked only when Windows speaks none of them.
ShowLanguageDialog=auto
LZMAUseSeparateProcess=yes
LZMANumBlockThreads=4
WizardStyle=modern
SetupIconFile=..\..\App\VibeManagerWindows\Polyvibe.ico
UninstallDisplayName=Polyvibe
UninstallDisplayIcon={app}\Polyvibe.exe
OutputBaseFilename=Polyvibe-windows-x64-setup

; The 17 languages (docs/localization.md). The three in `languages` are not in Inno Setup itself.
[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"
Name: "ar"; MessagesFile: "compiler:Languages\Arabic.isl"
Name: "de"; MessagesFile: "compiler:Languages\German.isl"
Name: "es"; MessagesFile: "compiler:Languages\Spanish.isl"
Name: "fr"; MessagesFile: "compiler:Languages\French.isl"
Name: "hi"; MessagesFile: "languages\Hindi.isl"
Name: "it"; MessagesFile: "compiler:Languages\Italian.isl"
Name: "ja"; MessagesFile: "compiler:Languages\Japanese.isl"
Name: "ko"; MessagesFile: "compiler:Languages\Korean.isl"
Name: "nl"; MessagesFile: "compiler:Languages\Dutch.isl"
Name: "pl"; MessagesFile: "compiler:Languages\Polish.isl"
Name: "pt_BR"; MessagesFile: "compiler:Languages\BrazilianPortuguese.isl"
Name: "ru"; MessagesFile: "compiler:Languages\Russian.isl"
Name: "tr"; MessagesFile: "compiler:Languages\Turkish.isl"
Name: "uk"; MessagesFile: "compiler:Languages\Ukrainian.isl"
Name: "zh_Hans"; MessagesFile: "languages\ChineseSimplified.isl"
Name: "zh_Hant"; MessagesFile: "languages\ChineseTraditional.isl"

; No message without its language: the compiler then refuses one missing in any of them.
[CustomMessages]
en.InstallingComponent=Installing %1…
ar.InstallingComponent=جارٍ تثبيت %1…
de.InstallingComponent=%1 wird installiert …
es.InstallingComponent=Instalando %1…
fr.InstallingComponent=Installation de %1…
hi.InstallingComponent=%1 इंस्टॉल हो रहा है…
it.InstallingComponent=Installazione di %1…
ja.InstallingComponent=%1をインストール中…
ko.InstallingComponent=%1 설치 중…
nl.InstallingComponent=%1 installeren…
pl.InstallingComponent=Instalowanie: %1…
pt_BR.InstallingComponent=Instalando %1…
ru.InstallingComponent=Установка: %1…
tr.InstallingComponent=%1 yükleniyor…
uk.InstallingComponent=Встановлення: %1…
zh_Hans.InstallingComponent=正在安装 %1…
zh_Hant.InstallingComponent=正在安裝 %1…
en.StopAgents=Polyvibe is still running in the background, with your agents. Uninstalling stops them.%n%nYour sessions and settings are kept. Continue?
ar.StopAgents=لا يزال Polyvibe يعمل في الخلفية مع وكلائك. ستؤدي إزالة التثبيت إلى إيقافهم.%n%nسيتم الاحتفاظ بجلساتك وإعداداتك. هل تريد المتابعة؟
de.StopAgents=Polyvibe läuft mit deinen Agenten noch im Hintergrund. Die Deinstallation beendet sie.%n%nDeine Sitzungen und Einstellungen bleiben erhalten. Fortfahren?
es.StopAgents=Polyvibe sigue ejecutándose en segundo plano con tus agentes. La desinstalación los detiene.%n%nTus sesiones y ajustes se conservan. ¿Continuar?
fr.StopAgents=Polyvibe tourne encore en arrière-plan, avec vos agents. La désinstallation les arrête.%n%nVos sessions et vos réglages sont conservés. Continuer ?
hi.StopAgents=Polyvibe आपके एजेंटों के साथ अभी भी बैकग्राउंड में चल रहा है। अनइंस्टॉल करने पर वे रुक जाएँगे।%n%nआपके सेशन और सेटिंग्स सुरक्षित रहेंगे। जारी रखें?
it.StopAgents=Polyvibe è ancora in esecuzione in background con i tuoi agenti. La disinstallazione li interrompe.%n%nLe tue sessioni e impostazioni vengono conservate. Continuare?
ja.StopAgents=Polyvibeはエージェントとともにバックグラウンドでまだ動作しています。アンインストールするとエージェントは停止します。%n%nセッションと設定は保持されます。続けますか?
ko.StopAgents=Polyvibe가 에이전트와 함께 아직 백그라운드에서 실행 중입니다. 제거하면 에이전트가 중단됩니다.%n%n세션과 설정은 유지됩니다. 계속하시겠습니까?
nl.StopAgents=Polyvibe draait nog op de achtergrond, met je agents. Verwijderen stopt ze.%n%nJe sessies en instellingen blijven bewaard. Doorgaan?
pl.StopAgents=Polyvibe nadal działa w tle razem z Twoimi agentami. Odinstalowanie ich zatrzyma.%n%nTwoje sesje i ustawienia zostaną zachowane. Kontynuować?
pt_BR.StopAgents=O Polyvibe ainda está em execução em segundo plano, com seus agentes. A desinstalação os interrompe.%n%nSuas sessões e ajustes são mantidos. Continuar?
ru.StopAgents=Polyvibe всё ещё работает в фоне вместе с вашими агентами. Удаление программы их остановит.%n%nВаши сессии и настройки сохранятся. Продолжить?
tr.StopAgents=Polyvibe, ajanlarınızla birlikte hâlâ arka planda çalışıyor. Kaldırma işlemi onları durdurur.%n%nOturumlarınız ve ayarlarınız korunur. Devam edilsin mi?
uk.StopAgents=Polyvibe досі працює у фоновому режимі разом із вашими агентами. Видалення програми їх зупинить.%n%nВаші сеанси й налаштування збережуться. Продовжити?
zh_Hans.StopAgents=Polyvibe 仍在后台运行，你的智能体也在运行。卸载会停止它们。%n%n你的会话和设置会保留。要继续吗？
zh_Hant.StopAgents=Polyvibe 仍在背景執行，你的代理程式也在執行。解除安裝會停止它們。%n%n你的工作階段和設定會保留。要繼續嗎？

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#Source}\*"; DestDir: "{app}"; Excludes: "LISEZMOI.txt"; Flags: ignoreversion recursesubdirs createallsubdirs; BeforeInstall: SetAside
Source: "{#WebView2Setup}"; DestDir: "{tmp}"; Flags: deleteafterinstall; Check: IsWebView2Missing

[Icons]
Name: "{autoprograms}\Polyvibe"; Filename: "{app}\Polyvibe.exe"
Name: "{autodesktop}\Polyvibe"; Filename: "{app}\Polyvibe.exe"; Tasks: desktopicon

; Neither failure stops the installation: without the Windows App Runtime Polyvibe installs it at its
; first launch, and without WebView2 its web view says what to install.
[Registry]
; The name and the icon of the notifications (#508), which the application writes when it starts.
Root: HKCU; Subkey: "Software\Classes\AppUserModelId\com.hadrienl.VibeManager"; Flags: dontcreatekey uninsdeletekey

[Run]
Filename: "{app}\WindowsAppRuntimeInstaller.exe"; Parameters: "--quiet"; StatusMsg: "{cm:InstallingComponent,Windows App Runtime}"; Flags: runhidden; Check: IsWindowsAppRuntimeMissing
Filename: "{tmp}\MicrosoftEdgeWebview2Setup.exe"; Parameters: "/silent /install"; StatusMsg: "{cm:InstallingComponent,Microsoft Edge WebView2}"; Flags: runhidden; Check: IsWebView2Missing
Filename: "{app}\Polyvibe.exe"; Description: "{cm:LaunchProgram,Polyvibe}"; Flags: nowait postinstall skipifsilent

[Code]
var
  // The files renamed by this installation, and whether it went to its end.
  SetAsideFiles: TStringList;
  IsInstalled: Boolean;

function HasParameter(const Name: String): Boolean;
var
  Index: Integer;
begin
  Result := False;
  for Index := 1 to ParamCount do
    if CompareText(ParamStr(Index), Name) = 0 then Result := True;
end;

// Before Inno Setup looks at the mutex itself, and gives up: Polyvibe started this and is ending. A
// minute at most.
function InitializeSetup: Boolean;
var
  Attempt: Integer;
begin
  Result := True;
  if HasParameter('/UPDATE') then
    for Attempt := 1 to 240 do
    begin
      if not CheckForMutexes('{#Mutex}') then Break;
      Sleep(250);
    end;
end;

// What /RELAUNCH names, which may run from another folder, the portable archive's; the new version once
// it is installed.
procedure Relaunch;
var
  Path: String;
  Code: Integer;
begin
  Path := ExpandConstant('{param:RELAUNCH}');
  if Path = '' then Exit;
  if IsInstalled then Path := ExpandConstant('{app}\Polyvibe.exe');
  if not Exec(Path, '', ExtractFileDir(Path), SW_SHOWNORMAL, ewNoWait, Code) then
    Log('Not opened again: ' + SysErrorMessage(Code));
end;

// WebView2's own place in the registry, per machine then per user.
function IsWebView2Missing: Boolean;
var
  Client, Version: String;
begin
  Client := 'Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}';
  Result := not (
    (RegQueryStringValue(HKLM32, 'SOFTWARE\' + Client, 'pv', Version) or
      RegQueryStringValue(HKCU, 'Software\' + Client, 'pv', Version))
    and (Version <> '') and (Version <> '0.0.0.0'));
end;

// The packages of this user, as Windows lists them for the Runtime 1.5 of x64.
function IsWindowsAppRuntimeMissing: Boolean;
var
  Names: TArrayOfString;
  Index: Integer;
begin
  Result := True;
  if RegGetSubkeyNames(HKCU, 'Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\Repository\Packages', Names) then
    for Index := 0 to GetArrayLength(Names) - 1 do
      if (Pos('Microsoft.WindowsAppRuntime.1.5_', Names[Index]) = 1) and (Pos('_x64_', Names[Index]) > 0) then
        Result := False;
end;

// The files renamed by an installation, in the program's folder and those inside it. The ones still in
// use stay until the next installation, or the removal.
procedure RemoveReplaced(const Folder: String);
var
  Found: TFindRec;
begin
  if not FindFirst(AddBackslash(Folder) + '*', Found) then Exit;
  try
    repeat
      if Found.Attributes and FILE_ATTRIBUTE_DIRECTORY <> 0 then
      begin
        if (Found.Name <> '.') and (Found.Name <> '..') then
          RemoveReplaced(AddBackslash(Folder) + Found.Name);
      end
      else if Lowercase(ExtractFileExt(Found.Name)) = '.replaced' then
        DeleteFile(AddBackslash(Folder) + Found.Name);
    until not FindNext(Found);
  finally
    FindClose(Found);
  end;
end;

// Every file already there is renamed just before the new one is put under its name: a program or a
// library in use cannot be written over but can be renamed, and an installation that fails gives them
// all their names back. ExecutablePeerVerifier knows a program renamed so.
procedure SetAside;
var
  Path, Aside: String;
  Number: Integer;
begin
  Path := ExpandConstant(CurrentFileName);
  if not FileExists(Path) then Exit;
  Number := 1;
  repeat
    Aside := Path + '.' + IntToStr(Number) + '.replaced';
    Number := Number + 1;
  until not FileExists(Aside);
  if RenameFile(Path, Aside) then
  begin
    if SetAsideFiles = nil then SetAsideFiles := TStringList.Create;
    SetAsideFiles.Add(Path + '=' + Aside);
  end
  else
    Log('Not renamed: ' + Path);
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssInstall then RemoveReplaced(ExpandConstant('{app}'));
  if CurStep = ssPostInstall then
  begin
    IsInstalled := True;
    RemoveReplaced(ExpandConstant('{app}'));
  end;
end;

procedure RestoreAside;
var
  Index, Middle: Integer;
  Line, Path: String;
begin
  if IsInstalled or (SetAsideFiles = nil) then Exit;
  for Index := 0 to SetAsideFiles.Count - 1 do
  begin
    Line := SetAsideFiles[Index];
    Middle := Pos('=', Line);
    Path := Copy(Line, 1, Middle - 1);
    if not FileExists(Path) then RenameFile(Copy(Line, Middle + 1, Length(Line)), Path);
  end;
end;

// Cancelled or failed: Inno Setup has taken its files back, and the renamed ones their names.
procedure DeinitializeSetup;
begin
  RestoreAside;
  Relaunch;
end;

// The processes that run from the program's folder, whatever their file is called now: their number,
// each one stopped if asked. None when Windows does not say.
function ProgramProcesses(Stop: Boolean): Integer;
var
  Locator, Service, Found, Process: Variant;
  Folder, Path: String;
  Index: Integer;
begin
  Result := 0;
  Folder := Lowercase(AddBackslash(ExpandConstant('{app}')));
  try
    Locator := CreateOleObject('WbemScripting.SWbemLocator');
    Service := Locator.ConnectServer('.', 'root\CIMV2');
    Found := Service.ExecQuery('SELECT * FROM Win32_Process WHERE Name LIKE ''Polyvibe.exe%''');
    for Index := 0 to Found.Count - 1 do
    begin
      Process := Found.ItemIndex(Index);
      // Null for a process Windows says nothing of.
      if not VarIsNull(Process.ExecutablePath) then
      begin
        Path := Process.ExecutablePath;
        if Pos(Folder, Lowercase(Path)) = 1 then
        begin
          Result := Result + 1;
          if Stop then Process.Terminate(0);
        end;
      end;
    end;
  except
    Log('The processes could not be read: ' + GetExceptionMessage);
  end;
end;

// Asked with the window open too: Inno Setup then asks to close it (AppMutex), but says nothing of the
// agents, which go on once it is closed.
function InitializeUninstall: Boolean;
begin
  Result := True;
  if UninstallSilent then Exit;
  if ProgramProcesses(False) > 0 then
    Result := SuppressibleMsgBox(CustomMessage('StopAgents'), mbConfirmation, MB_YESNO, IDYES) = IDYES;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Attempt: Integer;
begin
  if CurUninstallStep <> usUninstall then Exit;
  // Until Windows has let go of their files, ten seconds at most.
  for Attempt := 1 to 20 do
  begin
    if ProgramProcesses(True) = 0 then Break;
    Sleep(500);
  end;
  RemoveReplaced(ExpandConstant('{app}'));
end;
