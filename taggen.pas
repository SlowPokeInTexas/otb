unit taggen;

{ Generates tags: runs ctags and stores what it finds in the context database
  of the directory (<dir>/.otb/context.db).

  All the work is done in a thread (TTagJob). One job runs at a time in an
  otb process (others queue behind it), and one at a time per directory
  across otb processes: a lock on <dir>/.otb/taggen.lock holds off another
  otb tagging the same directory, while otbs in different directories tag
  at the same time. The job's working files (file lists for ctags, its
  output, the parts' databases) go in <dir>/.otb/tmp, with the tags.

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

  Without ctags (CtagsCmd's program not found), the same jobs make the tags
  with tree-sitter instead (tstags.TTSTagger): each file of a language with
  a grammar is parsed in this process, on the same threads, and its tags are
  written as ctags would write them, so the rest is the same.

  New tags are written as a new generation in many short transactions, so
  nothing else waits long for the database; then the database switches to it
  and the old ones are deleted. A job that is stopped or dies leaves the old
  tags in use. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, Math, StrUtils, Process, ExtCtrls, Forms, DateUtils,
  Generics.Collections, LazFileUtils, FileUtil, LazUTF8, context, tagindex;

var
  CtagsCmd: string = 'ctags';
  { how many ctags run at once on a whole tree, each on a share of its files
    (option tag_threads); by default the CPU's cores (set at start); 0: as
    many as the CPU has, half for jobs in the background, at most 16 }
  TagThreads: Integer = 0;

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

{ the names FileName has in the tags of the context database Db (the
  present generation); nil when it has none, or there are none }
function DbFileTagNames(const Db, FileName: string): TStringArray;
{ FileName's tags in Db (the present generation) become Tags, at once.
  False, with Err, when they cannot: no tags in Db, or a job is making them
  anew (its generation will have the file) }
function SaveFileTags(const Db, FileName: string; const Tags: TTagEntries;
  out Err: string): Boolean;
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
  main, commands, edcore, cmdbrief, cmdextra, msgpane, tstags, extdeps;

{ again: compiling the units above can reset it (a uses cycle) }
{$WARN 5024 OFF}

{$PUSH}{$WARN SYMBOL_PLATFORM OFF}
const
  { FindFirst's attribute for a symbolic link (FPC marks faSymLink as
    platform-specific) }
  SymLinkAttr = faSymLink;
{$POP}


const
  // line numbers, whole kind names, signatures and end lines
  TagFields = ' --fields=+nKSe --exclude=' + ContextDirName + ' ';
  // rows per transaction when writing or purging tags: big enough that the
  // commits cost little, small enough that a save waits only a moment
  BatchSize = 50000;
  MaxAutoThreads = 16;
  MinFilesPerThread = 100;   // fewer files: not worth another ctags
  RetryMs = 3000;
  MaxTSFile = 32 * 1024 * 1024;   // bigger files: not parsed for tags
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

  { a share of a tree's tags, saved by its thread in a database of its own }
  TPartFile = record
    DbFile: string;
    Files, Count: Integer;
  end;
  TPartFiles = array of TPartFile;

  TTagJob = class(TThread)
  private
    // what to do
    FKind: TJobKind;
    FAuto: Boolean;         // only when Dir has no tags yet
    FBackground: Boolean;
    FDir, FArgs, FOnly, FCmd: string;
    FTagger: TTSTagger;     // no ctags: tree-sitter makes the tags (nil: ctags)
    FNoTool: string;        // set: neither ctags nor tree-sitter can, and why
    FQueued: TQueued;      // what the queue had (put back when another otb is busy)
    FClear: TStringList;    // files whose tags go before the new ones come (absolute)
    FTimeStart: Int64;      // when the job started (Unix seconds, local)
    FUpdated: Integer;      // jkFiles / jkRefresh: the files re-tagged or dropped
    FLockName, FTemp: string;
    FStop, FQuit: Boolean;  // FQuit: otb is closing
    // how it went
    FBegan, FTold: Boolean; // past the Covered test; the user was told
    FOver, FStopped, FSkipped, FLocked: Boolean;
    FCount, FFiles: Integer;
    FThreads: Integer;      // the ctags that tagged the tree at once (0, 1: one)
    FError: string;
    FStart, FTook: QWord;
    FLock: THandle;
    FDb: TCtxDb;
    function TakeLock: Boolean;
    procedure ReleaseLock;
    function Covered: Boolean;
    procedure RunCtags;
    procedure RunTreeSitter(Files: TStrings);
    function TreeParts(out Res: TPartFiles): Boolean;
    procedure WriteParts(const Res: TPartFiles);
    function MetaInt(const Key: string): Int64;
    procedure Purge(Keep: Int64);
    procedure WriteAll(Old: ITagIndex; const News: TTagIndexes);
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

  { one ctags on a share of a tree's files: reads what it wrote and saves the
    tags in a database of its own (Res), for the job to copy in at the end }
  TTagPart = class(TThread)
  private
    FDir, FProg, FCmd, FOut: string;
    FTagger: TTSTagger;     // set: tree-sitter on FShare in place of FCmd
    FShare: TStrings;
    FStop: PBoolean;
    FRes: TPartFile;
    FError: string;
    FStopped: Boolean;
    procedure Save(Ix: ITagIndex);
  protected
    procedure Execute; override;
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
  FTagger.Free;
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
  if FLockName = '' then Exit(True);   // no context folder: no lock to take
  {$IFDEF UNIX}
  FLock := fpOpen(FLockName, O_RDWR or O_CREAT, &600);
  if FLock = THandle(-1) then Exit(True);   // no lock file: this process' rule must do
  fpFcntl(FLock, F_SETFD, 1 {FD_CLOEXEC});
  Result := fpFlock(FLock, LOCK_EX or LOCK_NB) = 0;
  if not Result then
  begin
    // held by another otb; any other failure (a filesystem with no locks,
    // such as some network and WSL Windows drives): go on without one
    Result := fpGetErrno <> ESysEWOULDBLOCK;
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

{ runs Cmd (Prog with its arguments) in Dir through the shell; False when
  Stop^ ended it; raises when it fails }
function RunTool(const Dir, Prog: string; Cmd: string; Stop: PBoolean): Boolean;
var
  P: TProcess;
  Buf: array[0..4095] of Byte;
  N, Code: Integer;
  Outp, S: string;
begin
  Result := False;
  Outp := '';
  P := TProcess.Create(nil);
  try
    P.CurrentDirectory := Dir;
    {$IFDEF WINDOWS}
    P.Executable := GetEnvironmentVariable('COMSPEC');
    if P.Executable = '' then P.Executable := 'cmd.exe';
    P.Parameters.Add('/c');
    P.ShowWindow := swoHIDE;
    {$ELSE}
    P.Executable := '/bin/sh';
    P.Parameters.Add('-c');
    // ctags in the shell's place, so that stopping it stops ctags
    if Pos('=', Copy(Prog, 1, Pos(' ', Prog + ' '))) = 0 then Cmd := 'exec ' + Cmd;
    {$ENDIF}
    P.Parameters.Add(Cmd);
    P.Options := [poUsePipes, poStderrToOutPut, poNoConsole];
    P.Execute;
    repeat
      if Stop^ then
      begin
        P.Terminate(1);
        P.WaitOnExit;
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
    raise Exception.CreateFmt('%s failed (exit %d): %s', [Prog, Code, Trim(Copy(Outp, 1, 200))]);
  Result := True;
end;

procedure TTagJob.RunCtags;
begin
  if not RunTool(FDir, FCmd, FCmd + TagFields + '-f ' + ShellQuote(FTemp) + ' ' + FArgs, @FStop) then
  begin
    FStopped := True;
    Exit;
  end;
  if not FileExists(FTemp) then
    raise Exception.CreateFmt('%s wrote no tags for %s.', [FCmd, FDir]);
end;

{ the text of a file to parse for tags; False: too big, binary, unreadable }
function ReadSource(const FileName: string; out Text: string): Boolean;
var
  F: TFileStream;
  N: Int64;
begin
  Result := False;
  Text := '';
  try
    F := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
    try
      N := F.Size;
      if N > MaxTSFile then Exit;
      SetLength(Text, N);
      if N > 0 then F.ReadBuffer(Text[1], N);
    finally
      F.Free;
    end;
  except
    Exit;
  end;
  // a NUL near the start: not text
  Result := Pos(#0, Copy(Text, 1, 8192)) = 0;
end;

{ the tags of Files (absolute) by tree-sitter, written to OutFile as ctags
  writes them; False when Stop^ ended it }
function WriteTreeSitterTags(Tagger: TTSTagger; Files: TStrings; const OutFile: string;
  Stop: PBoolean): Boolean;
var
  F: TFileStream;
  I, J: Integer;
  Text, Line: string;
  Tags: TTagEntries;
begin
  Result := False;
  F := TFileStream.Create(OutFile, fmCreate);
  try
    for I := 0 to Files.Count - 1 do
    begin
      if Stop^ then Exit;
      if (Pos(#9, Files[I]) > 0) or not Tagger.Handles(Files[I]) then Continue;
      if not ReadSource(Files[I], Text) then Continue;
      try
        if not Tagger.Tags(Files[I], Text, Tags) then Continue;
      except
        Continue;   // one file the parser chokes on: the others still
      end;
      for J := 0 to High(Tags) do
        if (Tags[J].Name <> '') and (Pos(#9, Tags[J].Name) = 0) then
        begin
          Line := TagFileLine(Tags[J]) + #10;
          F.WriteBuffer(Line[1], Length(Line));
        end;
    end;
    Result := True;
  finally
    F.Free;
  end;
end;

{ the files a scan's arguments name (as cmdtools writes them: quoted names
  and wildcards, relative to Dir; options are passed by), absolute }
procedure ArgFiles(const Dir, Args: string; List: TStrings);
var
  I, L: Integer;
  W, D, P: string;
  Q: Char;
  Have: Boolean;
  SR: TSearchRec;

  procedure Take;
  begin
    if Have and (W <> '') and (W[1] <> '-') then
    begin
      if not FilenameIsAbsolute(W) then W := IncludeTrailingPathDelimiter(Dir) + W;
      if (Pos('*', W) > 0) or (Pos('?', W) > 0) then
      begin
        P := ExtractFilePath(W);
        if FindFirst(W, faAnyFile, SR) = 0 then
        try
          repeat
            if (SR.Attr and faDirectory) = 0 then List.Add(P + SR.Name);
          until FindNext(SR) <> 0;
        finally
          FindClose(SR);
        end;
      end
      else if FileExists(W) then
        List.Add(ExpandFileName(W));
    end;
    W := '';
    Have := False;
  end;

begin
  D := Args;
  L := Length(D);
  I := 1;
  W := '';
  Have := False;
  while I <= L do
  begin
    case D[I] of
      ' ', #9:
        Take;
      '''', '"':
        begin
          // to the closing quote, as it is
          Q := D[I];
          Have := True;
          Inc(I);
          while (I <= L) and (D[I] <> Q) do
          begin
            W := W + D[I];
            Inc(I);
          end;
        end;
      {$IFNDEF WINDOWS}
      '\':
        begin
          // \' (ShellQuote's quote inside quotes): the next character as it is
          Have := True;
          if I < L then Inc(I);
          W := W + D[I];
        end;
      {$ENDIF}
    else
      Have := True;
      W := W + D[I];
    end;
    Inc(I);
  end;
  Take;
end;

{ RunCtags' work by tree-sitter, on Files (absolute), into FTemp }
procedure TTagJob.RunTreeSitter(Files: TStrings);
begin
  if not WriteTreeSitterTags(FTagger, Files, FTemp, @FStop) then FStopped := True;
end;

const
  PartSchema =
    'CREATE TABLE f (id INTEGER PRIMARY KEY, path TEXT);' +
    'CREATE TABLE t (file INTEGER, name TEXT, pattern TEXT, whole INTEGER, kind TEXT,' +
    ' scope TEXT, signature TEXT, line INTEGER, end_line INTEGER);';

procedure TTagPart.Save(Ix: ITagIndex);
var
  Db: TCtxDb;
  St, SF: TCtxStmt;
  Map: array of Integer;
  I, Id: Integer;
  E: TTagEntry;
  D, FN: string;
begin
  if FileExists(FRes.DbFile) then SysUtils.DeleteFile(FRes.DbFile);
  D := IncludeTrailingPathDelimiter(FDir);
  Db := TCtxDb.Open(FRes.DbFile);
  try
    // a scratch file: no journal, no waiting for the disk
    Db.Exec('PRAGMA journal_mode=OFF');
    Db.Exec('PRAGMA synchronous=OFF');
    Db.Exec(PartSchema);
    Db.Exec('BEGIN');
    St := Db.Prepare('INSERT INTO t VALUES (?,?,?,?,?,?,?,?,?)');
    SF := Db.Prepare('INSERT INTO f VALUES (?,?)');
    try
      SetLength(Map, Ix.FileCount);
      for I := 0 to Ix.Count - 1 do
      begin
        if (I and $FFFF = 0) and FStop^ then
        begin
          FStopped := True;
          Exit;
        end;
        Id := Ix.FileIdOf(I);
        if Map[Id] = 0 then
        begin
          Inc(FRes.Files);
          Map[Id] := FRes.Files;
          FN := Ix.FileOfId(Id);
          if AnsiStartsStr(D, FN) then FN := Copy(FN, Length(D) + 1, MaxInt);
          SF.Reset;
          SF.Bind(1, Int64(FRes.Files));
          SF.Bind(2, FN);
          SF.Step;
        end;
        E := Ix.Entry(I);
        St.Reset;
        St.Bind(1, Int64(Map[Id]));
        St.Bind(2, E.Name);
        St.Bind(3, E.Pattern);
        St.Bind(4, Int64(Ord(E.WholeLine)));
        St.Bind(5, E.Kind);
        St.Bind(6, E.Scope);
        St.Bind(7, E.Signature);
        St.Bind(8, Int64(E.Line));
        St.Bind(9, Int64(E.EndLine));
        St.Step;
        Inc(FRes.Count);
      end;
    finally
      St.Free;
      SF.Free;
    end;
    Db.Exec('COMMIT');
  finally
    Db.Free;
  end;
end;

procedure TTagPart.Execute;
var
  Ix: ITagIndex;
  Ran: Boolean;
begin
  try
    if FTagger <> nil then Ran := WriteTreeSitterTags(FTagger, FShare, FOut, FStop)
    else Ran := RunTool(FDir, FProg, FCmd, FStop);
    if not Ran then
      FStopped := True
    else if not FileExists(FOut) then
      raise Exception.CreateFmt('%s wrote no tags.', [FProg])
    else if not FStop^ then
    begin
      Ix := ParseTagsFile(FOut, FDir);
      SysUtils.DeleteFile(FOut);   // read: its space back before saving
      Save(Ix);
    end;
  except
    on E: Exception do FError := E.Message;
  end;
  Ix := nil;
  if FileExists(FOut) then SysUtils.DeleteFile(FOut);
end;

{ the CPU's cores. FPC 3.2 says 1 on Linux: there the kernel's list of the
  online ones ("0-31", "0,2-5") }
function CpuCount: Integer;
var
  S, R: string;
  P, Dash, A, B: Integer;
  {$IFDEF LINUX}
  F: TextFile;
  {$ENDIF}
begin
  Result := TThread.ProcessorCount;
  {$IFDEF LINUX}
  // a text file read: sysfs files say they are 4096 bytes long
  S := '';
  AssignFile(F, '/sys/devices/system/cpu/online');
  {$I-}
  Reset(F);
  {$I+}
  if IOResult <> 0 then Exit;
  try
    ReadLn(F, S);
  finally
    CloseFile(F);
  end;
  S := Trim(S);
  if S = '' then Exit;
  B := 0;
  while S <> '' do
  begin
    P := Pos(',', S);
    if P = 0 then P := Length(S) + 1;
    R := Copy(S, 1, P - 1);
    Delete(S, 1, P);
    Dash := Pos('-', R);
    if Dash = 0 then
    begin
      if StrToIntDef(R, -1) >= 0 then Inc(B);
    end
    else
    begin
      A := StrToIntDef(Copy(R, Dash + 1, MaxInt), -1) - StrToIntDef(Copy(R, 1, Dash - 1), 0);
      if A >= 0 then Inc(B, A + 1);
    end;
  end;
  Result := Max(Result, B);
  {$ENDIF}
end;

{ how many ctags to run at once on a tree }
function PartCount(Background: Boolean): Integer;
begin
  if TagThreads > 0 then Exit(Min(TagThreads, 64));
  Result := CpuCount;
  if Background then Result := Result div 2;
  Result := Max(1, Min(Result, MaxAutoThreads));
end;

procedure DropParts(var Res: TPartFiles);
var
  J: Integer;
begin
  for J := 0 to High(Res) do
    if FileExists(Res[J].DbFile) then SysUtils.DeleteFile(Res[J].DbFile);
  Res := nil;
end;

{ the whole tree. ctags lists the files it would tag (its own excludes and
  options apply); the biggest first go to the share with least so far, and a
  thread per share runs ctags on it, reads its tags and saves them in a
  database of its own. Nothing goes into the context database until all are
  done (WriteParts). With one thread, or when the list cannot be had, one
  thread runs ctags -R. False: stopped, or nothing to write. }
function TTagJob.TreeParts(out Res: TPartFiles): Boolean;
var
  N, I, J, Best, Cut: Integer;
  ListOut, Line, Path, Err: string;
  Lines, Paths: TStringList;
  Sizes: array of Int64;
  Order: array of Integer;
  Loads: array of Int64;
  Shares: array of TStringList;
  Parts: array of TTagPart;
  Waited: array of Boolean;    // joined once: a second WaitFor never returns
  Stopped: Boolean;

  procedure SortBySize;
  var
    Gap, A, B, T: Integer;
  begin
    // shell sort, biggest first
    Gap := Length(Order) div 2;
    while Gap > 0 do
    begin
      for A := Gap to High(Order) do
      begin
        T := Order[A];
        B := A;
        while (B >= Gap) and (Sizes[Order[B - Gap]] < Sizes[T]) do
        begin
          Order[B] := Order[B - Gap];
          Dec(B, Gap);
        end;
        Order[B] := T;
      end;
      Gap := Gap div 2;
    end;
  end;

begin
  Result := False;
  Res := nil;
  FThreads := 0;
  N := PartCount(FBackground);
  Paths := TStringList.Create;
  Lines := TStringList.Create;
  ListOut := FTemp + '.files';
  try
    if FTagger <> nil then
    begin
      // no ctags: the files tree-sitter can tag
      WalkChanged(FDir, Low(Int64), Lines);
      if FStop then
      begin
        FStopped := True;
        Exit;
      end;
      for I := 0 to Lines.Count - 1 do
        if FTagger.Handles(Lines[I]) then Paths.Add(Lines[I]);
      Lines.Clear;
      N := Min(N, Paths.Count div MinFilesPerThread);
    end
    else if N > 1 then
    begin
      // the files, and their languages ("path: Lang"; NONE: ctags passes it by)
      try
        if not RunTool(FDir, FCmd, FCmd + ' -R --exclude=' + ContextDirName +
          ' --print-language . > ' + ShellQuote(ListOut), @FStop) then
        begin
          FStopped := True;
          Exit;
        end;
        Lines.LoadFromFile(ListOut);
      except
        Lines.Clear;   // an old ctags: one -R
      end;
      if FileExists(ListOut) then SysUtils.DeleteFile(ListOut);
      for I := 0 to Lines.Count - 1 do
      begin
        Line := Lines[I];
        Cut := RPos(': ', Line);
        if (Cut <= 1) or (Copy(Line, Cut + 2, MaxInt) = 'NONE') then Continue;
        Paths.Add(Copy(Line, 1, Cut - 1));
      end;
      Lines.Clear;
      N := Min(N, Paths.Count div MinFilesPerThread);
    end;
    N := Max(N, 1);
    SetLength(Shares, N);
    SetLength(Parts, N);
    SetLength(Waited, N);
    SetLength(Loads, N);
    for J := 0 to N - 1 do
    begin
      Waited[J] := False;
      Loads[J] := 0;
      Shares[J] := nil;
      Parts[J] := nil;
    end;
    try
      if (N > 1) or (FTagger <> nil) then
      begin
        SetLength(Sizes, Paths.Count);
        SetLength(Order, Paths.Count);
        for I := 0 to Paths.Count - 1 do
        begin
          Path := Paths[I];
          if not FilenameIsAbsolute(Path) then Path := IncludeTrailingPathDelimiter(FDir) + Path;
          Sizes[I] := Max(FileSizeUtf8(Path), 1);
          Order[I] := I;
        end;
        SortBySize;
        for J := 0 to N - 1 do Shares[J] := TStringList.Create;
        for I := 0 to High(Order) do
        begin
          Best := 0;
          for J := 1 to N - 1 do
            if Loads[J] < Loads[Best] then Best := J;
          Shares[Best].Add(Paths[Order[I]]);
          Inc(Loads[Best], Sizes[Order[I]]);
        end;
      end;
      Paths.Clear;
      SetLength(Res, N);
      for J := 0 to N - 1 do
      begin
        Res[J].DbFile := FTemp + '.part' + IntToStr(J) + '.db';
        Res[J].Files := 0;
        Res[J].Count := 0;
        Parts[J] := TTagPart.Create(True);
        Parts[J].FDir := FDir;
        Parts[J].FProg := FCmd;
        Parts[J].FOut := FTemp + '.' + IntToStr(J);
        Parts[J].FRes := Res[J];
        Parts[J].FStop := @FStop;
        Parts[J].FTagger := FTagger;
        Parts[J].FShare := Shares[J];
        if FTagger <> nil then
          // tree-sitter on its share, in the thread
        else if N = 1 then
          Parts[J].FCmd := FCmd + TagFields + '-f ' + ShellQuote(Parts[J].FOut) + ' -R .'
        else
        begin
          Shares[J].SaveToFile(FTemp + '.list' + IntToStr(J));
          Parts[J].FCmd := FCmd + TagFields + '-f ' + ShellQuote(Parts[J].FOut) +
            ' -L ' + ShellQuote(FTemp + '.list' + IntToStr(J));
        end;
        Parts[J].Start;
      end;
      FThreads := N;
      // all of them, then what they found
      Err := '';
      Stopped := False;
      for J := 0 to N - 1 do
      begin
        Parts[J].WaitFor;
        Waited[J] := True;
        if Parts[J].FStopped then Stopped := True;
        if (Err = '') and (Parts[J].FError <> '') then Err := Parts[J].FError;
        Res[J] := Parts[J].FRes;
      end;
      if Stopped or FStop then
      begin
        FStopped := True;
        Exit;
      end;
      if Err <> '' then raise Exception.Create(Err);
      Result := True;
    finally
      for J := 0 to N - 1 do
      begin
        if Parts[J] <> nil then
        begin
          // an error before all were waited for: stop the rest
          if not Waited[J] then
          begin
            FStop := True;
            Parts[J].WaitFor;
          end;
          Parts[J].Free;
        end;
        Shares[J].Free;
        if FileExists(FTemp + '.list' + IntToStr(J)) then
          SysUtils.DeleteFile(FTemp + '.list' + IntToStr(J));
      end;
    end;
  finally
    Paths.Free;
    Lines.Free;
    if FileExists(ListOut) then SysUtils.DeleteFile(ListOut);
  end;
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
  if FindFirst(P + AllFilesMask, faAnyFile {$IFDEF UNIX}or SymLinkAttr{$ENDIF}, SR) = 0 then
  try
    repeat
      if (SR.Name = '') or (SR.Name[1] = '.') then Continue;
      if (SR.Attr and faDirectory) <> 0 then
      begin
        if (SR.Attr and SymLinkAttr) = 0 then WalkChanged(P + SR.Name, Since, List);
      end
      else if ((SR.Attr and SymLinkAttr) <> 0) and DirectoryExists(P + SR.Name) then
        Continue   // a link to a directory: not followed
      else
      begin
        X := ' ' + LowerCase(ExtractFileExt(SR.Name)) + ' ';
        if (X <> '  ') and (Pos(X, SkipExts) > 0) then Continue;
        if DateTimeToUnix(SR.TimeStamp) > Since then List.Add(P + SR.Name);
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

{ everything anew: Old's files that News do not have (Old may be nil), then
  each of News (a file is in one of them only) }
procedure TTagJob.WriteAll(Old: ITagIndex; const News: TTagIndexes);
var
  Gen, Cur: Int64;
  St, SF: TCtxStmt;
  Map: array of Int64;   // file ids in the database, per index; 0 not yet
  NextId: Int64;
  Pending, I: Integer;

  function InNews(const FN: string): Boolean;
  var
    K: Integer;
  begin
    for K := 0 to High(News) do
      if News[K].HasFile(FN) then Exit(True);
    Result := False;
  end;

  procedure Put(Ix: ITagIndex; IsOld: Boolean);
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
      if IsOld and (InNews(FN) or (FN = FOnly)) then Continue;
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
    if Old <> nil then Put(Old, True);
    for I := 0 to High(News) do
      if not FStop then Put(News[I], False);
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

{ the shares TreeParts saved, as the next generation: each copied in by
  SQLite itself, a batch of rows per transaction so that others get in }
procedure TTagJob.WriteParts(const Res: TPartFiles);
const
  Cols = 'name, pattern, whole, kind, scope, signature, line, end_line';
var
  Gen, Cur: Int64;
  J, Lo, Offset: Integer;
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
  FFiles := 0;
  Offset := 0;
  for J := 0 to High(Res) do
  begin
    if FStop then Break;
    if Res[J].Count = 0 then Continue;
    FDb.Exec('ATTACH DATABASE ''' + StringReplace(Res[J].DbFile, '''', '''''', [rfReplaceAll]) +
      ''' AS part');
    try
      FDb.Exec('BEGIN IMMEDIATE');
      FDb.Exec(Format('INSERT INTO tag_files (gen, id, path) SELECT %d, id + %d, path FROM part.f',
        [Gen, Offset]));
      FDb.Exec('COMMIT');
      Lo := 0;
      while (Lo < Res[J].Count) and not FStop do
      begin
        FDb.Exec('BEGIN IMMEDIATE');
        FDb.Exec(Format('INSERT INTO tags (gen, file, %s) SELECT %d, file + %d, %s FROM part.t' +
          ' WHERE rowid > %d AND rowid <= %d', [Cols, Gen, Offset, Cols, Lo, Lo + BatchSize]));
        FDb.Exec('COMMIT');
        Inc(Lo, BatchSize);
        Sleep(2);   // let others at the database
      end;
    finally
      FDb.Exec('DETACH DATABASE part');
    end;
    Inc(Offset, Res[J].Files);
    Inc(FFiles, Res[J].Files);
    Inc(FCount, Res[J].Count);
  end;
  if FStop then
  begin
    FStopped := True;
    Purge(Cur);
    Exit;
  end;
  FDb.Exec('BEGIN IMMEDIATE');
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
  Parts: TPartFiles;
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
        try
          if not TreeParts(Parts) then
          begin
            FStopped := FStopped or FStop;
            Exit;
          end;
          WriteParts(Parts);
        finally
          DropParts(Parts);
        end;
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
    if FTagger <> nil then
      RunTreeSitter(Changed)
    else
    begin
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
  Old, New: ITagIndex;
  Parts: TPartFiles;
  Files: TStringList;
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
  Parts := nil;
  try
  if FKind = jkTree then
  begin
    // the whole tree: on several threads at once
    if not TreeParts(Parts) then
    begin
      FStopped := FStopped or FStop;
      Exit;
    end;
  end
  else
  begin
    if FTagger <> nil then
    begin
      Files := TStringList.Create;
      try
        ArgFiles(FDir, FArgs, Files);
        RunTreeSitter(Files);
      finally
        Files.Free;
      end;
    end
    else
      RunCtags;
    if FStopped then Exit;
    New := ParseTagsFile(FTemp, FDir);
  end;
  FDb := OpenContextDb(FDir, True);
  if FDb = nil then
    raise Exception.CreateFmt('Cannot write %s.', [ContextDbOf(FDir)]);
  try
    FDb.BusyTimeout(20000);
    Gen := MetaInt('tags_gen');
    if FKind = jkTree then
      WriteParts(Parts)
    else if Gen > 0 then
      WriteScan(New, Gen)
    else
    begin
      // the first tags in this database: keep those of a tags file
      Old := nil;
      FN := IncludeTrailingPathDelimiter(FDir) + 'tags';
      if FileExists(FN) then Old := LoadTagIndex(FN);
      WriteAll(Old, [New]);
    end;
  finally
    FreeAndNil(FDb);
  end;
  finally
    DropParts(Parts);
  end;
end;

procedure TTagJob.Execute;
begin
  try
    if FNoTool <> '' then
      FError := FNoTool
    else if not TakeLock then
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
  if J.FTagger <> nil then Result := Result + ' with tree-sitter (no ctags)';
  if J.FThreads > 1 then Result := Result + Format(' on %d threads', [J.FThreads]);
  if J.FCount > 0 then
    Result := Result + Format(' - %s tags/s', [Thousands(Round(J.FCount / Secs))]);
  if J.FTook < 1000 then Result := Result + '. (Blink and you missed it)'
  else if J.FCount / Secs > 50000 then Result := Result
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
  if not CtagsFound then
  begin
    // no ctags: tree-sitter (grammars and queries loaded here, on the main thread)
    Job.FTagger := TTSTagger.Create;
    if not Job.FTagger.Usable then
    begin
      // not ctags then either: it is not there
      Job.FNoTool := Format('%s was not found, and tree-sitter cannot make them: %s',
        [CtagsProgram, Job.FTagger.Why]);
      FreeAndNil(Job.FTagger);
    end;
  end;
  Job.FLock := THandle(-1);
  // the lock and the working files are the directory's own
  CleanContextTemp(Dir);
  Job.FLockName := ContextFolder(Dir, True);
  if Job.FLockName <> '' then Job.FLockName := Job.FLockName + PathDelim + 'taggen.lock';
  Job.FTemp := IncludeTrailingPathDelimiter(ContextTempDir(Dir)) +
    Format('tags-%d-%d.tmp', [GetProcessID, GetTickCount64]);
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
      // another otb is tagging this directory: later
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
    if J.FLocked then Fail('Another otb is generating the tags of ' + Dir + '; try again when it is done.');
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

function DbRelPath(const Dir, FN: string): string;
var
  D: string;
begin
  D := IncludeTrailingPathDelimiter(Dir);
  if AnsiStartsStr(D, FN) then Result := Copy(FN, Length(D) + 1, MaxInt) else Result := FN;
end;

function DbFileTagNames(const Db, FileName: string): TStringArray;
var
  C: TCtxDb;
  St: TCtxStmt;
  Gen: Int64;
  N: Integer;
begin
  Result := nil;
  if not FileExists(Db) or not ContextAvailable then Exit;
  try
    C := TCtxDb.OpenRead(Db);
  except
    Exit;
  end;
  try
    try
      St := C.Prepare('SELECT value FROM meta WHERE key = ''tags_gen''');
      try
        if not St.Step then Exit;
        Gen := StrToInt64Def(St.Str(0), 0);
      finally
        St.Free;
      end;
      // the file's id first, then its rows by the (gen, file) index
      St := C.Prepare('SELECT name FROM tags WHERE gen = ?1 AND file =' +
        ' (SELECT id FROM tag_files WHERE gen = ?2 AND path = ?3)');
      try
        St.Bind(1, Gen);
        St.Bind(2, Gen);
        St.Bind(3, DbRelPath(TagSourceDir(Db), FileName));
        N := 0;
        while St.Step do
        begin
          if N >= Length(Result) then SetLength(Result, N * 2 + 16);
          Result[N] := St.Str(0);
          Inc(N);
        end;
        SetLength(Result, N);
      finally
        St.Free;
      end;
    except
      Result := nil;   // no tags tables yet
    end;
  finally
    C.Free;
  end;
end;

function SaveFileTags(const Db, FileName: string; const Tags: TTagEntries;
  out Err: string): Boolean;
var
  Dir, Rel: string;
  C: TCtxDb;
  St: TCtxStmt;
  Gen, Id: Int64;
  I: Integer;
begin
  Result := False;
  Err := '';
  Dir := TagSourceDir(Db);
  if (Job <> nil) and SameFileName(IncludeTrailingPathDelimiter(Job.FDir),
    IncludeTrailingPathDelimiter(Dir)) then
  begin
    Err := 'tags are being made for ' + Dir;
    Exit;
  end;
  C := OpenContextDb(Dir, False);
  if C = nil then
  begin
    Err := 'cannot open ' + Db;
    Exit;
  end;
  try
    try
      C.BusyTimeout(5000);
      C.Exec('BEGIN IMMEDIATE');
      try
        St := C.Prepare('SELECT value FROM meta WHERE key = ''tags_gen''');
        try
          if St.Step then Gen := StrToInt64Def(St.Str(0), 0) else Gen := 0;
        finally
          St.Free;
        end;
        if Gen <= 0 then
        begin
          Err := 'no tags in ' + Db;
          C.Exec('ROLLBACK');
          Exit;
        end;
        Rel := DbRelPath(Dir, FileName);
        Id := 0;
        St := C.Prepare('SELECT id FROM tag_files WHERE gen = ? AND path = ?');
        try
          St.Bind(1, Gen);
          St.Bind(2, Rel);
          if St.Step then Id := St.Int(0);
        finally
          St.Free;
        end;
        if Id = 0 then
        begin
          // a file new to the tags
          St := C.Prepare('SELECT COALESCE(MAX(id), 0) + 1 FROM tag_files WHERE gen = ?');
          try
            St.Bind(1, Gen);
            St.Step;
            Id := St.Int(0);
          finally
            St.Free;
          end;
          St := C.Prepare('INSERT INTO tag_files (gen, id, path) VALUES (?,?,?)');
          try
            St.Bind(1, Gen);
            St.Bind(2, Id);
            St.Bind(3, Rel);
            St.Step;
          finally
            St.Free;
          end;
        end;
        St := C.Prepare('DELETE FROM tags WHERE gen = ? AND file = ?');
        try
          St.Bind(1, Gen);
          St.Bind(2, Id);
          St.Step;
        finally
          St.Free;
        end;
        St := C.Prepare(InsertTag);
        try
          for I := 0 to High(Tags) do BindTag(St, Gen, Id, Tags[I]);
        finally
          St.Free;
        end;
        // readers see the change: their key of this source moves on
        St := C.Prepare('INSERT OR REPLACE INTO meta (key, value) VALUES (''tags_stamp'', ?)');
        try
          St.Bind(1, NewStamp);
          St.Step;
        finally
          St.Free;
        end;
        C.Exec('COMMIT');
        Result := True;
      except
        C.Exec('ROLLBACK');
        raise;
      end;
    except
      on E: Exception do
      begin
        Err := E.Message;
        Result := False;
      end;
    end;
  finally
    C.Free;
  end;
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
  TagThreads := EnsureRange(CpuCount, 1, 64);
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
