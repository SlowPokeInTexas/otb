unit oskeys;

{ The desktop's own keyboard shortcuts: keys the window system takes before
  OTB sees them, so a keymap binding on one never runs.

  - KDE Plasma: the user's global shortcuts, ~/.config/kglobalshortcutsrc
    (what System Settings > Shortcuts shows).
  - GNOME: gsettings, the window manager, shell and media-key schemas.
  - Linux: Ctrl+Alt+F1..F12 switch virtual consoles.
  - Windows: the system's fixed shortcuts.

  Keys use OTB's names (Ctrl+Alt+Shift+Key) where OTB knows the key; the
  Windows / Meta / Super key comes first under the desktop's own name
  (SuperName). Read once, on first use (ReloadOsShortcuts reads again). }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils;

type
  TOsShortcut = record
    Key: string;      // "Ctrl+F1", "Meta+L", "Volume Up"
    Action: string;   // "KWin: Switch to Desktop 1"
    Source: string;   // KDE, GNOME, Linux, Windows
  end;
  TOsShortcutArray = array of TOsShortcut;

function OsShortcuts: TOsShortcutArray;
procedure ReloadOsShortcuts;
{ the Windows-logo key's name here: Win, Meta (KDE) or Super }
function SuperName: string;
{ a key written by hand or captured ("meta+l", "Super+Shift+S", "ctrl+f1")
  in the form OsShortcuts uses; '' when not understood }
function NormalizeOsKey(const Spec: string): string;
{ the desktop shortcuts on Key (OTB's name, as NormalizeOsKey gives) }
function OsShortcutsOn(const Key: string): TOsShortcutArray;

implementation

uses
  StrUtils, Process, keynames;

var
  Loaded: Boolean = False;
  List: TOsShortcutArray;

function IsKde: Boolean;
begin
  Result := Pos('KDE', UpperCase(GetEnvironmentVariable('XDG_CURRENT_DESKTOP'))) > 0;
end;

function IsGnome: Boolean;
begin
  Result := Pos('GNOME', UpperCase(GetEnvironmentVariable('XDG_CURRENT_DESKTOP'))) > 0;
end;

function SuperName: string;
begin
  {$IFDEF WINDOWS}
  Result := 'Win';
  {$ELSE}
  if IsKde then Result := 'Meta' else Result := 'Super';
  {$ENDIF}
end;

{ "meta+ctrl+a", "Ctrl+Alt+Del", "Alt+Shift+Backtab": modifiers in OTB's
  order after the Super key; a key OTB has no name for is kept as written }
function NormalizeOsKey(const Spec: string): string;
var
  S, Part, Base, Mods: string;
  Super_, Ctrl, Alt, Shift: Boolean;
  P: Integer;
  L: string;
begin
  Result := '';
  S := Trim(Spec);
  if S = '' then Exit;
  Super_ := False; Ctrl := False; Alt := False; Shift := False;
  // modifiers up to the last '+' that is not the key itself ("Meta++")
  repeat
    P := Pos('+', S);
    if (P <= 1) or (P = Length(S)) then Break;
    Part := Copy(S, 1, P - 1);
    L := LowerCase(Part);
    if (L = 'ctrl') or (L = 'control') or (L = 'primary') then Ctrl := True
    else if L = 'alt' then Alt := True
    else if L = 'shift' then Shift := True
    else if (L = 'meta') or (L = 'super') or (L = 'win') or (L = 'windows') or (L = 'cmd') then
      Super_ := True
    else Break;
    Delete(S, 1, P);
  until False;
  Base := S;
  L := LowerCase(Base);
  if (L = 'meta') or (L = 'super') or (L = 'win') then
  begin
    // the key alone (KDE's launcher)
    Base := SuperName;
    Super_ := False;
  end
  else if L = 'backtab' then
  begin
    Base := 'Tab';
    Shift := True;
  end
  else if (L = 'pgdown') or (L = 'page_down') then Base := 'PgDn'
  else if L = 'page_up' then Base := 'PgUp'
  else if L = 'print' then Base := 'Print'
  else if L = 'above_tab' then Base := '`'
  else if L = 'grave' then Base := '`'
  else if NormalizeKeyName(Base) <> '' then Base := NormalizeKeyName(Base);
  Mods := '';
  if Super_ then Mods := SuperName + '+';
  if Ctrl then Mods := Mods + 'Ctrl+';
  if Alt then Mods := Mods + 'Alt+';
  if Shift then Mods := Mods + 'Shift+';
  Result := Mods + Base;
end;

procedure Add(const AKey, AAction, ASource: string);
var
  K: string;
begin
  K := NormalizeOsKey(AKey);
  if K = '' then Exit;
  SetLength(List, Length(List) + 1);
  List[High(List)].Key := K;
  List[High(List)].Action := AAction;
  List[High(List)].Source := ASource;
end;

{ ---- KDE ---- }

{ name=current,default,description; current may hold several keys with a
  literal \t between, "none" for none }
procedure ReadKde;
var
  F: string;
  Lines: TStringList;
  I, P, C: Integer;
  S, Section, Friendly, Value, Cur, Desc, K: string;
  Keys: TStringArray;
  Acts: TStringList;

  procedure Flush;
  var
    J: Integer;
  begin
    for J := 0 to Acts.Count - 1 do
      if Friendly <> '' then
        Add(Acts.Names[J], Friendly + ': ' + Acts.ValueFromIndex[J], 'KDE')
      else
        Add(Acts.Names[J], Acts.ValueFromIndex[J], 'KDE');
    Acts.Clear;
  end;

  { the n-th comma that ends a field: not one that is the key itself ("Meta+,") }
  function FieldEnd(const V: string; From: Integer): Integer;
  begin
    Result := From;
    while Result <= Length(V) do
    begin
      if (V[Result] = ',') and not ((Result > 1) and (V[Result - 1] = '+')) then Exit;
      Inc(Result);
    end;
  end;

begin
  F := IncludeTrailingPathDelimiter(GetEnvironmentVariable('HOME')) + '.config/kglobalshortcutsrc';
  if not FileExists(F) then Exit;
  Lines := TStringList.Create;
  Acts := TStringList.Create;
  Acts.NameValueSeparator := #1;
  try
    try
      Lines.LoadFromFile(F);
    except
      Exit;
    end;
    Section := '';
    Friendly := '';
    for I := 0 to Lines.Count - 1 do
    begin
      S := Lines[I];
      if (S <> '') and (S[1] = '[') then
      begin
        Flush;
        Section := Copy(S, 2, Length(S) - 2);
        Friendly := Section;
        Continue;
      end;
      P := Pos('=', S);
      if P <= 1 then Continue;
      Value := Copy(S, P + 1, MaxInt);
      if Copy(S, 1, P - 1) = '_k_friendly_name' then
      begin
        Friendly := Value;
        Continue;
      end;
      C := FieldEnd(Value, 1);
      Cur := Copy(Value, 1, C - 1);
      C := FieldEnd(Value, C + 1);     // past the default
      Desc := Copy(Value, C + 1, MaxInt);
      if Desc = '' then Desc := Copy(S, 1, P - 1);
      if (Cur = '') or (Cur = 'none') then Continue;
      Keys := Cur.Split(['\t']);
      for K in Keys do
        if (K <> '') and (K <> 'none') then Acts.Add(K + #1 + Desc);
    end;
    Flush;
  finally
    Acts.Free;
    Lines.Free;
  end;
end;

{ ---- GNOME ---- }

{ ['<Super>Up', '<Alt>F4'] -> Super+Up, Alt+F4 }
procedure ReadGnomeSchema(const Schema, Who: string);
var
  Outp, S, Name, Arr, K, Mods, Act: string;
  Lines: TStringList;
  I, P, Q: Integer;
begin
  Outp := '';
  try
    if not RunCommand('gsettings', ['list-recursively', Schema], Outp, [poNoConsole]) then Exit;
  except
    Exit;
  end;
  Lines := TStringList.Create;
  try
    Lines.Text := Outp;
    for I := 0 to Lines.Count - 1 do
    begin
      // "schema name ['<Alt>F4']" (or a single 'string')
      S := Lines[I];
      P := Pos(' ', S);
      if P = 0 then Continue;
      S := Copy(S, P + 1, MaxInt);
      P := Pos(' ', S);
      if P = 0 then Continue;
      Name := Copy(S, 1, P - 1);
      Arr := Trim(Copy(S, P + 1, MaxInt));
      Act := StringReplace(Name, '-', ' ', [rfReplaceAll]);
      if Act <> '' then Act[1] := UpCase(Act[1]);
      P := 1;
      while P <= Length(Arr) do
      begin
        if Arr[P] <> '''' then
        begin
          Inc(P);
          Continue;
        end;
        Q := PosEx('''', Arr, P + 1);
        if Q = 0 then Break;
        K := Copy(Arr, P + 1, Q - P - 1);
        P := Q + 1;
        if (K = '') or (Pos('<', K) = 0) and (Length(K) = 1) then Continue;
        // <Super><Shift>s -> Super+Shift+s
        Mods := '';
        while (K <> '') and (K[1] = '<') and (Pos('>', K) > 0) do
        begin
          Mods := Mods + Copy(K, 2, Pos('>', K) - 2) + '+';
          Delete(K, 1, Pos('>', K));
        end;
        if K = '' then Continue;
        Add(Mods + K, Who + ': ' + Act, 'GNOME');
      end;
    end;
  finally
    Lines.Free;
  end;
end;

procedure ReadGnome;
begin
  ReadGnomeSchema('org.gnome.desktop.wm.keybindings', 'Windows');
  ReadGnomeSchema('org.gnome.shell.keybindings', 'Shell');
  ReadGnomeSchema('org.gnome.mutter.keybindings', 'Mutter');
  ReadGnomeSchema('org.gnome.settings-daemon.plugins.media-keys', 'Media keys');
end;

{ ---- fixed ones ---- }

procedure AddLinux;
var
  I: Integer;
begin
  for I := 1 to 12 do
    Add('Ctrl+Alt+F' + IntToStr(I), 'Switch to virtual console ' + IntToStr(I), 'Linux');
end;

procedure AddWindows;
const
  W: array[0..41] of string = (
    'Alt+Tab', 'Switch windows',
    'Alt+Shift+Tab', 'Switch windows (back)',
    'Alt+Esc', 'Cycle windows in order',
    'Alt+F4', 'Close the window',
    'Alt+Space', 'Window menu',
    'Ctrl+Esc', 'Start menu',
    'Ctrl+Shift+Esc', 'Task Manager',
    'Ctrl+Alt+Del', 'Security options',
    'Win', 'Start menu',
    'Win+D', 'Show the desktop',
    'Win+E', 'File Explorer',
    'Win+L', 'Lock',
    'Win+R', 'Run',
    'Win+Tab', 'Task view',
    'Win+Up', 'Maximize',
    'Win+Down', 'Restore / minimize',
    'Win+Left', 'Snap left',
    'Win+Right', 'Snap right',
    'Win+V', 'Clipboard history',
    'Win+.', 'Emoji panel',
    'Win+Shift+S', 'Screen snip');
var
  I: Integer;
begin
  I := 0;
  while I < High(W) do
  begin
    Add(W[I], W[I + 1], 'Windows');
    Inc(I, 2);
  end;
  Add('Win+Ctrl+D', 'New virtual desktop', 'Windows');
  Add('Win+Ctrl+Left', 'Previous virtual desktop', 'Windows');
  Add('Win+Ctrl+Right', 'Next virtual desktop', 'Windows');
  Add('Win+Ctrl+F4', 'Close virtual desktop', 'Windows');
end;

procedure ReloadOsShortcuts;
begin
  List := nil;
  {$IFDEF WINDOWS}
  AddWindows;
  {$ELSE}
  if IsKde then ReadKde
  else if IsGnome then ReadGnome;
  AddLinux;
  {$ENDIF}
  Loaded := True;
end;

function OsShortcuts: TOsShortcutArray;
begin
  if not Loaded then ReloadOsShortcuts;
  Result := List;
end;

function OsShortcutsOn(const Key: string): TOsShortcutArray;
var
  I: Integer;
  A: TOsShortcutArray;
begin
  Result := nil;
  A := OsShortcuts;
  for I := 0 to High(A) do
    if SameText(A[I].Key, Key) then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := A[I];
    end;
end;

end.
