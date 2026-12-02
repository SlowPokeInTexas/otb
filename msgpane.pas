unit msgpane;

{ The message pane: a panel along the bottom of the main window, above the
  message line, with three tabs:

    Messages - every message shown on the message line, with the time
    Errors   - script errors in full (Lua tracebacks, plugin load errors)
    Console  - what scripts print (Lua print())

    Find     - File Find's results, a page per search (findpane.pas)

  It collapses to its tab strip; clicking a tab opens it again. A tab that
  got new lines while it could not be seen shows how many; unseen errors
  show in red. The open/collapsed state, height and tab are kept in
  ConfigDir/messagepane.

  Commands: view_messages (open / collapse), messages_focus, show_messages,
  show_errors, show_console, show_find, messages_clear. Esc in the pane goes back to
  the editor. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Controls, ExtCtrls, StdCtrls, Buttons, Graphics, LCLType,
  Math, findpane;

type
  TMsgTab = (mtMessages, mtErrors, mtConsole, mtFind);

  TMessagePane = class(TPanel)
  private
    FHeader: TPanel;
    FTabs: array[TMsgTab] of TSpeedButton;
    FMemos: array[TMsgTab] of TMemo;
    FUnseen: array[TMsgTab] of Integer;
    FLast: array[TMsgTab] of string;    // the last entry, for repeats
    FRepeats: array[TMsgTab] of Integer;
    FBtnToggle: TSpeedButton;
    FBtnClear: TSpeedButton;
    FSplitter: TSplitter;
    FFind: TFindView;     // the Find tab's content (its memo is never shown)
    FTab: TMsgTab;
    FCollapsed: Boolean;
    FOpenHeight: Integer;
    FLoading: Boolean;
    function HeaderHeight: Integer;
    procedure SetBottomHeight(H: Integer);
    procedure SetCollapsed(AValue: Boolean);
    procedure SetTab(AValue: TMsgTab);
    procedure SetOpenHeight(AValue: Integer);
    procedure UpdateCaptions;
    procedure ShowContent;
    procedure ScrollToEnd(T: TMsgTab);
    procedure TabClick(Sender: TObject);
    procedure ToggleClick(Sender: TObject);
    procedure ClearClick(Sender: TObject);
    procedure MemoKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure SplitterMoved(Sender: TObject);
  public
    constructor CreatePane(AOwner: TComponent; AParent: TWinControl; Above: TControl);
    { appends S (one or more lines) to a tab; Stamp puts the time first }
    procedure Add(T: TMsgTab; const S: string; Stamp: Boolean = True);
    procedure Clear(T: TMsgTab);
    { a File Find's results: a new page on the Find tab, shown }
    procedure AddFindSet(S: TFindSet);
    procedure GetLines(T: TMsgTab; List: TStrings);
    procedure FocusMemo;
    { the text's font; '' / 0 for the default (a fixed-pitch font) }
    procedure SetTextFont(const AName: string; ASize: Integer);
    { opens the pane on tab T }
    procedure ShowTab(T: TMsgTab);
    procedure LoadState;
    procedure SaveState;
    property Collapsed: Boolean read FCollapsed write SetCollapsed;
    property Tab: TMsgTab read FTab write SetTab;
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

{ 'messages' / 'errors' / 'console' -> the tab; False if unknown }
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
var
  T: TMsgTab;
begin
  inherited Create(AOwner);
  BevelOuter := bvNone;
  Caption := '';
  FOpenHeight := DefaultHeight;
  FCollapsed := True;
  FTab := mtMessages;
  Align := alBottom;
  // alBottom controls stack by position: start just above Above
  Height := HeaderHeight;
  if Above <> nil then Top := Above.Top - Height;
  Parent := AParent;

  FHeader := TPanel.Create(Self);
  FHeader.Parent := Self;
  FHeader.Align := alTop;
  FHeader.Height := HeaderHeight;
  FHeader.BevelOuter := bvNone;
  FHeader.Caption := '';

  FBtnToggle := TSpeedButton.Create(Self);
  FBtnToggle.Parent := FHeader;
  FBtnToggle.Align := alRight;
  FBtnToggle.Width := 24;
  FBtnToggle.Flat := True;
  FBtnToggle.ShowHint := True;
  FBtnToggle.OnClick := @ToggleClick;

  FBtnClear := TSpeedButton.Create(Self);
  FBtnClear.Parent := FHeader;
  FBtnClear.Align := alRight;
  FBtnClear.Width := 48;
  FBtnClear.Flat := True;
  FBtnClear.Caption := 'Clear';
  FBtnClear.Hint := 'Clear this tab';
  FBtnClear.ShowHint := True;
  FBtnClear.OnClick := @ClearClick;

  for T := High(TMsgTab) downto Low(TMsgTab) do   // alLeft: last added is rightmost
  begin
    FTabs[T] := TSpeedButton.Create(Self);
    FTabs[T].Parent := FHeader;
    FTabs[T].Align := alLeft;
    FTabs[T].Width := 96;
    FTabs[T].Flat := True;
    FTabs[T].GroupIndex := 1;
    FTabs[T].Tag := Ord(T);
    FTabs[T].OnClick := @TabClick;
  end;
  // keep the order Messages, Errors, Console, Find from the left
  FTabs[mtMessages].Left := 0;
  FTabs[mtErrors].Left := 100;
  FTabs[mtConsole].Left := 200;
  FTabs[mtFind].Left := 300;

  for T := Low(TMsgTab) to High(TMsgTab) do
  begin
    FMemos[T] := TMemo.Create(Self);
    FMemos[T].Parent := Self;
    FMemos[T].Align := alClient;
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
  end;
  FFind := TFindView.Create(Self);
  FFind.Parent := Self;
  FFind.Align := alClient;
  FFind.Visible := False;

  FSplitter := TSplitter.Create(AOwner);
  FSplitter.Align := alBottom;
  FSplitter.Height := 4;
  FSplitter.Top := Top - FSplitter.Height;
  FSplitter.Parent := AParent;
  FSplitter.MinSize := MinHeight;
  FSplitter.ResizeStyle := rsUpdate;
  FSplitter.Visible := False;
  FSplitter.OnMoved := @SplitterMoved;

  FTabs[FTab].Down := True;
  UpdateCaptions;
end;

function TMessagePane.HeaderHeight: Integer;
begin
  Result := 24;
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

procedure TMessagePane.UpdateCaptions;
var
  T: TMsgTab;
  S: string;
begin
  for T := Low(TMsgTab) to High(TMsgTab) do
  begin
    S := MsgTabCaptions[T];
    if FUnseen[T] > 0 then S := S + Format(' (%d)', [FUnseen[T]]);
    FTabs[T].Caption := S;
    if (T = mtErrors) and (FUnseen[T] > 0) then FTabs[T].Font.Color := clRed
    else FTabs[T].Font.Color := clDefault;
    // the current tab is bold (and underlined while open)
    if T = FTab then
    begin
      if FCollapsed then FTabs[T].Font.Style := [fsBold]
      else FTabs[T].Font.Style := [fsBold, fsUnderline];
    end
    else if (T = mtErrors) and (FUnseen[T] > 0) then FTabs[T].Font.Style := [fsBold]
    else FTabs[T].Font.Style := [];
  end;
  if FCollapsed then
  begin
    FBtnToggle.Caption := #$E2#$96#$B4;   // ▴
    FBtnToggle.Hint := 'Open the message pane';
  end
  else
  begin
    FBtnToggle.Caption := #$E2#$96#$BE;   // ▾
    FBtnToggle.Hint := 'Collapse the message pane';
  end;
end;

{ the open tab's memo (or the Find view) shows, the others do not }
procedure TMessagePane.ShowContent;
var
  T: TMsgTab;
begin
  for T := Low(TMsgTab) to High(TMsgTab) do
    FMemos[T].Visible := not FCollapsed and (T = FTab) and (T <> mtFind);
  FFind.Visible := not FCollapsed and (FTab = mtFind);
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
  if FMemos[T].Lines.Count > 0 then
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
  if FCollapsed or (T <> FTab) then
  begin
    Inc(FUnseen[T]);
    UpdateCaptions;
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
  FUnseen[T] := 0;
  UpdateCaptions;
end;

procedure TMessagePane.GetLines(T: TMsgTab; List: TStrings);
begin
  if T = mtFind then FFind.GetLines(List)   // the current search's results
  else List.Assign(FMemos[T].Lines);
end;

procedure TMessagePane.SetTab(AValue: TMsgTab);
var
  T: TMsgTab;
begin
  FTab := AValue;
  FTabs[FTab].Down := True;
  if not FCollapsed then
  begin
    ShowContent;
    FUnseen[FTab] := 0;
    ScrollToEnd(FTab);
  end;
  UpdateCaptions;
  if not FLoading then SaveState;
end;

procedure TMessagePane.SetCollapsed(AValue: Boolean);
var
  T: TMsgTab;
  WasFocused: Boolean;
begin
  if FCollapsed = AValue then Exit;
  WasFocused := False;
  for T := Low(TMsgTab) to High(TMsgTab) do
    if FMemos[T].Focused then WasFocused := True;
  if FFind.ContainsControl(Screen.ActiveControl) then WasFocused := True;
  FCollapsed := AValue;
  if FCollapsed then
  begin
    if Height > HeaderHeight then FOpenHeight := Height;
    ShowContent;
    FSplitter.Visible := False;
    SetBottomHeight(HeaderHeight);
    if WasFocused then MainForm.FocusActive;
  end
  else
  begin
    SetBottomHeight(FOpenHeight);
    FSplitter.Visible := True;
    FSplitter.Top := Top - FSplitter.Height;
    ShowContent;
    FUnseen[FTab] := 0;
    ScrollToEnd(FTab);
  end;
  UpdateCaptions;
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
    Collapsed := False;
    Tab := T;
  finally
    FLoading := False;
  end;
  SaveState;
end;

procedure TMessagePane.SetTextFont(const AName: string; ASize: Integer);
var
  T: TMsgTab;
begin
  for T := Low(T) to High(T) do
  begin
    if AName <> '' then FMemos[T].Font.Name := AName
    else
      {$IFDEF WINDOWS}FMemos[T].Font.Name := 'Consolas';{$ELSE}FMemos[T].Font.Name := 'Monospace';{$ENDIF}
    FMemos[T].Font.Size := Max(ASize, 0);
  end;
  FFind.SetListFont(AName, ASize);
end;

procedure TMessagePane.FocusMemo;
begin
  Collapsed := False;
  if FTab = mtFind then FFind.FocusList
  else if FMemos[FTab].CanFocus then FMemos[FTab].SetFocus;
end;

procedure TMessagePane.TabClick(Sender: TObject);
begin
  ShowTab(TMsgTab(TSpeedButton(Sender).Tag));
end;

procedure TMessagePane.ToggleClick(Sender: TObject);
begin
  Collapsed := not Collapsed;
  MainForm.FocusActive;
end;

procedure TMessagePane.ClearClick(Sender: TObject);
begin
  Clear(FTab);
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

{ "open 160 errors" or "collapsed 160 messages" }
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
    Collapsed := not ((W.Count >= 1) and (W[0] = 'open'));
  finally
    FLoading := False;
    W.Free;
  end;
end;

procedure TMessagePane.SaveState;
var
  S: string;
begin
  if FCollapsed then S := 'collapsed' else S := 'open';
  try
    ForceDirectories(ConfigDir);
    WriteFileText(ConfigDir + 'messagepane',
      S + ' ' + IntToStr(FOpenHeight) + ' ' + MsgTabNames[FTab]);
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
