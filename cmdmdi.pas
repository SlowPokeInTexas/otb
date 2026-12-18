unit cmdmdi;

{ Window mode commands. In the Brief mode (the default) the window area is
  tiled. In the 'mdi' mode (Multi-Edit style) it holds overlapping child
  windows, and each child is itself tiled:

  - the first split of a child maximizes it, asks for a file (Cancel: the
    same file) and puts the new tile to the right;
  - later splits ask for the side with a four-arrow picker first;
  - new_window / edit_file open a new child window;
  - a file closes with its last view: closing a tile or window that is the
    last one showing a buffer closes that buffer (asking to save first). }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, commands, edcore, editorframe, buffers, winlayout, mdiwin,
  cmdbrief;

{ create_window in the MDI mode }
procedure MdiCreateWindow;
{ close_window / hide_window in the MDI mode: the tile, or the window when it
  is the only tile; files left without a view close }
procedure MdiCloseView;
{ delete_window in the MDI mode }
procedure MdiDeleteWindow(D: TDirection);
procedure SaveWindowMode(AMdi: Boolean);
{ asks for a side with the four-arrow picker (centred on the active window);
  recorded in macros like a prompt answer }
function AskDirection(const ATitle: string; out D: TDirection): Boolean;
{ commands that only mean something with MDI windows (grayed in Brief mode) }
function MdiOnlyCommand(const Cmd: string): Boolean;

implementation

uses
  main, cmdextra;

function MdiOnlyCommand(const Cmd: string): Boolean;
begin
  case Cmd of
    'new_window', 'next_mdi_window', 'prev_mdi_window', 'window_list',
    'maximize_window', 'minimize_window', 'restore_window', 'cascade',
    'tile_vertical', 'tile_horizontal', 'arrange_icons', 'minimize_all':
      Result := True;
  else
    Result := False;
  end;
end;

function NeedMdi: Boolean;
begin
  Result := MainForm.Mdi;
  if not Result then
    Msg('Not applicable to Brief''s tiled windows (File > Settings > Window Mode switches to MDI).');
end;

procedure SaveWindowMode(AMdi: Boolean);
begin
  if AMdi then
    WriteFileText(ConfigDir + 'windowmode', 'mdi')
  else
    WriteFileText(ConfigDir + 'windowmode', 'brief');
end;

function AskDirection(const ATitle: string; out D: TDirection): Boolean;
var
  S: string;
begin
  if MainForm.PlayEntry('P', S) then
  begin
    Result := S <> '';
    if Result then D := StrToDirection(S);
    Exit;
  end;
  Result := PickDirection(ATitle, MainForm.ActiveFrame, D);
  if Result then
    MainForm.RecordEntry('P:' + DirectionToStr(D))
  else
    MainForm.RecordEntry('P:');
end;

{ the side for a split }
function AskSplitSide(out D: TDirection): Boolean;
begin
  Result := AskDirection('Split Window', D);
end;

{ asks for a file to show; False (B = nil) when the dialog is cancelled }
function AskFile(const ATitle: string; out B: TBuffer; ShowBuffers: Boolean = False): Boolean;
var
  Name: string;
begin
  B := nil;
  Result := MainForm.FileDialog(False, False, ATitle, '', Name, ShowBuffers);
  if Result then
    B := MainForm.OpenBuffer(Name);
end;

{ The buffers that only the views in Closing show. Asks to save each
  modified one; False (nothing changes) when one is cancelled. }
function ConfirmOrphans(Closing, Orphans: TList): Boolean;
var
  I, J: Integer;
  B: TBuffer;
  Shown: Boolean;
  A: Char;
begin
  Result := True;
  for I := 0 to Closing.Count - 1 do
  begin
    B := TEditorFrame(Closing[I]).Buffer;
    if (B = nil) or (Orphans.IndexOf(B) >= 0) then Continue;
    Shown := False;
    for J := 0 to MainForm.Frames.Count - 1 do
      if (Closing.IndexOf(MainForm.Frames[J]) < 0) and
         (TEditorFrame(MainForm.Frames[J]).Buffer = B) then
        Shown := True;
    if not Shown then Orphans.Add(B);
  end;
  for I := 0 to Orphans.Count - 1 do
  begin
    B := TBuffer(Orphans[I]);
    if not B.Modified then Continue;
    A := AskChoice(B.DisplayName + ' has not been saved. Save [ynw]? ', 'ynw',
      'Close', ExtractFileName(B.DisplayName) + ' has not been saved.',
      ['w=&Save and Close', 'y=Close &Without Saving']);
    if A = 'w' then
    begin
      if not SaveBuffer(B) then Exit(False);
    end
    else if A <> 'y' then
    begin
      Msg('');
      Exit(False);
    end;
  end;
