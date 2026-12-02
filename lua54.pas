unit lua54;

{ Minimal Lua 5.4 binding - only what the editor host needs. }

{$mode objfpc}{$H+}

interface

const
{$IFDEF WINDOWS}
  LuaLib = 'lua54.dll';
{$ELSE}
  {$IFDEF DARWIN}
  LuaLib = 'liblua.5.4.dylib';
  {$ELSE}
  LuaLib = 'lua-5.4';   // links liblua-5.4.so
  {$ENDIF}
{$ENDIF}

  LUA_OK        = 0;
  LUA_YIELD     = 1;
  LUA_ERRRUN    = 2;
  LUA_ERRSYNTAX = 3;
  LUA_ERRMEM    = 4;
  LUA_ERRERR    = 5;
  LUA_ERRFILE   = 6;

  LUA_MULTRET = -1;

  LUAI_MAXSTACK     = 1000000;
  LUA_REGISTRYINDEX = -LUAI_MAXSTACK - 1000;

  LUA_TNONE          = -1;
  LUA_TNIL           = 0;
  LUA_TBOOLEAN       = 1;
  LUA_TLIGHTUSERDATA = 2;
  LUA_TNUMBER        = 3;
  LUA_TSTRING        = 4;
  LUA_TTABLE         = 5;
  LUA_TFUNCTION      = 6;

  LUA_NOREF  = -2;
  LUA_REFNIL = -1;

type
  Plua_State = Pointer;
  lua_Integer = Int64;
  lua_Number = Double;
  lua_KContext = PtrInt;
  lua_CFunction = function(L: Plua_State): Integer; cdecl;
  lua_KFunction = function(L: Plua_State; status: Integer; ctx: lua_KContext): Integer; cdecl;

function luaL_newstate: Plua_State; cdecl; external LuaLib;
procedure luaL_openlibs(L: Plua_State); cdecl; external LuaLib;
procedure lua_close(L: Plua_State); cdecl; external LuaLib;

function luaL_loadfilex(L: Plua_State; filename, mode: PChar): Integer; cdecl; external LuaLib;
function luaL_loadbufferx(L: Plua_State; buff: PChar; sz: SizeUInt; name, mode: PChar): Integer; cdecl; external LuaLib;
function lua_pcallk(L: Plua_State; nargs, nresults, errfunc: Integer; ctx: lua_KContext; k: lua_KFunction): Integer; cdecl; external LuaLib;
procedure luaL_traceback(L, L1: Plua_State; msg: PChar; level: Integer); cdecl; external LuaLib;

function lua_gettop(L: Plua_State): Integer; cdecl; external LuaLib;
procedure lua_settop(L: Plua_State; idx: Integer); cdecl; external LuaLib;
procedure lua_pushvalue(L: Plua_State; idx: Integer); cdecl; external LuaLib;
procedure lua_rotate(L: Plua_State; idx, n: Integer); cdecl; external LuaLib;

function lua_type(L: Plua_State; idx: Integer): Integer; cdecl; external LuaLib;
function lua_tonumberx(L: Plua_State; idx: Integer; isnum: PInteger): lua_Number; cdecl; external LuaLib;
function lua_tointegerx(L: Plua_State; idx: Integer; isnum: PInteger): lua_Integer; cdecl; external LuaLib;
function lua_toboolean(L: Plua_State; idx: Integer): Integer; cdecl; external LuaLib;
function lua_isinteger(L: Plua_State; idx: Integer): Integer; cdecl; external LuaLib;
function lua_tolstring(L: Plua_State; idx: Integer; len: PSizeUInt): PChar; cdecl; external LuaLib;
function lua_touserdata(L: Plua_State; idx: Integer): Pointer; cdecl; external LuaLib;
function lua_rawlen(L: Plua_State; idx: Integer): UInt64; cdecl; external LuaLib;

