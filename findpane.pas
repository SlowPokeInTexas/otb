unit findpane;

{ The Find tab of the message pane: a page per File Find, newest last.

  A page says what was searched for (text, where, which files, the options)
  and lists the files that matched, each with its matches beneath it; the
  definitions the tags know come first. Clicking a match goes to it;
  clicking a file goes to its first match. Open All opens every file of the
  page, Close drops the page. The last MaxFindSets pages are kept.

  Commands: show_find, find_open_all, find_close. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, Controls, ExtCtrls, StdCtrls, ComCtrls, Graphics, LCLType;

type
  TFindHit = record
    FileName: string;     // absolute
    Line: Integer;        // 1-based
    ByteCol: Integer;     // where the match starts in the line's bytes (1-based)
    Text: string;         // the line
    IsDef: Boolean;       // a definition, from the tags
  end;
  TFindHits = array of TFindHit;

  { one File Find's results }
  TFindSet = class
  public
    Pattern, Mask, Dir: string;
    Regex, MatchCase, Recursive: Boolean;
    Hits: TFindHits;
    function FileCount: Integer;
    function DefCount: Integer;
    function Title: string;
  end;

  TFindView = class(TPanel)
  private
    FPages: TPageControl;
    FEmpty: TLabel;
    function SetOfPage(P: TTabSheet): TFindSet;
    function TreeOfPage(P: TTabSheet): TTreeView;
    procedure TreeClick(Sender: TObject);
    procedure TreeKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure OpenAllClick(Sender: TObject);
    procedure CloseClick(Sender: TObject);
    procedure GoNode(T: TTreeView);
    procedure UpdateEmpty;
    procedure FreePage(P: TTabSheet);
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    { a new page for S (the view owns it), shown }
    procedure AddSet(S: TFindSet);
    function Count: Integer;
    function Current: TFindSet;
    procedure CloseCurrent;
    procedure CloseAll;
    { opens every file of the current page; the number opened }
    function OpenAll: Integer;
    { goes to the current page's match I (0-based) }
    procedure GoHit(S: TFindSet; I: Integer);
    procedure GoHitJump(S: TFindSet; I: Integer);
    { the current page as text: what was searched for, then file:line: text }
    procedure GetLines(List: TStrings);
    procedure FocusList;
    procedure SetListFont(const AName: string; ASize: Integer);
  end;

const
  MaxFindSets = 20;

implementation

uses
  Math, LazUTF8, main, edcore, buffers, commands, msgpane;

{ the number a tree node's Data holds (small, never negative). Read through
  PtrUInt: a pointer turned straight into a signed number draws a warning. }
function NodeValue(N: TTreeNode): PtrInt; inline;
begin
  Result := PtrInt(PtrUInt(N.Data));
end;


{ TFindSet }

function TFindSet.FileCount: Integer;
var
  L: TStringList;
  I: Integer;
begin
  L := TStringList.Create;
  try
    L.Sorted := True;
    L.Duplicates := dupIgnore;
    for I := 0 to High(Hits) do L.Add(Hits[I].FileName);
    Result := L.Count;
  finally
    L.Free;
  end;
end;

function TFindSet.DefCount: Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(Hits) do
    if Hits[I].IsDef then Inc(Result);
end;

function TFindSet.Title: string;
var
  Opts: string;
begin
  Result := Format('"%s" in %s (%s): %d match', [Pattern, Dir, Mask, Length(Hits)]);
  if Length(Hits) <> 1 then Result := Result + 'es';
  Result := Result + Format(' in %d file', [FileCount]);
  if FileCount <> 1 then Result := Result + 's';
  if DefCount > 0 then Result := Result + Format(', %d definition(s) first', [DefCount]);
  Opts := '';
  if Regex then Opts := Opts + ', regex';
  if MatchCase then Opts := Opts + ', case sensitive' else Opts := Opts + ', any case';
  if not Recursive then Opts := Opts + ', this directory only';
  Result := Result + Opts;
end;

{ TFindView }

constructor TFindView.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  BevelOuter := bvNone;
  Caption := '';
  FEmpty := TLabel.Create(Self);
  FEmpty.Parent := Self;
  FEmpty.Align := alClient;
  FEmpty.BorderSpacing.Around := 6;
  FEmpty.Caption := 'No searches yet. File Find (Search menu) lists its results here, a page per search.';
  FPages := TPageControl.Create(Self);
  FPages.Parent := Self;
  FPages.Align := alClient;
  UpdateEmpty;
end;

destructor TFindView.Destroy;
var
  I: Integer;
begin
  for I := FPages.PageCount - 1 downto 0 do
    SetOfPage(FPages.Pages[I]).Free;
  inherited Destroy;
end;

procedure TFindView.UpdateEmpty;
begin
  FPages.Visible := FPages.PageCount > 0;
  FEmpty.Visible := FPages.PageCount = 0;
end;

function TFindView.SetOfPage(P: TTabSheet): TFindSet;
begin
  if P = nil then Exit(nil);
  Result := TFindSet(Pointer(P.Tag));
end;

function TFindView.TreeOfPage(P: TTabSheet): TTreeView;
var
  I: Integer;
begin
  Result := nil;
  if P <> nil then
    for I := 0 to P.ControlCount - 1 do
      if P.Controls[I] is TTreeView then Exit(TTreeView(P.Controls[I]));
end;

function TFindView.Count: Integer;
begin
  Result := FPages.PageCount;
end;

function TFindView.Current: TFindSet;
begin
  Result := SetOfPage(FPages.ActivePage);
end;

procedure TFindView.FreePage(P: TTabSheet);
var
  S: TFindSet;
begin
  S := SetOfPage(P);
  P.Free;
  S.Free;
end;

procedure TFindView.AddSet(S: TFindSet);
var
  P: TTabSheet;
  Bar: TPanel;
  Lbl: TLabel;
  B: TButton;
  T: TTreeView;
  FileNode, N: TTreeNode;
  Files: TStringList;
  I, J: Integer;
  Rel, Cap, Txt: string;
begin
  while FPages.PageCount >= MaxFindSets do FreePage(FPages.Pages[0]);
  P := TTabSheet.Create(FPages);
  P.PageControl := FPages;
  P.Tag := PtrInt(Pointer(S));
  Cap := S.Pattern;
  if UTF8Length(Cap) > 24 then Cap := UTF8Copy(Cap, 1, 23) + '…';
  P.Caption := Format('%s (%d)', [Cap, Length(S.Hits)]);

  Bar := TPanel.Create(P);
  Bar.Parent := P;
  Bar.Align := alTop;
  Bar.BevelOuter := bvNone;
  Bar.Caption := '';
  Bar.AutoSize := True;
  B := TButton.Create(Bar);
  B.Parent := Bar;
  B.Align := alRight;
  B.AutoSize := True;
  B.Caption := 'Close';
  B.Hint := 'Close this search''s page';
  B.ShowHint := True;
  B.OnClick := @CloseClick;
  B := TButton.Create(Bar);
  B.Parent := Bar;
  B.Align := alRight;
  B.AutoSize := True;
  B.BorderSpacing.Right := 4;
  B.Caption := Format('Open All (%d)', [S.FileCount]);
  B.Hint := 'Open every file this search found';
  B.ShowHint := True;
  B.Enabled := Length(S.Hits) > 0;
  B.OnClick := @OpenAllClick;
  Lbl := TLabel.Create(Bar);
  Lbl.Parent := Bar;
  Lbl.Align := alClient;
  Lbl.Layout := tlCenter;
  Lbl.BorderSpacing.Left := 4;
  Lbl.Caption := 'Find ' + S.Title;
  Lbl.Hint := Lbl.Caption;
  Lbl.ShowHint := True;

  T := TTreeView.Create(P);
  T.Parent := P;
  T.Align := alClient;
  T.ReadOnly := True;
  T.RowSelect := True;
  T.HideSelection := False;
  T.ToolTips := True;
  T.Options := T.Options + [tvoAutoExpand] - [tvoShowRoot];
  T.ShowRoot := True;
  T.OnClick := @TreeClick;
  T.OnKeyDown := @TreeKeyDown;
  {$IFDEF WINDOWS}T.Font.Name := 'Consolas';{$ELSE}T.Font.Name := 'Monospace';{$ENDIF}

  // a node per file in the order found (definitions' files first), its
  // matches beneath; a node's Data is its match's index + 1
  Files := TStringList.Create;
  T.Items.BeginUpdate;
  try
    for I := 0 to High(S.Hits) do
    begin
      J := Files.IndexOf(S.Hits[I].FileName);
      if J < 0 then
      begin
        Rel := ExtractRelativePath(IncludeTrailingPathDelimiter(S.Dir), S.Hits[I].FileName);
        FileNode := T.Items.Add(nil, Rel);
        FileNode.Data := Pointer(PtrInt(I + 1));
        Files.AddObject(S.Hits[I].FileName, FileNode);
      end
      else
        FileNode := TTreeNode(Files.Objects[J]);
      Txt := Format('%5d: %s', [S.Hits[I].Line, Trim(S.Hits[I].Text)]);
      if S.Hits[I].IsDef then Txt := Txt + '   [definition]';
      N := T.Items.AddChild(FileNode, Txt);
      N.Data := Pointer(PtrInt(I + 1));
    end;
    for I := 0 to Files.Count - 1 do
    begin
      FileNode := TTreeNode(Files.Objects[I]);
      FileNode.Text := Format('%s  (%d)', [FileNode.Text, FileNode.Count]);
      FileNode.Expanded := True;
    end;
  finally
    T.Items.EndUpdate;
    Files.Free;
  end;
  if Length(S.Hits) = 0 then T.Items.Add(nil, 'Nothing found.');
  FPages.ActivePage := P;
  UpdateEmpty;
end;

procedure TFindView.GoHitJump(S: TFindSet; I: Integer);
var
  H: TFindHit;
  B: TBuffer;
  O: TSearchOptions;
  Line: string;
  Col: Integer;
begin
  if (S = nil) or (I < 0) or (I > High(S.Hits)) then Exit;
  H := S.Hits[I];
  if not FileExists(H.FileName) then
  begin
    MainForm.ShowMsg('File not found: ' + H.FileName);
    Exit;
  end;
  if MainForm.ActiveFrame <> nil then PushPosition;
  B := MainForm.OpenBuffer(H.FileName);
  MainForm.ShowBufferInActive(B);
  Line := LineText(H.Line);
  Col := UTF8Length(ExpandTabs(Copy(Line, 1, Max(1, H.ByteCol) - 1), TabWidth)) + 1;
  MoveTo(H.Line, Col);
  // the match shown as a search shows it, when it is still there
  O.Backward := False;
  O.Regex := S.Regex;
  O.MatchCase := S.MatchCase;
  O.WholeWord := False;
  O.Skip := False;
  if not SearchSimple(S.Pattern, O) or (CurLine <> H.Line) then
    MoveTo(H.Line, Col);
  MainForm.ShowMsg(Format('%s:%d: %s', [ExtractFileName(H.FileName), H.Line, Trim(H.Text)]));
  MainForm.FocusActive;
end;

{ a jump: centred when it lands off screen (edcore.BeginJump) }
procedure TFindView.GoHit(S: TFindSet; I: Integer);
begin
  BeginJump;
  try
    GoHitJump(S, I);
  finally
    EndJump;
  end;
end;

procedure TFindView.GoNode(T: TTreeView);
var
  N: TTreeNode;
begin
  N := T.Selected;
  if (N = nil) or (N.Data = nil) then Exit;
  GoHit(Current, NodeValue(N) - 1);
end;

procedure TFindView.TreeClick(Sender: TObject);
begin
  GoNode(TTreeView(Sender));
end;

procedure TFindView.TreeKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  case Key of
    VK_RETURN:
      begin
        Key := 0;
        GoNode(TTreeView(Sender));
      end;
    VK_ESCAPE:
      begin
        Key := 0;
        MainForm.FocusActive;
      end;
  end;
end;

function TFindView.OpenAll: Integer;
var
  S: TFindSet;
  Done: TStringList;
  I: Integer;
begin
  Result := 0;
  S := Current;
  if (S = nil) or (Length(S.Hits) = 0) then Exit;
  Done := TStringList.Create;
  try
    for I := 0 to High(S.Hits) do
      if (Done.IndexOf(S.Hits[I].FileName) < 0) and FileExists(S.Hits[I].FileName) then
      begin
        Done.Add(S.Hits[I].FileName);
        MainForm.ShowBufferInActive(MainForm.OpenBuffer(S.Hits[I].FileName));
      end;
    Result := Done.Count;
  finally
    Done.Free;
  end;
  GoHit(S, 0);
  if Result = 1 then MainForm.ShowMsg('Opened 1 file.')
  else MainForm.ShowMsg(Format('Opened %d files.', [Result]));
end;

procedure TFindView.OpenAllClick(Sender: TObject);
begin
  OpenAll;
end;

procedure TFindView.CloseClick(Sender: TObject);
begin
  CloseCurrent;
end;

procedure TFindView.CloseCurrent;
begin
  if FPages.ActivePage = nil then Exit;
  FreePage(FPages.ActivePage);
  UpdateEmpty;
end;

procedure TFindView.CloseAll;
begin
  while FPages.PageCount > 0 do FreePage(FPages.Pages[0]);
  UpdateEmpty;
end;

procedure TFindView.GetLines(List: TStrings);
var
  S: TFindSet;
  I: Integer;
  X: string;
begin
  List.Clear;
  S := Current;
  if S = nil then Exit;
  List.Add('Find ' + S.Title);
  for I := 0 to High(S.Hits) do
  begin
    X := Format('%s:%d: %s', [S.Hits[I].FileName, S.Hits[I].Line, S.Hits[I].Text]);
    if S.Hits[I].IsDef then X := X + '   [definition]';
    List.Add(X);
  end;
end;

procedure TFindView.FocusList;
var
  T: TTreeView;
begin
  T := TreeOfPage(FPages.ActivePage);
  if (T <> nil) and T.CanFocus then T.SetFocus;
end;

procedure TFindView.SetListFont(const AName: string; ASize: Integer);
var
  I: Integer;
  T: TTreeView;
begin
  for I := 0 to FPages.PageCount - 1 do
  begin
    T := TreeOfPage(FPages.Pages[I]);
    if T = nil then Continue;
    if AName <> '' then T.Font.Name := AName
    else
      {$IFDEF WINDOWS}T.Font.Name := 'Consolas';{$ELSE}T.Font.Name := 'Monospace';{$ENDIF}
    T.Font.Size := Max(ASize, 0);
  end;
end;

{ ---- commands ---- }

procedure CmdShowFind;
begin
  if MessagePane <> nil then MessagePane.ShowTab(mtFind);
end;

procedure CmdFindOpenAll;
begin
  if (MessagePane = nil) or (MessagePane.FindView.Current = nil) then
    MainForm.ShowMsg('No find results.')
  else
    MessagePane.FindView.OpenAll;
end;

procedure CmdFindClose;
begin
  if MessagePane <> nil then MessagePane.FindView.CloseCurrent;
end;

initialization
  RegisterCommand('show_find', @CmdShowFind, 'Open the message pane on its Find tab (File Find results, a page per search).');
  RegisterCommand('find_open_all', @CmdFindOpenAll, 'Open every file of the Find tab''s current search.');
  RegisterCommand('find_close', @CmdFindClose, 'Close the Find tab''s current search page.');
end.
