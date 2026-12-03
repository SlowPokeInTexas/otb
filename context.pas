unit context;

{ Editing context, kept in SQLite databases in hidden ".otb" directories.

  - Session: the database in the directory otb was started in holds the
    open files, the window layout (tiles, MDI windows) and what each view
    shows. Exiting writes it; starting otb there with no files named
    restores it. When files are named, the session is written on exit only
    if the windows changed (so `otb file` does not wipe a directory's
    split layout).
  - File context: each file's own directory holds, per file name, the
    cursor and top line, the collapsed folds, the fold rules (regex pairs
    and line ranges, each expanded, collapsed or hidden) and the fold regex
    pairs a script set. It is written when the buffer is closed
    and on exit, and read when the file is opened again. A window (the
    Brief window area or one MDI window) split into views of that one file
    is kept with the file too, and rebuilt when the file is named at
    start-up.
  - Tags: the symbols generated for the directory's tree (taggen.pas writes
    them, tagindex.pas reads them). Rows belong to a generation; the meta
    key tags_gen names the complete one, so new tags can be written in small
    steps while the old ones are in use.

  A directory that cannot be written to just gets no context.

  The ".otb" folder is hidden: by its name on Linux, and by the hidden
  attribute too where Windows programs look at it (Windows; under WSL, a
  folder on a Windows drive such as /mnt/c), set when otb makes it. Its
  "tmp" folder holds the working files otb hands to ctags (ContextTempDir),
  so they stay with the project rather than in a temp folder another
  program (a snap ctags, with a /tmp of its own) may not see. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, Types, Controls, Forms, LazFileUtils, sqlite3static, ctypes,
  buffers, folding, editorframe, winlayout, mdiwin, largefile, bigfold;

const
  ContextDirName = '.otb';
  ContextDbName = 'context.db';
  ContextSchema = 1;

var
  { the "context" option; --no-context turns it off from the start }
  ContextEnabled: Boolean = True;
  { the directory whose session is restored and written (the start directory) }
  SessionDir: string = '';
  { files were named at start-up: the session was not restored, so exiting
    writes it only when the windows changed (NoteSessionStart) }
  SessionFromFiles: Boolean = False;

type
  ECtxError = class(Exception);

  TCtxStmt = class;

  { a small SQLite connection }
  TCtxDb = class
  private
    FDb: psqlite3;
    procedure Check(RC: Integer; const What: string);
  public
    constructor Open(const FileName: string);
    { an existing database, never written to }
    constructor OpenRead(const FileName: string);
    procedure BusyTimeout(Ms: Integer);
    destructor Destroy; override;
    procedure Exec(const SQL: string);
    function Prepare(const SQL: string): TCtxStmt;
  end;

  TCtxStmt = class
  private
    FDb: TCtxDb;
    FStmt: psqlite3_stmt;
  public
    destructor Destroy; override;
    procedure Bind(I: Integer; const S: string); overload;
    procedure Bind(I: Integer; V: Int64); overload;
    procedure BindF(I: Integer; V: Double);
    { True while there is a row }
    function Step: Boolean;
    procedure Reset;
    function Str(Col: Integer): string;
    function Int(Col: Integer): Int64;
    function Flt(Col: Integer): Double;
    function IsNull(Col: Integer): Boolean;
  end;

{ False when the SQLite library cannot be loaded }
function ContextAvailable: Boolean;
{ the context database of a directory }
function ContextDbOf(const Dir: string): string;
{ Dir's context folder (<Dir>/.otb); when ACreate, made (and marked hidden)
  if it is not there. '' when it is not there and cannot be made }
