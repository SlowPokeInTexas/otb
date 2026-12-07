unit openfiles;

{ Files that come from outside: dropped on the window, or named on the
  command line of another otb (instance.pas).

  They wait until no command, prompt or dialog is active, then the open_files
  command opens them, so a Lua open_files replaces what happens (its files
  are app.files_to_open()). }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, Types;

{ the files the open_files command opens }
function FilesToOpen: TStrings;

{ the single_instance option: otb started elsewhere opens its files here }
function GetSingleInstance: Boolean;
procedure SetSingleInstance(AOn: Boolean);

procedure InitOpenFiles;
procedure DoneOpenFiles;

implementation

uses
  Forms, Controls, ExtCtrls, LazFileUtils,
  {$IFDEF LCLGtk2}glib2, gdk2, gtk2,{$ENDIF}
  main, buffers, editorframe, commands, instance;

const
  Interval = 150;   // ms between looks for requests

type
  TFileOpener = class
    Timer: TTimer;
    Waiting: TStringList;
    DropView: Integer;      // the window dropped on (ViewId), or -1
    procedure Tick(Sender: TObject);
    procedure Activated(Sender: TObject);
    procedure FormDrop(Sender: TObject; const FileNames: array of string);
    procedure OpenWaiting;
    procedure ToFront;
  end;

var
  Opener: TFileOpener = nil;
  OpenList: TStringList = nil;
  Single: Boolean = True;
  {$IFDEF LCLGtk2}
  DragPos: TPoint;
  {$ENDIF}

function FilesToOpen: TStrings;
begin
  if OpenList = nil then OpenList := TStringList.Create;
  Result := OpenList;
end;

function GetSingleInstance: Boolean;
begin
  Result := Single;
end;

{ An instance somebody waits for (--wait, --run) takes no other files: they
  would close with it. }
procedure SetSingleInstance(AOn: Boolean);
begin
  Single := AOn;
  if Opener = nil then Exit;
  if not AOn then
    StopListening
  else if not StayAttached and StartListening then
    NoteInstanceUsed;
end;

{$IFDEF LCLGtk2}
{ Where a drag is: the pointer's own position is not kept up to date while
  something is dragged from a Wayland window. }
function DragMotion(Widget: PGtkWidget; {%H-}Context: PGdkDragContext;
  X, Y: gint; {%H-}Time: guint; {%H-}Data: gpointer): gboolean; cdecl;
var
  OX, OY: gint;
begin
  OX := 0;
  OY := 0;
  gdk_window_get_origin(Widget^.window, @OX, @OY);
  DragPos := Point(OX + X, OY + Y);
  Result := False;   // the default handling goes on
end;

{ like gtk_window_present, with the time of now: the time of the last input
  here would lose against the window the user is in }
function gdk_x11_get_server_time(Window: PGdkWindow): guint32; cdecl;
  external 'libgdk-x11-2.0.so.0';
procedure gtk_window_present_with_time(Window: PGtkWindow; Time: guint32); cdecl;
  external 'libgtk-x11-2.0.so.0';
{$ENDIF}

function ViewAt(const P: TPoint): Integer;
var
  I: Integer;
  F: TEditorFrame;
  R: TRect;
begin
  Result := -1;
  if MainForm.Mdi then Exit;   // each file gets a window of its own
  for I := 0 to MainForm.Frames.Count - 1 do
  begin
    F := TEditorFrame(MainForm.Frames[I]);
    if not F.IsVisible then Continue;
    R.TopLeft := F.ControlToScreen(Point(0, 0));
    R.BottomRight := F.ControlToScreen(Point(F.Width, F.Height));
    if PtInRect(R, P) then Exit(F.ViewId);
  end;
end;

procedure TFileOpener.FormDrop(Sender: TObject; const FileNames: array of string);
var
  I: Integer;
  P: TPoint;
begin
  P := Mouse.CursorPos;
  {$IFDEF LCLGtk2}
  P := DragPos;
  {$ENDIF}
  DropView := ViewAt(P);
  for I := 0 to High(FileNames) do Waiting.Add(FileNames[I]);
  ToFront;
  // opened by the timer, once the drag is over
end;

procedure TFileOpener.Activated(Sender: TObject);
begin
  NoteInstanceUsed;
end;

