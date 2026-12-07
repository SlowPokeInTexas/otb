unit appearance;

{ Screen colours and fonts, and the dialogs that choose them (after
  Multi-Edit's Customize > Colors and Customize > Fonts).

  Colours are handled as a scheme: "key=value" lines whose keys are the
  app.option names (bg, fg, sel_bg, ..., syn_comment, ...). A colour template
  is a named scheme. The built-in ones are Brief Blue (otb's default) and the
  templates Multi-Edit ships; your own are kept in <config dir>/colors.ini,
  which also holds the colours in use and the dialog's custom colours.
  Fonts (editor, message pane, project pane, dialogs) are kept in
  <config dir>/fonts.ini. Both files are read at start-up before init.lua,
  so a script can still change anything. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, Graphics;

type
  TUIFontKind = (ufEditor, ufMessages, ufProject, ufDialogs);
  TUIFont = record
    Name: string;    // '' = the default
    Size: Integer;   // 0 = the default
  end;

const
  UIFontKeys: array[TUIFontKind] of string = ('editor', 'messages', 'project', 'dialogs');
  BriefBlueName = 'Brief Blue';

var
  { the fonts other than the editor's (that one is EditorOptions.FontName / Size) }
  UIFonts: array[TUIFontKind] of TUIFont;
  { the colour template last chosen ('' after colours were changed by hand) }
  ColorTemplate: string = BriefBlueName;

{ the colours in use as "key=value" lines }
function SchemeText: string;
{ sets the colours named in Text (other keys are left as they are); no repaint }
procedure ApplySchemeText(const Text: string);
{ True for the colour option names (bg, fg, ..., gutter_bg, syn_comment...) }
function IsColorKey(const Key: string): Boolean;
function GetColorKey(const Key: string): string;
{ raises on a bad value }
procedure SetColorKey(const Key, Value: string);
{ the scheme of a template, built-in or saved; False if there is none }
function TemplateText(const Name: string; out Text: string): Boolean;
procedure ListTemplates(List: TStrings);
{ applies a template by name and remembers it (colors.ini) }
procedure UseTemplate(const Name: string);

{ "Name 11" (size optional); '' for the default }
function FontSpecStr(const F: TUIFont): string;
function ParseFontSpec(const S: string): TUIFont;
procedure SetUIFont(K: TUIFontKind; const F: TUIFont);
function GetUIFont(K: TUIFontKind): TUIFont;

{ reads colors.ini and fonts.ini (start-up, before init.lua) }
procedure LoadAppearance;
procedure SaveColors;
procedure SaveFonts;
{ puts the pane fonts on the panes (dialogs get theirs as they open) }
procedure ApplyUIFonts;

implementation

uses
  Math, IniFiles, Forms, Controls, StdCtrls, ExtCtrls, Dialogs, LCLType, LCLIntf,
  editorframe, syntax, commands, cmdextra, msgpane, projpane, main;

type
  TTemplateText = record
    Name, Text: string;
  end;

{$I mecolors.inc}

const
  PairKeys: array[0..11] of string = ('fg', 'bg', 'sel_fg', 'sel_bg', 'find_fg',
    'find_bg', 'title_fg', 'title_bg', 'active_title_fg', 'active_title_bg',
    'gutter_fg', 'gutter_bg');
  CustomCount = 16;

var
  BriefBlueText: string;     // the built-in defaults, taken at start-up
  CustomColors: array[0..CustomCount - 1] of TColor;

{ ---- colours ---- }

function HexColor(C: TColor): string;
var
  V: LongInt;
begin
  V := ColorToRGB(C);
  Result := Format('#%.2X%.2X%.2X', [Red(V), Green(V), Blue(V)]);
end;

function ParseColorValue(const S: string; out C: TColor): Boolean;
var
  St: TSyntaxStyle;
begin
  Result := ParseSyntaxStyle(S, St) and (St.Color <> clNone);
  C := St.Color;
end;

function ColorVar(const Key: string): PColor;
begin
  with EditorOptions do
    case Key of
      'fg': Result := @Fg;
      'bg': Result := @Bg;
      'sel_fg': Result := @SelFg;
      'sel_bg': Result := @SelBg;
      'find_fg': Result := @FindFg;
      'find_bg': Result := @FindBg;
      'title_fg': Result := @TitleFg;
      'title_bg': Result := @TitleBg;
      'active_title_fg': Result := @ActiveTitleFg;
      'active_title_bg': Result := @ActiveTitleBg;
      'gutter_fg': Result := @GutterFg;
      'gutter_bg': Result := @GutterBg;
    else
      Result := nil;
    end;
end;

function SynKind(const Key: string; out K: TTokenKind): Boolean;
begin
  Result := (Copy(Key, 1, 4) = 'syn_') and TokenKindFromName(Copy(Key, 5, MaxInt), K) and
    (K <> tkText);
end;

function IsColorKey(const Key: string): Boolean;
var
  K: TTokenKind;
begin
  Result := (ColorVar(Key) <> nil) or SynKind(Key, K);
end;

function GetColorKey(const Key: string): string;
var
  P: PColor;
  K: TTokenKind;
begin
  P := ColorVar(Key);
  if P <> nil then
  begin
    if P^ = clNone then Result := '' else Result := HexColor(P^);
  end
  else if SynKind(Key, K) then
    Result := SyntaxStyleStr(SyntaxStyles[K])
  else
    Result := '';
end;

procedure SetColorKey(const Key, Value: string);
var
  P: PColor;
  K: TTokenKind;
  C: TColor;
  St: TSyntaxStyle;
begin
  P := ColorVar(Key);
  if P <> nil then
  begin
    // only the gutter can be "off" (it then takes colours from the text's)
    if (Trim(Value) = '') and ((Key = 'gutter_fg') or (Key = 'gutter_bg')) then
      P^ := clNone
    else if ParseColorValue(Value, C) then
      P^ := C
    else
      raise Exception.CreateFmt('bad colour "%s" for %s (use "#RRGGBB")', [Value, Key]);
  end
  else if SynKind(Key, K) then
  begin
    if not ParseSyntaxStyle(Value, St) then
      raise Exception.CreateFmt('bad style "%s" (use "#RRGGBB [bold] [italic]")', [Value]);
    SyntaxStyles[K] := St;
  end
  else
    raise Exception.CreateFmt('unknown colour "%s"', [Key]);
end;

function SchemeText: string;
var
  S: string;
  K: TTokenKind;
begin
  Result := '';
  for S in PairKeys do
    Result := Result + S + '=' + GetColorKey(S) + LineEnding;
  for K := Succ(tkText) to High(TTokenKind) do
    Result := Result + 'syn_' + TokenKindNames[K] + '=' + SyntaxStyleStr(SyntaxStyles[K]) + LineEnding;
end;

procedure ApplySchemeText(const Text: string);
var
  L: TStringList;
  I: Integer;
begin
  L := TStringList.Create;
  try
    L.Text := Text;
    for I := 0 to L.Count - 1 do
      if IsColorKey(Trim(L.Names[I])) then
      try
        SetColorKey(Trim(L.Names[I]), L.ValueFromIndex[I]);
      except
        // a bad line in a file: keep the colour as it is
      end;
  finally
    L.Free;
  end;
end;

function ColorsFile: string;
begin
  Result := ConfigDir + 'colors.ini';
end;

function FontsFile: string;
begin
  Result := ConfigDir + 'fonts.ini';
end;

{ a section's keys as "key=value" lines }
function ReadSection(Ini: TIniFile; const Section: string): string;
var
  L: TStringList;
  I: Integer;
begin
  Result := '';
  L := TStringList.Create;
  try
    Ini.ReadSectionValues(Section, L);
    for I := 0 to L.Count - 1 do
      if IsColorKey(L.Names[I]) then Result := Result + L[I] + LineEnding;
  finally
    L.Free;
  end;
end;

procedure WriteScheme(Ini: TIniFile; const Section, Text: string);
var
  L: TStringList;
  I: Integer;
begin
  L := TStringList.Create;
  try
    L.Text := Text;
    for I := 0 to L.Count - 1 do
      if L.Names[I] <> '' then Ini.WriteString(Section, L.Names[I], L.ValueFromIndex[I]);
  finally
    L.Free;
  end;
end;

function IsBuiltinTemplate(const Name: string; out Text: string): Boolean;
var
  I: Integer;
begin
  Result := True;
  if SameText(Name, BriefBlueName) then
  begin
    Text := BriefBlueText;
    Exit;
  end;
  for I := 0 to High(MultiEditTemplates) do
    if SameText(Name, MultiEditTemplates[I].Name) then
    begin
      Text := MultiEditTemplates[I].Text;
      Exit;
    end;
  Result := False;
end;

function TemplateText(const Name: string; out Text: string): Boolean;
var
  Ini: TIniFile;
begin
  Result := IsBuiltinTemplate(Name, Text);
  if Result or not FileExists(ColorsFile) then Exit;
  Ini := TIniFile.Create(ColorsFile);
  try
    Result := Ini.SectionExists('Template:' + Name);
    if Result then Text := ReadSection(Ini, 'Template:' + Name);
  finally
    Ini.Free;
  end;
end;

procedure ListTemplates(List: TStrings);
var
  I: Integer;
  Ini: TIniFile;
  L: TStringList;
begin
  List.Clear;
  List.Add(BriefBlueName);
  for I := 0 to High(MultiEditTemplates) do List.Add(MultiEditTemplates[I].Name);
  if not FileExists(ColorsFile) then Exit;
  Ini := TIniFile.Create(ColorsFile);
  L := TStringList.Create;
  try
    Ini.ReadSections(L);
    for I := 0 to L.Count - 1 do
      if Copy(L[I], 1, 9) = 'Template:' then List.Add(Copy(L[I], 10, MaxInt));
  finally
    L.Free;
    Ini.Free;
  end;
end;

procedure SaveTemplate(const Name, Text: string);
var
  Ini: TIniFile;
begin
  ForceDirectories(ConfigDir);
  Ini := TIniFile.Create(ColorsFile);
  try
    Ini.EraseSection('Template:' + Name);
    WriteScheme(Ini, 'Template:' + Name, Text);
  finally
    Ini.Free;
  end;
end;

procedure RemoveTemplate(const Name: string);
var
  Ini: TIniFile;
begin
  if not FileExists(ColorsFile) then Exit;
  Ini := TIniFile.Create(ColorsFile);
  try
    Ini.EraseSection('Template:' + Name);
  finally
    Ini.Free;
  end;
end;

procedure SaveColors;
var
  Ini: TIniFile;
  I: Integer;
begin
  ForceDirectories(ConfigDir);
  Ini := TIniFile.Create(ColorsFile);
  try
    Ini.EraseSection('Current');
    Ini.WriteString('Current', 'template', ColorTemplate);
    Ini.WriteBool('Current', 'syntax', SyntaxEnabled);
    WriteScheme(Ini, 'Current', SchemeText);
    Ini.EraseSection('Custom Colors');
    for I := 0 to CustomCount - 1 do
      if CustomColors[I] <> clNone then
        Ini.WriteString('Custom Colors', IntToStr(I), HexColor(CustomColors[I]));
  finally
    Ini.Free;
  end;
end;

procedure UseTemplate(const Name: string);
var
  T: string;
begin
  if not TemplateText(Name, T) then
    raise Exception.CreateFmt('no colour template "%s"', [Name]);
  ApplySchemeText(T);
  ColorTemplate := Name;
  SaveColors;
end;

{ ---- fonts ---- }

function FontSpecStr(const F: TUIFont): string;
begin
  Result := F.Name;
  if F.Size > 0 then Result := Trim(Result + ' ' + IntToStr(F.Size));
end;

function ParseFontSpec(const S: string): TUIFont;
var
  P, N: Integer;
begin
  Result.Name := Trim(S);
  Result.Size := 0;
  P := LastDelimiter(' ', Result.Name);
  if (P > 0) and TryStrToInt(Copy(Result.Name, P + 1, MaxInt), N) then
  begin
    Result.Size := N;
    Result.Name := Trim(Copy(Result.Name, 1, P - 1));
  end
  else if TryStrToInt(Result.Name, N) then
  begin
    Result.Size := N;
    Result.Name := '';
  end;
end;

function GetUIFont(K: TUIFontKind): TUIFont;
begin
  if K = ufEditor then
  begin
    Result.Name := EditorOptions.FontName;
    Result.Size := EditorOptions.FontSize;
  end
  else
    Result := UIFonts[K];
end;

procedure SetUIFont(K: TUIFontKind; const F: TUIFont);
begin
  if K = ufEditor then
  begin
    if F.Name <> '' then EditorOptions.FontName := F.Name;
    if F.Size > 0 then EditorOptions.FontSize := F.Size;
  end
  else
    UIFonts[K] := F;
end;

procedure SaveFonts;
var
  Ini: TIniFile;
  K: TUIFontKind;
begin
  ForceDirectories(ConfigDir);
  Ini := TIniFile.Create(FontsFile);
  try
    for K := Low(K) to High(K) do
      Ini.WriteString('Fonts', UIFontKeys[K], FontSpecStr(GetUIFont(K)));
  finally
    Ini.Free;
  end;
end;

procedure SetFontOf(Font: TFont; const F: TUIFont; const DefName: string);
begin
  if F.Name <> '' then Font.Name := F.Name
  else if DefName <> '' then Font.Name := DefName
  else Font.Name := 'default';
  if F.Size > 0 then Font.Size := F.Size else Font.Size := 0;
end;

function MonoDefault: string;
begin
  {$IFDEF WINDOWS}Result := 'Consolas';{$ELSE}Result := 'Monospace';{$ENDIF}
end;

procedure ApplyUIFonts;
begin
  if MessagePane <> nil then
    MessagePane.SetTextFont(UIFonts[ufMessages].Name, UIFonts[ufMessages].Size);
  if ProjectPane <> nil then
    ProjectPane.SetTreeFont(UIFonts[ufProject].Name, UIFonts[ufProject].Size);
end;

{ every form but the main one opens with the dialog font }
type
  TFormFonts = class
    procedure FormAdded(Sender: TObject; Form: TCustomForm);
  end;

var
  FormFonts: TFormFonts;

procedure TFormFonts.FormAdded(Sender: TObject; Form: TCustomForm);
begin
  if (Form = Application.MainForm) or (Form = MainForm) then Exit;
  if (UIFonts[ufDialogs].Name = '') and (UIFonts[ufDialogs].Size <= 0) then Exit;
  SetFontOf(Form.Font, UIFonts[ufDialogs], '');
end;

procedure LoadAppearance;
var
  Ini: TIniFile;
  K: TUIFontKind;
  I: Integer;
  C: TColor;
  S: string;
begin
  if FileExists(ColorsFile) then
  begin
    Ini := TIniFile.Create(ColorsFile);
    try
      if Ini.SectionExists('Current') then
      begin
        ApplySchemeText(ReadSection(Ini, 'Current'));
        ColorTemplate := Ini.ReadString('Current', 'template', '');
        SyntaxEnabled := Ini.ReadBool('Current', 'syntax', True);
      end;
      for I := 0 to CustomCount - 1 do
      begin
        S := Ini.ReadString('Custom Colors', IntToStr(I), '');
        if (S <> '') and ParseColorValue(S, C) then CustomColors[I] := C;
      end;
    finally
      Ini.Free;
    end;
  end;
  if FileExists(FontsFile) then
  begin
    Ini := TIniFile.Create(FontsFile);
    try
      for K := Low(K) to High(K) do
        if Ini.ValueExists('Fonts', UIFontKeys[K]) then
          SetUIFont(K, ParseFontSpec(Ini.ReadString('Fonts', UIFontKeys[K], '')));
    finally
      Ini.Free;
    end;
  end;
end;

{ ---- shared dialog helpers ---- }

function Px(N: Integer): Integer;
begin
  Result := MulDiv(N, Screen.PixelsPerInch, 96);
end;

function MakeGroup(AOwner: TComponent; Parent: TWinControl; const Caption: string;
  L, T, W, H: Integer): TGroupBox;
begin
  Result := TGroupBox.Create(AOwner);
  Result.Caption := Caption;
  Result.SetBounds(Px(L), Px(T), Px(W), Px(H));
  Result.Parent := Parent;
end;

function MakeCheck(AOwner: TComponent; Parent: TWinControl; const Caption: string;
  L, T: Integer; OnClick: TNotifyEvent): TCheckBox;
begin
  Result := TCheckBox.Create(AOwner);
  Result.Caption := Caption;
  Result.Left := Px(L);
  Result.Top := Px(T);
  Result.OnClick := OnClick;
  Result.Parent := Parent;
end;

function MakeButton(AOwner: TComponent; Parent: TWinControl; const Caption: string;
  L, T, W: Integer; OnClick: TNotifyEvent): TButton;
begin
  Result := TButton.Create(AOwner);
  Result.Caption := Caption;
  Result.SetBounds(Px(L), Px(T), Px(W), Px(28));
  Result.OnClick := OnClick;
  Result.Parent := Parent;
end;

function MakeLabel(AOwner: TComponent; Parent: TWinControl; const Caption: string;
  L, T: Integer): TLabel;
begin
  Result := TLabel.Create(AOwner);
  Result.Caption := Caption;
  Result.Left := Px(L);
  Result.Top := Px(T);
  Result.Parent := Parent;
end;

{ ---- the Colors dialog ---- }

type
  TItemKind = (ikHeader, ikPair, ikSyntax);
  TColorItem = record
    Caption: string;
    Kind: TItemKind;
    FgKey, BgKey: string;   // ikSyntax: FgKey is the syn_ key
  end;

const
  ColorItems: array[0..18] of TColorItem = (
    (Caption: 'Editing'; Kind: ikHeader; FgKey: ''; BgKey: ''),
    (Caption: 'Normal Text'; Kind: ikPair; FgKey: 'fg'; BgKey: 'bg'),
    (Caption: 'Highlighted (Block) Text'; Kind: ikPair; FgKey: 'sel_fg'; BgKey: 'sel_bg'),
    (Caption: 'Search Highlight Text'; Kind: ikPair; FgKey: 'find_fg'; BgKey: 'find_bg'),
    (Caption: 'Gutter'; Kind: ikPair; FgKey: 'gutter_fg'; BgKey: 'gutter_bg'),
    (Caption: 'Window Title'; Kind: ikPair; FgKey: 'title_fg'; BgKey: 'title_bg'),
    (Caption: 'Active Window Title'; Kind: ikPair; FgKey: 'active_title_fg'; BgKey: 'active_title_bg'),
    (Caption: 'Syntax Highlighting'; Kind: ikHeader; FgKey: ''; BgKey: ''),
    (Caption: 'Reserved Words'; Kind: ikSyntax; FgKey: 'syn_keyword'; BgKey: ''),
    (Caption: 'Types'; Kind: ikSyntax; FgKey: 'syn_type'; BgKey: ''),
    (Caption: 'Built-ins'; Kind: ikSyntax; FgKey: 'syn_builtin'; BgKey: ''),
    (Caption: 'Constants'; Kind: ikSyntax; FgKey: 'syn_constant'; BgKey: ''),
    (Caption: 'Variables'; Kind: ikSyntax; FgKey: 'syn_variable'; BgKey: ''),
    (Caption: 'Symbol Text'; Kind: ikSyntax; FgKey: 'syn_operator'; BgKey: ''),
    (Caption: 'Comments'; Kind: ikSyntax; FgKey: 'syn_comment'; BgKey: ''),
    (Caption: 'Preprocessor'; Kind: ikSyntax; FgKey: 'syn_preprocessor'; BgKey: ''),
    (Caption: 'Numeric Text'; Kind: ikSyntax; FgKey: 'syn_number'; BgKey: ''),
    (Caption: 'String Text'; Kind: ikSyntax; FgKey: 'syn_string'; BgKey: ''),
    (Caption: ''; Kind: ikHeader; FgKey: ''; BgKey: ''));

  SampleText: array[0..18] of string = ('', '', '', '', ' 123', '', '', '',
    ' begin', ' Integer', ' WriteLn', ' nil', ' $x', ' := ;', ' { note }',
    ' {$IFDEF}', ' 42', ' ''text''', '');

type
  TColorsDialog = class
  private
    FForm: TForm;
    FTemplates: TComboBox;
    FList: TListBox;
    FBasic, FCustom: TPaintBox;
    FSynOn, FOff, FBold, FItalic: TCheckBox;
    FHint: TLabel;
    FScheme: TStringList;       // the working copy: key=value
    FCustomSel: Integer;
    FUpdating: Boolean;
    FChanged: Boolean;          // changed by hand since a template was chosen
    function Item: Integer;
    function Val(const Key: string): string;
    function ColorOf(const Key: string; Def: TColor): TColor;
    procedure ItemColors(I: Integer; out Fg, Bg: TColor; out Style: TFontStyles);
    procedure SetItemColor(Fore: Boolean; C: TColor);
    procedure ShowItem;
    procedure LoadTemplate(const Name: string);
    procedure FillTemplates(const Select: string);
    procedure ListDraw(Control: TWinControl; Index: Integer; ARect: TRect; State: TOwnerDrawState);
    procedure ListClick(Sender: TObject);
    procedure ListSelect(Sender: TObject; User: Boolean);
    procedure TemplateSelect(Sender: TObject);
    procedure SaveClick(Sender: TObject);
    procedure RemoveClick(Sender: TObject);
    procedure DefineClick(Sender: TObject);
    procedure RemoveCustomClick(Sender: TObject);
    procedure OffClick(Sender: TObject);
    procedure StyleClick(Sender: TObject);
    procedure GridPaint(Sender: TObject);
    procedure GridMouseDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    function GridColor(Grid: TPaintBox; Index: Integer): TColor;
    function GridCount(Grid: TPaintBox): Integer;
  public
    constructor Create;
    destructor Destroy; override;
    function Execute: Boolean;
  end;

const
  CellW = 22;
  CellH = 18;

constructor TColorsDialog.Create;
var
  I: Integer;
  G: TGroupBox;
begin
  FScheme := TStringList.Create;
  FScheme.Text := SchemeText;
  FCustomSel := -1;
  FForm := TForm.CreateNew(nil);
  FForm.Caption := 'Colors';
  FForm.BorderStyle := bsDialog;
  FForm.Position := poMainFormCenter;
  FForm.ClientWidth := Px(620);
  FForm.ClientHeight := Px(470);

  // left: templates over the list of screen items
  G := MakeGroup(FForm, FForm, 'Color &Templates', 8, 6, 300, 92);
  FTemplates := TComboBox.Create(FForm);
  FTemplates.SetBounds(Px(8), Px(4), Px(280), Px(28));
  FTemplates.DropDownCount := 16;
  FTemplates.OnSelect := @TemplateSelect;
  FTemplates.Parent := G;
  MakeButton(FForm, G, '&Save', 60, 38, 80, @SaveClick);
  MakeButton(FForm, G, '&Remove', 150, 38, 80, @RemoveClick);

  FList := TListBox.Create(FForm);
  FList.SetBounds(Px(8), Px(106), Px(300), Px(356));
  FList.Style := lbOwnerDrawFixed;
  FList.ItemHeight := Px(22);
  for I := 0 to High(ColorItems) - 1 do FList.Items.Add(ColorItems[I].Caption);
  FList.OnDrawItem := @ListDraw;
  FList.OnClick := @ListClick;
  FList.OnSelectionChange := @ListSelect;
  FList.Parent := FForm;

  // right: syntax switch, the colour grids, control and font style
  G := MakeGroup(FForm, FForm, 'Syntax Highlighting', 318, 6, 294, 52);
  FSynOn := MakeCheck(FForm, G, 'O&n', 8, 2, nil);
  FSynOn.Checked := SyntaxEnabled;

  MakeLabel(FForm, FForm, '&Basic Colors:', 318, 66);
  FBasic := TPaintBox.Create(FForm);
  FBasic.SetBounds(Px(318), Px(84), Px(8 * CellW + 2), Px(6 * CellH + 2));
  FBasic.OnPaint := @GridPaint;
  FBasic.OnMouseDown := @GridMouseDown;
  FBasic.Parent := FForm;

  MakeLabel(FForm, FForm, 'C&ustom Colors:', 318, 200);
  FCustom := TPaintBox.Create(FForm);
  FCustom.SetBounds(Px(318), Px(218), Px(8 * CellW + 2), Px(2 * CellH + 2));
  FCustom.OnPaint := @GridPaint;
  FCustom.OnMouseDown := @GridMouseDown;
  FCustom.Parent := FForm;
  MakeButton(FForm, FForm, '&Define...', 318, 262, 86, @DefineClick);
  MakeButton(FForm, FForm, 'Remo&ve', 412, 262, 86, @RemoveCustomClick);

  G := MakeGroup(FForm, FForm, 'Control', 512, 66, 100, 60);
  FOff := MakeCheck(FForm, G, '&Off', 8, 4, @OffClick);
  G := MakeGroup(FForm, FForm, 'Font Style', 512, 134, 100, 82);
  FBold := MakeCheck(FForm, G, 'B&old', 8, 4, @StyleClick);
  FItalic := MakeCheck(FForm, G, '&Italic', 8, 30, @StyleClick);

  FHint := MakeLabel(FForm, FForm, '', 318, 300);
  FHint.WordWrap := True;
  FHint.AutoSize := False;
  FHint.SetBounds(Px(318), Px(300), Px(294), Px(110));

  with MakeButton(FForm, FForm, 'OK', 432, 430, 84, nil) do
  begin
    ModalResult := mrOK;
    Default := True;
  end;
  with MakeButton(FForm, FForm, 'Cancel', 526, 430, 84, nil) do
  begin
    ModalResult := mrCancel;
    Cancel := True;
  end;

  FillTemplates(ColorTemplate);
  FList.ItemIndex := 1;
  ShowItem;
end;

destructor TColorsDialog.Destroy;
begin
  FForm.Free;
  FScheme.Free;
  inherited Destroy;
end;

function TColorsDialog.Item: Integer;
begin
  Result := FList.ItemIndex;
  if (Result < 0) or (Result > High(ColorItems) - 1) then Result := -1;
end;

function TColorsDialog.Val(const Key: string): string;
begin
  Result := FScheme.Values[Key];
end;

function TColorsDialog.ColorOf(const Key: string; Def: TColor): TColor;
begin
  if not ParseColorValue(Val(Key), Result) then Result := Def;
end;

procedure TColorsDialog.ItemColors(I: Integer; out Fg, Bg: TColor; out Style: TFontStyles);
var
  It: TColorItem;
  St: TSyntaxStyle;
begin
  It := ColorItems[I];
  Style := [];
  Fg := ColorOf('fg', clWhite);
  Bg := ColorOf('bg', clNavy);
  case It.Kind of
    ikPair:
      if (It.FgKey = 'gutter_fg') and (Val('gutter_fg') = '') then
        DefaultGutterColors(Bg, Fg, Bg, Fg)
      else
      begin
        Fg := ColorOf(It.FgKey, Fg);
        Bg := ColorOf(It.BgKey, Bg);
      end;
    ikSyntax:
      if ParseSyntaxStyle(Val(It.FgKey), St) then
      begin
        if St.Color <> clNone then Fg := St.Color;
        if St.Bold then Include(Style, fsBold);
        if St.Italic then Include(Style, fsItalic);
      end;
  end;
end;

procedure TColorsDialog.ListDraw(Control: TWinControl; Index: Integer; ARect: TRect;
  State: TOwnerDrawState);
var
  Fg, Bg: TColor;
  St: TFontStyles;
  C: TCanvas;
  R: TRect;
begin
  C := FList.Canvas;
  if (Index < 0) or (Index > High(ColorItems) - 1) then Exit;
  if ColorItems[Index].Kind = ikHeader then
  begin
    C.Brush.Color := clBtnFace;
    C.FillRect(ARect);
    C.Font.Color := clBtnText;
    C.Font.Style := [fsBold];
    C.TextOut(ARect.Left + Px(4), ARect.Top + Px(3), ColorItems[Index].Caption);
    Exit;
  end;
  // each item in its own colours, Multi-Edit style; the selection is a frame
  ItemColors(Index, Fg, Bg, St);
  C.Brush.Color := clWindow;
  C.FillRect(ARect);
  R := Rect(ARect.Left + Px(10), ARect.Top + 1, ARect.Right - 1, ARect.Bottom - 1);
  C.Brush.Color := Bg;
  C.FillRect(R);
  C.Font.Color := Fg;
  C.Font.Style := St;
  C.Brush.Style := bsClear;
  C.TextOut(R.Left + Px(4), R.Top + Px(2), ColorItems[Index].Caption + SampleText[Index]);
  C.Brush.Style := bsSolid;
  // the selection: a strip in the margin, which shows on any colours
  if odSelected in State then
  begin
    C.Brush.Color := clHighlight;
    C.FillRect(Rect(ARect.Left, ARect.Top, ARect.Left + Px(7), ARect.Bottom));
  end;
end;

procedure TColorsDialog.ShowItem;
var
  I: Integer;
  St: TSyntaxStyle;
  K: TItemKind;
begin
  FUpdating := True;
  try
    I := Item;
    if I < 0 then K := ikHeader else K := ColorItems[I].Kind;
    FOff.Enabled := (K = ikSyntax) or ((K = ikPair) and (ColorItems[I].FgKey = 'gutter_fg'));
    FBold.Enabled := K = ikSyntax;
    FItalic.Enabled := K = ikSyntax;
    FOff.Checked := False;
    FBold.Checked := False;
    FItalic.Checked := False;
    if K = ikSyntax then
    begin
      ParseSyntaxStyle(Val(ColorItems[I].FgKey), St);
      FOff.Checked := St.Color = clNone;
      FBold.Checked := St.Bold;
      FItalic.Checked := St.Italic;
      FHint.Caption := 'Left click a colour for the text. Syntax colours use the ' +
        'Normal Text background; Off draws them in the Normal Text colour.';
    end
    else if K = ikPair then
    begin
      if ColorItems[I].FgKey = 'gutter_fg' then
      begin
        FOff.Checked := Val('gutter_fg') = '';
        FHint.Caption := 'Left click a colour for the text, right click for the ' +
          'background. Off: the gutter takes colours close to the text''s.';
      end
      else
        FHint.Caption := 'Left click a colour for the text, right click for the background.';
    end
    else
      FHint.Caption := '';
  finally
    FUpdating := False;
  end;
  FBasic.Invalidate;
  FCustom.Invalidate;
end;

procedure TColorsDialog.ListClick(Sender: TObject);
var
  I: Integer;
begin
  // headers are not items: step onto the next one
  I := FList.ItemIndex;
  if (I >= 0) and (I < High(ColorItems)) and (ColorItems[I].Kind = ikHeader) and
    (I + 1 < FList.Items.Count) then
    FList.ItemIndex := I + 1;
  ShowItem;
end;

procedure TColorsDialog.ListSelect(Sender: TObject; User: Boolean);
begin
  ListClick(Sender);
end;

procedure TColorsDialog.SetItemColor(Fore: Boolean; C: TColor);
var
  I: Integer;
  It: TColorItem;
  St: TSyntaxStyle;
  GBg, GFg: TColor;
begin
  I := Item;
  if I < 0 then Exit;
  It := ColorItems[I];
  case It.Kind of
    ikHeader: Exit;
    ikPair:
      begin
        if (It.FgKey = 'gutter_fg') and (Val('gutter_fg') = '') then
        begin
          // turning the gutter's own colours on: start from its default ones
          DefaultGutterColors(ColorOf('bg', clNavy), ColorOf('fg', clWhite), GBg, GFg);
          FScheme.Values['gutter_fg'] := HexColor(GFg);
          FScheme.Values['gutter_bg'] := HexColor(GBg);
        end;
        if Fore then FScheme.Values[It.FgKey] := HexColor(C)
        else FScheme.Values[It.BgKey] := HexColor(C);
      end;
    ikSyntax:
      begin
        if not Fore then
        begin
          Beep;
          Exit;
        end;
        ParseSyntaxStyle(Val(It.FgKey), St);
        St.Color := C;
        FScheme.Values[It.FgKey] := SyntaxStyleStr(St);
      end;
  end;
  FChanged := True;
  FList.Invalidate;
  ShowItem;
end;

procedure TColorsDialog.OffClick(Sender: TObject);
var
  I: Integer;
  St: TSyntaxStyle;
  Fg, Bg: TColor;
  Sty: TFontStyles;
begin
  if FUpdating then Exit;
  I := Item;
  if I < 0 then Exit;
  if ColorItems[I].Kind = ikSyntax then
  begin
    ParseSyntaxStyle(Val(ColorItems[I].FgKey), St);
    if FOff.Checked then St.Color := clNone
    else St.Color := ColorOf('fg', clWhite);
    FScheme.Values[ColorItems[I].FgKey] := SyntaxStyleStr(St);
  end
  else if ColorItems[I].FgKey = 'gutter_fg' then
  begin
    if FOff.Checked then
    begin
      FScheme.Values['gutter_fg'] := '';
      FScheme.Values['gutter_bg'] := '';
    end
    else
    begin
      ItemColors(I, Fg, Bg, Sty);
      FScheme.Values['gutter_fg'] := HexColor(Fg);
      FScheme.Values['gutter_bg'] := HexColor(Bg);
    end;
  end;
  FChanged := True;
  FList.Invalidate;
  ShowItem;
end;

procedure TColorsDialog.StyleClick(Sender: TObject);
var
  I: Integer;
  St: TSyntaxStyle;
begin
  if FUpdating then Exit;
  I := Item;
  if (I < 0) or (ColorItems[I].Kind <> ikSyntax) then Exit;
  ParseSyntaxStyle(Val(ColorItems[I].FgKey), St);
  St.Bold := FBold.Checked;
  St.Italic := FItalic.Checked;
  FScheme.Values[ColorItems[I].FgKey] := SyntaxStyleStr(St);
  FChanged := True;
  FList.Invalidate;
end;

function TColorsDialog.GridCount(Grid: TPaintBox): Integer;
begin
  if Grid = FBasic then Result := Length(BasicColors) else Result := CustomCount;
end;

function TColorsDialog.GridColor(Grid: TPaintBox; Index: Integer): TColor;
begin
  if Grid = FBasic then Result := BasicColors[Index] else Result := CustomColors[Index];
end;

procedure TColorsDialog.GridPaint(Sender: TObject);
var
  G: TPaintBox;
  I, X, Y, W, H: Integer;
  C, Fg, Bg: TColor;
  St: TFontStyles;
  Mark: string;
  R: TRect;
begin
  G := TPaintBox(Sender);
  W := Px(CellW);
  H := Px(CellH);
  Fg := clNone;
  Bg := clNone;
  if Item >= 0 then
  begin
    ItemColors(Item, Fg, Bg, St);
    if ColorItems[Item].Kind = ikSyntax then Bg := clNone;   // not chosen here
  end;
  G.Canvas.Font.Size := 7;
  G.Canvas.Font.Style := [fsBold];
  for I := 0 to GridCount(G) - 1 do
  begin
    X := 1 + (I mod 8) * W;
    Y := 1 + (I div 8) * H;
    R := Rect(X + 2, Y + 2, X + W - 2, Y + H - 2);
    C := GridColor(G, I);
    G.Canvas.Pen.Color := clBtnShadow;
    if C = clNone then
    begin
      G.Canvas.Brush.Color := clBtnFace;
      G.Canvas.Rectangle(R);
    end
    else
    begin
      G.Canvas.Brush.Color := C;
      G.Canvas.Rectangle(R);
      // Multi-Edit marks the item's colours: FG, BG (or FB for both)
      Mark := '';
      if ColorToRGB(C) = ColorToRGB(Fg) then Mark := 'F';
      if ColorToRGB(C) = ColorToRGB(Bg) then Mark := Mark + 'B';
      if Mark = 'F' then Mark := 'FG' else if Mark = 'B' then Mark := 'BG';
      if Mark <> '' then
      begin
        if (Red(ColorToRGB(C)) * 3 + Green(ColorToRGB(C)) * 6 + Blue(ColorToRGB(C))) div 10 > 128 then
          G.Canvas.Font.Color := clBlack
        else
          G.Canvas.Font.Color := clWhite;
        G.Canvas.Brush.Style := bsClear;
        G.Canvas.TextOut(R.Left + (R.Width - G.Canvas.TextWidth(Mark)) div 2,
          R.Top + (R.Height - G.Canvas.TextHeight(Mark)) div 2, Mark);
        G.Canvas.Brush.Style := bsSolid;
      end;
    end;
    if (G = FCustom) and (I = FCustomSel) then
    begin
      G.Canvas.Brush.Style := bsClear;
      G.Canvas.Pen.Color := clHighlight;
      G.Canvas.Rectangle(X, Y, X + W, Y + H);
      G.Canvas.Brush.Style := bsSolid;
    end;
  end;
end;

procedure TColorsDialog.GridMouseDown(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
var
  G: TPaintBox;
  I: Integer;
  C: TColor;
begin
  G := TPaintBox(Sender);
  I := ((Y - 1) div Px(CellH)) * 8 + (X - 1) div Px(CellW);
  if (X < 1) or (I < 0) or (I >= GridCount(G)) or ((X - 1) div Px(CellW) > 7) then Exit;
  if G = FCustom then
  begin
    FCustomSel := I;
    FCustom.Invalidate;
  end;
  C := GridColor(G, I);
  if C = clNone then Exit;
  if Button = mbLeft then SetItemColor(True, C)
  else if Button = mbRight then SetItemColor(False, C);
end;

procedure TColorsDialog.DefineClick(Sender: TObject);
var
  D: TColorDialog;
  I: Integer;
  Fg, Bg: TColor;
  St: TFontStyles;
begin
  D := TColorDialog.Create(nil);
  try
    if Item >= 0 then
    begin
      ItemColors(Item, Fg, Bg, St);
      D.Color := Fg;
    end;
    if not D.Execute then Exit;
    // into the selected custom slot, else the first free one, else the last
    I := FCustomSel;
    if (I < 0) or (CustomColors[I] <> clNone) then
    begin
      I := 0;
      while (I < CustomCount) and (CustomColors[I] <> clNone) do Inc(I);
      if I >= CustomCount then I := Max(FCustomSel, CustomCount - 1);
    end;
    CustomColors[I] := D.Color;
    FCustomSel := I;
    FCustom.Invalidate;
  finally
    D.Free;
  end;
end;

procedure TColorsDialog.RemoveCustomClick(Sender: TObject);
begin
  if FCustomSel < 0 then Exit;
  CustomColors[FCustomSel] := clNone;
  FCustom.Invalidate;
end;

procedure TColorsDialog.FillTemplates(const Select: string);
begin
  ListTemplates(FTemplates.Items);
  FTemplates.Text := Select;
end;

procedure TColorsDialog.LoadTemplate(const Name: string);
var
  T: string;
  L: TStringList;
  I: Integer;
begin
  if not TemplateText(Name, T) then Exit;
  L := TStringList.Create;
  try
    L.Text := T;
    for I := 0 to L.Count - 1 do
      if L.Names[I] <> '' then FScheme.Values[L.Names[I]] := L.ValueFromIndex[I];
    // Values[] := '' deletes: put the "off" gutter back as an empty value
    if FScheme.IndexOfName('gutter_fg') < 0 then FScheme.Add('gutter_fg=');
    if FScheme.IndexOfName('gutter_bg') < 0 then FScheme.Add('gutter_bg=');
  finally
    L.Free;
  end;
  FChanged := False;
  FList.Invalidate;
  ShowItem;
end;

procedure TColorsDialog.TemplateSelect(Sender: TObject);
begin
  if FTemplates.ItemIndex >= 0 then LoadTemplate(FTemplates.Items[FTemplates.ItemIndex]);
end;

procedure TColorsDialog.SaveClick(Sender: TObject);
var
  N, T: string;
begin
  N := Trim(FTemplates.Text);
  if N = '' then
  begin
    ShowMessage('Type a name for the template first.');
    Exit;
  end;
  if IsBuiltinTemplate(N, T) then
  begin
    ShowMessage('"' + N + '" is built in: save your colours under another name.');
    Exit;
  end;
  SaveTemplate(N, FScheme.Text);
  FChanged := False;
  FillTemplates(N);
end;

procedure TColorsDialog.RemoveClick(Sender: TObject);
var
  N, T: string;
begin
  N := Trim(FTemplates.Text);
  if IsBuiltinTemplate(N, T) then
  begin
    ShowMessage('"' + N + '" is built in and cannot be removed.');
    Exit;
  end;
  if not TemplateText(N, T) then Exit;
  if MessageDlg('Remove the colour template "' + N + '"?', mtConfirmation,
    [mbYes, mbNo], 0) <> mrYes then Exit;
  RemoveTemplate(N);
  FillTemplates('');
end;

function TColorsDialog.Execute: Boolean;
var
  I: Integer;
  Saved: array[0..CustomCount - 1] of TColor;
begin
  for I := 0 to CustomCount - 1 do Saved[I] := CustomColors[I];
  Result := FForm.ShowModal = mrOK;
  if not Result then
  begin
    for I := 0 to CustomCount - 1 do CustomColors[I] := Saved[I];
    Exit;
  end;
  ApplySchemeText(FScheme.Text);
  // empty values were dropped by Values[]: an "off" gutter
  if FScheme.Values['gutter_fg'] = '' then SetColorKey('gutter_fg', '');
  if FScheme.Values['gutter_bg'] = '' then SetColorKey('gutter_bg', '');
  if FChanged then ColorTemplate := '' else ColorTemplate := Trim(FTemplates.Text);
  SyntaxEnabled := FSynOn.Checked;
  SaveColors;
  MainForm.ApplyOptionsAll;
end;

procedure CmdColorsDialog;
var
  D: TColorsDialog;
begin
  if MainForm.Playing then Exit;
  D := TColorsDialog.Create;
  try
    D.Execute;
  finally
    D.Free;
  end;
end;

{ ---- the Fonts dialog ---- }

type
  TFontsDialog = class
  private
    FForm: TForm;
    FFonts: array[TUIFontKind] of TUIFont;
    FLabels: array[TUIFontKind] of TLabel;
    procedure ShowFont(K: TUIFontKind);
    procedure PickClick(Sender: TObject);
    procedure DefaultsClick(Sender: TObject);
  public
    constructor Create;
    destructor Destroy; override;
    function Execute: Boolean;
  end;

const
  FontCaptions: array[TUIFontKind] of string = ('Default &Editing font',
    '&Message pane font', '&Project pane font', '&Dialog font');

constructor TFontsDialog.Create;
var
  K: TUIFontKind;
  G: TGroupBox;
  B: TButton;
  T: Integer;
begin
  FForm := TForm.CreateNew(nil);
  FForm.Caption := 'Fonts';
  FForm.BorderStyle := bsDialog;
  FForm.Position := poMainFormCenter;
  FForm.ClientWidth := Px(440);
  T := 6;
  for K := Low(K) to High(K) do
  begin
    FFonts[K] := GetUIFont(K);
    G := MakeGroup(FForm, FForm, FontCaptions[K], 8, T, 424, 62);
    B := MakeButton(FForm, G, '...', 8, 2, 40, @PickClick);
    B.Tag := Ord(K);
    FLabels[K] := MakeLabel(FForm, G, '', 60, 6);
    ShowFont(K);
    Inc(T, 70);
  end;
  MakeButton(FForm, FForm, 'De&faults', 8, T + 4, 84, @DefaultsClick);
  with MakeButton(FForm, FForm, 'OK', 254, T + 4, 84, nil) do
  begin
    ModalResult := mrOK;
    Default := True;
  end;
  with MakeButton(FForm, FForm, 'Cancel', 348, T + 4, 84, nil) do
  begin
    ModalResult := mrCancel;
    Cancel := True;
  end;
  FForm.ClientHeight := Px(T + 40);
end;

destructor TFontsDialog.Destroy;
begin
  FForm.Free;
  inherited Destroy;
end;

procedure TFontsDialog.ShowFont(K: TUIFontKind);
var
  S: string;
begin
  // as Multi-Edit shows it ("Name  11Pt"), drawn in the font itself
  if FFonts[K].Name = '' then S := '(default)' else S := FFonts[K].Name;
  if FFonts[K].Size > 0 then S := S + '  ' + IntToStr(FFonts[K].Size) + 'Pt';
  FLabels[K].Caption := S;
  if (K = ufMessages) then SetFontOf(FLabels[K].Font, FFonts[K], MonoDefault)
  else SetFontOf(FLabels[K].Font, FFonts[K], '');
end;

procedure TFontsDialog.PickClick(Sender: TObject);
var
  K: TUIFontKind;
  D: TFontDialog;
begin
  K := TUIFontKind(TButton(Sender).Tag);
  D := TFontDialog.Create(nil);
  try
    if K = ufMessages then SetFontOf(D.Font, FFonts[K], MonoDefault)
    else SetFontOf(D.Font, FFonts[K], '');
    if K = ufEditor then D.Options := D.Options + [fdFixedPitchOnly];
    D.Title := StringReplace(FontCaptions[K], '&', '', []);
    if not D.Execute then Exit;
    FFonts[K].Name := D.Font.Name;
    FFonts[K].Size := D.Font.Size;
    ShowFont(K);
  finally
    D.Free;
  end;
end;

procedure TFontsDialog.DefaultsClick(Sender: TObject);
var
  K: TUIFontKind;
begin
  for K := Low(K) to High(K) do
  begin
    FFonts[K].Name := '';
    FFonts[K].Size := 0;
  end;
  FFonts[ufEditor].Name := 'Monospace';
  FFonts[ufEditor].Size := 11;
  for K := Low(K) to High(K) do ShowFont(K);
end;

function TFontsDialog.Execute: Boolean;
var
  K: TUIFontKind;
begin
  Result := FForm.ShowModal = mrOK;
  if not Result then Exit;
  for K := Low(K) to High(K) do SetUIFont(K, FFonts[K]);
  SaveFonts;
  MainForm.ApplyOptionsAll;
end;

procedure CmdFontsDialog;
var
  D: TFontsDialog;
begin
  if MainForm.Playing then Exit;
  D := TFontsDialog.Create;
  try
    D.Execute;
  finally
    D.Free;
  end;
end;

var
  I: Integer;

initialization
  // Brief Blue is otb's built-in colouring, as the units above set it up
  BriefBlueText := SchemeText;
  for I := 0 to CustomCount - 1 do CustomColors[I] := clNone;
  FormFonts := TFormFonts.Create;
  Screen.AddHandlerFormAdded(@FormFonts.FormAdded);
  RegisterCommand('colors_dialog', @CmdColorsDialog,
    'Choose the screen colours, or a colour template (Multi-Edit style).');
  RegisterCommand('fonts_dialog', @CmdFontsDialog,
    'Choose the fonts of the editor, the message and project panes, and dialogs.');

finalization
  FormFonts.Free;
end.