procedure lua_pushnil(L: Plua_State); cdecl; external LuaLib;
procedure lua_pushinteger(L: Plua_State; n: lua_Integer); cdecl; external LuaLib;
procedure lua_pushnumber(L: Plua_State; n: lua_Number); cdecl; external LuaLib;
function lua_pushlstring(L: Plua_State; s: PChar; len: SizeUInt): PChar; cdecl; external LuaLib;
procedure lua_pushcclosure(L: Plua_State; fn: lua_CFunction; n: Integer); cdecl; external LuaLib;
procedure lua_pushboolean(L: Plua_State; b: Integer); cdecl; external LuaLib;
procedure lua_pushlightuserdata(L: Plua_State; p: Pointer); cdecl; external LuaLib;

function lua_getglobal(L: Plua_State; name: PChar): Integer; cdecl; external LuaLib;
function lua_getfield(L: Plua_State; idx: Integer; k: PChar): Integer; cdecl; external LuaLib;
function lua_rawgeti(L: Plua_State; idx: Integer; n: lua_Integer): Integer; cdecl; external LuaLib;
procedure lua_createtable(L: Plua_State; narr, nrec: Integer); cdecl; external LuaLib;
procedure lua_setglobal(L: Plua_State; name: PChar); cdecl; external LuaLib;
procedure lua_setfield(L: Plua_State; idx: Integer; k: PChar); cdecl; external LuaLib;
procedure lua_rawseti(L: Plua_State; idx: Integer; n: lua_Integer); cdecl; external LuaLib;
function lua_next(L: Plua_State; idx: Integer): Integer; cdecl; external LuaLib;

function luaL_ref(L: Plua_State; t: Integer): Integer; cdecl; external LuaLib;
procedure luaL_unref(L: Plua_State; t, ref: Integer); cdecl; external LuaLib;

{ macro equivalents }
function lua_upvalueindex(i: Integer): Integer; inline;
procedure lua_pop(L: Plua_State; n: Integer); inline;
procedure lua_newtable(L: Plua_State); inline;
procedure lua_insert(L: Plua_State; idx: Integer); inline;
procedure lua_remove(L: Plua_State; idx: Integer); inline;
function lua_pcall(L: Plua_State; nargs, nresults, errfunc: Integer): Integer; inline;
function lua_isnoneornil(L: Plua_State; idx: Integer): Boolean; inline;
procedure lua_pushstring(L: Plua_State; const s: AnsiString);
function lua_tostring(L: Plua_State; idx: Integer): AnsiString;

implementation

function lua_upvalueindex(i: Integer): Integer;
begin
  Result := LUA_REGISTRYINDEX - i;
end;

procedure lua_pop(L: Plua_State; n: Integer);
begin
  lua_settop(L, -n - 1);
end;

procedure lua_newtable(L: Plua_State);
begin
  lua_createtable(L, 0, 0);
end;

procedure lua_insert(L: Plua_State; idx: Integer);
begin
  lua_rotate(L, idx, 1);
end;

procedure lua_remove(L: Plua_State; idx: Integer);
begin
  lua_rotate(L, idx, -1);
  lua_pop(L, 1);
end;

function lua_pcall(L: Plua_State; nargs, nresults, errfunc: Integer): Integer;
begin
  Result := lua_pcallk(L, nargs, nresults, errfunc, 0, nil);
end;

function lua_isnoneornil(L: Plua_State; idx: Integer): Boolean;
begin
  Result := lua_type(L, idx) <= LUA_TNIL;
end;

procedure lua_pushstring(L: Plua_State; const s: AnsiString);
begin
  lua_pushlstring(L, PChar(s), Length(s));
end;

function lua_tostring(L: Plua_State; idx: Integer): AnsiString;
var
  P: PChar;
  Len: SizeUInt;
begin
  Len := 0;
  P := lua_tolstring(L, idx, @Len);
  if P = nil then
    Result := ''
  else
    SetString(Result, P, Len);
end;

end.
