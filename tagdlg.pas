unit tagdlg;

{ Go to Symbol: a box to type in over the list of matching symbols from the
  tags files, narrowed with every key. Up / Down / PgUp / PgDn move in the
  list while the box keeps the focus; Enter or a double-click goes there.
  Recorded in a macro as one 'D:' entry: find, name, file, line, action. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, Math, Forms, Controls, StdCtrls, Graphics, LCLType, LazUTF8,
  tagindex;

{ the symbol picked; False when cancelled }
function PickSymbol(const Files: TStringArray; const CurFile, Find: string;
  out Picked: TTagEntry): Boolean;

{ one line for a list: name, kind, where (relative to BaseDir when below it) }
function TagLine(const E: TTagEntry; const BaseDir: string): string;

implementation

uses
  main, editorframe, cmdbrief;

const
  MaxShown = 500;
  NameWidth = 34;
  KindWidth = 11;

type
  TSymbolPicker = class
    Form: TForm;
    Edit: TEdit;
    List: TListBox;
    Info: TLabel;
    Files: TStringArray;
    CurFile, BaseDir: string;
    Shown: TTagEntries;
    procedure Fill;
    procedure EditChange(Sender: TObject);
    procedure FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure ListDblClick(Sender: TObject);
  end;

function Padded(const S: string; W: Integer): string;
begin
  Result := S + StringOfChar(' ', Max(0, W - UTF8Length(S)));
end;

function TagLine(const E: TTagEntry; const BaseDir: string): string;
var
  Where, Name: string;
begin
  Where := E.FileName;
  if (BaseDir <> '') and (Copy(Where, 1, Length(BaseDir)) = BaseDir) then
    System.Delete(Where, 1, Length(BaseDir));
  if E.Line > 0 then Where := Where + ':' + IntToStr(E.Line);
  Name := E.Name;
  if E.Scope <> '' then Where := Where + '   in ' + E.Scope;
  Result := Padded(Name, NameWidth) + ' ' + Padded(E.Kind, KindWidth) + ' ' + Where;
  UTF8FixBroken(Result);
end;

procedure TSymbolPicker.Fill;
var
  I, Total: Integer;
begin
  Shown := SearchTags(Files, Edit.Text, CurFile, MaxShown, Total);
  List.Items.BeginUpdate;
  try
    List.Items.Clear;
    for I := 0 to High(Shown) do List.Items.Add(TagLine(Shown[I], BaseDir));
  finally
    List.Items.EndUpdate;
  end;
  if List.Items.Count > 0 then List.ItemIndex := 0;
  if Total = 0 then Info.Caption := 'No symbols match.'
  else if Total > Length(Shown) then
    Info.Caption := Format('%d symbols, the first %d shown', [Total, Length(Shown)])
  else if Total = 1 then Info.Caption := '1 symbol'
  else Info.Caption := Format('%d symbols', [Total]);
end;

procedure TSymbolPicker.EditChange(Sender: TObject);
begin
  Fill;
end;

procedure TSymbolPicker.FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
var
  Step: Integer;
begin
  Step := 0;
  case Key of
    VK_RETURN:
      begin
        Key := 0;
        if List.ItemIndex >= 0 then Form.ModalResult := mrOK;
      end;
    VK_ESCAPE:
      begin
        Key := 0;
        Form.ModalResult := mrCancel;
      end;
    VK_UP: Step := -1;
    VK_DOWN: Step := 1;
    VK_PRIOR: Step := -Max(1, List.ClientHeight div Max(1, List.ItemHeight) - 1);
    VK_NEXT: Step := Max(1, List.ClientHeight div Max(1, List.ItemHeight) - 1);
  end;
  if Step = 0 then Exit;
  Key := 0;
  if List.Items.Count = 0 then Exit;
  List.ItemIndex := EnsureRange(List.ItemIndex + Step, 0, List.Items.Count - 1);
  List.MakeCurrentVisible;
end;

procedure TSymbolPicker.ListDblClick(Sender: TObject);
begin
  if List.ItemIndex >= 0 then Form.ModalResult := mrOK;
end;

{ the answer of a macro or script }
function Played(const S: string; const Files: TStringArray; const CurFile: string;
  out Picked: TTagEntry): Boolean;
var
  L: TStringList;
  A: TTagEntries;
  I, Total, Line: Integer;
  Find: string;
begin
  Result := False;
  L := TStringList.Create;
  try
    L.CommaText := S;
    if L.Values['action'] = 'cancel' then Exit;
    Find := L.Values['name'];
    if Find <> '' then
      A := LookupTags(Files, Find, True)
    else
      A := SearchTags(Files, L.Values['find'], CurFile, MaxShown, Total);
    Line := StrToIntDef(L.Values['line'], 0);
    for I := 0 to High(A) do
      if ((L.Values['file'] = '') or (L.Values['file'] = A[I].FileName)) and
        ((Line = 0) or (Line = A[I].Line)) then
      begin
        Picked := A[I];
        Exit(True);
      end;
    // lines move when tags are made again
    if Line > 0 then
      for I := 0 to High(A) do
        if (L.Values['file'] = '') or (L.Values['file'] = A[I].FileName) then
        begin
          Picked := A[I];
          Exit(True);
        end;
    Msg('No symbol matches.');
  finally
    L.Free;
  end;
end;

function PickSymbol(const Files: TStringArray; const CurFile, Find: string;
  out Picked: TTagEntry): Boolean;
var
  P: TSymbolPicker;
  S: string;
  L: TStringList;
begin
  Picked := Default(TTagEntry);
  if MainForm.PlayEntry('D', S) then Exit(Played(S, Files, CurFile, Picked));
  P := TSymbolPicker.Create;
  L := TStringList.Create;
  P.Form := TForm.CreateNew(nil);
  try
    P.Files := Files;
    P.CurFile := CurFile;
    if Length(Files) > 0 then P.BaseDir := ExtractFilePath(Files[0]);
    P.Form.Caption := 'Go to Symbol';
    P.Form.Position := poMainFormCenter;
    P.Form.Width := EnsureRange(MainForm.Width - 40, 600, 900);
    P.Form.Height := EnsureRange(MainForm.Height - 40, 320, 460);
    P.Form.BorderStyle := bsSizeToolWin;
    P.Form.KeyPreview := True;
    P.Form.OnKeyDown := @P.FormKeyDown;
    P.Edit := TEdit.Create(P.Form);
    P.Edit.Parent := P.Form;
    P.Edit.Align := alTop;
    P.Edit.BorderSpacing.Around := 6;
    P.Edit.TextHint := 'Symbol name, then words of its name, scope or file (@file for the file only)';
    P.Edit.Text := Find;
    P.Info := TLabel.Create(P.Form);
    P.Info.Parent := P.Form;
    P.Info.Align := alBottom;
    P.Info.BorderSpacing.Around := 6;
    P.List := TListBox.Create(P.Form);
    P.List.Parent := P.Form;
    P.List.Align := alClient;
    P.List.TabStop := False;
    P.List.Font.Name := EditorOptions.FontName;
    P.List.Font.Pitch := fpFixed;
    P.List.OnDblClick := @P.ListDblClick;
    P.Form.ActiveControl := P.Edit;
    P.Fill;
    P.Edit.SelectAll;
    P.Edit.OnChange := @P.EditChange;
    PrepareModal(P.Form);
    Result := (P.Form.ShowModal = mrOK) and (P.List.ItemIndex >= 0);
    if Result then
    begin
      Picked := P.Shown[P.List.ItemIndex];
      L.Values['find'] := P.Edit.Text;
      L.Values['name'] := Picked.Name;
      L.Values['file'] := Picked.FileName;
      if Picked.Line > 0 then L.Values['line'] := IntToStr(Picked.Line);
      L.Values['action'] := 'ok';
    end
    else
      L.Values['action'] := 'cancel';
    MainForm.RecordEntry('D:' + L.CommaText);
  finally
    P.Form.Free;
    L.Free;
    P.Free;
  end;
end;

end.
