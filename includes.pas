unit includes;

{ A project's include directories for C and C++, given to the language
  server (clangd: as -I flags in its fallbackFlags, which it uses for a file
  no compile_commands.json or compile_flags.txt covers).

  They are kept in <project>/.otb/includes, one directory a line, relative
  to the project when inside it ('.' is the project itself), else absolute;
  forward slashes. A line starting with '-' is a directory taken off the
  list: kept, so that scanning again does not bring it back. '#' starts a
  comment line.

  With no such file the list is every directory under the project that
  holds a header (*.h, *.hh, *.hpp, *.hxx), hidden directories (.git, .otb
  and the like) left out; it is saved then, so later starts read it rather
  than walk the tree again. include_dirs (Project > C/C++ Include
  Directories) edits it. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils;

type
  TIncludeDir = record
    Dir: string;      // as stored: relative to the project, or absolute
    Used: Boolean;    // False: taken off ('-' in the file)
  end;
  TIncludeDirs = array of TIncludeDir;

{ the file the project's list is kept in ('' : the project has no place for
  it, e.g. it cannot be written) }
function IncludesFile(const Root: string): string;
{ the stored list; False when there is none yet }
function LoadIncludes(const Root: string; out Dirs: TIncludeDirs): Boolean;
procedure SaveIncludes(const Root: string; const Dirs: TIncludeDirs);
{ the directories under Root that hold headers, relative (sorted) }
procedure ScanHeaderDirs(const Root: string; List: TStrings);
{ adds the directories of List (relative, as ScanHeaderDirs gives them) that
  Dirs has in neither form; returns how many }
function MergeScanned(var Dirs: TIncludeDirs; List: TStrings): Integer;
{ the stored form of directory D (absolute) for the project Root }
function StoredForm(const Root, D: string): string;
{ the absolute directory of a stored entry }
function AbsoluteDir(const Root, Stored: string): string;
{ the directories to use, absolute: the stored ones in use, or (nothing
  stored yet) a scan, which is then saved }
function ProjectIncludeDirs(const Root: string): TStringArray;

implementation

uses
  StrUtils, LazFileUtils, context;

const
  HeaderExts: array[0..3] of string = ('.h', '.hh', '.hpp', '.hxx');
  FileHeader =
    '# otb: include directories for C and C++ (Project > C/C++ Include Directories).'#10 +
    '# One a line, relative to the project or absolute; "-dir" is one taken off'#10 +
    '# (kept so that scanning again leaves it off).';

