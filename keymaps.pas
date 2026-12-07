unit keymaps;

{ Keymaps: whole sets of key bindings that can be switched, edited, saved
  and loaded.

  Built in: brief (the default), vi, vscode, vstudio (Visual Studio) and
  xwin (JetBrains' "Default for XWin"). A keymap saved under a built-in's
  name overrides it until it is reset; any other name makes a new keymap.
  Saved keymaps live in <config>/keymaps/<name>.keys, and the keymap in use
  is remembered in <config>/keymap.

  The file format, one binding per line:

    # a comment
    @name Display Name        the name shown in the keymap list
    @start normal             the key mode to start in (vi)
    @include cua              the bindings of another keymap
    Ctrl+S = write_buffer     a key and the command it runs
    Ctrl+K Ctrl+C = comment   a key sequence
    [normal]                  the following bindings are in key mode "normal"
    []                        back to the plain table

  init.lua runs after the keymap is loaded, so app.bind still has the last
  word. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils;

type
  TKeymapData = class
  public
    Name: string;        // file name part: brief, vi, my_keys
    Title: string;       // @name
    StartMode: string;   // @start
    KeysVersion: Integer; // @keys: the Brief keymap version it was saved at (-1: none)
    { 'mode:Keys'#9'command' in order. A key may appear twice with different
      commands (a conflict: the later one wins when it is loaded); Objects
      holds the include depth the line came from while parsing }
    Entries: TStringList;
    constructor Create;
    destructor Destroy; override;
    procedure SetBinding(const Binding, Command: string);
    { a line of a keymap file at include depth Depth: a binding of the same
      key from an included keymap gives way, one from the same file stays
      beside it (a conflict) }
    procedure ParsedBinding(const Binding, Command: string; Depth: Integer);
    procedure RemoveBinding(const Binding: string);
    function AsText: string;
  end;

{ the built-in keymap names, then the user's own }
procedure ListKeymaps(List: TStrings);
function IsBuiltinKeymap(const Name: string): Boolean;
{ the saved copy overrides the built-in }
function HasUserKeymap(const Name: string): Boolean;
function KeymapFile(const Name: string): string;
function KeymapTitle(const Name: string): string;
{ reads a keymap (raises on an unknown name); Errors gets bad lines }
function ReadKeymap(const Name: string; Errors: TStrings = nil): TKeymapData;
function ParseKeymap(const AName, Text: string; Errors: TStrings = nil): TKeymapData;
{ makes it the active keymap and remembers the choice }
procedure LoadKeymap(const Name: string; Remember: Boolean = True);
{ writes Data to the user's keymap directory }
procedure WriteKeymap(Data: TKeymapData);
{ saves the bindings in effect now (including app.bind changes) as Name }
procedure SaveCurrentKeymap(const Name: string);
{ deletes the user's copy (a built-in goes back to its defaults) }
procedure ResetKeymap(const Name: string);
{ the keymap chosen last time, or brief }
procedure LoadStartupKeymap;
function ValidKeymapName(const Name: string): Boolean;
{ makes a new keymap of the user's called Name (titled Title, or Name):
  Base's keys copied, or none when Base is ''. Raises on a bad or taken
  name or an unknown Base }
procedure CreateKeymap(const Name, Title, Base: string);

implementation

uses
  Math, StrUtils, Forms, Controls, StdCtrls, ExtCtrls, ComCtrls, Dialogs, LCLType,
  Graphics, Grids, oskeys, commands, keynames, editorframe, defaults, edcore, cmdbrief, cmdextra, otbdlg, main;

{ again: compiling the units above can reset it (a uses cycle) }
{$WARN 5024 OFF}

const
  {$I keymaptexts.inc}

  BuiltinNames: array[0..4] of string = ('brief', 'vi', 'vscode', 'vstudio', 'xwin');

{ ---------------- data ---------------- }

constructor TKeymapData.Create;
begin
  KeysVersion := -1;
  Entries := TStringList.Create;
  // a tab, not '=': "Shift+=" is a key
  Entries.NameValueSeparator := #9;
end;

destructor TKeymapData.Destroy;
begin
  Entries.Free;
  inherited Destroy;
end;

procedure TKeymapData.SetBinding(const Binding, Command: string);
var
  I: Integer;
begin
  I := Entries.IndexOfName(Binding);
  if I >= 0 then Entries.ValueFromIndex[I] := Command
  else Entries.Add(Binding + #9 + Command);
end;

procedure TKeymapData.ParsedBinding(const Binding, Command: string; Depth: Integer);
var
  I, Replaced: Integer;
  Same: Boolean;
begin
  Replaced := -1;
  Same := False;
  for I := Entries.Count - 1 downto 0 do
    if Entries.Names[I] = Binding then
    begin
      if PtrInt(Entries.Objects[I]) > Depth then
      begin
        // from an included keymap: this line overrides it, in its place
        if Replaced >= 0 then Entries.Delete(Replaced);
        Replaced := I;
      end
      else if Entries.ValueFromIndex[I] = Command then
        Same := True;
    end;
  if Replaced >= 0 then
  begin
    if Same then Entries.Delete(Replaced)
    else
    begin
      Entries[Replaced] := Binding + #9 + Command;
      Entries.Objects[Replaced] := TObject(PtrInt(Depth));
    end;
  end
  else if not Same then
    Entries.AddObject(Binding + #9 + Command, TObject(PtrInt(Depth)));
end;

procedure TKeymapData.RemoveBinding(const Binding: string);
var
  I: Integer;
begin
  I := Entries.IndexOfName(Binding);
  if I >= 0 then Entries.Delete(I);
end;

procedure SplitBinding(const Binding: string; out AMode, Keys: string);
var
  P: Integer;
begin
  P := Pos(':', Binding);
  // a mode is lower case letters; key names start upper case or are symbols
  if (P > 1) and (Binding[1] in ['a'..'z']) then
  begin
    AMode := Copy(Binding, 1, P - 1);
    Keys := Copy(Binding, P + 1, MaxInt);
  end
  else
  begin
    AMode := '';
    Keys := Binding;
  end;
end;

function TKeymapData.AsText: string;
var
  Modes: TStringList;
  I, J: Integer;
  M, K: string;
begin
  Result := '# OTB keymap'#10;
  if Title <> '' then Result := Result + '@name ' + Title + #10;
  if StartMode <> '' then Result := Result + '@start ' + StartMode + #10;
  // what the built-in Brief keymap had when this was saved (see ReadKeymap)
  Result := Result + '@keys ' + IntToStr(BriefKeysVersion) + #10;
  Modes := TStringList.Create;
  try
    Modes.Add('');
    for I := 0 to Entries.Count - 1 do
    begin
      SplitBinding(Entries.Names[I], M, K);
      if Modes.IndexOf(M) < 0 then Modes.Add(M);
    end;
    for J := 0 to Modes.Count - 1 do
    begin
      if Modes[J] <> '' then Result := Result + #10'[' + Modes[J] + ']'#10;
      for I := 0 to Entries.Count - 1 do
      begin
        SplitBinding(Entries.Names[I], M, K);
        if M = Modes[J] then
          Result := Result + K + ' = ' + Entries.ValueFromIndex[I] + #10;
      end;
    end;
  finally
    Modes.Free;
  end;
end;

{ ---------------- names and files ---------------- }

function ValidKeymapName(const Name: string): Boolean;
var
  I: Integer;
begin
  Result := (Name <> '') and (Length(Name) <= 40);
  for I := 1 to Length(Name) do
    if not (Name[I] in ['a'..'z', '0'..'9', '_', '-']) then Exit(False);
end;

function KeymapDir: string;
begin
  Result := ConfigDir + 'keymaps' + PathDelim;
end;

function KeymapFile(const Name: string): string;
begin
  Result := KeymapDir + Name + '.keys';
end;

{ the file a keymap is saved in, with ~ for the home directory }
function ShownKeymapFile(const Name: string): string;
var
  H: string;
begin
  Result := KeymapFile(Name);
  H := IncludeTrailingPathDelimiter(GetUserDir);
  if (H <> PathDelim) and (Copy(Result, 1, Length(H)) = H) then
    Result := '~' + PathDelim + Copy(Result, Length(H) + 1, MaxInt);
end;

function IsBuiltinKeymap(const Name: string): Boolean;
begin
  Result := AnsiIndexStr(Name, BuiltinNames) >= 0;
end;

function HasUserKeymap(const Name: string): Boolean;
begin
  Result := ValidKeymapName(Name) and FileExists(KeymapFile(Name));
end;

function BuiltinText(const Name: string): string;
begin
  case AnsiIndexStr(Name, ['brief', 'vi', 'vscode', 'vstudio', 'xwin', 'cua']) of
    0: Result := BriefKeymapText;
    1: Result := KeymapVi;
    2: Result := KeymapVSCode;
    3: Result := KeymapVStudio;
    4: Result := KeymapXWin;
    5: Result := '@name CUA base'#10 + KeymapCUA;
  else
    Result := '';
  end;
end;

procedure ListKeymaps(List: TStrings);
var
  SR: TSearchRec;
  N: string;
  L: TStringList;
begin
  List.Clear;
  List.AddStrings(BuiltinNames);
  L := TStringList.Create;
  try
    L.Sorted := True;
    if FindFirst(KeymapDir + '*.keys', faAnyFile, SR) = 0 then
    try
      repeat
        N := ChangeFileExt(SR.Name, '');
        if ValidKeymapName(N) and not IsBuiltinKeymap(N) then L.Add(N);
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
    List.AddStrings(L);
  finally
    L.Free;
  end;
end;

function KeymapSource(const Name: string): string;
begin
  if HasUserKeymap(Name) then Result := ReadFileText(KeymapFile(Name))
  else Result := BuiltinText(Name);
end;

{ ---------------- parsing ---------------- }

procedure ParseInto(Data: TKeymapData; const Text: string; Errors: TStrings;
  Depth: Integer);
var
  Lines: TStringList;
  I, P: Integer;
  S, AMode, Key, Cmd, B, Inc: string;
begin
  Lines := TStringList.Create;
  try
    Lines.Text := Text;
    AMode := '';
    for I := 0 to Lines.Count - 1 do
    begin
      S := Trim(Lines[I]);
      if (S = '') or (S[1] = '#') then Continue;
      if S[1] = '@' then
      begin
        P := Pos(' ', S + ' ');
        Key := LowerCase(Copy(S, 2, P - 2));
        Cmd := Trim(Copy(S, P + 1, MaxInt));
        if Key = 'name' then Data.Title := Cmd
        else if Key = 'start' then Data.StartMode := LowerCase(Cmd)
        else if Key = 'keys' then
        begin
          if Depth = 0 then Data.KeysVersion := StrToIntDef(Cmd, 0);
        end
        else if Key = 'include' then
        begin
          Inc := LowerCase(Cmd);
          if Depth > 8 then
          begin
            if Errors <> nil then Errors.Add(Format('line %d: includes nest too deep', [I + 1]));
          end
          else if KeymapSource(Inc) = '' then
          begin
            if Errors <> nil then Errors.Add(Format('line %d: no keymap "%s"', [I + 1, Cmd]));
          end
          else
            ParseInto(Data, StringReplace(StringReplace(KeymapSource(Inc), '@name', '@-name',
              [rfReplaceAll]), '@start', '@-start', [rfReplaceAll]), Errors, Depth + 1);
        end
        else if (Key <> '-name') and (Key <> '-start') and (Errors <> nil) then
          Errors.Add(Format('line %d: unknown setting "%s"', [I + 1, S]));
        Continue;
      end;
      if (S[1] = '[') and (S[Length(S)] = ']') then
      begin
        AMode := LowerCase(Trim(Copy(S, 2, Length(S) - 2)));
        if (AMode = 'default') or (AMode = 'plain') or (AMode = 'insert') then AMode := '';
        Continue;
      end;
      // the last " = " splits, so a key named "=" works ("= = command")
      P := RPos(' = ', S);
      if P = 0 then
      begin
        if Errors <> nil then Errors.Add(Format('line %d: expected "key = command": %s', [I + 1, S]));
        Continue;
      end;
      Key := Trim(Copy(S, 1, P - 1));
      Cmd := Trim(Copy(S, P + 3, MaxInt));
      if AMode <> '' then Key := AMode + ':' + Key;
      B := MainForm.NormalizeBinding(Key);
      if (B = '') or (Cmd = '') then
      begin
        if Errors <> nil then Errors.Add(Format('line %d: bad key "%s"', [I + 1, Key]));
        Continue;
      end;
      Data.ParsedBinding(B, Cmd, Depth);
    end;
  finally
    Lines.Free;
  end;
end;

function ParseKeymap(const AName, Text: string; Errors: TStrings): TKeymapData;
begin
  Result := TKeymapData.Create;
  Result.Name := AName;
  ParseInto(Result, Text, Errors, 0);
  if Result.Title = '' then Result.Title := AName;
end;

{ a saved copy of the Brief keymap gets the keys the built-in one gained
  after it was saved: each one whose key is free and whose command has no
  key there (so a key the user moved or took stays theirs), and a key whose
  command changed gets the new one where it still has the old one }
procedure AddNewBriefKeys(Data: TKeymapData);
var
  I, J, Saved: Integer;
  B: string;
  Taken: Boolean;
begin
  Saved := Data.Entries.Count;   // the keys the copy had (a command may get two new ones)
  for I := Low(AddedBriefKeys) to High(AddedBriefKeys) do
  begin
    if StrToIntDef(AddedBriefKeys[I][0], 0) <= Data.KeysVersion then Continue;
    B := MainForm.NormalizeBinding(AddedBriefKeys[I][1]);
    if B = '' then Continue;
    J := Data.Entries.IndexOfName(B);
    if J >= 0 then
    begin
      // a key that changed command: only where it still has the old one
      if (AddedBriefKeys[I][3] <> '') and (Data.Entries.ValueFromIndex[J] = AddedBriefKeys[I][3]) then
        Data.Entries.ValueFromIndex[J] := AddedBriefKeys[I][2];
      Continue;
    end;
    Taken := False;
    for J := 0 to Saved - 1 do
      if Data.Entries.ValueFromIndex[J] = AddedBriefKeys[I][2] then Taken := True;
    if not Taken then Data.Entries.Add(B + #9 + AddedBriefKeys[I][2]);
  end;
end;

function ReadKeymap(const Name: string; Errors: TStrings): TKeymapData;
var
  T: string;
begin
  T := KeymapSource(Name);
  if (T = '') and not HasUserKeymap(Name) then
    raise Exception.CreateFmt('No keymap "%s".', [Name]);
  Result := ParseKeymap(Name, T, Errors);
  if (Name = 'brief') and HasUserKeymap(Name) then AddNewBriefKeys(Result);
end;

function KeymapTitle(const Name: string): string;
var
  D: TKeymapData;
begin
  try
    D := ReadKeymap(Name);
    try
      Result := D.Title;
    finally
      D.Free;
    end;
  except
    Result := Name;
  end;
end;

{ ---------------- loading and saving ---------------- }

procedure ApplyKeymap(Data: TKeymapData);
var
  I: Integer;
begin
  MainForm.ClearKeys;
  for I := 0 to Data.Entries.Count - 1 do
    MainForm.Bind(Data.Entries.Names[I], Data.Entries.ValueFromIndex[I]);
  MainForm.KeymapName := Data.Name;
  MainForm.StartMode := Data.StartMode;
  if MainForm.ActiveFrame <> nil then SetMark(mmNone);
  MainForm.SetMode(Data.StartMode);
end;

procedure RememberKeymap(const Name: string);
begin
  try
    WriteFileText(ConfigDir + 'keymap', Name + LineEnding);
  except
    // a read-only config directory only loses the choice
  end;
end;

procedure LoadKeymap(const Name: string; Remember: Boolean);
var
  D: TKeymapData;
begin
  D := ReadKeymap(Name);
  try
    ApplyKeymap(D);
  finally
    D.Free;
  end;
  if Remember then RememberKeymap(Name);
end;

procedure WriteKeymap(Data: TKeymapData);
begin
  if not ValidKeymapName(Data.Name) then
    raise Exception.CreateFmt('Bad keymap name "%s": use a-z, 0-9, _ and -.', [Data.Name]);
  ForceDirectories(KeymapDir);
  WriteFileText(KeymapFile(Data.Name), Data.AsText);
end;

{ the bindings in effect, in the order they were made }
function CurrentKeymap(const Name: string): TKeymapData;
var
  I: Integer;
  K, C: string;
begin
  Result := TKeymapData.Create;
  Result.Name := Name;
  Result.Title := KeymapTitle(MainForm.KeymapName);
  if Name <> MainForm.KeymapName then Result.Title := Name;
  Result.StartMode := MainForm.StartMode;
  for I := 0 to MainForm.BindOrder.Count - 1 do
  begin
    K := MainForm.BindOrder[I];
    if (Result.Entries.IndexOfName(K) < 0) and MainForm.KeyMap.TryGetData(K, C) then
      Result.Entries.Add(K + #9 + C);
  end;
end;

procedure SaveCurrentKeymap(const Name: string);
var
  D: TKeymapData;
begin
  D := CurrentKeymap(Name);
  try
    WriteKeymap(D);
  finally
    D.Free;
  end;
  MainForm.KeymapName := Name;
  RememberKeymap(Name);
end;

procedure CreateKeymap(const Name, Title, Base: string);
var
  D, B: TKeymapData;
begin
  if not ValidKeymapName(Name) then
    raise Exception.CreateFmt('Bad keymap name "%s": use a-z, 0-9, _ and -.', [Name]);
  if IsBuiltinKeymap(Name) or HasUserKeymap(Name) then
    raise Exception.CreateFmt('There is a keymap "%s" already.', [Name]);
  D := TKeymapData.Create;
  try
    D.Name := Name;
    if Trim(Title) <> '' then D.Title := Trim(Title) else D.Title := Name;
    if Base <> '' then
    begin
      B := ReadKeymap(Base);
      try
        D.Entries.Assign(B.Entries);
        D.StartMode := B.StartMode;
      finally
        B.Free;
      end;
    end;
    WriteKeymap(D);
  finally
    D.Free;
  end;
end;

procedure ResetKeymap(const Name: string);
begin
  if HasUserKeymap(Name) then DeleteFile(KeymapFile(Name));
end;

procedure LoadStartupKeymap;
var
  N: string;
begin
  N := '';
  if FileExists(ConfigDir + 'keymap') then
    N := Trim(ReadFileText(ConfigDir + 'keymap'));
  if not ValidKeymapName(N) or (not IsBuiltinKeymap(N) and not HasUserKeymap(N)) then
    N := 'brief';
  try
    LoadKeymap(N, False);
  except
    on E: Exception do
    begin
      LoadKeymap('brief', False);
      Err('Keymap ' + N + ': ' + E.Message);
    end;
  end;
end;

{ ---------------- the editor ---------------- }

type
  { Find Key: press (or type) a key, see what it runs: the keymap's commands
    in every mode, sequences it starts, and the desktop's shortcuts }
  TFindKey = class
  private
    FForm: TForm;
    FData: TKeymapData;
    FEdit: TEdit;
    FCapture: TCheckBox;
    FResults: TListBox;
    FCmds, FModes: array of string;   // per result line: what Show in List selects
    FGoto: TButton;
    procedure KeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure KeyPress(Sender: TObject; var Key: Char);
    procedure TextChange(Sender: TObject);
    procedure ClearClick(Sender: TObject);
    procedure GotoClick(Sender: TObject);
    procedure ResultsDblClick(Sender: TObject);
    function StartsBinding(const Keys: string): Boolean;
    procedure Search;
  public
    { the command and mode chosen with Show in List }
    ChosenCmd, ChosenMode: string;
    constructor Create(Data: TKeymapData; CanGoto: Boolean);
    destructor Destroy; override;
    function Execute: Boolean;   // True: Show in List chosen
  end;

  { a row of the list: a command (in a key mode) and its keys }
  TKeyRow = record
    Mode, Cmd: string;
    Keys: array of string;      // without the mode, in keymap order
    KeyBad, AltBad: Boolean;    // the key / an alternate key conflicts
    ConflictsWith: string;      // the other commands, ", " between
    IsOs: Boolean;              // a desktop shortcut (Mode: where from)
  end;

  TKeymapEditor = class
  private
    FForm: TForm;
    FNameCombo: TComboBox;
    FActiveLbl, FDescLbl, FStatusLbl, FConflictLbl: TLabel;
    FBindBtn: TButton;
    FFilter: TEdit;
    FList: TStringGrid;
    FRows: array of TKeyRow;
    FRowOf: array of Integer;   // per grid row (after the title): index in FRows
    FFilling: Boolean;
    FModeCombo: TComboBox;
    FKeyEdit, FAltEdit: TEdit;
    FCapture, FShowOs, FShowUnbound: TCheckBox;
    FCmdCombo: TComboBox;
    FData: TKeymapData;
    FDirty: Boolean;
    FLoading: Boolean;
    function Px(N: Integer): Integer;
    function Row(Parent: TWinControl): TPanel;
    function Lbl(Parent: TWinControl; const S: string; W: Integer = 0): TLabel;
    function Btn(Parent: TWinControl; const S: string; H: TNotifyEvent): TButton;
    procedure FillNames;
    procedure FillList;
    procedure OpenKeymap(const Name: string);
    function ConfirmDiscard: Boolean;
    function BindingOf(E: TEdit): string;
    function CommandKeys(const AMode, Cmd: string): TStringArray;
    procedure SetDirty(B: Boolean);
    function RowAt(GridRow: Integer): Integer;
    procedure SelectCommand(const Cmd, M: string);
    procedure ListPrepareCanvas(Sender: TObject; aCol, aRow: Integer;
      aState: TGridDrawState);
    procedure NameChange(Sender: TObject);
    procedure FilterChange(Sender: TObject);
    procedure FindKeyClick(Sender: TObject);
    procedure ListSelect(Sender: TObject; aCol, aRow: Integer);
    procedure KeyEditDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure KeyEditPress(Sender: TObject; var Key: Char);
    procedure CmdChange(Sender: TObject);
    procedure BindFieldsChange(Sender: TObject);
    procedure UpdateBindButton;
    procedure ClearClick(Sender: TObject);
    procedure SetClick(Sender: TObject);
    procedure RemoveClick(Sender: TObject);
    procedure UseClick(Sender: TObject);
    procedure NewClick(Sender: TObject);
    procedure SaveClick(Sender: TObject);
    procedure SaveAsClick(Sender: TObject);
    procedure ResetClick(Sender: TObject);
    procedure CloseClick(Sender: TObject);
    procedure FormCloseQuery(Sender: TObject; var CanClose: Boolean);
    function DoSave(const Name: string): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Execute;
  end;

{ ---- Find Key ---- }

function FKPx(N: Integer): Integer;
begin
  Result := MulDiv(N, Screen.PixelsPerInch, 96);
end;

constructor TFindKey.Create(Data: TKeymapData; CanGoto: Boolean);
var
  Top, Bottom: TPanel;
  L: TLabel;
  B: TButton;
begin
  FData := Data;
  FForm := TForm.CreateNew(nil);
  FForm.Caption := 'Find Key';
  FForm.Position := poMainFormCenter;
  FForm.Width := FKPx(640);
  FForm.Height := FKPx(330);
  FForm.BorderIcons := [biSystemMenu];

  Top := TPanel.Create(FForm);
  Top.BevelOuter := bvNone;
  Top.AutoSize := True;
  Top.Align := alTop;
  Top.BorderSpacing.Around := FKPx(6);
  Top.ChildSizing.Layout := cclLeftToRightThenTopToBottom;
  Top.ChildSizing.ControlsPerLine := 100;
  Top.ChildSizing.HorizontalSpacing := FKPx(6);
  Top.Parent := FForm;
  L := TLabel.Create(FForm);
  L.Caption := '&Key:';
  L.Layout := tlCenter;
  L.Parent := Top;
  FEdit := TEdit.Create(FForm);
  FEdit.Constraints.MinWidth := FKPx(220);
  FEdit.TextHint := 'press the keys';
  FEdit.Parent := Top;
  FEdit.OnKeyDown := @KeyDown;
  FEdit.OnKeyPress := @KeyPress;
  FEdit.OnChange := @TextChange;
  L.FocusControl := FEdit;
  B := TButton.Create(FForm);
  B.Caption := 'C&lear';
  B.AutoSize := True;
  B.OnClick := @ClearClick;
  B.Parent := Top;
  FCapture := TCheckBox.Create(FForm);
  FCapture.Caption := 'Ca&pture keys';
  FCapture.Checked := True;
  FCapture.Hint := 'Untick to type a key name instead, such as Ctrl+Shift+K or ' + SuperName + '+L';
  FCapture.ShowHint := True;
  FCapture.Parent := Top;
  L := TLabel.Create(FForm);
  L.Caption := '  in ' + FData.Title;
  L.Layout := tlCenter;
  L.Parent := Top;

  Bottom := TPanel.Create(FForm);
  Bottom.BevelOuter := bvNone;
  Bottom.AutoSize := True;
  Bottom.Align := alBottom;
  Bottom.BorderSpacing.Around := FKPx(6);
  Bottom.ChildSizing.Layout := cclLeftToRightThenTopToBottom;
  Bottom.ChildSizing.ControlsPerLine := 100;
  Bottom.ChildSizing.HorizontalSpacing := FKPx(6);
  Bottom.Parent := FForm;
  if CanGoto then
  begin
    FGoto := TButton.Create(FForm);
    FGoto.Caption := '&Show in List';
    FGoto.AutoSize := True;
    FGoto.Enabled := False;
    FGoto.OnClick := @GotoClick;
    FGoto.Parent := Bottom;
  end;
  B := TButton.Create(FForm);
  B.Caption := 'Close';
  B.AutoSize := True;
  B.Constraints.MinWidth := FKPx(84);
  B.ModalResult := mrCancel;
  B.Cancel := True;
  B.Parent := Bottom;

  FResults := TListBox.Create(FForm);
  FResults.Align := alClient;
  FResults.BorderSpacing.Around := FKPx(6);
  FResults.Parent := FForm;
  FResults.OnDblClick := @ResultsDblClick;
  FForm.ActiveControl := FEdit;
  Search;
end;

destructor TFindKey.Destroy;
begin
  FForm.Free;
  inherited Destroy;
end;

function TFindKey.Execute: Boolean;
begin
  Result := FForm.ShowModal = mrOK;
end;

{ the keys typed so far begin a longer binding: the next key extends them }
function TFindKey.StartsBinding(const Keys: string): Boolean;
var
  I: Integer;
  M, K: string;
begin
  Result := False;
  for I := 0 to FData.Entries.Count - 1 do
  begin
    SplitBinding(FData.Entries.Names[I], M, K);
    if AnsiStartsStr(Keys + ' ', K) then Exit(True);
  end;
end;

procedure TFindKey.KeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
var
  N: string;
begin
  if not FCapture.Checked or IsModifierKey(Key) then Exit;
  N := KeyToName(Key, Shift);
  if (ssSuper in Shift) or (ssMeta in Shift) then N := NormalizeOsKey(SuperName + '+' + N);
  // a key after the start of a sequence goes on; anything else starts again
  if (FEdit.Text <> '') and StartsBinding(FEdit.Text) then
    FEdit.Text := FEdit.Text + ' ' + N
  else
    FEdit.Text := N;
  FEdit.SelStart := Length(FEdit.Text);
  Key := 0;
end;

procedure TFindKey.KeyPress(Sender: TObject; var Key: Char);
begin
  if FCapture.Checked then Key := #0;
end;

procedure TFindKey.TextChange(Sender: TObject);
begin
  Search;
end;

procedure TFindKey.ClearClick(Sender: TObject);
begin
  FEdit.Text := '';
  FEdit.SetFocus;
end;

procedure TFindKey.Search;
var
  Keys, Part, M, K, C, Where, Typed: string;
  I: Integer;
  O: TOsShortcut;
  Found: Boolean;

  procedure Line(const S, ACmd, AMode: string);
  begin
    FResults.Items.Add(S);
    SetLength(FCmds, Length(FCmds) + 1);
    SetLength(FModes, Length(FModes) + 1);
    FCmds[High(FCmds)] := ACmd;
    FModes[High(FModes)] := AMode;
  end;

begin
  FResults.Items.BeginUpdate;
  try
    FResults.Items.Clear;
    FCmds := nil;
    FModes := nil;
    // each key of the sequence in OTB's form
    Keys := '';
    for Part in Trim(FEdit.Text).Split([' '], TStringSplitOptions.ExcludeEmpty) do
    begin
      K := NormalizeOsKey(Part);
      if K = '' then K := Part;
      if Keys <> '' then Keys := Keys + ' ';
      Keys := Keys + K;
    end;
    if Keys = '' then
    begin
      Line('Press a key (or a sequence such as Ctrl+K Ctrl+C) to see what it runs.', '', '');
      Exit;
    end;
    Found := False;
    for I := 0 to FData.Entries.Count - 1 do
    begin
      SplitBinding(FData.Entries.Names[I], M, K);
      C := FData.Entries.ValueFromIndex[I];
      if M <> '' then Where := ' (' + M + ' mode)' else Where := '';
      if SameText(K, Keys) then
      begin
        Line(Format('%s%s runs %s  —  %s', [K, Where, C, CommandHelp(C)]), C, M);
        Found := True;
      end
      else if AnsiStartsText(Keys + ' ', K) then
      begin
        Line(Format('%s%s runs %s  (a sequence starting with %s)  —  %s',
          [K, Where, C, Keys, CommandHelp(C)]), C, M);
        Found := True;
      end;
    end;
    for Part in Keys.Split([' ']) do
      for O in OsShortcutsOn(Part) do
      begin
        Line(Format('%s is the desktop''s (%s): %s  —  OTB never sees it',
          [O.Key, O.Source, O.Action]), '', '');
        Found := True;
      end;
    if not Found then
    begin
      Typed := Keys;
      Line(Typed + ' is not bound in ' + FData.Title + ', and the desktop does not take it.', '', '');
    end;
  finally
    FResults.Items.EndUpdate;
  end;
  if FResults.Items.Count > 0 then FResults.ItemIndex := 0;
  if FGoto <> nil then FGoto.Enabled := (Length(FCmds) > 0) and (FCmds[0] <> '');
end;

procedure TFindKey.GotoClick(Sender: TObject);
var
  I: Integer;
begin
  I := FResults.ItemIndex;
  if (I < 0) or (I > High(FCmds)) then I := 0;
  // the first line that names a command
  while (I <= High(FCmds)) and (FCmds[I] = '') do Inc(I);
  if I > High(FCmds) then Exit;
  ChosenCmd := FCmds[I];
  ChosenMode := FModes[I];
  FForm.ModalResult := mrOK;
end;

procedure TFindKey.ResultsDblClick(Sender: TObject);
begin
  if FGoto <> nil then GotoClick(nil);
end;

function TKeymapEditor.Px(N: Integer): Integer;
begin
  Result := MulDiv(N, Screen.PixelsPerInch, 96);
end;

function TKeymapEditor.Row(Parent: TWinControl): TPanel;
begin
  Result := TPanel.Create(FForm);
  Result.BevelOuter := bvNone;
  Result.Caption := '';
  Result.AutoSize := True;
  Result.ChildSizing.Layout := cclLeftToRightThenTopToBottom;
  Result.ChildSizing.ControlsPerLine := 100;
  Result.ChildSizing.HorizontalSpacing := Px(6);
  Result.BorderSpacing.Around := Px(4);
  Result.Parent := Parent;   // the parent stacks its rows in creation order
end;

{ a panel whose rows stack top to bottom in the order they are created }
function Stack(AForm: TForm; AAlign: TAlign; Spacing: Integer): TPanel;
begin
  Result := TPanel.Create(AForm);
  Result.BevelOuter := bvNone;
  Result.Caption := '';
  Result.AutoSize := True;
  Result.ChildSizing.Layout := cclLeftToRightThenTopToBottom;
  Result.ChildSizing.ControlsPerLine := 1;
  Result.BorderSpacing.Around := Spacing;
  Result.Parent := AForm;
  Result.Align := AAlign;
end;

function TKeymapEditor.Lbl(Parent: TWinControl; const S: string; W: Integer): TLabel;
begin
  Result := TLabel.Create(FForm);
  Result.Caption := S;
  Result.Layout := tlCenter;
  if W > 0 then Result.Constraints.MinWidth := Px(W);
  Result.Parent := Parent;
end;

function TKeymapEditor.Btn(Parent: TWinControl; const S: string; H: TNotifyEvent): TButton;
begin
  Result := TButton.Create(FForm);
  Result.Caption := S;
  Result.AutoSize := True;
  Result.Constraints.MinWidth := Px(84);
  Result.OnClick := H;
  Result.Parent := Parent;
end;

constructor TKeymapEditor.Create;
var
  Top, Bottom, R: TPanel;
  L: TStringList;
  C: TGridColumn;
begin
  FForm := TForm.CreateNew(nil);
  FForm.Caption := 'Keyboard';
  FForm.Position := poMainFormCenter;
  FForm.Width := Px(980);
  FForm.Height := Px(540);
  FForm.OnCloseQuery := @FormCloseQuery;
  FForm.KeyPreview := False;

  Top := Stack(FForm, alTop, Px(4));

  R := Row(Top);
  Lbl(R, '&Keymap:', 80);
  FNameCombo := TComboBox.Create(FForm);
  FNameCombo.Style := csDropDownList;
  FNameCombo.Constraints.MinWidth := Px(240);
  FNameCombo.Parent := R;
  FNameCombo.OnChange := @NameChange;
  Btn(R, '&Use this keymap', @UseClick);
  Btn(R, '&New...', @NewClick);
  FActiveLbl := Lbl(R, '');

  R := Row(Top);
  Lbl(R, 'F&ilter:', 80);
  FFilter := TEdit.Create(FForm);
  FFilter.Constraints.MinWidth := Px(240);
  FFilter.TextHint := 'key, command or what it does';
  FFilter.Parent := R;
  FFilter.OnChange := @FilterChange;
  Btn(R, 'Fin&d Key...', @FindKeyClick);
  FShowOs := TCheckBox.Create(FForm);
  FShowOs.Caption := 'Desktop shortcu&ts';
  FShowOs.Checked := True;
  FShowOs.Hint := 'Also list the keys the desktop takes for itself (' + SuperName + ' key combinations and the like)';
  FShowOs.ShowHint := True;
  FShowOs.Parent := R;
  FShowOs.OnChange := @FilterChange;
  FShowUnbound := TCheckBox.Create(FForm);
  FShowUnbound.Caption := 'Commands &without a key';
  FShowUnbound.Checked := True;
  FShowUnbound.Hint := 'Also list every command that has no key in this keymap, to find it and give it one';
  FShowUnbound.ShowHint := True;
  FShowUnbound.Parent := R;
  FShowUnbound.OnChange := @FilterChange;
  FStatusLbl := Lbl(R, '');
  FConflictLbl := Lbl(R, '');
  FConflictLbl.Font.Color := TColor($0000C0);
  FConflictLbl.Font.Style := [fsBold];

  Bottom := Stack(FForm, alBottom, Px(4));

  R := Row(Bottom);
  Lbl(R, 'K&ey:', 80);
  FKeyEdit := TEdit.Create(FForm);
  FKeyEdit.Constraints.MinWidth := Px(150);
  FKeyEdit.TextHint := 'press the keys';
  FKeyEdit.Parent := R;
  FKeyEdit.OnKeyDown := @KeyEditDown;
  FKeyEdit.OnKeyPress := @KeyEditPress;
  FKeyEdit.OnChange := @BindFieldsChange;
  Lbl(R, 'Alter&nate:');
  FAltEdit := TEdit.Create(FForm);
  FAltEdit.Constraints.MinWidth := Px(150);
  FAltEdit.TextHint := 'a second key (optional)';
  FAltEdit.Parent := R;
  FAltEdit.OnKeyDown := @KeyEditDown;
  FAltEdit.OnKeyPress := @KeyEditPress;
  FAltEdit.OnChange := @BindFieldsChange;
  Btn(R, 'C&lear', @ClearClick).Constraints.MinWidth := Px(60);
  FCapture := TCheckBox.Create(FForm);
  FCapture.Caption := 'Ca&pture keys';
  FCapture.Checked := True;
  FCapture.Parent := R;
  Lbl(R, '  M&ode:');
  FModeCombo := TComboBox.Create(FForm);
  FModeCombo.Constraints.MinWidth := Px(110);
  FModeCombo.Parent := R;
  FModeCombo.OnChange := @BindFieldsChange;

  R := Row(Bottom);
  Lbl(R, 'Co&mmand:', 80);
  FCmdCombo := TComboBox.Create(FForm);
  FCmdCombo.Constraints.MinWidth := Px(240);
  FCmdCombo.AutoComplete := True;
  FCmdCombo.Sorted := True;
  FCmdCombo.DropDownCount := 20;
  L := TStringList.Create;
  try
    MainForm.ListAllCommands(L);
    L.Delete(L.IndexOf('chord_prefix'));
    FCmdCombo.Items.Assign(L);
  finally
    L.Free;
  end;
  FCmdCombo.Parent := R;
  FCmdCombo.OnChange := @CmdChange;
  FDescLbl := Lbl(R, '');

  R := Row(Bottom);
  FBindBtn := Btn(R, '&Bind', @SetClick);
  FBindBtn.Hint := 'Enabled once the keys typed above would change this command''s keys';
  FBindBtn.ShowHint := True;
  FBindBtn.Enabled := False;
  Btn(R, '&Remove', @RemoveClick);
  Lbl(R, '    ');
  Btn(R, '&Save', @SaveClick);
  Btn(R, 'Save &As...', @SaveAsClick);
  Btn(R, 'Rese&t', @ResetClick);
  Btn(R, 'Close', @CloseClick).Cancel := True;

  // a grid, not a TListView: GTK2's list view ignores custom-draw colours
  FList := TStringGrid.Create(FForm);
  FList.Parent := FForm;
  FList.Align := alClient;
  FList.BorderSpacing.Around := Px(6);
  FList.FixedCols := 0;
  FList.FixedRows := 1;
  FList.RowCount := 1;
  FList.Options := [goFixedVertLine, goFixedHorzLine, goVertLine, goRowSelect,
    goColSizing, goThumbTracking, goSmoothScroll];
  FList.FocusRectVisible := False;
  FList.DefaultRowHeight := FList.Canvas.TextHeight('Ag') + Px(8);
  FList.MouseWheelOption := mwGrid;
  C := FList.Columns.Add; C.Title.Caption := 'Key';            C.Width := Px(130);
  C := FList.Columns.Add; C.Title.Caption := 'Alternate';      C.Width := Px(130);
  C := FList.Columns.Add; C.Title.Caption := 'Mode';           C.Width := Px(60);
  C := FList.Columns.Add; C.Title.Caption := 'Command';        C.Width := Px(160);
  C := FList.Columns.Add; C.Title.Caption := 'Conflicts With'; C.Width := Px(150);
  C := FList.Columns.Add; C.Title.Caption := 'Description';    C.Width := Px(300);
  FList.OnSelection := @ListSelect;
  FList.OnPrepareCanvas := @ListPrepareCanvas;
end;

destructor TKeymapEditor.Destroy;
begin
  FData.Free;
  FForm.Free;
  inherited Destroy;
end;

procedure TKeymapEditor.SetDirty(B: Boolean);
begin
  FDirty := B;
  FStatusLbl.Hint := 'Saved in ' + ShownKeymapFile(FData.Name) +
    ', for you in every directory';
  FStatusLbl.ShowHint := True;
  if FDirty then FStatusLbl.Caption := '  (unsaved changes)'
  else if HasUserKeymap(FData.Name) and IsBuiltinKeymap(FData.Name) then
    FStatusLbl.Caption := '  (your copy of the built-in)'
  else if IsBuiltinKeymap(FData.Name) then FStatusLbl.Caption := '  (built-in)'
  else FStatusLbl.Caption := '  (yours)';
end;

procedure TKeymapEditor.FillNames;
var
  L: TStringList;
  I, Sel: Integer;
begin
  L := TStringList.Create;
  try
    ListKeymaps(L);
    FLoading := True;
    FNameCombo.Items.BeginUpdate;
    try
      FNameCombo.Items.Clear;
      Sel := 0;
      for I := 0 to L.Count - 1 do
      begin
        FNameCombo.Items.Add(KeymapTitle(L[I]) + '  [' + L[I] + ']');
        if (FData <> nil) and (L[I] = FData.Name) then Sel := I;
      end;
      FNameCombo.ItemIndex := Sel;
    finally
      FNameCombo.Items.EndUpdate;
      FLoading := False;
    end;
  finally
    L.Free;
  end;
  FActiveLbl.Caption := '  In use: ' + KeymapTitle(MainForm.KeymapName);
end;

function ComboName(const S: string): string;
var
  P: Integer;
begin
  P := RPos('[', S);
  Result := Copy(S, P + 1, Length(S) - P - 1);
end;

function JoinList(L: TStrings): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to L.Count - 1 do
  begin
    if Result <> '' then Result := Result + ', ';
    Result := Result + L[I];
  end;
end;

procedure TKeymapEditor.FillList;
var
  I, J, N, Bad, NKeymap: Integer;
  M, K, C, F, B, Other, Alt, Part, Hay: string;
  Modes, Index, With_, All: TStringList;
  Words: TStringArray;
  Hit: Boolean;
  Os: TOsShortcutArray;
  O: TOsShortcut;
begin
  Os := OsShortcuts;
  F := LowerCase(Trim(FFilter.Text));
  Words := F.Split([' '], TStringSplitOptions.ExcludeEmpty);
  Modes := TStringList.Create;
  Index := TStringList.Create;
  With_ := TStringList.Create;
  FList.BeginUpdate;
  FFilling := True;
  try
    Modes.Add('');
    FRows := nil;
    // a row per command and mode, its keys in keymap order
    for I := 0 to FData.Entries.Count - 1 do
    begin
      SplitBinding(FData.Entries.Names[I], M, K);
      C := FData.Entries.ValueFromIndex[I];
      if Modes.IndexOf(M) < 0 then Modes.Add(M);
      J := Index.IndexOf(M + #0 + C);
      if J < 0 then
      begin
        N := Length(FRows);
        SetLength(FRows, N + 1);
        FRows[N] := Default(TKeyRow);
        FRows[N].Mode := M;
        FRows[N].Cmd := C;
        Index.AddObject(M + #0 + C, TObject(PtrInt(N)));
      end
      else
        N := PtrInt(Index.Objects[J]);
      // the same key twice for one command adds nothing
      Hit := False;
      for J := 0 to High(FRows[N].Keys) do
        if FRows[N].Keys[J] = K then Hit := True;
      if Hit then Continue;
      SetLength(FRows[N].Keys, Length(FRows[N].Keys) + 1);
      FRows[N].Keys[High(FRows[N].Keys)] := K;
    end;
    // conflicts: a key with another command too, or a key that is the start
    // of a longer key sequence (the sequence wins: the key never runs)
    Bad := 0;
    for N := 0 to High(FRows) do
    begin
      With_.Clear;
      for J := 0 to High(FRows[N].Keys) do
      begin
        if FRows[N].Mode <> '' then B := FRows[N].Mode + ':' + FRows[N].Keys[J]
        else B := FRows[N].Keys[J];
        Hit := False;
        for I := 0 to FData.Entries.Count - 1 do
        begin
          Other := FData.Entries.ValueFromIndex[I];
          if Other = FRows[N].Cmd then Continue;
          K := FData.Entries.Names[I];
          if (K = B) or AnsiStartsStr(B + ' ', K) or AnsiStartsStr(K + ' ', B) then
          begin
            Hit := True;
            if With_.IndexOf(Other) < 0 then With_.Add(Other);
          end;
        end;
        // a key the desktop takes (any key of a sequence) never gets here
        for Part in FRows[N].Keys[J].Split([' ']) do
          for O in OsShortcutsOn(Part) do
          begin
            Hit := True;
            Other := '[' + O.Source + '] ' + O.Action;
            if With_.IndexOf(Other) < 0 then With_.Add(Other);
          end;
        if Hit then
          if J = 0 then FRows[N].KeyBad := True else FRows[N].AltBad := True;
      end;
      FRows[N].ConflictsWith := JoinList(With_);
      if With_.Count > 0 then Inc(Bad);
    end;
    // every other command, without a key (to find it and give it one)
    if FShowUnbound.Checked then
    begin
      All := TStringList.Create;
      try
        MainForm.ListAllCommands(All);
        for I := 0 to All.Count - 1 do
          if Index.IndexOf(#0 + All[I]) < 0 then
          begin
            N := Length(FRows);
            SetLength(FRows, N + 1);
            FRows[N] := Default(TKeyRow);
            FRows[N].Cmd := All[I];
          end;
      finally
        All.Free;
      end;
    end;
    // the desktop's shortcuts, with the keymap's commands they take keys from
    NKeymap := Length(FRows);
    if FShowOs.Checked then
      for O in Os do
      begin
        N := Length(FRows);
        SetLength(FRows, N + 1);
        FRows[N] := Default(TKeyRow);
        FRows[N].IsOs := True;
        FRows[N].Mode := O.Source;
        FRows[N].Cmd := O.Action;
        SetLength(FRows[N].Keys, 1);
        FRows[N].Keys[0] := O.Key;
        With_.Clear;
        for I := 0 to NKeymap - 1 do
          for J := 0 to High(FRows[I].Keys) do
            for Part in FRows[I].Keys[J].Split([' ']) do
              if SameText(Part, O.Key) and (With_.IndexOf(FRows[I].Cmd) < 0) then
                With_.Add(FRows[I].Cmd);
        FRows[N].KeyBad := With_.Count > 0;
        FRows[N].ConflictsWith := JoinList(With_);
      end;
    FList.RowCount := 1;
    FRowOf := nil;
    for N := 0 to High(FRows) do
    begin
      Alt := '';
      for J := 1 to High(FRows[N].Keys) do
      begin
        if Alt <> '' then Alt := Alt + ', ';
        Alt := Alt + FRows[N].Keys[J];
      end;
      if F <> '' then
      begin
        // every word typed, in any case, somewhere in the keys, the command,
        // its description or its conflicts
        K := '';
        for J := 0 to High(FRows[N].Keys) do K := K + ' ' + FRows[N].Keys[J];
        Hay := LowerCase(K + ' ' + FRows[N].Mode + ' ' + FRows[N].Cmd + ' ' +
          FRows[N].ConflictsWith);
        if not FRows[N].IsOs then Hay := Hay + ' ' + LowerCase(CommandHelp(FRows[N].Cmd));
        Hit := True;
        for Part in Words do
          if Pos(Part, Hay) = 0 then
          begin
            Hit := False;
            Break;
          end;
        if not Hit then Continue;
      end;
      J := FList.RowCount;
      FList.RowCount := J + 1;
      SetLength(FRowOf, J);
      FRowOf[J - 1] := N;
      if Length(FRows[N].Keys) > 0 then FList.Cells[0, J] := FRows[N].Keys[0];
      FList.Cells[1, J] := Alt;
      FList.Cells[2, J] := FRows[N].Mode;
      FList.Cells[3, J] := FRows[N].Cmd;
      FList.Cells[4, J] := FRows[N].ConflictsWith;
      if FRows[N].IsOs then
        FList.Cells[5, J] := 'Taken by the desktop before OTB sees the key'
      else
        FList.Cells[5, J] := CommandHelp(FRows[N].Cmd);
    end;
    if Bad = 1 then FConflictLbl.Caption := '  1 command has a key conflict'
    else if Bad > 1 then FConflictLbl.Caption := Format('  %d commands have key conflicts', [Bad])
    else FConflictLbl.Caption := '';
    if (FData.StartMode <> '') and (Modes.IndexOf(FData.StartMode) < 0) then
      Modes.Add(FData.StartMode);
    FModeCombo.Items.Assign(Modes);
  finally
    FFilling := False;
    FList.EndUpdate;
    UpdateBindButton;
    Modes.Free;
    Index.Free;
    With_.Free;
  end;
end;

const
  RowOsColor = TColor($ECECEC);      // light grey: a desktop shortcut
  RowOkColor = TColor($D8F2D8);      // light green
  RowNoKeyColor = TColor($F8F8F8);   // near white: a command without a key
  RowBadColor = TColor($D8D8FF);     // light red
  KeyBadColor = TColor($1010F0);     // bright red: the key that conflicts

function TKeymapEditor.RowAt(GridRow: Integer): Integer;
begin
  if (GridRow >= 1) and (GridRow - 1 <= High(FRowOf)) then Result := FRowOf[GridRow - 1]
  else Result := -1;
end;

{ green rows without a conflict, light red ones with, the clashing key
  itself bright red (selected or not); dark text so a dark theme reads too }
procedure TKeymapEditor.ListPrepareCanvas(Sender: TObject; aCol, aRow: Integer;
  aState: TGridDrawState);
var
  N: Integer;
  C: TCanvas;
begin
  N := RowAt(aRow);
  if N < 0 then Exit;
  C := FList.Canvas;
  if (aCol = 0) and FRows[N].KeyBad or (aCol = 1) and FRows[N].AltBad then
  begin
    C.Brush.Color := KeyBadColor;
    C.Font.Color := clWhite;
    C.Font.Style := [fsBold];
  end
  else if gdSelected in aState then
    Exit   // the selection colours
  else
  begin
    if FRows[N].ConflictsWith <> '' then C.Brush.Color := RowBadColor
    else if FRows[N].IsOs then C.Brush.Color := RowOsColor
    else if Length(FRows[N].Keys) = 0 then C.Brush.Color := RowNoKeyColor
    else C.Brush.Color := RowOkColor;
    if (FRows[N].IsOs or (Length(FRows[N].Keys) = 0)) and (FRows[N].ConflictsWith = '') then
      C.Font.Color := TColor($505050)
    else C.Font.Color := clBlack;
  end;
end;

procedure TKeymapEditor.SelectCommand(const Cmd, M: string);
var
  I, N: Integer;
begin
  for I := 1 to FList.RowCount - 1 do
  begin
    N := RowAt(I);
    if (N >= 0) and (FRows[N].Cmd = Cmd) and (FRows[N].Mode = M) then
    begin
      FList.Row := I;
      Exit;
    end;
  end;
end;

procedure TKeymapEditor.OpenKeymap(const Name: string);
var
  Errors: TStringList;
begin
  Errors := TStringList.Create;
  try
    FreeAndNil(FData);
    FData := ReadKeymap(Name, Errors);
    if Errors.Count > 0 then
      MessageDlg('Keymap ' + Name, 'Some lines were skipped:'#10 + Errors.Text,
        mtWarning, [mbOK], 0);
  finally
    Errors.Free;
  end;
  FillList;
  SetDirty(False);
end;

function TKeymapEditor.ConfirmDiscard: Boolean;
begin
  if not FDirty then Exit(True);
  case QuestionDlg('Unsaved Key Bindings',
         Format('You changed key bindings in the "%s" keymap. Save them?'#10#10 +
           'Saved key bindings take effect at once, for you in every directory ' +
           '(they are kept in %s).'#10 +
           'Discarded ones are lost: the keymap stays as it was saved.',
           [FData.Title, ShownKeymapFile(FData.Name)]),
         mtConfirmation, [mrYes, '&Save Key Bindings', mrNo, '&Discard Changes',
           mrCancel, 'Cancel'], 0) of
    mrYes: Result := DoSave(FData.Name);
    mrNo: Result := True;
  else
    Result := False;
  end;
end;

procedure TKeymapEditor.NameChange(Sender: TObject);
var
  N: string;
begin
  if FLoading then Exit;
  N := ComboName(FNameCombo.Text);
  if N = FData.Name then Exit;
  if not ConfirmDiscard then
  begin
    FillNames;
    Exit;
  end;
  OpenKeymap(N);
end;

procedure TKeymapEditor.FilterChange(Sender: TObject);
begin
  FillList;
end;

procedure TKeymapEditor.FindKeyClick(Sender: TObject);
var
  F: TFindKey;
begin
  F := TFindKey.Create(FData, True);
  try
    if not F.Execute then Exit;
    // the row may be filtered out
    if FFilter.Text <> '' then FFilter.Text := '';
    SelectCommand(F.ChosenCmd, F.ChosenMode);
    ListSelect(FList, 0, FList.Row);
    FList.SetFocus;
  finally
    F.Free;
  end;
end;

procedure TKeymapEditor.ListSelect(Sender: TObject; aCol, aRow: Integer);
var
  N: Integer;
begin
  if FFilling then Exit;
  N := RowAt(aRow);
  if (N < 0) or FRows[N].IsOs then Exit;   // a desktop shortcut is not edited here
  FKeyEdit.Text := '';
  FAltEdit.Text := '';
  if Length(FRows[N].Keys) > 0 then FKeyEdit.Text := FRows[N].Keys[0];
  if Length(FRows[N].Keys) > 1 then FAltEdit.Text := FRows[N].Keys[1];
  FModeCombo.Text := FRows[N].Mode;
  FCmdCombo.Text := FRows[N].Cmd;
  CmdChange(nil);
end;

procedure TKeymapEditor.KeyEditDown(Sender: TObject; var Key: Word; Shift: TShiftState);
var
  E: TEdit;
  N: string;
  Parts: Integer;
begin
  if not FCapture.Checked or IsModifierKey(Key) then Exit;
  E := Sender as TEdit;
  N := KeyToName(Key, Shift);
  Parts := WordCount(E.Text, [' ']);
  // a third key starts again: bindings are one or two keys in practice
  if (E.Text = '') or (Parts >= 2) then E.Text := N
  else E.Text := E.Text + ' ' + N;
  E.SelStart := Length(E.Text);
  Key := 0;
end;

procedure TKeymapEditor.KeyEditPress(Sender: TObject; var Key: Char);
begin
  if FCapture.Checked then Key := #0;
end;

procedure TKeymapEditor.CmdChange(Sender: TObject);
begin
  FDescLbl.Caption := CommandHelp(Trim(FCmdCombo.Text));
  UpdateBindButton;
end;

procedure TKeymapEditor.BindFieldsChange(Sender: TObject);
begin
  UpdateBindButton;
end;

{ Bind is enabled only when it would change something: a key and a command,
  and keys other than the command's key and alternate now }
procedure TKeymapEditor.UpdateBindButton;
var
  Cmd, M, K, A: string;
  Old: TStringArray;
  OldK, OldA: string;
begin
  if FBindBtn = nil then Exit;
  Cmd := Trim(FCmdCombo.Text);
  try
    K := BindingOf(FKeyEdit);
    A := BindingOf(FAltEdit);
  except
    // a key name still being typed
    FBindBtn.Enabled := False;
    Exit;
  end;
  if K = '' then
  begin
    K := A;
    A := '';
  end;
  if A = K then A := '';
  if (K = '') or (Cmd = '') then
  begin
    FBindBtn.Enabled := False;
    Exit;
  end;
  M := LowerCase(Trim(FModeCombo.Text));
  Old := CommandKeys(M, Cmd);
  OldK := '';
  OldA := '';
  if Length(Old) > 0 then OldK := Old[0];
  if Length(Old) > 1 then OldA := Old[1];
  FBindBtn.Enabled := (K <> OldK) or (A <> OldA);
end;

procedure TKeymapEditor.ClearClick(Sender: TObject);
begin
  FKeyEdit.Text := '';
  FAltEdit.Text := '';
  FKeyEdit.SetFocus;
end;

{ the binding typed in E, with the mode chosen ('' when E is empty) }
function TKeymapEditor.BindingOf(E: TEdit): string;
var
  M: string;
begin
  if Trim(E.Text) = '' then Exit('');
  M := LowerCase(Trim(FModeCombo.Text));
  if M <> '' then M := M + ':';
  Result := MainForm.NormalizeBinding(M + Trim(E.Text));
end;

{ Cmd's bindings in mode AMode, in keymap order, each once }
function TKeymapEditor.CommandKeys(const AMode, Cmd: string): TStringArray;
var
  I: Integer;
  M, K: string;
begin
  Result := nil;
  for I := 0 to FData.Entries.Count - 1 do
    if FData.Entries.ValueFromIndex[I] = Cmd then
    begin
      SplitBinding(FData.Entries.Names[I], M, K);
      if (M = AMode) and (AnsiIndexStr(FData.Entries.Names[I], Result) < 0) then
      begin
        SetLength(Result, Length(Result) + 1);
        Result[High(Result)] := FData.Entries.Names[I];
      end;
    end;
end;

{ Bind: the command's key and alternate become the two typed (its third
  and later keys stay). A key another command has is moved here, or kept by
  both (a conflict), as chosen. }
procedure TKeymapEditor.SetClick(Sender: TObject);
var
  New, Old, Others: TStringArray;
  Cmd, M, K, Who: string;
  I, J, At: Integer;
begin
  Cmd := Trim(FCmdCombo.Text);
  New := nil;
  for K in [BindingOf(FKeyEdit), BindingOf(FAltEdit)] do
    if (K <> '') and (AnsiIndexStr(K, New) < 0) then
    begin
      SetLength(New, Length(New) + 1);
      New[High(New)] := K;
    end;
  if Length(New) = 0 then
  begin
    MessageDlg('Keyboard', 'Press a key (or type a key name such as Ctrl+Shift+K).',
      mtInformation, [mbOK], 0);
    Exit;
  end;
  if Cmd = '' then
  begin
    MessageDlg('Keyboard', 'Choose a command.', mtInformation, [mbOK], 0);
    Exit;
  end;
  if not MainForm.CommandExists(Cmd) and
     (MessageDlg('Keyboard', Format('There is no command "%s" (yet). Bind it anyway?', [Cmd]),
        mtConfirmation, [mbYes, mbNo], 0) <> mrYes) then
    Exit;
  SplitBinding(New[0], M, K);
  Old := CommandKeys(M, Cmd);
  // a key another command has
  for I := 0 to High(New) do
  begin
    Others := nil;
    for J := 0 to FData.Entries.Count - 1 do
      if (FData.Entries.Names[J] = New[I]) and (FData.Entries.ValueFromIndex[J] <> Cmd) and
        (AnsiIndexStr(FData.Entries.ValueFromIndex[J], Others) < 0) then
      begin
        SetLength(Others, Length(Others) + 1);
        Others[High(Others)] := FData.Entries.ValueFromIndex[J];
      end;
    if Length(Others) = 0 then Continue;
    Who := '';
    for J := 0 to High(Others) do
    begin
      if Who <> '' then Who := Who + ', ';
      Who := Who + Others[J];
    end;
    SplitBinding(New[I], M, K);
    case QuestionDlg('Keyboard',
        Format('%s already runs %s.'#10#10'Move it to %s, or keep it on both (a conflict: the last one in the keymap wins)?',
          [K, Who, Cmd]),
        mtConfirmation, [mrYes, 'Move it here', mrNo, 'Keep both', mrCancel, 'Cancel'], 0) of
      mrYes:
        for J := FData.Entries.Count - 1 downto 0 do
          if (FData.Entries.Names[J] = New[I]) and (FData.Entries.ValueFromIndex[J] <> Cmd) then
            FData.Entries.Delete(J);
      mrNo: ;
    else
      Exit;
    end;
  end;
  // out with the old key and alternate, the new ones in their place
  At := -1;
  for I := 0 to Min(1, High(Old)) do
    for J := FData.Entries.Count - 1 downto 0 do
      if (FData.Entries.Names[J] = Old[I]) and (FData.Entries.ValueFromIndex[J] = Cmd) then
      begin
        FData.Entries.Delete(J);
        if (At < 0) or (J < At) then At := J;
      end;
  // a new key the command had as a third one moves up
  for I := 0 to High(New) do
    for J := FData.Entries.Count - 1 downto 0 do
      if (FData.Entries.Names[J] = New[I]) and (FData.Entries.ValueFromIndex[J] = Cmd) then
      begin
        FData.Entries.Delete(J);
        if (At >= 0) and (J < At) then At := J;
      end;
  if (At < 0) or (At > FData.Entries.Count) then At := FData.Entries.Count;
  for I := High(New) downto 0 do
    FData.Entries.Insert(At, New[I] + #9 + Cmd);
  FillList;
  SplitBinding(New[0], M, K);
  SelectCommand(Cmd, M);
  SetDirty(True);
end;

{ Remove: the command loses all its keys in the mode chosen }
procedure TKeymapEditor.RemoveClick(Sender: TObject);
var
  Cmd, M: string;
  I: Integer;
  Found: Boolean;
begin
  Cmd := Trim(FCmdCombo.Text);
  M := LowerCase(Trim(FModeCombo.Text));
  Found := False;
  if Cmd <> '' then
    for I := FData.Entries.Count - 1 downto 0 do
      if (FData.Entries.ValueFromIndex[I] = Cmd) and
        (AnsiIndexStr(FData.Entries.Names[I], CommandKeys(M, Cmd)) >= 0) then
      begin
        FData.Entries.Delete(I);
        Found := True;
      end;
  if not Found then
  begin
    MessageDlg('Keyboard', 'That command has no keys in this keymap.', mtInformation, [mbOK], 0);
    Exit;
  end;
  FKeyEdit.Text := '';
  FAltEdit.Text := '';
  FillList;
  SetDirty(True);
end;

function TKeymapEditor.DoSave(const Name: string): Boolean;
var
  Old: string;
begin
  Result := False;
  Old := FData.Name;
  FData.Name := Name;
  if (Name <> Old) and not IsBuiltinKeymap(Name) and (FData.Title = KeymapTitle(Old)) then
    FData.Title := Name;
  try
    WriteKeymap(FData);
  except
    on E: Exception do
    begin
      FData.Name := Old;
      MessageDlg('Keyboard', E.Message, mtError, [mbOK], 0);
      Exit;
    end;
  end;
  SetDirty(False);
  // the keymap in use changes at once
  if Name = MainForm.KeymapName then LoadKeymap(Name);
  FillNames;
  FStatusLbl.Caption := '  (saved)';
  Result := True;
end;

procedure TKeymapEditor.SaveClick(Sender: TObject);
begin
  DoSave(FData.Name);
end;

{ a new keymap: a name, a title, and what to start from (nothing, or a
  copy of a keymap's keys); it opens for editing }
procedure TKeymapEditor.NewClick(Sender: TObject);
var
  F: TForm;
  P: TPanel;
  NameEd, TitleEd: TEdit;
  BaseBox: TComboBox;
  UseBox: TCheckBox;
  Note: TLabel;
  B: TButton;
  L: TStringList;
  I, Y: Integer;
  N, Base: string;

  procedure Caption(const S: string);
  var
    C: TLabel;
  begin
    C := TLabel.Create(F);
    C.Parent := F;
    C.Caption := S;
    C.SetBounds(Px(12), Px(Y + 4), Px(110), Px(20));
  end;

begin
  if not ConfirmDiscard then Exit;
  L := TStringList.Create;
  F := TForm.CreateNew(nil);
  try
    ListKeymaps(L);
    F.Caption := 'New Keymap';
    F.BorderStyle := bsDialog;
    F.Position := poOwnerFormCenter;
    F.ClientWidth := Px(440);
    Y := 12;
    Caption('&Name:');
    NameEd := TEdit.Create(F);
    NameEd.Parent := F;
    NameEd.SetBounds(Px(126), Px(Y), Px(300), Px(26));
    NameEd.TextHint := 'a-z, 0-9, _ and -  (e.g. my_keys)';
    Inc(Y, 34);
    Caption('&Title:');
    TitleEd := TEdit.Create(F);
    TitleEd.Parent := F;
    TitleEd.SetBounds(Px(126), Px(Y), Px(300), Px(26));
    TitleEd.TextHint := 'shown in the list (optional)';
    Inc(Y, 34);
    Caption('&Start from:');
    BaseBox := TComboBox.Create(F);
    BaseBox.Parent := F;
    BaseBox.Style := csDropDownList;
    BaseBox.SetBounds(Px(126), Px(Y), Px(300), Px(26));
    BaseBox.Items.Add('Nothing: an empty keymap');
    for I := 0 to L.Count - 1 do
    begin
      BaseBox.Items.Add('A copy of ' + KeymapTitle(L[I]) + '  [' + L[I] + ']');
      if (FData <> nil) and (L[I] = FData.Name) then BaseBox.ItemIndex := I + 1;
    end;
    if BaseBox.ItemIndex < 0 then BaseBox.ItemIndex := 0;
    Inc(Y, 34);
    Note := TLabel.Create(F);
    Note.Parent := F;
    Note.WordWrap := True;
    Note.AutoSize := False;
    Note.Font.Color := clGrayText;
    Note.SetBounds(Px(126), Px(Y), Px(300), Px(52));
    Note.Caption := 'An empty keymap has no keys at all, not even the arrows: ' +
      'bind them first, or start from a copy.';
    Inc(Y, 54);
    UseBox := TCheckBox.Create(F);
    UseBox.Parent := F;
    UseBox.Caption := 'Use it &now';
    UseBox.SetBounds(Px(126), Px(Y), Px(300), Px(22));
    Inc(Y, 34);
    P := TPanel.Create(F);
    P.Parent := F;
    P.BevelOuter := bvNone;
    P.SetBounds(Px(12), Px(Y), Px(414), Px(30));
    B := TButton.Create(F);
    B.Parent := P;
    B.Align := alRight;
    B.Width := Px(84);
    B.Caption := 'Cancel';
    B.Cancel := True;
    B.ModalResult := mrCancel;
    B := TButton.Create(F);
    B.Parent := P;
    B.Align := alRight;
    B.Left := 0;
    B.Width := Px(84);
    B.BorderSpacing.Right := Px(6);
    B.Caption := 'Create';
    B.Default := True;
    B.ModalResult := mrOK;
    F.ClientHeight := Px(Y + 42);
    F.ActiveControl := NameEd;
    repeat
      if F.ShowModal <> mrOK then Exit;
      N := LowerCase(Trim(NameEd.Text));
      if BaseBox.ItemIndex <= 0 then Base := '' else Base := L[BaseBox.ItemIndex - 1];
      try
        CreateKeymap(N, TitleEd.Text, Base);
        Break;
      except
        on E: Exception do
          MessageDlg('New Keymap', E.Message, mtError, [mbOK], 0);
      end;
    until False;
    OpenKeymap(N);
    FillNames;
    if UseBox.Checked then LoadKeymap(N);
    FActiveLbl.Caption := '  In use: ' + KeymapTitle(MainForm.KeymapName);
    FStatusLbl.Caption := Format('Made keymap %s. Bind keys below, then Save.', [N]);
  finally
    F.Free;
    L.Free;
  end;
end;

procedure TKeymapEditor.SaveAsClick(Sender: TObject);
var
  N: string;
begin
  N := FData.Name;
  if not IsBuiltinKeymap(N) then N := N + '_2' else N := 'my_' + N;
  if not InputQuery('Save Keymap As', 'Name (a-z, 0-9, _ and -):', N) then Exit;
  N := LowerCase(Trim(N));
  if not ValidKeymapName(N) then
  begin
    MessageDlg('Keyboard', 'Use only a-z, 0-9, _ and - in the name.', mtError, [mbOK], 0);
    Exit;
  end;
  if HasUserKeymap(N) and (N <> FData.Name) and
     (MessageDlg('Keyboard', Format('Replace your keymap %s?', [N]), mtConfirmation,
        [mbYes, mbNo], 0) <> mrYes) then
    Exit;
  DoSave(N);
end;

procedure TKeymapEditor.ResetClick(Sender: TObject);
var
  N, Q: string;
begin
  N := FData.Name;
  if IsBuiltinKeymap(N) then
    Q := Format('Put %s back to its built-in keys? Your changes to it are lost.', [FData.Title])
  else
    Q := Format('Delete your keymap %s?', [FData.Title]);
  if not HasUserKeymap(N) and not FDirty then Exit;
  if MessageDlg('Keyboard', Q, mtConfirmation, [mbYes, mbNo], 0) <> mrYes then Exit;
  ResetKeymap(N);
  FDirty := False;
  if not IsBuiltinKeymap(N) then
  begin
    if N = MainForm.KeymapName then LoadKeymap('brief');
    N := MainForm.KeymapName;
  end
  else if N = MainForm.KeymapName then
    LoadKeymap(N);
  OpenKeymap(N);
  FillNames;
end;

procedure TKeymapEditor.UseClick(Sender: TObject);
begin
  if not ConfirmDiscard then Exit;
  try
    LoadKeymap(FData.Name);
  except
    on E: Exception do
    begin
      MessageDlg('Keyboard', E.Message, mtError, [mbOK], 0);
      Exit;
    end;
  end;
  OpenKeymap(FData.Name);
  FillNames;
  Msg('Keymap: ' + FData.Title);
end;

procedure TKeymapEditor.CloseClick(Sender: TObject);
begin
  FForm.Close;
end;

procedure TKeymapEditor.FormCloseQuery(Sender: TObject; var CanClose: Boolean);
begin
  CanClose := ConfirmDiscard;
end;

procedure TKeymapEditor.Execute;
begin
  OpenKeymap(MainForm.KeymapName);
  FillNames;
  FForm.ShowModal;
end;

{ ---------------- commands ---------------- }

procedure CmdKeymapDialog;
var
  E: TKeymapEditor;
begin
  if MainForm.Playing then Exit;   // nothing to replay: the editor saves files
  E := TKeymapEditor.Create;
  try
    E.Execute;
  finally
    E.Free;
  end;
end;

function ChooseKeymap(const ATitle: string; out Name: string): Boolean;
var
  L: TStringList;
  I: Integer;
  S: string;
begin
  L := TStringList.Create;
  try
    ListKeymaps(L);
    S := '';
    for I := 0 to L.Count - 1 do
    begin
      if S <> '' then S := S + ', ';
      S := S + L[I];
    end;
    Result := AskText(ATitle, 'Keymap (' + S + '):', ATitle + ' (' + S + '): ',
      MainForm.KeymapName, Name, 'keymap');
    Name := LowerCase(Trim(Name));
  finally
    L.Free;
  end;
end;

{ find_key: what a key runs in the keymap in use (with app.bind changes),
  and whether the desktop takes it }
procedure CmdFindKey;
var
  D: TKeymapData;
  F: TFindKey;
begin
  D := CurrentKeymap(MainForm.KeymapName);
  try
    F := TFindKey.Create(D, False);
    try
      F.Execute;
    finally
      F.Free;
    end;
  finally
    D.Free;
  end;
end;

procedure CmdLoadKeymap;
var
  N: string;
begin
  if not ChooseKeymap('Load Keymap', N) or (N = '') then Exit;
  if not IsBuiltinKeymap(N) and not HasUserKeymap(N) then Fail('No keymap "' + N + '".');
  LoadKeymap(N);
  Msg('Keymap: ' + KeymapTitle(N));
end;

procedure CmdSaveKeymap;
var
  N: string;
begin
  if not ChooseKeymap('Save Keymap', N) or (N = '') then Exit;
  if not ValidKeymapName(N) then Fail('Use only a-z, 0-9, _ and - in a keymap name.');
  SaveCurrentKeymap(N);
  Msg('Keymap saved: ' + KeymapFile(N));
end;

initialization
  RegisterCommand('keymap_dialog', @CmdKeymapDialog, 'Edit, save and load keymaps.');
  RegisterCommand('find_key', @CmdFindKey, 'Press a key to see the command it runs, and whether the desktop takes it.');
  RegisterCommand('load_keymap', @CmdLoadKeymap, 'Switch to another keymap (brief, vi, vscode, vstudio, xwin, or your own).');
  RegisterCommand('save_keymap', @CmdSaveKeymap, 'Save the key bindings in effect as a keymap.');

end.
