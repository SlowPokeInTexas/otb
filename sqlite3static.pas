unit sqlite3static;

{ SQLite, linked into otb statically: no system libsqlite3 is needed or
  used. The SQLite amalgamation (third_party/sqlite/sqlite3.c, public
  domain) is compiled to an object file per target by tools/build-sqlite.sh
  (build.sh runs it; on Windows, build.cmd), into
  third_party/sqlite/obj/<cpu>-<os>/sqlite3.o, which the $L directive below links.

  On Windows it is sqlite3.dll beside otb.exe instead (build.cmd builds it
  from the same source with MinGW gcc), linked when otb loads: linking a
  gcc object into an FPC program there would need the C run-time too.

  Only the calls otb uses are declared, with the names and types of FPC's
  sqlite3dyn unit, so context.pas reads the same either way. }

{$mode objfpc}{$H+}
{$MACRO ON}

interface

uses
  ctypes;

{$IF defined(LINUX) and defined(CPUX86_64)}
  {$L third_party/sqlite/obj/x86_64-linux/sqlite3.o}
{$ELSEIF defined(LINUX) and defined(CPUAARCH64)}
  {$L third_party/sqlite/obj/aarch64-linux/sqlite3.o}
{$ELSEIF defined(WINDOWS)}
  // sqlite3.dll beside otb.exe (see above)
{$ELSE}
  {$FATAL sqlite3static: no SQLite object for this target; add one to tools/build-sqlite.sh and here}
{$ENDIF}

{$IFDEF WINDOWS}
  {$DEFINE SQLEXT := external 'sqlite3.dll'}
{$ELSE}
  {$DEFINE SQLEXT := external}
{$ENDIF}

{$IFDEF UNIX}
  {$LINKLIB c}
  {$LINKLIB m}
  {$LINKLIB pthread}
{$ENDIF}

type
  psqlite3 = Pointer;
  ppsqlite3 = ^psqlite3;
  psqlite3_stmt = Pointer;
  ppsqlite3_stmt = ^psqlite3_stmt;
  sqlite3_destructor_type = procedure(user: Pointer); cdecl;
  sqlite3_int64 = Int64;

const
  SQLITE_OK = 0;
  SQLITE_ROW = 100;
  SQLITE_DONE = 101;
  SQLITE_NULL = 5;
  SQLITE_OPEN_READONLY = $00000001;
  SQLITE_OPEN_READWRITE = $00000002;
  SQLITE_OPEN_CREATE = $00000004;
  SQLITE_TRANSIENT = Pointer(-1);   // SQLite copies the bound text

function sqlite3_open_v2(filename: PChar; ppDb: ppsqlite3; flags: cint; zVfs: PChar): cint; cdecl; SQLEXT;
function sqlite3_close(db: psqlite3): cint; cdecl; SQLEXT;
function sqlite3_busy_timeout(db: psqlite3; ms: cint): cint; cdecl; SQLEXT;
{ calls cb(arg) every nOps steps of a statement; cb = nil stops it }
procedure sqlite3_progress_handler(db: psqlite3; nOps: cint; cb: Pointer; arg: Pointer); cdecl; SQLEXT;
function sqlite3_errmsg(db: psqlite3): PChar; cdecl; SQLEXT;
function sqlite3_exec(db: psqlite3; sql: PChar; callback: Pointer; arg: Pointer;
  errmsg: PPChar): cint; cdecl; SQLEXT;
procedure sqlite3_free(p: Pointer); cdecl; SQLEXT;
function sqlite3_prepare_v2(db: psqlite3; zSql: PChar; nByte: cint; ppStmt: ppsqlite3_stmt;
  pzTail: PPChar): cint; cdecl; SQLEXT;
function sqlite3_finalize(stmt: psqlite3_stmt): cint; cdecl; SQLEXT;
function sqlite3_bind_text(stmt: psqlite3_stmt; idx: cint; value: PChar; n: cint;
  destructor_: sqlite3_destructor_type): cint; cdecl; SQLEXT;
function sqlite3_bind_int64(stmt: psqlite3_stmt; idx: cint; value: sqlite3_int64): cint; cdecl; SQLEXT;
function sqlite3_bind_double(stmt: psqlite3_stmt; idx: cint; value: cdouble): cint; cdecl; SQLEXT;
function sqlite3_bind_parameter_index(stmt: psqlite3_stmt; zName: PChar): cint; cdecl; SQLEXT;
function sqlite3_step(stmt: psqlite3_stmt): cint; cdecl; SQLEXT;
function sqlite3_reset(stmt: psqlite3_stmt): cint; cdecl; SQLEXT;
function sqlite3_clear_bindings(stmt: psqlite3_stmt): cint; cdecl; SQLEXT;
function sqlite3_column_text(stmt: psqlite3_stmt; iCol: cint): PChar; cdecl; SQLEXT;
function sqlite3_column_int64(stmt: psqlite3_stmt; iCol: cint): sqlite3_int64; cdecl; SQLEXT;
function sqlite3_column_double(stmt: psqlite3_stmt; iCol: cint): cdouble; cdecl; SQLEXT;
function sqlite3_column_type(stmt: psqlite3_stmt; iCol: cint): cint; cdecl; SQLEXT;
function sqlite3_libversion: PChar; cdecl; SQLEXT;

implementation

end.
