unit appenv;

{ Run from an AppImage, otb is started by its AppRun script, which points
  LD_LIBRARY_PATH (and a few GTK variables) at the libraries bundled inside
  the image. otb itself needs them, but the programs it starts (ctags, the
  language servers, a shell, tools) must not get them: a host program loaded
  against the image's older libraries can fail or crash.

  AppRun records each variable it changes as OTB_APPRUN_SAVED_<NAME>: '=' and
  the original value when it was set, empty when it was not. This unit, first
  in the program's uses list, puts the originals back in the environment that
  child processes get (FPC's envp, which TProcess passes on) and drops the
  OTB_APPRUN_SAVED_ variables. The C library's environment, which GTK reads
  (GTK_PATH, GDK_PIXBUF_MODULE_FILE, as it loads its modules), is left as
  AppRun made it, except for LD_LIBRARY_PATH: the dynamic loader read that
  once, at startup, so restoring it changes nothing for otb, and it keeps it
  from programs Lua starts (io.popen, os.execute go through the C library).

  Outside an AppImage there are no OTB_APPRUN_SAVED_ variables and nothing
  changes. }

{$mode objfpc}{$H+}

interface

implementation

{$IFDEF UNIX}
const
  Prefix = 'OTB_APPRUN_SAVED_';

{$IFDEF LINUX}
function c_setenv(Name, Value: PChar; Overwrite: LongInt): LongInt; cdecl; external 'c' name 'setenv';
function c_unsetenv(Name: PChar): LongInt; cdecl; external 'c' name 'unsetenv';
{$ENDIF}

var
  // the new environment: the strings and the nil-terminated table of
  // pointers to them, kept for the life of the process
  Strs: array of AnsiString;
  Table: array of PChar;

procedure RestoreEnvironment;
var
  P: PPChar;
  E, Name: string;
  Eq, I, J, N: Integer;
  Names, Values: array of string;   // the saved variables: Values[I] '=' + value, or '' (was unset)
  Drop: Boolean;
begin
  if envp = nil then Exit;
  Names := nil;
  Values := nil;
  P := envp;
  while P^ <> nil do
  begin
    E := P^;
    if Copy(E, 1, Length(Prefix)) = Prefix then
    begin
      Eq := Pos('=', E);
      if Eq > Length(Prefix) + 1 then
      begin
        N := Length(Names);
        SetLength(Names, N + 1);
        SetLength(Values, N + 1);
        Names[N] := Copy(E, Length(Prefix) + 1, Eq - Length(Prefix) - 1);
        Values[N] := Copy(E, Eq + 1, MaxInt);
      end;
    end;
    Inc(P);
  end;
  if Length(Names) = 0 then Exit;   // not started by otb's AppRun

  {$IFDEF LINUX}
  for J := 0 to High(Names) do
    if Names[J] = 'LD_LIBRARY_PATH' then
      if (Values[J] <> '') and (Values[J][1] = '=') then
        c_setenv('LD_LIBRARY_PATH', PChar(Copy(Values[J], 2, MaxInt)), 1)
      else
        c_unsetenv('LD_LIBRARY_PATH');
  {$ENDIF}

  Strs := nil;
  P := envp;
  while P^ <> nil do
  begin
    E := P^;
    Eq := Pos('=', E);
    if Eq > 0 then Name := Copy(E, 1, Eq - 1) else Name := E;
    Drop := Copy(E, 1, Length(Prefix)) = Prefix;
    if not Drop then
      for J := 0 to High(Names) do
        if Name = Names[J] then
        begin
          Drop := True;
          Break;
        end;
    if not Drop then
    begin
      N := Length(Strs);
      SetLength(Strs, N + 1);
      Strs[N] := E;
    end;
    Inc(P);
  end;
  // the originals, for those that were set
  for J := 0 to High(Names) do
    if (Values[J] <> '') and (Values[J][1] = '=') then
    begin
      N := Length(Strs);
      SetLength(Strs, N + 1);
      Strs[N] := Names[J] + Values[J];
    end;

  SetLength(Table, Length(Strs) + 1);
  for I := 0 to High(Strs) do
  begin
    UniqueString(Strs[I]);
    Table[I] := PChar(Strs[I]);
  end;
  Table[High(Table)] := nil;
  envp := @Table[0];
end;

initialization
  RestoreEnvironment;
{$ENDIF}
end.
