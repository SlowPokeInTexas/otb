unit bookmarks;

{ Bookmarks: places named 0-9 or a-z (a capital letter names the same
  bookmark as its small one) to jump back to.

  A bookmark is a gutter mark (gutter.pas) showing its name, so it moves
  with the text as lines are inserted and deleted, and the gutter shows
  where it is. The mark's Col holds the column.

  The scope (option `bookmarks`, remembered in ConfigDir/bookmarkscope):
  - global: one set for the whole editor; a name lives in one buffer, and
    jumping to it switches to that buffer (group "bookmark:<name>").
  - local: every buffer has its own set; jumps stay in the current buffer
    (group "bookmark-local:<name>").
  Both sets are kept; switching the scope only changes which one the
  commands use and the gutter shows. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, buffers;

type
  TBookmarkScope = (bsGlobal, bsLocal);

  TBookmarkInfo = record
    Name: Char;
    Buffer: TBuffer;
    Line: Int64;      // 1-based, absolute
    Col: Integer;
  end;
  TBookmarkInfos = array of TBookmarkInfo;

const
  BookmarkNames = '0123456789abcdefghijklmnopqrstuvwxyz';
  BookmarkScopeNames: array[TBookmarkScope] of string = ('global', 'local');

{ the name a key or a string gives ('3', 'a', 'A', 'Shift+A'), or #0 }
function BookmarkName(const S: string): Char;
function BookmarkScope: TBookmarkScope;
procedure SetBookmarkScope(S: TBookmarkScope);
function ParseBookmarkScope(const S: string; out Scope: TBookmarkScope): Boolean;

{ the bookmark Name of the current scope; local: of the current buffer }
function FindBookmark(Name: Char; out Info: TBookmarkInfo): Boolean;
{ puts Name at Line, Col of B (in a local scope only B's set changes) }
procedure PlaceBookmark(Name: Char; B: TBuffer; Line: Int64; Col: Integer);
{ the current one at the cursor }
procedure SetBookmark(Name: Char);
function GotoBookmark(Name: Char): Boolean;
{ False when it was not set }
function ClearBookmark(Name: Char): Boolean;
{ every bookmark of the scope (local: the current buffer's) }
procedure ClearAllBookmarks;
{ the scope's bookmarks in name order }
function ListBookmarks: TBookmarkInfos;
{ "a   main.pas   line 10, column 3" }
function DescribeBookmark(const Info: TBookmarkInfo): string;

implementation

uses
  gutter, edcore, main, cmdbrief, cmdextra;

const
  GlobalGroup = 'bookmark:';
  LocalGroup = 'bookmark-local:';

var
  FScope: TBookmarkScope = bsGlobal;
  FScopeLoaded: Boolean = False;

function ScopeFile: string;
begin
  Result := ConfigDir + 'bookmarkscope';
end;

function Group(Name: Char): string;
begin
  if BookmarkScope = bsLocal then Result := LocalGroup + Name
  else Result := GlobalGroup + Name;
end;

procedure ApplyHidden;
begin
  // the other scope's marks stay, unseen
  if FScope = bsLocal then HiddenMarkPrefix := GlobalGroup
  else HiddenMarkPrefix := LocalGroup;
end;

function BookmarkName(const S: string): Char;
var
  T: string;
begin
  Result := #0;
  T := S;
  if Copy(T, 1, 6) = 'Shift+' then Delete(T, 1, 6);
  if Length(T) <> 1 then Exit;
  Result := LowerCase(T[1]);
  if Pos(Result, BookmarkNames) = 0 then Result := #0;
end;

function ParseBookmarkScope(const S: string; out Scope: TBookmarkScope): Boolean;
var
  K: TBookmarkScope;
begin
  for K := Low(K) to High(K) do
    if SameText(Trim(S), BookmarkScopeNames[K]) then
    begin
      Scope := K;
      Exit(True);
    end;
  Result := False;
end;

function BookmarkScope: TBookmarkScope;
begin
  if not FScopeLoaded then
  begin
    FScopeLoaded := True;
    if not FileExists(ScopeFile) or
      not ParseBookmarkScope(ReadFileText(ScopeFile), FScope) then
      FScope := bsGlobal;
    ApplyHidden;
  end;
  Result := FScope;
end;

procedure SetBookmarkScope(S: TBookmarkScope);
begin
  FScopeLoaded := True;
  FScope := S;
  ApplyHidden;
  try
    WriteFileText(ScopeFile, BookmarkScopeNames[S]);
  except
    // remembering it is a convenience
  end;
  MainForm.RefreshGutters;   // the gutter column may come or go
end;

function MarkInfo(Name: Char; B: TBuffer; const M: TGutterMark): TBookmarkInfo;
begin
  Result.Name := Name;
  Result.Buffer := B;
  Result.Line := M.Line + 1;
  Result.Col := M.Col;
end;

function FindIn(B: TBuffer; const G: string; out M: TGutterMark): Boolean;
var
  I: Integer;
begin
  for I := 0 to B.Marks.Count - 1 do
    if B.Marks[I].Group = G then
    begin
      M := B.Marks[I];
      Exit(True);
    end;
  Result := False;
end;

function FindBookmark(Name: Char; out Info: TBookmarkInfo): Boolean;
var
  I: Integer;
  M: TGutterMark;
  B: TBuffer;
begin
  Result := False;
  if BookmarkScope = bsLocal then
  begin
    B := CurBuffer;
    if (B <> nil) and FindIn(B, Group(Name), M) then
    begin
      Info := MarkInfo(Name, B, M);
      Result := True;
    end;
    Exit;
  end;
  for I := 0 to MainForm.Buffers.Count - 1 do
  begin
    B := MainForm.Buffers[I];
    if FindIn(B, Group(Name), M) then
    begin
      Info := MarkInfo(Name, B, M);
      Exit(True);
    end;
  end;
end;

procedure PlaceBookmark(Name: Char; B: TBuffer; Line: Int64; Col: Integer);
var
  I: Integer;
  M: TGutterMark;
begin
  // a global name lives in one buffer
  if BookmarkScope = bsGlobal then
    for I := 0 to MainForm.Buffers.Count - 1 do
      MainForm.Buffers[I].Marks.Remove(-1, Group(Name))
  else
    B.Marks.Remove(-1, Group(Name));
  M := NewGutterMark(Line - 1, Name);
  M.Col := Col;
  M.Group := Group(Name);
  M.Hint := 'Bookmark ' + Name;
  B.Marks.SetMark(M);
  MainForm.RefreshGutters;   // the first mark brings up the gutter column
end;

procedure SetBookmark(Name: Char);
begin
  PlaceBookmark(Name, CurBuffer, CurLine, CurCol);
end;

function GotoBookmarkJump(Name: Char): Boolean;
var
  Info: TBookmarkInfo;
begin
  Result := False;
  if not FindBookmark(Name, Info) then
  begin
    if BookmarkScope = bsLocal then
      Err('Bookmark ' + Name + ' is not set in this file.')
    else
      Err('Bookmark ' + Name + ' is not set.');
    Exit;
  end;
  if Info.Buffer <> CurBuffer then MainForm.ShowBufferInActive(Info.Buffer);
  MoveTo(Info.Line, Info.Col);
  Msg('');
  Result := True;
end;

{ a jump: centred when it lands off screen (edcore.BeginJump) }
function GotoBookmark(Name: Char): Boolean;
begin
  BeginJump;
  try
    Result := GotoBookmarkJump(Name);
  finally
    EndJump;
  end;
end;

function ClearBookmark(Name: Char): Boolean;
var
  Info: TBookmarkInfo;
begin
  Result := FindBookmark(Name, Info);
  if not Result then Exit;
  Info.Buffer.Marks.Remove(-1, Group(Name));
  MainForm.RefreshGutters;
end;

procedure ClearAllBookmarks;
var
  I: Integer;
  C: Char;
begin
  for C in BookmarkNames do
    if BookmarkScope = bsLocal then
    begin
      if CurBuffer <> nil then CurBuffer.Marks.Remove(-1, Group(C));
    end
    else
      for I := 0 to MainForm.Buffers.Count - 1 do
        MainForm.Buffers[I].Marks.Remove(-1, Group(C));
  MainForm.RefreshGutters;
end;

function ListBookmarks: TBookmarkInfos;
var
  C: Char;
  Info: TBookmarkInfo;
  N: Integer;
begin
  Result := nil;
  N := 0;
  for C in BookmarkNames do
    if FindBookmark(C, Info) then
    begin
      SetLength(Result, N + 1);
      Result[N] := Info;
      Inc(N);
    end;
end;

function DescribeBookmark(const Info: TBookmarkInfo): string;
begin
  Result := Format('%s   %s   line %d, column %d',
    [Info.Name, Info.Buffer.DisplayName, Info.Line, Info.Col]);
end;

end.