procedure TFileOpener.ToFront;
begin
  if MainForm.WindowState = wsMinimized then Application.Restore;
  {$IFDEF LCLGtk2}
  if MainForm.HandleAllocated and (PGtkWidget(MainForm.Handle)^.window <> nil) then
    gtk_window_present_with_time(PGtkWindow(MainForm.Handle),
      gdk_x11_get_server_time(PGtkWidget(MainForm.Handle)^.window));
  {$ELSE}
  Application.BringToFront;
  {$ENDIF}
end;

procedure TFileOpener.OpenWaiting;
var
  F: TEditorFrame;
begin
  FilesToOpen.Assign(Waiting);
  Waiting.Clear;
  if DropView >= 0 then
  begin
    F := MainForm.FrameById(DropView);
    DropView := -1;
    if F <> nil then MainForm.SetActiveFrame(F);
  end;
  MainForm.RunPaneCommand('open_files');
end;

procedure TFileOpener.Tick(Sender: TObject);
var
  L: TStringList;
begin
  if not MainForm.Visible then Exit;
  L := TStringList.Create;
  try
    while NextRequest(L) do
    begin
      Waiting.AddStrings(L);
      NoteInstanceUsed;
      ToFront;
    end;
  finally
    L.Free;
  end;
  if (Waiting.Count > 0) and MainForm.Idle and (Application.ModalLevel = 0) then
    OpenWaiting;
end;

procedure InitOpenFiles;
begin
  if Opener <> nil then Exit;
  Opener := TFileOpener.Create;
  Opener.Waiting := TStringList.Create;
  Opener.DropView := -1;
  MainForm.OnDropFiles := @Opener.FormDrop;
  MainForm.AllowDropFiles := True;
  {$IFDEF LCLGtk2}
  MainForm.HandleNeeded;
  g_signal_connect(PGObject(MainForm.Handle), 'drag-motion',
    TGCallback(@DragMotion), nil);
  {$ENDIF}
  Application.AddOnActivateHandler(@Opener.Activated);
  Opener.Timer := TTimer.Create(nil);
  Opener.Timer.Interval := Interval;
  Opener.Timer.OnTimer := @Opener.Tick;
  Opener.Timer.Enabled := True;
  SetSingleInstance(Single);
end;

procedure DoneOpenFiles;
begin
  StopListening;
  if Opener = nil then Exit;
  Application.RemoveOnActivateHandler(@Opener.Activated);
  MainForm.OnDropFiles := nil;
  Opener.Timer.Free;
  Opener.Waiting.Free;
  FreeAndNil(Opener);
end;

{ Opens FilesToOpen. The first one is shown, as at start-up; with MDI windows
  each gets its own. }
procedure CmdOpenFiles;
var
  L: TStringList;
  I: Integer;
  B, First: TBuffer;
  Err: string;
begin
  First := nil;
  Err := '';
  L := TStringList.Create;
  try
    L.Assign(FilesToOpen);
    FilesToOpen.Clear;
    if L.Count = 0 then
    begin
      MainForm.ShowMsg('No files to open.');
      Exit;
    end;
    for I := 0 to L.Count - 1 do
    try
      // a drop can hold links to other machines
      if Pos('://', L[I]) > 0 then
        raise Exception.Create(L[I] + ' is not a local file.');
      if DirectoryExistsUTF8(L[I]) then
        raise Exception.Create(L[I] + ' is a directory.');
      B := MainForm.OpenBuffer(L[I]);
      if MainForm.Mdi then MainForm.OpenInWindow(B);
      if First = nil then First := B;
    except
      on E: Exception do
      begin
        Err := E.Message;
        MainForm.ShowMsg(Err, True);
      end;
    end;
    if First = nil then Exit;
    MainForm.OpenInWindow(First);
    if Err <> '' then Exit;   // leave the error on the status bar
    if L.Count > 1 then
      MainForm.ShowMsg(Format('%d files opened.', [L.Count]))
    else if First.TotalLines = 1 then
      MainForm.ShowMsg(Format('%s: 1 line', [First.FileName]))
    else
      MainForm.ShowMsg(Format('%s: %d lines', [First.FileName, First.TotalLines]));
  finally
    L.Free;
  end;
end;

initialization
  RegisterCommand('open_files', @CmdOpenFiles,
    'Open the files dropped on the window or passed on by another otb.');

finalization
  FreeAndNil(OpenList);
end.
