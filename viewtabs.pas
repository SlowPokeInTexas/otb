unit viewtabs;

{ Views and the tab strip that shows them, for the panes beside the
  editing windows: the message pane along the bottom (Messages, Errors,
  Console, Find) and the side pane on the left (Project). A pane holds a
  set of views; each view is a tab on the pane's strip and a control shown
  while its tab is the current one.

  A view is open (it has a tab) or closed (it has none, and can be opened
  again): the user closes one with the x on its tab (or a middle click),
  commands with view_close, scripts with view.close. A right click on the
  strip lists every view of the pane, open or not, to open or close one.

  Built-in views are made by their panes. Scripts and plugins add their own
  (view.define): a text view (lines) or a tree view (items, children made
  when first expanded), with callbacks for activating an entry, expanding an
  item, a right-click menu, refreshing, opening and closing. The callbacks
  are run by OnScriptViewEvent (luaapi), so this unit knows nothing of Lua.

  The strip is painted here, not built of buttons: tabs wrap onto more rows
  when the pane is narrow (the side pane), and the pane's own buttons
  (actions: collapse, clear, refresh) sit at the right of the first row. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, Math, Types, Controls, Graphics, StdCtrls, ComCtrls, Menus,
  Forms, ExtCtrls, LCLType, LCLIntf;

type
  TViewHost = (vhBottom, vhLeft);
  TViewKind = (vkBuiltin, vkText, vkTree);

  TPaneView = class;
  TViewTabs = class;

  TViewNotify = procedure(V: TPaneView) of object;

  { one view: a tab and its content }
  TPaneView = class
  public
    Id: string;               // unique across panes: 'messages', 'project', 'docker'
    Title: string;
    Hint: string;
    Kind: TViewKind;
    Owner: string;            // the plugin that made it ('' none, or a script)
    Closable: Boolean;
    Open: Boolean;            // has a tab
    Content: TWinControl;     // shown while the tab is current
    Unseen: Integer;          // entries added while it could not be seen
    Alert: Boolean;           // Unseen shows in red (errors)
    MenuCaptions: TStringList;   // a script view's right-click menu
    Pane: TViewTabs;
    { the content became visible or hidden (the outline stops working while
      it cannot be seen) }
    OnShown: procedure(V: TPaneView; AShown: Boolean) of object;
    Shown: Boolean;
    constructor Create(const AId, ATitle: string; AKind: TViewKind);
    destructor Destroy; override;
    function Script: Boolean;
  end;

  TTabAction = record
    Caption, Hint: string;
    OnClick: TNotifyEvent;
    Visible: Boolean;
  end;

  { the strip; it owns the views of its pane and shows the current one's
    content in ContentParent }
  TViewTabs = class(TCustomControl)
  private
    FViews: TList;            // TPaneView, in tab order
    FActive: TPaneView;
    FContentParent: TWinControl;
    FContentShown: Boolean;
    FActions: array of TTabAction;
    FTabRects: array of TRect;     // per view (empty when closed)
    FCloseRects: array of TRect;
    FActionRects: array of TRect;
    FHover: Integer;           // view index under the mouse (-1 none)
    FHoverClose: Boolean;
    FHoverAction: Integer;
    FPopup: TPopupMenu;
    FLayoutWidth: Integer;
    FOnChange: TNotifyEvent;
    FOnTabClick: TViewNotify;
    FOnClosed: TViewNotify;
    FOnOpened: TViewNotify;
    FOnPopulate: TNotifyEvent;
    function RowHeight: Integer;
    function TabWidth(V: TPaneView): Integer;
    function TabCaption(V: TPaneView): string;
    procedure Layout;
    procedure UpdateContent;
    procedure PopupClick(Sender: TObject);
    procedure SetContentShown(AValue: Boolean);
  protected
    procedure Paint; override;
    procedure Resize; override;
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer); override;
    procedure MouseMove(Shift: TShiftState; X, Y: Integer); override;
    procedure MouseLeave; override;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    { adds V (the strip owns it from now on); Open says whether it has a tab }
    procedure AddView(V: TPaneView);
    { removes and frees a view (its content too, when FreeContent) }
    procedure RemoveView(V: TPaneView; FreeContent: Boolean);
    function Find(const Id: string): TPaneView;
    function Count: Integer;
    function View(I: Integer): TPaneView;
    function OpenCount: Integer;
    { gives V a tab and makes it the current one }
    procedure OpenView(V: TPaneView);
    { takes V's tab away; the next open tab becomes current }
    procedure CloseView(V: TPaneView);
    procedure SetActive(V: TPaneView);
    { the action buttons at the right of the first row }
    function AddAction(const ACaption, AHint: string; AOnClick: TNotifyEvent): Integer;
    procedure ChangeAction(I: Integer; const ACaption, AHint: string; AVisible: Boolean = True);
    { the caption, unseen count or colours changed }
    procedure Changed;
    { the ids of the closed views, comma separated (for the pane's state) }
    function ClosedIds: string;
    property Active: TPaneView read FActive write SetActive;
    property ContentParent: TWinControl read FContentParent write FContentParent;
    { the pane is open: the current view's content shows }
    property ContentShown: Boolean read FContentShown write SetContentShown;
    { a tab was opened, closed or made current (the pane saves its state) }
    property OnChange: TNotifyEvent read FOnChange write FOnChange;
    { a tab was clicked (the pane opens if collapsed) }
    property OnTabClick: TViewNotify read FOnTabClick write FOnTabClick;
    property OnClosed: TViewNotify read FOnClosed write FOnClosed;
    property OnOpened: TViewNotify read FOnOpened write FOnOpened;
    { before the right-click menu: views made on demand get made }
    property OnPopulate: TNotifyEvent read FOnPopulate write FOnPopulate;
  end;

  { a pane of views (the message pane, the side pane): its strip, the
    views' contents below it, and what both panes do alike }
  TViewPane = class(TPanel)
  protected
    FStrip: TViewTabs;
    FSavedClosed: TStringList;   // ids closed when the state was saved
    FSavedActive: string;
    function GetPaneCollapsed: Boolean; virtual; abstract;
    procedure SetPaneCollapsed(AValue: Boolean); virtual; abstract;
    procedure StripChange(Sender: TObject); virtual;
    procedure StripTabClick(V: TPaneView); virtual;
    { the saved state's view part: 'closed=a,b' and 'active=x' words }
    procedure LoadViewWords(W: TStrings);
    function ViewWords: string;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    procedure SaveState; virtual; abstract;
    { opens the pane on V (giving V its tab again if it was closed);
      AFocus: and moves the keyboard there }
    procedure ShowView(V: TPaneView; AFocus: Boolean); virtual;
    procedure CloseView(V: TPaneView);
    { a script's view, closed or current as the saved state had it }
    procedure AddScriptView(V: TPaneView);
    { the scripts' views go (a reload: the plugins make them again) }
    procedure RemoveScriptViews;
    { one script view goes; whether it was closed is kept for when a view
      of its id comes again }
    procedure DropView(V: TPaneView);
    property Strip: TViewTabs read FStrip;
    property PaneCollapsed: Boolean read GetPaneCollapsed write SetPaneCollapsed;
  end;

  { a script's text view: read-only lines; Enter or a double click
    activates the caret's line }
  TTextContent = class(TMemo)
  private
    FView: TPaneView;
    procedure DoDblClick(Sender: TObject);
    procedure DoKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure ContentContextPopup(Sender: TObject; MousePos: TPoint; var Handled: Boolean);
    procedure MenuClick(Sender: TObject);
  public
    constructor CreateFor(AOwner: TComponent; V: TPaneView);
    { the 1-based line of the caret }
    function CaretLine: Integer;
  end;

  { an item of a tree view }
  TTreeItem = class
    Id, Hint: string;
    Lazy: Boolean;            // its children come from on_expand, once
  end;

  { a script's tree view }
  TTreeContent = class(TTreeView)
  private
    FView: TPaneView;
    procedure DoDblClick(Sender: TObject);
    procedure DoKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure DoExpanding(Sender: TObject; Node: TTreeNode; var AllowExpansion: Boolean);
    procedure DoDeletion(Sender: TObject; Node: TTreeNode);
    procedure ContentContextPopup(Sender: TObject; MousePos: TPoint; var Handled: Boolean);
    procedure MenuClick(Sender: TObject);
  public
    constructor CreateFor(AOwner: TComponent; V: TPaneView);
    { a node for an item; Lazy: an expander, children asked for later }
    function AddItem(AParent: TTreeNode; const AText, AId, AHint: string; Lazy: Boolean): TTreeNode;
    function FindItem(const AId: string): TTreeNode;
    function ItemId(N: TTreeNode): string;
  end;

  { what a script view asks of its script: Event 'activate' (Item: the
    entry's id, or for text the line's text with Line its number),
    'expand' (Node: the tree node to fill), 'menu' (Line: the entry's
    index in MenuCaptions, Item: the selected entry), 'refresh', 'open',
    'close' }
  TScriptViewEvent = procedure(V: TPaneView; const Event, Item: string;
    Line: Integer; Node: TTreeNode);

var
  OnScriptViewEvent: TScriptViewEvent = nil;

var
  { the panes (set by them) }
  ViewPanes: array[TViewHost] of TViewPane = (nil, nil);

{ every view of both panes, by id; nil when none }
function FindView(const Id: string): TPaneView;

function ViewHostName(H: TViewHost): string;
function ViewHostFromName(const S: string; out H: TViewHost): Boolean;
{ the pane of a view }
function HostOf(V: TPaneView): TViewHost;

implementation

const
  PadX = 8;
  CloseW = 14;
  Gap = 2;

function ViewHostName(H: TViewHost): string;
begin
  if H = vhLeft then Result := 'left' else Result := 'bottom';
end;

function ViewHostFromName(const S: string; out H: TViewHost): Boolean;
begin
  Result := True;
  if SameText(S, 'left') or SameText(S, 'side') then H := vhLeft
  else if SameText(S, 'bottom') or SameText(S, 'messages') then H := vhBottom
  else
  begin
    H := vhBottom;
    Result := False;
  end;
end;

function FindView(const Id: string): TPaneView;
var
  H: TViewHost;
begin
  Result := nil;
  for H := Low(TViewHost) to High(TViewHost) do
    if ViewPanes[H] <> nil then
    begin
      Result := ViewPanes[H].Strip.Find(Id);
      if Result <> nil then Exit;
    end;
end;

function HostOf(V: TPaneView): TViewHost;
begin
  if (V <> nil) and (ViewPanes[vhLeft] <> nil) and (V.Pane = ViewPanes[vhLeft].Strip) then
    Result := vhLeft
  else
    Result := vhBottom;
end;

{ TViewPane }

constructor TViewPane.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  FSavedClosed := TStringList.Create;
  FSavedClosed.CaseSensitive := False;
  FStrip := TViewTabs.Create(Self);
  FStrip.Align := alTop;
  FStrip.ContentParent := Self;
  FStrip.OnChange := @StripChange;
  FStrip.OnTabClick := @StripTabClick;
end;

destructor TViewPane.Destroy;
begin
  FSavedClosed.Free;
  inherited Destroy;
end;

procedure TViewPane.StripChange(Sender: TObject);
begin
  SaveState;
end;

procedure TViewPane.StripTabClick(V: TPaneView);
begin
  PaneCollapsed := False;
end;

procedure TViewPane.ShowView(V: TPaneView; AFocus: Boolean);
begin
  if V = nil then Exit;
  PaneCollapsed := False;
  FStrip.OpenView(V);
  if AFocus and (V.Content <> nil) and V.Content.CanFocus then V.Content.SetFocus;
end;

procedure TViewPane.CloseView(V: TPaneView);
begin
  FStrip.CloseView(V);
end;

procedure TViewPane.AddScriptView(V: TPaneView);
begin
  if FSavedClosed.IndexOf(V.Id) >= 0 then V.Open := False;
  FStrip.AddView(V);
  if V.Open and SameText(V.Id, FSavedActive) then FStrip.Active := V;
end;

procedure TViewPane.DropView(V: TPaneView);
var
  J: Integer;
begin
  J := FSavedClosed.IndexOf(V.Id);
  if not V.Open and (J < 0) then FSavedClosed.Add(V.Id)
  else if V.Open and (J >= 0) then FSavedClosed.Delete(J);
  if FStrip.Active = V then FSavedActive := V.Id;
  FStrip.RemoveView(V, True);
end;

procedure TViewPane.RemoveScriptViews;
var
  I: Integer;
  V: TPaneView;
  Act: string;
begin
  // what the state says of them stays for when they come back
  if FStrip.Active <> nil then Act := FStrip.Active.Id else Act := '';
  for I := FStrip.Count - 1 downto 0 do
  begin
    V := FStrip.View(I);
    if V.Script then DropView(V);
  end;
  if Act <> '' then FSavedActive := Act;
end;

procedure TViewPane.LoadViewWords(W: TStrings);
var
  I, J: Integer;
  S: string;
  V: TPaneView;
begin
  for I := 0 to W.Count - 1 do
  begin
    S := W[I];
    if Copy(S, 1, 7) = 'closed=' then
    begin
      FSavedClosed.CommaText := Copy(S, 8, MaxInt);
      for J := 0 to FSavedClosed.Count - 1 do
      begin
        V := FStrip.Find(FSavedClosed[J]);
        if (V <> nil) and V.Closable then FStrip.CloseView(V);
      end;
    end
    else if Copy(S, 1, 7) = 'active=' then
    begin
      FSavedActive := Copy(S, 8, MaxInt);
      V := FStrip.Find(FSavedActive);
      if (V <> nil) and V.Open then FStrip.Active := V;
    end;
  end;
end;

{ closed= has the closed views, and those of scripts not made yet }
function TViewPane.ViewWords: string;
var
  L: TStringList;
  I: Integer;
  V: TPaneView;
begin
  L := TStringList.Create;
  try
    L.CaseSensitive := False;
    for I := 0 to FSavedClosed.Count - 1 do
      if FStrip.Find(FSavedClosed[I]) = nil then L.Add(FSavedClosed[I]);
    for I := 0 to FStrip.Count - 1 do
    begin
      V := FStrip.View(I);
      if not V.Open then L.Add(V.Id);
    end;
    Result := ' closed=' + StringReplace(L.CommaText, ' ', '', [rfReplaceAll]);
    if FStrip.Active <> nil then Result := Result + ' active=' + FStrip.Active.Id;
  finally
    L.Free;
  end;
end;

procedure Fire(V: TPaneView; const Event, Item: string; Line: Integer; Node: TTreeNode);
begin
  if (V <> nil) and V.Script and Assigned(OnScriptViewEvent) then
    OnScriptViewEvent(V, Event, Item, Line, Node);
end;

{ the right-click menu of a script view, entries calling Click }
function ScriptMenu(V: TPaneView; AOwner: TComponent; Click: TNotifyEvent): TPopupMenu;
var
  I: Integer;
  M: TMenuItem;
begin
  Result := TPopupMenu.Create(AOwner);
  for I := 0 to V.MenuCaptions.Count - 1 do
  begin
    M := TMenuItem.Create(Result);
    M.Caption := V.MenuCaptions[I];
    M.Tag := I;
    M.OnClick := Click;
    Result.Items.Add(M);
  end;
end;

{ TPaneView }

constructor TPaneView.Create(const AId, ATitle: string; AKind: TViewKind);
begin
  inherited Create;
  Id := AId;
  Title := ATitle;
  Kind := AKind;
  Closable := True;
  Open := True;
  MenuCaptions := TStringList.Create;
end;

destructor TPaneView.Destroy;
begin
  MenuCaptions.Free;
  inherited Destroy;
end;

function TPaneView.Script: Boolean;
begin
  Result := Kind <> vkBuiltin;
end;

{ TViewTabs }

constructor TViewTabs.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  FViews := TList.Create;
  FHover := -1;
  FHoverAction := -1;
  ShowHint := True;
  Height := RowHeight;
  Color := clBtnFace;
  FPopup := TPopupMenu.Create(Self);
end;

destructor TViewTabs.Destroy;
var
  I: Integer;
begin
  for I := 0 to FViews.Count - 1 do TPaneView(FViews[I]).Free;
  FViews.Free;
  inherited Destroy;
end;

function TViewTabs.RowHeight: Integer;
begin
  Result := 24;
end;

function TViewTabs.Count: Integer;
begin
  Result := FViews.Count;
end;

function TViewTabs.View(I: Integer): TPaneView;
begin
  Result := TPaneView(FViews[I]);
end;

function TViewTabs.OpenCount: Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to Count - 1 do
    if View(I).Open then Inc(Result);
end;

function TViewTabs.Find(const Id: string): TPaneView;
var
  I: Integer;
begin
  for I := 0 to Count - 1 do
    if SameText(View(I).Id, Id) then Exit(View(I));
  Result := nil;
end;

procedure TViewTabs.AddView(V: TPaneView);
begin
  V.Pane := Self;
  FViews.Add(V);
  if V.Content <> nil then
  begin
    V.Content.Visible := False;
    if (FContentParent <> nil) and (V.Content.Parent = nil) then
    begin
      V.Content.Parent := FContentParent;
      V.Content.Align := alClient;
    end;
  end;
  if (FActive = nil) and V.Open then FActive := V;
  Changed;
  UpdateContent;
end;

procedure TViewTabs.RemoveView(V: TPaneView; FreeContent: Boolean);
var
  I: Integer;
begin
  I := FViews.IndexOf(V);
  if I < 0 then Exit;
  if V.Shown and Assigned(V.OnShown) then V.OnShown(V, False);
  FViews.Delete(I);
  if FActive = V then
  begin
    FActive := nil;
    for I := 0 to Count - 1 do
      if View(I).Open then
      begin
        FActive := View(I);
        Break;
      end;
  end;
  if FreeContent then V.Content.Free;
  V.Free;
  Changed;
  UpdateContent;
  if Assigned(FOnChange) then FOnChange(Self);
end;

procedure TViewTabs.OpenView(V: TPaneView);
var
  WasOpen: Boolean;
begin
  if V = nil then Exit;
  WasOpen := V.Open;
  V.Open := True;
  FActive := V;
  V.Unseen := 0;
  Changed;
  UpdateContent;
  if not WasOpen then
  begin
    if Assigned(FOnOpened) then FOnOpened(V);
    Fire(V, 'open', '', 0, nil);
  end;
  if Assigned(FOnChange) then FOnChange(Self);
end;

procedure TViewTabs.CloseView(V: TPaneView);
var
  I, J: Integer;
begin
  if (V = nil) or not V.Open then Exit;
  V.Open := False;
  if FActive = V then
  begin
    // the next open tab to the right, else to the left
    FActive := nil;
    I := FViews.IndexOf(V);
    for J := I + 1 to Count - 1 do
      if View(J).Open then
      begin
        FActive := View(J);
        Break;
      end;
    if FActive = nil then
      for J := I - 1 downto 0 do
        if View(J).Open then
        begin
          FActive := View(J);
          Break;
        end;
  end;
  Changed;
  UpdateContent;
  if Assigned(FOnClosed) then FOnClosed(V);
  Fire(V, 'close', '', 0, nil);
  if Assigned(FOnChange) then FOnChange(Self);
end;

procedure TViewTabs.SetActive(V: TPaneView);
begin
  if (V = nil) or (V = FActive) then Exit;
  if not V.Open then
  begin
    OpenView(V);
    Exit;
  end;
  FActive := V;
  V.Unseen := 0;
  Changed;
  UpdateContent;
  if Assigned(FOnChange) then FOnChange(Self);
end;

procedure TViewTabs.SetContentShown(AValue: Boolean);
begin
  if FContentShown = AValue then Exit;
  FContentShown := AValue;
  if AValue and (FActive <> nil) then FActive.Unseen := 0;
  UpdateContent;
  Changed;
end;

{ the current view's content shows (while the pane is open), no other }
procedure TViewTabs.UpdateContent;
var
  I: Integer;
  V: TPaneView;
  S: Boolean;
begin
  // hide first, then show: two alClient controls never share the pane
  for I := 0 to Count - 1 do
  begin
    V := View(I);
    S := FContentShown and (V = FActive) and V.Open;
    if not S and (V.Content <> nil) then V.Content.Visible := False;
  end;
  for I := 0 to Count - 1 do
  begin
    V := View(I);
    S := FContentShown and (V = FActive) and V.Open;
    if S and (V.Content <> nil) then V.Content.Visible := True;
    if S <> V.Shown then
    begin
      V.Shown := S;
      if Assigned(V.OnShown) then V.OnShown(V, S);
    end;
  end;
end;

function TViewTabs.AddAction(const ACaption, AHint: string; AOnClick: TNotifyEvent): Integer;
begin
  Result := Length(FActions);
  SetLength(FActions, Result + 1);
  FActions[Result].Caption := ACaption;
  FActions[Result].Hint := AHint;
  FActions[Result].OnClick := AOnClick;
  FActions[Result].Visible := True;
  Changed;
end;

procedure TViewTabs.ChangeAction(I: Integer; const ACaption, AHint: string; AVisible: Boolean);
begin
  if (I < 0) or (I > High(FActions)) then Exit;
  FActions[I].Caption := ACaption;
  FActions[I].Hint := AHint;
  FActions[I].Visible := AVisible;
  Changed;
end;

function TViewTabs.ClosedIds: string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to Count - 1 do
    if not View(I).Open then
    begin
      if Result <> '' then Result := Result + ',';
      Result := Result + View(I).Id;
    end;
end;

function TViewTabs.TabCaption(V: TPaneView): string;
begin
  Result := V.Title;
  if V.Unseen > 0 then Result := Result + Format(' (%d)', [V.Unseen]);
end;

function TViewTabs.TabWidth(V: TPaneView): Integer;
begin
  Canvas.Font := Font;
  Canvas.Font.Style := [fsBold];   // the widest it is drawn
  Result := PadX + Canvas.TextWidth(TabCaption(V)) + PadX;
  if V.Closable then Inc(Result, CloseW);
end;

{ where each tab and action goes: rows from the left, wrapping; the actions
  at the right of the first row. Sets the height. }
procedure TViewTabs.Layout;
var
  I, X, Y, W, ActW, Right, H, NewH: Integer;
  V: TPaneView;
begin
  H := RowHeight;
  SetLength(FTabRects, Count);
  SetLength(FCloseRects, Count);
  SetLength(FActionRects, Length(FActions));
  Canvas.Font := Font;
  // the actions, from the right
  X := ClientWidth;
  for I := High(FActions) downto 0 do
  begin
    if not FActions[I].Visible then
    begin
      FActionRects[I] := Rect(0, 0, 0, 0);
      Continue;
    end;
    W := Max(24, Canvas.TextWidth(FActions[I].Caption) + 12);
    FActionRects[I] := Rect(X - W, 0, X, H);
    Dec(X, W);
  end;
  ActW := ClientWidth - X;
  X := 0;
  Y := 0;
  for I := 0 to Count - 1 do
  begin
    V := View(I);
    if not V.Open then
    begin
      FTabRects[I] := Rect(0, 0, 0, 0);
      FCloseRects[I] := Rect(0, 0, 0, 0);
      Continue;
    end;
    W := TabWidth(V);
    if Y = 0 then Right := ClientWidth - ActW else Right := ClientWidth;
    if (X > 0) and (X + W > Right) then
    begin
      X := 0;
      Inc(Y, H);
    end;
    FTabRects[I] := Rect(X, Y, X + W, Y + H);
    if V.Closable then
      FCloseRects[I] := Rect(X + W - CloseW - 4, Y + (H - CloseW) div 2,
        X + W - 4, Y + (H - CloseW) div 2 + CloseW)
    else
      FCloseRects[I] := Rect(0, 0, 0, 0);
    Inc(X, W + Gap);
  end;
  NewH := Y + H;
  FLayoutWidth := ClientWidth;
  if Height <> NewH then Height := NewH;
end;

procedure TViewTabs.Changed;
begin
  if HandleAllocated then Layout;
  Invalidate;
end;

procedure TViewTabs.Resize;
begin
  inherited Resize;
  if FLayoutWidth <> ClientWidth then
  begin
    Layout;
    Invalidate;
  end;
end;

procedure TViewTabs.Paint;
var
  I, TY: Integer;
  V: TPaneView;
  R: TRect;
  S: string;
begin
  if FLayoutWidth <> ClientWidth then Layout;
  Canvas.Brush.Color := Color;
  Canvas.FillRect(ClientRect);
  Canvas.Brush.Style := bsClear;
  for I := 0 to Count - 1 do
  begin
    V := View(I);
    if not V.Open then Continue;
    R := FTabRects[I];
    Canvas.Font := Font;
    if V = FActive then
    begin
      if FContentShown then Canvas.Font.Style := [fsBold, fsUnderline]
      else Canvas.Font.Style := [fsBold];
    end
    else if V.Alert and (V.Unseen > 0) then Canvas.Font.Style := [fsBold];
    if V.Alert and (V.Unseen > 0) then Canvas.Font.Color := clRed
    else Canvas.Font.Color := clBtnText;
    if I = FHover then
    begin
      Canvas.Brush.Style := bsSolid;
      Canvas.Brush.Color := clBtnHighlight;
      Canvas.FillRect(R);
      Canvas.Brush.Style := bsClear;
    end;
    if V = FActive then
    begin
      Canvas.Pen.Color := clBtnShadow;
      Canvas.Rectangle(R);
    end;
    S := TabCaption(V);
    TY := R.Top + (R.Bottom - R.Top - Canvas.TextHeight(S)) div 2;
    Canvas.TextOut(R.Left + PadX, TY, S);
    if V.Closable then
    begin
      R := FCloseRects[I];
      Canvas.Font.Style := [];
      if (I = FHover) and FHoverClose then Canvas.Font.Color := clRed
      else Canvas.Font.Color := clGrayText;
      S := #$C3#$97;   // ×
      Canvas.TextOut(R.Left + (CloseW - Canvas.TextWidth(S)) div 2,
        R.Top + (CloseW - Canvas.TextHeight(S)) div 2, S);
    end;
  end;
  Canvas.Font := Font;
  Canvas.Font.Color := clBtnText;
  for I := 0 to High(FActions) do
  begin
    if not FActions[I].Visible then Continue;
    R := FActionRects[I];
    if I = FHoverAction then
    begin
      Canvas.Brush.Style := bsSolid;
      Canvas.Brush.Color := clBtnHighlight;
      Canvas.FillRect(R);
      Canvas.Brush.Style := bsClear;
    end;
    S := FActions[I].Caption;
    Canvas.TextOut(R.Left + (R.Right - R.Left - Canvas.TextWidth(S)) div 2,
      R.Top + (R.Bottom - R.Top - Canvas.TextHeight(S)) div 2, S);
  end;
end;

procedure TViewTabs.MouseMove(Shift: TShiftState; X, Y: Integer);
var
  I, NewHover, NewAction: Integer;
  NewClose: Boolean;
  H: string;
begin
  inherited MouseMove(Shift, X, Y);
  NewHover := -1;
  NewClose := False;
  NewAction := -1;
  for I := 0 to High(FTabRects) do
    if (I < Count) and View(I).Open and PtInRect(FTabRects[I], Point(X, Y)) then
    begin
      NewHover := I;
      NewClose := PtInRect(FCloseRects[I], Point(X, Y));
    end;
  for I := 0 to High(FActionRects) do
    if FActions[I].Visible and PtInRect(FActionRects[I], Point(X, Y)) then NewAction := I;
  if (NewHover <> FHover) or (NewClose <> FHoverClose) or (NewAction <> FHoverAction) then
  begin
    FHover := NewHover;
    FHoverClose := NewClose;
    FHoverAction := NewAction;
    if FHoverAction >= 0 then H := FActions[FHoverAction].Hint
    else if (FHover >= 0) and FHoverClose then H := 'Close ' + View(FHover).Title +
      ' (reopen it from the right-click menu)'
    else if FHover >= 0 then
    begin
      H := View(FHover).Hint;
      if H = '' then H := View(FHover).Title;
    end
    else H := 'Right-click: open or close a tab';
    if H <> Hint then
    begin
      Application.CancelHint;
      Hint := H;
    end;
    Invalidate;
  end;
end;

procedure TViewTabs.MouseLeave;
begin
  inherited MouseLeave;
  FHover := -1;
  FHoverAction := -1;
  FHoverClose := False;
  Invalidate;
end;

procedure TViewTabs.MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
var
  I: Integer;
  V: TPaneView;
  M: TMenuItem;
  P: TPoint;
begin
  inherited MouseDown(Button, Shift, X, Y);
  for I := 0 to High(FActionRects) do
    if FActions[I].Visible and PtInRect(FActionRects[I], Point(X, Y)) then
    begin
      if (Button = mbLeft) and Assigned(FActions[I].OnClick) then FActions[I].OnClick(Self);
      Exit;
    end;
  V := nil;
  for I := 0 to Count - 1 do
    if View(I).Open and PtInRect(FTabRects[I], Point(X, Y)) then
    begin
      V := View(I);
      if (Button = mbLeft) and V.Closable and PtInRect(FCloseRects[I], Point(X, Y)) then
      begin
        CloseView(V);
        Exit;
      end;
      Break;
    end;
  if Button = mbMiddle then
  begin
    if (V <> nil) and V.Closable then CloseView(V);
    Exit;
  end;
  if Button = mbRight then
  begin
    // every view of the pane: checked ones have a tab
    if Assigned(FOnPopulate) then FOnPopulate(Self);
    FPopup.Items.Clear;
    for I := 0 to Count - 1 do
    begin
      M := TMenuItem.Create(FPopup);
      M.Caption := View(I).Title;
      M.Checked := View(I).Open;
      M.Enabled := View(I).Closable or not View(I).Open;
      M.Tag := I;
      M.OnClick := @PopupClick;
      FPopup.Items.Add(M);
    end;
    P := ClientToScreen(Point(X, Y));
    FPopup.PopUp(P.X, P.Y);
    Exit;
  end;
  if (Button = mbLeft) and (V <> nil) then
  begin
    SetActive(V);
    if Assigned(FOnTabClick) then FOnTabClick(V);
  end;
end;

procedure TViewTabs.PopupClick(Sender: TObject);
var
  I: Integer;
  V: TPaneView;
begin
  I := TMenuItem(Sender).Tag;
  if (I < 0) or (I >= Count) then Exit;
  V := View(I);
  if V.Open then CloseView(V)
  else
  begin
    OpenView(V);
    if Assigned(FOnTabClick) then FOnTabClick(V);
  end;
end;

{ TTextContent }

constructor TTextContent.CreateFor(AOwner: TComponent; V: TPaneView);
begin
  inherited Create(AOwner);
  FView := V;
  ReadOnly := True;
  WordWrap := False;
  ScrollBars := ssAutoBoth;
  BorderStyle := bsNone;
  BorderSpacing.Left := 4;
  {$IFDEF WINDOWS}
  Font.Name := 'Consolas';
  {$ELSE}
  Font.Name := 'Monospace';
  {$ENDIF}
  OnDblClick := @DoDblClick;
  OnKeyDown := @DoKeyDown;
  OnContextPopup := @ContentContextPopup;
end;

function TTextContent.CaretLine: Integer;
begin
  Result := CaretPos.Y + 1;
end;

procedure TTextContent.DoDblClick(Sender: TObject);
var
  N: Integer;
begin
  N := CaretLine;
  if (N >= 1) and (N <= Lines.Count) then Fire(FView, 'activate', Lines[N - 1], N, nil);
end;

procedure TTextContent.DoKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if Key = VK_RETURN then
  begin
    Key := 0;
    DoDblClick(Self);
  end;
end;

procedure TTextContent.ContentContextPopup(Sender: TObject; MousePos: TPoint; var Handled: Boolean);
var
  P: TPoint;
begin
  if FView.MenuCaptions.Count = 0 then Exit;
  Handled := True;
  PopupMenu.Free;
  PopupMenu := ScriptMenu(FView, Self, @MenuClick);
  P := ClientToScreen(MousePos);
  PopupMenu.PopUp(P.X, P.Y);
end;

procedure TTextContent.MenuClick(Sender: TObject);
var
  N: Integer;
  S: string;
begin
  N := CaretLine;
  if (N >= 1) and (N <= Lines.Count) then S := Lines[N - 1] else S := '';
  Fire(FView, 'menu', S, TMenuItem(Sender).Tag, nil);
end;

{ TTreeContent }

constructor TTreeContent.CreateFor(AOwner: TComponent; V: TPaneView);
begin
  inherited Create(AOwner);
  FView := V;
  ReadOnly := True;
  RowSelect := True;
  ShowRoot := True;
  HideSelection := False;
  ToolTips := True;
  BorderStyle := bsNone;
  ScrollBars := ssAutoBoth;
  OnDblClick := @DoDblClick;
  OnKeyDown := @DoKeyDown;
  OnExpanding := @DoExpanding;
  OnDeletion := @DoDeletion;
  OnContextPopup := @ContentContextPopup;
end;

function TTreeContent.AddItem(AParent: TTreeNode; const AText, AId, AHint: string;
  Lazy: Boolean): TTreeNode;
var
  D: TTreeItem;
begin
  D := TTreeItem.Create;
  D.Id := AId;
  D.Hint := AHint;
  D.Lazy := Lazy;
  Result := Items.AddChildObject(AParent, AText, D);
  // an expander until on_expand gives the children
  if Lazy then Items.AddChild(Result, '');
end;

function TTreeContent.ItemId(N: TTreeNode): string;
begin
  if (N <> nil) and (N.Data <> nil) then Result := TTreeItem(N.Data).Id else Result := '';
end;

function TTreeContent.FindItem(const AId: string): TTreeNode;
var
  N: TTreeNode;
begin
  N := Items.GetFirstNode;
  while N <> nil do
  begin
    if ItemId(N) = AId then Exit(N);
    N := N.GetNext;
  end;
  Result := nil;
end;

procedure TTreeContent.DoDblClick(Sender: TObject);
begin
  if Selected <> nil then Fire(FView, 'activate', ItemId(Selected), 0, Selected);
end;

procedure TTreeContent.DoKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if (Key = VK_RETURN) and (Selected <> nil) then
  begin
    Key := 0;
    DoDblClick(Self);
  end;
end;

procedure TTreeContent.DoExpanding(Sender: TObject; Node: TTreeNode; var AllowExpansion: Boolean);
var
  D: TTreeItem;
begin
  D := TTreeItem(Node.Data);
  if (D = nil) or not D.Lazy then Exit;
  D.Lazy := False;
  Items.BeginUpdate;
  try
    Node.DeleteChildren;
    Fire(FView, 'expand', D.Id, 0, Node);
  finally
    Items.EndUpdate;
  end;
  AllowExpansion := Node.Count > 0;
end;

procedure TTreeContent.DoDeletion(Sender: TObject; Node: TTreeNode);
begin
  TObject(Node.Data).Free;
  Node.Data := nil;
end;

procedure TTreeContent.ContentContextPopup(Sender: TObject; MousePos: TPoint; var Handled: Boolean);
var
  N: TTreeNode;
  P: TPoint;
begin
  if FView.MenuCaptions.Count = 0 then Exit;
  Handled := True;
  N := GetNodeAt(MousePos.X, MousePos.Y);
  if N <> nil then Selected := N;
  PopupMenu.Free;
  PopupMenu := ScriptMenu(FView, Self, @MenuClick);
  P := ClientToScreen(MousePos);
  PopupMenu.PopUp(P.X, P.Y);
end;

procedure TTreeContent.MenuClick(Sender: TObject);
begin
  Fire(FView, 'menu', ItemId(Selected), TMenuItem(Sender).Tag, Selected);
end;

end.
