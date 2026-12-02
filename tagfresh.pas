unit tagfresh;

{ Tags that keep up with editing. The tags in the database (or a tags file)
  are as the files were when they were made; a file changed since then has
  its tags made again from its text now, and lookups use those instead of
  the old ones (tagindex.FreshTagIndexes).

  A file counts as changed when it is open with unsaved changes, or was
  saved since its tags were made: saved while its tag sources had the stamp
  they still have (automatic tag updates change the stamp once they have
  caught up). Its new tags come from ctags on a copy of its text, made when
  a lookup first wants them and kept until the text changes again. Large
  files (shown a window at a time) are left as they are. }

{$mode objfpc}{$H+}

interface

implementation

uses
  Classes, SysUtils, Process, LazFileUtils, FileUtil, tagindex, taggen,
  edcore, main, buffers;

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

const
  // as taggen: line numbers, kind names, signatures and end lines
  Fields = ' --fields=+nKSe ';
  MaxFresh = 64;

{ the keys of a file's tag sources, so a later re-tag shows }
function SourcesKey(const FileName: string): string;
var
  S: string;
begin
  Result := '';
  for S in TagFilesAbove(FileName) do
    Result := Result + S + '#' + TagSourceKey(S) + '|';
end;

procedure FileSaved(const FileName: string);
var
  I: Integer;
begin
  if Assigned(PrevSaved) then PrevSaved(FileName);
  I := Saved.IndexOf(FileName);
  if I < 0 then
  begin
    Saved.Add(FileName);
    SavedKeys.Add(SourcesKey(FileName));
  end
  // saved again: its tags are as old as they were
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

{ ctags on the text of FileName now; nil when it cannot be done }
function MakeIndex(const FileName: string): ITagIndex;
var
  B: TBuffer;
  Dir, Base, Text, Outp, Cmd: string;
begin
  Result := nil;
  try
    if WorkDir = '' then
      WorkDir := IncludeTrailingPathDelimiter(GetTempDir(False)) +
        'otb-fresh-' + IntToStr(GetProcessID);
    Dir := IncludeTrailingPathDelimiter(WorkDir) + IntToStr(NextSlot mod (MaxFresh * 2));
    Inc(NextSlot);
    DeleteDirectory(Dir, False);
    ForceDirectories(Dir);
    Base := ExtractFileName(FileName);
    B := BufferOf(FileName);
    if B <> nil then Text := B.Master.Lines.Text
    else Text := ReadFileText(FileName);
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
    end;
  finally
    Files.Free;
  end;
end;

initialization
  Saved := TStringList.Create;
  SavedKeys := TStringList.Create;
  // after taggen's own (this unit uses it, so it is set up first)
  PrevSaved := OnFileSaved;
  OnFileSaved := @FileSaved;
  FreshTagIndexes := @FreshIndexes;

finalization
  FreshTagIndexes := nil;
  Fresh := nil;
  Saved.Free;
  SavedKeys.Free;
  if WorkDir <> '' then DeleteDirectory(WorkDir, False);
end.
