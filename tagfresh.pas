unit tagfresh;

{ Tags that keep up with editing. The tags in the database (or a tags file)
  are as the files were when they were made; a file changed since then has
  its tags made again from its text now, and lookups use those instead of
  the old ones (tagindex.FreshTagIndexes).

  A file counts as changed when it is open with unsaved changes, or was
  saved since its tags were made and they could not be saved with it. Its
  new tags are made when a lookup first wants them and kept until the text
  changes again. Large files (shown a window at a time) are left as they
  are.

  A file's tags come from tree-sitter when its language has tree-sitter
  tags and they lose none of the names its present tags have (tstags);
  otherwise from ctags on a copy of its text. Without ctags, tree-sitter
  makes every file's tags (by the language's outline query when it has no
  tags rules).

  Saving a file under a context database writes its new tags into the
  database at once (the present generation), so they last; when that
  cannot be done (tags being made for the tree), the file is remembered as
  changed instead, as before. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  tagindex;

{ FileName's tags from Text now: tree-sitter if it can (Source
  'tree-sitter'), else ctags ('ctags'); Missing: a name tree-sitter lacked.
  Main thread only. }
function FileTagsNow(const FileName, Text: string; out Source, Missing: string): TTagEntries;

implementation

uses
  Classes, SysUtils, Process, LazFileUtils, FileUtil, taggen,
  edcore, main, buffers, tstags, msgpane, context, Forms, extdeps;

type
  TFresh = record
    FileName: string;
    Key: string;         // the text it was made from: unsaved edit or file stamp
    Index: ITagIndex;    // nil: ctags found nothing it could use
  end;

var
  Fresh: array of TFresh;
  Saved: TStringList = nil;    // files saved here; Objects: none, see SavedKeys
  SavedKeys: TStringList = nil;  // per saved file, its sources' keys then
  WorkDir: string = '';
  NextSlot: Integer = 0;
  PrevSaved: procedure(const FileName: string) = nil;
  PrevWritten: procedure(const Source: string) = nil;

type
  { a saved file's tags: in the database, and shown from here until the
    database is read again (a background reload) }
  TJustSaved = record
    FileName, Db: string;
    Index: ITagIndex;
    Seq: Integer;
  end;

  { a database read again after saves: one at a time, again when more were
    saved meanwhile }
  TReload = record
    Db: string;
    Running, Again: Boolean;
    UpTo: Integer;         // saves up to this Seq are in it
  end;

  TReloader = class
    procedure Reloaded(const FileName: string; Installed: Boolean);
  end;

var
  JustSaved: array of TJustSaved;
  Reloads: array of TReload;
  SaveSeq: Integer = 0;
  Reloader: TReloader = nil;

procedure StartReload(const Db: string);
var
  I, K: Integer;
begin
  K := -1;
  for I := 0 to High(Reloads) do
    if Reloads[I].Db = Db then K := I;
  if K < 0 then
  begin
    SetLength(Reloads, Length(Reloads) + 1);
    K := High(Reloads);
    Reloads[K].Db := Db;
    Reloads[K].Running := False;
    Reloads[K].Again := False;
  end;
  if Reloads[K].Running then
  begin
    Reloads[K].Again := True;
    Exit;
  end;
  Reloads[K].Running := True;
  Reloads[K].Again := False;
  Reloads[K].UpTo := SaveSeq;
  ReloadTagIndex(Db, @Reloader.Reloaded);
end;

