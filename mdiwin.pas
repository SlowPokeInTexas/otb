unit mdiwin;

{ Multi-Edit style MDI windows, used when the window mode is 'mdi'.

  LCL has no MDI on GTK, so a child window is a panel inside the main form's
  window area: a caption bar (title, minimize, maximize, close), a resizable
  border and a body. The body holds a tile tree exactly like the Brief window
  area does (see winlayout), so a child can be split into several editor
  windows, each showing any buffer, with draggable splitters between them.

  Also here: the four-arrow picker that asks which side a split goes on. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, Math, Types, Controls, Graphics, ExtCtrls, StdCtrls, Buttons,
  Forms, LCLType, LCLIntf, editorframe, winlayout;

type
  TMdiState = (msNormal, msMinimized, msMaximized);

  { TMdiChild }

  TMdiChild = class(TPanel)
  private
    FCaptionBar: TPanel;
    FButtons: TPanel;
    FBtnMin, FBtnMax, FBtnClose: TSpeedButton;
    FBody: TPanel;
    FState: TMdiState;
    FNormalBounds: TRect;
    FActive: Boolean;
    FDragMode: Integer;      // 0 none, else edge bits (1 L, 2 T, 4 R, 8 B) or 16 = move
    FDragStart: TPoint;      // screen
    FDragBounds: TRect;
    FOnActivateRequest: TNotifyEvent;
    FOnCloseRequest: TNotifyEvent;
    FOnStateChange: TNotifyEvent;
    function EdgeAt(X, Y: Integer): Integer;
    procedure BeginDrag(Mode: Integer);
    procedure DragTo;
    procedure CaptionMouseDown(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
    procedure CaptionMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Integer);
    procedure CaptionMouseUp(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
    procedure CaptionDblClick(Sender: TObject);
    procedure BtnMinClick(Sender: TObject);
    procedure BtnMaxClick(Sender: TObject);
    procedure BtnCloseClick(Sender: TObject);
    procedure SetActive(AValue: Boolean);
    procedure SetTitle(const AValue: string);
    function GetTitle: string;
    procedure UpdateButtons;
  protected
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer); override;
    procedure MouseMove(Shift: TShiftState; X, Y: Integer); override;
    procedure MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Integer); override;
  public
    LastFrame: TEditorFrame;   // the tile that had the focus last
    constructor Create(AOwner: TComponent); override;
    procedure Maximize;
    procedure Minimize;
    procedure Restore;
    { fits a maximized child to its parent again (parent resized) }
    procedure Refit;
    { position and size while not maximized or minimized }
    procedure SetNormalBounds(const R: TRect);
    function CaptionHeight: Integer;
    function Root: TControl;    // the top of the tile tree in Body
    property Body: TPanel read FBody;
    property State: TMdiState read FState;
    { the bounds it has when restored (normal state) }
    property NormalBounds: TRect read FNormalBounds;
    property Active: Boolean read FActive write SetActive;
    property Title: string read GetTitle write SetTitle;
    property OnActivateRequest: TNotifyEvent read FOnActivateRequest write FOnActivateRequest;
    property OnCloseRequest: TNotifyEvent read FOnCloseRequest write FOnCloseRequest;
    property OnStateChange: TNotifyEvent read FOnStateChange write FOnStateChange;
  end;

{ the child window a control is in, nil in Brief mode }
function ChildOf(C: TControl): TMdiChild;
{ the editor windows (tiles) inside a child, in tree order }
procedure ChildFrames(C: TMdiChild; List: TList);

{ window arrangements over the children of Host (TMdiChild controls only) }
procedure CascadeChildren(Host: TWinControl);
procedure TileChildren(Host: TWinControl; SideBySide: Boolean);
procedure ArrangeMdiIcons(Host: TWinControl);

{ the four-arrow picker: which side of AFrame the new window goes }
function PickDirection(const ATitle: string; AFrame: TControl; out Dir: TDirection): Boolean;

implementation

const
  Border = 4;
  IconWidth = 200;
  ActiveBg = TColor($00A05A2A);     // blue
  ActiveFg = clWhite;
  InactiveBg = TColor($00B4B4B4);
  InactiveFg = TColor($00303030);

function ChildOf(C: TControl): TMdiChild;
begin
  while (C <> nil) and not (C is TMdiChild) do
    C := C.Parent;
  Result := TMdiChild(C);
end;

