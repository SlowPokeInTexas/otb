unit keynames;

{ Converts LCL virtual key + shift state to/from strings like "Ctrl+Shift+F5",
  "Alt+A", "KP+" (keypad plus), "Ctrl+PgDn". Modifier order is always
  Ctrl+Alt+Shift. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, LCLType;

function KeyToName(Key: Word; Shift: TShiftState): string;
{ Normalises a user-written key spec ("alt+a", "shift+ctrl+f5") to canonical form.
  Returns '' when the spec is not understood. }
function NormalizeKeyName(const Spec: string): string;
function IsModifierKey(Key: Word): Boolean;

implementation

function BaseKeyName(Key: Word): string;
begin
  case Key of
    VK_A..VK_Z: Result := Chr(Key);
    VK_0..VK_9: Result := Chr(Key);
    VK_F1..VK_F24: Result := 'F' + IntToStr(Key - VK_F1 + 1);
    VK_LEFT: Result := 'Left';
    VK_RIGHT: Result := 'Right';
    VK_UP: Result := 'Up';
    VK_DOWN: Result := 'Down';
    VK_HOME: Result := 'Home';
    VK_END: Result := 'End';
    VK_PRIOR: Result := 'PgUp';
    VK_NEXT: Result := 'PgDn';
    VK_INSERT: Result := 'Ins';
    VK_DELETE: Result := 'Del';
    VK_RETURN: Result := 'Enter';
    VK_ESCAPE: Result := 'Esc';
    VK_TAB: Result := 'Tab';
    VK_BACK: Result := 'Backspace';
    VK_SPACE: Result := 'Space';
    VK_ADD: Result := 'KP+';
    VK_SUBTRACT: Result := 'KP-';
    VK_MULTIPLY: Result := 'KP*';
    VK_DIVIDE: Result := 'KP/';
    VK_DECIMAL: Result := 'KP.';
    VK_NUMPAD0..VK_NUMPAD9: Result := 'KP' + Chr(Ord('0') + Key - VK_NUMPAD0);
    VK_OEM_MINUS: Result := '-';
    VK_OEM_PLUS: Result := '=';
    VK_OEM_COMMA: Result := ',';
    VK_OEM_PERIOD: Result := '.';
    VK_OEM_1: Result := ';';
    VK_OEM_2: Result := '/';
    VK_OEM_3: Result := '`';
    VK_OEM_4: Result := '[';
    VK_OEM_5: Result := '\';
    VK_OEM_6: Result := ']';
    VK_OEM_7: Result := '''';
    VK_PAUSE: Result := 'Pause';
    VK_APPS: Result := 'Menu';
  else
    Result := '#' + IntToStr(Key);
  end;
end;

function IsModifierKey(Key: Word): Boolean;
begin
  Result := Key in [VK_SHIFT, VK_CONTROL, VK_MENU, VK_LSHIFT, VK_RSHIFT,
    VK_LCONTROL, VK_RCONTROL, VK_LMENU, VK_RMENU, VK_LWIN, VK_RWIN,
    VK_CAPITAL, VK_NUMLOCK, VK_SCROLL];
end;

function KeyToName(Key: Word; Shift: TShiftState): string;
begin
  Result := '';
  if ssCtrl in Shift then Result := Result + 'Ctrl+';
  if ssAlt in Shift then Result := Result + 'Alt+';
  if ssShift in Shift then Result := Result + 'Shift+';
  Result := Result + BaseKeyName(Key);
end;

function NormalizeKeyName(const Spec: string): string;
var
  Parts: TStringArray;
  I: Integer;
  P, Base, Mods: string;
  HasCtrl, HasAlt, HasShift: Boolean;
  K: Word;
begin
  Result := '';
  HasCtrl := False; HasAlt := False; HasShift := False;
  Base := '';
  // allow "KP+" and "Alt+KP+" / "Ctrl+-": split carefully on '+'
  P := Trim(Spec);
  Parts := nil;
  while P <> '' do
  begin
    I := Pos('+', P);
    if (I = 0) or (I = Length(P)) then
    begin
      SetLength(Parts, Length(Parts) + 1);
      Parts[High(Parts)] := P;
      Break;
    end;
    if I = 1 then
      I := 2; // key "+" itself is not supported; treat "+..." literally
    SetLength(Parts, Length(Parts) + 1);
    Parts[High(Parts)] := Copy(P, 1, I - 1);
    Delete(P, 1, I);
    // "KP" followed by "+" -> keep "KP+"
    if (UpperCase(Parts[High(Parts)]) = 'KP') and (P = '') then
      Parts[High(Parts)] := 'KP+';
  end;
  if Length(Parts) = 0 then Exit;
  // last element is the key
  for I := 0 to High(Parts) - 1 do
  begin
    P := LowerCase(Parts[I]);
    if (P = 'ctrl') or (P = 'control') or (P = 'c') then HasCtrl := True
    else if (P = 'alt') or (P = 'a') or (P = 'meta') then HasAlt := True
    else if (P = 'shift') or (P = 's') then HasShift := True
    else if (P = 'kp') and (I = High(Parts) - 1) then
    begin
      // "Ctrl+KP+" split as ["Ctrl","KP",""]? handled above; ignore
    end
    else
      Exit('');
  end;
  Base := Parts[High(Parts)];
  // canonicalise the base name by matching against all known names
  for K := 1 to 254 do
    if not IsModifierKey(K) and SameText(BaseKeyName(K), Base) and
       (BaseKeyName(K)[1] <> '#') then
    begin
      Base := BaseKeyName(K);
      Mods := '';
      if HasCtrl then Mods := Mods + 'Ctrl+';
      if HasAlt then Mods := Mods + 'Alt+';
      if HasShift then Mods := Mods + 'Shift+';
      Exit(Mods + Base);
    end;
  // a few aliases
  P := LowerCase(Base);
  if (P = 'pageup') or (P = 'prior') then Base := 'PgUp'
  else if (P = 'pagedown') or (P = 'next') then Base := 'PgDn'
  else if (P = 'insert') then Base := 'Ins'
  else if (P = 'delete') then Base := 'Del'
  else if (P = 'return') then Base := 'Enter'
  else if (P = 'escape') then Base := 'Esc'
  else if (P = 'bksp') or (P = 'bs') then Base := 'Backspace'
  else if (P = 'grey+') or (P = 'gray+') or (P = 'keypad+') then Base := 'KP+'
  else if (P = 'grey-') or (P = 'gray-') or (P = 'keypad-') then Base := 'KP-'
  else if (P = 'grey*') or (P = 'gray*') or (P = 'keypad*') then Base := 'KP*'
  else Exit('');
  Mods := '';
  if HasCtrl then Mods := Mods + 'Ctrl+';
  if HasAlt then Mods := Mods + 'Alt+';
  if HasShift then Mods := Mods + 'Shift+';
  Result := Mods + Base;
end;

end.
