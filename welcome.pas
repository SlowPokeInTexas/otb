unit welcome;

{ The Brief keys guide: a friendly window beside the editor that explains
  how Brief's keys are laid out (mark first, then act; Alt+letter for the
  common things; Home / End counted; F-keys for search and windows), with
  the keys of the keymap in use, so changed keys show as they are.

  It opens by itself once per user: the first time otb runs, it writes
  ~/.otb/welcomed (on Windows %USERPROFILE%\.otb\welcomed) and never opens
  by itself again while that file is there. Deleting it (or ~/.otb) shows
  the guide on the next start. Never when otb runs a script (--run). The
  welcome command (Help > Brief Keys Guide) shows it any time. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

{ the guide, now }
procedure ShowWelcome;
{ the guide, if otb has never shown it here (a moment after start-up) }
procedure MaybeShowWelcome;

implementation

uses
  Classes, SysUtils, Math, Forms, Controls, StdCtrls, ExtCtrls, Graphics, LCLType,
  commands, cmdextra, main, about;

{ again: compiling the units above can reset it (a uses cycle) }
{$WARN 5024 OFF}

{ ~/.otb/welcomed: the guide has been shown to this user ('' with no home) }
function MarkerFile: string;
var
  H: string;
begin
  H := GetUserDir;
  if H = '' then Exit('');
  Result := IncludeTrailingPathDelimiter(H) + '.otb' + PathDelim + 'welcomed';
end;

function Welcomed: Boolean;
var
  M: string;
begin
  M := MarkerFile;
  // no home to remember it in: say yes, so it cannot open on every start
  Result := (M = '') or FileExists(M) or
    FileExists(ConfigDir + 'welcomed');   // where builds of 2026-12-02 kept it
end;

{ records the guide as shown, before it opens: so even a crash while it
  opens does not bring it back }
procedure MarkWelcomed;
var
  M: string;
begin
  M := MarkerFile;
  if M = '' then Exit;
  try
    ForceDirectories(ExtractFileDir(M));
    with TStringList.Create do
    try
      Add('# otb: the Brief keys guide opened by itself here once.');
      Add('# Delete this file to see it again at the next start.');
      Add('shown ' + FormatDateTime('yyyy-mm-dd hh:nn:ss', Now));
      Add('version ' + OtbVersion);
      SaveToFile(M);
    finally
      Free;
    end;
  except
    // a read-only home only means it can open again
  end;
end;

