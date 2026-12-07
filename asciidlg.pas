unit asciidlg;

{ The ASCII table (Tools > Ascii table, ascii_table): the 256 codes in a
  16 x 16 grid, rows by the high hex digit and columns by the low one.
  Codes 160..255 are the Latin-1 characters; control codes show their
  names. Below the grid, the chosen code in decimal, hex, octal and binary.
  Insert puts it in the file as a character, a decimal or hex number, a C
  escape or an HTML entity ("Insert as"); Copy puts the same on the
  clipboard and leaves the table open. Typing a character goes to it;
  Enter inserts.

  A macro records the dialog as one 'D:' entry ("code,as", or "cancel");
  playing it back inserts without the dialog. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils;

const
  AsciiAsNames: array[0..4] of string = ('Character', 'Decimal', 'Hex (0x41)',
    'C escape', 'HTML entity');

{ Code as Kind (an index into AsciiAsNames) }
function AsciiText(Code, Kind: Integer): string;
{ the table; Text is what to insert. False when closed without inserting }
function AsciiTableDialog(out Text: string): Boolean;
{ NUL, SOH, ... for the control codes; '' for the others }
function AsciiControlName(Code: Integer): string;

implementation

uses
  Types, Math, Forms, Controls, StdCtrls, ExtCtrls, Grids, Graphics, LCLType, LazUTF8,
  Clipbrd, main;

const
  Names: array[0..31] of string = ('NUL', 'SOH', 'STX', 'ETX', 'EOT', 'ENQ', 'ACK',
    'BEL', 'BS', 'HT', 'LF', 'VT', 'FF', 'CR', 'SO', 'SI', 'DLE', 'DC1', 'DC2', 'DC3',
    'DC4', 'NAK', 'SYN', 'ETB', 'CAN', 'EM', 'SUB', 'ESC', 'FS', 'GS', 'RS', 'US');
  LongNames: array[0..31] of string = ('null', 'start of heading', 'start of text',
    'end of text', 'end of transmission', 'enquiry', 'acknowledge', 'bell',
    'backspace', 'horizontal tab', 'line feed', 'vertical tab', 'form feed',
    'carriage return', 'shift out', 'shift in', 'data link escape',
    'device control 1 (XON)', 'device control 2', 'device control 3 (XOFF)',
    'device control 4', 'negative acknowledge', 'synchronous idle',
    'end of transmission block', 'cancel', 'end of medium', 'substitute',
    'escape', 'file separator', 'group separator', 'record separator',
    'unit separator');

var
  LastCode: Integer = 65;
  LastKind: Integer = 0;

function AsciiControlName(Code: Integer): string;
begin
  if (Code >= 0) and (Code < 32) then Result := Names[Code]
  else if Code = 127 then Result := 'DEL'
  else Result := '';
end;

function CodeChar(Code: Integer): string;
begin
  if Code < 128 then Result := Chr(Code) else Result := UnicodeToUTF8(Code);
end;

function Octal(N: Integer): string;
begin
  Result := '';
  repeat
    Result := Chr(Ord('0') + N mod 8) + Result;
    N := N div 8;
  until N = 0;
end;

function Binary(N: Integer): string;
var
  I: Integer;
begin
  Result := '';
  for I := 7 downto 0 do
  begin
    if (N shr I) and 1 = 1 then Result := Result + '1' else Result := Result + '0';
    if I = 4 then Result := Result + ' ';
  end;
end;

function AsciiText(Code, Kind: Integer): string;
begin
  case Kind of
    1: Result := IntToStr(Code);
    2: Result := '0x' + IntToHex(Code, 2);
    3: case Code of
         0: Result := '\0';
         7: Result := '\a';
         8: Result := '\b';
         9: Result := '\t';
         10: Result := '\n';
         11: Result := '\v';
         12: Result := '\f';
         13: Result := '\r';
         27: Result := '\x1B';
         34: Result := '\"';
         39: Result := '\''';
         92: Result := '\\';
       else
         if (Code >= 32) and (Code < 127) then Result := Chr(Code)
         else Result := '\x' + IntToHex(Code, 2);
       end;
    4: case Code of
         34: Result := '&quot;';
         38: Result := '&amp;';
         60: Result := '&lt;';
         62: Result := '&gt;';
       else
         Result := '&#' + IntToStr(Code) + ';';
       end;
  else
    Result := CodeChar(Code);
  end;
end;

type
  TAsciiDlg = class
    Form: TForm;
    Grid: TDrawGrid;
    Info: TLabel;
    AsBox: TComboBox;
    Done: Boolean;
    function Px(N: Integer): Integer;
    function Code: Integer;
    procedure SetCode(C: Integer);
    procedure Build;
    procedure ShowInfo;
    procedure DrawCell(Sender: TObject; aCol, aRow: Integer; aRect: TRect; aState: TGridDrawState);
    procedure Selection(Sender: TObject; aCol, aRow: Integer);
    procedure GridKeyPress(Sender: TObject; var Key: char);
    procedure GridUTF8KeyPress(Sender: TObject; var UTF8Key: TUTF8Char);
    procedure GridDblClick(Sender: TObject);
    procedure InsertClick(Sender: TObject);
    procedure CopyClick(Sender: TObject);
  end;

function TAsciiDlg.Px(N: Integer): Integer;
begin
  Result := MulDiv(N, Screen.PixelsPerInch, 96);
end;

function TAsciiDlg.Code: Integer;
begin
  Result := (Grid.Row - 1) * 16 + (Grid.Col - 1);
end;

procedure TAsciiDlg.SetCode(C: Integer);
begin
  C := EnsureRange(C, 0, 255);
  Grid.Col := C mod 16 + 1;
  Grid.Row := C div 16 + 1;
  ShowInfo;
end;

procedure TAsciiDlg.ShowInfo;
var
  C: Integer;
  S: string;
begin
  C := Code;
  S := Format('Dec %d    Hex %.2Xh    Oct %so    Bin %s', [C, C, Octal(C), Binary(C)]);
  if (C < 32) then S := S + '    ' + Names[C] + ' (' + LongNames[C] + ', Ctrl+' + Chr(C + 64) + ')'
  else if C = 127 then S := S + '    DEL (delete)'
  else if (C >= 128) and (C < 160) then S := S + '    (C1 control)'
  else if C = 32 then S := S + '    (space)'
  else if C = 160 then S := S + '    (no-break space)'
  else S := S + '    ' + CodeChar(C);
  Info.Caption := S;
end;

procedure TAsciiDlg.DrawCell(Sender: TObject; aCol, aRow: Integer; aRect: TRect;
  aState: TGridDrawState);
var
  C: Integer;
  S: string;
  Cv: TCanvas;
  Sz: TSize;
  Small: Boolean;
begin
  Cv := Grid.Canvas;
  Small := False;
  if (aRow = 0) and (aCol = 0) then S := ''
  else if aRow = 0 then S := IntToHex(aCol - 1, 1)
  else if aCol = 0 then S := IntToHex(aRow - 1, 1) + 'x'
  else
  begin
    C := (aRow - 1) * 16 + (aCol - 1);
    S := AsciiControlName(C);
    if S <> '' then Small := True
    else if (C >= 128) and (C < 160) then
    begin
      S := IntToHex(C, 2);
      Small := True;
    end
    else if C = 32 then
    begin
      S := 'SP';
      Small := True;
    end
    else if C = 160 then
    begin
      S := 'NBSP';
      Small := True;
    end
    else
      S := CodeChar(C);
  end;
  if (aRow = 0) or (aCol = 0) then
  begin
    Cv.Font.Style := [fsBold];
    Cv.Font.Color := clBtnText;
  end
  else
  begin
    Cv.Font.Style := [];
    if gdSelected in aState then Cv.Font.Color := clHighlightText
    else if Small then Cv.Font.Color := clGrayText
    else Cv.Font.Color := clWindowText;
  end;
  if Small then Cv.Font.Size := 7 else Cv.Font.Size := 11;
  Cv.Brush.Style := bsClear;
  Sz := Cv.TextExtent(S);
  Cv.TextOut(aRect.Left + (aRect.Width - Sz.cx) div 2,
    aRect.Top + (aRect.Height - Sz.cy) div 2, S);
  Cv.Brush.Style := bsSolid;
end;

procedure TAsciiDlg.Selection(Sender: TObject; aCol, aRow: Integer);
begin
  if Info <> nil then ShowInfo;
end;

procedure TAsciiDlg.GridKeyPress(Sender: TObject; var Key: char);
begin
  if Key = #13 then
  begin
    Key := #0;
    InsertClick(nil);
  end;
end;

{ a typed character goes to its code }
procedure TAsciiDlg.GridUTF8KeyPress(Sender: TObject; var UTF8Key: TUTF8Char);
var
  U: Cardinal;
  L: Integer;
  S: string;
begin
  if (UTF8Key = '') or (UTF8Key[1] < ' ') then Exit;
  S := UTF8Key;   // a short string: PChar of it would be its length byte
  U := UTF8CodepointToUnicode(PChar(S), L);
  if U <= 255 then SetCode(U);
  UTF8Key := '';
end;

procedure TAsciiDlg.GridDblClick(Sender: TObject);
begin
  InsertClick(nil);
end;

procedure TAsciiDlg.InsertClick(Sender: TObject);
begin
  Done := True;
  Form.ModalResult := mrOK;
end;

procedure TAsciiDlg.CopyClick(Sender: TObject);
begin
  Clipboard.AsText := AsciiText(Code, AsBox.ItemIndex);
  Info.Caption := 'Copied ' + AsciiText(Code, AsBox.ItemIndex) + ' to the clipboard.';
end;

procedure TAsciiDlg.Build;
var
  Bottom, Row: TPanel;
  L: TLabel;
  B: TButton;
  I: Integer;

  function Btn(const ACaption: string; AClick: TNotifyEvent): TButton;
  begin
    Result := TButton.Create(Form);
    Result.Parent := Row;
    Result.Caption := ACaption;
    Result.Align := alRight;
    Result.Width := Px(84);
    Result.BorderSpacing.Left := Px(6);
    Result.OnClick := AClick;
  end;

begin
  Form := TForm.Create(nil);
  Form.Caption := 'ASCII Table';
  Form.BorderStyle := bsDialog;
  Form.Position := poMainFormCenter;

  Grid := TDrawGrid.Create(Form);
  Grid.Parent := Form;
  Grid.Align := alClient;
  Grid.BorderSpacing.Around := Px(8);
  Grid.ColCount := 17;
  Grid.RowCount := 17;
  Grid.FixedCols := 1;
  Grid.FixedRows := 1;
  Grid.DefaultColWidth := Px(34);
  Grid.DefaultRowHeight := Px(26);
  Grid.ColWidths[0] := Px(30);
  Grid.ScrollBars := ssNone;
  Grid.Options := [goFixedVertLine, goFixedHorzLine, goVertLine, goHorzLine,
    goDrawFocusSelected];
  Grid.OnDrawCell := @DrawCell;
  Grid.OnKeyPress := @GridKeyPress;
  Grid.OnUTF8KeyPress := @GridUTF8KeyPress;
  Grid.OnDblClick := @GridDblClick;
  Grid.OnSelection := @Selection;

  Bottom := TPanel.Create(Form);
  Bottom.Parent := Form;
  Bottom.Align := alBottom;
  Bottom.BevelOuter := bvNone;
  Bottom.AutoSize := True;
  Bottom.BorderSpacing.Around := Px(8);

  Info := TLabel.Create(Form);
  Info.Parent := Bottom;
  Info.Align := alTop;
  Info.Font.Name := 'Monospace';
  Info.Caption := ' ';

  Row := TPanel.Create(Form);
  Row.Parent := Bottom;
  Row.Align := alTop;
  Row.Top := 100;
  Row.BevelOuter := bvNone;
  Row.Height := Px(32);
  Row.BorderSpacing.Top := Px(8);

  L := TLabel.Create(Form);
  L.Parent := Row;
  L.Align := alLeft;
  L.Layout := tlCenter;
  L.Caption := 'Insert &as: ';
  AsBox := TComboBox.Create(Form);
  AsBox.Parent := Row;
  AsBox.Align := alLeft;
  AsBox.Left := 200;
  AsBox.Width := Px(130);
  AsBox.Style := csDropDownList;
  for I := 0 to High(AsciiAsNames) do AsBox.Items.Add(AsciiAsNames[I]);
  AsBox.ItemIndex := LastKind;
  L.FocusControl := AsBox;
  AsBox.BorderSpacing.Around := Px(3);

  B := Btn('Close', nil);
  B.Left := 1000;
  B.Cancel := True;
  B.ModalResult := mrCancel;
  B := Btn('&Copy', @CopyClick);
  B.Left := 900;
  B := Btn('&Insert', @InsertClick);
  B.Left := 800;
  B.Default := True;

  Form.ClientWidth := Px(30) + 16 * Px(34) + Px(16) + 4;
  Form.ClientHeight := 17 * Px(26) + Px(16) + 4 + Px(100);
  Form.ActiveControl := Grid;
end;

function AsciiTableDialog(out Text: string): Boolean;
var
  D: TAsciiDlg;
  S: string;
  P: Integer;
begin
  Text := '';
  if MainForm.PlayEntry('D', S) then
  begin
    if S = 'cancel' then Exit(False);
    P := Pos(',', S);
    if P = 0 then P := Length(S) + 1;
    Text := AsciiText(EnsureRange(StrToIntDef(Copy(S, 1, P - 1), 0), 0, 255),
      EnsureRange(StrToIntDef(Copy(S, P + 1, MaxInt), 0), 0, High(AsciiAsNames)));
    Exit(True);
  end;
  D := TAsciiDlg.Create;
  try
    D.Build;
    D.SetCode(LastCode);
    Result := D.Form.ShowModal = mrOK;
    LastKind := Max(0, D.AsBox.ItemIndex);
    if (D.Grid.Col > 0) and (D.Grid.Row > 0) then LastCode := D.Code;
    if Result then
    begin
      Text := AsciiText(LastCode, LastKind);
      MainForm.RecordEntry('D:' + IntToStr(LastCode) + ',' + IntToStr(LastKind));
    end
    else
      MainForm.RecordEntry('D:cancel');
  finally
    D.Form.Free;
    D.Free;
  end;
end;

end.
