unit calcdlg;

{ The calculator (Tools > Calculator, calculator_dialog), laid out like
  Multi-Edit's: a paper tape of what was worked out, the display under it,
  memory buttons, Bin / Oct / Dec / Hex, the bit operators And, Or, Xor,
  Shl, Shr, Mod and Not, and the keypad.

  - Dec works in floating point; Bin, Oct and Hex in whole numbers of the
    word size (Setup: 8, 16, 32 or 64 bits), shown without a sign, the way
    the bits are. Switching base converts what is shown.
  - The keyboard works as the buttons do: digits (a-f in Hex), + - * /,
    % Mod, & And, | Or, ^ Xor, < Shl, > Shr, ~ Not, Enter or = for the
    result, Backspace, Delete for CE, Esc closes. Ctrl+C copies what is
    shown; Ctrl+V takes a number from the clipboard.
  - Paste puts what is shown in the file and closes. The tape, memory,
    base and setup last until otb exits.

  A macro records the dialog as one 'D:' entry: the pasted text (or
  "cancel"); playing it back pastes that without the dialog. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}
{$Q-}{$R-}

interface

uses
  Classes, SysUtils;

{ shows the calculator; Text is what Paste puts in the file }
function CalculatorDialog(out Text: string): Boolean;
{ V as the calculator shows it in Base (2, 8, 10, 16), Bits wide }
function CalcFormat(V: Extended; Base, Bits: Integer): string;

implementation

uses
  Math, Forms, Controls, StdCtrls, ExtCtrls, Buttons, Graphics, LCLType, Dialogs,
  Spin, Clipbrd, main;

type
  TCalcOp = (opNone, opAdd, opSub, opMul, opDiv, opMod, opAnd, opOr, opXor,
    opShl, opShr);

const
  OpSyms: array[TCalcOp] of string = ('', '+', '-', '*', '/', 'Mod', 'And', 'Or',
    'Xor', 'Shl', 'Shr');

var
  // kept between openings
  Tape: TStringList = nil;
  Memory: Extended = 0;
  HasMemory: Boolean = False;
  CurBase: Integer = 10;
  WordBits: Integer = 32;
  Places: Integer = -1;     // decimal places in Dec; -1: as needed

{ ---- numbers ---- }

function MaskOf(Bits: Integer): QWord;
begin
  if Bits >= 64 then Result := High(QWord)
  else Result := (QWord(1) shl Bits) - 1;
end;