end;

{ closes the buffers ConfirmOrphans found, once their views are gone }
procedure CloseOrphans(Orphans: TList);
var
  I, J: Integer;
  B: TBuffer;
  Shown: Boolean;
begin
  for I := 0 to Orphans.Count - 1 do
  begin
    B := TBuffer(Orphans[I]);
    if MainForm.Buffers.IndexOf(B) < 0 then Continue;
    Shown := False;
    for J := 0 to MainForm.Frames.Count - 1 do
      if TEditorFrame(MainForm.Frames[J]).Buffer = B then Shown := True;
    if not Shown then MainForm.CloseBuffer(B);
  end;
end;

function ChildCount: Integer;
var
  L: TList;
begin
  L := TList.Create;
  try
    MainForm.ListChildren(L);
    Result := L.Count;
  finally
    L.Free;
  end;
end;

{ closes child C (all its tiles) and the files only it shows }
procedure CloseChildAndFiles(C: TMdiChild);
var
  Closing, Orphans: TList;
begin
  if ChildCount < 2 then
  begin
    Err('Can''t close the last window.');
    Exit;
  end;
  Closing := TList.Create;
  Orphans := TList.Create;
  try
    ChildFrames(C, Closing);
    if not ConfirmOrphans(Closing, Orphans) then Exit;
    MainForm.CloseChild(C);
    CloseOrphans(Orphans);
  finally
    Orphans.Free;
    Closing.Free;
  end;
end;

procedure MdiCloseView;
var
  Closing, Orphans: TList;
  F: TEditorFrame;
begin
  F := MainForm.ActiveFrame;
  if not (F.Parent is TSplitPanel) then
  begin
    CloseChildAndFiles(MainForm.ActiveChild);
    Exit;
  end;
  Closing := TList.Create;
  Orphans := TList.Create;
  try
    Closing.Add(F);
    if not ConfirmOrphans(Closing, Orphans) then Exit;
    MainForm.CloseActiveWindow;
    CloseOrphans(Orphans);
  finally
    Orphans.Free;
    Closing.Free;
  end;
end;

procedure MdiDeleteWindow(D: TDirection);
var
  Closing, Orphans: TList;
  N: TEditorFrame;
  S: string;
begin
  N := MainForm.NeighborOf(D);
  Closing := TList.Create;
  Orphans := TList.Create;
  try
    if (N <> nil) and CanAbsorb(MainForm.ActiveFrame, N) then
    begin
      Closing.Add(N);
      if not ConfirmOrphans(Closing, Orphans) then Exit;
    end;
    if not MainForm.DeleteDir(D, S) then
      Err(S)
    else
      CloseOrphans(Orphans);
  finally
    Orphans.Free;
    Closing.Free;
  end;
end;

procedure MdiCreateWindow;
var
  C: TMdiChild;
  L: TList;
  N: Integer;
  D: TDirection;
  B: TBuffer;
  S: string;
begin
  C := MainForm.ActiveChild;
  L := TList.Create;
  try
    ChildFrames(C, L);
    N := L.Count;
  finally
    L.Free;
  end;
  if N <= 1 then
  begin
    // the first split: the window fills the area, the new tile goes right
    C.Maximize;
    D := dirRight;
  end
  else if not AskSplitSide(D) then
  begin
    Msg('');
    Exit;
  end;
  try
    AskFile('Split Window: file for the new tile (Cancel splits the same file)', B, True);
  except
    on E: Exception do
    begin
      Err(E.Message);
      Exit;
    end;
  end;
  if not MainForm.SplitActive(D, S) then
  begin
    Err(S);
    Exit;
  end;
  if B <> nil then MainForm.ShowBufferInActive(B);
  Msg('');
end;

procedure CmdWindowMode;
var
  A: Char;
begin
  if MainForm.Mdi then
    A := AskChoice('Window mode is MDI. Switch to Brief tiles [b] or stay [m]? ', 'bm',
      'Window Mode', 'Windows are Multi-Edit style MDI windows.' + LineEnding +
      'Brief mode keeps the active window''s tiles; the other windows close (their files stay open).',
      ['b=&Brief Tiles', 'm=&MDI Windows'])
  else
    A := AskChoice('Window mode is Brief. Switch to MDI windows [m] or stay [b]? ', 'mb',
      'Window Mode', 'Windows are Brief style tiles.',
      ['m=&MDI Windows', 'b=&Brief Tiles']);
  if A = #0 then
  begin
    Msg('');
    Exit;
  end;
  MainForm.SetWindowMode(A = 'm');
  SaveWindowMode(A = 'm');
  if A = 'm' then Msg('Window mode: MDI windows.') else Msg('Window mode: Brief tiles.');
end;

procedure CmdNewWindow;
var
  B: TBuffer;
