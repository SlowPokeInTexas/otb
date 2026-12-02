unit taggen;

{ Generates tags: runs ctags and stores what it finds in the context database
  of the directory (<dir>/.otb/context.db).

  All the work is done in a thread (TTagJob), and only one job runs at a
  time, in all otb processes of the user: a lock on ConfigDir/taggen.lock
  holds the others off.

  - GenerateTags and ScanTags (commands) lock editing and wait for the job;
    Esc stops it. They fail while another job runs.
  - AutoTagDir, for a directory otb is opened in (the auto_tags option), and
    BackgroundTags start the job, or queue it behind the running one, and
    editing goes on.

  Keeping tags up to date, only while auto_tags is on (File > Settings > Generate
  Tags for New Directories), for the directories that have tags in their
  context database:
  - a saved file: about a second after the last save (a burst of saves is
    one run), ctags runs on just the files saved, in the background;
  - changes made outside otb (git pull, another editor): when otb starts in
    such a directory, and when its window comes back to the front (at most
    every RefreshEvery ms), a background job looks for files changed since
    the tags were last brought up to date (tags_time, kept in the database)
    and for files that are gone, and re-tags only those; with more than
    FullRescan changed files it generates the whole tree again.
  These run quietly: what they did goes to the Messages tab.

  New tags are written as a new generation in many short transactions, so
  nothing else waits long for the database; then the database switches to it
  and the old ones are deleted. A job that is stopped or dies leaves the old
  tags in use. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, StrUtils, Process, ExtCtrls, Forms, DateUtils,
  Generics.Collections, LazFileUtils, FileUtil, LazUTF8, context, tagindex;

var
  CtagsCmd: string = 'ctags';

{ writes Dir's tags anew for the whole tree below it (ctags -R), with editing
  locked meanwhile. Returns the number of tags, or -1 when the user stopped
  it (the old tags are then left as they were). }
function GenerateTags(const Dir: string): Integer;
{ the same for the files Args names (relative to Dir): their tags in Dir's
  database are replaced. Only: the one file that means ('' several). }
function ScanTags(const Dir, Args, Only: string): Integer;
{ generates Dir's tags in the background, or after the running job }
procedure BackgroundTags(const Dir: string);
{ otb was opened in Dir: when the option is on and Dir has no tags, generates
  them in the background }
procedure AutoTagDir(const Dir: string);
{ the directory tags are being generated for ('' none) }
function TagsRunning: string;
{ stops the running job and drops the queue; False when there was none }
function StopTags: Boolean;
{ the same on exit, waiting for the thread }
procedure DoneTags;

{ the auto_tags option, kept in ConfigDir/autotags }
function AutoTags: Boolean;
procedure SetAutoTags(AOn: Boolean);

{ quotes an argument for the shell }
function ShellQuote(const S: string): string;

var
  { runs on the main thread when a source got new tags }
  OnTagsWritten: procedure(const Source: string) = nil;

implementation

uses
  {$IFDEF UNIX}BaseUnix, Unix,{$ENDIF}
  main, commands, edcore, cmdbrief, cmdextra, msgpane;

const
  // line numbers, whole kind names, signatures and end lines
  TagFields = ' --fields=+nKSe --exclude=' + ContextDirName + ' ';
  BatchSize = 4000;
  RetryMs = 3000;
  SaveDelay = 1000;        // ms after the last save before its files are re-tagged
  RefreshEvery = 30000;    // ms between looks for files changed outside otb
  FullRescan = 5000;       // more changed files than this: the whole tree again
  // not worth asking ctags about (it would pass over them anyway)
  SkipExts = ' .o .a .so .dll .exe .obj .lib .ppu .or .res .compiled .class .jar ' +
    '.pyc .pyo .png .jpg .jpeg .gif .bmp .ico .webp .zip .gz .tgz .xz .bz2 .7z .rar ' +
    '.pdf .db .db-wal .db-shm .wasm .bin .mp3 .mp4 .wav .ogg .woff .woff2 .ttf .otf ';

type
  { jkTree: the whole tree (ctags -R); jkScan: some files, asked for;
    jkFiles: files that were saved; jkRefresh: the files changed since the
    tags were last brought up to date }
  TJobKind = (jkTree, jkScan, jkFiles, jkRefresh);

  { a job waiting to run in the background }
  TQueued = class
    Kind: TJobKind;
    Dir: string;
    Auto: Boolean;          // jkTree: only when Dir has no tags yet
    Files: TStringList;     // jkFiles: the saved files (absolute)
    Ready: QWord;           // not before this tick
    constructor Create(AKind: TJobKind; const ADir: string);
    destructor Destroy; override;
  end;

  TTagJob = class(TThread)
  private
    // what to do
    FKind: TJobKind;
    FAuto: Boolean;         // only when Dir has no tags yet
    FBackground: Boolean;
    FDir, FArgs, FOnly, FCmd: string;
    FQueued: TQueued;       // what the queue had (put back when another otb is busy)
    FClear: TStringList;    // files whose tags go before the new ones come (absolute)
    FTimeStart: Int64;      // when the job started (Unix seconds, local)
    FUpdated: Integer;      // jkFiles / jkRefresh: the files re-tagged or dropped
    FLockName, FTemp: string;
    FStop, FQuit: Boolean;  // FQuit: otb is closing
    // how it went
    FBegan, FTold: Boolean; // past the Covered test; the user was told
    FOver, FStopped, FSkipped, FLocked: Boolean;
    FCount, FFiles: Integer;
    FError: string;
    FStart, FTook: QWord;
    FLock: THandle;
    FDb: TCtxDb;
    function TakeLock: Boolean;
    procedure ReleaseLock;
    function Covered: Boolean;
    procedure RunCtags;
    function MetaInt(const Key: string): Int64;
    procedure Purge(Keep: Int64);
    procedure WriteAll(Old, New: ITagIndex);
    procedure WriteScan(New: ITagIndex; Gen: Int64);
    procedure SetMeta(const Key, Value: string);
    function RelPath(const FN: string): string;
    function AbsPath(const FN: string): string;
    procedure WalkChanged(const Dir: string; Since: Int64; List: TStrings);
    procedure WorkUpdate;
    procedure Work;
  protected
    procedure Execute; override;
  public
    destructor Destroy; override;
  end;

  TTagTimer = class
    Timer: TTimer;
    procedure Tick(Sender: TObject);
    procedure Activated(Sender: TObject);
  end;

var
  Job: TTagJob = nil;
  Queue: TList = nil;          // TQueued, in order
  Roots: TStringList = nil;    // directories whose tags are kept up to date
  LastRefresh: QWord = 0;
  Hooked: Boolean = False;     // the window activation handler is in
  NextTry: QWord = 0;
  Ticker: TTagTimer = nil;
  FAutoTags: Boolean = False;
  AutoLoaded: Boolean = False;
  Closing: Boolean = False;

constructor TQueued.Create(AKind: TJobKind; const ADir: string);
begin
  inherited Create;
  Kind := AKind;
  Dir := ADir;
  Files := TStringList.Create;
end;

destructor TQueued.Destroy;
begin
  Files.Free;
  inherited Destroy;
end;

destructor TTagJob.Destroy;
begin
  FQueued.Free;
  FClear.Free;
  inherited Destroy;
end;

function ShellQuote(const S: string): string;
begin
  {$IFDEF WINDOWS}
  Result := '"' + S + '"';
  {$ELSE}
  Result := '''' + StringReplace(S, '''', '''\''''', [rfReplaceAll]) + '''';
  {$ENDIF}
end;

{ ---- the job ---- }

function TTagJob.TakeLock: Boolean;
begin
  {$IFDEF UNIX}
  FLock := fpOpen(FLockName, O_RDWR or O_CREAT, &600);
  if FLock = THandle(-1) then Exit(True);   // no lock file: this process' rule must do
  fpFcntl(FLock, F_SETFD, 1 {FD_CLOEXEC});
  Result := fpFlock(FLock, LOCK_EX or LOCK_NB) = 0;
  if not Result then
  begin
    fpClose(FLock);
    FLock := THandle(-1);
  end;
  {$ELSE}
  if not FileExists(FLockName) then FileClose(FileCreate(FLockName));
  FLock := FileOpen(FLockName, fmOpenReadWrite or fmShareExclusive);
  Result := FLock <> THandle(-1);
  {$ENDIF}
end;

procedure TTagJob.ReleaseLock;
begin
  if FLock = THandle(-1) then Exit;
  {$IFDEF UNIX}
  fpFlock(FLock, LOCK_UN);   // also for a copy some child may have
  fpClose(FLock);
  {$ELSE}
  FileClose(FLock);
  {$ENDIF}
  FLock := THandle(-1);
end;

{ Dir has tags: its own, or those of a directory above it that reach into it }
function TTagJob.Covered: Boolean;
var
  A: TStringArray;
  Ix: ITagIndex;
  I, J: Integer;
  D: string;
begin
  Result := TagSourceIn(FDir) <> '';
  if Result then Exit;
  D := IncludeTrailingPathDelimiter(FDir);
  A := TagFilesAbove(D + 'x');
  for I := 0 to High(A) do
  begin
    Ix := LoadTagIndex(A[I]);
    if Ix = nil then Continue;
    for J := 0 to Ix.FileCount - 1 do
      if AnsiStartsStr(D, Ix.FileOfId(J)) then Exit(True);
  end;
end;

procedure TTagJob.RunCtags;
var
  P: TProcess;
  Buf: array[0..4095] of Byte;
  N, Code: Integer;
  Outp, S, Cmd: string;
begin
  Cmd := FCmd + TagFields + '-f ' + ShellQuote(FTemp) + ' ' + FArgs;
  Outp := '';
  P := TProcess.Create(nil);
  try
    P.CurrentDirectory := FDir;
    {$IFDEF WINDOWS}
    P.Executable := GetEnvironmentVariable('COMSPEC');
    if P.Executable = '' then P.Executable := 'cmd.exe';
    P.Parameters.Add('/c');
    P.ShowWindow := swoHIDE;
    {$ELSE}
    P.Executable := '/bin/sh';
    P.Parameters.Add('-c');
    // ctags in the shell's place, so that stopping it stops ctags
    if Pos('=', Copy(FCmd, 1, Pos(' ', FCmd + ' '))) = 0 then Cmd := 'exec ' + Cmd;
    {$ENDIF}
    P.Parameters.Add(Cmd);
    P.Options := [poUsePipes, poStderrToOutPut, poNoConsole];
    P.Execute;
    repeat
      if FStop then
      begin
        P.Terminate(1);
        P.WaitOnExit;
        FStopped := True;
        Exit;
      end;
      N := 0;
      if P.Output.NumBytesAvailable > 0 then
      begin
        N := P.Output.Read(Buf, SizeOf(Buf));
        SetString(S, PChar(@Buf[0]), N);
        if Length(Outp) < 4000 then Outp := Outp + S;
      end
      else if P.Running then
        Sleep(10);
    until (N = 0) and not P.Running and (P.Output.NumBytesAvailable = 0);
    P.WaitOnExit;
    Code := P.ExitCode;
    if Code = 0 then Code := P.ExitStatus;
  finally
    P.Free;
  end;
  if Code <> 0 then
    raise Exception.CreateFmt('%s failed (exit %d): %s', [FCmd, Code, Trim(Copy(Outp, 1, 200))]);
  if not FileExists(FTemp) then
    raise Exception.CreateFmt('%s wrote no tags for %s.', [FCmd, FDir]);
end;

function TTagJob.MetaInt(const Key: string): Int64;
var
  St: TCtxStmt;
begin
  Result := 0;
  St := FDb.Prepare('SELECT value FROM meta WHERE key = ?');
  try
    St.Bind(1, Key);
    if St.Step then Result := StrToInt64Def(St.Str(0), 0);
  finally
    St.Free;
  end;
end;

procedure TTagJob.SetMeta(const Key, Value: string);
var
  St: TCtxStmt;
begin
  St := FDb.Prepare('INSERT OR REPLACE INTO meta (key, value) VALUES (?,?)');
  try
    St.Bind(1, Key);
    St.Bind(2, Value);
    St.Step;
  finally
    St.Free;
  end;
end;

function NewStamp: string;
var
  G: TGuid;
begin
  CreateGUID(G);
  Result := GUIDToString(G);
end;

function TTagJob.RelPath(const FN: string): string;
var
  D: string;
begin
  D := IncludeTrailingPathDelimiter(FDir);
  if AnsiStartsStr(D, FN) then Result := Copy(FN, Length(D) + 1, MaxInt) else Result := FN;
end;

function TTagJob.AbsPath(const FN: string): string;
begin
  if FilenameIsAbsolute(FN) then Result := FN
  else Result := IncludeTrailingPathDelimiter(FDir) + FN;
end;

{ the files below Dir changed after Since (Unix seconds), not in hidden
  directories (.git, .otb...) nor through links to directories }
procedure TTagJob.WalkChanged(const Dir: string; Since: Int64; List: TStrings);
var
  SR: TSearchRec;
  P, X: string;
begin
  if FStop then Exit;
  P := IncludeTrailingPathDelimiter(Dir);
  if FindFirst(P + AllFilesMask, faAnyFile {$IFDEF UNIX}or faSymLink{$ENDIF}, SR) = 0 then
  try
    repeat
      if (SR.Name = '') or (SR.Name[1] = '.') then Continue;
      if (SR.Attr and faDirectory) <> 0 then
      begin
        if (SR.Attr and faSymLink) = 0 then WalkChanged(P + SR.Name, Since, List);
      end
      else if ((SR.Attr and faSymLink) <> 0) and DirectoryExists(P + SR.Name) then
        Continue   // a link to a directory: not followed
      else
      begin
        X := ' ' + LowerCase(ExtractFileExt(SR.Name)) + ' ';
        if (X <> '  ') and (Pos(X, SkipExts) > 0) then Continue;
        if DateTimeToUnix(FileDateToDateTime(SR.Time)) > Since then List.Add(P + SR.Name);
      end;
    until (FindNext(SR) <> 0) or FStop;
  finally
    FindClose(SR);
  end;
end;

{ deletes every generation but Keep, a bit at a time }
procedure TTagJob.Purge(Keep: Int64);
var
  St: TCtxStmt;
  More: Boolean;
begin
  repeat
    if FQuit then Exit;   // the next job does it
    FDb.Exec(Format('DELETE FROM tags WHERE rowid IN (SELECT rowid FROM tags' +
      ' WHERE gen <> %d LIMIT %d)', [Keep, BatchSize]));
    St := FDb.Prepare('SELECT 1 FROM tags WHERE gen <> ? LIMIT 1');
    try
      St.Bind(1, Keep);
      More := St.Step;
    finally
      St.Free;
    end;
    Sleep(2);
  until not More;
  FDb.Exec(Format('DELETE FROM tag_files WHERE gen <> %d', [Keep]));
end;

const
  InsertTag = 'INSERT INTO tags (gen, file, name, pattern, whole, kind, scope, signature,' +
    ' line, end_line) VALUES (?,?,?,?,?,?,?,?,?,?)';

procedure BindTag(St: TCtxStmt; Gen, Id: Int64; const E: TTagEntry);
begin
  St.Reset;
  St.Bind(1, Gen);
  St.Bind(2, Id);
  St.Bind(3, E.Name);
  St.Bind(4, E.Pattern);
  St.Bind(5, Int64(Ord(E.WholeLine)));
  St.Bind(6, E.Kind);
  St.Bind(7, E.Scope);
  St.Bind(8, E.Signature);
  St.Bind(9, Int64(E.Line));
  St.Bind(10, Int64(E.EndLine));
  St.Step;
end;

{ everything anew: Old's files that New does not have (Old may be nil), then
  New }
procedure TTagJob.WriteAll(Old, New: ITagIndex);
var
  Gen, Cur: Int64;
  St, SF: TCtxStmt;
  Map: array of Int64;   // file ids in the database, per index; 0 not yet
  NextId: Int64;
  Pending: Integer;

  procedure Put(Ix, Not_: ITagIndex);
  var
    I, Id: Integer;
    FN: string;
  begin
    Map := nil;
    SetLength(Map, Ix.FileCount);
    for I := 0 to Ix.Count - 1 do
    begin
      Id := Ix.FileIdOf(I);
      FN := Ix.FileOfId(Id);
      if (Not_ <> nil) and (Not_.HasFile(FN) or (FN = FOnly)) then Continue;
      if Pending = 0 then FDb.Exec('BEGIN IMMEDIATE');
      Inc(Pending);
      if Map[Id] = 0 then
      begin
        Inc(NextId);
        Map[Id] := NextId;
        SF.Reset;
        SF.Bind(1, Gen);
        SF.Bind(2, NextId);
        SF.Bind(3, RelPath(FN));
        SF.Step;
      end;
      BindTag(St, Gen, Map[Id], Ix.Entry(I));
      Inc(FCount);
      if Pending >= BatchSize then
      begin
        St.Reset;
        SF.Reset;
        FDb.Exec('COMMIT');
        Pending := 0;
        if FStop then Exit;
        Sleep(2);   // let others at the database
      end;
    end;
  end;

begin
  Cur := MetaInt('tags_gen');
  Purge(Cur);    // what a job that died left
  if FStop then
  begin
    FStopped := True;
    Exit;
  end;
  Gen := Cur + 1;
  FCount := 0;
  Pending := 0;
  NextId := 0;
  St := FDb.Prepare(InsertTag);
  SF := FDb.Prepare('INSERT INTO tag_files (gen, id, path) VALUES (?,?,?)');
  try
    if Old <> nil then Put(Old, New);
    if not FStop then Put(New, nil);
  finally
    St.Free;
    SF.Free;
  end;
  FFiles := NextId;   // the files written, each with an id
  if FStop then
  begin
    if Pending > 0 then FDb.Exec('ROLLBACK');
    FStopped := True;
    Purge(Cur);
    Exit;
  end;
  if Pending = 0 then FDb.Exec('BEGIN IMMEDIATE');
  SetMeta('tags_gen', IntToStr(Gen));
  SetMeta('tags_stamp', NewStamp);
  SetMeta('tags_time', IntToStr(FTimeStart));   // the whole tree is as of then
  FDb.Exec('COMMIT');
  Purge(Gen);
end;

{ New's files in place of what the present generation has of them }
procedure TTagJob.WriteScan(New: ITagIndex; Gen: Int64);
var
  Ids: specialize TDictionary<string, Int64>;
  Map: array of Int64;
  St: TCtxStmt;
  I: Integer;
  NextId, Id: Int64;
  S: string;

  procedure Clear(AId: Int64);
  begin
    FDb.Exec(Format('DELETE FROM tags WHERE gen = %d AND file = %d', [Gen, AId]));
  end;

begin
  Ids := specialize TDictionary<string, Int64>.Create;
  try
    NextId := 0;
    Map := nil;
    SetLength(Map, New.FileCount);
    FDb.Exec('BEGIN IMMEDIATE');
    try
      St := FDb.Prepare('SELECT id, path FROM tag_files WHERE gen = ?');
      try
        St.Bind(1, Gen);
        while St.Step do
        begin
          NextId := Max(NextId, St.Int(0));
          Ids.AddOrSetValue(St.Str(1), St.Int(0));
        end;
      finally
        St.Free;
      end;
      // a file that has no tags any more
      if (FOnly <> '') and Ids.TryGetValue(RelPath(FOnly), Id) then Clear(Id);
      // saved or changed files: their old tags go; a file that is gone, too
      for I := 0 to FClear.Count - 1 do
        if Ids.TryGetValue(RelPath(FClear[I]), Id) then
        begin
          Clear(Id);
          if not FileExists(FClear[I]) then
          begin
            FDb.Exec(Format('DELETE FROM tag_files WHERE gen = %d AND id = %d', [Gen, Id]));
            Ids.Remove(RelPath(FClear[I]));
          end;
        end;
      for I := 0 to New.FileCount - 1 do
      begin
        S := RelPath(New.FileOfId(I));
        if Ids.TryGetValue(S, Id) then
          Clear(Id)
        else
        begin
          Inc(NextId);
          Id := NextId;
          St := FDb.Prepare('INSERT INTO tag_files (gen, id, path) VALUES (?,?,?)');
          try
            St.Bind(1, Gen);
            St.Bind(2, Id);
            St.Bind(3, S);
            St.Step;
          finally
            St.Free;
          end;
        end;
        Map[I] := Id;
      end;
      St := FDb.Prepare(InsertTag);
      try
        for I := 0 to New.Count - 1 do
          BindTag(St, Gen, Map[New.FileIdOf(I)], New.Entry(I));
      finally
        St.Free;
      end;
      SetMeta('tags_stamp', NewStamp);
      FDb.Exec('COMMIT');
      FCount := New.Count;
      FFiles := Length(Map);
    except
      FDb.Exec('ROLLBACK');
      raise;
    end;
  finally
    Ids.Free;
  end;
end;

{ jkFiles and jkRefresh: ctags on just the files that changed, in place of
  their old tags; files that are gone lose theirs. Only for a database that
  has tags. }
procedure TTagJob.WorkUpdate;
var
  Gen, Since: Int64;
  Known, Changed, L: TStringList;
  ListFile: string;
  I: Integer;
  St: TCtxStmt;
  New: ITagIndex;
begin
  FDb := OpenContextDb(FDir, False);
  if FDb = nil then
  begin
    FSkipped := True;
    Exit;
  end;
  Known := TStringList.Create;
  Changed := TStringList.Create;
  try
    FDb.BusyTimeout(20000);
    Gen := MetaInt('tags_gen');
    if Gen <= 0 then
    begin
      FSkipped := True;
      Exit;
    end;
    if FKind = jkRefresh then
    begin
      Since := MetaInt('tags_time');
      if Since <= 0 then
      begin
        // tags from before otb kept the time: up to date from now on
        SetMeta('tags_time', IntToStr(FTimeStart));
        FSkipped := True;
        Exit;
      end;
      St := FDb.Prepare('SELECT path FROM tag_files WHERE gen = ?');
      try
        St.Bind(1, Gen);
        while St.Step do Known.Add(AbsPath(St.Str(0)));
      finally
        St.Free;
      end;
      FBegan := True;
      WalkChanged(FDir, Since - 2, Changed);   // 2 s: file times are coarse
      if FStop then
      begin
        FStopped := True;
        Exit;
      end;
      for I := 0 to Known.Count - 1 do
        if not FileExists(Known[I]) then FClear.Add(Known[I]);
      if Changed.Count > FullRescan then
      begin
        // so much changed (a branch switch): the whole tree again
        FKind := jkTree;
        FArgs := '-R .';
        RunCtags;
        if FStopped then Exit;
        New := ParseTagsFile(FTemp, FDir);
        WriteAll(nil, New);
        FUpdated := FFiles;
        Exit;
      end;
    end
    else
    begin
      FBegan := True;
      for I := 0 to FClear.Count - 1 do
        if FileExists(FClear[I]) then Changed.Add(FClear[I]);
    end;
    if (Changed.Count = 0) and (FClear.Count = 0) then
    begin
      if FKind = jkRefresh then SetMeta('tags_time', IntToStr(FTimeStart));
      FSkipped := True;
      Exit;
    end;
    // ctags on just those files: their names in a list file
    ListFile := FTemp + '.list';
    L := TStringList.Create;
    try
      for I := 0 to Changed.Count - 1 do L.Add(RelPath(Changed[I]));
      L.SaveToFile(ListFile);
    finally
      L.Free;
    end;
    try
      FArgs := '-L ' + ShellQuote(ListFile);
      RunCtags;
    finally
      SysUtils.DeleteFile(ListFile);
    end;
    if FStopped then Exit;
    for I := 0 to Changed.Count - 1 do
      if FClear.IndexOf(Changed[I]) < 0 then FClear.Add(Changed[I]);
    New := ParseTagsFile(FTemp, FDir);
    WriteScan(New, Gen);
    if FKind = jkRefresh then SetMeta('tags_time', IntToStr(FTimeStart));
    FUpdated := FClear.Count;
  finally
    Known.Free;
    Changed.Free;
    FreeAndNil(FDb);
  end;
end;

procedure TTagJob.Work;
var
  New, Old: ITagIndex;
  FN: string;
  Gen: Int64;
begin
  if FKind in [jkFiles, jkRefresh] then
  begin
    WorkUpdate;
    Exit;
  end;
  if FAuto and Covered then
  begin
    FSkipped := True;
    Exit;
  end;
  FBegan := True;
  RunCtags;
  if FStopped then Exit;
  New := ParseTagsFile(FTemp, FDir);
  FDb := OpenContextDb(FDir, True);
  if FDb = nil then
    raise Exception.CreateFmt('Cannot write %s.', [ContextDbOf(FDir)]);
  try
    FDb.BusyTimeout(20000);
    Gen := MetaInt('tags_gen');
    if FKind = jkTree then
      WriteAll(nil, New)
    else if Gen > 0 then
      WriteScan(New, Gen)
    else
    begin
      // the first tags in this database: keep those of a tags file
      Old := nil;
      FN := IncludeTrailingPathDelimiter(FDir) + 'tags';
      if FileExists(FN) then Old := LoadTagIndex(FN);
      WriteAll(Old, New);
    end;
  finally
    FreeAndNil(FDb);
  end;
end;

procedure TTagJob.Execute;
begin
  try
    if not TakeLock then
      FLocked := True
    else
    try
      Work;
    finally
      ReleaseLock;
    end;
  except
    on E: Exception do FError := E.Message;
  end;
  if FileExists(FTemp) then SysUtils.DeleteFile(FTemp);
  FTook := GetTickCount64 - FStart;
  FOver := True;
end;

{ a thousands separator: 12,345 }
function Thousands(N: Int64): string;
var
  I: Integer;
begin
  Result := IntToStr(Abs(N));
  I := Length(Result) - 3;
  while I > 0 do
  begin
    Insert(',', Result, I + 1);
    Dec(I, 3);
  end;
  if N < 0 then Result := '-' + Result;
end;

{ how long it took, a little proudly: "Tagged 12,345 symbols in 210 files
  in 0.84 s (14,696 tags/s) - <where>" }
function TagBrag(J: TTagJob; const Where: string): string;
var
  Secs: Double;
  T: string;
begin
  Secs := Max(J.FTook, 1) / 1000;
  if J.FTook < 1000 then T := Format('%d ms', [Max(J.FTook, 1)])
  else T := Format('%.2f s', [Secs]);
  Result := Format('Tagged %s symbols', [Thousands(J.FCount)]);
  if J.FFiles > 0 then Result := Result + Format(' across %s files', [Thousands(J.FFiles)]);
  Result := Result + ' in ' + T;
  if J.FCount > 0 then
    Result := Result + Format(' - %s tags/s', [Thousands(Round(J.FCount / Secs))]);
  if J.FTook < 1000 then Result := Result + '. Blink and you missed it.'
  else if J.FCount / Secs > 50000 then Result := Result + '. Fast!'
  else Result := Result + '.';
  Result := Result + '  (' + Where + ')';
end;

{ ---- one at a time ---- }

procedure Reap; forward;

procedure NeedTicker;
begin
  if Ticker = nil then
  begin
    Ticker := TTagTimer.Create;
    Ticker.Timer := TTimer.Create(nil);
    Ticker.Timer.Interval := 200;
    Ticker.Timer.OnTimer := @Ticker.Tick;
  end;
  Ticker.Timer.Enabled := True;
end;

procedure StartJob(Kind: TJobKind; const Dir, Args, Only: string; Auto, Background: Boolean;
  Q: TQueued = nil);
begin
  ContextAvailable;   // the library is loaded here, not in the thread
  Job := TTagJob.Create(True);
  Job.FQueued := Q;
  Job.FClear := TStringList.Create;
  if (Q <> nil) and (Kind = jkFiles) then Job.FClear.Assign(Q.Files);
  Job.FTimeStart := DateTimeToUnix(Now);
  Job.FKind := Kind;
  Job.FDir := Dir;
  Job.FArgs := Args;
  Job.FOnly := Only;
  Job.FAuto := Auto;
  Job.FBackground := Background;
  Job.FCmd := CtagsCmd;
  Job.FLock := THandle(-1);
  Job.FLockName := ConfigDir + 'taggen.lock';
  Job.FTemp := IncludeTrailingPathDelimiter(GetTempDir(False)) +
    Format('otb-tags-%d-%d.tmp', [GetProcessID, GetTickCount64]);
  Job.FStart := GetTickCount64;
  Job.Start;
end;

{ frees the finished job; Source is told of }
procedure EndJob(out J: TTagJob);
begin
  J := Job;
  Job := nil;
  J.WaitFor;
  if (J.FError = '') and not (J.FStopped or J.FSkipped or J.FLocked) and not Closing then
  begin
    RememberTagFile(ContextDbOf(J.FDir));
    ForgetTagIndex(ContextDbOf(J.FDir));
    if Assigned(OnTagsWritten) then OnTagsWritten(ContextDbOf(J.FDir));
  end;
end;

procedure LogQuiet(const S: string);
begin
  if MessagePane <> nil then MessagePane.Add(mtMessages, S);
end;

{ a finished background job }
procedure Reap;
var
  J: TTagJob;
begin
  if (Job = nil) or not Job.FBackground or not Job.FOver then Exit;
  EndJob(J);
  try
    if J.FLocked then
    begin
      // another otb is at it: later
      if not Closing and (J.FQueued <> nil) then
      begin
        Queue.Insert(0, J.FQueued);
        J.FQueued := nil;
        NextTry := GetTickCount64 + RetryMs;
      end;
    end
    else if J.FSkipped then
    else if (J.FQueued <> nil) and (J.FQueued.Kind in [jkFiles, jkRefresh]) then
    begin
      // keeping tags up to date: quietly, in the Messages tab
      if J.FStopped then
      else if J.FError <> '' then
        LogQuiet('Tags not updated: ' + J.FError + '  (' + J.FDir + ')')
      else if J.FKind = jkTree then
        LogQuiet(TagBrag(J, J.FDir) + ' Many files had changed.')
      else
        LogQuiet(Format('Tags updated for %d changed file(s): %s tags, %d ms  (%s)',
          [J.FUpdated, Thousands(J.FCount), J.FTook, J.FDir]));
    end
    else if J.FStopped then
      Msg('Tag generation stopped; the tags of ' + J.FDir + ' were not changed.')
    else if J.FError <> '' then
      Msg('Tags: ' + J.FError)
    else
      Msg(TagBrag(J, J.FDir));
  finally
    J.Free;
  end;
end;

{ the status bar says so as long as tags are being generated }
procedure ShowTagStatus;
var
  S: string;
begin
  S := '';
  if (Job <> nil) and Job.FBegan and not Job.FOver then
  begin
    if Job.FStop then S := 'Stopping tags...'
    else if Job.FKind <> jkTree then S := 'Updating tags...'
    else if (Job.FQueued <> nil) and (Job.FQueued.Kind = jkRefresh) then S := 'Updating tags...'
    else S := 'Generating tags...';
  end;
  MainForm.ShowActivity(S);
end;

procedure TTagTimer.Tick(Sender: TObject);
var
  Q: TQueued;
  I: Integer;
  T: QWord;
begin
  if Closing then Exit;
  ShowTagStatus;   // also while a command or a prompt is running
  if not MainForm.Idle then Exit;
  if (Job <> nil) and Job.FBackground and Job.FBegan and not Job.FOver and not Job.FTold and
    (Job.FKind = jkTree) and ((Job.FQueued = nil) or (Job.FQueued.Kind = jkTree)) then
  begin
    Job.FTold := True;
    Msg('Generating tags for ' + Job.FDir + ' in the background...');
  end;
  Reap;
  T := GetTickCount64;
  if (Job = nil) and (T >= NextTry) then
    for I := 0 to Queue.Count - 1 do
    begin
      Q := TQueued(Queue[I]);
      if T < Q.Ready then Continue;
      Queue.Delete(I);
      if Q.Kind = jkTree then StartJob(jkTree, Q.Dir, '-R .', '', Q.Auto, True, Q)
      else StartJob(Q.Kind, Q.Dir, '', '', False, True, Q);
      Break;
    end;
  Timer.Enabled := (Job <> nil) or (Queue.Count > 0);
end;

{ the queued job of that kind for Dir (nil none) }
function Queued(Kind: TJobKind; const Dir: string): TQueued;
var
  I: Integer;
begin
  for I := 0 to Queue.Count - 1 do
  begin
    Result := TQueued(Queue[I]);
    if (Result.Kind = Kind) and (Result.Dir = Dir) then Exit;
  end;
  Result := nil;
end;

function RunningFor(Kind: TJobKind; const Dir: string): Boolean;
begin
  Result := (Job <> nil) and not Job.FOver and (Job.FDir = Dir) and
    (Job.FQueued <> nil) and (Job.FQueued.Kind = Kind);
end;

procedure Enqueue(const Dir: string; Auto: Boolean);
var
  Q: TQueued;
begin
  if Closing or (Queued(jkTree, Dir) <> nil) then Exit;
  if (Job <> nil) and not Job.FOver and (Job.FDir = Dir) and (Job.FKind = jkTree) then Exit;
  Q := TQueued.Create(jkTree, Dir);
  Q.Auto := Auto;
  Queue.Add(Q);
  NeedTicker;
end;

{ ---- keeping tags up to date (auto_tags on) ---- }

{ the directory whose tag database covers FileName ('' none: no database, or
  only a plain tags file, which otb does not keep up to date) }
function TagRootOf(const FileName: string): string;
var
  Src: string;
begin
  Result := '';
  Src := FindTagsFrom(ExtractFileDir(FileName), Result);
  if (Src = '') or not IsTagDb(Src) then Result := '';
end;

procedure EnqueueRefresh(const Dir: string);
var
  Q: TQueued;
begin
  if Closing or (Queued(jkRefresh, Dir) <> nil) or RunningFor(jkRefresh, Dir) then Exit;
  Q := TQueued.Create(jkRefresh, Dir);
  Queue.Add(Q);
  NeedTicker;
end;

procedure HookActivation; forward;

{ a buffer was saved: its tags, a moment later }
procedure FileSaved(const FileName: string);
var
  D: string;
  Q: TQueued;
begin
  if Closing or not AutoTags or not ContextEnabled then Exit;
  D := TagRootOf(FileName);
  if D = '' then Exit;
  if Roots.IndexOf(D) < 0 then Roots.Add(D);
  HookActivation;
  Q := Queued(jkFiles, D);
  if Q = nil then
  begin
    Q := TQueued.Create(jkFiles, D);
    Queue.Add(Q);
  end;
  if Q.Files.IndexOf(FileName) < 0 then Q.Files.Add(FileName);
  Q.Ready := GetTickCount64 + SaveDelay;   // a burst of saves is one run
  NeedTicker;
end;

{ otb's window came to the front: files may have changed outside it }
procedure TTagTimer.Activated(Sender: TObject);
var
  I: Integer;
begin
  if Closing or not AutoTags or not ContextEnabled then Exit;
  if GetTickCount64 - LastRefresh < RefreshEvery then Exit;
  LastRefresh := GetTickCount64;
  for I := 0 to Roots.Count - 1 do EnqueueRefresh(Roots[I]);
end;

procedure HookActivation;
begin
  if Hooked or (Application = nil) then Exit;
  NeedTicker;
  Application.AddOnActivateHandler(@Ticker.Activated);
  Hooked := True;
end;

function DirOrFail(const Dir: string): string;
begin
  Result := ExcludeTrailingPathDelimiter(ExpandFileName(ExpandHome(Trim(Dir))));
  if Result = '' then Result := PathDelim;
  if not DirectoryExists(Result) then FailFmt('No such directory: %s', [Result]);
  if not ContextAvailable then Fail('SQLite (libsqlite3) is not available; tags are kept with it.');
end;

procedure BackgroundTags(const Dir: string);
begin
  Enqueue(DirOrFail(Dir), False);
end;

procedure AutoTagDir(const Dir: string);
var
  D, Home, R: string;
begin
  if not AutoTags or not ContextEnabled or not ContextAvailable then Exit;
  D := ExcludeTrailingPathDelimiter(ExpandFileName(Dir));
  // tags already: bring them up to date with what changed while otb was away
  R := TagRootOf(IncludeTrailingPathDelimiter(D) + 'x');
  if R <> '' then
  begin
    if Roots.IndexOf(R) < 0 then Roots.Add(R);
    HookActivation;
    LastRefresh := GetTickCount64;
    EnqueueRefresh(R);
    Exit;
  end;
  // not the whole disk, the home directory or what holds it
  Home := IncludeTrailingPathDelimiter(ExpandFileName(GetUserDir));
  if (D = '') or AnsiStartsStr(IncludeTrailingPathDelimiter(D), Home) or
    (ExtractFileDir(D) = D) then Exit;
  if not DirectoryExists(D) or not DirectoryIsWritable(D) then Exit;
  Enqueue(D, True);
end;

{ runs a job with editing locked }
function RunLocked(Kind: TJobKind; const Dir, Args, Only, What: string): Integer;
var
  J: TTagJob;
begin
  Reap;
  if Job <> nil then
    FailFmt('Tags are already being generated for %s (tag_stop stops it).', [Job.FDir]);
  MainForm.BeginEditLock;
  try
    StartJob(Kind, Dir, Args, Only, False, False);
    Msg(What + ' (editing is off, Esc stops)...');
    while not Job.FOver do
    begin
      if MainForm.StopRequested then Job.FStop := True;
      ShowTagStatus;
      MainForm.PumpMessages;
      Sleep(10);
    end;
  finally
    MainForm.EndEditLock;
    ShowTagStatus;
  end;
  EndJob(J);
  try
    if J.FLocked then Fail('Another otb is generating tags; try again when it is done.');
    if J.FError <> '' then Fail(J.FError);
    if J.FStopped then
    begin
      Msg('Tag generation stopped; the tags of ' + Dir + ' were not changed.');
      Exit(-1);
    end;
    Result := J.FCount;
    Msg(TagBrag(J, ContextDbOf(Dir)));
  finally
    J.Free;
  end;
end;

function GenerateTags(const Dir: string): Integer;
var
  D: string;
begin
  D := DirOrFail(Dir);
  Result := RunLocked(jkTree, D, '-R .', '', 'Generating tags for ' + D);
end;

function ScanTags(const Dir, Args, Only: string): Integer;
var
  D: string;
begin
  D := DirOrFail(Dir);
  Result := RunLocked(jkScan, D, Args, Only, 'Updating the tags of ' + D);
end;

function TagsRunning: string;
begin
  if (Job <> nil) and not Job.FOver then Result := Job.FDir else Result := '';
end;

procedure ClearQueue;
var
  I: Integer;
begin
  for I := 0 to Queue.Count - 1 do TObject(Queue[I]).Free;
  Queue.Clear;
end;

function StopTags: Boolean;
begin
  Result := (TagsRunning <> '') or (Queue.Count > 0);
  ClearQueue;
  if Job <> nil then Job.FStop := True;
end;

procedure DoneTags;
var
  J: TTagJob;
begin
  Closing := True;
  ClearQueue;
  if Job <> nil then
  begin
    Job.FQuit := True;
    Job.FStop := True;
    EndJob(J);
    J.Free;
  end;
  if Ticker <> nil then
  begin
    if Hooked and (Application <> nil) then Application.RemoveOnActivateHandler(@Ticker.Activated);
    Hooked := False;
    Ticker.Timer.Free;
    FreeAndNil(Ticker);
  end;
end;

{ ---- the option ---- }

function AutoFile: string;
begin
  Result := ConfigDir + 'autotags';
end;

function AutoTags: Boolean;
begin
  if not AutoLoaded then
  begin
    AutoLoaded := True;
    if FileExists(AutoFile) then
    try
      FAutoTags := Trim(ReadFileText(AutoFile)) = 'on';
    except
    end;
  end;
  Result := FAutoTags;
end;

procedure SetAutoTags(AOn: Boolean);
begin
  if AOn = AutoTags then Exit;
  FAutoTags := AOn;
  try
    if AOn then WriteFileText(AutoFile, 'on') else WriteFileText(AutoFile, 'off');
  except
  end;
  if (MainForm <> nil) and (MainForm.MenuBar <> nil) then MainForm.MenuBar.UpdateEnabled;
end;

procedure CmdToggleAutoTags;
begin
  SetAutoTags(not AutoTags);
  if AutoTags then Msg('Opening otb in a directory without tags generates them in the background, ' +
    'and tags are kept up to date as files change.')
  else Msg('Tags are generated only when asked for.');
end;

{ tag_stop only means something while tags are being generated }
function TagsBusy: Boolean;
begin
  Result := (TagsRunning <> '') or (Queue.Count > 0);
end;

procedure CmdTagStop;
begin
  if not StopTags then Msg('No tags are being generated.')
  else Msg('Stopping tag generation...');
end;

initialization
  Queue := TList.Create;
  Roots := TStringList.Create;
  OnFileSaved := @FileSaved;
  RegisterCommand('toggle_auto_tags', @CmdToggleAutoTags,
    'Turn generating tags in the background for newly opened directories on or off. ' +
    'While on, tags are also kept up to date: saved files are re-tagged, and files ' +
    'changed outside otb are found when otb starts and when its window comes to the front.');
  RegisterCommand('tag_stop', @CmdTagStop,
    'Stop the tag generation in progress (and drop any waiting to run). ' +
    'Only enabled while tags are being generated.');
  RegisterCommandCheck('tag_stop', @TagsBusy);

finalization
  ClearQueue;
  Queue.Free;
  Roots.Free;

end.
