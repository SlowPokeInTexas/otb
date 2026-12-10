unit editorframe;

{ TEditorFrame - one editor window. Each window is an instance of this
  TFrame descendant: a title bar showing the buffer name plus a TSynEdit that
  shares its text with the buffer's hidden master editor.

  The frame also implements Brief-style marks: once a mark is dropped the
  selection always runs from the anchor to the caret, whatever moves the
  caret (commands, typing, mouse). }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, Math, Forms, Controls, Graphics, ExtCtrls, StdCtrls, Menus, LCLType, LazUTF8,
  SynEdit, SynEditTypes, SynEditKeyCmds, SynEditPointClasses, SynEditMarks, SynEditMouseCmds,
  SynGutterBase, SynGutterLineNumber, buffers, gutter, folding, mdtables;

type
  TMarkMode = (mmNone, mmInclusive, mmNonInclusive, mmLine, mmColumn);

  TEditorOptions = record
    FontName: string;
    FontSize: Integer;
    TabWidth: Integer;
    LineNumbers: Boolean;
    AutoIndent: Boolean;
    TabsToSpaces: Boolean;
    Bg, Fg, SelBg, SelFg: TColor;
    TitleBg, TitleFg, ActiveTitleBg, ActiveTitleFg: TColor;
    FindBg, FindFg: TColor;     // search matches highlighted everywhere
    RightMargin: Integer;       // for centring and paragraph formatting
    PersistentBlocks: Boolean;  // False: typing replaces a block, moving unmarks
    FoldGutter: Boolean;        // show the fold column ([+] / [-]) in the gutter
    Gutter: Boolean;            // the full gutter: marks, change bars, fold column
    // the gutter's parts (with Gutter or line numbers on)
    GutterMarks, GutterChanges, GutterSeparator: Boolean;
    { the script marks column: shown with Gutter on, or when the buffer has
      marks (gutter.mark); its width in characters }
    GutterScript: Boolean;
    GutterScriptChars: Integer;
    GutterBg, GutterFg: TColor;  // clNone: from the text colours (DefaultGutterColors)
    Highlight: string;          // highlighted everywhere (Global Expression Highlight)
    HighlightOptions: TSynSearchOptions;
  end;

  TFrameEvent = procedure(Sender: TObject) of object;
  { a click in a window's gutter: the 1-based line and the part's name }
  TGutterClickHook = procedure(Sender: TObject; Line: Integer; const Part: string) of object;

  { TEditorFrame }

  TEditorFrame = class(TFrame)
    TitlePanel: TPanel;
    procedure TitlePanelClick(Sender: TObject);
  private
    FEditor: TSynEdit;
    FViewId: Integer;
    FBuffer: TBuffer;
    FMarkMode: TMarkMode;
    FAnchor: TPoint;          // physical (column, line)
    FActive: Boolean;
    FApplyingMark: Boolean;
    FTransientSel: Boolean;   // selection made by a search highlight
    FMarkFixed: Boolean;      // End Marking: the block no longer follows the caret
    FMouseMark: Boolean;      // the mark came from a mouse selection, not a command
    FKeyMarkClick: Boolean;   // the left button went down with a command's mark set
    FFocusClick: Boolean;     // the left press only brought otb to the front
    FLinkPress: Boolean;      // Ctrl went down on a name: its release goes to it
    FLinkPos: TPoint;         // where (logical column, line)
    FRuler: TPaintBox;
    FMarkPart: TScriptMarkPart;
    FBigFoldPart: TBigFoldPart;
    FOnEditorKeyDown: TKeyEvent;
    FOnEditorUTF8KeyPress: TUTF8KeyPressEvent;
    FOnActivate: TFrameEvent;
    FOnStatus: TFrameEvent;
    procedure EditorEnter(Sender: TObject);
    procedure EditorGutterClick(Sender: TObject; X, Y, Line: Integer; Mark: TSynEditMark);
    procedure BigLineNumber(Sender: TSynGutterLineNumber; ALine: Integer;
      out AText: string; const ALineInfo: TSynEditGutterLineInfo);
    procedure EditorKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure EditorUTF8KeyPress(Sender: TObject; var UTF8Key: TUTF8Char);
    procedure EditorStatusChange(Sender: TObject; Changes: TSynStatusChanges);
    function EditorMouseAction(var Info: TSynEditMouseActionInfo;
      HandleAction: TSynEditMouseActionHandler): Boolean;
    procedure EditorMouseDown(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
    procedure EditorMouseUp(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
    procedure SetSelectionPhys(ABegin, AEnd: TPoint; AMode: TSynSelectionMode);
    procedure EditorMouseLink(Sender: TObject; X, Y: Integer; var AllowMouseLink: Boolean);
    procedure EditorClickLink(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    procedure EditorContextPopup(Sender: TObject; MousePos: TPoint; var Handled: Boolean);
    procedure UseEditorMenuOnFolds;
    procedure RulerPaint(Sender: TObject);
    function GetRulerVisible: Boolean;
    procedure SetRulerVisible(AValue: Boolean);
  public
    constructor Create(AOwner: TComponent); override;
    procedure ShowBuffer(B: TBuffer);
    { folds the way the buffer's stored fold state (or its fold rules, when
      none fits) says; nothing until folding.FoldsReady }
    procedure ApplyStoredFolds;
    procedure RememberPosition;
    procedure SetMark(AMode: TMarkMode);
    { stop the block following the caret (Multi-Edit's End Marking) }
    procedure EndMarking;
    { changes the kind of mark but keeps where it started (vi v -> V) }
    procedure SetMarkKeepAnchor(AMode: TMarkMode);
    procedure ApplyMark;
    procedure ClearSelection;
    procedure SetAnchorLine(Y: Integer);
    procedure HighlightTransient(ABeginLog, AEndLog: TPoint);
    procedure DropTransientSelection;
    procedure UpdateTitle;
    procedure ApplyOptions(const O: TEditorOptions);
    { gutter parts: line numbers and / or the fold column }
    procedure UpdateGutter;
    procedure SetActive(AValue: Boolean);
    property Editor: TSynEdit read FEditor;
    { a number that names this view (window) in scripts }
    property ViewId: Integer read FViewId;
    property Buffer: TBuffer read FBuffer;
    property MarkMode: TMarkMode read FMarkMode;
    property MarkFixed: Boolean read FMarkFixed;
    property RulerVisible: Boolean read GetRulerVisible write SetRulerVisible;
    { the gutter column of the buffer's marks (E/W/i, bookmarks, scripts') }
    property MarkPart: TScriptMarkPart read FMarkPart;
    property Anchor: TPoint read FAnchor;
    property Active: Boolean read FActive;
    property OnEditorKeyDown: TKeyEvent read FOnEditorKeyDown write FOnEditorKeyDown;
    property OnEditorUTF8KeyPress: TUTF8KeyPressEvent read FOnEditorUTF8KeyPress write FOnEditorUTF8KeyPress;
    property OnActivate: TFrameEvent read FOnActivate write FOnActivate;
    property OnStatus: TFrameEvent read FOnStatus write FOnStatus;
  end;

var
  EditorOptions: TEditorOptions;
  { set by the main form: a click in any window's gutter }
  OnGutterClickHook: TGutterClickHook = nil;
  { set by the main form: a click in a large file's fold column (window
    line Line) }
  OnBigFoldClickHook: TGutterClickHook = nil;
  { the editor's right-click menu (lsp.pas fills it as it opens) }
  EditorContextMenu: TPopupMenu = nil;

{ the gutter's colours when the scheme sets none: the text background with
  a touch of the text colour (just set apart from it, in light and dark
  schemes alike), and the text colour dimmed towards the background }
procedure DefaultGutterColors(Bg, Fg: TColor; out GBg, GFg: TColor);

var
  { what the context menu offers for the gutter, from where the right-click
    was (lsp.pas adds it): on the gutter while it is on, Hide Gutter; near
    the left edge while it is off, Show Gutter }
  ContextGutter: (cgNone, cgHide, cgShow) = cgNone;

const
  { how near the left edge a right-click offers Show Gutter (pixels) }
  ShowGutterReach = 20;
  { Ctrl+hover: may the name at (byte column, line) be a link? }
  EditorLinkAllowed: function(Frame: TEditorFrame; Col, Line: Integer): Boolean = nil;
  { Ctrl+click on a link (the caret is on it) }
  EditorLinkClick: procedure(Frame: TEditorFrame) = nil;

{ the name of a gutter part: script, marks, line_numbers, changes, separator,
  fold (or the class name) }
function GutterPartName(P: TObject): string;

function MarkModeToStr(M: TMarkMode): string;
function StrToMarkMode(const S: string): TMarkMode;

implementation


procedure DefaultGutterColors(Bg, Fg: TColor; out GBg, GFg: TColor);

  function Mix(B, C: TColor; Part: Integer): TColor;   // Part/256 of B
  var
    X, Y: LongInt;
  begin
    X := ColorToRGB(B);
    Y := ColorToRGB(C);
    Result := RGBToColor(
      (Red(X) * Part + Red(Y) * (256 - Part)) div 256,
      (Green(X) * Part + Green(Y) * (256 - Part)) div 256,
      (Blue(X) * Part + Blue(Y) * (256 - Part)) div 256);
  end;

begin
  GBg := Mix(Bg, Fg, 236);
  GFg := Mix(Fg, Bg, 150);
end;

{$R *.lfm}

var
  NextViewId: Integer = 0;

function MarkModeToStr(M: TMarkMode): string;
begin
  case M of
    mmInclusive: Result := 'inclusive';
    mmNonInclusive: Result := 'noninclusive';
    mmLine: Result := 'line';
    mmColumn: Result := 'column';
  else
    Result := '';
  end;
end;

function StrToMarkMode(const S: string): TMarkMode;
var
  L: string;
begin
  L := LowerCase(S);
  if (L = 'inclusive') or (L = 'stream') or (L = 'normal') then Result := mmInclusive
  else if (L = 'noninclusive') or (L = 'non-inclusive') then Result := mmNonInclusive
  else if L = 'line' then Result := mmLine
  else if L = 'column' then Result := mmColumn
  else if (L = '') or (L = 'none') then Result := mmNone
  else raise Exception.CreateFmt('unknown mark mode "%s"', [S]);
end;

{ ---- which click brought otb to the front ---- }

const
  { A click on another program's window makes otb active a little before or
    after the press arrives (the order is the window manager's, and LCL's
    GTK2 adds a timer): a press this many ms after it still counts. }
  ActivateMs = 250;

type
  TActivateWatch = class
    Time: QWord;
    procedure Activated(Sender: TObject);
  end;

var
  ActivateWatch: TActivateWatch = nil;

procedure TActivateWatch.Activated(Sender: TObject);
begin
  Time := GetTickCount64;
end;

procedure WatchActivation;
begin
  if ActivateWatch <> nil then Exit;
  ActivateWatch := TActivateWatch.Create;
  Application.AddOnActivateHandler(@ActivateWatch.Activated);
end;

{ is a press now the click that makes otb the active program? }
function AppJustActivated: Boolean;
begin
  Result := not Application.Active or
    ((ActivateWatch <> nil) and (GetTickCount64 - ActivateWatch.Time < ActivateMs));
end;

{ TEditorFrame }

constructor TEditorFrame.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  WatchActivation;
  Inc(NextViewId);
  FViewId := NextViewId;
  FEditor := TSynEdit.Create(Self);
  FEditor.TabViewClass := TTableTabExpander;
  FEditor.Parent := Self;
  FEditor.Align := alClient;
  FEditor.BorderStyle := bsNone;
  FEditor.ScrollBars := ssAutoBoth;
  // Every key is handled by the Lua keymap; SynEdit only inserts typed text.
  FEditor.Keystrokes.Clear;
  FEditor.WantTabs := True;
  FEditor.Options := FEditor.Options + [eoScrollPastEol, eoHideRightMargin]
    - [eoSmartTabs, eoTabIndent, eoBracketHighlight];
  FEditor.Options2 := FEditor.Options2 + [eoPersistentBlock];
  FEditor.InsertCaret := ctVerticalLine;
  FEditor.OverwriteCaret := ctBlock;
  FEditor.Gutter.CodeFoldPart.Visible := False;
  FEditor.Gutter.ChangesPart.Visible := False;
  FEditor.Gutter.MarksPart.Visible := False;
  FMarkPart := TScriptMarkPart.Create(FEditor.Gutter.Parts);
  FMarkPart.Index := 0;    // leftmost
  FMarkPart.Visible := False;
  // a large file's folds: where SynEdit's fold column is
  FBigFoldPart := TBigFoldPart.Create(FEditor.Gutter.Parts);
  FBigFoldPart.Index := FEditor.Gutter.CodeFoldPart.Index;
  FBigFoldPart.Visible := False;
  FEditor.OnGutterClick := @EditorGutterClick;
  FEditor.OnEnter := @EditorEnter;
  FEditor.OnKeyDown := @EditorKeyDown;
  FEditor.OnUTF8KeyPress := @EditorUTF8KeyPress;
  // names with tags or a language server: underlined on Ctrl+hover, Ctrl+click goes there
  // (set before OnStatusChange: changing it reports a status change)
  FEditor.MouseOptions := FEditor.MouseOptions + [emShowCtrlMouseLinks];
  UseEditorMenuOnFolds;
  FEditor.OnMouseLink := @EditorMouseLink;
  FEditor.OnClickLink := @EditorClickLink;
  FEditor.OnContextPopup := @EditorContextPopup;
  FEditor.OnStatusChange := @EditorStatusChange;
  FEditor.RegisterMouseActionSearchHandler(@EditorMouseAction);
  FEditor.OnMouseDown := @EditorMouseDown;
  FEditor.OnMouseUp := @EditorMouseUp;
  FRuler := TPaintBox.Create(Self);
  FRuler.Visible := False;
  FRuler.Align := alTop;
  FRuler.Parent := Self;
  FRuler.Top := TitlePanel.Top + TitlePanel.Height;
  FRuler.OnPaint := @RulerPaint;
  ApplyOptions(EditorOptions);
end;

function GutterPartName(P: TObject): string;
begin
  if P is TScriptMarkPart then Exit('script');
  case P.ClassName of
    'TSynGutterMarks': Result := 'marks';
    'TSynGutterLineNumber': Result := 'line_numbers';
    'TSynGutterChanges': Result := 'changes';
    'TSynGutterSeparator': Result := 'separator';
    'TSynGutterCodeFolding', 'TBigFoldPart': Result := 'fold';
  else
    Result := P.ClassName;
  end;
end;

procedure TEditorFrame.EditorGutterClick(Sender: TObject; X, Y, Line: Integer;
  Mark: TSynEditMark);
var
  I: Integer;
  P: TSynGutterPartBase;
  PartName: string;
begin
  PartName := '';
  for I := 0 to FEditor.Gutter.Parts.Count - 1 do
  begin
    P := FEditor.Gutter.Parts[I];
    if P.Visible and (X >= P.Left) and (X < P.Left + P.FullWidth) then
    begin
      PartName := GutterPartName(P);
      if (P = FBigFoldPart) and Assigned(OnBigFoldClickHook) then
      begin
        OnBigFoldClickHook(Self, Line, PartName);
        Exit;
      end;
      Break;
    end;
  end;
  if Assigned(OnGutterClickHook) then OnGutterClickHook(Self, Line, PartName);
end;

procedure TEditorFrame.TitlePanelClick(Sender: TObject);
begin
  if FEditor.CanFocus then
    FEditor.SetFocus;
end;

procedure TEditorFrame.EditorEnter(Sender: TObject);
begin
  if Assigned(FOnActivate) then FOnActivate(Self);
end;

procedure TEditorFrame.EditorKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if Assigned(FOnEditorKeyDown) then FOnEditorKeyDown(Self, Key, Shift);
end;

procedure TEditorFrame.EditorUTF8KeyPress(Sender: TObject; var UTF8Key: TUTF8Char);
begin
  if Assigned(FOnEditorUTF8KeyPress) then FOnEditorUTF8KeyPress(Self, UTF8Key);
end;

procedure TEditorFrame.EditorStatusChange(Sender: TObject; Changes: TSynStatusChanges);
begin
  if (FMarkMode <> mmNone) and (Changes * [scCaretX, scCaretY] <> []) then
    ApplyMark;
  if scModified in Changes then UpdateTitle;
  if FRuler.Visible and (Changes * [scLeftChar, scCaretX] <> []) then FRuler.Invalidate;
  if Assigned(FOnStatus) then FOnStatus(Self);
end;

{ Runs before SynEdit acts on a mouse button (and so before the caret moves).

  - A plain click drops a mark that came from a mouse selection. Dropping it
    in EditorMouseDown is too late: the caret has moved by then, and the mark
    has stretched to it. A mark set by a command is kept: it follows the
    mouse as it follows the keys.
  - The click that brings otb to the front puts the caret where it landed,
    but selects nothing: the mouse is often still moving when it comes from
    another window. With a command's mark set it leaves the caret alone, so
    the block does not stretch. }
function TEditorFrame.EditorMouseAction(var Info: TSynEditMouseActionInfo;
  HandleAction: TSynEditMouseActionHandler): Boolean;
var
  P: TPoint;
begin
  Result := False;
  if Info.Button <> mbXLeft then Exit;
  // Ctrl+click on a name goes to it (goto_options) on the first click.
  // SynEdit's own link click needs it to have seen Ctrl held first (a key
  // press while it had the focus, or a move of the mouse with Ctrl down),
  // so a click right after pressing Ctrl, or one that also focuses the
  // window, was only a click. Taken here, both press and release: SynEdit
  // then does neither (no second jump, no selection).
  if Info.Dir = cdUp then
  begin
    if not FLinkPress then Exit;
    // the release of a Ctrl+press on a name (Ctrl may be up by now): on the
    // same name, go to it; dragged off it, nothing
    FLinkPress := False;
    P := FEditor.PixelsToLogicalPos(Point(Info.MouseX, Info.MouseY));
    if (P.Y = FLinkPos.Y) and (FEditor.GetWordAtRowCol(P) =
      FEditor.GetWordAtRowCol(FLinkPos)) then
    begin
      FEditor.LogicalCaretXY := FLinkPos;
      EditorLinkClick(Self);
    end;
    Exit(True);
  end;
  if Info.Dir <> cdDown then Exit;
  FLinkPress := False;
  if (Info.Shift * [ssShift, ssAlt, ssCtrl, ssMeta] = [SYNEDIT_LINK_MODIFIER]) and
     (Info.CCount = ccSingle) and (Info.MouseX >= FEditor.Gutter.Width) and
     Assigned(EditorLinkClick) and Assigned(EditorLinkAllowed) and
     (FBuffer <> nil) and not FBuffer.IsLarge then
  begin
    P := FEditor.PixelsToLogicalPos(Point(Info.MouseX, Info.MouseY));
    if (FEditor.GetWordAtRowCol(P) <> '') and EditorLinkAllowed(Self, P.X, P.Y) then
    begin
      FLinkPress := True;
      FLinkPos := P;
      FFocusClick := False;
      Exit(True);
    end;
  end;
  FFocusClick := False;
  // the gutter has its own clicks; Shift extends, Ctrl follows links, Alt selects columns
  if (Info.Shift * [ssShift, ssCtrl, ssAlt] <> []) or
     (Info.MouseX < FEditor.Gutter.Width) then Exit;
  if (FMarkMode <> mmNone) and FMouseMark then
  begin
    FMarkMode := mmNone;
    FMarkFixed := False;
    ClearSelection;
  end;
  if (Info.CCount <> ccSingle) or not AppJustActivated then Exit;
  FFocusClick := True;
  Result := True;
  if FMarkMode <> mmNone then Exit;
  ClearSelection;
  FEditor.CaretXY := Info.NewCaret.LineCharPos;
end;

procedure TEditorFrame.EditorMouseDown(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
begin
  if (Button = mbLeft) and FFocusClick then
  begin
    if FMarkMode = mmNone then FTransientSel := False;
    Exit;
  end;
  if Button = mbLeft then FKeyMarkClick := (FMarkMode <> mmNone) and not FMouseMark;
  if (Button = mbLeft) and (FMarkMode <> mmNone) then
  begin
    FMarkMode := mmNone;
    FEditor.SelectionMode := smNormal;
  end;
  FTransientSel := False;
end;

procedure TEditorFrame.EditorMouseLink(Sender: TObject; X, Y: Integer;
  var AllowMouseLink: Boolean);
begin
  AllowMouseLink := AllowMouseLink and Assigned(EditorLinkAllowed) and
    (FBuffer <> nil) and not FBuffer.IsLarge and EditorLinkAllowed(Self, X, Y);
end;

procedure TEditorFrame.EditorClickLink(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
begin
  if (Button <> mbLeft) or not Assigned(EditorLinkClick) then Exit;
  FEditor.LogicalCaretXY := FEditor.PixelsToLogicalPos(Point(X, Y));
  EditorLinkClick(Self);
end;

{ a right-click on the fold column opens the editor's context menu (with
  Hide / Show Gutter), not SynEdit's own fold menu, which shows nothing
  when there is nothing to fold }
procedure TEditorFrame.UseEditorMenuOnFolds;
var
  A: TSynEditMouseActions;
  I: Integer;
begin
  // SynEdit uses its built-in actions unless told to use the editable
  // copies: those start as the same defaults, and only this one changes
  FEditor.MouseOptions := FEditor.MouseOptions + [emUseMouseActions];
  FEditor.ResetMouseActions;
  A := FEditor.Gutter.CodeFoldPart.MouseActions;
  for I := 0 to A.Count - 1 do
    if A[I].Command = emcCodeFoldContextMenu then A[I].Command := emcContextMenu;
end;

procedure TEditorFrame.EditorContextPopup(Sender: TObject; MousePos: TPoint;
  var Handled: Boolean);
var
  P: TPoint;
begin
  // the gutter's item: on it while it is on, near the left edge while off
  ContextGutter := cgNone;
  if MousePos.X >= 0 then
    if EditorOptions.Gutter then
    begin
      if MousePos.X < FEditor.Gutter.Width then ContextGutter := cgHide;
    end
    else if MousePos.X < Max(ShowGutterReach, FEditor.Gutter.Width) then
      ContextGutter := cgShow;
  // a right-click away from the block puts the caret on what was clicked,
  // so the menu's commands are about that name
  if (MousePos.X >= 0) and (MousePos.X >= FEditor.Gutter.Width) then
  begin
    P := FEditor.PixelsToLogicalPos(MousePos);
    if not (FEditor.SelAvail and
       ((P.Y > FEditor.BlockBegin.Y) or ((P.Y = FEditor.BlockBegin.Y) and (P.X >= FEditor.BlockBegin.X))) and
       ((P.Y < FEditor.BlockEnd.Y) or ((P.Y = FEditor.BlockEnd.Y) and (P.X <= FEditor.BlockEnd.X)))) then
      FEditor.LogicalCaretXY := P;
  end;
end;

procedure TEditorFrame.EditorMouseUp(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
var
  B, E, C: TPoint;
begin
  if (Button = mbLeft) and FFocusClick then
  begin
    FFocusClick := False;
    Exit;
  end;
  // A mouse selection becomes a Brief mark, so the keyboard can extend it
  // and the scrap commands can use it.
  if (Button <> mbLeft) or (FMarkMode <> mmNone) or not FEditor.SelAvail then
    Exit;
  B := FEditor.BlockBegin;
  E := FEditor.BlockEnd;
  C := FEditor.LogicalCaretXY;
  if (C.X = B.X) and (C.Y = B.Y) then
    FAnchor := FEditor.LogicalToPhysicalPos(E)
  else
    FAnchor := FEditor.LogicalToPhysicalPos(B);
  if FEditor.SelectionMode = smColumn then
    FMarkMode := mmColumn
  else
    FMarkMode := mmNonInclusive;
  FMouseMark := not FKeyMarkClick;
  if Assigned(FOnStatus) then FOnStatus(Self);
end;

procedure TEditorFrame.SetSelectionPhys(ABegin, AEnd: TPoint; AMode: TSynSelectionMode);
begin
  // setting BlockBegin resets the active selection mode, so set it last
  FEditor.BlockBegin := FEditor.PhysicalToLogicalPos(ABegin);
  FEditor.BlockEnd := FEditor.PhysicalToLogicalPos(AEnd);
  FEditor.SelectionMode := AMode;
end;

procedure TEditorFrame.ApplyMark;
var
  C, A, B, E: TPoint;
begin
  if FApplyingMark or (FMarkMode = mmNone) or FMarkFixed then Exit;
  FApplyingMark := True;
  try
    C := FEditor.CaretXY;
    A := FAnchor;
    if A.Y > FEditor.Lines.Count then A.Y := Max(1, FEditor.Lines.Count);
    // B = earlier point, E = later point
    if (C.Y < A.Y) or ((C.Y = A.Y) and (C.X < A.X)) then
    begin
      B := C; E := A;
    end
    else
    begin
      B := A; E := C;
    end;
    case FMarkMode of
      mmNonInclusive:
        SetSelectionPhys(B, E, smNormal);
      mmInclusive:
        SetSelectionPhys(B, Point(E.X + 1, E.Y), smNormal);
      mmLine:
        SetSelectionPhys(Point(1, B.Y), Point(1, E.Y), smLine);
      mmColumn:
        SetSelectionPhys(Point(Min(A.X, C.X), B.Y),
          Point(Max(A.X, C.X) + 1, E.Y), smColumn);
    end;
  finally
    FApplyingMark := False;
  end;
end;

procedure TEditorFrame.SetMark(AMode: TMarkMode);
begin
  FTransientSel := False;
  FMarkFixed := False;
  FMouseMark := False;
  FMarkMode := AMode;
  if AMode = mmNone then
    ClearSelection
  else
  begin
    FAnchor := FEditor.CaretXY;
    ApplyMark;
  end;
  if Assigned(FOnStatus) then FOnStatus(Self);
end;

procedure TEditorFrame.SetMarkKeepAnchor(AMode: TMarkMode);
begin
  if FMarkMode = mmNone then
  begin
    SetMark(AMode);
    Exit;
  end;
  FMouseMark := False;
  FMarkMode := AMode;
  ApplyMark;
  if Assigned(FOnStatus) then FOnStatus(Self);
end;

procedure TEditorFrame.EndMarking;
begin
  if FMarkMode = mmNone then Exit;
  ApplyMark;
  FMarkFixed := True;
  FMouseMark := False;
end;

procedure TEditorFrame.ClearSelection;
var
  C: TPoint;
begin
  FApplyingMark := True;
  try
    C := FEditor.LogicalCaretXY;
    FEditor.BlockBegin := C;
    FEditor.BlockEnd := C;
    FEditor.SelectionMode := smNormal;
  finally
    FApplyingMark := False;
  end;
end;

procedure TEditorFrame.SetAnchorLine(Y: Integer);
begin
  FAnchor.Y := Y;
  ApplyMark;
end;

procedure TEditorFrame.HighlightTransient(ABeginLog, AEndLog: TPoint);
begin
  if FMarkMode <> mmNone then Exit;
  FEditor.BlockBegin := ABeginLog;
  FEditor.BlockEnd := AEndLog;
  FEditor.SelectionMode := smNormal;
  FTransientSel := True;
end;

procedure TEditorFrame.DropTransientSelection;
begin
  if FTransientSel and (FMarkMode = mmNone) then
    ClearSelection;
  FTransientSel := False;
end;

procedure TEditorFrame.RememberPosition;
begin
  if FBuffer <> nil then
  begin
    if FBuffer.Folds <> nil then FBuffer.FoldState := FEditor.FoldState;
    // absolute lines, so they stay right when a large file's window moves
    FBuffer.Caret := Point(FEditor.CaretX, FBuffer.WinToAbs(FEditor.CaretY));
    FBuffer.TopLine := FBuffer.WinToAbs(FEditor.TopLine);
  end;
end;

procedure TEditorFrame.ShowBuffer(B: TBuffer);
var
  WasAuto: Boolean;
begin
  if B = FBuffer then Exit;
  RememberPosition;
  FMarkMode := mmNone;
  FMarkFixed := False;
  FTransientSel := False;
  // The line number gutter autosizes when the line count changes. Doing that
  // in the middle of switching text buffers makes SynEdit measure lines with
  // stale data (access violation), so autosize only after the switch.
  WasAuto := FEditor.Gutter.LineNumberPart.AutoSize;
  FEditor.Gutter.LineNumberPart.AutoSize := False;
  try
    FEditor.Highlighter := nil;
    FEditor.ShareTextBufferFrom(B.Master);
    // a large file's only colours (it folds in bigfold.pas)
    FEditor.Highlighter := B.Highlighter;
  finally
    FEditor.Gutter.LineNumberPart.AutoSize := WasAuto;
  end;
  FBuffer := B;
  FMarkPart.Marks := B.Marks;
  FBigFoldPart.Buffer := B;
  UpdateGutter;
  ApplyStoredFolds;
  FEditor.SelectionMode := smNormal;
  FEditor.CaretXY := Point(B.Caret.X, Max(1, B.AbsToWin(B.Caret.Y)));
  FEditor.TopLine := Max(1, B.AbsToWin(B.TopLine));
  ClearSelection;
  UpdateTitle;
  if Assigned(FOnStatus) then FOnStatus(Self);
end;

procedure TEditorFrame.ApplyStoredFolds;
var
  B: TBuffer;
begin
  B := FBuffer;
  // at start-up the languages (and their fold pairs) come later
  if (B = nil) or (B.Folds = nil) or not FoldsReady then Exit;
  if B.FoldState <> '' then
  try
    FEditor.FoldState := B.FoldState;
  except
    // the text changed since: start unfolded
  end;
  // no stored folds fit: fold the way the buffer's fold rules say
  if B.Folds.StatesPending then
  begin
    B.Folds.StatesPending := False;
    try
      ApplyRuleStates(FEditor);
    except
    end;
  end;
end;

procedure TEditorFrame.UpdateTitle;
var
  S: string;
begin
  if FBuffer = nil then
    S := ''
  else
  begin
    S := FBuffer.DisplayName;
    if FBuffer.Modified then S := S + ' *';
  end;
  TitlePanel.Caption := S;
end;

procedure TEditorFrame.SetActive(AValue: Boolean);
begin
  FActive := AValue;
  if FActive then
  begin
    TitlePanel.Color := EditorOptions.ActiveTitleBg;
    TitlePanel.Font.Color := EditorOptions.ActiveTitleFg;
    TitlePanel.Font.Style := [fsBold];
  end
  else
  begin
    TitlePanel.Color := EditorOptions.TitleBg;
    TitlePanel.Font.Color := EditorOptions.TitleFg;
    TitlePanel.Font.Style := [];
  end;
end;

procedure TEditorFrame.ApplyOptions(const O: TEditorOptions);
var
  GBg, GFg: TColor;
begin
  if O.FontName <> '' then FEditor.Font.Name := O.FontName;
  if O.FontSize > 0 then FEditor.Font.Size := O.FontSize;
  FEditor.Font.Pitch := fpFixed;
  if O.TabWidth > 0 then FEditor.TabWidth := O.TabWidth;
  UpdateGutter;
  if O.AutoIndent then
    FEditor.Options := FEditor.Options + [eoAutoIndent]
  else
    FEditor.Options := FEditor.Options - [eoAutoIndent];
  if O.TabsToSpaces then
    FEditor.Options := FEditor.Options + [eoTabsToSpaces]
  else
    FEditor.Options := FEditor.Options - [eoTabsToSpaces];
  FEditor.Color := O.Bg;
  FEditor.Font.Color := O.Fg;
  FEditor.SelectedColor.Background := O.SelBg;
  FEditor.SelectedColor.Foreground := O.SelFg;
  DefaultGutterColors(O.Bg, O.Fg, GBg, GFg);
  if O.GutterBg <> clNone then GBg := O.GutterBg;
  if O.GutterFg <> clNone then GFg := O.GutterFg;
  FEditor.Gutter.Color := GBg;
  FEditor.Gutter.LineNumberPart.MarkupInfo.Background := GBg;
  FEditor.Gutter.LineNumberPart.MarkupInfo.Foreground := GFg;
  FEditor.Gutter.CodeFoldPart.MarkupInfo.Background := GBg;
  FEditor.Gutter.CodeFoldPart.MarkupInfo.Foreground := GFg;
  FBigFoldPart.MarkupInfo.Background := GBg;
  FBigFoldPart.MarkupInfo.Foreground := GFg;
  FEditor.Gutter.MarksPart.MarkupInfo.Background := GBg;
  FEditor.Gutter.ChangesPart.MarkupInfo.Background := GBg;
  FMarkPart.MarkupInfo.Background := GBg;
  FMarkPart.MarkupInfo.Foreground := GFg;
  FMarkPart.Chars := O.GutterScriptChars;
  // a folded line: a quiet frame round its "..." only
  FEditor.FoldedCodeColor.Foreground := O.TitleFg;
  FEditor.FoldedCodeColor.FrameColor := O.TitleFg;
  FEditor.FoldedCodeLineColor.FrameColor := clNone;
  FEditor.FoldedCodeLineColor.Background := clNone;
  FEditor.HighlightAllColor.Background := O.FindBg;
  FEditor.HighlightAllColor.Foreground := O.FindFg;
  FEditor.SetHighlightSearch(O.Highlight, O.HighlightOptions);
  FEditor.PopupMenu := EditorContextMenu;
  // a Ctrl+hover link: the text's own colour, underlined (readable on any scheme)
  FEditor.MouseLinkColor.Foreground := clNone;
  FEditor.MouseLinkColor.Background := clNone;
  FEditor.MouseLinkColor.Style := [fsUnderline];
  FRuler.Color := O.TitleBg;
  FRuler.Font.Assign(FEditor.Font);
  FRuler.Font.Color := O.TitleFg;
  FRuler.Height := FEditor.LineHeight;
  SetActive(FActive);
end;

procedure TEditorFrame.UpdateGutter;
var
  Nums, Fold, Big, Full, Parts, Script: Boolean;
  O: TEditorOptions;
begin
  O := EditorOptions;
  Full := O.Gutter;
  // line numbers are part of the gutter: with it off, there are none
  Nums := O.LineNumbers and Full;
  Parts := Full;
  Fold := (O.FoldGutter or Full) and (FBuffer <> nil) and (FBuffer.Folds <> nil);
  Big := (O.FoldGutter or Full) and (FBuffer <> nil) and FBuffer.IsLarge;
  Script := O.GutterScript and (Full or ((FBuffer <> nil) and (FBuffer.Marks.ShownCount > 0)));
  FEditor.Gutter.Visible := Nums or Fold or Big or Full or Script;
  FEditor.Gutter.LineNumberPart.Visible := Nums;
  FEditor.Gutter.MarksPart.Visible := Parts and O.GutterMarks;
  FEditor.Gutter.ChangesPart.Visible := Parts and O.GutterChanges;
  FEditor.Gutter.SeparatorPart.Visible := Parts and O.GutterSeparator;
  FMarkPart.Visible := Script;
  FEditor.Gutter.CodeFoldPart.Visible := Fold;
  FBigFoldPart.Visible := Big;
  // a large file's numbers are the file's, not the window's
  if (FBuffer <> nil) and FBuffer.IsLarge then
  begin
    FEditor.Gutter.LineNumberPart.OnFormatLineNumber := @BigLineNumber;
    FEditor.Gutter.LineNumberPart.DigitCount := Max(2, Length(IntToStr(FBuffer.TotalLines)));
  end
  else if Assigned(FEditor.Gutter.LineNumberPart.OnFormatLineNumber) then
  begin
    FEditor.Gutter.LineNumberPart.OnFormatLineNumber := nil;
    FEditor.Gutter.LineNumberPart.DigitCount := 2;
  end;
end;

procedure TEditorFrame.BigLineNumber(Sender: TSynGutterLineNumber; ALine: Integer;
  out AText: string; const ALineInfo: TSynEditGutterLineInfo);
var
  N: Int64;
begin
  if (FBuffer = nil) or not FBuffer.IsLarge then
  begin
    AText := Sender.FormatLineNumber(ALine, ALineInfo.ShowDot);
    Exit;
  end;
  N := FBuffer.WinToAbs(ALine);
  if ALineInfo.ShowDot then
    AText := StringOfChar(' ', Sender.DigitCount - 1) + '.'
  else
    AText := Format('%*d', [Sender.DigitCount, N]);
end;

function TEditorFrame.GetRulerVisible: Boolean;
begin
  Result := FRuler.Visible;
end;

procedure TEditorFrame.SetRulerVisible(AValue: Boolean);
begin
  FRuler.Height := FEditor.LineHeight;
  FRuler.Top := TitlePanel.Top + TitlePanel.Height;
  FRuler.Visible := AValue;
end;

{ column ruler above the text: a dot per column, + every 5, the tens digit
  every 10, and the right margin and caret column marked }
procedure TEditorFrame.RulerPaint(Sender: TObject);
var
  C, X, W, X0, Col: Integer;
  S: string;
begin
  with FRuler.Canvas do
  begin
    Brush.Color := FRuler.Color;
    FillRect(0, 0, FRuler.Width, FRuler.Height);
    Font.Assign(FRuler.Font);
    W := FEditor.CharWidth;
    if W <= 0 then Exit;
    // pixel x of the first visible column, gutter included
    X0 := FEditor.ScreenXYToPixels(Point(1, 1)).X;
    C := 0;
    while X0 + C * W < FRuler.Width do
    begin
      Col := FEditor.LeftChar + C;
      X := X0 + C * W;
      if Col mod 10 = 0 then S := IntToStr((Col div 10) mod 10)
      else if Col mod 5 = 0 then S := '+'
      else S := '.';
      if Col = EditorOptions.RightMargin then S := '|';
      if Col = FEditor.CaretX then
      begin
        Brush.Color := Font.Color;
        FillRect(X, 0, X + W, FRuler.Height);
        Font.Color := FRuler.Color;
        TextOut(X, 0, S);
        Font.Color := FRuler.Font.Color;
        Brush.Color := FRuler.Color;
      end
      else
      begin
        Brush.Style := bsClear;
        TextOut(X, 0, S);
        Brush.Style := bsSolid;
      end;
      Inc(C);
    end;
  end;
end;

initialization
  with EditorOptions do
  begin
    // Classic Brief colours: light grey on blue
    FontName := 'Monospace';
    FontSize := 11;
    TabWidth := 4;
    LineNumbers := False;
    AutoIndent := True;
    TabsToSpaces := False;
    Bg := TColor($AA0000);        // BGR: dark blue
    Fg := TColor($E0E0E0);
    SelBg := TColor($AAAA00);     // cyan
    SelFg := clBlack;
    TitleBg := TColor($550000);
    TitleFg := TColor($C0C0C0);
    ActiveTitleBg := TColor($AAAA00);
    ActiveTitleFg := clBlack;
    FindBg := TColor($00A5FF);    // orange
    FindFg := clBlack;
    RightMargin := 180;
    PersistentBlocks := True;
    FoldGutter := True;
    Gutter := False;
    GutterMarks := True;
    GutterChanges := True;
    GutterSeparator := True;
    GutterScript := True;
    GutterScriptChars := 2;
    GutterBg := clNone;
    GutterFg := clNone;
    Highlight := '';
    HighlightOptions := [];
  end;

end.