begin
  if not NeedMdi then Exit;
  try
    if not AskFile('New Window: file to open (Cancel shows the current file)', B) then
      B := MainForm.ActiveFrame.Buffer;
  except
    on E: Exception do
    begin
      Err(E.Message);
      Exit;
    end;
  end;
  MainForm.NewChild(B);
  Msg('');
end;

procedure CmdCloseMdiWindow;
begin
  if not MainForm.Mdi then
  begin
    MainForm.RunCommand('close_window');
    Exit;
  end;
  CloseChildAndFiles(MainForm.ActiveChild);
end;

procedure CycleWindows(Forward: Boolean);
var
  L: TList;
  C: TMdiChild;
begin
  if not NeedMdi then Exit;
  L := TList.Create;
  try
    MainForm.ListChildren(L);
    if L.Count < 2 then
    begin
      Msg('Only one window.');
      Exit;
    end;
    // the list is in z-order, the active window last
    if Forward then
      C := TMdiChild(L[0])
    else
    begin
      MainForm.ActiveChild.SendToBack;
      C := TMdiChild(L[L.Count - 2]);
    end;
  finally
    L.Free;
  end;
  MainForm.ChildActivate(C);
end;

procedure CmdNextMdiWindow;
begin
  CycleWindows(True);
end;

procedure CmdPrevMdiWindow;
begin
  CycleWindows(False);
end;

procedure CmdWindowList;
var
  L: TList;
  Items: TStringList;
  I, Sel, R: Integer;
begin
  if not NeedMdi then Exit;
  L := TList.Create;
  Items := TStringList.Create;
  try
    MainForm.ListChildren(L);
    Sel := 0;
    for I := 0 to L.Count - 1 do
    begin
      Items.Add(Format('%d  %s', [I + 1, TMdiChild(L[I]).Title]));
      if TMdiChild(L[I]) = MainForm.ActiveChild then Sel := I;
    end;
    R := MainForm.Choose('Windows', Items, Sel);
    if R >= 0 then MainForm.ChildActivate(TMdiChild(L[R]));
  finally
    Items.Free;
    L.Free;
  end;
end;

procedure CmdMaximizeWindow;
begin
  if NeedMdi then MainForm.ActiveChild.Maximize;
end;

procedure CmdMinimizeWindow;
begin
  if NeedMdi then MainForm.ActiveChild.Minimize;
end;

procedure CmdRestoreWindow;
begin
  if NeedMdi then MainForm.ActiveChild.Restore;
end;

procedure CmdCascade;
begin
  if NeedMdi then MainForm.ArrangeChildren('cascade');
end;

procedure CmdTileVertical;
begin
  if NeedMdi then MainForm.ArrangeChildren('tile_vertical');
end;

procedure CmdTileHorizontal;
begin
  if NeedMdi then MainForm.ArrangeChildren('tile_horizontal');
end;

procedure CmdArrangeIcons;
begin
  if NeedMdi then MainForm.ArrangeChildren('icons');
end;

procedure CmdMinimizeAll;
begin
  if NeedMdi then MainForm.ArrangeChildren('minimize_all');
end;

initialization
  RegisterCommand('window_mode', @CmdWindowMode, 'Switch between Brief tiled windows and Multi-Edit style MDI windows.');
  RegisterCommand('new_window', @CmdNewWindow, 'MDI: open a file in a new window (Cancel: the current file).');
  RegisterCommand('close_mdi_window', @CmdCloseMdiWindow, 'MDI: close the active window and its tiles, and the files no other window shows.');
  RegisterCommand('next_mdi_window', @CmdNextMdiWindow, 'MDI: go to the next window.');
  RegisterCommand('prev_mdi_window', @CmdPrevMdiWindow, 'MDI: go to the previous window.');
  RegisterCommand('window_list', @CmdWindowList, 'MDI: choose a window from a list.');
  RegisterCommand('maximize_window', @CmdMaximizeWindow, 'MDI: maximize the active window.');
  RegisterCommand('minimize_window', @CmdMinimizeWindow, 'MDI: minimize the active window.');
  RegisterCommand('restore_window', @CmdRestoreWindow, 'MDI: restore the active window to its normal size.');
  RegisterCommand('cascade', @CmdCascade, 'MDI: cascade the windows.');
  RegisterCommand('tile_vertical', @CmdTileVertical, 'MDI: tile the windows side by side.');
  RegisterCommand('tile_horizontal', @CmdTileHorizontal, 'MDI: tile the windows one above the other.');
  RegisterCommand('arrange_icons', @CmdArrangeIcons, 'MDI: line up the minimized windows.');
  RegisterCommand('minimize_all', @CmdMinimizeAll, 'MDI: minimize every window.');
end.