function ContextFolder(const Dir: string; ACreate: Boolean): string;
{ the folder for otb's working files about Dir (<Dir>/.otb/tmp), made when
  needed; the system's temp folder when .otb cannot be made }
function ContextTempDir(const Dir: string): string;
{ the same for the project (SessionDir); the system's temp folder when
  context is off or there is no project }
function ProjectTempDir: string;
{ deletes working files in <Dir>/.otb/tmp that otb processes no longer
  running left (a crash); names carry the process id: "tags-<pid>-..." }
procedure CleanContextTemp(const Dir: string);
{ opens a directory's context database; nil when it does not exist and
  ACreate is False, or it cannot be made }
function OpenContextDb(const Dir: string; ACreate: Boolean): TCtxDb;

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
  {$IFDEF UNIX}BaseUnix,{$ENDIF} Process, FileUtil, main, commands, cmdbrief, cmdextra, edcore;

var
  FS: TFormatSettings;

{ SQLite is linked into otb (sqlite3static.pas), so it always is; kept for
  the callers that ask }
function ContextAvailable: Boolean;
begin
  Result := True;
end;

{ ---- TCtxDb ---- }

constructor TCtxDb.Open(const FileName: string);
begin
  inherited Create;
  if not ContextAvailable then raise ECtxError.Create('SQLite is not available');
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
  Check(sqlite3_open_v2(PChar(FileName), @FDb, SQLITE_OPEN_READONLY, nil), 'open ' + FileName);
  sqlite3_busy_timeout(FDb, 2000);
end;

procedure TCtxDb.BusyTimeout(Ms: Integer);
begin
  sqlite3_busy_timeout(FDb, Ms);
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
  Msg: string;
begin
  E := nil;
  if sqlite3_exec(FDb, PChar(SQL), nil, nil, @E) <> SQLITE_OK then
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

{ ---- databases ---- }

const
  SchemaSQL =
    'CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);' +
    // one row per file in this directory
    'CREATE TABLE IF NOT EXISTS files (' +
    '  name TEXT PRIMARY KEY, line INTEGER, col INTEGER, top_line INTEGER,' +
    '  fold_state TEXT, custom_patterns INTEGER, encoding TEXT,' +
    '  mtime INTEGER, size INTEGER, saved_at TEXT);' +
    // fold rules, in order: kind 'regex' (begin_re / end_re) or 'lines'
    // (first_line / last_line, 1-based); state expanded, collapsed or hidden
    'CREATE TABLE IF NOT EXISTS fold_rules (' +
    '  name TEXT, ord INTEGER, kind TEXT, label TEXT, begin_re TEXT, end_re TEXT,' +
    '  first_line INTEGER, last_line INTEGER, state TEXT);' +
    'CREATE INDEX IF NOT EXISTS fold_rules_name ON fold_rules(name);' +
    // fold regions marked by hand (1-based lines), before there were rules
    'CREATE TABLE IF NOT EXISTS file_folds (' +
    '  name TEXT, first_line INTEGER, last_line INTEGER);' +
    'CREATE INDEX IF NOT EXISTS file_folds_name ON file_folds(name);' +
    // the fold regex pairs in effect for the file
    'CREATE TABLE IF NOT EXISTS file_patterns (' +
    '  name TEXT, ord INTEGER, begin_re TEXT, end_re TEXT);' +
    'CREATE INDEX IF NOT EXISTS file_patterns_name ON file_patterns(name);' +
    // the session of this directory
    'CREATE TABLE IF NOT EXISTS session (key TEXT PRIMARY KEY, value TEXT);' +
    'CREATE TABLE IF NOT EXISTS session_buffers (ord INTEGER, path TEXT);' +
    // one row per top-level window: the whole window area in the Brief
    // mode, one per MDI window; layout is the tile tree
    'CREATE TABLE IF NOT EXISTS session_windows (' +
    '  ord INTEGER, state TEXT, x INTEGER, y INTEGER, w INTEGER, h INTEGER,' +
    '  layout TEXT);' +
    // the views (tiles) the layouts name as v<id>
    'CREATE TABLE IF NOT EXISTS session_views (' +
    '  id INTEGER, path TEXT, line INTEGER, col INTEGER, top_line INTEGER,' +
    '  fold_state TEXT, active INTEGER);' +
    // a window split into views of one file: its tile tree, kept with the
    // file (mode/state/bounds as in session_windows)
    'CREATE TABLE IF NOT EXISTS file_layout (' +
    '  name TEXT PRIMARY KEY, mode TEXT, state TEXT, x INTEGER, y INTEGER,' +
    '  w INTEGER, h INTEGER, layout TEXT);' +
    'CREATE TABLE IF NOT EXISTS file_views (' +
    '  name TEXT, id INTEGER, line INTEGER, col INTEGER, top_line INTEGER,' +
    '  fold_state TEXT, active INTEGER);' +
    'CREATE INDEX IF NOT EXISTS file_views_name ON file_views(name);' +
    // the tags of this directory's tree, per generation
    'CREATE TABLE IF NOT EXISTS tag_files (' +
    '  gen INTEGER, id INTEGER, path TEXT, PRIMARY KEY (gen, id));' +
    'CREATE TABLE IF NOT EXISTS tags (' +
    '  gen INTEGER, file INTEGER, name TEXT, pattern TEXT, whole INTEGER,' +
    '  kind TEXT, scope TEXT, signature TEXT, line INTEGER, end_line INTEGER);' +
    // one file's tags (an edited file's are replaced when it is saved)
    'CREATE INDEX IF NOT EXISTS tags_file ON tags(gen, file);';

function ContextDbOf(const Dir: string): string;
begin
  Result := IncludeTrailingPathDelimiter(Dir) + ContextDirName + PathDelim + ContextDbName;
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

{ sets the hidden attribute on a context folder otb has just made, where a
  leading dot alone does not hide it from Windows programs }
procedure MarkHidden(const Folder: string);
{$IFDEF LINUX}
var
  WinPath, Outp: string;
{$ENDIF}
begin
  {$IFDEF WINDOWS}
  FileSetAttr(Folder, FileGetAttr(Folder) or faHidden);
  {$ENDIF}
  {$IFDEF LINUX}
  // WSL: Explorer shows a dot folder on a Windows drive unless it is marked
  if GetEnvironmentVariable('WSL_DISTRO_NAME') = '' then Exit;
  if not OnWindowsDrive(Folder) then Exit;
  try
    if RunCommand('wslpath', ['-w', Folder], WinPath, [poNoConsole]) and (Trim(WinPath) <> '') then
      RunCommand('attrib.exe', ['+h', Trim(WinPath)], Outp, [poNoConsole]);
  except
    // no interop with Windows: the folder stays as it is
  end;
  {$ENDIF}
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

function ContextTempDir(const Dir: string): string;
var
  C: string;
begin
  C := ContextFolder(Dir, True);
  if C <> '' then
  begin
    Result := C + PathDelim + 'tmp';
    if ForceDirectories(Result) then Exit;
  end;
  Result := ExcludeTrailingPathDelimiter(GetTempDir(False));
end;

function ProjectTempDir: string;
begin
  if ContextEnabled and (SessionDir <> '') then
    Result := ContextTempDir(SessionDir)
  else
    Result := ExcludeTrailingPathDelimiter(GetTempDir(False));
end;

procedure CleanContextTemp(const Dir: string);
{$IFDEF UNIX}
var
  T, Name: string;
  SR: TSearchRec;
  Parts: TStringArray;
  Pid: Integer;
{$ENDIF}
begin
  {$IFDEF UNIX}
  if Dir = '' then Exit;
  T := IncludeTrailingPathDelimiter(Dir) + ContextDirName + PathDelim + 'tmp' + PathDelim;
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

function OpenContextDb(const Dir: string; ACreate: Boolean): TCtxDb;
var
  FN: string;
begin
  Result := nil;
  if (Dir = '') or not ContextAvailable then Exit;
  FN := ContextDbOf(Dir);
  if not FileExists(FN) then
  begin
    if not ACreate then Exit;
    if ContextFolder(Dir, True) = '' then Exit;
  end;
  try
    Result := TCtxDb.Open(FN);
    Result.Exec(SchemaSQL);
    Result.Exec(Format('INSERT OR IGNORE INTO meta VALUES (''schema'', ''%d'')', [ContextSchema]));
  except
    FreeAndNil(Result);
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
      St := Db.Prepare('SELECT line, col, top_line, fold_state, custom_patterns, mtime, size FROM files WHERE name = ?');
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
        St := Db.Prepare('SELECT begin_re, end_re FROM file_patterns WHERE name = ? ORDER BY ord');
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
        ' FROM fold_rules WHERE name = ? ORDER BY ord');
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
        St := Db.Prepare('SELECT first_line, last_line FROM file_folds WHERE name = ? ORDER BY first_line, last_line DESC');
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
    ' custom_patterns, encoding, mtime, size, saved_at) VALUES (?,?,?,?,?,?,?,?,?,?)');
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
  St := Db.Prepare('DELETE FROM file_folds WHERE name = ?');
  try
    St.Bind(1, Name);
    St.Step;
  finally
    St.Free;
  end;
  St := Db.Prepare('DELETE FROM fold_rules WHERE name = ?');
  try
    St.Bind(1, Name);
    St.Step;
  finally
    St.Free;
  end;
  St := Db.Prepare('DELETE FROM file_patterns WHERE name = ?');
  try
    St.Bind(1, Name);
    St.Step;
  finally
    St.Free;
  end;
  St := Db.Prepare('INSERT INTO fold_rules (name, ord, kind, label, begin_re, end_re,' +
    ' first_line, last_line, state) VALUES (?,?,?,?,?,?,?,?,?)');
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
  St := Db.Prepare('INSERT INTO file_patterns (name, ord, begin_re, end_re) VALUES (?,?,?,?)');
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

    St := Db.Prepare('DELETE FROM file_layout WHERE name = ?');
    try
      St.Bind(1, ExtractFileName(B.FileName));
      St.Step;
    finally
      St.Free;
    end;
    St := Db.Prepare('DELETE FROM file_views WHERE name = ?');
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
    St := Db.Prepare('INSERT INTO file_layout (name, mode, state, x, y, w, h, layout) VALUES (?,?,?,?,?,?,?,?)');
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
    St := Db.Prepare('INSERT INTO file_views (name, id, line, col, top_line, fold_state, active) VALUES (?,?,?,?,?,?,?)');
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
  Db.Exec('DELETE FROM session; DELETE FROM session_buffers; DELETE FROM session_windows; DELETE FROM session_views;');
  St := Db.Prepare('INSERT INTO session (key, value) VALUES (?, ?)');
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
  St := Db.Prepare('INSERT INTO session_buffers (ord, path) VALUES (?, ?)');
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
  St := Db.Prepare('INSERT INTO session_windows (ord, state, x, y, w, h, layout) VALUES (?,?,?,?,?,?,?)');
  SV := Db.Prepare('INSERT INTO session_views (id, path, line, col, top_line, fold_state, active) VALUES (?,?,?,?,?,?,?)');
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
  St := Db.Prepare('INSERT OR REPLACE INTO session (key, value) VALUES (''main_window'', ?)');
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
  if ContextEnabled and (SessionDir <> '') and FileExists(ContextDbOf(SessionDir)) then
  begin
    Db := OpenContextDb(SessionDir, False);
    if Db <> nil then
    try
      St := Db.Prepare('SELECT value FROM session WHERE key = ''main_window''');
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
  St := Db.Prepare('SELECT 1 FROM session_windows LIMIT 1');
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
  if not FileExists(ContextDbOf(SessionDir)) then Exit;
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
      St := Db.Prepare('SELECT value FROM session WHERE key = ''window_mode''');
      try
        if St.Step then Mode := St.Str(0);
      finally
        St.Free;
      end;
      St := Db.Prepare('SELECT path FROM session_buffers ORDER BY ord');
      try
        while St.Step do Paths.Add(St.Str(0));
      finally
        St.Free;
      end;
      St := Db.Prepare('SELECT state, x, y, w, h, layout FROM session_windows ORDER BY ord');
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
      St := Db.Prepare('SELECT id, path, line, col, top_line, fold_state, active FROM session_views ORDER BY id');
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
      St := Db.Prepare('SELECT mode, state, x, y, w, h, layout FROM file_layout WHERE name = ?');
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
      St := Db.Prepare('SELECT id, line, col, top_line, fold_state, active FROM file_views WHERE name = ? ORDER BY id');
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
  else Msg('Context written to ' + ContextDbOf(SessionDir) + '.');
end;

initialization
  RegisterCommand('save_context', @CmdSaveContext,
    'Write the editing context now (session and file context in .otb/context.db; exiting does it too).');
  FS := DefaultFormatSettings;
  FS.DecimalSeparator := '.';
end.