type
  TKeyRow = record
    Cmd, Key, Text: string;   // Key: shown as is when there is no command
  end;

  TSection = record
    Title, Intro: string;
    Rows: array of TKeyRow;
  end;

  TWelcome = class
    Form: TForm;
    Box: TScrollBox;
    Y: Integer;
    function Px(N: Integer): Integer;
    procedure AddSection(const S: TSection);
    procedure CloseClick(Sender: TObject);
    procedure KeysClick(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure Build;
  end;

var
  Shown: TWelcome = nil;
  Timer: TTimer = nil;

const
  // a deep Brief blue and the colours that go with it
  BandColor = TColor($8A2A00);
  ChipColor = TColor($F3E6DA);
  ChipText = TColor($6A2A00);
  HeadColor = TColor($9A4A10);

function Row(const Cmd, Text: string; const Key: string = ''): TKeyRow;
begin
  Result.Cmd := Cmd;
  Result.Key := Key;
  Result.Text := Text;
end;

function Section(const Title, Intro: string; const Rows: array of TKeyRow): TSection;
var
  I: Integer;
begin
  Result.Title := Title;
  Result.Intro := Intro;
  SetLength(Result.Rows, Length(Rows));
  for I := 0 to High(Rows) do Result.Rows[I] := Rows[I];
end;

function TWelcome.Px(N: Integer): Integer;
begin
  Result := MulDiv(N, Screen.PixelsPerInch, 96);
end;

{ the height of Text wrapped at width W in the normal font }
function WrappedHeight(const Text: string; W: Integer; AFont: TFont): Integer;
var
  Bmp: TBitmap;
  Words: TStringArray;
  I, Lines, X, SW, WW: Integer;
begin
  Bmp := TBitmap.Create;
  try
    Bmp.SetSize(4, 4);
    Bmp.Canvas.Font.Assign(AFont);
    Words := Text.Split([' ']);
    SW := Bmp.Canvas.TextWidth(' ');
    Lines := 1;
    X := 0;
    for I := 0 to High(Words) do
    begin
      WW := Bmp.Canvas.TextWidth(Words[I]);
      if (X > 0) and (X + SW + WW > W) then
      begin
        Inc(Lines);
        X := WW;
      end
      else if X > 0 then Inc(X, SW + WW)
      else X := WW;
    end;
    Result := Lines * (Bmp.Canvas.TextHeight('Ag') + 2) + 2;
  finally
    Bmp.Free;
  end;
end;

{ a heading, a sentence or two, then a key "chip" and what it does per row }
procedure TWelcome.AddSection(const S: TSection);
var
  L: TLabel;
  Chip: TPanel;
  I, W: Integer;
  K: string;
begin
  L := TLabel.Create(Form);
  L.Parent := Box;
  L.Caption := S.Title;
  L.Font.Style := [fsBold];
  L.Font.Size := 11;
  L.Font.Color := HeadColor;
  L.SetBounds(Px(16), Y, Px(330), Px(22));
  Inc(Y, Px(24));
  if S.Intro <> '' then
  begin
    L := TLabel.Create(Form);
    L.Parent := Box;
    L.WordWrap := True;
    L.AutoSize := False;
    L.Caption := S.Intro;
    L.SetBounds(Px(16), Y, Px(310), WrappedHeight(S.Intro, Px(310), L.Font));
    Inc(Y, L.Height + Px(6));
  end;
  for I := 0 to High(S.Rows) do
  begin
    K := S.Rows[I].Key;
    if (K = '') and (S.Rows[I].Cmd <> '') then
    begin
      // (the key table names some commands by their dialogs: goto_line_dialog)
      K := MainForm.KeyForCommand(MainForm.KeyCommand(S.Rows[I].Cmd));
      if K = '' then K := '(no key)';
    end;
    Chip := TPanel.Create(Form);
    Chip.Parent := Box;
    Chip.BevelOuter := bvNone;
    Chip.Color := ChipColor;
    Chip.ParentBackground := False;
    Chip.Font.Color := ChipText;
    Chip.Font.Style := [fsBold];
    Chip.Font.Name := 'Monospace';
    Chip.Caption := K;
    W := Max(Px(76), Chip.Canvas.TextWidth(K) + Px(16));
    Chip.SetBounds(Px(20), Y, W, Px(22));
    L := TLabel.Create(Form);
    L.Parent := Box;
    L.Caption := S.Rows[I].Text;
    L.Layout := tlCenter;
    L.SetBounds(Px(20) + W + Px(10), Y, Px(330) - W - Px(14), Px(22));
    if S.Rows[I].Cmd <> '' then L.Hint := 'Command: ' + S.Rows[I].Cmd;
    L.ShowHint := True;
    Inc(Y, Px(26));
  end;
  Inc(Y, Px(12));
end;

procedure TWelcome.CloseClick(Sender: TObject);
begin
  Form.Close;
end;

procedure TWelcome.KeysClick(Sender: TObject);
begin
  MainForm.RunCommand('help');
end;

procedure TWelcome.FormClose(Sender: TObject; var CloseAction: TCloseAction);
begin
  CloseAction := caFree;
  if Shown = Self then Shown := nil;
  Free;   // the form frees itself
end;

procedure TWelcome.Build;
var
  Band, Foot: TPanel;
  L: TLabel;
  B: TButton;
  W, H, X: Integer;
  R: TRect;
begin
  Form := TForm.CreateNew(Application);
  Form.Caption := 'Welcome to OTB - the Brief keys';
  Form.BorderStyle := bsSizeToolWin;
  Form.PopupMode := pmExplicit;
  Form.PopupParent := MainForm;
  Form.Color := clWindow;
  Form.KeyPreview := True;
  Form.OnClose := @FormClose;
  W := Px(390);

  // the band at the top
  Band := TPanel.Create(Form);
  Band.Parent := Form;
  Band.Align := alTop;
  Band.Height := Px(90);
  Band.BevelOuter := bvNone;
  Band.Color := BandColor;
  Band.ParentBackground := False;
  L := TLabel.Create(Form);
  L.Parent := Band;
  L.Caption := 'Welcome to OTB';
  L.Font.Size := 18;
  L.Font.Style := [fsBold];
  L.Font.Color := clWhite;
  L.SetBounds(Px(16), Px(10), Px(360), Px(34));
  L := TLabel.Create(Form);
  L.Parent := Band;
  L.Caption := 'Brief keys: everything is a keystroke away. Here is how they are laid out.';
  L.WordWrap := True;
  L.AutoSize := False;
  L.Font.Color := TColor($F5E6D8);
  L.SetBounds(Px(16), Px(44), Px(360), Px(42));

  // the buttons at the bottom
  Foot := TPanel.Create(Form);
  Foot.Parent := Form;
  Foot.Align := alBottom;
  Foot.Height := Px(56);
  Foot.BevelOuter := bvNone;
  L := TLabel.Create(Form);
  L.Parent := Foot;
  L.Caption := 'Help > Brief Keys Guide shows this again.';
  L.Font.Color := clGrayText;
  L.SetBounds(Px(12), Px(4), Px(360), Px(16));
  B := TButton.Create(Form);
  B.Parent := Foot;
  B.Caption := 'Got it';
  B.Default := True;
  B.Cancel := True;
  B.Align := alRight;
  B.Left := 1000;   // the rightmost
  B.Width := Px(84);
  B.BorderSpacing.Top := Px(22);
  B.BorderSpacing.Bottom := Px(8);
  B.BorderSpacing.Right := Px(8);
  B.BorderSpacing.Left := Px(6);
  B.OnClick := @CloseClick;
  B := TButton.Create(Form);
  B.Parent := Foot;
  B.Caption := 'All keys...';
  B.Align := alRight;
  B.Left := 0;
  B.Width := Px(88);
  B.BorderSpacing.Top := Px(22);
  B.BorderSpacing.Bottom := Px(8);
  B.OnClick := @KeysClick;

  Box := TScrollBox.Create(Form);
  Box.Parent := Form;
  Box.Align := alClient;
  Box.BorderStyle := bsNone;
  Box.Color := clWindow;
  Box.HorzScrollBar.Visible := False;
  Box.VertScrollBar.Tracking := True;
  Y := Px(12);

  AddSection(Section('1. Mark first, then act',
    'Brief works on blocks: start a mark, move to stretch it, then cut, copy or ' +
    'paste. The mark key again (or Esc) ends marking. The scrap is Brief''s clipboard.',
    [Row('mark', 'mark characters (a stream)'),
     Row('mark_line', 'mark whole lines'),
     Row('mark_column', 'mark a column (a rectangle)'),
     Row('copy', 'copy the block to the scrap'),
     Row('cut', 'cut the block to the scrap'),
     Row('paste', 'paste the scrap at the cursor')]));
  AddSection(Section('2. Alt + a letter for everyday things',
    'The letter is the word: Edit, Write, Next, Buffer, eXit...',
    [Row('edit_file', 'Edit: open a file'),
     Row('write_buffer', 'Write: save the file'),
     Row('next_buffer', 'Next file (buffer)'),
     Row('prev_buffer', 'previous file'),
     Row('buffer_list', 'Buffer list: every open file'),
     Row('goto_line', 'Go to a line'),
     Row('undo', 'Undo (redo is ' + MainForm.KeyForCommand(MainForm.KeyCommand('redo')) + ')'),
     Row('exit', 'eXit')]));
  AddSection(Section('3. Home and End count',
    'Press them again to go further: line, then window, then file.',
    [Row('home', 'start of line, window, file (1, 2, 3 presses)'),
     Row('end_key', 'end of line, window, file')]));
  AddSection(Section('4. Search and replace on F5 and F6',
    'Brief calls replacing "translate". Regular expressions are on by default.',
    [Row('search_forward', 'search forward'),
     Row('search_backward', 'search backward'),
     Row('search_again', 'search again'),
     Row('translate_forward', 'translate (replace)')]));
  AddSection(Section('5. Windows on F1 to F4',
    'Split the screen into tiled windows; an arrow key says which side.',
    [Row('create_window', 'create a window (split)'),
     Row('change_window', 'go to the window an arrow points at'),
     Row('resize_window', 'move a window edge'),
     Row('delete_window', 'delete a window')]));
  AddSection(Section('6. Bookmarks and macros',
    'Ten bookmarks, and a keystroke recorder for repetitive edits.',
    [Row('', 'drop bookmark 0 to 9', 'Alt+0..9'),
     Row('jump_bookmark', 'jump to a bookmark'),
     Row('remember', 'record a macro (again to stop)'),
     Row('playback', 'play it back')]));
  AddSection(Section('7. When you forget',
    'Every command has a name; the menu shows each one''s key.',
    [Row('execute_command', 'run any command by name'),
     Row('menu', 'open the menu'),
     Row('help', 'list every key'),
     Row('', 'File > Settings > Keyboard', 'Change keys')]));

  // beside the main window, inside the screen
  H := Min(Px(720), Screen.WorkAreaHeight - Px(60));
  R := Screen.WorkAreaRect;
  X := MainForm.Left + MainForm.Width + Px(8);
  if X + W > R.Right then X := Max(R.Left, MainForm.Left + MainForm.Width - W - Px(24));
  Form.Constraints.MinWidth := W;
  Form.SetBounds(X, Max(R.Top, Min(MainForm.Top + Px(40), R.Bottom - H - Px(30))), W, H);
end;

procedure ShowWelcome;
begin
  if Shown <> nil then
  begin
    Shown.Form.BringToFront;
    Exit;
  end;
  Shown := TWelcome.Create;
  Shown.Build;
  Shown.Form.Show;
end;

type
  TTick = class
    procedure Fire(Sender: TObject);
  end;

procedure TTick.Fire(Sender: TObject);
begin
  Timer.Enabled := False;
  if (MainForm = nil) or not MainForm.Visible or Welcomed then Exit;
  MarkWelcomed;
  ShowWelcome;
end;

var
  Tick: TTick = nil;

procedure MaybeShowWelcome;
begin
  if Welcomed then Exit;
  if Timer = nil then
  begin
    Tick := TTick.Create;
    Timer := TTimer.Create(Application);
    Timer.Interval := 900;   // once the main window is up and placed
    Timer.OnTimer := @Tick.Fire;
  end;
  Timer.Enabled := True;
end;

procedure CmdWelcome;
begin
  ShowWelcome;
end;

initialization
  RegisterCommand('welcome', @CmdWelcome,
    'Show the Brief keys guide: how the keys are laid out, with the keys in use.');

finalization
  Tick.Free;

end.