function Slashes(const S: string): string;
begin
  Result := StringReplace(S, '\', '/', [rfReplaceAll]);
end;

function IncludesFile(const Root: string): string;
begin
  Result := ContextFolder(Root, False);
  if Result <> '' then Result := IncludeTrailingPathDelimiter(Result) + 'includes';
end;

function StoredForm(const Root, D: string): string;
var
  R, A: string;
begin
  R := IncludeTrailingPathDelimiter(ExpandFileName(Root));
  A := ExcludeTrailingPathDelimiter(ExpandFileName(D));
  if SameFileName(IncludeTrailingPathDelimiter(A), R) then Exit('.');
  if SameFileName(Copy(A, 1, Length(R)), R) then
    Result := Slashes(Copy(A, Length(R) + 1, MaxInt))
  else
    Result := Slashes(A);
end;

function AbsoluteDir(const Root, Stored: string): string;
var
  S: string;
begin
  S := SetDirSeparators(Stored);
  if (S = '.') or (S = '') then Exit(ExcludeTrailingPathDelimiter(ExpandFileName(Root)));
  if FilenameIsAbsolute(S) then Result := S
  else Result := IncludeTrailingPathDelimiter(ExpandFileName(Root)) + S;
  Result := ExcludeTrailingPathDelimiter(ExpandFileName(Result));
end;

function LoadIncludes(const Root: string; out Dirs: TIncludeDirs): Boolean;
var
  FN, S: string;
  L: TStringList;
  I, N: Integer;
begin
  Dirs := nil;
  FN := IncludesFile(Root);
  Result := (FN <> '') and FileExists(FN);
  if not Result then Exit;
  L := TStringList.Create;
  try
    L.LoadFromFile(FN);
    SetLength(Dirs, L.Count);
    N := 0;
    for I := 0 to L.Count - 1 do
    begin
      S := Trim(L[I]);
      if (S = '') or (S[1] = '#') then Continue;
      Dirs[N].Used := S[1] <> '-';
      if not Dirs[N].Used then S := Trim(Copy(S, 2, MaxInt));
      if S = '' then Continue;
      Dirs[N].Dir := Slashes(S);
      Inc(N);
    end;
    SetLength(Dirs, N);
  finally
    L.Free;
  end;
end;

procedure SaveIncludes(const Root: string; const Dirs: TIncludeDirs);
var
  FN: string;
  L: TStringList;
  I: Integer;
begin
  if ContextFolder(Root, True) = '' then
    raise Exception.CreateFmt('Cannot keep the include directories of %s (no .otb folder).', [Root]);
  FN := IncludesFile(Root);
  L := TStringList.Create;
  try
    L.LineBreak := #10;
    L.Text := FileHeader;
    for I := 0 to High(Dirs) do
      if Dirs[I].Used then L.Add(Dirs[I].Dir) else L.Add('-' + Dirs[I].Dir);
    L.SaveToFile(FN);
  finally
    L.Free;
  end;
end;

function IsHeader(const Name: string): Boolean;
var
  E, X: string;
begin
  E := LowerCase(ExtractFileExt(Name));
  for X in HeaderExts do
    if E = X then Exit(True);
  Result := False;
end;

procedure ScanHeaderDirs(const Root: string; List: TStrings);
var
  Base: string;

  procedure Walk(const Dir, Rel: string);
  var
    SR: TSearchRec;
    Found: Boolean;
    Subs: TStringList;
    I: Integer;
  begin
    Found := False;
    Subs := TStringList.Create;
    try
      if FindFirst(Dir + '*', faAnyFile, SR) = 0 then
      try
        repeat
          if (SR.Name = '') or (SR.Name[1] = '.') then Continue;   // ., .., hidden
          if (SR.Attr and faDirectory) <> 0 then
          begin
            // not through links: they can loop
            if (SR.Attr and faSymLink) = 0 then Subs.Add(SR.Name);
          end
          else if not Found and IsHeader(SR.Name) then
            Found := True;
        until FindNext(SR) <> 0;
      finally
        FindClose(SR);
      end;
      if Found then
        if Rel = '' then List.Add('.') else List.Add(Rel);
      for I := 0 to Subs.Count - 1 do
        if Rel = '' then Walk(Dir + Subs[I] + PathDelim, Subs[I])
        else Walk(Dir + Subs[I] + PathDelim, Rel + '/' + Subs[I]);
    finally
      Subs.Free;
    end;
  end;

begin
  List.Clear;
  Base := IncludeTrailingPathDelimiter(ExpandFileName(Root));
  Walk(Base, '');
  if List is TStringList then TStringList(List).Sort;
end;

function MergeScanned(var Dirs: TIncludeDirs; List: TStrings): Integer;
var
  Have: TStringList;
  I, N: Integer;
begin
  Result := 0;
  Have := TStringList.Create;
  try
    Have.Sorted := True;
    Have.CaseSensitive := {$IFDEF WINDOWS}False{$ELSE}True{$ENDIF};
    for I := 0 to High(Dirs) do Have.Add(Dirs[I].Dir);
    for I := 0 to List.Count - 1 do
      if Have.IndexOf(List[I]) < 0 then
      begin
        N := Length(Dirs);
        SetLength(Dirs, N + 1);
        Dirs[N].Dir := List[I];
        Dirs[N].Used := True;
        Have.Add(List[I]);
        Inc(Result);
      end;
  finally
    Have.Free;
  end;
end;

function ProjectIncludeDirs(const Root: string): TStringArray;
var
  Dirs: TIncludeDirs;
  L: TStringList;
  I, N: Integer;
begin
  Result := nil;
  if (Root = '') or not DirectoryExists(Root) then Exit;
  if not LoadIncludes(Root, Dirs) then
  begin
    L := TStringList.Create;
    try
      ScanHeaderDirs(Root, L);
      MergeScanned(Dirs, L);
    finally
      L.Free;
    end;
    // (--no-context: nothing written; scanned again next time)
    if ContextEnabled then
    try
      SaveIncludes(Root, Dirs);
    except
      // not writable: used this time, scanned again next time
    end;
  end;
  SetLength(Result, Length(Dirs));
  N := 0;
  for I := 0 to High(Dirs) do
    if Dirs[I].Used then
    begin
      Result[N] := AbsoluteDir(Root, Dirs[I].Dir);
      Inc(N);
    end;
  SetLength(Result, N);
end;

end.
