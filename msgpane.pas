unit msgpane;

{ The message pane: a panel along the bottom of the main window, above the
  message line, with a view per tab (viewtabs.pas):

    Messages - every message shown on the message line, with the time
    Errors   - script errors in full (Lua tracebacks, plugin load errors)
    Console  - what scripts print (Lua print())
    Find     - File Find's results, a page per search (findpane.pas)

  and the views scripts and plugins add (view.define with pane = "bottom").
  Every tab can be closed (its x, a middle click, view_close, view.close)
  and opened again (the strip's right-click menu, view_open, view.open, or
  the command that shows it, such as show_errors).

  It collapses to its tab strip; clicking a tab opens it again. A tab that
  got new lines while it could not be seen shows how many; unseen errors
  show in red. The open/collapsed state, height, current tab and closed
  tabs are kept in ConfigDir/messagepane.

  Commands: view_messages (open / collapse), messages_focus, show_messages,
  show_errors, show_console, show_find, messages_clear. Esc in the pane goes
  back to the editor. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, Controls, ExtCtrls, StdCtrls, Graphics, LCLType,
  Math, findpane, viewtabs;

type
  TMsgTab = (mtMessages, mtErrors, mtConsole, mtFind);

  TMessagePane = class(TViewPane)
  private
    FViews: array[TMsgTab] of TPaneView;
    FMemos: array[TMsgTab] of TMemo;
    FLast: array[TMsgTab] of string;    // the last entry, for repeats
    FRepeats: array[TMsgTab] of Integer;
    FActToggle, FActClear: Integer;
    FSplitter: TSplitter;
    FFind: TFindView;     // the Find tab's content (its memo is never shown)
    FCollapsed: Boolean;
    FOpenHeight: Integer;
    FLoading: Boolean;
    procedure SetBottomHeight(H: Integer);
    procedure SetCollapsed(AValue: Boolean);
    function GetTab: TMsgTab;
    procedure SetTab(AValue: TMsgTab);
    procedure SetOpenHeight(AValue: Integer);
    procedure UpdateActions;
    procedure ScrollToEnd(T: TMsgTab);
    procedure ToggleClick(Sender: TObject);
    procedure ClearClick(Sender: TObject);
    procedure MemoKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure SplitterMoved(Sender: TObject);
    procedure StripResize(Sender: TObject);
    procedure ViewShown(V: TPaneView; AShown: Boolean);
  protected
    function GetPaneCollapsed: Boolean; override;
    procedure SetPaneCollapsed(AValue: Boolean); override;
    procedure StripChange(Sender: TObject); override;
  public
    constructor CreatePane(AOwner: TComponent; AParent: TWinControl; Above: TControl);
    { appends S (one or more lines) to a tab; Stamp puts the time first }
    procedure Add(T: TMsgTab; const S: string; Stamp: Boolean = True);
    procedure Clear(T: TMsgTab);
    { a File Find's results: a new page on the Find tab, shown }
    procedure AddFindSet(S: TFindSet);
    procedure GetLines(T: TMsgTab; List: TStrings);
    { opens the pane and moves to the current tab's content }
    procedure FocusMemo;
    { the text's font; '' / 0 for the default (a fixed-pitch font) }
    procedure SetTextFont(const AName: string; ASize: Integer);
    { opens the pane on tab T (giving it its tab again if it was closed) }
    procedure ShowTab(T: TMsgTab);
    { the built-in view of T }
    function ViewOf(T: TMsgTab): TPaneView;
    { V is one of the built-in views: which }
    function BuiltinTab(V: TPaneView; out T: TMsgTab): Boolean;
    procedure LoadState;
    procedure SaveState; override;
    property Collapsed: Boolean read FCollapsed write SetCollapsed;
    { the current tab when it is a built-in one (else Messages) }
    property Tab: TMsgTab read GetTab write SetTab;
    property OpenHeight: Integer read FOpenHeight write SetOpenHeight;
    property FindView: TFindView read FFind;
  end;

const
  MsgTabNames: array[TMsgTab] of string = ('messages', 'errors', 'console', 'find');
  MsgTabCaptions: array[TMsgTab] of string = ('Messages', 'Errors', 'Console', 'Find');
  { lines kept per tab; the oldest go first }
  MaxPaneLines = 5000;

var
  MessagePane: TMessagePane = nil;

{ 'messages' / 'errors' / 'console' / 'find' -> the tab; False if unknown }
function MsgTabFromName(const S: string; out T: TMsgTab): Boolean;

implementation

uses
  Forms, main, commands, cmdbrief, cmdextra, edcore;

const
  DefaultHeight = 160;
  MinHeight = 60;
  FindMinHeight = 260;   // the pane's height when File Find results arrive

function MsgTabFromName(const S: string; out T: TMsgTab): Boolean;
var
  X: TMsgTab;
begin
  for X := Low(TMsgTab) to High(TMsgTab) do
    if SameText(S, MsgTabNames[X]) then
    begin
      T := X;
      Exit(True);
    end;
  T := mtMessages;
  Result := False;
end;

{ TMessagePane }

constructor TMessagePane.CreatePane(AOwner: TComponent; AParent: TWinControl;
  Above: TControl);
const
  Hints: array[TMsgTab] of string = (
    'Every message shown on the message line',
    'Script errors in full',
    'What scripts print',
    'File Find''s results');
var
  T: TMsgTab;
  V: TPaneView;
begin
  inherited Create(AOwner);
  BevelOuter := bvNone;
  Caption := '';
  FOpenHeight := DefaultHeight;
  FCollapsed := True;
  Align := alBottom;
  // alBottom controls stack by position: start just above Above
  Height := 24;
  if Above <> nil then Top := Above.Top - Height;
  Parent := AParent;

  FStrip.Parent := Self;
  FStrip.OnResize := @StripResize;
  FActClear := FStrip.AddAction('Clear', 'Clear this tab', @ClearClick);
  FActToggle := FStrip.AddAction(#$E2#$96#$B4, 'Open the message pane', @ToggleClick);

  for T := Low(TMsgTab) to High(TMsgTab) do
  begin
    FMemos[T] := TMemo.Create(Self);
    FMemos[T].ReadOnly := True;
    FMemos[T].WordWrap := False;
    FMemos[T].ScrollBars := ssAutoBoth;
    FMemos[T].BorderStyle := bsNone;
    FMemos[T].BorderSpacing.Left := 4;
    {$IFDEF WINDOWS}
    FMemos[T].Font.Name := 'Consolas';
    {$ELSE}
    FMemos[T].Font.Name := 'Monospace';
    {$ENDIF}
    FMemos[T].Visible := False;
    FMemos[T].OnKeyDown := @MemoKeyDown;
    FMemos[T].Parent := Self;
    FMemos[T].Align := alClient;
  end;
  FFind := TFindView.Create(Self);
  FFind.Parent := Self;
  FFind.Align := alClient;
  FFind.Visible := False;

  for T := Low(TMsgTab) to High(TMsgTab) do
  begin
    V := TPaneView.Create(MsgTabNames[T], MsgTabCaptions[T], vkBuiltin);
    V.Hint := Hints[T];
    V.Alert := T = mtErrors;
    if T = mtFind then V.Content := FFind else V.Content := FMemos[T];
    V.OnShown := @ViewShown;
    FViews[T] := V;
    FStrip.AddView(V);
  end;

  FSplitter := TSplitter.Create(AOwner);
  FSplitter.Align := alBottom;
  FSplitter.Height := 4;
  FSplitter.Top := Top - FSplitter.Height;
  FSplitter.Parent := AParent;
  FSplitter.MinSize := MinHeight;
  FSplitter.ResizeStyle := rsUpdate;
  FSplitter.Visible := False;
  FSplitter.OnMoved := @SplitterMoved;

  ViewPanes[vhBottom] := Self;
  UpdateActions;
end;

function TMessagePane.ViewOf(T: TMsgTab): TPaneView;
begin
  Result := FViews[T];
end;

function TMessagePane.BuiltinTab(V: TPaneView; out T: TMsgTab): Boolean;
var
  X: TMsgTab;
begin
  for X := Low(TMsgTab) to High(TMsgTab) do
    if FViews[X] = V then
    begin
      T := X;
      Exit(True);
    end;
  T := mtMessages;
  Result := False;
end;

{ changes the height keeping the bottom edge, so the pane stays above the
  message line in the alBottom stack }
procedure TMessagePane.SetBottomHeight(H: Integer);
begin
  if Parent <> nil then Parent.DisableAlign;
  try
    SetBounds(Left, Top + Height - H, Width, H);
    FSplitter.Top := Top - FSplitter.Height;
  finally
    if Parent <> nil then Parent.EnableAlign;
  end;
end;

{ the strip took more or fewer rows: a collapsed pane is just the strip }
procedure TMessagePane.StripResize(Sender: TObject);
begin
  if FCollapsed and (Height <> FStrip.Height) then SetBottomHeight(FStrip.Height);
end;

procedure TMessagePane.UpdateActions;
var
  V: TPaneView;
begin
  if FCollapsed then
    FStrip.ChangeAction(FActToggle, #$E2#$96#$B4, 'Open the message pane')     // ▴
  else
    FStrip.ChangeAction(FActToggle, #$E2#$96#$BE, 'Collapse the message pane'); // ▾
  V := FStrip.Active;
  FStrip.ChangeAction(FActClear, 'Clear', 'Clear this tab', (V <> nil) and (V.Kind <> vkTree));
end;

procedure TMessagePane.ViewShown(V: TPaneView; AShown: Boolean);
var
  T: TMsgTab;
begin
  if AShown and BuiltinTab(V, T) then ScrollToEnd(T);
end;

procedure TMessagePane.StripChange(Sender: TObject);
begin
  UpdateActions;
  if not FLoading then SaveState;
end;

procedure TMessagePane.AddFindSet(S: TFindSet);
begin
  FFind.AddSet(S);
  // room for the page's tabs, its bar and some results
  if FOpenHeight < FindMinHeight then
  begin
    FOpenHeight := FindMinHeight;
    if not FCollapsed then SetBottomHeight(FOpenHeight);
  end;
  ShowTab(mtFind);
end;

procedure TMessagePane.ScrollToEnd(T: TMsgTab);
begin
  if (T <> mtFind) and (FMemos[T].Lines.Count > 0) then
    FMemos[T].CaretPos := Point(0, FMemos[T].Lines.Count - 1);
end;

procedure TMessagePane.Add(T: TMsgTab; const S: string; Stamp: Boolean);
var
  L: TStringList;
  M: TMemo;
  I: Integer;
  Pre, Pad: string;
begin
  if T = mtFind then Exit;   // the Find tab holds File Find's results only
  M := FMemos[T];
  // the same message again: count it on the last line
  if (S = FLast[T]) and (M.Lines.Count > 0) and (Pos(#10, S) = 0) then
  begin
    Inc(FRepeats[T]);
    I := M.Lines.Count - 1;
    if Stamp then Pre := FormatDateTime('hh:nn:ss', Now) + '  ' else Pre := '';
    M.Lines[I] := Pre + S + Format('  (x%d)', [FRepeats[T]]);
  end
  else
  begin
    FLast[T] := S;
    FRepeats[T] := 1;
    L := TStringList.Create;
    try
      L.Text := S;
      if L.Count = 0 then L.Add('');
      if Stamp then
      begin
        Pre := FormatDateTime('hh:nn:ss', Now) + '  ';
        Pad := StringOfChar(' ', Length(Pre));
      end
      else
      begin
        Pre := '';
        Pad := '';
      end;
      M.Lines.BeginUpdate;
      try
        for I := 0 to L.Count - 1 do
          if I = 0 then M.Lines.Add(Pre + L[I]) else M.Lines.Add(Pad + L[I]);
        if M.Lines.Count > MaxPaneLines then
          for I := 1 to M.Lines.Count - MaxPaneLines + MaxPaneLines div 10 do
            M.Lines.Delete(0);
      finally
        M.Lines.EndUpdate;
      end;
    finally
      L.Free;
    end;
  end;
  if not FViews[T].Shown then
  begin
    Inc(FViews[T].Unseen);
    FStrip.Changed;
  end
  else
    ScrollToEnd(T);
end;

procedure TMessagePane.Clear(T: TMsgTab);
begin
  if T = mtFind then FFind.CloseAll;
  FMemos[T].Lines.Clear;
  FLast[T] := '';
  FRepeats[T] := 0;
  FViews[T].Unseen := 0;
  FStrip.Changed;
end;

procedure TMessagePane.GetLines(T: TMsgTab; List: TStrings);
begin
  if T = mtFind then FFind.GetLines(List)   // the current search's results
  else List.Assign(FMemos[T].Lines);
end;

function TMessagePane.GetTab: TMsgTab;
begin
  if not BuiltinTab(FStrip.Active, Result) then Result := mtMessages;
end;

procedure TMessagePane.SetTab(AValue: TMsgTab);
begin
  FStrip.Active := FViews[AValue];   // opens it when closed
end;

function TMessagePane.GetPaneCollapsed: Boolean;
begin
  Result := FCollapsed;
end;

procedure TMessagePane.SetPaneCollapsed(AValue: Boolean);
begin
  Collapsed := AValue;
end;

procedure TMessagePane.SetCollapsed(AValue: Boolean);
var
  WasFocused: Boolean;
begin
  if FCollapsed = AValue then Exit;
  WasFocused := ContainsControl(Screen.ActiveControl);
  FCollapsed := AValue;
  if FCollapsed then
  begin
    if Height > FStrip.Height then FOpenHeight := Height;
    FStrip.ContentShown := False;
    FSplitter.Visible := False;
    SetBottomHeight(FStrip.Height);
    if WasFocused then MainForm.FocusActive;
  end
  else
  begin
    SetBottomHeight(FOpenHeight);
    FSplitter.Visible := True;
    FSplitter.Top := Top - FSplitter.Height;
    FStrip.ContentShown := True;
  end;
  UpdateActions;
  if not FLoading then SaveState;
end;

procedure TMessagePane.SetOpenHeight(AValue: Integer);
begin
  FOpenHeight := Max(MinHeight, AValue);
  if not FCollapsed then SetBottomHeight(FOpenHeight);
  SaveState;
end;

procedure TMessagePane.ShowTab(T: TMsgTab);
begin
  FLoading := True;   // one save at the end
  try
    ShowView(FViews[T], False);
  finally
    FLoading := False;
  end;
  SaveState;
end;

procedure TMessagePane.SetTextFont(const AName: string; ASize: Integer);
var
  T: TMsgTab;
  I: Integer;
  C: TWinControl;
begin
  for T := Low(T) to High(T) do
  begin
    if AName <> '' then FMemos[T].Font.Name := AName
    else
      {$IFDEF WINDOWS}FMemos[T].Font.Name := 'Consolas';{$ELSE}FMemos[T].Font.Name := 'Monospace';{$ENDIF}
    FMemos[T].Font.Size := Max(ASize, 0);
  end;
  // the scripts' text views too
  for I := 0 to FStrip.Count - 1 do
  begin
    C := FStrip.View(I).Content;
    if C is TTextContent then
    begin
      C.Font.Name := FMemos[mtMessages].Font.Name;
      C.Font.Size := FMemos[mtMessages].Font.Size;
    end;
  end;
  FFind.SetListFont(AName, ASize);
end;

procedure TMessagePane.FocusMemo;
var
  V: TPaneView;
begin
  Collapsed := False;
  V := FStrip.Active;
  if V = nil then Exit;
  if V = FViews[mtFind] then FFind.FocusList
  else if (V.Content <> nil) and V.Content.CanFocus then V.Content.SetFocus;
end;

procedure TMessagePane.ToggleClick(Sender: TObject);
begin
  Collapsed := not Collapsed;
  MainForm.FocusActive;
end;

procedure TMessagePane.ClearClick(Sender: TObject);
var
  V: TPaneView;
  T: TMsgTab;
begin
  V := FStrip.Active;
  if V = nil then Exit;
  if BuiltinTab(V, T) then Clear(T)
  else if V.Content is TTextContent then
  begin
    TTextContent(V.Content).Lines.Clear;
    V.Unseen := 0;
    FStrip.Changed;
  end;
end;

procedure TMessagePane.MemoKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if Key = VK_ESCAPE then
  begin
    Key := 0;
    MainForm.FocusActive;
  end;
end;

procedure TMessagePane.SplitterMoved(Sender: TObject);
begin
  if not FCollapsed then
  begin
    FOpenHeight := Max(MinHeight, Height);
    SaveState;
  end;
end;

{ "open 160 errors closed=find,docker active=errors" or "collapsed 160
  messages" (the third word, the current tab, from before active=) }
procedure TMessagePane.LoadState;
var
  S: string;
  W: TStringList;
  T: TMsgTab;
begin
  S := '';
  if FileExists(ConfigDir + 'messagepane') then
  try
    S := Trim(ReadFileText(ConfigDir + 'messagepane'));
  except
    S := '';
  end;
  W := TStringList.Create;
  FLoading := True;
  try
    W.Delimiter := ' ';
    W.StrictDelimiter := True;
    W.DelimitedText := S;
    if W.Count >= 2 then
    begin
      FOpenHeight := StrToIntDef(W[1], DefaultHeight);
      if FOpenHeight < MinHeight then FOpenHeight := DefaultHeight;
    end;
    if (W.Count >= 3) and MsgTabFromName(W[2], T) then Tab := T;
    LoadViewWords(W);
    Collapsed := not ((W.Count >= 1) and (W[0] = 'open'));
    // (a pane that was collapsed already: the strip only)
    FStrip.ContentShown := not FCollapsed;
    if FCollapsed then SetBottomHeight(FStrip.Height);
    UpdateActions;
  finally
    FLoading := False;
    W.Free;
  end;
end;

procedure TMessagePane.SaveState;
var
  S: string;
begin
  if FLoading then Exit;
  if FCollapsed then S := 'collapsed' else S := 'open';
  try
    ForceDirectories(ConfigDir);
    WriteFileText(ConfigDir + 'messagepane',
      S + ' ' + IntToStr(FOpenHeight) + ' ' + MsgTabNames[Tab] + ViewWords);
  except
  end;
end;

{ ---- commands ---- }

procedure CmdViewMessages;
begin
  if MessagePane = nil then Exit;
  MessagePane.Collapsed := not MessagePane.Collapsed;
end;

procedure CmdMessagesFocus;
begin
  if MessagePane = nil then Exit;
  MessagePane.FocusMemo;
end;

procedure CmdShowMessages;
begin
  if MessagePane <> nil then MessagePane.ShowTab(mtMessages);
end;

procedure CmdShowErrors;
begin
  if MessagePane <> nil then MessagePane.ShowTab(mtErrors);
end;

procedure CmdShowConsole;
begin
  if MessagePane <> nil then MessagePane.ShowTab(mtConsole);
end;

procedure CmdMessagesClear;
begin
  if MessagePane <> nil then MessagePane.Clear(MessagePane.Tab);
end;

initialization
  RegisterCommand('view_messages', @CmdViewMessages, 'Open or collapse the message pane (messages, script errors, console).');
  RegisterCommand('messages_focus', @CmdMessagesFocus, 'Move to the message pane (Esc returns to the editor).');
  RegisterCommand('show_messages', @CmdShowMessages, 'Open the message pane on its Messages tab.');
  RegisterCommand('show_errors', @CmdShowErrors, 'Open the message pane on its Errors tab (script errors in full).');
  RegisterCommand('show_console', @CmdShowConsole, 'Open the message pane on its Console tab (what scripts print).');
  RegisterCommand('messages_clear', @CmdMessagesClear, 'Clear the message pane''s current tab.');
end.