{ the bits of V (two's complement for a negative one) }
function ToQ(V: Extended): QWord;
const
  Two63: Extended = 9223372036854775808.0;
begin
  V := Int(V);
  if V >= Two63 * 2 then Result := High(QWord)
  else if V >= Two63 then Result := QWord(Trunc(V - Two63)) or (QWord(1) shl 63)
  else if V <= -Two63 then Result := QWord(1) shl 63
  else Result := QWord(Int64(Trunc(V)));
end;

function FromQ(Q: QWord): Extended;
begin
  Result := Q;   // unsigned: exact in Extended's 64-bit mantissa
end;

function Digits(Q: QWord; Base: Integer): string;
const
  D: array[0..15] of Char = '0123456789ABCDEF';
begin
  Result := '';
  repeat
    Result := D[Q mod QWord(Base)] + Result;
    Q := Q div QWord(Base);
  until Q = 0;
end;

function CalcFormat(V: Extended; Base, Bits: Integer): string;
var
  FS: TFormatSettings;
begin
  if Base <> 10 then
    Exit(Digits(ToQ(V) and MaskOf(Bits), Base));
  FS := DefaultFormatSettings;
  FS.DecimalSeparator := '.';
  FS.ThousandSeparator := ',';
  if IsNan(V) or IsInfinite(V) then Exit('Error');
  if Places >= 0 then
    Result := FloatToStrF(V, ffFixed, 18, Places, FS)
  else if (Frac(V) = 0) and (Abs(V) < 1e18) then
    Result := FloatToStrF(V, ffFixed, 19, 0, FS)
  else
    Result := FloatToStrF(V, ffGeneral, 18, 0, FS);
end;

{ ---- the dialog ---- }

type
  TCalcDlg = class
    Form: TForm;
    TapeMemo: TMemo;
    Display, Status: TLabel;
    Radios: array[0..3] of TRadioButton;
    DigitBtn: array[0..15] of TSpeedButton;
    BtnPoint, BtnMplus, BtnMrec, BtnMclr: TSpeedButton;
    // the state
    Entry: string;           // what is being typed, in the base
    Entering: Boolean;
    X: Extended;             // what is shown when not typing
    Acc: Extended;
    Op: TCalcOp;
    JustOp: Boolean;         // an operator was the last key: another replaces it
    Failed: Boolean;
    Pasted: string;
    TapeChars: Integer;      // the tape's width in characters
    function TapeLine(const Item: string): string;
    procedure FillTape;
    function Px(N: Integer): Integer;
    function Norm(V: Extended): Extended;
    function Current: Extended;
    function Fmt(V: Extended): string;
    function Apply(A: Extended; AOp: TCalcOp; B: Extended; out R: Extended): Boolean;
    procedure AddTape(const Num, Sym: string);
    procedure ShowState;
    procedure Fail(const Why: string);
    procedure Digit(D: Integer);
    procedure Point;
    procedure BackSpace;
    procedure DoOp(AOp: TCalcOp);
    procedure Evaluate;   // the = key (Equals would hide TObject.Equals)
    procedure Negate;
    procedure NotOp;
    procedure ClearEntry;
    procedure ClearAll;
    procedure SetBase(B: Integer);
    procedure PasteNumber(const S: string);
    procedure Build;
    function Key(const ACaption: string; L, T, W: Integer; Tag: Integer;
      AParent: TWinControl): TSpeedButton;
    procedure KeyClick(Sender: TObject);
    procedure RadioClick(Sender: TObject);
    procedure FormKeyDown(Sender: TObject; var AKey: Word; Shift: TShiftState);
    procedure FormKeyPress(Sender: TObject; var AKey: Char);
    procedure ClrTapeClick(Sender: TObject);
    procedure PasteClick(Sender: TObject);
    procedure SetupClick(Sender: TObject);
    procedure HelpClick(Sender: TObject);
  end;

const
  // key tags beyond the digits 0..15
  kPoint = 20; kSign = 21; kCE = 22; kClear = 23; kEquals = 24; kNot = 25;
  kMin = 26; kMplus = 27; kMrec = 28; kMclr = 29; kBack = 30;
  kOpBase = 40;   // + Ord(op)

function TCalcDlg.Px(N: Integer): Integer;
begin
  Result := MulDiv(N, Screen.PixelsPerInch, 96);
end;

function TCalcDlg.Norm(V: Extended): Extended;
begin
  if CurBase = 10 then Result := V
  else Result := FromQ(ToQ(V) and MaskOf(WordBits));
end;

function TCalcDlg.Current: Extended;
var
  FS: TFormatSettings;
  Q: QWord;
  I, D: Integer;
  C: Char;
begin
  if not Entering then Exit(X);
  if CurBase = 10 then
  begin
    FS := DefaultFormatSettings;
    FS.DecimalSeparator := '.';
    if not TryStrToFloat(Entry, Result, FS) then Result := 0;
    Exit;
  end;
  Q := 0;
  for I := 1 to Length(Entry) do
  begin
    C := UpCase(Entry[I]);
    if C in ['0'..'9'] then D := Ord(C) - Ord('0')
    else if C in ['A'..'F'] then D := Ord(C) - Ord('A') + 10
    else Continue;
    Q := Q * QWord(CurBase) + QWord(D);
  end;
  Result := FromQ(Q and MaskOf(WordBits));
end;

function TCalcDlg.Fmt(V: Extended): string;
begin
  Result := CalcFormat(V, CurBase, WordBits);
end;

function TCalcDlg.Apply(A: Extended; AOp: TCalcOp; B: Extended; out R: Extended): Boolean;
var
  QA, QB: QWord;
  IA, IB: Int64;
begin
  Result := True;
  if CurBase = 10 then
  begin
    IA := Int64(ToQ(A));
    IB := Int64(ToQ(B));
    case AOp of
      opAdd: R := A + B;
      opSub: R := A - B;
      opMul: R := A * B;
      opDiv: if B = 0 then Exit(False) else R := A / B;
      opMod: if B = 0 then Exit(False) else R := A - Int(A / B) * B;
      opAnd: R := IA and IB;
      opOr: R := IA or IB;
      opXor: R := IA xor IB;
      opShl: R := IA shl (IB and 63);
      opShr: R := IA shr (IB and 63);
    else
      R := B;
    end;
    Exit;
  end;
  QA := ToQ(A) and MaskOf(WordBits);
  QB := ToQ(B) and MaskOf(WordBits);
  case AOp of
    opAdd: QA := QA + QB;
    opSub: QA := QA - QB;
    opMul: QA := QA * QB;
    opDiv: if QB = 0 then Exit(False) else QA := QA div QB;
    opMod: if QB = 0 then Exit(False) else QA := QA mod QB;
    opAnd: QA := QA and QB;
    opOr: QA := QA or QB;
    opXor: QA := QA xor QB;
    opShl: if QB >= 64 then QA := 0 else QA := QA shl QB;
    opShr: if QB >= 64 then QA := 0 else QA := QA shr QB;
  else
    QA := QB;
  end;
  R := FromQ(QA and MaskOf(WordBits));
end;

{ Tape holds "number"#9"symbol"; shown right-aligned like an adding
  machine's roll, the symbol in a column after the number }
function TCalcDlg.TapeLine(const Item: string): string;
var
  P: Integer;
  Num, Sym: string;
begin
  P := Pos(#9, Item + #9);
  Num := Copy(Item, 1, P - 1);
  Sym := Copy(Item, P + 1, MaxInt);
  while Length(Sym) < 3 do Sym := Sym + ' ';
  Result := Num + ' ' + Sym;
  while Length(Result) < TapeChars do Result := ' ' + Result;
end;

procedure TCalcDlg.FillTape;
var
  I: Integer;
begin
  TapeMemo.Lines.BeginUpdate;
  try
    TapeMemo.Lines.Clear;
    for I := 0 to Tape.Count - 1 do TapeMemo.Lines.Add(TapeLine(Tape[I]));
  finally
    TapeMemo.Lines.EndUpdate;
  end;
  TapeMemo.SelStart := Length(TapeMemo.Text);
end;

procedure TCalcDlg.AddTape(const Num, Sym: string);
begin
  Tape.Add(Num + #9 + Sym);
  if TapeMemo <> nil then
  begin
    TapeMemo.Lines.Add(TapeLine(Tape[Tape.Count - 1]));
    TapeMemo.SelStart := Length(TapeMemo.Text);
  end;
end;

procedure TCalcDlg.ShowState;
var
  S: string;
  I: Integer;
begin
  if Failed then Exit;
  if Entering then
  begin
    S := Entry;
    if CurBase <> 10 then S := UpperCase(S);
  end
  else
    S := Fmt(X);
  Display.Caption := S;
  S := '';
  if HasMemory then S := 'M';
  if Op <> opNone then S := S + '   ' + Fmt(Acc) + ' ' + OpSyms[Op];
  Status.Caption := S;
  // the digits the base has
  for I := 0 to 15 do
    if DigitBtn[I] <> nil then DigitBtn[I].Enabled := I < CurBase;
  BtnPoint.Enabled := CurBase = 10;
  BtnMplus.Enabled := HasMemory;
  BtnMrec.Enabled := HasMemory;
  BtnMclr.Enabled := HasMemory;
end;

procedure TCalcDlg.Fail(const Why: string);
begin
  Failed := True;
  Display.Caption := Why;
  Op := opNone;
  Entering := False;
  X := 0;
  AddTape(Why, '');
end;

procedure TCalcDlg.Digit(D: Integer);
const
  Ch: array[0..15] of Char = '0123456789ABCDEF';
var
  MaxLen: Integer;
begin
  if D >= CurBase then Exit;
  if not Entering then
  begin
    Entry := '';
    Entering := True;
  end;
  JustOp := False;
  if Entry = '0' then Entry := ''
  else if Entry = '-0' then Entry := '-';
  case CurBase of
    2: MaxLen := WordBits;
    8: MaxLen := (WordBits + 2) div 3;
    16: MaxLen := WordBits div 4;
  else
    MaxLen := 18;
  end;
  if Length(StringReplace(StringReplace(Entry, '-', '', []), '.', '', [])) >= MaxLen then Exit;
  Entry := Entry + Ch[D];
end;

procedure TCalcDlg.Point;
begin
  if CurBase <> 10 then Exit;
  if not Entering then
  begin
    Entry := '0';
    Entering := True;
  end;
  JustOp := False;
  if Pos('.', Entry) = 0 then Entry := Entry + '.';
end;

procedure TCalcDlg.BackSpace;
begin
  if not Entering then Exit;
  Delete(Entry, Length(Entry), 1);
  if (Entry = '') or (Entry = '-') then Entry := '0';
end;

procedure TCalcDlg.DoOp(AOp: TCalcOp);
var
  V, R: Extended;
begin
  if JustOp and (Op <> opNone) then
  begin
    // another operator instead of the one just pressed
    Op := AOp;
    if Tape.Count > 0 then
    begin
      Tape.Delete(Tape.Count - 1);
      TapeMemo.Lines.Delete(TapeMemo.Lines.Count - 1);
    end;
    AddTape(Fmt(Acc), OpSyms[AOp]);
    Exit;
  end;
  V := Norm(Current);
  AddTape(Fmt(V), OpSyms[AOp]);
  if Op <> opNone then
  begin
    if not Apply(Acc, Op, V, R) then
    begin
      Fail('Cannot divide by zero');
      Exit;
    end;
    Acc := Norm(R);
  end
  else
    Acc := V;
  Op := AOp;
  X := Acc;
  Entering := False;
  JustOp := True;
end;

procedure TCalcDlg.Evaluate;
var
  V, R: Extended;
begin
  V := Norm(Current);
  JustOp := False;
  if Op = opNone then
  begin
    X := V;
    Entering := False;
    Exit;
  end;
  AddTape(Fmt(V), '=');
  if not Apply(Acc, Op, V, R) then
  begin
    Fail('Cannot divide by zero');
    Exit;
  end;
  X := Norm(R);
  AddTape(StringOfChar('-', Max(6, Length(Fmt(X)))), '');
  AddTape(Fmt(X), '');
  AddTape('', '');
  Op := opNone;
  Entering := False;
end;

procedure TCalcDlg.Negate;
begin
  JustOp := False;
  if Entering and (CurBase = 10) then
  begin
    if (Entry <> '') and (Entry[1] = '-') then Delete(Entry, 1, 1)
    else Entry := '-' + Entry;
    Exit;
  end;
  X := Norm(-Current);
  Entering := False;
end;

procedure TCalcDlg.NotOp;
begin
  JustOp := False;
  if CurBase = 10 then X := not Int64(ToQ(Current))
  else X := FromQ(not ToQ(Current) and MaskOf(WordBits));
  Entering := False;
end;

procedure TCalcDlg.ClearEntry;
begin
  Entry := '0';
  Entering := True;
  JustOp := False;
end;

procedure TCalcDlg.ClearAll;
begin
  Entry := '';
  Entering := False;
  X := 0;
  Acc := 0;
  Op := opNone;
  JustOp := False;
end;

procedure TCalcDlg.SetBase(B: Integer);
var
  V: Extended;
begin
  if B = CurBase then Exit;
  V := Current;
  // the pending sum carries over, in whole numbers outside Dec
  CurBase := B;
  X := Norm(V);
  Acc := Norm(Acc);
  Entering := False;
  JustOp := False;
  case B of
    2: Radios[0].Checked := True;
    8: Radios[1].Checked := True;
    10: Radios[2].Checked := True;
    16: Radios[3].Checked := True;
  end;
end;

{ a number from the clipboard, in the base (Dec takes 0x.. too) }
procedure TCalcDlg.PasteNumber(const S: string);
var
  T: string;
  I: Integer;
  Ok: Boolean;
begin
  T := Trim(StringReplace(S, ',', '', [rfReplaceAll]));
  if (CurBase = 16) and (LowerCase(Copy(T, 1, 2)) = '0x') then Delete(T, 1, 2);
  if (CurBase = 16) and (T <> '') and (UpCase(T[Length(T)]) = 'H') then Delete(T, Length(T), 1);
  if T = '' then Exit;
  Ok := True;
  for I := 1 to Length(T) do
    case CurBase of
      2: Ok := Ok and (T[I] in ['0', '1']);
      8: Ok := Ok and (T[I] in ['0'..'7']);
      16: Ok := Ok and (UpCase(T[I]) in ['0'..'9', 'A'..'F']);
    else
      Ok := Ok and ((T[I] in ['0'..'9', '.']) or ((I = 1) and (T[I] = '-')));
    end;
  if not Ok then
  begin
    Beep;
    Exit;
  end;
  Entry := T;
  Entering := True;
  JustOp := False;
end;

procedure TCalcDlg.KeyClick(Sender: TObject);
var
  T: Integer;
begin
  T := TComponent(Sender).Tag;
  if Failed then
  begin
    Failed := False;
    ClearAll;
  end;
  case T of
    0..15: Digit(T);
    kPoint: Point;
    kSign: Negate;
    kCE: ClearEntry;
    kClear: ClearAll;
    kEquals: Evaluate;
    kNot: NotOp;
    kBack: BackSpace;
    kMin:
      begin
        Memory := Norm(Current);
        HasMemory := True;
        X := Memory;
        Entering := False;
      end;
    kMplus:
      begin
        Memory := Norm(Memory + Current);
        HasMemory := True;
        X := Norm(Current);
        Entering := False;
      end;
    kMrec:
      begin
        X := Norm(Memory);
        Entering := False;
        JustOp := False;
      end;
    kMclr:
      begin
        Memory := 0;
        HasMemory := False;
      end;
  else
    if (T > kOpBase) and (T <= kOpBase + Ord(High(TCalcOp))) then
      DoOp(TCalcOp(T - kOpBase));
  end;
  ShowState;
end;

procedure TCalcDlg.RadioClick(Sender: TObject);
const
  Bases: array[0..3] of Integer = (2, 8, 10, 16);
begin
  if not TRadioButton(Sender).Checked then Exit;
  if Failed then
  begin
    Failed := False;
    ClearAll;
  end;
  SetBase(Bases[TComponent(Sender).Tag]);
  ShowState;
end;

procedure TCalcDlg.FormKeyDown(Sender: TObject; var AKey: Word; Shift: TShiftState);

  procedure Press(T: Integer);
  var
    B: TSpeedButton;
  begin
    B := TSpeedButton.Create(nil);
    try
      B.Tag := T;
      KeyClick(B);
    finally
      B.Free;
    end;
    AKey := 0;
  end;

begin
  if Shift = [ssCtrl] then
  begin
    if AKey = VK_C then
    begin
      Clipboard.AsText := Display.Caption;
      AKey := 0;
    end
    else if AKey = VK_V then
    begin
      PasteNumber(Clipboard.AsText);
      ShowState;
      AKey := 0;
    end;
    Exit;
  end;
  if Shift - [ssShift] <> [] then Exit;   // Alt+letter: the buttons' own keys
  case AKey of
    VK_RETURN: Press(kEquals);
    VK_BACK: Press(kBack);
    VK_DELETE: Press(kCE);
  end;
end;

procedure TCalcDlg.FormKeyPress(Sender: TObject; var AKey: Char);
var
  T: Integer;
  B: TSpeedButton;
begin
  case AKey of
    '0'..'9': T := Ord(AKey) - Ord('0');
    'a'..'f': T := Ord(AKey) - Ord('a') + 10;
    'A'..'F': T := Ord(AKey) - Ord('A') + 10;
    '.', ',': T := kPoint;
    '+': T := kOpBase + Ord(opAdd);
    '-': T := kOpBase + Ord(opSub);
    '*': T := kOpBase + Ord(opMul);
    '/': T := kOpBase + Ord(opDiv);
    '%': T := kOpBase + Ord(opMod);
    '&': T := kOpBase + Ord(opAnd);
    '|': T := kOpBase + Ord(opOr);
    '^': T := kOpBase + Ord(opXor);
    '<': T := kOpBase + Ord(opShl);
    '>': T := kOpBase + Ord(opShr);
    '~', '!': T := kNot;
    '=': T := kEquals;
  else
    Exit;
  end;
  AKey := #0;
  B := TSpeedButton.Create(nil);
  try
    B.Tag := T;
    KeyClick(B);
  finally
    B.Free;
  end;
end;

procedure TCalcDlg.ClrTapeClick(Sender: TObject);
begin
  Tape.Clear;
  TapeMemo.Clear;
end;

procedure TCalcDlg.PasteClick(Sender: TObject);
begin
  if Failed then Exit;
  Pasted := Display.Caption;
  Form.ModalResult := mrOK;
end;

procedure TCalcDlg.SetupClick(Sender: TObject);
var
  F: TForm;
  G: TRadioGroup;
  Fixed: TCheckBox;
  Sp: TSpinEdit;
  P: TPanel;
  B: TButton;
begin
  F := TForm.Create(nil);
  try
    F.Caption := 'Calculator Setup';
    F.BorderStyle := bsDialog;
    F.Position := poOwnerFormCenter;
    F.ClientWidth := Px(260);
    F.AutoSize := True;
    G := TRadioGroup.Create(F);
    G.Parent := F;
    G.Align := alTop;
    G.Caption := 'Word size (Bin, Oct, Hex)';
    G.Columns := 4;
    G.Items.CommaText := '"8 bits","16 bits","32 bits","64 bits"';
    G.Height := Px(52);
    G.BorderSpacing.Around := Px(8);
    case WordBits of
      8: G.ItemIndex := 0;
      16: G.ItemIndex := 1;
      64: G.ItemIndex := 3;
    else
      G.ItemIndex := 2;
    end;
    P := TPanel.Create(F);
    P.Parent := F;
    P.Align := alTop;
    P.Top := 200;
    P.BevelOuter := bvNone;
    P.Height := Px(30);
    P.BorderSpacing.Around := Px(8);
    Fixed := TCheckBox.Create(F);
    Fixed.Parent := P;
    Fixed.Align := alLeft;
    Fixed.Caption := '&Fixed decimal places (Dec):';
    Fixed.Checked := Places >= 0;
    Sp := TSpinEdit.Create(F);
    Sp.Parent := P;
    Sp.Align := alLeft;
    Sp.Left := 300;
    Sp.Width := Px(56);
    Sp.MinValue := 0;
    Sp.MaxValue := 15;
    Sp.Value := Max(Places, 2);
    Sp.BorderSpacing.Left := Px(6);
    P := TPanel.Create(F);
    P.Parent := F;
    P.Align := alTop;
    P.Top := 300;
    P.BevelOuter := bvNone;
    P.Height := Px(34);
    P.BorderSpacing.Around := Px(8);
    B := TButton.Create(F);
    B.Parent := P;
    B.Align := alRight;
    B.Caption := 'Cancel';
    B.Cancel := True;
    B.ModalResult := mrCancel;
    B.Width := Px(80);
    B := TButton.Create(F);
    B.Parent := P;
    B.Align := alRight;
    B.Left := 0;
    B.Caption := 'OK';
    B.Default := True;
    B.ModalResult := mrOK;
    B.Width := Px(80);
    B.BorderSpacing.Right := Px(6);
    if F.ShowModal <> mrOK then Exit;
    case G.ItemIndex of
      0: WordBits := 8;
      1: WordBits := 16;
      3: WordBits := 64;
    else
      WordBits := 32;
    end;
    if Fixed.Checked then Places := Sp.Value else Places := -1;
    X := Norm(Current);
    Acc := Norm(Acc);
    Entering := False;
    ShowState;
  finally
    F.Free;
  end;
end;

procedure TCalcDlg.HelpClick(Sender: TObject);
begin
  MessageDlg('Calculator',
    'Type as on the buttons:'#10 +
    '  0-9 (a-f in Hex)   . decimal point'#10 +
    '  + - * /   % Mod   & And   | Or   ^ Xor'#10 +
    '  < Shl   > Shr   ~ Not'#10 +
    '  Enter or = result   Backspace undoes a digit'#10 +
    '  Delete clears the entry (CE)   Esc closes'#10 +
    '  Ctrl+C copies the display, Ctrl+V takes a number'#10#10 +
    'Dec works in floating point. Bin, Oct and Hex work in whole numbers of '+
    'the word size chosen in Setup, shown unsigned.'#10#10 +
    'Min stores the display in memory, M+ adds to it, Mrec recalls it and '+
    'Mclr clears it. Paste puts the display in the file. The tape keeps '+
    'every step until ClrTape.',
    mtInformation, [mbOK], 0);
end;

function TCalcDlg.Key(const ACaption: string; L, T, W: Integer; Tag: Integer;
  AParent: TWinControl): TSpeedButton;
begin
  Result := TSpeedButton.Create(Form);
  Result.Parent := AParent;
  Result.SetBounds(Px(L), Px(T), Px(W), Px(24));
  Result.Caption := ACaption;
  Result.Tag := Tag;
  Result.OnClick := @KeyClick;
end;

procedure TCalcDlg.Build;
const
  RadioCaps: array[0..3] of string = ('&Bin', 'Oc&t', 'D&ec', '&Hex');
  RowY: array[0..3] of Integer = (14, 44, 74, 104);
var
  Pad, Keys: TPanel;
  Bv: TBevel;
  I: Integer;
  B: TButton;
  Y0: Integer;

  function Btn(const ACaption: string; L, W: Integer; AClick: TNotifyEvent): TButton;
  begin
    Result := TButton.Create(Form);
    Result.Parent := Form;
    Result.SetBounds(Px(L), Px(Y0), Px(W), Px(26));
    Result.Caption := ACaption;
    Result.OnClick := AClick;
  end;

  function OpKey(const ACaption: string; L, T, W: Integer; AOp: TCalcOp; AParent: TWinControl): TSpeedButton;
  begin
    Result := Key(ACaption, L, T, W, kOpBase + Ord(AOp), AParent);
  end;

begin
  Form := TForm.Create(nil);
  Form.Caption := 'Calculator';
  Form.BorderStyle := bsDialog;
  Form.Position := poMainFormCenter;
  Form.KeyPreview := True;
  Form.OnKeyDown := @FormKeyDown;
  Form.OnKeyPress := @FormKeyPress;
  Form.ClientWidth := Px(352);
  Form.ClientHeight := Px(420);

  // memory
  Key('M&in', 10, 10, 44, kMin, Form);
  BtnMplus := Key('M&+', 58, 10, 40, kMplus, Form);
  BtnMrec := Key('Mre&c', 102, 10, 48, kMrec, Form);
  BtnMclr := Key('Mc&lr', 154, 10, 48, kMclr, Form);

  // the base
  for I := 0 to 3 do
  begin
    Radios[I] := TRadioButton.Create(Form);
    Radios[I].Parent := Form;
    Radios[I].Caption := RadioCaps[I];
    Radios[I].Tag := I;
    Radios[I].SetBounds(Px(232 + (I mod 2) * 58), Px(4 + (I div 2) * 20), Px(56), Px(20));
    Radios[I].OnClick := @RadioClick;
  end;

  // the tape and the display
  TapeMemo := TMemo.Create(Form);
  TapeMemo.Parent := Form;
  TapeMemo.SetBounds(Px(10), Px(48), Px(332), Px(96));
  TapeMemo.ReadOnly := True;
  TapeMemo.ScrollBars := ssAutoVertical;
  TapeMemo.WordWrap := False;
  TapeMemo.Font.Name := 'Monospace';
  TapeMemo.TabStop := False;
  // as many characters as fit beside the scroll bar
  Form.Canvas.Font.Assign(TapeMemo.Font);
  TapeChars := Max(16, (TapeMemo.Width - Px(30)) div Max(1, Form.Canvas.TextWidth('0')));
  FillTape;

  Pad := TPanel.Create(Form);
  Pad.Parent := Form;
  Pad.SetBounds(Px(10), Px(148), Px(332), Px(26));
  Pad.BevelOuter := bvLowered;
  Pad.Color := clWindow;
  Pad.Caption := '';
  Status := TLabel.Create(Form);
  Status.Parent := Pad;
  Status.Align := alLeft;
  Status.Layout := tlCenter;
  Status.BorderSpacing.Left := Px(6);
  Status.Font.Color := clGrayText;
  Display := TLabel.Create(Form);
  Display.Parent := Pad;
  Display.Align := alClient;
  Display.Alignment := taRightJustify;
  Display.Layout := tlCenter;
  Display.BorderSpacing.Right := Px(6);
  Display.Font.Name := 'Monospace';
  Display.Font.Style := [fsBold];
  Display.Font.Color := clGreen;

  // the keys, in a frame
  Bv := TBevel.Create(Form);
  Bv.Parent := Form;
  Bv.SetBounds(Px(4), Px(182), Px(344), Px(150));
  Bv.Shape := bsFrame;
  Keys := TPanel.Create(Form);
  Keys.Parent := Form;
  Keys.SetBounds(Px(6), Px(184), Px(340), Px(146));
  Keys.BevelOuter := bvNone;
  Keys.Caption := '';

  // bit operators
  OpKey('A&nd', 8, RowY[0], 44, opAnd, Keys);
  OpKey('&Or', 8, RowY[1], 44, opOr, Keys);
  OpKey('&Xor', 56, RowY[1], 44, opXor, Keys);
  OpKey('&<Shl', 8, RowY[2], 44, opShl, Keys);
  OpKey('&>Shr', 56, RowY[2], 44, opShr, Keys);
  OpKey('Mo&d', 8, RowY[3], 44, opMod, Keys);
  Key('&!Not', 56, RowY[3], 44, kNot, Keys);

  // the pad: hex digits, then 7 8 9 / 4 5 6 / 1 2 3 / CE 0 . +-
  Bv := TBevel.Create(Form);
  Bv.Parent := Keys;
  Bv.SetBounds(Px(108), Px(4), Px(142), Px(136));
  Bv.Shape := bsFrame;
  DigitBtn[10] := Key('A', 114, RowY[0], 24, 10, Keys);
  DigitBtn[11] := Key('B', 140, RowY[0], 24, 11, Keys);
  DigitBtn[12] := Key('C', 114, RowY[1], 24, 12, Keys);
  DigitBtn[13] := Key('D', 140, RowY[1], 24, 13, Keys);
  DigitBtn[14] := Key('E', 114, RowY[2], 24, 14, Keys);
  DigitBtn[15] := Key('F', 140, RowY[2], 24, 15, Keys);
  for I := 1 to 9 do
    DigitBtn[I] := Key(IntToStr(I), 170 + ((I - 1) mod 3) * 26, RowY[2 - (I - 1) div 3], 24, I, Keys);
  Key('C&E', 114, RowY[3], 50, kCE, Keys);
  DigitBtn[0] := Key('0', 170, RowY[3], 24, 0, Keys);
  BtnPoint := Key('.', 196, RowY[3], 24, kPoint, Keys);
  Key('+-', 222, RowY[3], 24, kSign, Keys);

  // arithmetic
  Key('Clea&r', 262, RowY[0], 54, kClear, Keys);
  OpKey('*', 262, RowY[1], 26, opMul, Keys);
  OpKey('/', 290, RowY[1], 26, opDiv, Keys);
  OpKey('+', 262, RowY[2], 26, opAdd, Keys);
  OpKey('-', 290, RowY[2], 26, opSub, Keys);
  Key('=', 262, RowY[3], 54, kEquals, Keys);

  // the bottom row
  Y0 := 342;
  Btn('Clr&Tape', 8, 66, @ClrTapeClick).TabStop := False;
  Btn('&Paste', 80, 60, @PasteClick);
  B := Btn('Close', 146, 60, nil);
  B.Cancel := True;
  B.ModalResult := mrCancel;
  Btn('&Setup', 212, 60, @SetupClick);
  Btn('Help', 284, 60, @HelpClick);
  Form.ClientHeight := Px(Y0 + 36);

  case CurBase of
    2: Radios[0].Checked := True;
    8: Radios[1].Checked := True;
    16: Radios[3].Checked := True;
  else
    Radios[2].Checked := True;
  end;
end;

function CalculatorDialog(out Text: string): Boolean;
var
  D: TCalcDlg;
  S: string;
begin
  Text := '';
  if MainForm.PlayEntry('D', S) then
  begin
    if S = 'cancel' then Exit(False);
    if Copy(S, 1, 6) = 'paste=' then Delete(S, 1, 6);
    Text := S;
    Exit(True);
  end;
  D := TCalcDlg.Create;
  try
    D.Build;
    D.ClearAll;
    D.ShowState;
    D.Form.ActiveControl := nil;
    Result := D.Form.ShowModal = mrOK;
    if Result then
    begin
      Text := D.Pasted;
      MainForm.RecordEntry('D:paste=' + Text);
    end
    else
      MainForm.RecordEntry('D:cancel');
  finally
    D.Form.Free;
    D.Free;
  end;
end;

initialization
  Tape := TStringList.Create;

finalization
  Tape.Free;

end.
