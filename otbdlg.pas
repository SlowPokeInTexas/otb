unit otbdlg;

{ Dialog boxes for the menu commands, laid out after Multi-Edit's.

  A TOtbDialog is built in code from rows (labelled text boxes, check boxes,
  radio groups, numbers) bound to named values. Execute shows it modally and
  returns the action of the button pressed ('' = cancelled). Values are read
  and written by name, so a dialog's answer is recorded in a keystroke macro
  as one 'D:' entry (the values plus action=...) and played back without
  showing the dialog. Scripts and tests drive dialogs the same way (see
  app.play's "command" and "dialog" entries). }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, Math, Forms, Controls, StdCtrls, ExtCtrls, ComCtrls, Spin,
  Dialogs, Graphics, LCLType;

type
  TOtbDialog = class;

  { runs for a button that does not close the dialog }
  TDlgButtonEvent = procedure(Dlg: TOtbDialog; const Action: string);

  TDlgButton = record
    Button: TButton;
    Action: string;
    Page: Integer;       // -1: always shown; else only on that page
    IsDefault, Closes: Boolean;
  end;

  TOtbDialog = class
  private
    FForm: TForm;
    FBody: TPanel;
    FPages: TPageControl;
    FPageBodies: TList;
    FButtonRow: TPanel;
    FButtons: array of TDlgButton;
    FValues: TStringList;      // name=value
    FControls: TStringList;    // name -> control
    FRadioNames: TStringList;  // name=comma list of item values
    FHistory: TStringList;     // control name=history list name
    FAction: string;
    FOrder: Integer;
    FLabelWidth: Integer;
    FLive: Boolean;
    FOnButton: TDlgButtonEvent;
    function Px(N: Integer): Integer;
    procedure ButtonClick(Sender: TObject);
    procedure DirClick(Sender: TObject);
    procedure PageChange(Sender: TObject);
    procedure Place(C: TControl; Parent: TWinControl);
    function Container(Parent: TWinControl): TWinControl;
    function Row(Parent: TWinControl; const ACaption: string; out Lbl: TLabel): TPanel;
    procedure Bind(const Name: string; C: TControl);
    procedure LoadControl(I: Integer);
    procedure StoreControl(I: Integer);
    function GetValue(const Name: string): string;
    procedure SetValue(const Name, V: string);
    function DefaultAction: string;
    procedure SizePages;
  public
    constructor Create(const ATitle: string; AWidth: Integer = 460; ALabelWidth: Integer = 110);
    destructor Destroy; override;
    { a tab; the controls added to it go on that page }
    function AddPage(const ACaption: string): TWinControl;
    function AddGroup(Parent: TWinControl; const ACaption: string): TWinControl;
    procedure AddColumns(Parent: TWinControl; out Left, Right: TWinControl);
    { Parent nil = the dialog body (or the last page added) }
    procedure AddText(Parent: TWinControl; const Name, ACaption: string;
      const History: string = '');
    procedure AddDir(Parent: TWinControl; const Name, ACaption: string;
      const History: string = '');
    procedure AddInfo(Parent: TWinControl; const Name, ACaption: string);
    { a text box with a drop-down list of Items }
    procedure AddChoice(Parent: TWinControl; const Name, ACaption: string; Items: TStrings);
    procedure AddCheck(Parent: TWinControl; const Name, ACaption: string);
    { Items are 'value=&Caption' }
    procedure AddRadio(Parent: TWinControl; const Name, ACaption: string;
      const Items: array of string; Columns: Integer = 1);
    procedure AddNumber(Parent: TWinControl; const Name, ACaption: string;
      AMin, AMax: Integer);
    function AddLabel(Parent: TWinControl; const ACaption: string): TLabel;
    { Page: -1 shows the button always, else only while that tab is up.
      Action 'cancel' is the Esc button. Closes=False buttons call OnButton. }
    procedure AddButton(const ACaption, Action: string; IsDefault: Boolean = False;
      Page: Integer = -1; Closes: Boolean = True; AMinWidth: Integer = 84);
    function Execute: string;
    function Bool(const Name: string): Boolean;
    function Int(const Name: string; Default: Int64 = 0): Int64;
    procedure SetBool(const Name: string; B: Boolean);
    procedure Enable(const Name: string; On: Boolean);
    property Values[const Name: string]: string read GetValue write SetValue; default;
    property OnButton: TDlgButtonEvent read FOnButton write FOnButton;
    property Form: TForm read FForm;
  end;

{ the Yes/No/Global/One question at each match of a prompted replace;
  returns y, n, g, o or #0 (cancel) }
function AskReplaceDialog: Char;

{ remembered entries of the text boxes, by list name (newest first) }
function History(const ListName: string): TStringList;
procedure AddHistory(const ListName, S: string);

implementation

uses
  main;

var
  Histories: TStringList = nil;

function History(const ListName: string): TStringList;
var
  I: Integer;
begin
  if Histories = nil then
  begin
    Histories := TStringList.Create;
    Histories.OwnsObjects := True;
    Histories.Sorted := True;
  end;
  I := Histories.IndexOf(ListName);
  if I < 0 then
    I := Histories.AddObject(ListName, TStringList.Create);
  Result := TStringList(Histories.Objects[I]);
end;

procedure AddHistory(const ListName, S: string);
var
  H: TStringList;
  I: Integer;
begin
  if (ListName = '') or (S = '') then Exit;
  H := History(ListName);
  I := H.IndexOf(S);
  if I >= 0 then H.Delete(I);
  H.Insert(0, S);
  while H.Count > 20 do H.Delete(H.Count - 1);
end;

function OneLine(const S: string): string;
begin
  Result := StringReplace(StringReplace(S, #13, ' ', [rfReplaceAll]), #10, ' ', [rfReplaceAll]);
end;

{ TOtbDialog }

constructor TOtbDialog.Create(const ATitle: string; AWidth: Integer; ALabelWidth: Integer);
begin
  FValues := TStringList.Create;
  FControls := TStringList.Create;
  FRadioNames := TStringList.Create;
  FHistory := TStringList.Create;
  FPageBodies := TList.Create;
  FForm := TForm.CreateNew(nil);
  FForm.Caption := ATitle;
  FForm.BorderStyle := bsDialog;
  FForm.Position := poMainFormCenter;
  FForm.AutoSize := True;
  FForm.KeyPreview := False;
  FLabelWidth := Px(ALabelWidth);
  FBody := TPanel.Create(FForm);
  FBody.BevelOuter := bvNone;
  FBody.Caption := '';
  FBody.AutoSize := True;
  FBody.Constraints.MinWidth := Px(AWidth);
  FBody.BorderSpacing.Around := Px(8);
  FBody.Top := 0;
  FBody.Parent := FForm;
  FBody.Align := alTop;
  FButtonRow := TPanel.Create(FForm);
  FButtonRow.BevelOuter := bvNone;
  FButtonRow.Caption := '';
  FButtonRow.AutoSize := True;
  FButtonRow.ChildSizing.Layout := cclLeftToRightThenTopToBottom;
  FButtonRow.ChildSizing.ControlsPerLine := 100;
  FButtonRow.ChildSizing.HorizontalSpacing := Px(6);
  FButtonRow.BorderSpacing.Left := Px(8);
  FButtonRow.BorderSpacing.Right := Px(8);
  FButtonRow.BorderSpacing.Bottom := Px(8);
  FButtonRow.Top := 10000;
  FButtonRow.Parent := FForm;
  FButtonRow.Align := alTop;
end;

destructor TOtbDialog.Destroy;
begin
  FForm.Free;
  FValues.Free;
  FControls.Free;
  FRadioNames.Free;
  FHistory.Free;
  FPageBodies.Free;
  inherited Destroy;
end;

function TOtbDialog.Px(N: Integer): Integer;
begin
  Result := MulDiv(N, Screen.PixelsPerInch, 96);
end;

procedure TOtbDialog.Place(C: TControl; Parent: TWinControl);
begin
  Inc(FOrder);
  C.Top := FOrder * 100;   // keeps alTop controls in the order added
  C.Parent := Parent;
  C.Align := alTop;
  C.BorderSpacing.Top := Px(3);
end;

function TOtbDialog.Container(Parent: TWinControl): TWinControl;
begin
  if Parent <> nil then Exit(Parent);
  if FPageBodies.Count > 0 then
    Result := TWinControl(FPageBodies[FPageBodies.Count - 1])
  else
    Result := FBody;
end;

function TOtbDialog.Row(Parent: TWinControl; const ACaption: string; out Lbl: TLabel): TPanel;
begin
  Result := TPanel.Create(FForm);
  Result.BevelOuter := bvNone;
  Result.Caption := '';
  Result.AutoSize := True;
  Place(Result, Container(Parent));
  Lbl := TLabel.Create(FForm);
  Lbl.Caption := ACaption;
  Lbl.AutoSize := False;
  Lbl.Width := FLabelWidth;
  Lbl.Layout := tlCenter;
  Lbl.Parent := Result;
  Lbl.Align := alLeft;
end;

procedure TOtbDialog.Bind(const Name: string; C: TControl);
begin
  FControls.AddObject(Name, C);
end;

function TOtbDialog.AddPage(const ACaption: string): TWinControl;
var
  Sheet: TTabSheet;
  P: TPanel;
begin
  if FPages = nil then
  begin
    FPages := TPageControl.Create(FForm);
    Place(FPages, FBody);
    FPages.BorderSpacing.Top := 0;
    FPages.OnChange := @PageChange;
  end;
  Sheet := FPages.AddTabSheet;
  Sheet.Caption := ACaption;
  P := TPanel.Create(FForm);
  P.BevelOuter := bvNone;
  P.Caption := '';
  P.AutoSize := True;
  P.BorderSpacing.Around := Px(6);
  P.Parent := Sheet;
  P.Align := alTop;
  FPageBodies.Add(P);
  Result := P;
end;

function TOtbDialog.AddGroup(Parent: TWinControl; const ACaption: string): TWinControl;
var
  G: TGroupBox;
begin
  G := TGroupBox.Create(FForm);
  G.Caption := ACaption;
  G.AutoSize := True;
  G.ChildSizing.LeftRightSpacing := Px(6);
  G.ChildSizing.TopBottomSpacing := Px(3);
  Place(G, Container(Parent));
  G.BorderSpacing.Top := Px(6);
  Result := G;
end;

procedure TOtbDialog.AddColumns(Parent: TWinControl; out Left, Right: TWinControl);
var
  P, L, R: TPanel;
begin
  P := TPanel.Create(FForm);
  P.BevelOuter := bvNone;
  P.Caption := '';
  P.AutoSize := True;
  Place(P, Container(Parent));
  L := TPanel.Create(FForm);
  L.BevelOuter := bvNone;
  L.Caption := '';
  L.AutoSize := True;
  L.Constraints.MinWidth := FBody.Constraints.MinWidth div 2 - Px(10);
  L.Parent := P;
  L.Align := alLeft;
  R := TPanel.Create(FForm);
  R.BevelOuter := bvNone;
  R.Caption := '';
  R.AutoSize := True;
  R.BorderSpacing.Left := Px(8);
  R.Parent := P;
  R.Align := alClient;
  Left := L;
  Right := R;
end;

procedure TOtbDialog.AddText(Parent: TWinControl; const Name, ACaption: string;
  const History: string);
var
  P: TPanel;
  Lbl: TLabel;
  C: TWinControl;
begin
  P := Row(Parent, ACaption, Lbl);
  if History <> '' then
  begin
    C := TComboBox.Create(FForm);
    TComboBox(C).Style := csDropDown;
    TComboBox(C).AutoComplete := False;
    FHistory.Values[Name] := History;
  end
  else
    C := TEdit.Create(FForm);
  C.Parent := P;
  C.Align := alClient;
  Lbl.FocusControl := C;
  Bind(Name, C);
end;

procedure TOtbDialog.AddDir(Parent: TWinControl; const Name, ACaption: string;
  const History: string);
var
  P: TPanel;
  B: TButton;
begin
  AddText(Parent, Name, ACaption, History);
  P := TPanel(TControl(FControls.Objects[FControls.Count - 1]).Parent);
  B := TButton.Create(FForm);
  B.Caption := '...';
  B.Width := Px(32);
  B.Tag := FControls.Count - 1;
  B.OnClick := @DirClick;
  B.BorderSpacing.Left := Px(4);
  B.Parent := P;
  B.Align := alRight;
end;

procedure TOtbDialog.AddInfo(Parent: TWinControl; const Name, ACaption: string);
var
  P: TPanel;
  Lbl: TLabel;
  E: TEdit;
begin
  P := Row(Parent, ACaption, Lbl);
  E := TEdit.Create(FForm);
  E.ReadOnly := True;
  E.TabStop := False;
  E.Parent := P;
  E.Align := alClient;
  Bind(Name, E);
end;

procedure TOtbDialog.AddChoice(Parent: TWinControl; const Name, ACaption: string;
  Items: TStrings);
var
  P: TPanel;
  Lbl: TLabel;
  C: TComboBox;
begin
  P := Row(Parent, ACaption, Lbl);
  C := TComboBox.Create(FForm);
  C.Style := csDropDown;
  C.AutoComplete := True;
  C.DropDownCount := 20;
  C.Items.Assign(Items);
  C.Parent := P;
  C.Align := alClient;
  Lbl.FocusControl := C;
  Bind(Name, C);
end;

procedure TOtbDialog.AddCheck(Parent: TWinControl; const Name, ACaption: string);
var
  C: TCheckBox;
begin
  C := TCheckBox.Create(FForm);
  C.Caption := ACaption;
  Place(C, Container(Parent));
  Bind(Name, C);
end;

procedure TOtbDialog.AddRadio(Parent: TWinControl; const Name, ACaption: string;
  const Items: array of string; Columns: Integer);
var
  G: TRadioGroup;
  Names: TStringList;
  I, P: Integer;
begin
  G := TRadioGroup.Create(FForm);
  G.Caption := ACaption;
  G.AutoSize := True;
  G.Columns := Columns;
  G.ChildSizing.LeftRightSpacing := Px(6);
  Names := TStringList.Create;
  try
    for I := 0 to High(Items) do
    begin
      P := Pos('=', Items[I]);
      Names.Add(Copy(Items[I], 1, P - 1));
      G.Items.Add(Copy(Items[I], P + 1, MaxInt));
    end;
    FRadioNames.Values[Name] := Names.CommaText;
  finally
    Names.Free;
  end;
  Place(G, Container(Parent));
  G.BorderSpacing.Top := Px(6);
  Bind(Name, G);
end;

procedure TOtbDialog.AddNumber(Parent: TWinControl; const Name, ACaption: string;
  AMin, AMax: Integer);
var
  P: TPanel;
  Lbl: TLabel;
  S: TSpinEdit;
begin
  P := Row(Parent, ACaption, Lbl);
  S := TSpinEdit.Create(FForm);
  S.MinValue := AMin;
  S.MaxValue := AMax;
  S.Width := Px(90);
  S.Left := FLabelWidth + 10;   // after the label (both are alLeft)
  S.Parent := P;
  S.Align := alLeft;
  Lbl.FocusControl := S;
  Bind(Name, S);
end;

function TOtbDialog.AddLabel(Parent: TWinControl; const ACaption: string): TLabel;
begin
  Result := TLabel.Create(FForm);
  Result.Caption := ACaption;   // one line: wrapped labels overstate their height
  Place(Result, Container(Parent));
end;

procedure TOtbDialog.AddButton(const ACaption, Action: string; IsDefault: Boolean;
  Page: Integer; Closes: Boolean; AMinWidth: Integer);
var
  B: TButton;
  N: Integer;
begin
  B := TButton.Create(FForm);
  B.Caption := ACaption;
  B.AutoSize := True;
  B.Constraints.MinWidth := Px(AMinWidth);
  B.Parent := FButtonRow;
  B.OnClick := @ButtonClick;
  if Action = 'cancel' then B.Cancel := True;
  N := Length(FButtons);
  SetLength(FButtons, N + 1);
  B.Tag := N;
  FButtons[N].Button := B;
  FButtons[N].Action := Action;
  FButtons[N].Page := Page;
  FButtons[N].IsDefault := IsDefault;
  FButtons[N].Closes := Closes;
end;

procedure TOtbDialog.ButtonClick(Sender: TObject);
var
  N: Integer;
begin
  N := TButton(Sender).Tag;
  if FButtons[N].Action = 'cancel' then
    FForm.ModalResult := mrCancel
  else if FButtons[N].Closes then
  begin
    FAction := FButtons[N].Action;
    FForm.ModalResult := mrOK;
  end
  else if Assigned(FOnButton) then
    FOnButton(Self, FButtons[N].Action);
end;

procedure TOtbDialog.DirClick(Sender: TObject);
var
  D: TSelectDirectoryDialog;
  C: TControl;
begin
  C := TControl(FControls.Objects[TButton(Sender).Tag]);
  D := TSelectDirectoryDialog.Create(nil);
  try
    D.InitialDir := C.Caption;
    if C is TComboBox then D.InitialDir := TComboBox(C).Text;
    if D.Execute then
      if C is TComboBox then TComboBox(C).Text := D.FileName
      else TEdit(C).Text := D.FileName;
  finally
    D.Free;
  end;
end;

procedure TOtbDialog.PageChange(Sender: TObject);
var
  I, Pg: Integer;
begin
  if FPages = nil then Pg := -1 else Pg := FPages.ActivePageIndex;
  for I := 0 to High(FButtons) do
  begin
    FButtons[I].Button.Visible := (FButtons[I].Page < 0) or (FButtons[I].Page = Pg);
    FButtons[I].Button.Default := FButtons[I].IsDefault and FButtons[I].Button.Visible;
  end;
end;

function TOtbDialog.DefaultAction: string;
var
  I, Pg: Integer;
begin
  Pg := StrToIntDef(FValues.Values['_page'], 0);
  if FPages = nil then Pg := -1;
  for I := 0 to High(FButtons) do
    if FButtons[I].IsDefault and ((FButtons[I].Page < 0) or (FButtons[I].Page = Pg)) then
      Exit(FButtons[I].Action);
  Result := 'ok';
end;

procedure TOtbDialog.LoadControl(I: Integer);
var
  C: TControl;
  V: string;
  Names: TStringList;
begin
  C := TControl(FControls.Objects[I]);
  V := FValues.Values[FControls[I]];
  if C is TComboBox then
  begin
    if FHistory.Values[FControls[I]] <> '' then
      TComboBox(C).Items.Assign(History(FHistory.Values[FControls[I]]));
    TComboBox(C).Text := V;
  end
  else if C is TEdit then TEdit(C).Text := V
  else if C is TCheckBox then TCheckBox(C).Checked := V = '1'
  else if C is TSpinEdit then TSpinEdit(C).Value := StrToIntDef(V, TSpinEdit(C).MinValue)
  else if C is TRadioGroup then
  begin
    Names := TStringList.Create;
    try
      Names.CommaText := FRadioNames.Values[FControls[I]];
      TRadioGroup(C).ItemIndex := Max(0, Names.IndexOf(V));
    finally
      Names.Free;
    end;
  end;
end;

procedure TOtbDialog.StoreControl(I: Integer);
var
  C: TControl;
  V: string;
  Names: TStringList;
begin
  C := TControl(FControls.Objects[I]);
  if C is TComboBox then V := TComboBox(C).Text
  else if C is TEdit then V := TEdit(C).Text
  else if C is TCheckBox then V := IntToStr(Ord(TCheckBox(C).Checked))
  else if C is TSpinEdit then V := IntToStr(TSpinEdit(C).Value)
  else if C is TRadioGroup then
  begin
    Names := TStringList.Create;
    try
      Names.CommaText := FRadioNames.Values[FControls[I]];
      if TRadioGroup(C).ItemIndex >= 0 then V := Names[TRadioGroup(C).ItemIndex]
      else V := '';
    finally
      Names.Free;
    end;
  end
  else
    Exit;
  FValues.Values[FControls[I]] := OneLine(V);
end;

function TOtbDialog.GetValue(const Name: string): string;
var
  I: Integer;
begin
  if FLive then
  begin
    I := FControls.IndexOf(Name);
    if I >= 0 then StoreControl(I);
  end;
  Result := FValues.Values[Name];
end;

procedure TOtbDialog.SetValue(const Name, V: string);
var
  I: Integer;
begin
  FValues.Values[Name] := V;
  if FLive then
  begin
    I := FControls.IndexOf(Name);
    if I >= 0 then LoadControl(I);
  end;
end;

function TOtbDialog.Bool(const Name: string): Boolean;
begin
  Result := GetValue(Name) = '1';
end;

function TOtbDialog.Int(const Name: string; Default: Int64): Int64;
begin
  Result := StrToInt64Def(Trim(GetValue(Name)), Default);
end;

procedure TOtbDialog.SetBool(const Name: string; B: Boolean);
begin
  SetValue(Name, IntToStr(Ord(B)));
end;

procedure TOtbDialog.Enable(const Name: string; On: Boolean);
var
  I: Integer;
begin
  I := FControls.IndexOf(Name);
  if I >= 0 then TControl(FControls.Objects[I]).Enabled := On;
end;

{ a page control does not size itself to its pages: make it as tall as the
  tallest page }
procedure TOtbDialog.SizePages;
var
  I, W, H, MaxH, Extra: Integer;
begin
  if FPages = nil then Exit;
  FForm.HandleNeeded;
  MaxH := 0;
  for I := 0 to FPageBodies.Count - 1 do
  begin
    W := 0;
    H := 0;
    TControl(FPageBodies[I]).GetPreferredSize(W, H, True);
    MaxH := Max(MaxH, H);
  end;
  Extra := FPages.Height - FPages.ActivePage.ClientHeight;
  if (Extra <= 0) or (Extra > Px(80)) then Extra := Px(36);
  FPages.Height := MaxH + Extra + Px(14);
end;

function TOtbDialog.Execute: string;
var
  S: string;
  L: TStringList;
  I: Integer;
  First: TWinControl;
begin
  if MainForm.PlayEntry('D', S) then
  begin
    L := TStringList.Create;
    try
      L.CommaText := S;
      FAction := '';
      for I := 0 to L.Count - 1 do
        if L.Names[I] = 'action' then FAction := L.ValueFromIndex[I]
        else FValues.Values[L.Names[I]] := L.ValueFromIndex[I];
    finally
      L.Free;
    end;
    if FAction = '' then FAction := DefaultAction;
    if FAction = 'cancel' then FAction := '';
    Exit(FAction);
  end;

  FLive := True;
  try
    for I := 0 to FControls.Count - 1 do LoadControl(I);
    if FPages <> nil then
      FPages.ActivePageIndex := EnsureRange(StrToIntDef(FValues.Values['_page'], 0),
        0, FPages.PageCount - 1);
    PageChange(nil);
    SizePages;
    // focus the first text box of the page (or dialog)
    First := nil;
    for I := 0 to FControls.Count - 1 do
      if (TControl(FControls.Objects[I]) is TCustomEdit) or
         (TControl(FControls.Objects[I]) is TComboBox) then
        if (FPages = nil) or (TControl(FControls.Objects[I]).Parent.Parent =
           TControl(FPageBodies[FPages.ActivePageIndex])) then
        begin
          First := TWinControl(FControls.Objects[I]);
          Break;
        end;
    if (First <> nil) and not ((First is TEdit) and TEdit(First).ReadOnly) then
      FForm.ActiveControl := First;
    FAction := '';
    if FForm.ShowModal <> mrOK then FAction := '';
    if FAction <> '' then
    begin
      for I := 0 to FControls.Count - 1 do
      begin
        StoreControl(I);
        if FHistory.Values[FControls[I]] <> '' then
          AddHistory(FHistory.Values[FControls[I]], FValues.Values[FControls[I]]);
      end;
      if FPages <> nil then FValues.Values['_page'] := IntToStr(FPages.ActivePageIndex);
    end;
  finally
    FLive := False;
  end;
  L := TStringList.Create;
  try
    if FAction <> '' then L.Assign(FValues);
    if FAction = '' then L.Add('action=cancel') else L.Add('action=' + FAction);
    MainForm.RecordEntry('D:' + L.CommaText);
  finally
    L.Free;
  end;
  Result := FAction;
end;

{ ---- the replace question ---- }

function AskReplaceDialog: Char;
var
  D: TOtbDialog;
  A: string;
begin
  D := TOtbDialog.Create('Replace', 300);
  try
    D.AddLabel(nil, 'Replace this occurrence?');
    D.AddButton('&Replace', 'y', True);
    D.AddButton('&Skip', 'n');
    D.AddButton('&Non Stop', 'g');
    D.AddButton('Replace and S&top', 'o');
    D.AddButton('Cancel', 'cancel');
    // keep the match in view: bottom right of the main window
    D.Form.Position := poDesigned;
    D.Form.HandleNeeded;
    D.Form.Left := MainForm.Left + Max(0, MainForm.Width - D.Form.Width - 40);
    D.Form.Top := MainForm.Top + Max(0, MainForm.Height - D.Form.Height - 80);
    A := D.Execute;
  finally
    D.Free;
  end;
  if A = '' then Result := #0 else Result := A[1];
end;

finalization
  Histories.Free;

end.
