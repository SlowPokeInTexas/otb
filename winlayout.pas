unit winlayout;

{ Tiled window layout. Windows form a binary tree: every leaf is a
  TEditorFrame, every inner node a TSplitPanel holding two children and a
  splitter. Brief window commands (create, delete, change, resize) are
  expressed as operations on this tree. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, Math, Types, Controls, ExtCtrls, editorframe;

type
  TDirection = (dirUp, dirDown, dirLeft, dirRight);

  { TSplitPanel }

  TSplitPanel = class(TPanel)
  private
    FRatio: Double;
    FUpdating: Boolean;
    procedure SplitterMoved(Sender: TObject);
    function Avail: Integer;
  protected
    procedure Resize; override;
  public
    Stacked: Boolean;   // True: First above Second, False: First left of Second
    First, Second: TControl;
    Splitter: TSplitter;
    constructor CreateSplit(AStacked: Boolean);
    procedure Relayout;
    procedure ApplySize;
    procedure ReplaceChild(OldChild, NewChild: TControl);
    function FirstSize: Integer;
    procedure SetFirstSize(Px: Integer);
    procedure SetRatio(R: Double);
    { the first child's share of the space (0..1) }
    property Ratio: Double read FRatio write SetRatio;
  end;

function StrToDirection(const S: string): TDirection;
function DirectionToStr(D: TDirection): string;

{ Splits AFrame; ANew is placed on side Dir of it. }
procedure SplitWindow(AFrame, ANew: TEditorFrame; Dir: TDirection);
{ Removes AFrame from the layout (does not free it). False if it is the only
  window. }
function RemoveWindow(AFrame: TEditorFrame): Boolean;
{ Finds the window next to AFrame in direction Dir, probing at screen point
  ProbeFrom (normally the caret). }
function FindNeighbor(Frames: TList; AFrame: TEditorFrame; Dir: TDirection;
  ProbeFrom: TPoint): TEditorFrame;
{ True when ANeighbor can be deleted by growing AFrame over it. }
function CanAbsorb(AFrame, ANeighbor: TEditorFrame): Boolean;
{ Moves the edge of AFrame on side Edge by DeltaPx (positive = right/down). }
function MoveEdge(AFrame: TEditorFrame; Edge: TDirection; DeltaPx: Integer): Boolean;

implementation

function StrToDirection(const S: string): TDirection;
var
  L: string;
begin
  L := LowerCase(S);
  if (L = 'up') or (L = 'top') then Result := dirUp
  else if (L = 'down') or (L = 'bottom') then Result := dirDown
  else if L = 'left' then Result := dirLeft
  else if L = 'right' then Result := dirRight
  else raise Exception.CreateFmt('invalid direction "%s" (use up/down/left/right)', [S]);
end;

function DirectionToStr(D: TDirection): string;
const
  Names: array[TDirection] of string = ('up', 'down', 'left', 'right');
begin
  Result := Names[D];
end;

{ TSplitPanel }

constructor TSplitPanel.CreateSplit(AStacked: Boolean);
begin
  inherited Create(nil);
  BevelOuter := bvNone;
  Caption := '';
  Stacked := AStacked;
  FRatio := 0.5;
  Splitter := TSplitter.Create(Self);
  Splitter.ResizeStyle := rsUpdate;
  Splitter.MinSize := 20;
  if Stacked then Splitter.Height := 4 else Splitter.Width := 4;
  Splitter.OnMoved := @SplitterMoved;
end;

function TSplitPanel.Avail: Integer;
begin
  if Stacked then
    Result := ClientHeight - Splitter.Height
  else
    Result := ClientWidth - Splitter.Width;
end;

function TSplitPanel.FirstSize: Integer;
begin
  if Stacked then Result := First.Height else Result := First.Width;
end;

procedure TSplitPanel.SetFirstSize(Px: Integer);
begin
  if Avail <= 0 then Exit;
  Px := EnsureRange(Px, 20, Max(20, Avail - 20));
  FRatio := Px / Avail;
  ApplySize;
end;

procedure TSplitPanel.SetRatio(R: Double);
begin
  FRatio := EnsureRange(R, 0.02, 0.98);
  ApplySize;
end;

procedure TSplitPanel.SplitterMoved(Sender: TObject);
begin
  if Avail > 0 then FRatio := FirstSize / Avail;
end;

procedure TSplitPanel.ApplySize;
var
  Sz: Integer;
begin
  if (First = nil) or (First.Parent <> Self) or (Avail <= 0) then Exit;
  Sz := Round(FRatio * Avail);
  FUpdating := True;
  try
    if Stacked then
      First.Height := Sz
    else
      First.Width := Sz;
  finally
    FUpdating := False;
  end;
end;

procedure TSplitPanel.Resize;
begin
  inherited Resize;
  if not FUpdating then ApplySize;
end;

procedure TSplitPanel.Relayout;
begin
  if (First = nil) or (Second = nil) then Exit;
  DisableAlign;
  try
    First.Parent := Self;
    Second.Parent := Self;
    Splitter.Parent := Self;
    if Stacked then
    begin
      First.Align := alTop;
      First.Top := 0;
      Splitter.Align := alTop;
      Splitter.Top := First.Height + 1;
    end
    else
    begin
      First.Align := alLeft;
      First.Left := 0;
      Splitter.Align := alLeft;
      Splitter.Left := First.Width + 1;
    end;
    Second.Align := alClient;
    ApplySize;
  finally
    EnableAlign;
  end;
end;

procedure TSplitPanel.ReplaceChild(OldChild, NewChild: TControl);
begin
  if First = OldChild then First := NewChild
  else if Second = OldChild then Second := NewChild;
end;

{ layout operations }

procedure SplitWindow(AFrame, ANew: TEditorFrame; Dir: TDirection);
var
  P: TWinControl;
  S: TSplitPanel;
begin
  P := AFrame.Parent;
  S := TSplitPanel.CreateSplit(Dir in [dirUp, dirDown]);
  P.DisableAlign;
  try
    if P is TSplitPanel then
      TSplitPanel(P).ReplaceChild(AFrame, S);
    if Dir in [dirDown, dirRight] then
    begin
      S.First := AFrame;
      S.Second := ANew;
    end
    else
    begin
      S.First := ANew;
      S.Second := AFrame;
    end;
    // S takes AFrame's place and size, then AFrame moves into S
    S.SetBounds(AFrame.Left, AFrame.Top, AFrame.Width, AFrame.Height);
    S.Align := AFrame.Align;
    AFrame.Align := alNone;
    AFrame.Parent := nil;
    S.Parent := P;
    S.Relayout;
    if P is TSplitPanel then
      TSplitPanel(P).Relayout
    else
      S.Align := alClient;
  finally
    P.EnableAlign;
  end;
end;

function RemoveWindow(AFrame: TEditorFrame): Boolean;
var
  S: TSplitPanel;
  Sibling: TControl;
  G: TWinControl;
begin
  Result := AFrame.Parent is TSplitPanel;
  if not Result then Exit;
  S := TSplitPanel(AFrame.Parent);
  if S.First = AFrame then Sibling := S.Second else Sibling := S.First;
  G := S.Parent;
  G.DisableAlign;
  try
    AFrame.Align := alNone;
    AFrame.Parent := nil;
    Sibling.Align := alNone;
    Sibling.SetBounds(S.Left, S.Top, S.Width, S.Height);
    Sibling.Parent := G;
    if G is TSplitPanel then
    begin
      TSplitPanel(G).ReplaceChild(S, Sibling);
      S.Parent := nil;
      TSplitPanel(G).Relayout;
    end
    else
    begin
      S.Parent := nil;
      Sibling.Align := alClient;
    end;
  finally
    G.EnableAlign;
  end;
  S.Free;
end;

function ScreenRect(C: TControl): TRect;
var
  P: TPoint;
begin
  P := C.ClientToScreen(Point(0, 0));
  Result := Rect(P.X, P.Y, P.X + C.Width, P.Y + C.Height);
end;

function FindNeighbor(Frames: TList; AFrame: TEditorFrame; Dir: TDirection;
  ProbeFrom: TPoint): TEditorFrame;
const
  Gap = 12; // further than any splitter
var
  R, FR: TRect;
  Probe: TPoint;
  I: Integer;
  F: TEditorFrame;

  function Search(const Pt: TPoint): TEditorFrame;
  var
    J: Integer;
  begin
    for J := 0 to Frames.Count - 1 do
    begin
      Result := TEditorFrame(Frames[J]);
      if (Result <> AFrame) and Result.IsVisible and
         PtInRect(ScreenRect(Result), Pt) then
        Exit;
    end;
    Result := nil;
  end;

begin
  R := ScreenRect(AFrame);
  ProbeFrom.X := EnsureRange(ProbeFrom.X, R.Left, R.Right - 1);
  ProbeFrom.Y := EnsureRange(ProbeFrom.Y, R.Top, R.Bottom - 1);
  case Dir of
    dirUp: Probe := Point(ProbeFrom.X, R.Top - Gap);
    dirDown: Probe := Point(ProbeFrom.X, R.Bottom + Gap);
    dirLeft: Probe := Point(R.Left - Gap, ProbeFrom.Y);
    dirRight: Probe := Point(R.Right + Gap, ProbeFrom.Y);
  end;
  Result := Search(Probe);
  if Result <> nil then Exit;
  // fall back: anything that overlaps along the shared edge
  for I := 0 to Frames.Count - 1 do
  begin
    F := TEditorFrame(Frames[I]);
    if (F = AFrame) or not F.IsVisible then Continue;
    FR := ScreenRect(F);
    case Dir of
      dirUp: if (FR.Bottom <= R.Top) and (FR.Bottom >= R.Top - Gap) and
                (FR.Left < R.Right) and (FR.Right > R.Left) then Exit(F);
      dirDown: if (FR.Top >= R.Bottom) and (FR.Top <= R.Bottom + Gap) and
                (FR.Left < R.Right) and (FR.Right > R.Left) then Exit(F);
      dirLeft: if (FR.Right <= R.Left) and (FR.Right >= R.Left - Gap) and
                (FR.Top < R.Bottom) and (FR.Bottom > R.Top) then Exit(F);
      dirRight: if (FR.Left >= R.Right) and (FR.Left <= R.Right + Gap) and
                (FR.Top < R.Bottom) and (FR.Bottom > R.Top) then Exit(F);
    end;
  end;
  Result := nil;
end;

function CanAbsorb(AFrame, ANeighbor: TEditorFrame): Boolean;
begin
  // Only when both windows are the two halves of the same split, otherwise
  // the remaining window would not be a rectangle.
  Result := (ANeighbor <> nil) and (AFrame.Parent is TSplitPanel) and
    (ANeighbor.Parent = AFrame.Parent);
end;

function MoveEdge(AFrame: TEditorFrame; Edge: TDirection; DeltaPx: Integer): Boolean;
var
  C: TControl;
  S: TSplitPanel;
begin
  Result := False;
  C := AFrame;
  while C.Parent is TSplitPanel do
  begin
    S := TSplitPanel(C.Parent);
    if (S.Stacked = (Edge in [dirUp, dirDown])) and
       (((Edge in [dirDown, dirRight]) and (S.First = C)) or
        ((Edge in [dirUp, dirLeft]) and (S.Second = C))) then
    begin
      S.SetFirstSize(S.FirstSize + DeltaPx);
      Exit(True);
    end;
    C := S;
  end;
end;

end.
