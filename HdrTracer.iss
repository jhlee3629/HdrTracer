#define MyAppName "HdrTracer"
#define MyAppVersion "1.4.0"
#define MyAppPublisher "HaeDream"
#define MyAppExeName "HdrTracer.exe"

#define PublishDir "HdrTracer\bin\Release\net10.0-windows\win-x64\publish"

#define OutputDir "D:\VSCWorkSpace\HdrTracer_C#\Installer"

[Setup]
VersionInfoCompany={#MyAppPublisher}
VersionInfoDescription={#MyAppName} Setup
; AppId는 이 앱을 고유하게 식별하는 GUID. 업데이트 설치/제거 추적에 사용됨.
; 한 번 정하면 바꾸지 마세요. (아래는 이 앱 전용으로 고정)
AppId={{8B5F3A2C-7D14-4E9B-A6F1-2C3D4E5F6A7B}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=admin
OutputDir={#OutputDir}
OutputBaseFilename=HdrTracer_Setup_{#MyAppVersion}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
SetupIconFile=D:\VSCWorkSpace\HdrTracer_C#\HdrTracer\Assets\sun.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
UninstallDisplaySize=73400320
; [UninstallDelete]에서 {localappdata}(사용자별 캐시 폴더)를 의도적으로 사용함.
; 관리자 설치 모드에서 사용자 영역을 다룰 때 나오는 경고를 끈다.
; (단일 사용자 PC에서는 정확히 동작. 멀티유저 엣지 케이스에선 캐시가 남을 수
;  있으나 무해함 — 단순 데이터 파일이라 보안/동작 문제 없음)
UsedUserAreasWarning=no
MinVersion=10.0
ShowLanguageDialog=no
LanguageDetectionMethod=uilanguage

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "korean"; MessagesFile: "compiler:Languages\Korean.isl"
Name: "german";   MessagesFile: "compiler:Languages\German.isl"
Name: "spanish";  MessagesFile: "compiler:Languages\Spanish.isl"
Name: "french";   MessagesFile: "compiler:Languages\French.isl"
Name: "japanese"; MessagesFile: "compiler:Languages\Japanese.isl"
Name: "chinesesimplified"; MessagesFile: "ChineseSimplified.isl"

[CustomMessages]
korean.ModeCaption=실행 방식
korean.ModeDesc=HdrTracer를 어떻게 실행할까요?
korean.ModeNormal=일반 모드 (권장)
korean.ModeNormalDesc=켤 때 확인창 없이 바로 시작합니다.%n내 파일은 지금처럼 찾고, 열고, 지울 수 있습니다. Windows 폴더 같은 시스템 파일은 찾기만 되고 지우지는 못합니다.
korean.ModeHelperInfo=ⓘ 빠른 검색을 위해 작은 도우미 프로그램(HdrTracer 도우미)이 Windows와 함께 실행됩니다.%n· 하는 일: 드라이브의 파일 이름 목록을 읽어 HdrTracer에 전달합니다.%n· 하지 않는 일: 파일 내용을 열거나 바꾸지 않으며, 인터넷에 접속하지 않습니다.%n· HdrTracer를 제거하면 도우미도 함께 지워집니다.
korean.ModeAdmin=관리자 모드
korean.ModeAdminDesc=켤 때마다 Windows 확인창(예/아니요)이 뜹니다.%n시스템 파일까지 지울 수 있습니다. 도우미 프로그램은 설치하지 않습니다.
korean.ModeFooter=나중에 설정에서 언제든 바꿀 수 있습니다.
english.ModeCaption=How to run
english.ModeDesc=How should HdrTracer run?
english.ModeNormal=Standard mode (recommended)
english.ModeNormalDesc=Starts right away without a confirmation prompt.%nYou can find, open and delete your own files as before. System files such as the Windows folder can be found but not deleted.
english.ModeHelperInfo=ⓘ For fast search, a small helper program (HdrTracer Helper) runs with Windows.%n· What it does: reads the file name list of your drives and passes it to HdrTracer.%n· What it never does: open or change file contents, or connect to the internet.%n· Uninstalling HdrTracer also removes the helper.
english.ModeAdmin=Administrator mode
english.ModeAdminDesc=Windows asks for confirmation (Yes/No) every time it starts.%nSystem files can be deleted too. No helper program is installed.
english.ModeFooter=You can change this at any time in Settings.
chinesesimplified.ModeCaption=运行方式
chinesesimplified.ModeDesc=要如何运行 HdrTracer？
chinesesimplified.ModeNormal=普通模式（推荐）
chinesesimplified.ModeNormalDesc=启动时无需确认，直接运行。%n可以像以前一样查找、打开和删除自己的文件。Windows 文件夹等系统文件只能查找，不能删除。
chinesesimplified.ModeHelperInfo=ⓘ 为实现快速搜索，一个小型助手程序（HdrTracer 助手）会随 Windows 一起运行。%n· 它做什么：读取驱动器的文件名列表并传给 HdrTracer。%n· 它不做什么：不会打开或更改文件内容，也不会连接互联网。%n· 卸载 HdrTracer 时助手也会一并删除。
chinesesimplified.ModeAdmin=管理员模式
chinesesimplified.ModeAdminDesc=每次启动都会弹出 Windows 确认（是/否）。%n也可以删除系统文件。不安装助手程序。
chinesesimplified.ModeFooter=以后可随时在设置中更改。
japanese.ModeCaption=実行方式
japanese.ModeDesc=HdrTracer をどのように実行しますか？
japanese.ModeNormal=通常モード（推奨）
japanese.ModeNormalDesc=起動時に確認なしですぐ始まります。%n自分のファイルはこれまでどおり検索・オープン・削除できます。Windows フォルダーなどのシステムファイルは検索のみで削除はできません。
japanese.ModeHelperInfo=ⓘ 高速検索のため、小さなヘルパープログラム（HdrTracer ヘルパー）が Windows と一緒に動作します。%n· すること：ドライブのファイル名一覧を読み取って HdrTracer に渡します。%n· しないこと：ファイルの内容を開いたり変更したりせず、インターネットにも接続しません。%n· HdrTracer をアンインストールするとヘルパーも削除されます。
japanese.ModeAdmin=管理者モード
japanese.ModeAdminDesc=起動のたびに Windows の確認（はい/いいえ）が表示されます。%nシステムファイルも削除できます。ヘルパープログラムはインストールしません。
japanese.ModeFooter=後から設定でいつでも変更できます。
spanish.ModeCaption=Modo de ejecución
spanish.ModeDesc=¿Cómo quieres ejecutar HdrTracer?
spanish.ModeNormal=Modo normal (recomendado)
spanish.ModeNormalDesc=Se inicia directamente sin aviso de confirmación.%nPuedes buscar, abrir y eliminar tus archivos como siempre. Los archivos del sistema, como la carpeta de Windows, se pueden buscar pero no eliminar.
spanish.ModeHelperInfo=ⓘ Para buscar rápido, un pequeño programa asistente (Asistente de HdrTracer) se ejecuta junto con Windows.%n· Qué hace: lee la lista de nombres de archivo de tus unidades y se la pasa a HdrTracer.%n· Qué no hace nunca: abrir o modificar el contenido de los archivos, ni conectarse a internet.%n· Al desinstalar HdrTracer también se elimina el asistente.
spanish.ModeAdmin=Modo administrador
spanish.ModeAdminDesc=Windows pide confirmación (Sí/No) cada vez que se inicia.%nTambién se pueden eliminar archivos del sistema. No se instala ningún programa asistente.
spanish.ModeFooter=Puedes cambiarlo en cualquier momento en Configuración.
german.ModeCaption=Ausführungsart
german.ModeDesc=Wie soll HdrTracer ausgeführt werden?
german.ModeNormal=Normaler Modus (empfohlen)
german.ModeNormalDesc=Startet sofort ohne Bestätigungsabfrage.%nEigene Dateien lassen sich wie bisher finden, öffnen und löschen. Systemdateien wie der Windows-Ordner lassen sich finden, aber nicht löschen.
german.ModeHelperInfo=ⓘ Für die schnelle Suche läuft ein kleines Hilfsprogramm (HdrTracer-Hilfsdienst) mit Windows.%n· Was es tut: liest die Dateinamenliste Ihrer Laufwerke und übergibt sie an HdrTracer.%n· Was es nie tut: Dateiinhalte öffnen oder ändern oder eine Internetverbindung herstellen.%n· Beim Deinstallieren von HdrTracer wird auch der Hilfsdienst entfernt.
german.ModeAdmin=Administratormodus
german.ModeAdminDesc=Windows fragt bei jedem Start nach einer Bestätigung (Ja/Nein).%nAuch Systemdateien lassen sich löschen. Es wird kein Hilfsprogramm installiert.
german.ModeFooter=Sie können dies jederzeit in den Einstellungen ändern.
french.ModeCaption=Mode d'exécution
french.ModeDesc=Comment HdrTracer doit-il s'exécuter ?
french.ModeNormal=Mode normal (recommandé)
french.ModeNormalDesc=Démarre directement sans demande de confirmation.%nVous pouvez trouver, ouvrir et supprimer vos fichiers comme avant. Les fichiers système, comme le dossier Windows, peuvent être trouvés mais pas supprimés.
french.ModeHelperInfo=ⓘ Pour une recherche rapide, un petit programme assistant (Assistant HdrTracer) s'exécute avec Windows.%n· Ce qu'il fait : lit la liste des noms de fichiers de vos lecteurs et la transmet à HdrTracer.%n· Ce qu'il ne fait jamais : ouvrir ou modifier le contenu des fichiers, ni se connecter à Internet.%n· La désinstallation de HdrTracer supprime aussi l'assistant.
french.ModeAdmin=Mode administrateur
french.ModeAdminDesc=Windows demande une confirmation (Oui/Non) à chaque démarrage.%nLes fichiers système peuvent aussi être supprimés. Aucun programme assistant n'est installé.
french.ModeFooter=Vous pouvez le modifier à tout moment dans les paramètres.

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#PublishDir}\{#MyAppExeName}"; DestDir: "{app}"; Flags: ignoreversion
Source: "D:\VSCWorkSpace\HdrTracer_C#\HdrTracer\Assets\sun.ico"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
; 시작 메뉴 바로가기 (아이콘을 exe가 아닌 별도 .ico로 지정 — 재부팅 후 흰 종이 방지)
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; IconFilename: "{app}\sun.ico"
Name: "{group}\{cm:UninstallProgram,{#MyAppName}}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; IconFilename: "{app}\sun.ico"; Tasks: desktopicon

[Run]
; 설치 완료 후 "지금 실행" 체크박스 제공.
; shellexec: exe를 직접 CreateProcess로 띄우지 않고 셸(ShellExecute)을 통해 실행한다.
;   → Windows가 앱의 manifest(asInvoker)를 읽어 설치한 사용자 권한으로 실행. 관리자 모드면 앱이 스스로 UAC를 요청.
;   (runasoriginaluser나 기본 실행은 manifest 권한 요구와 충돌해 코드 740 오류 발생)
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#MyAppName}}"; Flags: nowait postinstall skipifsilent shellexec

[Registry]
Root: HKLM; Subkey: "Software\{#MyAppName}"; Flags: uninsdeletekey

[UninstallDelete]
Type: filesandordirs; Name: "{localappdata}\{#MyAppName}"
Type: dirifempty; Name: "{app}"

[UninstallRun]
Filename: "{app}\{#MyAppExeName}"; Parameters: "--uninstall"; Flags: runhidden waituntilterminated; RunOnceId: "RemoveHelper"
Filename: "schtasks.exe"; Parameters: "/Delete /TN ""HdrTracer AutoStart"" /F"; Flags: runhidden; RunOnceId: "DelAutoStart"

[Code]
var
  ModePage: TWizardPage;
  NormalRadio, AdminRadio: TNewRadioButton;

function HelperExists(): Boolean;
var
  rc: Integer;
begin
  Result := Exec(ExpandConstant('{sys}\sc.exe'), 'query HdrTracerHelper', '', SW_HIDE, ewWaitUntilTerminated, rc) and (rc = 0);
end;

function LangCode(): String;
begin
  Result := 'en';
  if ActiveLanguage() = 'korean' then Result := 'ko'
  else if ActiveLanguage() = 'chinesesimplified' then Result := 'zh'
  else if ActiveLanguage() = 'japanese' then Result := 'ja'
  else if ActiveLanguage() = 'spanish' then Result := 'es'
  else if ActiveLanguage() = 'german' then Result := 'de'
  else if ActiveLanguage() = 'french' then Result := 'fr';
end;

function AddText(Top, Left: Integer; Text: String; Grey: Boolean): TNewStaticText;
begin
  Result := TNewStaticText.Create(ModePage);
  Result.Parent := ModePage.Surface;
  Result.Left := Left;
  Result.Top := Top;
  Result.Width := ModePage.SurfaceWidth - Left;
  Result.AutoSize := False;
  Result.WordWrap := True;
  Result.Caption := Text;
  if Grey then Result.Font.Color := clGray;
  Result.AdjustHeight();
end;

procedure InitializeWizard();
var
  y: Integer;
  t: TNewStaticText;
  prev: String;
begin
  ModePage := CreateCustomPage(wpSelectTasks, CustomMessage('ModeCaption'), CustomMessage('ModeDesc'));

  NormalRadio := TNewRadioButton.Create(ModePage);
  NormalRadio.Parent := ModePage.Surface;
  NormalRadio.Caption := CustomMessage('ModeNormal');
  NormalRadio.Font.Style := [fsBold];
  NormalRadio.Left := 0;
  NormalRadio.Top := 0;
  NormalRadio.Width := ModePage.SurfaceWidth;
  y := NormalRadio.Top + NormalRadio.Height + ScaleY(2);
  t := AddText(y, ScaleX(18), CustomMessage('ModeNormalDesc'), False);
  y := t.Top + t.Height + ScaleY(6);
  t := AddText(y, ScaleX(18), CustomMessage('ModeHelperInfo'), True);
  y := t.Top + t.Height + ScaleY(14);

  AdminRadio := TNewRadioButton.Create(ModePage);
  AdminRadio.Parent := ModePage.Surface;
  AdminRadio.Caption := CustomMessage('ModeAdmin');
  AdminRadio.Font.Style := [fsBold];
  AdminRadio.Left := 0;
  AdminRadio.Top := y;
  AdminRadio.Width := ModePage.SurfaceWidth;
  y := AdminRadio.Top + AdminRadio.Height + ScaleY(2);
  t := AddText(y, ScaleX(18), CustomMessage('ModeAdminDesc'), False);
  y := t.Top + t.Height + ScaleY(14);
  AddText(y, 0, CustomMessage('ModeFooter'), False);

  if RegQueryStringValue(HKLM, 'Software\{#MyAppName}', 'Mode', prev) and (prev = 'admin') and not HelperExists() then
    AdminRadio.Checked := True
  else
    NormalRadio.Checked := True;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  rc: Integer;
begin
  if HelperExists() then
    Exec(ExpandConstant('{sys}\net.exe'), 'stop HdrTracerHelper', '', SW_HIDE, ewWaitUntilTerminated, rc);
  Result := '';
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  rc: Integer;
begin
  if CurStep <> ssPostInstall then Exit;
  if NormalRadio.Checked then
  begin
    Exec(ExpandConstant('{app}\{#MyAppExeName}'), '--install-helper ' + LangCode(), '', SW_HIDE, ewWaitUntilTerminated, rc);
    RegWriteStringValue(HKLM, 'Software\{#MyAppName}', 'Mode', 'normal');
  end
  else
  begin
    if HelperExists() then
      Exec(ExpandConstant('{app}\{#MyAppExeName}'), '--remove-helper', '', SW_HIDE, ewWaitUntilTerminated, rc);
    RegWriteStringValue(HKLM, 'Software\{#MyAppName}', 'Mode', 'admin');
  end;
end;
