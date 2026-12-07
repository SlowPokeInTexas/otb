unit folddlg;

{ The fold rules dialog: the current buffer's fold rules in a list, an
  editor for the one selected, and a regex tester.

  - A rule is a regex pair (begin / end expressions: every block of the file
    they enclose) or a line range (start / stop lines, a block marked by
    hand), with a state: expanded, collapsed or hidden.
  - Expressions are checked as they are typed: a bad one turns its box red,
    says why, and the rules cannot be saved until it is fixed.
  - With a block marked, "Generate regex" makes a begin / end pair from the
    block's first and last lines, so other blocks like it fold too; the
    count of blocks it matches in the file shows at once.
  - The tester runs the selected rule on text of your own (the file's text
    to start with): the blocks it finds are listed and folded in the
    preview the way the rule's state says.

  Apply and OK store the rules with the file (context database) and fold
  the window as they say. A macro records the dialog as one 'D:' entry
  (the rules as JSON); playing it back sets them without the dialog. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, Math, Forms, Controls, StdCtrls, ExtCtrls, ComCtrls, Spin,
  Graphics, LCLType, SynEdit, SynEditTypes, SynEditFoldedView, fpjson, jsonparser, folding;

type
  { stores and applies Rules for the dialog's buffer; '' or an error }
  TFoldRulesApply = function(const Rules: TFoldRules): string of object;

{ shows the dialog for a buffer with the fold highlighter H whose text is
  Lines. NewFirst..NewLast (0-based, NewFirst < 0: none) is a marked block:
  the dialog starts on a new line rule for it. Apply stores the rules.
  True when OK was pressed. }
function FoldRulesDialog(const ATitle: string; H: TFoldHighlighter; Lines: TStrings;
  NewFirst, NewLast: Integer; Apply: TFoldRulesApply): Boolean;

{ the rules as JSON, and back (raises on bad JSON or a bad rule) }
function FoldRulesToJson(const R: TFoldRules): string;
function FoldRulesFromJson(const S: string): TFoldRules;

implementation

uses
  main, editorframe;

const
  KindNames: array[TFoldRuleKind] of string = ('regex', 'lines');

function FoldRulesToJson(const R: TFoldRules): string;
var
  A: TJSONArray;
  O: TJSONObject;
  I: Integer;
begin
  A := TJSONArray.Create;
  try
    for I := 0 to High(R) do
    begin
      O := TJSONObject.Create;
      O.Add('kind', KindNames[R[I].Kind]);
      if R[I].Name <> '' then O.Add('name', R[I].Name);
      if R[I].Kind = frRegex then
      begin
        O.Add('begin', R[I].BeginRe);
        O.Add('end', R[I].EndRe);
      end
      else
      begin
        O.Add('first', R[I].First + 1);
        O.Add('last', R[I].Last + 1);
      end;
      O.Add('state', FoldStateName(R[I].State));
      A.Add(O);
    end;
    Result := A.AsJSON;
  finally
    A.Free;
  end;
end;

function FoldRulesFromJson(const S: string): TFoldRules;
var
  J: TJSONData;
  O: TJSONObject;
  I: Integer;
  St: TFoldState;
  E: string;
begin
  Result := nil;
  J := GetJSON(S);
  try
    if not (J is TJSONArray) then raise Exception.Create('fold rules: a JSON array expected');
    SetLength(Result, J.Count);
    for I := 0 to J.Count - 1 do
    begin
      if not (J.Items[I] is TJSONObject) then
        raise Exception.CreateFmt('fold rule %d: an object expected', [I + 1]);
      O := TJSONObject(J.Items[I]);
      if O.Get('kind', 'regex') = 'lines' then
        Result[I] := NewFoldRule(frLines)
      else
        Result[I] := NewFoldRule(frRegex);
      Result[I].Name := O.Get('name', '');
      Result[I].BeginRe := O.Get('begin', '');
      Result[I].EndRe := O.Get('end', '');
      Result[I].First := O.Get('first', 0) - 1;
      Result[I].Last := O.Get('last', 0) - 1;
      if ParseFoldState(O.Get('state', 'collapsed'), St) then Result[I].State := St;
      E := CheckRule(Result[I]);
      if E <> '' then raise Exception.CreateFmt('fold rule %d: %s', [I + 1, E]);
    end;
  finally
    J.Free;
  end;
end;

{ ---- the dialog ---- }

type
  TSynEditAccess = class(TSynEdit);

  TFoldRulesDlg = class
  private
    FLoading: Boolean;
    FPos: Integer;
    function NextPos: Integer;
    procedure Row(Parent: TWinControl; const ACaption: string; C: TControl;
      out Panel: TPanel; LabelWidth: Integer = 90);
    function MakeButton(Parent: TWinControl; const ACaption: string;
      AOnClick: TNotifyEvent; AAlign: TAlign = alLeft): TButton;
    function RuleText(const R: TFoldRule): string;
    function BlockText(const B: TFoldBlock): string;
    procedure FillList;
    procedure ShowRule;
    procedure StoreRule;
    procedure CheckAll;
    procedure Recount;
    procedure RunTest;
    procedure KindClick(Sender: TObject);
    procedure FieldChange(Sender: TObject);
    procedure RegexChange(Sender: TObject);
    procedure ListSelect(Sender: TObject; Item: TListItem; Selected: Boolean);
    procedure NewRegexClick(Sender: TObject);
    procedure NewLinesClick(Sender: TObject);
    procedure DeleteClick(Sender: TObject);
    procedure UpClick(Sender: TObject);
    procedure DownClick(Sender: TObject);
    procedure GenerateClick(Sender: TObject);
    procedure UseBlockClick(Sender: TObject);
    procedure ApplyClick(Sender: TObject);
    procedure OkClick(Sender: TObject);
    procedure TimerTick(Sender: TObject);
    procedure LoadTextClick(Sender: TObject);
    procedure ClearTextClick(Sender: TObject);
    procedure TestTextChange(Sender: TObject);
    procedure TestListClick(Sender: TObject);
    procedure Changed(Test: Boolean);
    procedure AddRule(const R: TFoldRule);
  public
    Form: TForm;
    H: TFoldHighlighter;
    Lines: TStrings;
    Rules: TFoldRules;
    Cur: Integer;
    BlockFirst, BlockLast: Integer;
    OnApply: TFoldRulesApply;
    Valid: Boolean;
    // controls
    List: TListView;
    RbRegex, RbLines: TRadioButton;
    EdName, EdBegin, EdEnd: TEdit;
    LblBeginErr, LblEndErr, LblMatches, LblStatus, LblBlock, LblTest: TLabel;
    PnBegin, PnEnd, PnLines, PnGen: TPanel;
    SpFirst, SpLast: TSpinEdit;
    RgState: TRadioGroup;
    CbIndent, CbWhole: TCheckBox;
    BtnGenerate, BtnUseBlock, BtnDelete, BtnUp, BtnDown, BtnOk, BtnApply: TButton;
    TestEd: TSynEdit;
    TestH: TFoldHighlighter;
    TestList: TListBox;
    TestBlocks: TFoldBlocks;
    Timer: TTimer;
    TestDirty, TextDirty: Boolean;
    destructor Destroy; override;
    procedure Build(const ATitle: string);
  end;

{ A between colours B and C: Part of 256 from B }
function MixColor(B, C: TColor; Part: Integer): TColor;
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

destructor TFoldRulesDlg.Destroy;
begin
  TestH.Free;
  inherited Destroy;
end;

{ increasing places, so aligned controls line up in the order made }
function TFoldRulesDlg.NextPos: Integer;
begin
  Inc(FPos, 10);
  Result := FPos;
end;

procedure TFoldRulesDlg.Row(Parent: TWinControl; const ACaption: string; C: TControl;
  out Panel: TPanel; LabelWidth: Integer);
var
  L: TLabel;
begin
  Panel := TPanel.Create(Form);
  Panel.BevelOuter := bvNone;
  Panel.Caption := '';
  Panel.Align := alTop;
  Panel.AutoSize := True;
  Panel.BorderSpacing.Top := 3;
  Panel.Top := NextPos;   // after the rows already there
  Panel.Parent := Parent;
  L := TLabel.Create(Form);
  L.Caption := ACaption;
  L.Align := alLeft;
  L.AutoSize := False;
  L.Width := Form.Scale96ToForm(LabelWidth);
  L.Left := NextPos;
  L.Layout := tlCenter;
  L.Parent := Panel;
  if C <> nil then
  begin
    C.Align := alClient;
    C.Parent := Panel;
    L.FocusControl := C as TWinControl;
  end;
end;

function TFoldRulesDlg.MakeButton(Parent: TWinControl; const ACaption: string;
  AOnClick: TNotifyEvent; AAlign: TAlign): TButton;
begin
  Result := TButton.Create(Form);
  Result.Caption := ACaption;
  Result.AutoSize := True;
  Result.Align := AAlign;
  Result.BorderSpacing.Around := 2;
  Result.OnClick := AOnClick;
  // alRight: the first made is the rightmost
  if AAlign = alRight then Result.Left := 1000000 - NextPos else Result.Left := NextPos;
  Result.Parent := Parent;
end;

procedure TFoldRulesDlg.Build(const ATitle: string);
var
  LeftP, RightP, Bottom, TopP, Btns, Btns2, P, TestTop, Info: TPanel;
  Edit: TGroupBox;
  Test: TGroupBox;
  Sp: TSplitter;
  C: TListColumn;
begin
  Form := TForm.CreateNew(nil);
  Form.Caption := ATitle;
  Form.Position := poMainFormCenter;
  Form.BorderStyle := bsSizeable;
  Form.Width := EnsureRange(MainForm.Width - 40, 760, Form.Scale96ToForm(1080));
  Form.Height := EnsureRange(MainForm.Height - 40, 560, Form.Scale96ToForm(740));

  // OK / Apply / Cancel
  Bottom := TPanel.Create(Form);
  Bottom.BevelOuter := bvNone;
  Bottom.Caption := '';
  Bottom.Align := alBottom;
  Bottom.AutoSize := True;
  Bottom.BorderSpacing.Around := 6;
  Bottom.Parent := Form;
  with MakeButton(Bottom, 'Cancel', nil, alRight) do
  begin
    ModalResult := mrCancel;
    Cancel := True;
  end;
  BtnOk := MakeButton(Bottom, 'OK', @OkClick, alRight);
  BtnOk.Default := True;
  BtnApply := MakeButton(Bottom, '&Apply', @ApplyClick, alRight);
  LblStatus := TLabel.Create(Form);
  LblStatus.Align := alClient;
  LblStatus.Layout := tlCenter;
  LblStatus.Parent := Bottom;

  // the rules
  LeftP := TPanel.Create(Form);
  LeftP.BevelOuter := bvNone;
  LeftP.Caption := '';
  LeftP.Align := alLeft;
  LeftP.Width := Form.Scale96ToForm(330);
  LeftP.BorderSpacing.Left := 6;
  LeftP.Parent := Form;
  Sp := TSplitter.Create(Form);
  Sp.Align := alLeft;
  Sp.Left := LeftP.Left + LeftP.Width + 1;
  Sp.Parent := Form;

  TopP := TPanel.Create(Form);
  TopP.BevelOuter := bvNone;
  TopP.Caption := '';
  TopP.Align := alTop;
  TopP.AutoSize := True;
  TopP.Parent := LeftP;
  with TLabel.Create(Form) do
  begin
    Caption := 'Rules (in the order they apply)';
    Align := alTop;
    BorderSpacing.Top := 6;
    Parent := TopP;
  end;
  Btns2 := TPanel.Create(Form);
  Btns2.BevelOuter := bvNone;
  Btns2.Caption := '';
  Btns2.Align := alBottom;
  Btns2.AutoSize := True;
  Btns2.Parent := LeftP;
  BtnDelete := MakeButton(Btns2, '&Delete', @DeleteClick);
  BtnUp := MakeButton(Btns2, 'U&p', @UpClick);
  BtnDown := MakeButton(Btns2, 'Do&wn', @DownClick);
  Btns := TPanel.Create(Form);
  Btns.BevelOuter := bvNone;
  Btns.Caption := '';
  Btns.Align := alBottom;
  Btns.AutoSize := True;
  Btns.Parent := LeftP;
  MakeButton(Btns, 'New &regex rule', @NewRegexClick);
  MakeButton(Btns, 'New &lines rule', @NewLinesClick);
  List := TListView.Create(Form);
  List.ViewStyle := vsReport;
  List.ReadOnly := True;
  List.RowSelect := True;
  List.HideSelection := False;
  List.Align := alClient;
  List.Parent := LeftP;
  C := List.Columns.Add; C.Caption := 'Kind'; C.Width := Form.Scale96ToForm(50);
  C := List.Columns.Add; C.Caption := 'Rule'; C.Width := Form.Scale96ToForm(170);
  C := List.Columns.Add; C.Caption := 'State'; C.Width := Form.Scale96ToForm(70);
  List.OnSelectItem := @ListSelect;

  // the selected rule
  RightP := TPanel.Create(Form);
  RightP.BevelOuter := bvNone;
  RightP.Caption := '';
  RightP.Align := alClient;
  RightP.BorderSpacing.Right := 6;
  RightP.Parent := Form;
  Edit := TGroupBox.Create(Form);
  Edit.Caption := 'Rule';
  Edit.Align := alTop;
  Edit.AutoSize := True;
  Edit.BorderSpacing.Top := 4;
  Edit.ChildSizing.LeftRightSpacing := 6;
  Edit.ChildSizing.TopBottomSpacing := 4;
  Edit.Parent := RightP;

  P := nil;
  Row(Edit, 'Kind', nil, P);
  RbRegex := TRadioButton.Create(Form);
  RbRegex.Caption := 'Regex: begin / end expressions';
  RbRegex.Align := alLeft;
  RbRegex.Left := NextPos;
  RbRegex.AutoSize := True;
  RbRegex.OnClick := @KindClick;
  RbRegex.Parent := P;
  RbLines := TRadioButton.Create(Form);
  RbLines.Caption := 'Lines: start / stop line';
  RbLines.Align := alLeft;
  RbLines.Left := NextPos;
  RbLines.AutoSize := True;
  RbLines.BorderSpacing.Left := 12;
  RbLines.OnClick := @KindClick;
  RbLines.Parent := P;

  EdName := TEdit.Create(Form);
  EdName.TextHint := 'optional label';
  EdName.OnChange := @FieldChange;
  Row(Edit, 'Name', EdName, P);

  EdBegin := TEdit.Create(Form);
  EdBegin.TextHint := 'expression for a block''s first line, e.g. ^\s*#region\b';
  EdBegin.OnChange := @RegexChange;
  Row(Edit, 'Begin', EdBegin, PnBegin);
  LblBeginErr := TLabel.Create(Form);
  LblBeginErr.Font.Color := clRed;
  LblBeginErr.Align := alBottom;
  LblBeginErr.Parent := PnBegin;
  EdEnd := TEdit.Create(Form);
  EdEnd.TextHint := 'expression for its last line, e.g. ^\s*#endregion\b';
  EdEnd.OnChange := @RegexChange;
  Row(Edit, 'End', EdEnd, PnEnd);
  LblEndErr := TLabel.Create(Form);
  LblEndErr.Font.Color := clRed;
  LblEndErr.Align := alBottom;
  LblEndErr.Parent := PnEnd;

  Row(Edit, 'Lines', nil, PnLines);
  SpFirst := TSpinEdit.Create(Form);
  SpFirst.MinValue := 1;
  SpFirst.MaxValue := MaxInt;
  SpFirst.Align := alLeft;
  SpFirst.Left := NextPos;
  SpFirst.Width := Form.Scale96ToForm(90);
  SpFirst.OnChange := @FieldChange;
  SpFirst.Parent := PnLines;
  with TLabel.Create(Form) do
  begin
    Caption := ' to ';
    Align := alLeft;
    Left := NextPos;
    Layout := tlCenter;
    Parent := PnLines;
  end;
  SpLast := TSpinEdit.Create(Form);
  SpLast.MinValue := 1;
  SpLast.MaxValue := MaxInt;
  SpLast.Align := alLeft;
  SpLast.Left := NextPos;
  SpLast.Width := Form.Scale96ToForm(90);
  SpLast.OnChange := @FieldChange;
  SpLast.Parent := PnLines;
  BtnUseBlock := MakeButton(PnLines, 'Use marked block', @UseBlockClick);
  BtnUseBlock.BorderSpacing.Left := 10;

  RgState := TRadioGroup.Create(Form);
  RgState.Caption := 'State';
  RgState.Columns := 3;
  RgState.Items.Add('Expanded');
  RgState.Items.Add('Collapsed (first line shown)');
  RgState.Items.Add('Hidden (no line shown)');
  RgState.AutoSize := True;
  RgState.Align := alTop;
  RgState.Top := NextPos;
  RgState.BorderSpacing.Top := 4;
  RgState.OnClick := @FieldChange;
  RgState.Parent := Edit;

  Row(Edit, 'From block', nil, PnGen);
  BtnGenerate := MakeButton(PnGen, '&Generate regex', @GenerateClick);
  CbIndent := TCheckBox.Create(Form);
  CbIndent.Caption := 'match its indentation';
  CbIndent.Checked := True;
  CbIndent.Align := alLeft;
  CbIndent.Left := NextPos;
  CbIndent.BorderSpacing.Left := 8;
  CbIndent.Parent := PnGen;
  CbWhole := TCheckBox.Create(Form);
  CbWhole.Caption := 'whole lines';
  CbWhole.Hint := 'Match the first and last lines whole, not just their first word';
  CbWhole.ShowHint := True;
  CbWhole.Align := alLeft;
  CbWhole.Left := NextPos;
  CbWhole.BorderSpacing.Left := 8;
  CbWhole.Parent := PnGen;

  Info := TPanel.Create(Form);
  Info.BevelOuter := bvNone;
  Info.Caption := '';
  Info.Align := alTop;
  Info.AutoSize := True;
  Info.Top := NextPos;
  Info.Parent := Edit;
  LblBlock := TLabel.Create(Form);
  LblBlock.Align := alTop;
  LblBlock.Top := NextPos;
  LblBlock.Parent := Info;
  LblMatches := TLabel.Create(Form);
  LblMatches.Align := alTop;
  LblMatches.Top := NextPos;
  LblMatches.Font.Style := [fsBold];
  LblMatches.Parent := Info;

  // the tester
  Test := TGroupBox.Create(Form);
  Test.Caption := 'Regex tester: the selected rule on this text (edit or paste your own)';
  Test.Align := alClient;
  Test.BorderSpacing.Top := 6;
  Test.ChildSizing.LeftRightSpacing := 4;
  Test.ChildSizing.TopBottomSpacing := 4;
  Test.Parent := RightP;
  TestTop := TPanel.Create(Form);
  TestTop.BevelOuter := bvNone;
  TestTop.Caption := '';
  TestTop.Align := alTop;
  TestTop.AutoSize := True;
  TestTop.Parent := Test;
  MakeButton(TestTop, 'Load the file''s text', @LoadTextClick);
  MakeButton(TestTop, 'Clear', @ClearTextClick);
  LblTest := TLabel.Create(Form);
  LblTest.Align := alClient;
  LblTest.Layout := tlCenter;
  LblTest.BorderSpacing.Left := 8;
  LblTest.Parent := TestTop;
  TestList := TListBox.Create(Form);
  TestList.Align := alRight;
  TestList.Width := Form.Scale96ToForm(210);
  TestList.OnClick := @TestListClick;
  TestList.Parent := Test;
  TestEd := TSynEdit.Create(Form);
  TestEd.Align := alClient;
  TestEd.Parent := Test;
  TestEd.Font.Name := EditorOptions.FontName;
  if EditorOptions.FontSize > 0 then TestEd.Font.Size := EditorOptions.FontSize;
  TestEd.Options := TestEd.Options - [eoScrollPastEol];
  TestH := TFoldHighlighter.Create(nil);
  TestH.Attach(TSynEditAccess(TestEd).TextBuffer, nil);
  TestEd.Highlighter := TestH;
  TestEd.OnChange := @TestTextChange;

  Timer := TTimer.Create(Form);
  Timer.Interval := 250;
  Timer.Enabled := False;
  Timer.OnTimer := @TimerTick;
end;

function TFoldRulesDlg.RuleText(const R: TFoldRule): string;
begin
  if R.Kind = frRegex then Result := R.BeginRe + '  ..  ' + R.EndRe
  else Result := Format('lines %d-%d', [R.First + 1, R.Last + 1]);
  if R.Name <> '' then Result := R.Name + ': ' + Result;
end;

function TFoldRulesDlg.BlockText(const B: TFoldBlock): string;
begin
  Result := Format('%d-%d', [B.First + 1, B.Last + 1]);
end;

procedure TFoldRulesDlg.FillList;
var
  I: Integer;
  It: TListItem;
begin
  FLoading := True;
  try
    List.Items.BeginUpdate;
    try
      List.Items.Clear;
      for I := 0 to High(Rules) do
      begin
        It := List.Items.Add;
        It.Caption := KindNames[Rules[I].Kind];
        It.SubItems.Add(RuleText(Rules[I]));
        It.SubItems.Add(FoldStateName(Rules[I].State));
      end;
    finally
      List.Items.EndUpdate;
    end;
    if (Cur >= 0) and (Cur < List.Items.Count) then
    begin
      It := List.Items[Cur];
      It.Selected := True;
      It.Focused := True;
      if List.HandleAllocated then It.MakeVisible(False);
    end;
  finally
    FLoading := False;
  end;
end;

{ the selected rule into the fields }
procedure TFoldRulesDlg.ShowRule;
var
  Has, IsRe: Boolean;
  R: TFoldRule;
begin
  FLoading := True;
  try
    Has := (Cur >= 0) and (Cur <= High(Rules));
    if Has then R := Rules[Cur] else R := NewFoldRule(frRegex);
    IsRe := R.Kind = frRegex;
    RbRegex.Checked := IsRe;
    RbLines.Checked := not IsRe;
    EdName.Text := R.Name;
    EdBegin.Text := R.BeginRe;
    EdEnd.Text := R.EndRe;
    SpFirst.Value := Max(1, R.First + 1);
    SpLast.Value := Max(1, R.Last + 1);
    RgState.ItemIndex := Ord(R.State);
    EdBegin.Enabled := Has and IsRe;
    EdEnd.Enabled := Has and IsRe;
    SpFirst.Enabled := Has and not IsRe;
    SpLast.Enabled := Has and not IsRe;
    BtnUseBlock.Enabled := Has and not IsRe and (BlockFirst >= 0);
    BtnGenerate.Enabled := Has and ((BlockFirst >= 0) or not IsRe);
    RbRegex.Enabled := Has;
    RbLines.Enabled := Has;
    EdName.Enabled := Has;
    RgState.Enabled := Has;
    BtnDelete.Enabled := Has;
    BtnUp.Enabled := Has and (Cur > 0);
    BtnDown.Enabled := Has and (Cur < High(Rules));
  finally
    FLoading := False;
  end;
  CheckAll;
  Changed(True);
end;

{ the fields into the selected rule }
procedure TFoldRulesDlg.StoreRule;
begin
  if (Cur < 0) or (Cur > High(Rules)) then Exit;
  if RbRegex.Checked then Rules[Cur].Kind := frRegex else Rules[Cur].Kind := frLines;
  Rules[Cur].Name := EdName.Text;
  Rules[Cur].BeginRe := EdBegin.Text;
  Rules[Cur].EndRe := EdEnd.Text;
  Rules[Cur].First := SpFirst.Value - 1;
  Rules[Cur].Last := SpLast.Value - 1;
  if RgState.ItemIndex >= 0 then Rules[Cur].State := TFoldState(RgState.ItemIndex);
  if Cur < List.Items.Count then
  begin
    List.Items[Cur].Caption := KindNames[Rules[Cur].Kind];
    List.Items[Cur].SubItems[0] := RuleText(Rules[Cur]);
    List.Items[Cur].SubItems[1] := FoldStateName(Rules[Cur].State);
  end;
end;

{ marks bad expressions; OK and Apply only while every rule is good }
procedure TFoldRulesDlg.CheckAll;

  procedure Mark(E: TEdit; L: TLabel; const Err: string);
  begin
    if (Err = '') or not E.Enabled then
    begin
      E.Color := clDefault;
      L.Caption := '';
      L.Visible := False;
    end
    else
    begin
      E.Color := MixColor(clRed, clWindow, 70);
      L.Caption := Err;
      L.Visible := True;
    end;
  end;

var
  I: Integer;
  E, First: string;
begin
  if (Cur >= 0) and (Cur <= High(Rules)) and (Rules[Cur].Kind = frRegex) then
  begin
    Mark(EdBegin, LblBeginErr, CheckRegex(EdBegin.Text));
    Mark(EdEnd, LblEndErr, CheckRegex(EdEnd.Text));
  end
  else
  begin
    Mark(EdBegin, LblBeginErr, '');
    Mark(EdEnd, LblEndErr, '');
  end;
  First := '';
  for I := 0 to High(Rules) do
  begin
    E := CheckRule(Rules[I]);
    if E <> '' then
    begin
      First := Format('Rule %d: %s', [I + 1, E]);
      Break;
    end;
  end;
  Valid := First = '';
  BtnOk.Enabled := Valid;
  BtnApply.Enabled := Valid;
  if Valid then
  begin
    LblStatus.Font.Color := clDefault;
    LblStatus.Caption := Format('%d rule(s). Apply or OK saves them with the file.', [Length(Rules)]);
  end
  else
  begin
    LblStatus.Font.Color := clRed;
    LblStatus.Caption := First + ' (fix it to save)';
  end;
end;

{ how the selected rule applies to the file }
procedure TFoldRulesDlg.Recount;
var
  B: TFoldBlocks;
  S: string;
  I: Integer;
  R: TFoldRule;
begin
  if BlockFirst >= 0 then
    LblBlock.Caption := Format('Marked block: lines %d-%d.', [BlockFirst + 1, BlockLast + 1])
  else
    LblBlock.Caption := 'Mark a block in the file to make a rule from it.';
  if (Cur < 0) or (Cur > High(Rules)) then
  begin
    LblMatches.Caption := 'No rule selected: add one with New.';
    Exit;
  end;
  R := Rules[Cur];
  if R.Kind = frLines then
  begin
    if CheckRule(R) <> '' then LblMatches.Caption := 'The stop line must be after the start line.'
    else LblMatches.Caption := Format('Folds lines %d-%d of the file.', [R.First + 1, R.Last + 1]);
    Exit;
  end;
  if (CheckRegex(R.BeginRe) <> '') or (CheckRegex(R.EndRe) <> '') then
  begin
    LblMatches.Caption := 'Fix the expressions to see what they fold.';
    Exit;
  end;
  B := FindFoldBlocks(Lines, R.BeginRe, R.EndRe);
  if Length(B) = 0 then
    LblMatches.Caption := 'Matches no block in this file.'
  else
  begin
    S := '';
    for I := 0 to Min(High(B), 7) do
    begin
      if S <> '' then S := S + ', ';
      S := S + BlockText(B[I]);
    end;
    if Length(B) > 8 then S := S + ', ...';
    LblMatches.Caption := Format('Matches %d block(s) in this file: lines %s', [Length(B), S]);
  end;
end;

{ the selected rule on the tester's text }
procedure TFoldRulesDlg.RunTest;
var
  R: TFoldRule;
  Rs: TFoldRules;
  T: TStringList;
  I: Integer;
begin
  TestList.Items.BeginUpdate;
  try
    TestList.Items.Clear;
    TestBlocks := nil;
    Rs := nil;
    if (Cur >= 0) and (Cur <= High(Rules)) and (CheckRule(Rules[Cur]) = '') then
    begin
      R := Rules[Cur];
      if R.Kind = frRegex then
      begin
        T := TStringList.Create;
        try
          T.Text := TestEd.Text;
          TestBlocks := FindFoldBlocks(T, R.BeginRe, R.EndRe);
        finally
          T.Free;
        end;
      end
      else if R.Last < TestEd.Lines.Count then
      begin
        SetLength(TestBlocks, 1);
        TestBlocks[0].First := R.First;
        TestBlocks[0].Last := R.Last;
      end;
      SetLength(Rs, 1);
      Rs[0] := R;
    end;
    for I := 0 to High(TestBlocks) do
      TestList.Items.Add(Format('lines %s: %s', [BlockText(TestBlocks[I]),
        Trim(TestEd.Lines[TestBlocks[I].First])]));
  finally
    TestList.Items.EndUpdate;
  end;
  if Rs = nil then LblTest.Caption := 'No valid rule to test.'
  else LblTest.Caption := Format('%d block(s) found; the preview shows them %s.',
    [Length(TestBlocks), FoldStateName(Rs[0].State)]);
  // fold the preview the way the rule says
  try
    TestH.SetRules(Rs);
  except
    TestH.SetRules(nil);
  end;
  TSynEditFoldedView(TSynEditAccess(TestEd).FoldedTextBuffer).UnfoldAll;
  ApplyRuleStates(TestEd);
end;

procedure TFoldRulesDlg.Changed(Test: Boolean);
begin
  TestDirty := TestDirty or Test;
  TextDirty := True;
  Timer.Enabled := False;
  Timer.Enabled := True;
end;

procedure TFoldRulesDlg.TimerTick(Sender: TObject);
begin
  Timer.Enabled := False;
  if TextDirty then Recount;
  if TestDirty then RunTest;
  TextDirty := False;
  TestDirty := False;
end;

procedure TFoldRulesDlg.KindClick(Sender: TObject);
begin
  if FLoading or (Cur < 0) then Exit;
  // a new line rule starts on the marked block, or the caret's lines
  if RbLines.Checked and (Rules[Cur].Kind = frRegex) and (Rules[Cur].Last <= Rules[Cur].First) then
  begin
    if BlockFirst >= 0 then
    begin
      Rules[Cur].First := BlockFirst;
      Rules[Cur].Last := BlockLast;
    end
    else
    begin
      Rules[Cur].First := 0;
      Rules[Cur].Last := 1;
    end;
    FLoading := True;
    SpFirst.Value := Rules[Cur].First + 1;
    SpLast.Value := Rules[Cur].Last + 1;
    FLoading := False;
  end;
  StoreRule;
  ShowRule;
end;

procedure TFoldRulesDlg.FieldChange(Sender: TObject);
begin
  if FLoading then Exit;
  StoreRule;
  CheckAll;
  Changed(True);
end;

procedure TFoldRulesDlg.RegexChange(Sender: TObject);
begin
  if FLoading then Exit;
  StoreRule;
  CheckAll;
  Changed(True);
end;

procedure TFoldRulesDlg.ListSelect(Sender: TObject; Item: TListItem; Selected: Boolean);
begin
  if FLoading or not Selected or (Item = nil) then Exit;
  Cur := Item.Index;
  ShowRule;
end;

procedure TFoldRulesDlg.AddRule(const R: TFoldRule);
begin
  SetLength(Rules, Length(Rules) + 1);
  Rules[High(Rules)] := R;
  Cur := High(Rules);
  FillList;
  ShowRule;
end;

procedure TFoldRulesDlg.NewRegexClick(Sender: TObject);
var
  R: TFoldRule;
  B, E: string;
begin
  R := NewFoldRule(frRegex);
  // from the marked block, when there is one
  if BlockFirst >= 0 then
  begin
    SuggestFoldRegex(Lines, BlockFirst, BlockLast, CbIndent.Checked, CbWhole.Checked, B, E);
    R.BeginRe := B;
    R.EndRe := E;
  end;
  AddRule(R);
  if EdBegin.CanFocus then EdBegin.SetFocus;
end;

procedure TFoldRulesDlg.NewLinesClick(Sender: TObject);
var
  R: TFoldRule;
begin
  R := NewFoldRule(frLines);
  if BlockFirst >= 0 then
  begin
    R.First := BlockFirst;
    R.Last := BlockLast;
  end
  else
  begin
    R.First := 0;
    R.Last := Min(1, Max(0, Lines.Count - 1));
  end;
  AddRule(R);
end;

procedure TFoldRulesDlg.DeleteClick(Sender: TObject);
begin
  if (Cur < 0) or (Cur > High(Rules)) then Exit;
  Delete(Rules, Cur, 1);
  if Cur > High(Rules) then Cur := High(Rules);
  FillList;
  ShowRule;
end;

procedure TFoldRulesDlg.UpClick(Sender: TObject);
var
  T: TFoldRule;
begin
  if (Cur <= 0) or (Cur > High(Rules)) then Exit;
  T := Rules[Cur - 1];
  Rules[Cur - 1] := Rules[Cur];
  Rules[Cur] := T;
  Dec(Cur);
  FillList;
  ShowRule;
end;

procedure TFoldRulesDlg.DownClick(Sender: TObject);
var
  T: TFoldRule;
begin
  if (Cur < 0) or (Cur >= High(Rules)) then Exit;
  T := Rules[Cur + 1];
  Rules[Cur + 1] := Rules[Cur];
  Rules[Cur] := T;
  Inc(Cur);
  FillList;
  ShowRule;
end;

{ a regex pair from the marked block (or the line rule's lines): the rule
  becomes a regex rule, so blocks like it fold too }
procedure TFoldRulesDlg.GenerateClick(Sender: TObject);
var
  A, Z: Integer;
  B, E: string;
begin
  if (Cur < 0) or (Cur > High(Rules)) then Exit;
  if BlockFirst >= 0 then
  begin
    A := BlockFirst;
    Z := BlockLast;
  end
  else if Rules[Cur].Kind = frLines then
  begin
    A := Rules[Cur].First;
    Z := Rules[Cur].Last;
  end
  else
    Exit;
  SuggestFoldRegex(Lines, A, Z, CbIndent.Checked, CbWhole.Checked, B, E);
  Rules[Cur].Kind := frRegex;
  Rules[Cur].BeginRe := B;
  Rules[Cur].EndRe := E;
  FillList;
  ShowRule;
  Recount;
end;

procedure TFoldRulesDlg.UseBlockClick(Sender: TObject);
begin
  if (BlockFirst < 0) or (Cur < 0) then Exit;
  FLoading := True;
  SpFirst.Value := BlockFirst + 1;
  SpLast.Value := BlockLast + 1;
  FLoading := False;
  StoreRule;
  CheckAll;
  Changed(True);
end;

procedure TFoldRulesDlg.ApplyClick(Sender: TObject);
var
  E: string;
begin
  StoreRule;
  CheckAll;
  if not Valid then Exit;
  E := '';
  if Assigned(OnApply) then E := OnApply(Rules);
  if E <> '' then
  begin
    LblStatus.Font.Color := clRed;
    LblStatus.Caption := E;
  end
  else
    LblStatus.Caption := 'Applied and saved.';
end;

procedure TFoldRulesDlg.OkClick(Sender: TObject);
begin
  StoreRule;
  CheckAll;
  if Valid then Form.ModalResult := mrOK;
end;

procedure TFoldRulesDlg.LoadTextClick(Sender: TObject);
begin
  TestEd.Lines.Assign(Lines);
  Changed(True);
end;

procedure TFoldRulesDlg.ClearTextClick(Sender: TObject);
begin
  TestEd.Lines.Clear;
  if TestEd.CanFocus then TestEd.SetFocus;
  Changed(True);
end;

procedure TFoldRulesDlg.TestTextChange(Sender: TObject);
begin
  TestDirty := True;
  Timer.Enabled := False;
  Timer.Enabled := True;
end;

procedure TFoldRulesDlg.TestListClick(Sender: TObject);
var
  I: Integer;
begin
  I := TestList.ItemIndex;
  if (I < 0) or (I > High(TestBlocks)) then Exit;
  TSynEditFoldedView(TSynEditAccess(TestEd).FoldedTextBuffer).UnfoldAll;
  TestEd.CaretXY := Point(1, TestBlocks[I].First + 1);
  TestEd.BlockBegin := Point(1, TestBlocks[I].First + 1);
  TestEd.BlockEnd := Point(Length(TestEd.Lines[TestBlocks[I].Last]) + 1, TestBlocks[I].Last + 1);
  TestEd.TopLine := Max(1, TestBlocks[I].First - 2);
end;

{ ---- running it ---- }

function FoldRulesDialog(const ATitle: string; H: TFoldHighlighter; Lines: TStrings;
  NewFirst, NewLast: Integer; Apply: TFoldRulesApply): Boolean;
var
  D: TFoldRulesDlg;
  S, E: string;
  R: TFoldRule;
begin
  Result := False;
  if MainForm.PlayEntry('D', S) then
  begin
    // a macro's answer: the rules it recorded, or cancel
    if (S = '') or (S = 'cancel') then Exit;
    E := Apply(FoldRulesFromJson(S));
    if E <> '' then raise Exception.Create(E);
    Exit(True);
  end;
  D := TFoldRulesDlg.Create;
  try
    D.H := H;
    D.Lines := Lines;
    D.Rules := H.GetRules;
    D.OnApply := Apply;
    D.BlockFirst := NewFirst;
    D.BlockLast := NewLast;
    if (NewFirst < 0) or (NewLast <= NewFirst) then
    begin
      D.BlockFirst := -1;
      D.BlockLast := -1;
    end;
    D.Cur := 0;
    D.Build(ATitle);
    D.TestEd.Lines.Assign(Lines);
    if D.BlockFirst >= 0 then
    begin
      // a new rule for the marked block: lines, with the regex a click away
      R := NewFoldRule(frLines);
      R.First := D.BlockFirst;
      R.Last := D.BlockLast;
      SetLength(D.Rules, Length(D.Rules) + 1);
      D.Rules[High(D.Rules)] := R;
      D.Cur := High(D.Rules);
      D.TestEd.TopLine := Max(1, D.BlockFirst - 2);
    end;
    if Length(D.Rules) = 0 then D.Cur := -1;
    D.FillList;
    D.ShowRule;
    D.Recount;
    D.RunTest;
    if D.BlockFirst >= 0 then D.Form.ActiveControl := D.BtnGenerate
    else D.Form.ActiveControl := D.List;
    Result := D.Form.ShowModal = mrOK;
    if Result then
    begin
      E := Apply(D.Rules);
      if E <> '' then raise Exception.Create(E);
      MainForm.RecordEntry('D:' + FoldRulesToJson(D.Rules));
    end
    else
      MainForm.RecordEntry('D:cancel');
  finally
    if D.TestEd <> nil then D.TestEd.Highlighter := nil;
    D.Form.Free;
    D.Free;
  end;
end;

end.