procedure CollectFrames(C: TControl; List: TList);
begin
  if C is TEditorFrame then
    List.Add(C)
  else if C is TSplitPanel then
  begin
    CollectFrames(TSplitPanel(C).First, List);
    CollectFrames(TSplitPanel(C).Second, List);
  end;
end;

procedure ChildFrames(C: TMdiChild; List: TList);
begin
  CollectFrames(C.Root, List);
end;

{ TMdiChild }

constructor TMdiChild.Create(AOwner: TComponent);

  function Btn(const Cap: string; Index: Integer; Handler: TNotifyEvent): TSpeedButton;
  begin
    Result := TSpeedButton.Create(Self);
    Result.Parent := FButtons;
    Result.SetBounds(Index * 22, 0, 22, 22);
    Result.Flat := True;
    Result.Caption := Cap;
    Result.Font.Color := ActiveFg;
    Result.OnClick := Handler;
  end;

begin
  inherited Create(AOwner);
  Caption := '';
  BevelOuter := bvRaised;
  BevelInner := bvNone;
  BorderWidth := Border - 1;
  Color := InactiveBg;
  ParentColor := False;
  FCaptionBar := TPanel.Create(Self);
  FCaptionBar.Parent := Self;
  FCaptionBar.Align := alTop;
  FCaptionBar.Height := 22;
  FCaptionBar.BevelOuter := bvNone;
  FCaptionBar.Alignment := taLeftJustify;
  FCaptionBar.BorderSpacing.Left := 0;
  FCaptionBar.ParentColor := False;
  FCaptionBar.OnMouseDown := @CaptionMouseDown;
  FCaptionBar.OnMouseMove := @CaptionMouseMove;
  FCaptionBar.OnMouseUp := @CaptionMouseUp;
  FCaptionBar.OnDblClick := @CaptionDblClick;
  FButtons := TPanel.Create(Self);
  FButtons.Parent := FCaptionBar;
  FButtons.Align := alRight;
  FButtons.Width := 3 * 22;
  FButtons.BevelOuter := bvNone;
  FButtons.ParentColor := True;
  FBtnMin := Btn('_', 0, @BtnMinClick);
  FBtnMax := Btn(#$E2#$96#$A1, 1, @BtnMaxClick);   // □
  FBtnClose := Btn(#$C3#$97, 2, @BtnCloseClick);   // ×
  FBody := TPanel.Create(Self);
  FBody.Parent := Self;
  FBody.Align := alClient;
  FBody.BevelOuter := bvNone;
  FBody.Caption := '';
  SetActive(False);
end;

function TMdiChild.CaptionHeight: Integer;
begin
  Result := FCaptionBar.Height + 2 * Border;
end;

function TMdiChild.Root: TControl;
var
  I: Integer;
begin
  for I := 0 to FBody.ControlCount - 1 do
    if (FBody.Controls[I] is TEditorFrame) or (FBody.Controls[I] is TSplitPanel) then
      Exit(FBody.Controls[I]);
  Result := nil;
end;

procedure TMdiChild.SetActive(AValue: Boolean);
var
  Fg: TColor;
begin
  FActive := AValue;
  if FActive then
  begin
    FCaptionBar.Color := ActiveBg;
    Fg := ActiveFg;
    FCaptionBar.Font.Style := [fsBold];
  end
  else
  begin
    FCaptionBar.Color := InactiveBg;
    Fg := InactiveFg;
    FCaptionBar.Font.Style := [];
  end;
  FCaptionBar.Font.Color := Fg;
  FBtnMin.Font.Color := Fg;
  FBtnMax.Font.Color := Fg;
  FBtnClose.Font.Color := Fg;
end;

procedure TMdiChild.SetTitle(const AValue: string);
begin
  if FCaptionBar.Caption <> '  ' + AValue then
    FCaptionBar.Caption := '  ' + AValue;
end;

function TMdiChild.GetTitle: string;
begin
  Result := Copy(FCaptionBar.Caption, 3, MaxInt);
end;

procedure TMdiChild.UpdateButtons;
begin
  if FState = msNormal then
    FBtnMax.Caption := #$E2#$96#$A1      // □ maximize
  else
    FBtnMax.Caption := #$E2#$9D#$90;     // ❐ restore
  FBtnMin.Visible := FState <> msMinimized;
end;

procedure TMdiChild.SetNormalBounds(const R: TRect);
begin
  FNormalBounds := R;
  if FState = msNormal then
    SetBounds(R.Left, R.Top, R.Right - R.Left, R.Bottom - R.Top);
end;

procedure TMdiChild.Refit;
begin
  if (FState = msMaximized) and (Parent <> nil) then
    SetBounds(0, 0, Parent.ClientWidth, Parent.ClientHeight);
end;

procedure TMdiChild.Maximize;
begin
  if FState = msNormal then FNormalBounds := BoundsRect;
  FState := msMaximized;
  FBody.Visible := True;
  BevelOuter := bvNone;
  BorderWidth := 0;
  Refit;
  BringToFront;
  UpdateButtons;
  if Assigned(FOnStateChange) then FOnStateChange(Self);
end;

procedure TMdiChild.Minimize;
begin
  if FState = msNormal then FNormalBounds := BoundsRect;
  FState := msMinimized;
  BevelOuter := bvRaised;
  BorderWidth := Border - 1;
  FBody.Visible := False;
  Width := IconWidth;
  Height := CaptionHeight;
  UpdateButtons;
  if Parent <> nil then ArrangeMdiIcons(Parent);
  if Assigned(FOnStateChange) then FOnStateChange(Self);
end;

procedure TMdiChild.Restore;
var
  Was: TMdiState;
begin
  Was := FState;
  FState := msNormal;
  BevelOuter := bvRaised;
  BorderWidth := Border - 1;
  FBody.Visible := True;
  if FNormalBounds.Right > FNormalBounds.Left then
    BoundsRect := FNormalBounds;
  UpdateButtons;
  if (Was = msMinimized) and (Parent <> nil) then ArrangeMdiIcons(Parent);
  if Assigned(FOnStateChange) then FOnStateChange(Self);
end;

procedure TMdiChild.BtnMinClick(Sender: TObject);
begin
  Minimize;
end;

procedure TMdiChild.BtnMaxClick(Sender: TObject);
begin
  if FState = msNormal then Maximize else Restore;
  if Assigned(FOnActivateRequest) then FOnActivateRequest(Self);
end;

procedure TMdiChild.BtnCloseClick(Sender: TObject);
begin
  if Assigned(FOnCloseRequest) then FOnCloseRequest(Self);
end;

procedure TMdiChild.CaptionDblClick(Sender: TObject);
begin
  FDragMode := 0;
  BtnMaxClick(Sender);
end;

{ moving and sizing with the mouse }

function TMdiChild.EdgeAt(X, Y: Integer): Integer;
const
  Grip = 8;
begin
  Result := 0;
  if FState <> msNormal then Exit;
  if X < Grip then Result := Result or 1;
  if Y < Grip then Result := Result or 2;
  if X >= Width - Grip then Result := Result or 4;
  if Y >= Height - Grip then Result := Result or 8;
end;

procedure TMdiChild.BeginDrag(Mode: Integer);
begin
  FDragMode := Mode;
  FDragStart := Mouse.CursorPos;
  FDragBounds := BoundsRect;
end;

procedure TMdiChild.DragTo;
var
  P: TPoint;
  R: TRect;
  DX, DY: Integer;
const
  MinW = 120;
begin
  P := Mouse.CursorPos;
  DX := P.X - FDragStart.X;
  DY := P.Y - FDragStart.Y;
  R := FDragBounds;
  if FDragMode = 16 then
  begin
    Types.OffsetRect(R, DX, DY);
    // keep the caption reachable
    if Parent <> nil then
    begin
      if R.Top < 0 then Types.OffsetRect(R, 0, -R.Top);
      if R.Top > Parent.ClientHeight - CaptionHeight then
        Types.OffsetRect(R, 0, Parent.ClientHeight - CaptionHeight - R.Top);
      if R.Right < 40 then Types.OffsetRect(R, 40 - R.Right, 0);
      if R.Left > Parent.ClientWidth - 40 then Types.OffsetRect(R, Parent.ClientWidth - 40 - R.Left, 0);
    end;
  end
  else
  begin
    if FDragMode and 1 <> 0 then R.Left := Min(R.Left + DX, R.Right - MinW);
    if FDragMode and 4 <> 0 then R.Right := Max(R.Right + DX, R.Left + MinW);
    if FDragMode and 2 <> 0 then R.Top := Max(0, Min(R.Top + DY, R.Bottom - 3 * CaptionHeight));
    if FDragMode and 8 <> 0 then R.Bottom := Max(R.Bottom + DY, R.Top + 3 * CaptionHeight);
  end;
  BoundsRect := R;
  if FState = msNormal then FNormalBounds := R;
end;

procedure TMdiChild.MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
begin
  inherited MouseDown(Button, Shift, X, Y);
  if Assigned(FOnActivateRequest) then FOnActivateRequest(Self);
  if (Button = mbLeft) and (EdgeAt(X, Y) <> 0) then BeginDrag(EdgeAt(X, Y));
end;

procedure TMdiChild.MouseMove(Shift: TShiftState; X, Y: Integer);
var
  E: Integer;
begin
  inherited MouseMove(Shift, X, Y);
  if FDragMode <> 0 then
  begin
    DragTo;
    Exit;
  end;
  E := EdgeAt(X, Y);
  case E of
    1, 4: Cursor := crSizeWE;
    2, 8: Cursor := crSizeNS;
    3, 12: Cursor := crSizeNWSE;
    6, 9: Cursor := crSizeNESW;
  else
    Cursor := crDefault;
  end;
end;

procedure TMdiChild.MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
begin
  inherited MouseUp(Button, Shift, X, Y);
  FDragMode := 0;
end;

procedure TMdiChild.CaptionMouseDown(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
begin
  if Assigned(FOnActivateRequest) then FOnActivateRequest(Self);
  if (Button = mbLeft) and (FState <> msMaximized) and not (ssDouble in Shift) then
    BeginDrag(16);
end;

procedure TMdiChild.CaptionMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Integer);
begin
  if FDragMode <> 0 then DragTo;
end;

procedure TMdiChild.CaptionMouseUp(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
begin
  FDragMode := 0;
end;

{ arrangements }

procedure ListChildren(Host: TWinControl; List: TList; Minimized: Boolean);
var
  I: Integer;
  C: TMdiChild;
begin
  for I := 0 to Host.ControlCount - 1 do
    if Host.Controls[I] is TMdiChild then
    begin
      C := TMdiChild(Host.Controls[I]);
      if (C.State = msMinimized) = Minimized then List.Add(C);
    end;
end;

{ the height the icon row takes at the bottom }
function IconRows(Host: TWinControl): Integer;
var
  L: TList;
  PerRow: Integer;
begin
  L := TList.Create;
  try
    ListChildren(Host, L, True);
    if L.Count = 0 then Exit(0);
    PerRow := Max(1, Host.ClientWidth div IconWidth);
    Result := ((L.Count + PerRow - 1) div PerRow) * TMdiChild(L[0]).CaptionHeight;
  finally
    L.Free;
  end;
end;

procedure ArrangeMdiIcons(Host: TWinControl);
var
  L: TList;
  I, PerRow, H: Integer;
begin
  L := TList.Create;
  try
    ListChildren(Host, L, True);
    if L.Count = 0 then Exit;
    PerRow := Max(1, Host.ClientWidth div IconWidth);
    H := TMdiChild(L[0]).CaptionHeight;
    for I := 0 to L.Count - 1 do
      TMdiChild(L[I]).SetBounds((I mod PerRow) * IconWidth,
        Host.ClientHeight - (I div PerRow + 1) * H, IconWidth, H);
  finally
    L.Free;
  end;
end;

procedure CascadeChildren(Host: TWinControl);
var
  L: TList;
  I, Step, W, H: Integer;
  C: TMdiChild;
begin
  L := TList.Create;
  try
    ListChildren(Host, L, False);
    if L.Count = 0 then Exit;
    Step := TMdiChild(L[0]).CaptionHeight - Border;
    W := Max(200, Host.ClientWidth - Step * (L.Count - 1));
    H := Max(100, Host.ClientHeight - IconRows(Host) - Step * (L.Count - 1));
    W := Max(W, Host.ClientWidth * 2 div 3);
    H := Max(H, (Host.ClientHeight - IconRows(Host)) * 2 div 3);
    for I := 0 to L.Count - 1 do
    begin
      C := TMdiChild(L[I]);
      if C.State = msMaximized then C.Restore;
      C.SetNormalBounds(Bounds(I * Step, I * Step, W, H));
      C.BringToFront;
    end;
  finally
    L.Free;
  end;
end;

procedure TileChildren(Host: TWinControl; SideBySide: Boolean);
var
  L: TList;
  N, Cols, Rows, R, Col, AreaW, AreaH, X0, X1, Y0, Y1, InRow, First: Integer;
  C: TMdiChild;
begin
  L := TList.Create;
  try
    ListChildren(Host, L, False);
    N := L.Count;
    if N = 0 then Exit;
    AreaW := Host.ClientWidth;
    AreaH := Host.ClientHeight - IconRows(Host);
    // up to three in a line, then more lines
    if N <= 3 then
    begin
      Cols := N;
      Rows := 1;
    end
    else
    begin
      Cols := Ceil(Sqrt(N));
      Rows := Ceil(N / Cols);
    end;
    First := 0;
    for R := 0 to Rows - 1 do
    begin
      InRow := Min(Cols, N - First);
      // the last line shares out what is left
      if R = Rows - 1 then InRow := N - First;
      for Col := 0 to InRow - 1 do
      begin
        C := TMdiChild(L[First + Col]);
        if C.State = msMaximized then C.Restore;
        if SideBySide then
        begin
          X0 := AreaW * Col div InRow;
          X1 := AreaW * (Col + 1) div InRow;
          Y0 := AreaH * R div Rows;
          Y1 := AreaH * (R + 1) div Rows;
        end
        else
        begin
          Y0 := AreaH * Col div InRow;
          Y1 := AreaH * (Col + 1) div InRow;
          X0 := AreaW * R div Rows;
          X1 := AreaW * (R + 1) div Rows;
        end;
        C.SetNormalBounds(Rect(X0, Y0, X1, Y1));
      end;
      Inc(First, InRow);
    end;
  finally
    L.Free;
  end;
end;

{ ---------------- direction picker ---------------- }

type
  TDirPicker = class(TForm)
  public
    Dir: TDirection;
    procedure PickKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure ArrowClick(Sender: TObject);
  end;

procedure TDirPicker.PickKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  case Key of
    VK_UP: Dir := dirUp;
    VK_DOWN: Dir := dirDown;
    VK_LEFT: Dir := dirLeft;
    VK_RIGHT: Dir := dirRight;
    VK_ESCAPE:
      begin
        Key := 0;
        ModalResult := mrCancel;
        Exit;
      end;
  else
    Exit;
  end;
  Key := 0;
  ModalResult := mrOK;
end;

procedure TDirPicker.ArrowClick(Sender: TObject);
begin
  Dir := TDirection(TSpeedButton(Sender).Tag);
  ModalResult := mrOK;
end;

function PickDirection(const ATitle: string; AFrame: TControl; out Dir: TDirection): Boolean;
const
  Cell = 44;
var
  F: TDirPicker;
  Lbl: TLabel;
  P: TPoint;

  procedure Arrow(D: TDirection; Col, Row: Integer; const Glyph: string);
  var
    B: TSpeedButton;
  begin
    B := TSpeedButton.Create(F);
    B.Parent := F;
    B.SetBounds(8 + Col * Cell, 8 + Row * Cell, Cell, Cell);
    B.Caption := Glyph;
    B.Font.Size := 18;
    B.Tag := Ord(D);
    B.OnClick := @F.ArrowClick;
  end;

begin
  Dir := dirRight;
  F := TDirPicker.CreateNew(nil);
  try
    F.Caption := ATitle;
    F.BorderStyle := bsDialog;
    F.ClientWidth := 16 + 3 * Cell;
    F.ClientHeight := 16 + 3 * Cell + 22;
    F.KeyPreview := True;
    F.OnKeyDown := @F.PickKeyDown;
    Arrow(dirUp, 1, 0, #$E2#$96#$B2);      // ▲
    Arrow(dirLeft, 0, 1, #$E2#$97#$80);    // ◀
    Arrow(dirRight, 2, 1, #$E2#$96#$B6);   // ▶
    Arrow(dirDown, 1, 2, #$E2#$96#$BC);    // ▼
    Lbl := TLabel.Create(F);
    Lbl.Parent := F;
    Lbl.AutoSize := False;
    Lbl.Alignment := taCenter;
    Lbl.SetBounds(0, 16 + 3 * Cell, F.ClientWidth, 20);
    Lbl.Caption := 'Esc cancels';
    if (AFrame <> nil) and AFrame.IsVisible then
    begin
      P := AFrame.ClientToScreen(Point(AFrame.Width div 2, AFrame.Height div 2));
      F.Position := poDesigned;
      F.Left := P.X - F.Width div 2;
      F.Top := P.Y - F.Height div 2;
    end
    else
      F.Position := poMainFormCenter;
    Result := F.ShowModal = mrOK;
    if Result then Dir := F.Dir;
  finally
    F.Free;
  end;
end;

end.
