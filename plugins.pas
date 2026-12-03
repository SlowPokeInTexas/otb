unit plugins;

{ Plugins: folders with a plugin.lua, found in

    $OTB_PLUGINS (colon-separated), <config dir>/plugins, and the bundled
    plugins, found from where the otb binary is (BundledPluginDir)

  (an earlier folder wins when two have a plugin of the same name). The
  loading itself is Lua (pluginloader.lua, embedded as pluginloader.inc):
  it runs in every Lua state, after the API and before init.lua, so a reload
  (app.reload) unloads and loads every plugin again. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, luahost;

const
  { bump when the API plugins see changes incompatibly }
  PluginApi = 1;

{ the root folders searched for plugins (existing ones) }
procedure PluginRoots(List: TStrings);
{ the places the bundled plugins may be, from the otb binary, in the order
  tried: next to it, then the usual install layouts, for both its real
  location and the path it was started by (a symlink, a PATH entry) }
procedure BundledPluginCandidates(List: TStrings);
{ the first of those that exists; '' when none does }
function BundledPluginDir: string;
{ a file or folder installed with otb (README.md, scripts): next to the
  binary (a build tree), else in ../share/otb (an install or the AppImage);
  '' when neither exists }
function BundledFile(const Rel: string): string;
{ the otb binary: its real file (links followed), and the path it was run as }
function RealExe: string;
function InvokedAs: string;
{ the plugins found: Names = plugin names, Values = their folders }
procedure FindPlugins(Roots, Found: TStrings);
{ the file listing the plugins that are turned off }
function DisabledPluginsFile: string;
{ runs the loader in H's state; '' or an error }
function LoadPlugins(H: TLuaHost): string;
{ calls the plugins' deactivate functions (before the state goes) }
procedure ShutdownPlugins(H: TLuaHost);

implementation

uses
  {$IFDEF UNIX}BaseUnix,{$ENDIF} LazFileUtils, lua54, cmdextra;

{$I pluginloader.inc}

procedure AddRoot(List: TStrings; const Dir: string);
var
  D: string;
begin
  if Dir = '' then Exit;
  D := ExcludeTrailingPathDelimiter(ExpandFileName(Dir));
  if DirectoryExists(D) and (List.IndexOf(D) < 0) then List.Add(D);
end;

procedure AddCandidates(List: TStrings; const ExeFile: string);
var
  D: string;

  procedure Add(const Rel: string);
  var
    P: string;
  begin
    P := ExcludeTrailingPathDelimiter(ExpandFileName(D + Rel));
    if List.IndexOf(P) < 0 then List.Add(P);
  end;

begin
  if ExeFile = '' then Exit;
  D := IncludeTrailingPathDelimiter(ExtractFileDir(ExpandFileName(ExeFile)));
  Add('plugins');                     // next to the binary (a build tree)
  Add('../share/otb/plugins');        // installed: <prefix>/bin + <prefix>/share/otb
  Add('../lib/otb/plugins');
  Add('../plugins');                  // the binary in a bin/ or build/ subfolder
end;

{ the binary as started: argv[0], looked up in PATH when it has no slash }
function InvokedAs: string;
var
  A: string;
begin
  Result := '';
  {$IFDEF UNIX}
  if (argc > 0) and (argv <> nil) and (argv[0] <> nil) then A := string(argv[0]) else A := '';
  {$ELSE}
  A := ParamStr(0);
  {$ENDIF}
  if A = '' then Exit;
  if Pos(PathDelim, A) > 0 then
    Result := ExpandFileName(A)
  else
    Result := FileSearch(A, GetEnvironmentVariable('PATH'));
end;

{ the binary's real file (symlinks followed) }
function RealExe: string;
{$IFDEF LINUX}
var
  L: string;
{$ENDIF}
begin
  {$IFDEF LINUX}
  L := fpReadLink('/proc/self/exe');
  if L <> '' then Exit(L);
  {$ENDIF}
  Result := ParamStr(0);
  if FileExists(Result) then
    try
      Result := ReadAllLinks(ExpandFileName(Result), False);
    except
    end;
end;

procedure BundledPluginCandidates(List: TStrings);
begin
  AddCandidates(List, RealExe);
  AddCandidates(List, ParamStr(0));
  AddCandidates(List, InvokedAs);
end;

function BundledFile(const Rel: string): string;
var
  Exes: array[0..1] of string;
  E, D: string;
begin
  Exes[0] := RealExe;
  Exes[1] := ParamStr(0);
  for E in Exes do
  begin
    if E = '' then Continue;
    D := IncludeTrailingPathDelimiter(ExtractFileDir(ExpandFileName(E)));
    Result := D + Rel;
    if FileExists(Result) or DirectoryExists(Result) then Exit;
    Result := ExpandFileName(D + '../share/otb/' + Rel);
    if FileExists(Result) or DirectoryExists(Result) then Exit;
  end;
  Result := '';
end;

function BundledPluginDir: string;
var
  L: TStringList;
  I: Integer;
begin
  Result := '';
  L := TStringList.Create;
  try
    BundledPluginCandidates(L);
    for I := 0 to L.Count - 1 do
      if DirectoryExists(L[I]) then Exit(L[I]);
  finally
    L.Free;
  end;
end;

procedure PluginRoots(List: TStrings);
var
  Env: TStringList;
  I: Integer;
begin
  Env := TStringList.Create;
  try
    Env.Delimiter := PathSeparator;
    Env.StrictDelimiter := True;
    Env.DelimitedText := GetEnvironmentVariable('OTB_PLUGINS');
    for I := 0 to Env.Count - 1 do AddRoot(List, Env[I]);
  finally
    Env.Free;
  end;
  AddRoot(List, ConfigDir + 'plugins');
  AddRoot(List, BundledPluginDir);
end;

procedure FindPlugins(Roots, Found: TStrings);
var
  I, J: Integer;
  SR: TSearchRec;
  Names: TStringList;
begin
  Names := TStringList.Create;
  try
    for I := 0 to Roots.Count - 1 do
    begin
      Names.Clear;
      if FindFirst(IncludeTrailingPathDelimiter(Roots[I]) + '*', faDirectory, SR) = 0 then
      try
        repeat
          if (SR.Attr and faDirectory <> 0) and (SR.Name <> '.') and (SR.Name <> '..') and
            (SR.Name[1] <> '.') and
            FileExists(IncludeTrailingPathDelimiter(Roots[I]) + SR.Name + PathDelim + 'plugin.lua') then
            Names.Add(SR.Name);
        until FindNext(SR) <> 0;
      finally
        FindClose(SR);
      end;
      Names.Sort;
      for J := 0 to Names.Count - 1 do
        Found.Add(Names[J] + '=' + IncludeTrailingPathDelimiter(Roots[I]) + Names[J]);
    end;
  finally
    Names.Free;
  end;
end;

function DisabledPluginsFile: string;
begin
  Result := ConfigDir + 'plugins.disabled';
end;

function LoadPlugins(H: TLuaHost): string;
var
  L: Plua_State;
  Roots, Found: TStringList;
  I: Integer;
begin
  Result := '';
  L := H.L;
  Roots := TStringList.Create;
  Found := TStringList.Create;
  try
    PluginRoots(Roots);
    FindPlugins(Roots, Found);
    if luaL_loadbufferx(L, PChar(PluginLoaderCode), Length(PluginLoaderCode),
      '=pluginloader', nil) <> LUA_OK then
    begin
      Result := lua_tostring(L, -1);
      lua_pop(L, 1);
      Exit;
    end;
    lua_createtable(L, Roots.Count, 0);
    for I := 0 to Roots.Count - 1 do
    begin
      PushStr(L, Roots[I]);
      lua_rawseti(L, -2, I + 1);
    end;
    lua_createtable(L, Found.Count, 0);
    for I := 0 to Found.Count - 1 do
    begin
      lua_createtable(L, 0, 2);
      PushStr(L, Found.Names[I]);
      lua_setfield(L, -2, 'name');
      PushStr(L, Found.ValueFromIndex[I]);
      lua_setfield(L, -2, 'dir');
      lua_rawseti(L, -2, I + 1);
    end;
    PushStr(L, DisabledPluginsFile);
    PushInt(L, PluginApi);
    // the places looked in: the config folder, then where bundled ones may be
    Found.Clear;
    Found.Add(ExcludeTrailingPathDelimiter(ConfigDir + 'plugins'));
    BundledPluginCandidates(Found);
    lua_createtable(L, Found.Count, 0);
    for I := 0 to Found.Count - 1 do
    begin
      PushStr(L, Found[I]);
      lua_rawseti(L, -2, I + 1);
    end;
    if not H.CallTop(5, Result) then Exit;
    Result := '';
  finally
    Found.Free;
    Roots.Free;
  end;
end;

procedure ShutdownPlugins(H: TLuaHost);
var
  Err: string;
begin
  if (H = nil) or (H.L = nil) then Exit;
  H.RunString('if plugin and plugin._shutdown then plugin._shutdown() end', 'plugins', Err);
end;

end.