{ the database's saved files up to Seq are in its index now }
procedure DropJustSaved(const Db: string; UpTo: Integer);
var
  I: Integer;
begin
  for I := High(JustSaved) downto 0 do
    if (JustSaved[I].Db = Db) and (JustSaved[I].Seq <= UpTo) then Delete(JustSaved, I, 1);
end;

procedure TReloader.Reloaded(const FileName: string; Installed: Boolean);
var
  I: Integer;
  Again: Boolean;
begin
  if Application.Terminated then Exit;
  Again := False;
  for I := 0 to High(Reloads) do
    if Reloads[I].Db = FileName then
    begin
      Reloads[I].Running := False;
      // not installed: the source was forgotten (tagged anew) meanwhile,
      // and is read in full when next wanted
      DropJustSaved(FileName, Reloads[I].UpTo);
      Again := Reloads[I].Again;
    end;
  if Again then StartReload(FileName);
  // what shows tags is redone, from the new index
  if Assigned(PrevWritten) then PrevWritten(FileName);
end;

const
  // as taggen: line numbers, kind names, signatures and end lines
  Fields = ' --fields=+nKSe ';
  MaxFresh = 64;

function BufferOf(const FileName: string): TBuffer; forward;

{ the keys of a file's tag sources, so a later re-tag shows }
function SourcesKey(const FileName: string): string;
var
  S: string;
begin
  Result := '';
  for S in TagFilesAbove(FileName) do
    Result := Result + S + '#' + TagSourceKey(S) + '|';
end;

function BufferOf(const FileName: string): TBuffer;
begin
  Result := nil;
  if MainForm <> nil then Result := MainForm.Buffers.FindByFile(FileName);
end;

{ how its text stands now ('' : its tags are up to date) }
function ChangeKey(const FileName: string): string;
var
  B: TBuffer;
  I: Integer;
begin
  Result := '';
  B := BufferOf(FileName);
  if (B <> nil) and B.IsLarge then Exit;
  if (B <> nil) and B.Modified then
    Exit('b' + IntToStr(PtrInt(B)) + ':' + IntToStr(B.Master.ChangeStamp));
  I := Saved.IndexOf(FileName);
  if I < 0 then Exit;
  // re-tagged since it was saved: nothing to do
  if SourcesKey(FileName) <> SavedKeys[I] then
  begin
    Saved.Delete(I);
    SavedKeys.Delete(I);
    Exit;
  end;
  Result := 'f' + IntToStr(FileAgeUTF8(FileName)) + '/' + IntToStr(FileSizeUtf8(FileName));
end;

{ the names FileName has in its tags now: the nearest source that has it }
function OldNames(const FileName: string): TStringArray;
var
  S: string;
  Ix: ITagIndex;
  E: TTagEntries;
  I: Integer;
begin
  Result := nil;
  for S in TagFilesAbove(FileName) do
  begin
    if IsTagDb(S) then
      Result := DbFileTagNames(S, FileName)
    else
    begin
      Ix := LoadTagIndex(S);
      if (Ix <> nil) and Ix.HasFile(FileName) then
      begin
        E := Ix.EntriesOf(FileName);
        SetLength(Result, Length(E));
        for I := 0 to High(E) do Result[I] := E[I].Name;
      end;
    end;
    if Length(Result) > 0 then Exit;
  end;
end;

function CtagsIndex(const FileName, Text: string): ITagIndex; forward;

type
  TBlind = record
    FileName: string;
    Names: TStringArray;
  end;

var
  Blind: array of TBlind;   // per file: names tree-sitter cannot see there

{ FileName's blind spots: worked out once, from the text on disk (what its
  tags were made from) - before a save writes over it, or the first time
  its tags are wanted }
function BlindOf(const FileName: string): TStringArray;
var
  I: Integer;
  Text: string;
begin
  for I := 0 to High(Blind) do
    if Blind[I].FileName = FileName then Exit(Blind[I].Names);
  Result := nil;
  if FileExists(FileName) then
  try
    Text := ReadFileText(FileName);
    Result := BlindNames(FileName, Text, OldNames(FileName));
  except
    Result := nil;
  end;
  SetLength(Blind, Length(Blind) + 1);
  Blind[High(Blind)].FileName := FileName;
  Blind[High(Blind)].Names := Result;
end;

{ FileName's blind spots are worked out again (its tags were saved) }
procedure ForgetBlind(const FileName: string);
var
  I: Integer;
begin
  for I := High(Blind) downto 0 do
    if Blind[I].FileName = FileName then Delete(Blind, I, 1);
end;

function FileTagsNow(const FileName, Text: string; out Source, Missing: string): TTagEntries;
var
  Ix: ITagIndex;
begin
  Source := '';
  Missing := '';
  if HasTreeSitterTags(FileName) and
    TreeSitterTagsChecked(FileName, Text, BlindOf(FileName), Result, Missing) then
  begin
    Source := 'tree-sitter';
    Exit;
  end;
  Result := nil;
  if not CtagsFound then
  begin
    // no ctags: tree-sitter, by the language's outline query if need be
    if TreeSitterAnyTags(FileName, Text, Result) then Source := 'tree-sitter';
    Exit;
  end;
  Ix := CtagsIndex(FileName, Text);
  if Ix = nil then Exit;
  Source := 'ctags';
  Result := Ix.EntriesOf(FileName);
end;

{ the text of FileName now: the buffer's, else the file's }
function TextOf(const FileName: string): string;
var
  B: TBuffer;
begin
  B := BufferOf(FileName);
  if B <> nil then Result := B.Master.Lines.Text
  else Result := ReadFileText(FileName);
end;

{ FileName's tags now as an index: tree-sitter, else ctags; nil when
  neither can }
function MakeIndex(const FileName: string): ITagIndex;
var
  Tags: TTagEntries;
  Src, Missing: string;
begin
  Result := nil;
  try
    Tags := FileTagsNow(FileName, TextOf(FileName), Src, Missing);
    if Src = '' then Exit;
    Result := TagIndexOf(FileName, Tags);
  except
    Result := nil;
  end;
end;

{ ctags on Text (FileName's) now; nil when it cannot be done }
function CtagsIndex(const FileName, Text: string): ITagIndex;
var
  Dir, Base, Outp, Cmd: string;
begin
  Result := nil;
  try
    if WorkDir = '' then
      // in otb's working folder: ctags (a snap's, say) may have a /tmp of its own
      WorkDir := IncludeTrailingPathDelimiter(WorkTempDir(CtagsProgram)) +
        'fresh-' + IntToStr(GetProcessID);
    Dir := IncludeTrailingPathDelimiter(WorkDir) + IntToStr(NextSlot mod (MaxFresh * 2));
    Inc(NextSlot);
    DeleteDirectory(Dir, False);
    ForceDirectories(Dir);
    Base := ExtractFileName(FileName);
    WriteFileText(Dir + PathDelim + Base, Text);
    // the file's own name, so the tags name it and its language shows
    Cmd := CtagsCmd + Fields + '-f tags ' + ShellQuote(Base);
    {$IFDEF WINDOWS}
    if not RunCommandInDir(Dir, GetEnvironmentVariable('COMSPEC'), ['/c', Cmd], Outp,
      [poWaitOnExit, poNoConsole]) then Exit;
    {$ELSE}
    if not RunCommandInDir(Dir, '/bin/sh', ['-c', Cmd], Outp, [poWaitOnExit]) then Exit;
    {$ENDIF}
    if not FileExists(Dir + PathDelim + 'tags') then Exit;
    // the names in it are relative: to the file's real directory
    Result := ParseTagsFile(Dir + PathDelim + 'tags', ExtractFileDir(FileName));
  except
    Result := nil;
  end;
end;

{ the nearest tags in otb.db above FileName ('' none) }
function DbAbove(const FileName: string): string;
var
  S: string;
begin
  for S in TagFilesAbove(FileName) do
    if IsTagDb(S) then Exit(S);
  Result := '';
end;

{ a saved file's tags go into its tree's database at once; False when they
  cannot (no database, a large file, tags being made for the tree) }
function SaveTags(const FileName: string): Boolean;
var
  Db, Src, Missing, Err, Note, Tool: string;
  B: TBuffer;
  Tags: TTagEntries;
  T0: QWord;
  I: Integer;
begin
  Result := False;
  Db := DbAbove(FileName);
  if Db = '' then Exit;
  B := BufferOf(FileName);
  if (B <> nil) and B.IsLarge then Exit;
  T0 := GetTickCount64;
  try
    Tags := FileTagsNow(FileName, ReadFileText(FileName), Src, Missing);
  except
    Exit;
  end;
  if Src = '' then Exit;
  if Src = 'tree-sitter' then Tool := ToolTreeSitter else Tool := ToolCtags;
  if not SaveFileTags(Db, FileName, Tags, Tool, Err) then Exit;
  Result := True;
  ForgetBlind(FileName);
  // shown from here at once; the database is read again on a thread (a
  // second or so for a big tree), the index in use serving until then
  Inc(SaveSeq);
  for I := High(JustSaved) downto 0 do
    if JustSaved[I].FileName = FileName then Delete(JustSaved, I, 1);
  SetLength(JustSaved, Length(JustSaved) + 1);
  JustSaved[High(JustSaved)].FileName := FileName;
  JustSaved[High(JustSaved)].Db := Db;
  JustSaved[High(JustSaved)].Index := TagIndexOf(FileName, Tags);
  JustSaved[High(JustSaved)].Seq := SaveSeq;
  StartReload(Db);
  if Missing <> '' then Note := Format(' (tree-sitter lacked %s)', [Missing]) else Note := '';
  if MessagePane <> nil then
    MessagePane.Add(mtMessages, Format('Tags of %s saved: %d from %s%s in %d ms',
      [ExtractFileName(FileName), Length(Tags), Src, Note, GetTickCount64 - T0]));
end;

procedure FileSaving(const FileName: string);
begin
  // the file still has the text its tags were made from
  if HasTreeSitterTags(FileName) and (DbAbove(FileName) <> '') then BlindOf(FileName);
end;

{ the tree was tagged anew by ctags: blind spots are worked out again }
procedure TagsWritten(const Source: string);
var
  I: Integer;
begin
  Blind := nil;
  // the new tags have every saved file as it is now
  for I := High(JustSaved) downto 0 do
    if JustSaved[I].Db = Source then Delete(JustSaved, I, 1);
  if Assigned(PrevWritten) then PrevWritten(Source);
end;

procedure FileSaved(const FileName: string);
var
  I: Integer;
begin
  // written to the database: up to date, nothing for the tag jobs to do
  if SaveTags(FileName) then
  begin
    I := Saved.IndexOf(FileName);
    if I >= 0 then
    begin
      Saved.Delete(I);
      SavedKeys.Delete(I);
    end;
    Exit;
  end;
  if Assigned(PrevSaved) then PrevSaved(FileName);
  I := Saved.IndexOf(FileName);
  if I < 0 then
  begin
    Saved.Add(FileName);
    SavedKeys.Add(SourcesKey(FileName));
  end
  // saved again: its tags are as old as they were
end;

function FreshFor(const FileName, Key: string): ITagIndex;
var
  I: Integer;
begin
  for I := 0 to High(Fresh) do
    if Fresh[I].FileName = FileName then
    begin
      if Fresh[I].Key = Key then Exit(Fresh[I].Index);
      Delete(Fresh, I, 1);
      Break;
    end;
  Result := MakeIndex(FileName);
  if Length(Fresh) >= MaxFresh then Delete(Fresh, 0, 1);
  SetLength(Fresh, Length(Fresh) + 1);
  Fresh[High(Fresh)].FileName := FileName;
  Fresh[High(Fresh)].Key := Key;
  Fresh[High(Fresh)].Index := Result;
end;

{ FileName is in the tree of one of Sources }
function UnderSources(const FileName: string; const Sources: TStringArray): Boolean;
var
  S, D: string;
begin
  for S in Sources do
  begin
    D := IncludeTrailingPathDelimiter(TagSourceDir(S));
    if SameFileName(Copy(FileName, 1, Length(D)), D) then Exit(True);
  end;
  Result := False;
end;

function FreshIndexes(const Sources: TStringArray): TTagIndexes;
var
  Files: TStringList;
  I: Integer;
  K: string;
  Ix: ITagIndex;
begin
  Result := nil;
  // the editor's state is read here: only from the main thread
  if (GetCurrentThreadId <> MainThreadID) or (MainForm = nil) then Exit;
  Files := TStringList.Create;
  try
    for I := 0 to MainForm.Buffers.Count - 1 do
      if MainForm.Buffers[I].FileName <> '' then Files.Add(MainForm.Buffers[I].FileName);
    for I := 0 to Saved.Count - 1 do
      if Files.IndexOf(Saved[I]) < 0 then Files.Add(Saved[I]);
    for I := 0 to Files.Count - 1 do
    begin
      if not UnderSources(Files[I], Sources) then Continue;
      K := ChangeKey(Files[I]);
      if K = '' then Continue;
      Ix := FreshFor(Files[I], K);
      if Ix = nil then Continue;
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Ix;
      Files.Objects[I] := TObject(1);   // has fresh tags
    end;
    // saved, its tags not yet in the index in use (and not edited since)
    for I := 0 to High(JustSaved) do
    begin
      K := JustSaved[I].FileName;
      if not UnderSources(K, Sources) then Continue;
      if (Files.IndexOf(K) >= 0) and (Files.Objects[Files.IndexOf(K)] <> nil) then Continue;
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := JustSaved[I].Index;
    end;
  finally
    Files.Free;
  end;
end;

initialization
  Reloader := TReloader.Create;
  Saved := TStringList.Create;
  SavedKeys := TStringList.Create;
  // after taggen's own (this unit uses it, so it is set up first)
  PrevSaved := OnFileSaved;
  OnFileSaved := @FileSaved;
  OnFileSaving := @FileSaving;
  PrevWritten := OnTagsWritten;
  OnTagsWritten := @TagsWritten;
  FreshTagIndexes := @FreshIndexes;

finalization
  FreshTagIndexes := nil;
  Fresh := nil;
  Saved.Free;
  SavedKeys.Free;
  JustSaved := nil;
  Reloader.Free;
  if WorkDir <> '' then DeleteDirectory(WorkDir, False);
end.
