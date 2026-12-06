unit luahost;

{ Lua engine for the editor.

  * Pascal functions are exposed to Lua through one cdecl dispatcher, so
    Pascal exceptions never unwind through Lua (and Lua errors never longjmp
    through Pascal frames). An API function signals an error by raising an
    exception; the dispatcher turns it into a sentinel return value which
    a small Lua prelude converts into a proper Lua error().

  * User commands are files <scriptdir>/commands/<name>.lua, or functions
    given to app.define(name, fn). Files are compiled on first use and
    cached; a cached chunk is recompiled when the file changes on disk.
    A user command replaces the built-in Pascal command of the same name;
    cmd.<name>() always runs the built-in. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, lua54;

type
  TLuaApiFunc = function(L: Plua_State): Integer;

  { TLuaHost }

  TLuaHost = class
  private
    FL: Plua_State;
    FFuncs: array of TLuaApiFunc;
    FCache: TStringList;   // command name -> TCacheEntry
    FScriptDirs: TStringList;
    procedure ClearCache;
  public
    { calls the function below NArgs arguments on the stack; False and Err
      when it raised }
    function CallTop(NArgs: Integer; out Err: string): Boolean;
    { the same, leaving NResults results on the stack when it went well
      (nothing when it raised) }
    function CallTopN(NArgs, NResults: Integer; out Err: string): Boolean;
    constructor Create;
    destructor Destroy; override;
    procedure Open;
    procedure Close;
    procedure RegisterFunc(const ATable, AName: string; F: TLuaApiFunc);
    function FinishRegistration(out Err: string): Boolean;
    function RunFile(const FileName: string; out Err: string): Boolean;
    function RunString(const Code, ChunkName: string; out Err: string): Boolean;
    function FindScript(const RelName: string): string;
    function FindCommandFile(const Name: string): string;
    function CommandExists(const Name: string): Boolean;
    function RunCommand(const Name: string; out Err: string): Boolean;
    procedure ListCommands(List: TStringList);
    property L: Plua_State read FL;
    property ScriptDirs: TStringList read FScriptDirs;
  end;

{ helpers for API functions - all raise exceptions on bad arguments }
function ArgCount(L: Plua_State): Integer;
function ArgInt(L: Plua_State; I: Integer): Int64;
function OptInt(L: Plua_State; I: Integer; Def: Int64): Int64;
function ArgStr(L: Plua_State; I: Integer): string;
function OptStr(L: Plua_State; I: Integer; const Def: string): string;
function ArgBool(L: Plua_State; I: Integer): Boolean;
function ArgIsNil(L: Plua_State; I: Integer): Boolean;
function TableStr(L: Plua_State; I: Integer; const Field, Def: string): string;
function TableBool(L: Plua_State; I: Integer; const Field: string; Def: Boolean): Boolean;
procedure PushStr(L: Plua_State; const S: string);
procedure PushInt(L: Plua_State; N: Int64);
procedure PushBool(L: Plua_State; B: Boolean);

var
  ErrorSentinel: Integer = 0;

implementation

type
  TCacheEntry = class
    Ref: Integer;
    FileName: string;
    Age: LongInt;
  end;

var
  CurrentHost: TLuaHost = nil;

const
  Prelude =
    'local SENT, dirs = ...'#10 +
    'local pack, unpack = table.pack, table.unpack'#10 +
    'local function wrap(f)'#10 +
    '  return function(...)'#10 +
    '    local r = pack(f(...))'#10 +
    '    if r.n >= 1 and r[1] == SENT then error(r[2], 2) end'#10 +
    '    return unpack(r, 1, r.n)'#10 +
    '  end'#10 +
    'end'#10 +
    'for _, name in ipairs({"ed","buf","win","ui","app","lang","gutter","project","messages","fold","outline","settings","view"}) do'#10 +
    '  local mod = _G[name]'#10 +
    '  if mod then for k, f in pairs(mod) do mod[k] = wrap(f) end end'#10 +
    'end'#10 +
    'local p = {}'#10 +
    'for _, d in ipairs(dirs) do'#10 +
    '  p[#p+1] = d .. "/lib/?.lua"'#10 +
    '  p[#p+1] = d .. "/?.lua"'#10 +
    'end'#10 +
    'package.path = table.concat(p, ";") .. ";" .. package.path'#10 +
    // print() goes to the message pane's Console tab (and stdout)
    'local oprint, madd = print, messages.add'#10 +
    'function print(...)'#10 +
    '  local t = pack(...)'#10 +
    '  for i = 1, t.n do t[i] = tostring(t[i]) end'#10 +
    '  madd("console", table.concat(t, "\t", 1, t.n))'#10 +
    '  return oprint(...)'#10 +
    'end'#10 +
    // buf.with(id, fn, ...) / win.with(view, fn, ...): run fn with commands
    // and ed.* working on that buffer / view; returns fn's results
    'local untarget = app._untarget'#10 +
    'local function with(push, target, fn, ...)'#10 +
    '  if type(fn) ~= "function" then error("bad argument #2 (function expected)", 3) end'#10 +
    '  push(target)'#10 +
    '  local r = pack(pcall(fn, ...))'#10 +
    '  untarget()'#10 +
    '  if not r[1] then error(r[2], 0) end'#10 +
    '  return unpack(r, 2, r.n)'#10 +
    'end'#10 +
    'local bt, wt = buf._target, win._target'#10 +
    'buf._target, win._target, app._untarget = nil, nil, nil'#10 +
    'function buf.with(id, fn, ...) return with(bt, id, fn, ...) end'#10 +
    'function win.with(v, fn, ...) return with(wt, v, fn, ...) end'#10 +
    // commands defined from Lua: app.define(name, fn) (nil fn removes it)
    'local defined = {}'#10 +
    'debug.getregistry().otb_defined = defined'#10 +
    'function app.define(name, fn)'#10 +
    '  if type(name) ~= "string" then error("bad argument #1 (string expected)", 2) end'#10 +
    '  if fn ~= nil and type(fn) ~= "function" then error("bad argument #2 (function expected)", 2) end'#10 +
    '  defined[name] = fn'#10 +
    'end'#10 +
    // cmd.<name>() runs the built-in Pascal command
    'local builtin, has = app.builtin, app.has_builtin'#10 +
    'cmd = setmetatable({}, { __index = function(t, k)'#10 +
    '  if type(k) == "string" and has(k) then'#10 +
    '    local f = function() return builtin(k) end'#10 +
    '    rawset(t, k, f)'#10 +
    '    return f'#10 +
    '  end'#10 +
    'end })'#10;

{ argument helpers }

function ArgCount(L: Plua_State): Integer;
begin
  Result := lua_gettop(L);
end;

function TypeName(L: Plua_State; I: Integer): string;
begin
  case lua_type(L, I) of
    LUA_TNONE: Result := 'no value';
    LUA_TNIL: Result := 'nil';
    LUA_TBOOLEAN: Result := 'boolean';
    LUA_TNUMBER: Result := 'number';
    LUA_TSTRING: Result := 'string';
    LUA_TTABLE: Result := 'table';
    LUA_TFUNCTION: Result := 'function';
  else
    Result := 'userdata';
  end;
end;

function ArgInt(L: Plua_State; I: Integer): Int64;
var
  IsNum: Integer;
begin
  IsNum := 0;
  Result := lua_tointegerx(L, I, @IsNum);
  if IsNum = 0 then
    raise Exception.CreateFmt('bad argument #%d (integer expected, got %s)',
      [I, TypeName(L, I)]);
end;

function OptInt(L: Plua_State; I: Integer; Def: Int64): Int64;
begin
  if lua_isnoneornil(L, I) then Result := Def else Result := ArgInt(L, I);
end;

function ArgStr(L: Plua_State; I: Integer): string;
begin
  if not (lua_type(L, I) in [LUA_TSTRING, LUA_TNUMBER]) then
    raise Exception.CreateFmt('bad argument #%d (string expected, got %s)',
      [I, TypeName(L, I)]);
  Result := lua_tostring(L, I);
end;

function OptStr(L: Plua_State; I: Integer; const Def: string): string;
begin
  if lua_isnoneornil(L, I) then Result := Def else Result := ArgStr(L, I);
end;

function ArgBool(L: Plua_State; I: Integer): Boolean;
begin
  Result := lua_toboolean(L, I) <> 0;
end;

function ArgIsNil(L: Plua_State; I: Integer): Boolean;
begin
  Result := lua_isnoneornil(L, I);
end;

function TableStr(L: Plua_State; I: Integer; const Field, Def: string): string;
begin
  Result := Def;
  if lua_type(L, I) <> LUA_TTABLE then Exit;
  lua_getfield(L, I, PChar(Field));
  if lua_type(L, -1) in [LUA_TSTRING, LUA_TNUMBER] then
    Result := lua_tostring(L, -1);
  lua_pop(L, 1);
end;

function TableBool(L: Plua_State; I: Integer; const Field: string; Def: Boolean): Boolean;
begin
  Result := Def;
  if lua_type(L, I) <> LUA_TTABLE then Exit;
  lua_getfield(L, I, PChar(Field));
  if not lua_isnoneornil(L, -1) then
    Result := lua_toboolean(L, -1) <> 0;
  lua_pop(L, 1);
end;

procedure PushStr(L: Plua_State; const S: string);
begin
  lua_pushstring(L, S);
end;

procedure PushInt(L: Plua_State; N: Int64);
begin
  lua_pushinteger(L, N);
end;

procedure PushBool(L: Plua_State; B: Boolean);
begin
  lua_pushboolean(L, Ord(B));
end;

{ C callbacks }

function LuaDispatch(L: Plua_State): Integer; cdecl;
var
  Idx: Integer;
  Msg: string;
begin
  Idx := lua_tointegerx(L, lua_upvalueindex(1), nil);
  try
    Result := CurrentHost.FFuncs[Idx](L);
  except
    on E: Exception do
    begin
      if GetEnvironmentVariable('OTB_KEYLOG') <> '' then
        DumpExceptionBackTrace(StdErr);
      Msg := E.Message;
      lua_settop(L, 0);
      lua_pushlightuserdata(L, @ErrorSentinel);
      lua_pushstring(L, Msg);
      Result := 2;
    end;
  end;
end;

function MsgHandler(L: Plua_State): Integer; cdecl;
var
  Msg: PChar;
begin
  Msg := lua_tolstring(L, 1, nil);
  if Msg = nil then Msg := '(error object is not a string)';
  luaL_traceback(L, L, Msg, 1);
  Result := 1;
end;

{ TLuaHost }

constructor TLuaHost.Create;
begin
  FCache := TStringList.Create;
  FCache.Sorted := True;
  FCache.OwnsObjects := True;
  FScriptDirs := TStringList.Create;
  CurrentHost := Self;
end;

destructor TLuaHost.Destroy;
begin
  Close;
  FCache.Free;
  FScriptDirs.Free;
  if CurrentHost = Self then CurrentHost := nil;
  inherited Destroy;
end;

procedure TLuaHost.Open;
begin
  Close;
  FL := luaL_newstate;
  if FL = nil then raise Exception.Create('Cannot create Lua state');
  luaL_openlibs(FL);
  SetLength(FFuncs, 0);
end;

procedure TLuaHost.Close;
begin
  ClearCache;
  if FL <> nil then
  begin
    lua_close(FL);
    FL := nil;
  end;
end;

procedure TLuaHost.ClearCache;
begin
  // registry refs die with the state; just forget them
  FCache.Clear;
end;

procedure TLuaHost.RegisterFunc(const ATable, AName: string; F: TLuaApiFunc);
var
  Idx: Integer;
begin
  Idx := Length(FFuncs);
  SetLength(FFuncs, Idx + 1);
  FFuncs[Idx] := F;
  if lua_getglobal(FL, PChar(ATable)) <> LUA_TTABLE then
  begin
    lua_pop(FL, 1);
    lua_newtable(FL);
    lua_pushvalue(FL, -1);
    lua_setglobal(FL, PChar(ATable));
  end;
  lua_pushinteger(FL, Idx);
  lua_pushcclosure(FL, @LuaDispatch, 1);
  lua_setfield(FL, -2, PChar(AName));
  lua_pop(FL, 1);
end;

function TLuaHost.CallTop(NArgs: Integer; out Err: string): Boolean;
var
  Base: Integer;
begin
  // stack: ... func args  ->  insert message handler below func
  Base := lua_gettop(FL) - NArgs;
  lua_pushcclosure(FL, @MsgHandler, 0);
  lua_insert(FL, Base);
  Result := lua_pcall(FL, NArgs, 0, Base) = LUA_OK;
  if Result then
    Err := ''
  else
  begin
    Err := lua_tostring(FL, -1);
    lua_pop(FL, 1);
  end;
  lua_settop(FL, Base - 1);
end;

function TLuaHost.CallTopN(NArgs, NResults: Integer; out Err: string): Boolean;
var
  Base: Integer;
begin
  Base := lua_gettop(FL) - NArgs;
  lua_pushcclosure(FL, @MsgHandler, 0);
  lua_insert(FL, Base);
  Result := lua_pcall(FL, NArgs, NResults, Base) = LUA_OK;
  if Result then
  begin
    Err := '';
    lua_remove(FL, Base);   // the handler; the results stay
  end
  else
  begin
    Err := lua_tostring(FL, -1);
    lua_settop(FL, Base - 1);
  end;
end;

function TLuaHost.FinishRegistration(out Err: string): Boolean;
var
  I: Integer;
begin
  Result := luaL_loadbufferx(FL, PChar(Prelude), Length(Prelude), '=prelude', nil) = LUA_OK;
  if not Result then
  begin
    Err := lua_tostring(FL, -1);
    lua_pop(FL, 1);
    Exit;
  end;
  lua_pushlightuserdata(FL, @ErrorSentinel);
  lua_createtable(FL, FScriptDirs.Count, 0);
  for I := 0 to FScriptDirs.Count - 1 do
  begin
    lua_pushstring(FL, FScriptDirs[I]);
    lua_rawseti(FL, -2, I + 1);
  end;
  Result := CallTop(2, Err);
end;

function TLuaHost.RunFile(const FileName: string; out Err: string): Boolean;
begin
  Result := luaL_loadfilex(FL, PChar(FileName), nil) = LUA_OK;
  if not Result then
  begin
    Err := lua_tostring(FL, -1);
    lua_pop(FL, 1);
    Exit;
  end;
  Result := CallTop(0, Err);
end;

function TLuaHost.RunString(const Code, ChunkName: string; out Err: string): Boolean;
begin
  Result := luaL_loadbufferx(FL, PChar(Code), Length(Code), PChar('=' + ChunkName), nil) = LUA_OK;
  if not Result then
  begin
    Err := lua_tostring(FL, -1);
    lua_pop(FL, 1);
    Exit;
  end;
  Result := CallTop(0, Err);
end;

function TLuaHost.FindScript(const RelName: string): string;
var
  I: Integer;
begin
  for I := 0 to FScriptDirs.Count - 1 do
  begin
    Result := IncludeTrailingPathDelimiter(FScriptDirs[I]) + RelName;
    if FileExists(Result) then Exit;
  end;
  Result := '';
end;

function TLuaHost.FindCommandFile(const Name: string): string;
begin
  if (Name = '') or (Pos('/', Name) > 0) or (Pos('\', Name) > 0) or (Pos('..', Name) > 0) then
    Exit('');
  Result := FindScript('commands' + PathDelim + Name + '.lua');
end;

{ pushes the function app.define gave for Name; False (nothing pushed) if none }
function PushDefined(L: Plua_State; const Name: string): Boolean;
begin
  Result := False;
  if L = nil then Exit;
  if lua_getfield(L, LUA_REGISTRYINDEX, 'otb_defined') = LUA_TTABLE then
  begin
    if lua_getfield(L, -1, PChar(Name)) = LUA_TFUNCTION then
    begin
      lua_remove(L, -2);
      Exit(True);
    end;
    lua_pop(L, 1);
  end;
  lua_pop(L, 1);
end;

function TLuaHost.CommandExists(const Name: string): Boolean;
begin
  Result := PushDefined(FL, Name);
  if Result then
    lua_pop(FL, 1)
  else
    Result := FindCommandFile(Name) <> '';
end;

function TLuaHost.RunCommand(const Name: string; out Err: string): Boolean;
var
  FN: string;
  Idx: Integer;
  E: TCacheEntry;
  Age: LongInt;
begin
  if PushDefined(FL, Name) then
    Exit(CallTop(0, Err));
  FN := FindCommandFile(Name);
  if FN = '' then
  begin
    Err := Format('No such command "%s" (commands/%s.lua not found)', [Name, Name]);
    Exit(False);
  end;
  Age := FileAge(FN);
  Idx := FCache.IndexOf(Name);
  if Idx >= 0 then
  begin
    E := TCacheEntry(FCache.Objects[Idx]);
    if (E.FileName <> FN) or (E.Age <> Age) then
    begin
      luaL_unref(FL, LUA_REGISTRYINDEX, E.Ref);
      FCache.Delete(Idx);
      Idx := -1;
    end;
  end;
  if Idx < 0 then
  begin
    if luaL_loadfilex(FL, PChar(FN), nil) <> LUA_OK then
    begin
      Err := lua_tostring(FL, -1);
      lua_pop(FL, 1);
      Exit(False);
    end;
    E := TCacheEntry.Create;
    E.Ref := luaL_ref(FL, LUA_REGISTRYINDEX);
    E.FileName := FN;
    E.Age := Age;
    FCache.AddObject(Name, E);
  end;
  lua_rawgeti(FL, LUA_REGISTRYINDEX, E.Ref);
  Result := CallTop(0, Err);
end;

procedure TLuaHost.ListCommands(List: TStringList);
var
  I: Integer;
  SR: TSearchRec;
  N: string;
begin
  List.Clear;
  List.Sorted := True;
  List.Duplicates := dupIgnore;
  if (FL <> nil) and (lua_getfield(FL, LUA_REGISTRYINDEX, 'otb_defined') = LUA_TTABLE) then
  begin
    lua_pushnil(FL);
    while lua_next(FL, -2) <> 0 do
    begin
      if lua_type(FL, -2) = LUA_TSTRING then List.Add(lua_tostring(FL, -2));
      lua_pop(FL, 1);
    end;
  end;
  if FL <> nil then lua_pop(FL, 1);
  for I := 0 to FScriptDirs.Count - 1 do
    if FindFirst(IncludeTrailingPathDelimiter(FScriptDirs[I]) + 'commands' +
       PathDelim + '*.lua', faAnyFile, SR) = 0 then
    begin
      repeat
        N := ChangeFileExt(SR.Name, '');
        List.Add(N);
      until FindNext(SR) <> 0;
      FindClose(SR);
    end;
end;

end.
