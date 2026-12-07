unit bookmarkdlg;

{ Go to Bookmark: the bookmarks of the current scope in a list (name, file
  name, line, full path) over a preview of the text around the selected
  one. Enter or a double-click goes there, Esc cancels, typing a bookmark's
  name (0-9, a-z) selects it. Hovering a row shows the file's full path.
  Recorded in a macro as one 'D:' entry: name, action. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, Math, Forms, Controls, ComCtrls, ExtCtrls, Graphics, LCLType, LCLIntf,
  SynEdit, SynEditTypes, SynGutterBase, SynGutterLineNumber, bookmarks;

{ the bookmark picked (its name), or #0 when cancelled or none is set }
function PickBookmark: Char;

implementation

uses
  main, editorframe, edcore, cmdbrief;

const
  { lines shown above and below the bookmark in the preview }
  PreviewSpan = 200;

type
  TBookmarkPicker = class
    Form: TForm;
    List: TListView;
    Preview: TSynEdit;
    Marks: TBookmarkInfos;
    { the absolute line of the preview's first line, minus one }
    PreviewBase: Int64;
    { the preview's line of the bookmark (1-based) }
    PreviewLine: Integer;
    HintRow: Integer;
    { the row picked; GTK2 loses List.Selected when the window opens }
    Current: Integer;
    procedure SelectRow(I: Integer);
    function Selected: Integer;
    procedure Fill;
    procedure ShowPreview;
    procedure CenterPreview;
    procedure SizeColumns;
    procedure ListSelect(Sender: TObject; Item: TListItem; IsSelected: Boolean);
    procedure ListDblClick(Sender: TObject);
    procedure ListMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Integer);
    procedure ListResize(Sender: TObject);
    procedure PreviewResize(Sender: TObject);
    procedure FormShow(Sender: TObject);
    procedure LateShow(Data: PtrInt);
    procedure FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure FormKeyPress(Sender: TObject; var Key: Char);
    procedure PreviewLineNumber(Sender: TSynGutterLineNumber; ALine: Integer;
      out AText: string; const ALineInfo: TSynEditGutterLineInfo);
  end;

function FullPath(const Info: TBookmarkInfo): string;
begin
  Result := Info.Buffer.FileName;
  if Result <> '' then Result := ExpandFileName(Result);
end;

function ShortName(const Info: TBookmarkInfo): string;
begin
  if Info.Buffer.FileName <> '' then
    Result := ExtractFileName(Info.Buffer.FileName)
  else
    Result := Info.Buffer.DisplayName;
end;

function TBookmarkPicker.Selected: Integer;
begin
  if List.Selected <> nil then Current := List.Selected.Index;
  Result := Current;
end;

procedure TBookmarkPicker.SelectRow(I: Integer);
begin
  if (I < 0) or (I >= List.Items.Count) then Exit;
  Current := I;
  List.Selected := List.Items[I];
  List.ItemFocused := List.Items[I];
  List.Items[I].MakeVisible(False);
end;

procedure TBookmarkPicker.Fill;
var
  I: Integer;
  It: TListItem;
begin
  List.Items.BeginUpdate;
  try
    List.Items.Clear;
    for I := 0 to High(Marks) do
    begin
      It := List.Items.Add;
      It.Caption := Marks[I].Name;
      It.SubItems.Add(ShortName(Marks[I]));
      It.SubItems.Add(IntToStr(Marks[I].Line));
      It.SubItems.Add(FullPath(Marks[I]));
    end;
  finally
    List.Items.EndUpdate;
  end;
end;

procedure TBookmarkPicker.ShowPreview;
var
  I: Integer;
  Info: TBookmarkInfo;
  First, Last, N: Int64;
  L: TStringList;
begin
  I := Selected;
  if I < 0 then
  begin
    Preview.Lines.Clear;
    Exit;
  end;
  Info := Marks[I];
  First := Max(1, Info.Line - PreviewSpan);
  Last := Min(Info.Buffer.TotalLines, Info.Line + PreviewSpan);
  L := TStringList.Create;
  try
    N := First;
    while N <= Last do
    begin
      L.Add(Info.Buffer.LineText(N));
      Inc(N);
    end;
    Preview.Lines.Assign(L);
  finally
    L.Free;
  end;
  PreviewBase := First - 1;
  PreviewLine := Info.Line - PreviewBase;
  Preview.Gutter.LineNumberPart.DigitCount := Max(2, Length(IntToStr(Last)));
  CenterPreview;
end;

procedure TBookmarkPicker.CenterPreview;
begin
  if (PreviewLine < 1) or (PreviewLine > Preview.Lines.Count) then Exit;
  Preview.CaretXY := Point(1, PreviewLine);
  Preview.TopLine := Max(1, PreviewLine - Preview.LinesInWindow div 2);
end;

procedure TBookmarkPicker.SizeColumns;
var
  W: Integer;
begin
  // the path takes what the other columns leave
  W := List.ClientWidth - List.Column[0].Width - List.Column[1].Width -
    List.Column[2].Width - GetSystemMetrics(SM_CXVSCROLL) - 6;
  List.Column[3].Width := Max(120, W);
end;

procedure TBookmarkPicker.ListSelect(Sender: TObject; Item: TListItem;
  IsSelected: Boolean);
begin
  if IsSelected then ShowPreview;
end;

procedure TBookmarkPicker.ListDblClick(Sender: TObject);
begin
  if Selected >= 0 then Form.ModalResult := mrOK;
end;

procedure TBookmarkPicker.ListMouseMove(Sender: TObject; Shift: TShiftState;
  X, Y: Integer);
var
  It: TListItem;
  Row: Integer;
begin
  // the full path of the row under the mouse, which the column may cut off
  It := List.GetItemAt(X, Y);
  if It = nil then Row := -1 else Row := It.Index;
  if Row = HintRow then Exit;
  HintRow := Row;
  Application.CancelHint;
  if Row < 0 then
    List.Hint := ''
  else if FullPath(Marks[Row]) <> '' then
    List.Hint := FullPath(Marks[Row])
  else
    List.Hint := Marks[Row].Buffer.DisplayName + ' (no file)';
end;

procedure TBookmarkPicker.ListResize(Sender: TObject);
begin
  SizeColumns;
end;

procedure TBookmarkPicker.PreviewResize(Sender: TObject);
begin
  CenterPreview;
end;

procedure TBookmarkPicker.FormShow(Sender: TObject);
begin
  SizeColumns;
  // text given before the window is up is not painted on GTK2
  Application.QueueAsyncCall(@LateShow, 0);
end;

procedure TBookmarkPicker.LateShow(Data: PtrInt);
begin
  if not Form.Visible then Exit;
  SelectRow(Current);
  ShowPreview;
end;

procedure TBookmarkPicker.FormKeyDown(Sender: TObject; var Key: Word;
  Shift: TShiftState);
begin
  case Key of
    VK_RETURN:
      begin
        if Selected >= 0 then Form.ModalResult := mrOK;
        Key := 0;
      end;
    VK_ESCAPE:
      begin
        Form.ModalResult := mrCancel;
        Key := 0;
      end;
  end;
end;

procedure TBookmarkPicker.FormKeyPress(Sender: TObject; var Key: Char);
var
  N: Char;
  I: Integer;
begin
  N := BookmarkName(Key);
  if N = #0 then Exit;
  Key := #0;
  for I := 0 to High(Marks) do
    if Marks[I].Name = N then
    begin
      SelectRow(I);
      Exit;
    end;
end;

procedure TBookmarkPicker.PreviewLineNumber(Sender: TSynGutterLineNumber;
  ALine: Integer; out AText: string; const ALineInfo: TSynEditGutterLineInfo);
begin
  // the buffer's own line numbers, not the preview's
  AText := Format('%*d', [Sender.DigitCount, PreviewBase + ALine]);
end;

{ the answer of a macro or script: name=<n>, action=ok|cancel }
function Played(const S: string): Char;
var
  L: TStringList;
  Info: TBookmarkInfo;
begin
  Result := #0;
  L := TStringList.Create;
  try
    L.CommaText := S;
    if L.Values['action'] = 'cancel' then Exit;
    // a name, or a line of the old list ("a   main.pas   line 3...")
    Result := BookmarkName(Copy(TrimLeft(L.Values['name']), 1, 1));
    if Result = #0 then
      Err('A bookmark is named 0-9 or a-z.')
    else if not FindBookmark(Result, Info) then
    begin
      if BookmarkScope = bsLocal then
        Err('Bookmark ' + Result + ' is not set in this file.')
      else
        Err('Bookmark ' + Result + ' is not set.');
      Result := #0;
    end;
  finally
    L.Free;
  end;
end;

function AddColumn(LV: TListView; const ACaption: string; AWidth: Integer;
  AAlign: TAlignment = taLeftJustify): TListColumn;
begin
  Result := LV.Columns.Add;
  Result.Caption := ACaption;
  Result.Width := AWidth;
  Result.Alignment := AAlign;
end;

function PickBookmark: Char;
var
  P: TBookmarkPicker;
  S: string;
  L: TStringList;
  Split: TSplitter;
  I, Start: Integer;
begin
  Result := #0;
  if MainForm.PlayEntry('D', S) then Exit(Played(S));
  P := TBookmarkPicker.Create;
  L := TStringList.Create;
  P.Form := TForm.CreateNew(nil);
  try
    P.Marks := ListBookmarks;
    if P.Marks = nil then
    begin
      if BookmarkScope = bsLocal then Msg('No bookmarks in this file.')
      else Msg('No bookmarks are set.');
      Exit;
    end;
    P.HintRow := -1;
    if BookmarkScope = bsLocal then
      P.Form.Caption := 'Go to Bookmark (this file)'
    else
      P.Form.Caption := 'Go to Bookmark';
    P.Form.Position := poMainFormCenter;
    P.Form.Width := EnsureRange(MainForm.Width - 80, 560, 900);
    P.Form.Height := EnsureRange(MainForm.Height - 80, 400, 640);
    P.Form.BorderStyle := bsSizeToolWin;
    P.Form.KeyPreview := True;
    P.Form.OnKeyDown := @P.FormKeyDown;
    P.Form.OnKeyPress := @P.FormKeyPress;
    P.Form.OnShow := @P.FormShow;

    P.List := TListView.Create(P.Form);
    P.List.Parent := P.Form;
    P.List.Align := alTop;
    P.List.Height := P.Form.Height * 2 div 5;
    P.List.BorderSpacing.Around := 6;
    P.List.ViewStyle := vsReport;
    P.List.ReadOnly := True;
    P.List.RowSelect := True;
    P.List.MultiSelect := False;
    P.List.HideSelection := False;
    P.List.ShowHint := True;
    AddColumn(P.List, 'Bookmark', 80);
    AddColumn(P.List, 'File', 180);
    AddColumn(P.List, 'Line', 70, taRightJustify);
    AddColumn(P.List, 'Path', 300);
    P.List.OnSelectItem := @P.ListSelect;
    P.List.OnDblClick := @P.ListDblClick;
    P.List.OnMouseMove := @P.ListMouseMove;
    P.List.OnResize := @P.ListResize;

    Split := TSplitter.Create(P.Form);
    Split.Parent := P.Form;
    Split.Align := alTop;
    Split.Top := P.List.Top + P.List.Height + 10;
    Split.ResizeStyle := rsUpdate;

    P.Preview := TSynEdit.Create(P.Form);
    P.Preview.Parent := P.Form;
    P.Preview.Align := alClient;
    P.Preview.BorderSpacing.Left := 6;
    P.Preview.BorderSpacing.Right := 6;
    P.Preview.BorderSpacing.Bottom := 6;
    P.Preview.ReadOnly := True;
    P.Preview.TabStop := False;
    P.Preview.Font.Name := EditorOptions.FontName;
    if EditorOptions.FontSize > 0 then P.Preview.Font.Size := EditorOptions.FontSize;
    P.Preview.Font.Pitch := fpFixed;
    P.Preview.TabWidth := EditorOptions.TabWidth;
    P.Preview.Color := EditorOptions.Bg;
    P.Preview.Font.Color := EditorOptions.Fg;
    P.Preview.RightEdge := -1;
    P.Preview.Options := P.Preview.Options - [eoScrollPastEol];
    // the bookmark's line stands out like a selection
    P.Preview.LineHighlightColor.Background := EditorOptions.SelBg;
    P.Preview.LineHighlightColor.Foreground := EditorOptions.SelFg;
    P.Preview.Gutter.Visible := True;
    P.Preview.Gutter.LineNumberPart.Visible := True;
    P.Preview.Gutter.LineNumberPart.OnFormatLineNumber := @P.PreviewLineNumber;
    for I := 0 to P.Preview.Gutter.Parts.Count - 1 do
      if not (P.Preview.Gutter.Parts[I] is TSynGutterLineNumber) then
        P.Preview.Gutter.Parts[I].Visible := False;
    P.Preview.OnResize := @P.PreviewResize;

    P.Fill;
    // start on a bookmark of the current file when there is one
    Start := 0;
    for I := 0 to High(P.Marks) do
      if P.Marks[I].Buffer = CurBuffer then
      begin
        Start := I;
        Break;
      end;
    P.SelectRow(Start);
    P.ShowPreview;
    P.Form.ActiveControl := P.List;

    PrepareModal(P.Form);
    if (P.Form.ShowModal = mrOK) and (P.Selected >= 0) then
    begin
      Result := P.Marks[P.Selected].Name;
      L.Values['name'] := Result;
      L.Values['action'] := 'ok';
    end
    else
      L.Values['action'] := 'cancel';
    MainForm.RecordEntry('D:' + L.CommaText);
  finally
    Application.RemoveAsyncCalls(P);
    P.Form.Free;
    L.Free;
    P.Free;
  end;
end;

end.
