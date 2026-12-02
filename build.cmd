@echo off
rem Builds otb on Windows.  NOT TESTED YET: a first version to add to and
rem test on a Windows machine (see "Windows (untested)" in BUILDING.md).
rem
rem   build.cmd           build
rem   build.cmd clean     rebuild every unit (lazbuild -B)
rem
rem Needs:
rem   - Lazarus for Windows (64-bit; it bundles FPC). LAZBUILD may name its
rem     lazbuild.exe; else C:\lazarus\lazbuild.exe or lazbuild on the PATH.
rem   - MinGW gcc for SQLite (MSYS2: pacman -S mingw-w64-x86_64-gcc, then
rem     C:\msys64\mingw64\bin on the PATH). It builds sqlite3.dll beside
rem     otb.exe from third_party\sqlite\sqlite3.c.
rem   - lua54.dll (Lua 5.4, 64-bit) beside otb.exe, to run it.
rem   - Optional: bash from MSYS2 for the tree-sitter grammars
rem     (tools/build-treesitter.sh); without them the outline uses patterns.
setlocal enabledelayedexpansion
cd /d "%~dp0"

rem ---- Lazarus
if not defined LAZBUILD (
  if exist "C:\lazarus\lazbuild.exe" (
    set "LAZBUILD=C:\lazarus\lazbuild.exe"
  ) else (
    for %%L in (lazbuild.exe) do set "LAZBUILD=%%~$PATH:L"
  )
)
if not defined LAZBUILD (
  echo build.cmd: no lazbuild.exe: install Lazarus, or set LAZBUILD=path\to\lazbuild.exe
  exit /b 1
)
echo ==^> Lazarus: %LAZBUILD%

rem ---- SQLite: sqlite3.dll beside otb.exe
set "CC=gcc"
where %CC% >nul 2>nul
if errorlevel 1 (
  echo build.cmd: no gcc: install MSYS2's MinGW gcc and put C:\msys64\mingw64\bin on the PATH
  exit /b 1
)
set "NEED_SQLITE=1"
if exist sqlite3.dll (
  for %%A in (sqlite3.dll) do for %%B in (third_party\sqlite\sqlite3.c) do (
    rem rebuild only when the source is newer (by date stamp)
    if "%%~tA" GEQ "%%~tB" set "NEED_SQLITE=0"
  )
)
if "%NEED_SQLITE%"=="1" (
  echo ==^> SQLite: sqlite3.dll
  %CC% -O2 -DSQLITE_THREADSAFE=1 -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_DEFAULT_WAL_SYNCHRONOUS=1 -shared -o sqlite3.dll third_party\sqlite\sqlite3.c
  if errorlevel 1 exit /b 1
) else (
  echo ==^> SQLite: sqlite3.dll is up to date
)

rem ---- tree-sitter grammars (optional, needs MSYS2 bash and git)
where bash >nul 2>nul
if errorlevel 1 (
  echo ==^> Tree-sitter: skipped ^(no bash; the outline uses patterns^)
) else (
  echo ==^> Tree-sitter runtime and grammars
  bash tools/build-treesitter.sh
  if errorlevel 1 echo build.cmd: warning: the tree-sitter grammars did not build; otb works without them
)

rem ---- otb
echo ==^> Building otb
set "B="
if /i "%~1"=="clean" set "B=-B"
"%LAZBUILD%" %B% otb.lpi
if errorlevel 1 exit /b 1

if not exist lua54.dll echo build.cmd: note: put lua54.dll ^(Lua 5.4, 64-bit^) beside otb.exe before running it
echo ==^> Built otb.exe. Help ^> About shows how it was built.
endlocal
