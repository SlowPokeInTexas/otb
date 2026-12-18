unit viewcmds;

{ Commands for the panes' views (viewtabs.pas) and for new windows in the
  editing area.

  view_open           choose any view of either pane (closed ones too) and
                      open it: its pane opens on it, its tab comes back
  view_close          choose an open view and close its tab
  view_close_current  close the current tab of the pane the keyboard is in
                      (else of the message pane)
  window_new          a new editing window: in MDI mode a new child window,
                      in Brief mode the active window split, the new one on
                      the right; it shows a file asked for (Cancel: the
                      current one)

  The same from Lua: view.open, view.close, win.new. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Forms, Controls, editorframe, winlayout, viewtabs;

{ a new editing window showing FileName ('' the current buffer): an MDI
  child, or in Brief mode the active window split towards Dir. nil with
  Msg when it cannot be made. }
function NewEditorWindow(const FileName: string; Dir: TDirection; out Msg: string): TEditorFrame;

{ the pane the keyboard is in ('' none) }
function FocusedPane(out H: TViewHost): Boolean;

implementation

uses
  main, commands, cmdbrief, buffers;

function NewEditorWindow(const FileName: string; Dir: TDirection; out Msg: string): TEditorFrame;
var
  B: TBuffer;
begin
  Result := nil;
  Msg := '';
  if FileName <> '' then B := MainForm.OpenBuffer(FileName)
  else B := MainForm.ActiveFrame.Buffer;
  if MainForm.Mdi then
    MainForm.NewChild(B)
  else
  begin
    if not MainForm.SplitActive(Dir, Msg) then Exit;
    if B <> MainForm.ActiveFrame.Buffer then MainForm.OpenInWindow(B);
  end;
  Result := MainForm.ActiveFrame;
end;

function FocusedPane(out H: TViewHost): Boolean;
var
  X: TViewHost;
begin
  for X := Low(TViewHost) to High(TViewHost) do
    if (ViewPanes[X] <> nil) and ViewPanes[X].ContainsControl(Screen.ActiveControl) then
    begin
      H := X;
      Exit(True);
    end;
  H := vhBottom;
  Result := False;
end;

function PaneLabel(V: TPaneView): string;
begin
  if HostOf(V) = vhLeft then Result := 'side pane' else Result := 'message pane';
end;

procedure CmdViewOpen;
var
  Items: TStringList;
  Vs: TList;
  H: TViewHost;
  I, Sel, R: Integer;
  V: TPaneView;
  S: string;
begin
  Items := TStringList.Create;
  Vs := TList.Create;
  try
    Sel := 0;
    for H := Low(TViewHost) to High(TViewHost) do
      if ViewPanes[H] <> nil then
        for I := 0 to ViewPanes[H].Strip.Count - 1 do
        begin
          V := ViewPanes[H].Strip.View(I);
          if V.Open then S := '' else S := '  (closed)';
          Items.Add(Format('%s  - %s%s', [V.Title, PaneLabel(V), S]));
          // the first closed one: most likely what is wanted
          if not V.Open and (Sel = 0) and (Vs.Count > 0) then Sel := Vs.Count;
          Vs.Add(V);
        end;
    if Items.Count = 0 then Exit;
    R := MainForm.Choose('Open View', Items, Sel);
    if R < 0 then
    begin
      Msg('');
      Exit;
    end;
    V := TPaneView(Vs[R]);
    ViewPanes[HostOf(V)].ShowView(V, True);
    Msg(V.Title + ' opened.');
  finally
    Vs.Free;
    Items.Free;
  end;
end;

procedure CmdViewClose;
var
  Items: TStringList;
  Vs: TList;
  H, Cur: TViewHost;
  I, Sel, R: Integer;
  V: TPaneView;
  InPane: Boolean;
begin
  Items := TStringList.Create;
  Vs := TList.Create;
  try
    InPane := FocusedPane(Cur);
    Sel := 0;
    for H := Low(TViewHost) to High(TViewHost) do
      if ViewPanes[H] <> nil then
        for I := 0 to ViewPanes[H].Strip.Count - 1 do
        begin
          V := ViewPanes[H].Strip.View(I);
          if not V.Open or not V.Closable then Continue;
          if InPane and (H = Cur) and (V = ViewPanes[H].Strip.Active) then Sel := Vs.Count;
          Items.Add(Format('%s  - %s', [V.Title, PaneLabel(V)]));
          Vs.Add(V);
        end;
    if Items.Count = 0 then
    begin
      Msg('No tab to close.');
      Exit;
    end;
    R := MainForm.Choose('Close View', Items, Sel);
    if R < 0 then
    begin
      Msg('');
      Exit;
    end;
    V := TPaneView(Vs[R]);
    ViewPanes[HostOf(V)].CloseView(V);
    Msg(V.Title + ' closed (view_open opens it again).');
  finally
    Vs.Free;
    Items.Free;
  end;
end;

procedure CmdViewCloseCurrent;
var
  H: TViewHost;
  V: TPaneView;
begin
  if not FocusedPane(H) then H := vhBottom;
  if ViewPanes[H] = nil then Exit;
  V := ViewPanes[H].Strip.Active;
  if (V = nil) or not V.Closable then
  begin
    Msg('No tab to close.');
    Exit;
  end;
  ViewPanes[H].CloseView(V);
  if ViewPanes[H].ContainsControl(Screen.ActiveControl) or (ViewPanes[H].Strip.Active = nil) then
    MainForm.FocusActive;
  Msg(V.Title + ' closed (view_open opens it again).');
end;

procedure CmdWindowNew;
var
  Name, M: string;
begin
  // a split in Brief mode: the open buffers are offered too
  if not MainForm.FileDialog(False, False, 'New Window: file to show (Cancel shows the current file)',
    '', Name, not MainForm.Mdi) then Name := '';
  try
    if NewEditorWindow(Name, dirRight, M) = nil then
      Err(M)
    else
      Msg('');
  except
    on E: Exception do Err(E.Message);
  end;
end;

initialization
  RegisterCommand('view_open', @CmdViewOpen,
    'Open a view of the message pane or the side pane (closed ones too).');
  RegisterCommand('view_close', @CmdViewClose, 'Close a view''s tab (view_open opens it again).');
  RegisterCommand('view_close_current', @CmdViewCloseCurrent,
    'Close the current tab of the pane you are in (else of the message pane).');
  RegisterCommand('window_new', @CmdWindowNew,
    'A new editing window showing a file: an MDI window, or the window split.');
end.
