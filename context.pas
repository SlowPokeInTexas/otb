unit context;

{ Editing context, kept in SQLite. Where is the user's choice (the
  context_store option, kept in ConfigDir/context_store):

  - local (the default, and how otb always worked): each directory keeps a
    hidden ".otb" folder with a database of its own, <dir>/.otb/otb.db.
    Instances of otb in different directories never touch the same file.
  - central: one database for the user, otb.db in the config folder
    (~/.config/OTB/otb.db; %LOCALAPPDATA%\OTB\otb.db on Windows), and
    nothing is written into the directories. All instances share it: SQLite
    lets them read at once, but writes take turns across all of them.

  Both are the same database: every directory otb keeps something about has
  a row in the table dirs, keyed by its canonical path (links resolved; on
  Windows, case folded), and everything kept about it hangs below that row.
  Each table has a dir column naming it, and a statement names the row with
  the parameter :dir (TCtxDb binds it), so a connection opened for a
  directory sees only that directory's rows. A local database has just the
  one directory.

  - Session: the directory otb was started in keeps the open files, the
    window layout (tiles, MDI windows) and what each view shows. Exiting
    writes it; starting otb there with no files named restores it. When
    files are named, the session is written on exit only if the windows
    changed (so `otb file` does not wipe a directory's split layout).
  - File context: each file's directory keeps, per file name, the cursor
    and top line, the collapsed folds, the fold rules (regex pairs and line
    ranges, each expanded, collapsed or hidden) and the fold regex pairs a
    script set. It is written when the buffer is closed and on exit, and
    read when the file is opened again. A window (the Brief window area or
    one MDI window) split into views of that one file is kept with the file
    too, and rebuilt when the file is named at start-up.
  - Tags: the symbols of the directory's tree, a sub-tree of the directory's
    row (tables tag_files and tags; taggen.pas writes them, tagindex.pas
    reads them). Rows belong to a generation; each tool that makes tags
    (ctags, tree-sitter) has its own present one, named by the meta keys
    tags_gen_<tool>, so new tags can be written in small steps while the
    old ones are in use.
  - Other per-directory values (the C/C++ include directories) are meta
    keys of the directory.
  - How long whole trees took to tag, per tool (tag_runs), is kept in the
    central otb.db in either case: it is about the machine, not a directory.

  Before version 0.0.1.22 a .otb folder held context.db, in an older form
  (no dirs), and a text file "includes". MigrateLegacyAbove brings such a
  folder up to date where it is (local), or moves it into otb.db and
  deletes it (central; a local otb.db is moved in the same way).

  Working files otb hands to ctags go in the config folder's tmp folder, or
  for a ctags installed as a snap (which cannot see hidden folders in the
  home directory) in that snap's own ~/snap/<name>/common/otb-tmp. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, Types, Controls, Forms, LazFileUtils, sqlite3static, ctypes,
  buffers, folding, editorframe, winlayout, mdiwin, largefile, bigfold;

const
  ContextDirName = '.otb';
  { the database in a .otb folder before 0.0.1.22, in the older form }
  LegacyDbName = 'context.db';
  { a .otb folder's database, and the central one in the config folder }
  ContextDbName = 'otb.db';
  { a tag source in a database is named <dir>/<otb tags>; no file has the
    name (Windows does not allow it) }
  TagSourceMark = '<otb tags>';
  ContextSchema = 2;
  { the tools that make tags, each with a generation of its own }
  ToolCtags = 'ctags';
  ToolTreeSitter = 'ts';

var
  { the "context" option; --no-context turns it off from the start }
  ContextEnabled: Boolean = True;
  { the directory whose session is restored and written (the start directory) }
  SessionDir: string = '';
  { files were named at start-up: the session was not restored, so exiting
    writes it only when the windows changed (NoteSessionStart) }
  SessionFromFiles: Boolean = False;
  { moves on whenever tags change or a directory's context is moved, so
    readers that cache what the databases hold look again }
  ContextEpoch: Integer = 0;

type
  ECtxError = class(Exception);

  TCtxStmt = class;

  { a small SQLite connection; when opened for a directory (DirId > 0) a
    statement's :dir parameter is that directory }
  TCtxDb = class
  private
    FDb: psqlite3;
    FDirId: Int64;
    FDir, FFileName: string;
    procedure Check(RC: Integer; const What: string);
  public
    constructor Open(const FileName: string);
    { an existing database, never written to }
    constructor OpenRead(const FileName: string);
    procedure BusyTimeout(Ms: Integer);
    { keeps the start-up window painted through long statements (on the
      main thread, while it is up) }
    procedure KeepSplashAlive;
    destructor Destroy; override;
    { runs SQL; :dir in it is the directory's id }
    procedure Exec(const SQL: string);
    function Prepare(const SQL: string): TCtxStmt;
    property DirId: Int64 read FDirId;
    { the directory as the caller named it }
    property Dir: string read FDir;
    property FileName: string read FFileName;
  end;

  TCtxStmt = class
  private
    FDb: TCtxDb;
    FStmt: psqlite3_stmt;
    FDirParam: Integer;
    procedure BindDir;
  public
    destructor Destroy; override;
    procedure Bind(I: Integer; const S: string); overload;
    procedure Bind(I: Integer; V: Int64); overload;
    procedure BindF(I: Integer; V: Double);
    { True while there is a row }
    function Step: Boolean;
    { ready to run again; the bindings are cleared (:dir stays) }
    procedure Reset;
    function Str(Col: Integer): string;
    function Int(Col: Integer): Int64;
    function Flt(Col: Integer): Double;
    function IsNull(Col: Integer): Boolean;
  end;

{ False when the SQLite library cannot be loaded }
function ContextAvailable: Boolean;

{ the store in use: True central otb.db, False a .otb folder per directory }
function UsingCentral: Boolean;
{ the user has chosen a store (asked once, ctxnotice.pas) }
function StoreChosen: Boolean;
{ 'central' or 'local' }
function StoreName: string;
{ chooses the store; going central moves the start directory's .otb
  folders into otb.db at once, those of the other directories otb knows of
  in the background (MigrateRememberedInBackground), and the rest when it
  meets them. Going local stops a background move. }
procedure SetStore(Central: Boolean);

{ the central database }
function CentralDbFile: string;
{ the database Dir's context is kept in (in the store in use) }
function ContextDbOf(const Dir: string): string;
{ where context is kept, for telling the user }
function StoreWhere(const Dir: string): string;
{ the key a directory is kept under: absolute, links resolved, no trailing
  delimiter (case folded on Windows) }
function DirKey(const Dir: string): string;
{ the name of Dir's tags in its database as a tag source (tagindex.pas) }
function TagSourceName(const Dir: string): string;
{ Dir's .otb folder; when ACreate, made (and marked hidden) if it is not
  there. '' when it is not there and cannot be made }
function ContextFolder(const Dir: string; ACreate: Boolean): string;
{ opens Dir's database; nil when the directory has nothing kept and ACreate
  is False, or the database cannot be opened or made }
function OpenContextDb(const Dir: string; ACreate: Boolean): TCtxDb;
{ the same, read only (nil when Dir has nothing kept) }
function OpenContextRead(const Dir: string): TCtxDb;
{ the central otb.db itself, for what is not a directory's (DirId 0) }
function OpenCentralDb(AReadOnly: Boolean): TCtxDb;
{ Dir has something kept }
function HasContext(const Dir: string): Boolean;
{ a value kept for Dir ('' none), and setting one ('' deletes it) }
function DirValue(const Dir, Key: string): string;
procedure SetDirValue(const Dir, Key, Value: string);

{ the folder for otb's working files, where the program Prog (ctags, by
  default) can see them; made when needed }
function WorkTempDir(const Prog: string = ''): string;
{ the same, kept for the callers that name a directory (it does not matter) }
function ContextTempDir(const Dir: string): string;
function ProjectTempDir: string;
{ deletes working files that otb processes no longer running left (a
  crash); names carry the process id: "tags-<pid>-..." }
procedure CleanWorkTemp;
{ the file locked while Dir's tags are being made, so that two otbs do not
  make them at once }
function TagLockFile(const Dir: string): string;

{ brings the .otb folders of Dir and the directories above it up to date:
  an older database in it is moved into the store in use; with the central
  store, the folder is then deleted. Each directory is looked at once per
  run (per store). Safe on any thread. }
procedure MigrateLegacyAbove(const Dir: string);
{ the same for the directories otb remembers making tags for
  (ConfigDir/tagfiles); Background: on a thread other than the main one,
  each big tag table a chunk at a time, so that other writers do not wait }
procedure MigrateRemembered(Background: Boolean = False);
{ MigrateRemembered on a thread of its own (the central store only: with
  the local one each directory is brought up to date when otb comes to it).
  Says in the status bar what it is moving and, at the end, what it moved. }
procedure MigrateRememberedInBackground;
{ stops a background move after the chunk it is at, and waits for it (at
  exit; the directory it was at is moved again next time) }
procedure StopBackgroundMigration;
var
  { lists the directories a background move moved (ctxnotice.pas: the
    Messages tab) }
  OnMovedInBackground: procedure(const Dirs: TStringArray) = nil;
{ the directories moved into otb.db since the last call }
function TakeMigrated: TStringArray;

{ applies a file's stored context to a freshly loaded buffer (before it is
  shown) }
procedure LoadFileContext(B: TBuffer);
{ stores a buffer's context (its Caret / TopLine / FoldState must be
  current: see RememberViews) }
procedure SaveFileContext(B: TBuffer);
{ copies each shown buffer's position and folds from the view that shows
  it (the active one first) into the buffer }
procedure RememberViews;

{ writes the session and every file's context; returns '' or an error.
  Unless AForce, a session started from named files is left alone when the
  windows did not change. }
function SaveContext(AForce: Boolean = False): string;
{ remembers the start-up windows (see SessionFromFiles) }
procedure NoteSessionStart;
{ rebuilds the split layout stored with the file F shows, in F's window;
  False when there is none }
function RestoreFileLayout(F: TEditorFrame): Boolean;
{ restores the session of SessionDir into the start-up window; False when
  there is none (or it is off) }
function RestoreSession: Boolean;
{ the main window's size, place and state from the session here (any start:
  named files too), else the last one anywhere (<config dir>/mainwindow);
  call before the window is shown }
procedure RestoreMainWindow;
{ keeps the main window's size and place in <config dir>/mainwindow, for
  directories with no session (written on exit, context on or off) }
procedure SaveMainWindowGlobal;
{ the main window moved or was resized: remember its normal bounds }
procedure NoteMainWindowBounds;

implementation

uses
  {$IFDEF UNIX}BaseUnix,{$ENDIF} Process, FileUtil, md5, Generics.Collections,
  main, commands, cmdbrief, cmdextra, edcore, splash;

type
  TList = Classes.TList;   // not Generics.Collections'

var
  FS: TFormatSettings;
  CtxLock: TRTLCriticalSection;
  Schemas: TStringList = nil;      // database files whose tables are made
  DirIds: TStringList = nil;       // file #0 DirKey -> id (Objects), known rows
  KeyCache: specialize TDictionary<string, string> = nil;   // Dir as given -> DirKey
  Looked: TStringList = nil;       // store #0 directory: looked at for a .otb folder
  HiddenSeen: TStringList = nil;   // .otb folders looked at for the hidden mark
  Migrated: TStringList = nil;     // moved into otb.db, not yet taken
  ToolDirs: specialize TDictionary<string, string> = nil;   // program -> its working folder
  StoreLoaded: Boolean = False;
  FCentral: Boolean = False;
  FChosen: Boolean = False;

{ SQLite is linked into otb (sqlite3static.pas), so it always is; kept for
  the callers that ask }
function ContextAvailable: Boolean;
begin
  Result := True;
end;

{ ---- the store ---- }

function StoreFile: string;
begin
  Result := ConfigDir + 'context_store';
end;

procedure LoadStore;
var
  S: string;
begin
  if StoreLoaded then Exit;
  StoreLoaded := True;
  if not FileExists(StoreFile) then Exit;
  try
    S := LowerCase(Trim(ReadFileText(StoreFile)));
  except
    S := '';
  end;
  FChosen := (S = 'central') or (S = 'local');
  FCentral := S = 'central';
end;

function UsingCentral: Boolean;
begin
  LoadStore;
  Result := FCentral;
end;

function StoreChosen: Boolean;
begin
  LoadStore;
  Result := FChosen;
end;

function StoreName: string;
begin
  if UsingCentral then Result := 'central' else Result := 'local';
end;

{ ---- TCtxDb ---- }

constructor TCtxDb.Open(const FileName: string);
begin
  inherited Create;
  if not ContextAvailable then raise ECtxError.Create('SQLite is not available');
  FFileName := FileName;
  Check(sqlite3_open_v2(PChar(FileName), @FDb,
    SQLITE_OPEN_READWRITE or SQLITE_OPEN_CREATE, nil), 'open ' + FileName);
  sqlite3_busy_timeout(FDb, 2000);
  // write-ahead log: readers (other otb windows, the tag thread) never block
  // the writer or each other, and a commit waits for the disk only at
  // checkpoints (synchronous=NORMAL: safe from corruption; a power cut can
  // lose the last commits, which otb writes again). The journal mode stays
  // with the file; the rest is per connection.
  Exec('PRAGMA journal_mode=WAL');
  Exec('PRAGMA synchronous=NORMAL');
  Exec('PRAGMA temp_store=MEMORY');
end;

constructor TCtxDb.OpenRead(const FileName: string);
begin
  inherited Create;
  if not ContextAvailable then raise ECtxError.Create('SQLite is not available');
  FFileName := FileName;
  Check(sqlite3_open_v2(PChar(FileName), @FDb, SQLITE_OPEN_READONLY, nil), 'open ' + FileName);
  sqlite3_busy_timeout(FDb, 2000);
end;

procedure TCtxDb.BusyTimeout(Ms: Integer);
begin
  sqlite3_busy_timeout(FDb, Ms);
end;

function SplashProgress(Arg: Pointer): cint; cdecl;
begin
  SplashPulse;
  Result := 0;   // go on
end;

procedure TCtxDb.KeepSplashAlive;
begin
  if SplashShowing and (GetCurrentThreadId = MainThreadID) then
    sqlite3_progress_handler(FDb, 100000, @SplashProgress, nil);
end;

destructor TCtxDb.Destroy;
begin
  if FDb <> nil then sqlite3_close(FDb);
  inherited Destroy;
end;

procedure TCtxDb.Check(RC: Integer; const What: string);
begin
  if RC in [SQLITE_OK, SQLITE_ROW, SQLITE_DONE] then Exit;
  if FDb <> nil then
    raise ECtxError.CreateFmt('%s: %s', [What, sqlite3_errmsg(FDb)])
  else
    raise ECtxError.CreateFmt('%s: error %d', [What, RC]);
end;

procedure TCtxDb.Exec(const SQL: string);
var
  E: PChar;
  Msg, S: string;
begin
  E := nil;
  S := SQL;
  if Pos(':dir', S) > 0 then S := StringReplace(S, ':dir', IntToStr(FDirId), [rfReplaceAll]);
  if sqlite3_exec(FDb, PChar(S), nil, nil, @E) <> SQLITE_OK then
  begin
    Msg := string(E);
    sqlite3_free(E);
    raise ECtxError.Create(Msg);
  end;
end;

function TCtxDb.Prepare(const SQL: string): TCtxStmt;
begin
  Result := TCtxStmt.Create;
  Result.FDb := Self;
  try
    Check(sqlite3_prepare_v2(FDb, PChar(SQL), -1, @Result.FStmt, nil), 'prepare');
    Result.FDirParam := sqlite3_bind_parameter_index(Result.FStmt, ':dir');
    Result.BindDir;
  except
    Result.Free;
    raise;
  end;
end;

{ ---- TCtxStmt ---- }

destructor TCtxStmt.Destroy;
begin
  if FStmt <> nil then sqlite3_finalize(FStmt);
  inherited Destroy;
end;

procedure TCtxStmt.BindDir;
begin
  if FDirParam > 0 then sqlite3_bind_int64(FStmt, FDirParam, FDb.FDirId);
end;

procedure TCtxStmt.Bind(I: Integer; const S: string);
begin
  sqlite3_bind_text(FStmt, I, PChar(S), Length(S), sqlite3_destructor_type(SQLITE_TRANSIENT));
end;

procedure TCtxStmt.Bind(I: Integer; V: Int64);
begin
  sqlite3_bind_int64(FStmt, I, V);
end;

procedure TCtxStmt.BindF(I: Integer; V: Double);
begin
  sqlite3_bind_double(FStmt, I, V);
end;

function TCtxStmt.Step: Boolean;
var
  RC: Integer;
begin
  RC := sqlite3_step(FStmt);
  FDb.Check(RC, 'step');
  Result := RC = SQLITE_ROW;
end;

procedure TCtxStmt.Reset;
begin
  sqlite3_reset(FStmt);
  sqlite3_clear_bindings(FStmt);
  BindDir;
end;

function TCtxStmt.Str(Col: Integer): string;
begin
  Result := string(sqlite3_column_text(FStmt, Col));
end;

function TCtxStmt.Int(Col: Integer): Int64;
begin
  Result := sqlite3_column_int64(FStmt, Col);
end;

function TCtxStmt.Flt(Col: Integer): Double;
begin
  Result := sqlite3_column_double(FStmt, Col);
end;

function TCtxStmt.IsNull(Col: Integer): Boolean;
begin
  Result := sqlite3_column_type(FStmt, Col) = SQLITE_NULL;
end;

{ ---- the databases ---- }

const
  { :dir comes last in every statement: SQLite numbers a ? after the
    largest number so far, so a :dir before them would move them on }
  SchemaSQL =
    // the directories, by canonical path
    'CREATE TABLE IF NOT EXISTS dirs (id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE,' +
    '  first_used TEXT, migrated_at TEXT);' +
    // per directory; dir 0 is the database's own (schema)
    'CREATE TABLE IF NOT EXISTS meta (dir INTEGER, key TEXT, value TEXT, PRIMARY KEY (dir, key));' +
    // one row per file in the directory
    'CREATE TABLE IF NOT EXISTS files (dir INTEGER,' +
    '  name TEXT, line INTEGER, col INTEGER, top_line INTEGER,' +
    '  fold_state TEXT, custom_patterns INTEGER, encoding TEXT,' +
    '  mtime INTEGER, size INTEGER, saved_at TEXT, PRIMARY KEY (dir, name));' +
    // fold rules, in order: kind 'regex' (begin_re / end_re) or 'lines'
    // (first_line / last_line, 1-based); state expanded, collapsed or hidden
    'CREATE TABLE IF NOT EXISTS fold_rules (dir INTEGER,' +
    '  name TEXT, ord INTEGER, kind TEXT, label TEXT, begin_re TEXT, end_re TEXT,' +
    '  first_line INTEGER, last_line INTEGER, state TEXT);' +
    'CREATE INDEX IF NOT EXISTS fold_rules_name ON fold_rules(dir, name);' +
    // fold regions marked by hand (1-based lines), before there were rules
    'CREATE TABLE IF NOT EXISTS file_folds (dir INTEGER,' +
    '  name TEXT, first_line INTEGER, last_line INTEGER);' +
    'CREATE INDEX IF NOT EXISTS file_folds_name ON file_folds(dir, name);' +
    // the fold regex pairs in effect for the file
    'CREATE TABLE IF NOT EXISTS file_patterns (dir INTEGER,' +
    '  name TEXT, ord INTEGER, begin_re TEXT, end_re TEXT);' +
    'CREATE INDEX IF NOT EXISTS file_patterns_name ON file_patterns(dir, name);' +
    // the session of the directory
    'CREATE TABLE IF NOT EXISTS session (dir INTEGER, key TEXT, value TEXT, PRIMARY KEY (dir, key));' +
    'CREATE TABLE IF NOT EXISTS session_buffers (dir INTEGER, ord INTEGER, path TEXT);' +
    'CREATE INDEX IF NOT EXISTS session_buffers_dir ON session_buffers(dir);' +
    // one row per top-level window: the whole window area in the Brief
    // mode, one per MDI window; layout is the tile tree
    'CREATE TABLE IF NOT EXISTS session_windows (dir INTEGER,' +
    '  ord INTEGER, state TEXT, x INTEGER, y INTEGER, w INTEGER, h INTEGER,' +
    '  layout TEXT);' +
    'CREATE INDEX IF NOT EXISTS session_windows_dir ON session_windows(dir);' +
    // the views (tiles) the layouts name as v<id>
    'CREATE TABLE IF NOT EXISTS session_views (dir INTEGER,' +
    '  id INTEGER, path TEXT, line INTEGER, col INTEGER, top_line INTEGER,' +
    '  fold_state TEXT, active INTEGER);' +
    'CREATE INDEX IF NOT EXISTS session_views_dir ON session_views(dir);' +
    // a window split into views of one file: its tile tree, kept with the
    // file (mode/state/bounds as in session_windows)
    'CREATE TABLE IF NOT EXISTS file_layout (dir INTEGER,' +
    '  name TEXT, mode TEXT, state TEXT, x INTEGER, y INTEGER,' +
    '  w INTEGER, h INTEGER, layout TEXT, PRIMARY KEY (dir, name));' +
    'CREATE TABLE IF NOT EXISTS file_views (dir INTEGER,' +
    '  name TEXT, id INTEGER, line INTEGER, col INTEGER, top_line INTEGER,' +
    '  fold_state TEXT, active INTEGER);' +
    'CREATE INDEX IF NOT EXISTS file_views_name ON file_views(dir, name);' +
    // the tags of the directory's tree, per generation
    'CREATE TABLE IF NOT EXISTS tag_files (dir INTEGER,' +
    '  gen INTEGER, id INTEGER, path TEXT, PRIMARY KEY (dir, gen, id));' +
    'CREATE TABLE IF NOT EXISTS tags (dir INTEGER,' +
    '  gen INTEGER, file INTEGER, name TEXT, pattern TEXT, whole INTEGER,' +
    '  kind TEXT, scope TEXT, signature TEXT, line INTEGER, end_line INTEGER);' +
    // one file's tags (an edited file's are replaced when it is saved)
    'CREATE INDEX IF NOT EXISTS tags_file ON tags(dir, gen, file);' +
    // how long making a whole tree's tags took, per tool (central only)
    'CREATE TABLE IF NOT EXISTS tag_runs (path TEXT, tool TEXT, files INTEGER,' +
    '  tags INTEGER, ms INTEGER, threads INTEGER, at TEXT);' +
    'CREATE INDEX IF NOT EXISTS tag_runs_tool ON tag_runs(tool, path);';

function CentralDbFile: string;
begin
  Result := ConfigDir + ContextDbName;
end;

function DirKey(const Dir: string): string;
var
  D: string;
begin
  D := Dir;
  if D = '' then Exit('');
  EnterCriticalSection(CtxLock);
  try
    if KeyCache.TryGetValue(D, Result) then Exit;
  finally
    LeaveCriticalSection(CtxLock);
  end;
  Result := ExpandFileName(D);
  try
    Result := GetPhysicalFilename(Result, pfeOriginal);
  except
  end;
  Result := ExcludeTrailingPathDelimiter(Result);
  if Result = '' then Result := PathDelim;
  {$IFDEF WINDOWS}
  Result := LowerCase(Result);
  {$ENDIF}
  EnterCriticalSection(CtxLock);
  try
    if KeyCache.Count > 4000 then KeyCache.Clear;
    KeyCache.AddOrSetValue(D, Result);
  finally
    LeaveCriticalSection(CtxLock);
  end;
end;

function TagSourceName(const Dir: string): string;
begin
  Result := IncludeTrailingPathDelimiter(ExcludeTrailingPathDelimiter(Dir)) + TagSourceMark;
end;

{ the database of a .otb folder }
function LocalDbOf(const Dir: string): string;
begin
  Result := IncludeTrailingPathDelimiter(Dir) + ContextDirName + PathDelim + ContextDbName;
end;

function ContextDbOf(const Dir: string): string;
begin
  if UsingCentral then Result := CentralDbFile else Result := LocalDbOf(Dir);
end;

function StoreWhere(const Dir: string): string;
begin
  if UsingCentral then Result := CentralDbFile + ' (with ' + Dir + ')'
  else Result := LocalDbOf(Dir);
end;

{$IFDEF LINUX}
{ Folder is on a Windows drive mounted into WSL (drvfs: /mnt/c...) }
function OnWindowsDrive(const Folder: string): Boolean;
var
  F: TextFile;
  Line, Dev, MountPt, FsType, Opts, Best: string;
  W: TStringArray;
begin
  Result := False;
  Best := '';
  AssignFile(F, '/proc/mounts');
  {$I-}
  Reset(F);
  {$I+}
  if IOResult <> 0 then Exit;
  try
    while not EOF(F) do
    begin
      ReadLn(F, Line);
      W := Line.Split([' ']);
      if Length(W) < 4 then Continue;
      Dev := W[0];
      MountPt := StringReplace(W[1], '\040', ' ', [rfReplaceAll]);
      FsType := W[2];
      Opts := W[3];
      // the longest mount point the folder is under decides
      if (MountPt <> '/') and (Pos(IncludeTrailingPathDelimiter(MountPt),
        IncludeTrailingPathDelimiter(Folder)) <> 1) then Continue;
      if Length(MountPt) < Length(Best) then Continue;
      Best := MountPt;
      Result := (FsType = 'drvfs') or (Pos('aname=drvfs', Opts) > 0) or
        ((Length(Dev) >= 3) and (Dev[2] = ':') and (Dev[3] = '\'));
    end;
  finally
    CloseFile(F);
  end;
end;
{$ENDIF}

{ sets the hidden attribute on a .otb folder otb has just made, where a
  leading dot alone does not hide it from Windows programs }
{ True when it is marked now, or needs no mark (not Windows, not a Windows
  drive under WSL); False when marking failed }
function MarkHidden(const Folder: string): Boolean;
{$IFDEF LINUX}
var
  WinPath, Outp: string;
{$ENDIF}
begin
  Result := True;
  {$IFDEF WINDOWS}
  Result := FileSetAttr(Folder, FileGetAttr(Folder) or faHidden) = 0;
  {$ENDIF}
  {$IFDEF LINUX}
  // WSL: Explorer shows a dot folder on a Windows drive unless it is marked
  if GetEnvironmentVariable('WSL_DISTRO_NAME') = '' then Exit;
  if not OnWindowsDrive(Folder) then Exit;
  Result := False;
  try
    if RunCommand('wslpath', ['-w', Folder], WinPath, [poNoConsole]) and (Trim(WinPath) <> '') then
      Result := RunCommand('attrib.exe', ['+h', Trim(WinPath)], Outp, [poNoConsole]);
  except
    // no interop with Windows: the folder stays as it is
  end;
  {$ENDIF}
end;

{ a .otb folder that was there already (made by hand, copied, unzipped, or
  by an otb that could not mark it) is marked hidden too. On Windows its
  attribute is looked at once a run; under WSL, where marking runs Windows
  programs, it is marked once ever: the folder's database remembers it
  (meta key folder_hidden), so a folder the user unhides stays so. }
procedure KeepHidden(Db: TCtxDb; const Dir: string);
var
  Folder: string;
  Seen: Boolean;
  {$IFDEF LINUX}
  St: TCtxStmt;
  {$ENDIF}
begin
  {$IF not (defined(WINDOWS) or defined(LINUX))}
  Exit;
  {$ENDIF}
  {$IFDEF LINUX}
  if GetEnvironmentVariable('WSL_DISTRO_NAME') = '' then Exit;
  {$ENDIF}
  Folder := IncludeTrailingPathDelimiter(DirKey(Dir)) + ContextDirName;
  EnterCriticalSection(CtxLock);
  try
    Seen := HiddenSeen.IndexOf(Folder) >= 0;
    if not Seen then HiddenSeen.Add(Folder);
  finally
    LeaveCriticalSection(CtxLock);
  end;
  if Seen or not DirectoryExists(Folder) then Exit;
  try
    {$IFDEF WINDOWS}
    if (FileGetAttr(Folder) and faHidden) = 0 then MarkHidden(Folder);
    {$ENDIF}
    {$IFDEF LINUX}
    St := Db.Prepare('SELECT 1 FROM meta WHERE key = ''folder_hidden'' AND dir = 0');
    try
      if St.Step then Exit;
    finally
      St.Free;
    end;
    if MarkHidden(Folder) then
      Db.Exec('INSERT OR REPLACE INTO meta (dir, key, value) VALUES (0, ''folder_hidden'', ''' +
        FormatDateTime('yyyy-mm-dd hh:nn:ss', Now) + ''')');
    {$ENDIF}
  except
    // marking is a nicety: the context works either way
  end;
end;

function ContextFolder(const Dir: string; ACreate: Boolean): string;
begin
  Result := '';
  if Dir = '' then Exit;
  Result := IncludeTrailingPathDelimiter(Dir) + ContextDirName;
  if DirectoryExists(Result) then Exit;
  if not ACreate or not DirectoryIsWritable(Dir) or not ForceDirectories(Result) then
    Exit('');
  MarkHidden(Result);
end;

{ opens a database file for writing, its tables made (once per file a run) }
function OpenDbFile(const FN: string): TCtxDb;
var
  Ready: Boolean;
begin
  Result := nil;
  try
    Result := TCtxDb.Open(FN);
    EnterCriticalSection(CtxLock);
    try
      Ready := Schemas.IndexOf(FN) >= 0;
    finally
      LeaveCriticalSection(CtxLock);
    end;
    if not Ready then
    begin
      Result.Exec(SchemaSQL);
      Result.Exec(Format('INSERT OR IGNORE INTO meta VALUES (0, ''schema'', ''%d'')', [ContextSchema]));
      EnterCriticalSection(CtxLock);
      try
        if Schemas.IndexOf(FN) < 0 then Schemas.Add(FN);
      finally
        LeaveCriticalSection(CtxLock);
      end;
    end;
  except
    FreeAndNil(Result);
  end;
end;

function OpenCentralDb(AReadOnly: Boolean): TCtxDb;
begin
  Result := nil;
  if AReadOnly then
  begin
    if not FileExists(CentralDbFile) then Exit;
    try
      Result := TCtxDb.OpenRead(CentralDbFile);
    except
      FreeAndNil(Result);
    end;
  end
  else
    Result := OpenDbFile(CentralDbFile);
end;

{ Key's row in Db: 0 when there is none and not ACreate }
function DirIdIn(Db: TCtxDb; const Key: string; ACreate: Boolean): Int64;
var
  St: TCtxStmt;
  I: Integer;
  CK: string;
begin
  Result := 0;
  CK := Db.FileName + #0 + Key;
  EnterCriticalSection(CtxLock);
  try
    I := DirIds.IndexOf(CK);
    if I >= 0 then Exit(Int64(PtrInt(DirIds.Objects[I])));
  finally
    LeaveCriticalSection(CtxLock);
  end;
  St := Db.Prepare('SELECT id FROM dirs WHERE path = ?');
  try
    St.Bind(1, Key);
    if St.Step then Result := St.Int(0);
  finally
    St.Free;
  end;
  if (Result = 0) and ACreate then
  begin
    St := Db.Prepare('INSERT OR IGNORE INTO dirs (path, first_used) VALUES (?, ?)');
    try
      St.Bind(1, Key);
      St.Bind(2, FormatDateTime('yyyy-mm-dd hh:nn:ss', Now));
      St.Step;
    finally
      St.Free;
    end;
    St := Db.Prepare('SELECT id FROM dirs WHERE path = ?');
    try
      St.Bind(1, Key);
      if St.Step then Result := St.Int(0);
    finally
      St.Free;
    end;
  end;
  if Result > 0 then
  begin
    EnterCriticalSection(CtxLock);
    try
      if DirIds.IndexOf(CK) < 0 then DirIds.AddObject(CK, TObject(PtrInt(Result)));
    finally
      LeaveCriticalSection(CtxLock);
    end;
  end;
end;

{ Db, for the directory Dir (False: it has no row and not ACreate) }
function ForDir(Db: TCtxDb; const Dir: string; ACreate: Boolean): Boolean;
var
  Id: Int64;
begin
  try
    Id := DirIdIn(Db, DirKey(Dir), ACreate);
  except
    Id := 0;   // no tables yet
  end;
  Result := Id > 0;
  Db.FDirId := Id;
  Db.FDir := Dir;
end;

function OpenContextDb(const Dir: string; ACreate: Boolean): TCtxDb;
var
  FN: string;
begin
  Result := nil;
  if (Dir = '') or not ContextAvailable then Exit;
  MigrateLegacyAbove(Dir);
  FN := ContextDbOf(Dir);
  if not FileExists(FN) then
  begin
    if not ACreate then Exit;
    if not UsingCentral and (ContextFolder(Dir, True) = '') then Exit;
  end;
  Result := OpenDbFile(FN);
  if (Result <> nil) and not ForDir(Result, Dir, ACreate) then FreeAndNil(Result);
  if (Result <> nil) and not UsingCentral then KeepHidden(Result, Dir);
end;

function OpenContextRead(const Dir: string): TCtxDb;
var
  FN: string;
begin
  Result := nil;
  if Dir = '' then Exit;
  FN := ContextDbOf(Dir);
  if not FileExists(FN) then Exit;
  try
    Result := TCtxDb.OpenRead(FN);
  except
    FreeAndNil(Result);
    Exit;
  end;
  if not ForDir(Result, Dir, False) then FreeAndNil(Result);
end;

function HasContext(const Dir: string): Boolean;
var
  Db: TCtxDb;
begin
  Db := OpenContextRead(Dir);
  Result := Db <> nil;
  Db.Free;
end;

function DirValue(const Dir, Key: string): string;
var
  Db: TCtxDb;
  St: TCtxStmt;
begin
  Result := '';
  MigrateLegacyAbove(Dir);
  Db := OpenContextRead(Dir);
  if Db = nil then Exit;
  try
    St := Db.Prepare('SELECT value FROM meta WHERE key = ? AND dir = :dir');
    try
      St.Bind(1, Key);
      if St.Step then Result := St.Str(0);
    finally
      St.Free;
    end;
  finally
    Db.Free;
  end;
end;

procedure SetDirValue(const Dir, Key, Value: string);
var
  Db: TCtxDb;
  St: TCtxStmt;
begin
  Db := OpenContextDb(Dir, Value <> '');
  if Db = nil then
  begin
    if Value = '' then Exit;
    raise ECtxError.CreateFmt('Cannot write %s.', [ContextDbOf(Dir)]);
  end;
  try
    if Value = '' then
      St := Db.Prepare('DELETE FROM meta WHERE key = ? AND dir = :dir')
    else
      St := Db.Prepare('INSERT OR REPLACE INTO meta (key, value, dir) VALUES (?, ?, :dir)');
    try
      St.Bind(1, Key);
      if Value <> '' then St.Bind(2, Value);
      St.Step;
    finally
      St.Free;
    end;
  finally
    Db.Free;
  end;
end;

{ ---- working files ---- }

{ the snap a program on the PATH belongs to ('' none): /snap/bin/<name> is a
  link to /usr/bin/snap, or (an alias) to <snap>.<app> }
function SnapOf(const Prog: string): string;
var
  P, T: string;
  I: Integer;
begin
  Result := '';
  {$IFDEF UNIX}
  if Prog = '' then Exit;
  if Pos(PathDelim, Prog) > 0 then P := Prog
  else P := ExeSearch(Prog, GetEnvironmentVariable('PATH'));
  if (P = '') or (Pos('/snap/', P) <> 1) then Exit;
  T := fpReadLink(P);
  if (T <> '') and (ExtractFileName(T) <> 'snap') then P := T;
  Result := ExtractFileName(P);
  I := Pos('.', Result);
  if I > 0 then Result := Copy(Result, 1, I - 1);
  {$ENDIF}
end;

function WorkTempDir(const Prog: string): string;
var
  P, Snap: string;
begin
  P := Prog;
  if P = '' then P := 'ctags';
  EnterCriticalSection(CtxLock);
  try
    if not ToolDirs.TryGetValue(P, Result) then Result := '';
  finally
    LeaveCriticalSection(CtxLock);
  end;
  if Result = '' then
  begin
    Snap := SnapOf(P);
    if Snap <> '' then
      Result := IncludeTrailingPathDelimiter(GetUserDir) + 'snap' + PathDelim + Snap +
        PathDelim + 'common' + PathDelim + 'otb-tmp'
    else
      Result := ConfigDir + 'tmp';
    EnterCriticalSection(CtxLock);
    try
      ToolDirs.AddOrSetValue(P, Result);
    finally
      LeaveCriticalSection(CtxLock);
    end;
  end;
  if not ForceDirectories(Result) then
    Result := ExcludeTrailingPathDelimiter(GetTempDir(False));
end;

function ContextTempDir(const Dir: string): string;
begin
  Result := WorkTempDir('');
end;

function ProjectTempDir: string;
begin
  Result := WorkTempDir('');
end;

procedure CleanTempIn(const Folder: string);
{$IFDEF UNIX}
var
  T, Name: string;
  SR: TSearchRec;
  Parts: TStringArray;
  Pid: Integer;
{$ENDIF}
begin
  {$IFDEF UNIX}
  T := IncludeTrailingPathDelimiter(Folder);
  if not DirectoryExists(T) then Exit;
  if FindFirst(T + AllFilesMask, faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      Name := SR.Name;
      Parts := Name.Split(['-', '.']);
      if Length(Parts) < 2 then Continue;
      Pid := StrToIntDef(Parts[1], 0);
      if (Pid <= 0) or (fpKill(Pid, 0) = 0) or (fpGetErrno = ESysEPERM) then Continue;
      if (SR.Attr and faDirectory) <> 0 then
        DeleteDirectory(T + SR.Name, False)
      else
        SysUtils.DeleteFile(T + SR.Name);
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
  {$ENDIF}
end;

procedure CleanWorkTemp;
begin
  CleanTempIn(ConfigDir + 'tmp');
  CleanTempIn(WorkTempDir(''));
end;

function TagLockFile(const Dir: string): string;
begin
  Result := ConfigDir + 'locks';
  if not ForceDirectories(Result) then Exit('');
  Result := Result + PathDelim + 'tags-' + MD5Print(MD5String(DirKey(Dir))) + '.lock';
end;

{ ---- older and moved .otb folders ---- }

{ the attached database "old" has the table Name }
function OldHas(Db: TCtxDb; const Name: string): Boolean;
var
  St: TCtxStmt;
begin
  St := Db.Prepare('SELECT 1 FROM old.sqlite_master WHERE type = ''table'' AND name = ?');
  try
    St.Bind(1, Name);
    Result := St.Step;
  finally
    St.Free;
  end;
end;

{ the rows of old's table (Where picks the directory's in a database with
  dirs), below Db's directory; Cols: the columns besides dir }
procedure CopyRows(Db: TCtxDb; const Table, Cols, Where: string);
begin
  if not OldHas(Db, Table) then Exit;
  Db.Exec(Format('INSERT INTO main.%s (dir, %s) SELECT :dir, %s FROM old.%s%s',
    [Table, Cols, Cols, Table, Where]));
end;

var
  MigrateStop: Boolean = False;   // a background move is to stop

{ Insert (INSERT ... SELECT ... FROM old.tags WHERE ...) in transactions of
  its own, 50,000 rows of old.tags each, so that a big tree's tags do not
  keep the other writers of the database waiting for a minute. The
  transaction that is open is committed first and begun again after. Until
  the move ends readers may see some of the directory's tags; if it stops,
  the old database stays and is moved again, from the start. }
procedure CopyTagsChunked(Db: TCtxDb; const Insert: string);
const
  Chunk = 50000;
var
  St: TCtxStmt;
  Lo, Hi, A: Int64;
begin
  St := Db.Prepare('SELECT min(rowid), max(rowid) FROM old.tags');
  try
    St.Step;
    Lo := St.Int(0);
    Hi := St.Int(1);
  finally
    St.Free;
  end;
  Db.Exec('COMMIT');
  A := Lo;
  while A <= Hi do
  begin
    if MigrateStop then raise ECtxError.Create('stopped');
    Db.Exec('BEGIN IMMEDIATE');
    Db.Exec(Format('%s AND old.tags.rowid BETWEEN %d AND %d', [Insert, A, A + Chunk - 1]));
    Db.Exec('COMMIT');
    Inc(A, Chunk);
  end;
  Db.Exec('BEGIN IMMEDIATE');
end;

{ Insert into main.tags, at once or (Chunked) by CopyTagsChunked }
procedure CopyTags(Db: TCtxDb; const Insert: string; Chunked: Boolean);
begin
  if Chunked then CopyTagsChunked(Db, Insert) else Db.Exec(Insert);
end;

{ the database OldFile (older or a .otb folder's otb.db) and the include
  list IncFile ('' none) into Db, below its directory. What they hold wins
  over what Db has for the directory (an older otb may have written them
  after a move), group by group, so that nothing they lack is lost. }
procedure ImportInto(Db: TCtxDb; const OldFile, IncFile: string; Chunked: Boolean = False);
var
  St: TCtxStmt;
  Tool, OldGen, W, InName: string;
  OldId: Int64;
  NewForm, Ok, Attached: Boolean;
begin
  Db.BusyTimeout(30000);
  Attached := False;
  if OldFile <> '' then
  begin
    Db.Exec('ATTACH DATABASE ''' + StringReplace(OldFile, '''', '''''', [rfReplaceAll]) +
      ''' AS old');
    Attached := True;
  end;
  Ok := False;
  try
    Db.Exec('BEGIN IMMEDIATE');
    try
      if Attached then
      begin
        // a database with dirs (a .otb folder's otb.db): its one directory
        NewForm := OldHas(Db, 'dirs');
        W := '';
        OldId := 0;
        if NewForm then
        begin
          St := Db.Prepare('SELECT id FROM old.dirs ORDER BY id LIMIT 1');
          try
            if St.Step then OldId := St.Int(0);
          finally
            St.Free;
          end;
          W := Format(' WHERE dir = %d', [OldId]);
        end;
        InName := Format('(SELECT name FROM old.files%s)', [W]);
        // the files it knows: theirs replace what Db has of them
        if OldHas(Db, 'files') then
        begin
          Db.Exec('DELETE FROM main.fold_rules WHERE dir = :dir AND name IN ' + InName);
          Db.Exec('DELETE FROM main.file_folds WHERE dir = :dir AND name IN ' + InName);
          Db.Exec('DELETE FROM main.file_patterns WHERE dir = :dir AND name IN ' + InName);
          Db.Exec('DELETE FROM main.files WHERE dir = :dir AND name IN ' + InName);
          CopyRows(Db, 'files', 'name, line, col, top_line, fold_state, custom_patterns,' +
            ' encoding, mtime, size, saved_at', W);
          CopyRows(Db, 'fold_rules', 'name, ord, kind, label, begin_re, end_re, first_line,' +
            ' last_line, state', W);
          CopyRows(Db, 'file_folds', 'name, first_line, last_line', W);
          CopyRows(Db, 'file_patterns', 'name, ord, begin_re, end_re', W);
        end;
        if OldHas(Db, 'file_layout') then
        begin
          InName := Format('(SELECT name FROM old.file_layout%s)', [W]);
          Db.Exec('DELETE FROM main.file_layout WHERE dir = :dir AND name IN ' + InName);
          Db.Exec('DELETE FROM main.file_views WHERE dir = :dir AND name IN ' + InName);
          CopyRows(Db, 'file_layout', 'name, mode, state, x, y, w, h, layout', W);
          CopyRows(Db, 'file_views', 'name, id, line, col, top_line, fold_state, active', W);
        end;
        // a session: the whole of it
        if OldHas(Db, 'session_windows') then
        begin
          Db.Exec('DELETE FROM main.session WHERE dir = :dir; DELETE FROM main.session_buffers WHERE dir = :dir;' +
            ' DELETE FROM main.session_windows WHERE dir = :dir; DELETE FROM main.session_views WHERE dir = :dir');
          CopyRows(Db, 'session', 'key, value', W);
          CopyRows(Db, 'session_buffers', 'ord, path', W);
          CopyRows(Db, 'session_windows', 'ord, state, x, y, w, h, layout', W);
          CopyRows(Db, 'session_views', 'id, path, line, col, top_line, fold_state, active', W);
        end;
        if NewForm then
        begin
          // its tags, every tool's set as it is
          St := Db.Prepare(Format('SELECT 1 FROM old.meta WHERE key LIKE ''tags_gen_%%'' AND dir = %d',
            [OldId]));
          try
            if St.Step then
            begin
              Db.Exec('DELETE FROM main.tags WHERE dir = :dir; DELETE FROM main.tag_files WHERE dir = :dir;' +
                ' DELETE FROM main.meta WHERE dir = :dir AND key LIKE ''tags_gen_%''');
              Db.Exec(Format('INSERT INTO main.tag_files (dir, gen, id, path) SELECT :dir, gen, id, path' +
                ' FROM old.tag_files WHERE dir = %0:d AND gen IN (SELECT CAST(value AS INTEGER)' +
                ' FROM old.meta WHERE key LIKE ''tags_gen_%%'' AND dir = %0:d)', [OldId]));
              CopyTags(Db, Format('INSERT INTO main.tags (dir, gen, file, name, pattern, whole, kind, scope,' +
                ' signature, line, end_line) SELECT :dir, gen, file, name, pattern, whole, kind, scope,' +
                ' signature, line, end_line FROM old.tags WHERE dir = %0:d AND gen IN (SELECT CAST(value' +
                ' AS INTEGER) FROM old.meta WHERE key LIKE ''tags_gen_%%'' AND dir = %0:d)', [OldId]),
                Chunked);
            end;
          finally
            St.Free;
          end;
          Db.Exec(Format('INSERT OR REPLACE INTO main.meta (dir, key, value) SELECT :dir, key, value' +
            ' FROM old.meta WHERE dir = %d AND key <> ''schema''', [OldId]));
        end
        else
        begin
          // its tags: their present generation, as the tags of the tool that
          // would have made them (ctags when it is there)
          OldGen := '';
          if OldHas(Db, 'meta') and OldHas(Db, 'tags') then
          begin
            St := Db.Prepare('SELECT value FROM old.meta WHERE key = ''tags_gen''');
            try
              if St.Step then OldGen := St.Str(0);
            finally
              St.Free;
            end;
          end;
          if StrToInt64Def(OldGen, 0) > 0 then
          begin
            if ExeSearch('ctags', GetEnvironmentVariable('PATH')) <> '' then Tool := ToolCtags
            else Tool := ToolTreeSitter;
            Db.Exec('DELETE FROM main.tags WHERE dir = :dir; DELETE FROM main.tag_files WHERE dir = :dir;' +
              ' DELETE FROM main.meta WHERE dir = :dir AND key LIKE ''tags_gen_%''');
            Db.Exec(Format('INSERT INTO main.tag_files (dir, gen, id, path) SELECT :dir, 1, id, path' +
              ' FROM old.tag_files WHERE gen = %d', [StrToInt64(OldGen)]));
            CopyTags(Db, Format('INSERT INTO main.tags (dir, gen, file, name, pattern, whole, kind, scope,' +
              ' signature, line, end_line) SELECT :dir, 1, file, name, pattern, whole, kind, scope,' +
              ' signature, line, end_line FROM old.tags WHERE gen = %d', [StrToInt64(OldGen)]),
              Chunked);
            Db.Exec(Format('INSERT OR REPLACE INTO main.meta (dir, key, value) VALUES (:dir, ''tags_gen_%s'', ''1'')',
              [Tool]));
            Db.Exec('INSERT OR REPLACE INTO main.meta (dir, key, value) SELECT :dir, key, value' +
              ' FROM old.meta WHERE key IN (''tags_stamp'', ''tags_time'')');
          end;
        end;
      end;
      // the C/C++ include directories
      if (IncFile <> '') and FileExists(IncFile) then
      begin
        St := Db.Prepare('INSERT OR REPLACE INTO meta (key, value, dir) VALUES (''includes'', ?, :dir)');
        try
          St.Bind(1, ReadFileText(IncFile));
          St.Step;
        finally
          St.Free;
        end;
      end;
      St := Db.Prepare('UPDATE dirs SET migrated_at = ? WHERE id = :dir');
      try
        St.Bind(1, FormatDateTime('yyyy-mm-dd hh:nn:ss', Now));
        St.Step;
      finally
        St.Free;
      end;
      Db.Exec('COMMIT');
      Ok := True;
    finally
      if not Ok then
      try
        Db.Exec('ROLLBACK');
      except
      end;
    end;
  finally
    if Attached then
    try
      Db.Exec('DETACH DATABASE old');
    except
    end;
  end;
end;

procedure DeleteDbFiles(const FN: string);
var
  X: string;
begin
  for X in ['', '-wal', '-shm', '-journal'] do
    if FileExists(FN + X) then SysUtils.DeleteFile(FN + X);
end;

procedure NoteBackgroundMove(const Folder: string); forward;

{ Key's .otb folder, if it has something older or (central) anything at all;
  Background: on another thread (see MigrateRemembered) }
procedure MigrateDir(const Key: string; Background: Boolean = False);
var
  Folder, Old, Local, Inc_, F: string;
  Db: TCtxDb;
  Central: Boolean;
begin
  Central := UsingCentral;
  EnterCriticalSection(CtxLock);
  try
    F := StoreName + #0 + Key;
    if Looked.IndexOf(F) >= 0 then Exit;
    Looked.Add(F);
  finally
    LeaveCriticalSection(CtxLock);
  end;
  Folder := IncludeTrailingPathDelimiter(Key) + ContextDirName;
  // a folder on a drive that is gone can take a while to answer
  SplashDetail(Key);
  if not DirectoryExists(Folder) then Exit;
  Old := Folder + PathDelim + LegacyDbName;
  Local := Folder + PathDelim + ContextDbName;
  Inc_ := Folder + PathDelim + 'includes';
  if not FileExists(Old) and not FileExists(Inc_) and not (Central and FileExists(Local)) then
    Exit;
  if Background then NoteBackgroundMove(Folder);
  if FileExists(Old) then
    SplashDetail(Format('Moving %s (%s; a big one takes a while)', [Old, Format('%.0n MB', [FileSizeUtf8(Old) / 1048576])]))
  else
    SplashDetail('Moving ' + Folder);
  try
    if Central then Db := OpenDbFile(CentralDbFile) else Db := OpenDbFile(Local);
    if Db = nil then Exit;
    Db.KeepSplashAlive;
    try
      if not ForDir(Db, Key, True) then Exit;
      if FileExists(Old) then ImportInto(Db, Old, Inc_, Background)
      else ImportInto(Db, '', Inc_, Background);
      if Central and FileExists(Local) then ImportInto(Db, Local, '', Background);
    finally
      Db.Free;
    end;
  except
    Exit;   // left as it is; looked at again next run
  end;
  // what was moved goes
  DeleteDbFiles(Old);
  if FileExists(Inc_) then SysUtils.DeleteFile(Inc_);
  InterLockedIncrement(ContextEpoch);
  if not Central then Exit;
  DeleteDbFiles(Local);
  if FileExists(Folder + PathDelim + 'taggen.lock') then
    SysUtils.DeleteFile(Folder + PathDelim + 'taggen.lock');
  if DirectoryExists(Folder + PathDelim + 'tmp') then
    DeleteDirectory(Folder + PathDelim + 'tmp', False);
  // the folder goes when that empties it (a home folder's .otb also holds
  // the welcome guide's marker, which stays)
  RemoveDir(Folder);
  EnterCriticalSection(CtxLock);
  try
    Migrated.Add(Key);
  finally
    LeaveCriticalSection(CtxLock);
  end;
end;

procedure MigrateLegacyAbove(const Dir: string);
var
  D, P: string;
begin
  if not ContextEnabled or (Dir = '') then Exit;
  D := DirKey(Dir);
  repeat
    MigrateDir(D);
    P := ExtractFileDir(D);
    if (P = D) or (P = '') then Break;
    D := P;
  until False;
end;

procedure MigrateRemembered(Background: Boolean);
var
  L: TStringList;
  I: Integer;
  S: string;
begin
  if not ContextEnabled or not FileExists(ConfigDir + 'tagfiles') then Exit;
  L := TStringList.Create;
  try
    try
      L.LoadFromFile(ConfigDir + 'tagfiles');
    except
      Exit;
    end;
    for I := 0 to L.Count - 1 do
    begin
      if Background and MigrateStop then Break;
      S := L[I];
      if ExtractFileName(S) = TagSourceMark then
        MigrateDir(DirKey(ExtractFileDir(S)), Background)
      // <dir>/.otb/context.db, as older otbs wrote it
      else if (ExtractFileName(S) = LegacyDbName) and
        (ExtractFileName(ExtractFileDir(S)) = ContextDirName) then
        MigrateDir(DirKey(ExtractFileDir(ExtractFileDir(S))), Background);
    end;
  finally
    L.Free;
  end;
end;

type
  TMigrateThread = class(TThread)
  private
    FMoving: string;    // the folder being moved ('' when done); CtxLock
    FMovedAny: Boolean;
    procedure ShowMoving;
    procedure ShowDone;
  protected
    procedure Execute; override;
  end;

var
  BgMigrate: TMigrateThread = nil;

procedure TMigrateThread.Execute;
begin
  try
    MigrateRemembered(True);
  except
  end;
  if not MigrateStop then Queue(@ShowDone);
end;

procedure TMigrateThread.ShowMoving;
var
  F: string;
begin
  EnterCriticalSection(CtxLock);
  try
    F := FMoving;
  finally
    LeaveCriticalSection(CtxLock);
  end;
  if F <> '' then
    MainForm.ShowMsg('Moving ' + F + ' into ' + CentralDbFile +
      ' in the background (a big tree''s tags take a while)...');
end;

procedure TMigrateThread.ShowDone;
var
  Dirs: TStringArray;
begin
  if not FMovedAny then Exit;
  Dirs := TakeMigrated;
  if Assigned(OnMovedInBackground) then OnMovedInBackground(Dirs);
  MainForm.ShowMsg(Format('Done moving .otb folders into %s in the background (%d moved; Messages tab).',
    [CentralDbFile, Length(Dirs)]));
end;

procedure NoteBackgroundMove(const Folder: string);
begin
  if (BgMigrate = nil) or (TThread.CurrentThread <> BgMigrate) then Exit;
  EnterCriticalSection(CtxLock);
  try
    BgMigrate.FMoving := Folder;
    BgMigrate.FMovedAny := True;
  finally
    LeaveCriticalSection(CtxLock);
  end;
  TThread.Queue(BgMigrate, @BgMigrate.ShowMoving);
end;

procedure MigrateRememberedInBackground;
begin
  if not ContextEnabled or not UsingCentral then Exit;
  StopBackgroundMigration;
  MigrateStop := False;
  BgMigrate := TMigrateThread.Create(True);
  BgMigrate.FreeOnTerminate := False;
  BgMigrate.Start;
end;

procedure StopBackgroundMigration;
begin
  if BgMigrate = nil then Exit;
  MigrateStop := True;
  BgMigrate.WaitFor;
  TThread.RemoveQueuedEvents(BgMigrate);
  FreeAndNil(BgMigrate);
  MigrateStop := False;
end;

function TakeMigrated: TStringArray;
begin
  EnterCriticalSection(CtxLock);
  try
    Result := Migrated.ToStringArray;
    Migrated.Clear;
  finally
    LeaveCriticalSection(CtxLock);
  end;
end;

procedure SetStore(Central: Boolean);
begin
  LoadStore;
  FCentral := Central;
  FChosen := True;
  try
    WriteFileText(StoreFile, StoreName);
  except
  end;
  EnterCriticalSection(CtxLock);
  try
    DirIds.Clear;
  finally
    LeaveCriticalSection(CtxLock);
  end;
  InterLockedIncrement(ContextEpoch);
  if not Central then StopBackgroundMigration
  else if ContextEnabled then
  begin
    // the start directory's context is in use: at once
    MigrateLegacyAbove(SessionDir);
    MigrateRememberedInBackground;
  end;
end;

function FileStamp(const FN: string; out Size: Int64): Int64;
begin
  Result := FileAgeUTF8(FN);
  Size := FileSizeUtf8(FN);
end;

{ ---- file context ---- }

procedure SaveFileLayoutTo(Db: TCtxDb; B: TBuffer); forward;

procedure LoadFileContext(B: TBuffer);
var
  Db: TCtxDb;
  St: TCtxStmt;
  Name: string;
  Size, Stamp, StoredSize, StoredStamp: Int64;
  Same, Custom: Boolean;
  P: TFoldPairs;
  N, Cnt: Integer;
  F1, F2: Int64;
  R: TFoldRules;
  Rl: TFoldRule;
  St2: TFoldState;
begin
  if not ContextEnabled or (B.FileName = '') or not FileExists(B.FileName) then Exit;
  Db := OpenContextDb(ExtractFileDir(B.FileName), False);
  if Db = nil then Exit;
  Name := ExtractFileName(B.FileName);
  try
    try
      St := Db.Prepare('SELECT line, col, top_line, fold_state, custom_patterns, mtime, size FROM files WHERE name = ? AND dir = :dir');
      try
        St.Bind(1, Name);
        if not St.Step then Exit;
        Stamp := FileStamp(B.FileName, Size);
        StoredStamp := St.Int(5);
        StoredSize := St.Int(6);
        // collapsed folds only fit the text they were taken from
        Same := (StoredStamp = Stamp) and (StoredSize = Size);
        Cnt := B.TotalLines;
        B.Caret := Point(Max(1, St.Int(1)), EnsureRange(St.Int(0), 1, Max(1, Cnt)));
        B.TopLine := EnsureRange(St.Int(2), 1, Max(1, Cnt));
        if Same and (B.Folds <> nil) then B.FoldState := St.Str(3);
        // a large file's collapsed folds (bigfold.pas): "big:" and the
        // ranges; the window is loaded again without them
        if Same and B.IsLarge and (B.Big <> nil) and (Copy(St.Str(3), 1, 4) = 'big:') then
        begin
          B.Big.SetStateText(Copy(St.Str(3), 5, MaxInt));
          if B.Big.CollapsedCount > 0 then B.RefreshWindow;
        end;
        Custom := St.Int(4) <> 0;
      finally
        St.Free;
      end;
      if Custom then
      begin
        P := nil;
        N := 0;
        St := Db.Prepare('SELECT begin_re, end_re FROM file_patterns WHERE name = ? AND dir = :dir ORDER BY ord');
        try
          St.Bind(1, Name);
          while St.Step do
          begin
            SetLength(P, N + 1);
            P[N].BeginRe := St.Str(0);
            P[N].EndRe := St.Str(1);
            Inc(N);
          end;
        finally
          St.Free;
        end;
        try
          B.FoldRules.SetPairs(P);
          B.FoldRules.Custom := True;
        except
          // a bad stored expression: keep the pattern file's pairs
        end;
      end;
      R := nil;
      St := Db.Prepare('SELECT kind, label, begin_re, end_re, first_line, last_line, state' +
        ' FROM fold_rules WHERE name = ? AND dir = :dir ORDER BY ord');
      try
        St.Bind(1, Name);
        while St.Step do
        begin
          if St.Str(0) = 'regex' then Rl := NewFoldRule(frRegex)
          else Rl := NewFoldRule(frLines);
          Rl.Name := St.Str(1);
          Rl.BeginRe := St.Str(2);
          Rl.EndRe := St.Str(3);
          Rl.First := St.Int(4) - 1;
          Rl.Last := Min(St.Int(5), Cnt) - 1;
          if ParseFoldState(St.Str(6), St2) then Rl.State := St2;
          // a rule that no longer fits (bad expression, lines gone) is dropped
          if CheckRule(Rl) <> '' then Continue;
          SetLength(R, Length(R) + 1);
          R[High(R)] := Rl;
        end;
      finally
        St.Free;
      end;
      if R = nil then
      begin
        // from before there were rules: the regions marked by hand
        St := Db.Prepare('SELECT first_line, last_line FROM file_folds WHERE name = ? AND dir = :dir ORDER BY first_line, last_line DESC');
        try
          St.Bind(1, Name);
          while St.Step do
          begin
            F1 := St.Int(0);
            F2 := Min(St.Int(1), Cnt);
            if (F1 >= 1) and (F2 > F1) then
            begin
              Rl := NewFoldRule(frLines);
              Rl.First := F1 - 1;
              Rl.Last := F2 - 1;
              Rl.State := fsExpanded;   // the stored fold state says what was folded
              SetLength(R, Length(R) + 1);
              R[High(R)] := Rl;
            end;
          end;
        finally
          St.Free;
        end;
      end;
      try
        B.FoldRules.SetRules(R);
      except
        B.FoldRules.ClearManual;
      end;
      // the stored folds do not fit the text: fold as the rules say
      B.FoldRules.StatesPending := not Same;
    except
      // unreadable context: the file opens as it is
    end;
  finally
    Db.Free;
  end;
end;

procedure SaveFileContextTo(Db: TCtxDb; B: TBuffer);
var
  St: TCtxStmt;
  Name: string;
  Size, Stamp: Int64;
  I: Integer;
  Rule: TFoldRule;
begin
  Name := ExtractFileName(B.FileName);
  if FileExists(B.FileName) and not B.Modified then
    Stamp := FileStamp(B.FileName, Size)
  else
  begin
    // the text differs from the file: its collapsed folds will not fit
    Stamp := -1;
    Size := -1;
  end;
  St := Db.Prepare('INSERT OR REPLACE INTO files (name, line, col, top_line, fold_state,' +
    ' custom_patterns, encoding, mtime, size, saved_at, dir) VALUES (?,?,?,?,?,?,?,?,?,?,:dir)');
  try
    St.Bind(1, Name);
    St.Bind(2, Int64(B.Caret.Y));
    St.Bind(3, Int64(B.Caret.X));
    St.Bind(4, Int64(B.TopLine));
    if B.Folds <> nil then St.Bind(5, B.FoldState)
    else if B.IsLarge and (B.Big <> nil) then St.Bind(5, 'big:' + B.Big.StateText)
    else St.Bind(5, '');
    St.Bind(6, Int64(Ord(B.FoldRules.Custom)));
    St.Bind(7, EncodingName(B.Encoding));
    St.Bind(8, Stamp);
    St.Bind(9, Size);
    St.Bind(10, FormatDateTime('yyyy-mm-dd hh:nn:ss', Now));
    St.Step;
  finally
    St.Free;
  end;
  SaveFileLayoutTo(Db, B);
  St := Db.Prepare('DELETE FROM file_folds WHERE name = ? AND dir = :dir');
  try
    St.Bind(1, Name);
    St.Step;
  finally
    St.Free;
  end;
  St := Db.Prepare('DELETE FROM fold_rules WHERE name = ? AND dir = :dir');
  try
    St.Bind(1, Name);
    St.Step;
  finally
    St.Free;
  end;
  St := Db.Prepare('DELETE FROM file_patterns WHERE name = ? AND dir = :dir');
  try
    St.Bind(1, Name);
    St.Step;
  finally
    St.Free;
  end;
  St := Db.Prepare('INSERT INTO fold_rules (name, ord, kind, label, begin_re, end_re,' +
    ' first_line, last_line, state, dir) VALUES (?,?,?,?,?,?,?,?,?,:dir)');
  try
    for I := 0 to B.FoldRules.RuleCount - 1 do
    begin
      Rule := B.FoldRules.Rules[I];
      St.Reset;
      St.Bind(1, Name);
      St.Bind(2, Int64(I + 1));
      if Rule.Kind = frRegex then St.Bind(3, 'regex') else St.Bind(3, 'lines');
      St.Bind(4, Rule.Name);
      if Rule.Kind = frRegex then
      begin
        St.Bind(5, Rule.BeginRe);
        St.Bind(6, Rule.EndRe);
      end
      else
      begin
        St.Bind(7, Int64(Rule.First + 1));
        St.Bind(8, Int64(Rule.Last + 1));
      end;
      St.Bind(9, FoldStateName(Rule.State));
      St.Step;
    end;
  finally
    St.Free;
  end;
  St := Db.Prepare('INSERT INTO file_patterns (name, ord, begin_re, end_re, dir) VALUES (?,?,?,?,:dir)');
  try
    for I := 0 to High(B.FoldRules.Pairs) do
    begin
      St.Reset;
      St.Bind(1, Name);
      St.Bind(2, Int64(I + 1));
      St.Bind(3, B.FoldRules.Pairs[I].BeginRe);
      St.Bind(4, B.FoldRules.Pairs[I].EndRe);
      St.Step;
    end;
  finally
    St.Free;
  end;
end;

procedure SaveFileContext(B: TBuffer);
var
  Db: TCtxDb;
begin
  if not ContextEnabled or (B.FileName = '') then Exit;
  if not DirectoryExists(ExtractFileDir(B.FileName)) then Exit;
  Db := OpenContextDb(ExtractFileDir(B.FileName), True);
  if Db = nil then Exit;
  try
    Db.Exec('BEGIN');
    try
      SaveFileContextTo(Db, B);
      Db.Exec('COMMIT');
    except
      Db.Exec('ROLLBACK');
      raise;
    end;
  finally
    Db.Free;
  end;
end;

{ ---- views ---- }

function InLayout(F: TEditorFrame): Boolean;
var
  C: TControl;
begin
  C := F;
  while C <> nil do
  begin
    if (C = MainForm.WindowHost) or (C = MainForm.ZoomHost) then Exit(True);
    C := C.Parent;
  end;
  Result := False;
end;

procedure RememberViews;
var
  I: Integer;
  F: TEditorFrame;
  Done: TList;
begin
  Done := TList.Create;
  try
    F := MainForm.FocusFrame;
    if (F <> nil) and (F.Buffer <> nil) then
    begin
      F.RememberPosition;
      Done.Add(F.Buffer);
    end;
    for I := 0 to MainForm.Frames.Count - 1 do
    begin
      F := TEditorFrame(MainForm.Frames[I]);
      if (F.Buffer = nil) or (Done.IndexOf(F.Buffer) >= 0) or not InLayout(F) then Continue;
      F.RememberPosition;
      Done.Add(F.Buffer);
    end;
  finally
    Done.Free;
  end;
end;

{ ---- session ---- }

function SessionPath(const FileName: string): string;
var
  D: string;
begin
  D := IncludeTrailingPathDelimiter(SessionDir);
  if (D <> PathDelim) and (CompareFilenames(Copy(FileName, 1, Length(D)), D) = 0) then
    Result := Copy(FileName, Length(D) + 1, MaxInt)
  else
    Result := FileName;
end;

function SessionFile(const Path: string): string;
begin
  if FilenameIsAbsolute(Path) then Result := Path
  else Result := IncludeTrailingPathDelimiter(SessionDir) + Path;
end;

type
  { builds the layout text of a tile tree and lists its views }
  TLayoutWriter = class
    Views: TList;
    constructor Create;
    destructor Destroy; override;
    function Encode(C: TControl): string;
  end;

constructor TLayoutWriter.Create;
begin
  Views := TList.Create;
end;

destructor TLayoutWriter.Destroy;
begin
  Views.Free;
  inherited Destroy;
end;

{ v<n> for a view; h<ratio>(a,b) side by side; s<ratio>(a,b) stacked }
function TLayoutWriter.Encode(C: TControl): string;
var
  P: TSplitPanel;
begin
  if C is TEditorFrame then
  begin
    Views.Add(C);
    Result := 'v' + IntToStr(Views.Count);
  end
  else if C is TSplitPanel then
  begin
    P := TSplitPanel(C);
    if P.Stacked then Result := 's' else Result := 'h';
    Result := Result + FormatFloat('0.####', P.Ratio, FS) + '(' + Encode(P.First) + ',' +
      Encode(P.Second) + ')';
  end
  else
    Result := '';
end;

function BriefRoot: TControl;
var
  I: Integer;
  H: TWinControl;
begin
  H := MainForm.WindowHost;
  for I := 0 to H.ControlCount - 1 do
    if (H.Controls[I] is TEditorFrame) or (H.Controls[I] is TSplitPanel) then
      Exit(H.Controls[I]);
  Result := nil;
end;

{ the top-level windows: nil for the Brief window area, else MDI children }
procedure ListWindows(L: TList);
begin
  if MainForm.Mdi then
    MainForm.ListChildren(L)
  else
    L.Add(nil);
end;

function WindowRoot(W: Pointer): TControl;
begin
  if W = nil then Result := BriefRoot else Result := TMdiChild(W).Root;
end;

function ChildStateName(C: TMdiChild): string;
begin
  case C.State of
    msMaximized: Result := 'maximized';
    msMinimized: Result := 'minimized';
  else
    Result := 'normal';
  end;
end;

{ Stores the window split into views of B only (a window holding just one
  view of it drops what was stored). A window shared with other files, or
  none at all, leaves the stored layout as it was. }
procedure SaveFileLayoutTo(Db: TCtxDb; B: TBuffer);
var
  L: TList;
  W: TLayoutWriter;
  I, J, ActiveId: Integer;
  Lay, Best, StateS: string;
  BestWin: Pointer;
  BestViews: TList;
  AllB, Single: Boolean;
  F: TEditorFrame;
  St: TCtxStmt;
  R: TRect;
  C: TMdiChild;
begin
  if MainForm.ZoomHost.Visible then Exit;   // a zoomed view is outside its tree
  L := TList.Create;
  BestViews := TList.Create;
  try
    ListWindows(L);
    Best := '';
    BestWin := nil;
    Single := False;
    for I := 0 to L.Count - 1 do
    begin
      W := TLayoutWriter.Create;
      try
        Lay := W.Encode(WindowRoot(L[I]));
        if W.Views.Count = 0 then Continue;
        AllB := True;
        for J := 0 to W.Views.Count - 1 do
          if TEditorFrame(W.Views[J]).Buffer <> B then AllB := False;
        if not AllB then Continue;
        if W.Views.Count = 1 then
          Single := True
        else if Best = '' then
        begin
          Best := Lay;
          BestWin := L[I];
          BestViews.Assign(W.Views);
        end;
      finally
        W.Free;
      end;
    end;
    if (Best = '') and not Single then Exit;

    St := Db.Prepare('DELETE FROM file_layout WHERE name = ? AND dir = :dir');
    try
      St.Bind(1, ExtractFileName(B.FileName));
      St.Step;
    finally
      St.Free;
    end;
    St := Db.Prepare('DELETE FROM file_views WHERE name = ? AND dir = :dir');
    try
      St.Bind(1, ExtractFileName(B.FileName));
      St.Step;
    finally
      St.Free;
    end;
    if Best = '' then Exit;

    if BestWin = nil then
    begin
      StateS := 'brief';
      R := Rect(0, 0, 0, 0);
    end
    else
    begin
      C := TMdiChild(BestWin);
      StateS := ChildStateName(C);
      if C.State = msNormal then R := C.BoundsRect else R := C.NormalBounds;
    end;
    St := Db.Prepare('INSERT INTO file_layout (name, mode, state, x, y, w, h, layout, dir) VALUES (?,?,?,?,?,?,?,?,:dir)');
    try
      St.Bind(1, ExtractFileName(B.FileName));
      if MainForm.Mdi then St.Bind(2, 'mdi') else St.Bind(2, 'brief');
      St.Bind(3, StateS);
      St.Bind(4, Int64(R.Left));
      St.Bind(5, Int64(R.Top));
      St.Bind(6, Int64(R.Right - R.Left));
      St.Bind(7, Int64(R.Bottom - R.Top));
      St.Bind(8, Best);
      St.Step;
    finally
      St.Free;
    end;
    // the focused view, else the first
    ActiveId := 0;
    for J := 0 to BestViews.Count - 1 do
      if BestViews[J] = Pointer(MainForm.FocusFrame) then ActiveId := J;
    St := Db.Prepare('INSERT INTO file_views (name, id, line, col, top_line, fold_state, active, dir) VALUES (?,?,?,?,?,?,?,:dir)');
    try
      for J := 0 to BestViews.Count - 1 do
      begin
        F := TEditorFrame(BestViews[J]);
        St.Reset;
        St.Bind(1, ExtractFileName(B.FileName));
        St.Bind(2, Int64(J + 1));
        St.Bind(3, B.WinToAbs(F.Editor.CaretY));
        St.Bind(4, Int64(F.Editor.CaretX));
        St.Bind(5, B.WinToAbs(F.Editor.TopLine));
        if B.Folds <> nil then St.Bind(6, F.Editor.FoldState) else St.Bind(6, '');
        St.Bind(7, Int64(Ord(J = ActiveId)));
        St.Step;
      end;
    finally
      St.Free;
    end;
  finally
    BestViews.Free;
    L.Free;
  end;
end;

var
  StartSignature: string = '';

{ what the session would record about the windows: mode, each window's
  tile tree (with ratios) and state, the files its views show, the open
  files. MDI window positions are left out (they settle as the form shows). }
function SessionSignature: string;
var
  L: TList;
  W: TLayoutWriter;
  I, J: Integer;
  F: TEditorFrame;
begin
  if MainForm.Mdi then Result := 'mdi' else Result := 'brief';
  for I := 0 to MainForm.Buffers.Count - 1 do
    Result := Result + '|b:' + MainForm.Buffers[I].FileName;
  L := TList.Create;
  try
    ListWindows(L);
    for I := 0 to L.Count - 1 do
    begin
      W := TLayoutWriter.Create;
      try
        Result := Result + '|w:' + W.Encode(WindowRoot(L[I]));
        if L[I] <> nil then Result := Result + ':' + ChildStateName(TMdiChild(L[I]));
        for J := 0 to W.Views.Count - 1 do
        begin
          F := TEditorFrame(W.Views[J]);
          if F.Buffer <> nil then Result := Result + '|v:' + F.Buffer.FileName;
        end;
      finally
        W.Free;
      end;
    end;
  finally
    L.Free;
  end;
end;

procedure NoteSessionStart;
begin
  StartSignature := SessionSignature;
end;

procedure SaveSessionTo(Db: TCtxDb);
var
  W: TLayoutWriter;
  St, SV: TCtxStmt;
  I, J, First: Integer;
  B: TBuffer;
  F: TEditorFrame;
  L: TList;
  C: TMdiChild;
  R: TRect;
  Lay, StateS: string;
begin
  Db.Exec('DELETE FROM session WHERE dir = :dir; DELETE FROM session_buffers WHERE dir = :dir;' +
    ' DELETE FROM session_windows WHERE dir = :dir; DELETE FROM session_views WHERE dir = :dir;');
  St := Db.Prepare('INSERT INTO session (key, value, dir) VALUES (?, ?, :dir)');
  try
    St.Bind(1, 'window_mode');
    if MainForm.Mdi then St.Bind(2, 'mdi') else St.Bind(2, 'brief');
    St.Step;
    St.Reset;
    St.Bind(1, 'saved_at');
    St.Bind(2, FormatDateTime('yyyy-mm-dd hh:nn:ss', Now));
    St.Step;
  finally
    St.Free;
  end;
  St := Db.Prepare('INSERT INTO session_buffers (ord, path, dir) VALUES (?, ?, :dir)');
  try
    J := 0;
    for I := 0 to MainForm.Buffers.Count - 1 do
    begin
      B := MainForm.Buffers[I];
      if B.FileName = '' then Continue;
      Inc(J);
      St.Reset;
      St.Bind(1, Int64(J));
      St.Bind(2, SessionPath(B.FileName));
      St.Step;
    end;
  finally
    St.Free;
  end;
  W := TLayoutWriter.Create;
  L := TList.Create;
  St := Db.Prepare('INSERT INTO session_windows (ord, state, x, y, w, h, layout, dir) VALUES (?,?,?,?,?,?,?,:dir)');
  SV := Db.Prepare('INSERT INTO session_views (id, path, line, col, top_line, fold_state, active, dir) VALUES (?,?,?,?,?,?,?,:dir)');
  try
    MainForm.Unzoom;
    if MainForm.Mdi then
      MainForm.ListChildren(L)
    else
      L.Add(nil);
    for I := 0 to L.Count - 1 do
    begin
      First := W.Views.Count;
      if L[I] = nil then
      begin
        Lay := W.Encode(BriefRoot);
        StateS := 'brief';
        R := Rect(0, 0, 0, 0);
      end
      else
      begin
        C := TMdiChild(L[I]);
        Lay := W.Encode(C.Root);
        case C.State of
          msMaximized: StateS := 'maximized';
          msMinimized: StateS := 'minimized';
        else
          StateS := 'normal';
        end;
        if C.State = msNormal then R := C.BoundsRect else R := C.NormalBounds;
      end;
      if Lay = '' then Continue;
      St.Reset;
      St.Bind(1, Int64(I + 1));
      St.Bind(2, StateS);
      St.Bind(3, Int64(R.Left));
      St.Bind(4, Int64(R.Top));
      St.Bind(5, Int64(R.Right - R.Left));
      St.Bind(6, Int64(R.Bottom - R.Top));
      St.Bind(7, Lay);
      St.Step;
      for J := First to W.Views.Count - 1 do
      begin
        F := TEditorFrame(W.Views[J]);
        SV.Reset;
        SV.Bind(1, Int64(J + 1));
        if (F.Buffer <> nil) and (F.Buffer.FileName <> '') then
          SV.Bind(2, SessionPath(F.Buffer.FileName))
        else
          SV.Bind(2, '');
        SV.Bind(3, F.Buffer.WinToAbs(F.Editor.CaretY));
        SV.Bind(4, Int64(F.Editor.CaretX));
        SV.Bind(5, F.Buffer.WinToAbs(F.Editor.TopLine));
        if F.Buffer.Folds <> nil then SV.Bind(6, F.Editor.FoldState) else SV.Bind(6, '');
        SV.Bind(7, Int64(Ord(F = MainForm.FocusFrame)));
        SV.Step;
      end;
    end;
  finally
    SV.Free;
    St.Free;
    L.Free;
    W.Free;
  end;
end;

{ the main window, as "<state> <x> <y> <w> <h>": its restored bounds when
  maximized. Kept even when the rest of the session is not rewritten. }
var
  { the main window's bounds when last seen in its normal state (LCL's
    Restored* lose them when it starts maximized) }
  MainNormal: TRect;

procedure NoteMainWindowBounds;
begin
  if (MainForm <> nil) and (MainForm.WindowState = wsNormal) and MainForm.Visible then
    MainNormal := MainForm.BoundsRect;
end;

function MainWindowText: string;
var
  F: TForm;
  V: string;
begin
  F := MainForm;
  if F.WindowState = wsMaximized then
  begin
    if MainNormal.Right > MainNormal.Left then
      V := Format('maximized %d %d %d %d', [MainNormal.Left, MainNormal.Top,
        MainNormal.Right - MainNormal.Left, MainNormal.Bottom - MainNormal.Top])
    else
      V := Format('maximized %d %d %d %d', [F.RestoredLeft, F.RestoredTop,
        F.RestoredWidth, F.RestoredHeight]);
  end
  else
    V := Format('normal %d %d %d %d', [F.Left, F.Top, F.Width, F.Height]);
  Result := V;
end;

procedure SaveMainWindowGlobal;
begin
  if MainForm = nil then Exit;
  try
    ForceDirectories(ConfigDir);
    WriteFileText(ConfigDir + 'mainwindow', MainWindowText);
  except
  end;
end;

procedure SaveMainWindowTo(Db: TCtxDb);
var
  St: TCtxStmt;
begin
  St := Db.Prepare('INSERT OR REPLACE INTO session (key, value, dir) VALUES (''main_window'', ?, :dir)');
  try
    St.Bind(1, MainWindowText);
    St.Step;
  finally
    St.Free;
  end;
end;

procedure RestoreMainWindow;
var
  Db: TCtxDb;
  St: TCtxStmt;
  V: TStringArray;
  R, D: TRect;
  W, H: Integer;
begin
  V := nil;
  // this directory's
  if ContextEnabled and (SessionDir <> '') then
  begin
    Db := OpenContextDb(SessionDir, False);
    if Db <> nil then
    try
      St := Db.Prepare('SELECT value FROM session WHERE key = ''main_window'' AND dir = :dir');
      try
        if St.Step then V := St.Str(0).Split(' ');
      finally
        St.Free;
      end;
    finally
      Db.Free;
    end;
  end;
  // else the last one anywhere
  if (Length(V) <> 5) and FileExists(ConfigDir + 'mainwindow') then
  try
    V := Trim(ReadFileText(ConfigDir + 'mainwindow')).Split(' ');
  except
    V := nil;
  end;
  if Length(V) <> 5 then Exit;
  W := StrToIntDef(V[3], 0);
  H := StrToIntDef(V[4], 0);
  if (W < 200) or (H < 150) then Exit;
  W := Min(W, Screen.DesktopWidth);
  H := Min(H, Screen.DesktopHeight);
  R := Bounds(StrToIntDef(V[1], 0), StrToIntDef(V[2], 0), W, H);
  // off every screen (a monitor gone): keep the size, centre it
  if not IntersectRect(D, R, Screen.DesktopRect) then
    R := Bounds(Screen.DesktopRect.Left + (Screen.DesktopWidth - W) div 2,
      Screen.DesktopRect.Top + (Screen.DesktopHeight - H) div 2, W, H);
  MainForm.Position := poDesigned;
  MainForm.BoundsRect := R;
  MainNormal := R;
  if V[0] = 'maximized' then MainForm.WindowState := wsMaximized;
end;

function HasSession(Db: TCtxDb): Boolean;
var
  St: TCtxStmt;
begin
  St := Db.Prepare('SELECT 1 FROM session_windows WHERE dir = :dir LIMIT 1');
  try
    Result := St.Step;
  finally
    St.Free;
  end;
end;

function SaveContext(AForce: Boolean): string;
var
  Db: TCtxDb;
  I: Integer;
begin
  Result := '';
  if not ContextEnabled then Exit;
  if not ContextAvailable then Exit('SQLite (libsqlite3) is not available');
  MainForm.Unzoom;
  RememberViews;
  for I := 0 to MainForm.Buffers.Count - 1 do
  try
    SaveFileContext(MainForm.Buffers[I]);
  except
    on E: Exception do
      if Result = '' then Result := MainForm.Buffers[I].FileName + ': ' + E.Message;
  end;
  if SessionDir = '' then Exit;
  Db := OpenContextDb(SessionDir, True);
  if Db = nil then
  begin
    if Result = '' then Result := 'cannot write ' + ContextDbOf(SessionDir);
    Exit;
  end;
  try
    // started with named files and nothing changed: keep the stored session
    // (there is one to keep)
    try
      if SessionFromFiles and not AForce and (SessionSignature = StartSignature) and
        HasSession(Db) then
      begin
        SaveMainWindowTo(Db);
        Exit;
      end;
      Db.Exec('BEGIN');
      try
        SaveSessionTo(Db);
        SaveMainWindowTo(Db);
        Db.Exec('COMMIT');
      except
        Db.Exec('ROLLBACK');
        raise;
      end;
    except
      on E: Exception do
        if Result = '' then Result := 'session: ' + E.Message;
    end;
  finally
    Db.Free;
  end;
end;

{ ---- restoring ---- }

type
  TViewRec = record
    Path: string;
    Line, Col, Top: Int64;
    FoldState: string;
    Active: Boolean;
  end;

  TRestorer = class
    Views: array of TViewRec;
    Fallback: TBuffer;
    ActiveFrame: TEditorFrame;
    function ViewIndex(Id: Integer): Integer;
    procedure ShowView(F: TEditorFrame; Id: Integer);
    procedure Build(F: TEditorFrame; const S: string; var P: Integer);
  end;

var
  ViewIds: array of Integer;

function TRestorer.ViewIndex(Id: Integer): Integer;
begin
  for Result := 0 to High(ViewIds) do
    if ViewIds[Result] = Id then Exit;
  Result := -1;
end;

procedure TRestorer.ShowView(F: TEditorFrame; Id: Integer);
var
  I: Integer;
  B: TBuffer;
  V: TViewRec;
begin
  I := ViewIndex(Id);
  B := nil;
  if I >= 0 then
  begin
    V := Views[I];
    if V.Path <> '' then B := MainForm.Buffers.FindByFile(SessionFile(V.Path));
  end;
  if B = nil then
  begin
    F.ShowBuffer(Fallback);
    Exit;
  end;
  F.ShowBuffer(B);
  // set here: the view may have shown B already (ShowBuffer did nothing)
  if (B.Folds <> nil) and (V.FoldState <> '') then
  try
    F.Editor.FoldState := V.FoldState;
  except
  end;
  V.Line := Max(1, Min(V.Line, B.TotalLines));
  if B.Doc <> nil then
    // a large file: bring the line into its window
    MainForm.EnsureLargeWindow(F, V.Line, True);
  F.Editor.CaretXY := Point(Max(1, V.Col), Max(1, B.AbsToWin(V.Line)));
  F.Editor.TopLine := Max(1, B.AbsToWin(Min(V.Top, B.TotalLines)));
  if V.Active then ActiveFrame := F;
end;

procedure TRestorer.Build(F: TEditorFrame; const S: string; var P: Integer);
var
  Kind: Char;
  Start: Integer;
  R: Double;
  G: TEditorFrame;
  Panel: TSplitPanel;
begin
  if P > Length(S) then raise ECtxError.Create('layout ends early');
  Kind := S[P];
  Inc(P);
  Start := P;
  while (P <= Length(S)) and (S[P] in ['0'..'9', '.']) do Inc(P);
  case Kind of
    'v':
      ShowView(F, StrToInt(Copy(S, Start, P - Start)));
    'h', 's':
      begin
        R := StrToFloat(Copy(S, Start, P - Start), FS);
        if (P > Length(S)) or (S[P] <> '(') then raise ECtxError.Create('layout: ( expected');
        Inc(P);
        G := MainForm.NewFrame;
        if Kind = 's' then SplitWindow(F, G, dirDown) else SplitWindow(F, G, dirRight);
        G.ShowBuffer(Fallback);
        if F.Parent is TSplitPanel then
        begin
          Panel := TSplitPanel(F.Parent);
          Panel.Ratio := R;
        end;
        Build(F, S, P);
        if (P > Length(S)) or (S[P] <> ',') then raise ECtxError.Create('layout: , expected');
        Inc(P);
        Build(G, S, P);
        if (P > Length(S)) or (S[P] <> ')') then raise ECtxError.Create('layout: ) expected');
        Inc(P);
      end;
  else
    raise ECtxError.CreateFmt('layout: unexpected "%s"', [Kind]);
  end;
end;

function RestoreSession: Boolean;
var
  Db: TCtxDb;
  St: TCtxStmt;
  Paths: TStringList;
  Wins: TStringList;   // layout, Objects = index into the window records
  States: array of string;
  Bounds_: array of TRect;
  Rs: TRestorer;
  I, N, P: Integer;
  FN, Mode: string;
  B, B0: TBuffer;
  F: TEditorFrame;
  C, C0: TMdiChild;
  L: TList;
begin
  Result := False;
  if not ContextEnabled or (SessionDir = '') then Exit;
  // only over the untouched start-up window: one view of an empty buffer
  if (MainForm.Buffers.Count <> 1) or (MainForm.Frames.Count <> 1) then Exit;
  B0 := MainForm.Buffers[0];
  if (B0.FileName <> '') or B0.Modified then Exit;
  Db := OpenContextDb(SessionDir, False);
  if Db = nil then Exit;
  Paths := TStringList.Create;
  Wins := TStringList.Create;
  Rs := TRestorer.Create;
  try
    try
      Mode := '';
      St := Db.Prepare('SELECT value FROM session WHERE key = ''window_mode'' AND dir = :dir');
      try
        if St.Step then Mode := St.Str(0);
      finally
        St.Free;
      end;
      St := Db.Prepare('SELECT path FROM session_buffers WHERE dir = :dir ORDER BY ord');
      try
        while St.Step do Paths.Add(St.Str(0));
      finally
        St.Free;
      end;
      St := Db.Prepare('SELECT state, x, y, w, h, layout FROM session_windows WHERE dir = :dir ORDER BY ord');
      try
        while St.Step do
        begin
          N := Wins.Count;
          SetLength(States, N + 1);
          SetLength(Bounds_, N + 1);
          States[N] := St.Str(0);
          Bounds_[N] := Bounds(St.Int(1), St.Int(2), St.Int(3), St.Int(4));
          Wins.Add(St.Str(5));
        end;
      finally
        St.Free;
      end;
      St := Db.Prepare('SELECT id, path, line, col, top_line, fold_state, active FROM session_views WHERE dir = :dir ORDER BY id');
      try
        while St.Step do
        begin
          N := Length(Rs.Views);
          SetLength(Rs.Views, N + 1);
          SetLength(ViewIds, N + 1);
          ViewIds[N] := St.Int(0);
          Rs.Views[N].Path := St.Str(1);
          Rs.Views[N].Line := St.Int(2);
          Rs.Views[N].Col := St.Int(3);
          Rs.Views[N].Top := St.Int(4);
          Rs.Views[N].FoldState := St.Str(5);
          Rs.Views[N].Active := St.Int(6) <> 0;
        end;
      finally
        St.Free;
      end;
    finally
      Db.Free;
    end;

    // the files (missing ones are left out)
    for I := 0 to Paths.Count - 1 do
    begin
      FN := SessionFile(Paths[I]);
      SplashDetail(Format('%s (%d of %d)', [FN, I + 1, Paths.Count]));
      if FileExists(FN) then
      try
        MainForm.OpenBuffer(FN);
      except
      end;
    end;
    if MainForm.Buffers.Count < 2 then Exit;   // nothing could be opened
    Rs.Fallback := MainForm.Buffers[1];

    F := TEditorFrame(MainForm.Frames[0]);
    if (Wins.Count = 0) or ((Mode = 'mdi') <> MainForm.Mdi) then
      // no layout, or one from the other window mode: show the first file
      F.ShowBuffer(Rs.Fallback)
    else if not MainForm.Mdi then
    begin
      P := 1;
      try
        Rs.Build(F, Wins[0], P);
      except
        // a damaged layout: what was built stays
      end;
    end
    else
    begin
      C0 := ChildOf(F);
      for I := 0 to Wins.Count - 1 do
      begin
        if I = 0 then
        begin
          C := C0;
          F.ShowBuffer(Rs.Fallback);
        end
        else
        begin
          C := MainForm.NewChild(Rs.Fallback);
          L := TList.Create;
          try
            ChildFrames(C, L);
            F := TEditorFrame(L[0]);
          finally
            L.Free;
          end;
        end;
        P := 1;
        try
          Rs.Build(F, Wins[I], P);
        except
        end;
        if (Bounds_[I].Right > Bounds_[I].Left) and (Bounds_[I].Bottom > Bounds_[I].Top) then
          C.SetNormalBounds(Bounds_[I]);
        if States[I] = 'maximized' then
        begin
          if C.State <> msMaximized then C.Maximize;
        end
        else if States[I] = 'minimized' then
        begin
          if C.State <> msMinimized then C.Minimize;
        end
        else if C.State <> msNormal then
          C.Restore;
      end;
    end;

    // the empty start-up buffer goes unless something still shows it
    B := B0;
    N := 0;
    for I := 0 to MainForm.Frames.Count - 1 do
      if TEditorFrame(MainForm.Frames[I]).Buffer = B then Inc(N);
    if N = 0 then MainForm.CloseBuffer(B);

    if Rs.ActiveFrame <> nil then
    begin
      MainForm.SetActiveFrame(Rs.ActiveFrame);
      if MainForm.Mdi and (ChildOf(Rs.ActiveFrame) <> nil) then
        MainForm.ActivateChild(ChildOf(Rs.ActiveFrame));
    end;
    MainForm.UpdateChildren;
    Result := True;
  finally
    ViewIds := nil;
    Rs.Free;
    Wins.Free;
    Paths.Free;
  end;
end;

function RestoreFileLayout(F: TEditorFrame): Boolean;
var
  Db: TCtxDb;
  St: TCtxStmt;
  B: TBuffer;
  Rs: TRestorer;
  Name, Mode, StateS, Lay: string;
  R: TRect;
  N, P: Integer;
  C: TMdiChild;
begin
  Result := False;
  B := F.Buffer;
  if not ContextEnabled or (B = nil) or (B.FileName = '') then Exit;
  Db := OpenContextDb(ExtractFileDir(B.FileName), False);
  if Db = nil then Exit;
  Name := ExtractFileName(B.FileName);
  Rs := TRestorer.Create;
  try
    try
      St := Db.Prepare('SELECT mode, state, x, y, w, h, layout FROM file_layout WHERE name = ? AND dir = :dir');
      try
        St.Bind(1, Name);
        if not St.Step then Exit;
        Mode := St.Str(0);
        StateS := St.Str(1);
        R := Bounds(St.Int(2), St.Int(3), St.Int(4), St.Int(5));
        Lay := St.Str(6);
      finally
        St.Free;
      end;
      St := Db.Prepare('SELECT id, line, col, top_line, fold_state, active FROM file_views WHERE name = ? AND dir = :dir ORDER BY id');
      try
        St.Bind(1, Name);
        while St.Step do
        begin
          N := Length(Rs.Views);
          SetLength(Rs.Views, N + 1);
          SetLength(ViewIds, N + 1);
          ViewIds[N] := St.Int(0);
          Rs.Views[N].Path := B.FileName;
          Rs.Views[N].Line := St.Int(1);
          Rs.Views[N].Col := St.Int(2);
          Rs.Views[N].Top := St.Int(3);
          Rs.Views[N].FoldState := St.Str(4);
          Rs.Views[N].Active := St.Int(5) <> 0;
        end;
      finally
        St.Free;
      end;
    finally
      Db.Free;
    end;
    if (Lay = '') or (Lay[1] = 'v') then Exit;   // not split
    Rs.Fallback := B;
    P := 1;
    try
      Rs.Build(F, Lay, P);
    except
      // a damaged layout: what was built stays
    end;
    C := ChildOf(F);
    if MainForm.Mdi and (C <> nil) and (Mode = 'mdi') then
    begin
      if (R.Right > R.Left) and (R.Bottom > R.Top) then C.SetNormalBounds(R);
      if StateS = 'maximized' then
      begin
        if C.State <> msMaximized then C.Maximize;
      end
      else if StateS = 'minimized' then
      begin
        if C.State <> msMinimized then C.Minimize;
      end
      else if C.State <> msNormal then
        C.Restore;
    end;
    if (Rs.ActiveFrame <> nil) and
      (not MainForm.Mdi or (C = nil) or (C = MainForm.ActiveChild)) then
      MainForm.SetActiveFrame(Rs.ActiveFrame);
    Result := True;
  finally
    ViewIds := nil;
    Rs.Free;
  end;
end;

procedure CmdSaveContext;
var
  E: string;
begin
  if not ContextEnabled then
  begin
    Err('Editing context is off (the context option).');
    Exit;
  end;
  E := SaveContext(True);
  if E <> '' then Err('Context: ' + E)
  else Msg('Context written to ' + StoreWhere(SessionDir) + '.');
end;

initialization
  InitCriticalSection(CtxLock);
  DirIds := TStringList.Create;
  DirIds.CaseSensitive := True;
  DirIds.Sorted := True;
  Schemas := TStringList.Create;
  Schemas.CaseSensitive := True;
  KeyCache := specialize TDictionary<string, string>.Create;
  Looked := TStringList.Create;
  Looked.CaseSensitive := True;
  Looked.Sorted := True;
  HiddenSeen := TStringList.Create;
  HiddenSeen.CaseSensitive := True;
  HiddenSeen.Sorted := True;
  Migrated := TStringList.Create;
  ToolDirs := specialize TDictionary<string, string>.Create;
  RegisterCommand('save_context', @CmdSaveContext,
    'Write the editing context now (session and file context, in each directory''s .otb folder or the central otb.db: the context_store setting; exiting does it too).');
  FS := DefaultFormatSettings;
  FS.DecimalSeparator := '.';

finalization
  Schemas.Free;
  DirIds.Free;
  KeyCache.Free;
  Looked.Free;
  HiddenSeen.Free;
  Migrated.Free;
  ToolDirs.Free;
  DoneCriticalSection(CtxLock);
end.
