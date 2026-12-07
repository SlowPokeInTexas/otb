unit filewatch;

{ Notices when an open file is changed outside the editor and reloads it.

  A timer compares every open file's size, time and identity with what they
  were when it was last read or written here. A change is picked up once it
  has settled (the file is the same at two looks in a row), or after a while
  for a file that never settles, such as a log.

  The reload edits only the lines that differ (linediff), as one undoable
  step, so every window's cursor stays with its text and bookmarks and folds
  stay put. A buffer with unsaved changes is never reloaded: it gets a
  warning, once per change. A large file is opened again from disk instead,
  which clears its undo history. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, Math, Types, Forms, ExtCtrls, LCLIntf, buffers, linediff;

var
  AutoReload: Boolean = True;   // the auto_reload option

procedure InitFileWatch;
procedure DoneFileWatch;
{ looks at every open file now; returns how many were reloaded }
function CheckFiles: Integer;
{ reloads B from disk, keeping cursors; False: the text was the same }
function ReloadFromDisk(B: TBuffer): Boolean;

implementation

uses
  main, editorframe, edcore, winlayout, commands;

const
  Interval = 1000;
  SmallPatience = 3;    // looks at a file that keeps changing before it is
  LargePatience = 30;   // reloaded anyway

type
  TWatcher = class
    Timer: TTimer;
    procedure Tick(Sender: TObject);
  end;

  TViewPos = record
    F: TEditorFrame;
    X, TopOff, Left: Integer;
    Y, Top, AnchorY: Int64;
    Seen: Boolean;
  end;

var
  Watcher: TWatcher = nil;

function ReloadFromDisk(B: TBuffer): Boolean;
var
  Pos: array of TViewPos;
  I, N: Integer;
  F: TEditorFrame;
  H: TLineHunks;
  L: Int64;

  function Locate(Y: Int64): Int64;
  begin
    if B.IsLarge then Result := Y else Result := MapLine(H, Y);
  end;

begin
  Pos := nil;
  SetLength(Pos, MainForm.Frames.Count);
  N := 0;
  for I := 0 to MainForm.Frames.Count - 1 do
  begin
    F := TEditorFrame(MainForm.Frames[I]);
    if F.Buffer <> B then Continue;
    Pos[N].F := F;
    Pos[N].X := F.Editor.CaretX;
    Pos[N].Y := B.WinToAbs(F.Editor.CaretY);
    Pos[N].Top := B.WinToAbs(F.Editor.TopLine);
    Pos[N].TopOff := F.Editor.CaretY - F.Editor.TopLine;
    Pos[N].Left := F.Editor.LeftChar;
    Pos[N].Seen := (F.Editor.CaretY >= F.Editor.TopLine) and
      (F.Editor.ScreenXYToPixels(F.Editor.TextXYToScreenXY(F.Editor.CaretXY)).Y <
       F.Editor.ClientHeight);
    Pos[N].AnchorY := -1;
    if F.MarkMode <> mmNone then Pos[N].AnchorY := B.WinToAbs(F.Anchor.Y);
    Inc(N);
  end;
  H := nil;
  if B.IsLarge then
  begin
    L := B.Caret.Y;
    if N > 0 then L := Pos[0].Y;
    if (MainForm.FocusFrame <> nil) and (MainForm.FocusFrame.Buffer = B) then
      L := B.WinToAbs(MainForm.FocusFrame.Editor.CaretY);
    B.ReloadLarge(L);
    Result := True;
  end
  else
    Result := B.ReloadText(H);
  if not Result then Exit;
  B.Caret := Point(B.Caret.X, EnsureRange(Locate(B.Caret.Y), 1, Max(1, B.TotalLines)));
  B.TopLine := EnsureRange(Locate(B.TopLine), 1, Max(1, B.TotalLines));
  for I := 0 to N - 1 do
  begin
    F := Pos[I].F;
    L := EnsureRange(B.AbsToWin(Locate(Pos[I].Y)), 1, Max(1, F.Editor.Lines.Count));
    F.Editor.CaretXY := Point(Pos[I].X, L);
    if Pos[I].Seen then
      F.Editor.TopLine := Max(1, L - Pos[I].TopOff)
    else
      F.Editor.TopLine := EnsureRange(B.AbsToWin(Locate(Pos[I].Top)), 1,
        Max(1, F.Editor.Lines.Count));
    F.Editor.LeftChar := Pos[I].Left;
    if Pos[I].AnchorY > 0 then
      F.SetAnchorLine(EnsureRange(B.AbsToWin(Locate(Pos[I].AnchorY)), 1,
        Max(1, F.Editor.Lines.Count)));
    F.UpdateTitle;
  end;
end;

{ one look at B; True when it was reloaded }
function CheckBuffer(B: TBuffer; Now: Boolean): Boolean;
var
  S: TFileStamp;
  Patience: Integer;
begin
  Result := False;
  if B.FileName = '' then Exit;
  S := GetFileStamp(B.FileName);
  if SameStamp(S, B.DiskStamp) then
  begin
    B.WatchCount := 0;
    Exit;
  end;
  // already told the user about this very state
  if B.WatchTold and SameStamp(S, B.ToldStamp) then
  begin
    // undone back to the saved text: the redo history is still the user's
    // work, so it is not reloaded over
    if not S.Exists or B.Modified or B.Master.CanRedo then Exit;
  end;
  if not Now then
  begin
    if B.IsLarge then Patience := LargePatience else Patience := SmallPatience;
    Inc(B.WatchCount);
    if not ((B.WatchCount > 1) and SameStamp(S, B.SeenStamp)) and
      (B.WatchCount < Patience) then
    begin
      B.SeenStamp := S;
      Exit;
    end;
  end;
  B.WatchCount := 0;
  B.WatchTold := True;
  B.ToldStamp := S;
  if not S.Exists then
  begin
    MainForm.ShowMsg(ExtractFileName(B.FileName) + ' no longer exists on disk.', True);
    Exit;
  end;
  if B.Modified then
  begin
    // the same text saved by someone else is no conflict
    if not B.IsLarge and B.MatchesDisk then
    begin
      B.DiskStamp := S;
      B.WatchTold := False;
      B.Modified := False;
      UpdateAllTitles;
      Exit;
    end;
    MainForm.ShowMsg(ExtractFileName(B.FileName) +
      ' changed on disk; not reloaded because it has unsaved changes here.', True);
    Exit;
  end;
  try
    Result := ReloadFromDisk(B);
    B.WatchTold := False;
    if Result then
      MainForm.ShowMsg('Reloaded ' + ExtractFileName(B.FileName) +
        ' (changed outside the editor).');
  except
    on E: Exception do
      MainForm.ShowMsg(ExtractFileName(B.FileName) +
        ' changed on disk but could not be reloaded: ' + E.Message, True);
  end;
end;

function CheckAll(Now: Boolean): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to MainForm.Buffers.Count - 1 do
    if CheckBuffer(MainForm.Buffers[I], Now) then Inc(Result);
  if Result > 0 then MainForm.UpdateStatus;
end;

function CheckFiles: Integer;
begin
  Result := CheckAll(True);
end;

procedure TWatcher.Tick(Sender: TObject);
begin
  if not AutoReload or not MainForm.Idle or (Application.ModalLevel > 0) or
    (GetCapture <> 0) then Exit;
  MainForm.BeginBusy;
  try
    CheckAll(False);
  finally
    MainForm.EndBusy;
  end;
end;

procedure InitFileWatch;
begin
  if Watcher <> nil then Exit;
  Watcher := TWatcher.Create;
  Watcher.Timer := TTimer.Create(nil);
  Watcher.Timer.Interval := Interval;
  Watcher.Timer.OnTimer := @Watcher.Tick;
  Watcher.Timer.Enabled := True;
end;

procedure DoneFileWatch;
begin
  if Watcher = nil then Exit;
  Watcher.Timer.Free;
  FreeAndNil(Watcher);
end;

procedure CmdCheckFiles;
var
  N: Integer;
begin
  N := CheckFiles;
  if N = 0 then MainForm.ShowMsg('No files to reload.')
  else if N > 1 then MainForm.ShowMsg(Format('%d files reloaded.', [N]));
end;

procedure CmdToggleAutoReload;
begin
  AutoReload := not AutoReload;
  if AutoReload then MainForm.ShowMsg('Files changed outside the editor are reloaded.')
  else MainForm.ShowMsg('Files changed outside the editor are not reloaded.');
end;

initialization
  RegisterCommand('check_files', @CmdCheckFiles,
    'Reload the open files that changed outside the editor, now.');
  RegisterCommand('toggle_auto_reload', @CmdToggleAutoReload,
    'Turn reloading of files changed outside the editor on or off.');
end.
