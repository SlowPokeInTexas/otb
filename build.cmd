@echo off
rem Builds otb for 64-bit Windows (x86_64-win64), and optionally its installer.
rem
rem   build.cmd                   build otb.exe and the DLLs beside it
rem   build.cmd clean             rebuild every unit (lazbuild -B)
rem   build.cmd dist              build, then the installer
rem                               dist\otb-<version>-x64.msi (WiX, see below)
rem   build.cmd dist zip          the same, and dist\otb-<version>-win64.zip
rem   build.cmd no-treesitter     skip the tree-sitter grammars
rem   (the words combine: build.cmd clean dist)
rem
rem Needs (see "Windows" in BUILDING.md):
rem   - Lazarus 4.8 with FPC 3.2.4 (fpcupdeluxe, recommended) or Lazarus for
rem     Windows 64-bit. LAZBUILD may name lazbuild.exe (and PCP its config
rem     folder); else C:\fpcupdeluxe, C:\lazarus, or lazbuild on the PATH.
rem   - Git for Windows (bash, git, curl, tar), for the scripts in tools\.
rem   - A 64-bit C compiler: MinGW gcc on the PATH (MSYS2), or Visual Studio's
rem     C++ tools (found with vswhere; their x64 environment is set up here).
rem     CC=gcc or CC=cl picks one.
rem   - for dist: the .NET SDK (dotnet), which fetches WiX 5, the installer
rem     builder, as the local tool dotnet-tools.json names.
rem It builds sqlite3.dll, lua54.dll (Lua 5.4 source from lua.org) and
rem tree-sitter.dll plus plugins\*\grammars\*.dll, then otb.exe.
setlocal enabledelayedexpansion
cd /d "%~dp0"

set "CLEAN="
set "DIST="
set "ZIP="
set "TS=1"
for %%A in (%*) do (
  if /i "%%~A"=="clean" (set "CLEAN=-B"
  ) else if /i "%%~A"=="dist" (set "DIST=1"
  ) else if /i "%%~A"=="zip" (set "ZIP=zip"
  ) else if /i "%%~A"=="no-treesitter" (set "TS="
  ) else (
    echo build.cmd: unknown option %%~A ^(clean, dist, zip, no-treesitter^)
    exit /b 2
  )
)

rem ---- bash: Git for Windows' or MSYS2's, never WSL's (System32\bash.exe)
if not defined BASH (
  for %%G in ("%ProgramFiles%\Git\bin\bash.exe" "C:\git\bin\bash.exe" "C:\msys64\usr\bin\bash.exe") do (
    if not defined BASH if exist "%%~G" set "BASH=%%~G"
  )
)
if not defined BASH (
  for /f "delims=" %%G in ('where git.exe 2^>nul') do (
    if not defined BASH for %%B in ("%%~dpG..\bin\bash.exe" "%%~dpG..\..\bin\bash.exe" "%%~dpG..\usr\bin\bash.exe") do (
      if not defined BASH if exist "%%~fB" set "BASH=%%~fB"
    )
  )
)
if not defined BASH (
  echo build.cmd: no bash: install Git for Windows, or set BASH=path\to\bash.exe
  exit /b 1
)
echo ==^> bash: %BASH%

rem ---- Lazarus
set "LAZOPTS="
if not defined LAZBUILD (
  if exist "C:\fpcupdeluxe\lazarus\lazbuild.exe" (
    set "LAZBUILD=C:\fpcupdeluxe\lazarus\lazbuild.exe"
    if not defined PCP set "PCP=C:\fpcupdeluxe\config_lazarus"
  ) else if exist "C:\lazarus\lazbuild.exe" (
    set "LAZBUILD=C:\lazarus\lazbuild.exe"
  ) else (
    for %%L in (lazbuild.exe) do set "LAZBUILD=%%~$PATH:L"
  )
)
if not defined LAZBUILD (
  echo build.cmd: no lazbuild.exe: install Lazarus, or set LAZBUILD=path\to\lazbuild.exe
  exit /b 1
)
if defined PCP set "LAZOPTS=--pcp=%PCP%"
echo ==^> Lazarus: %LAZBUILD% %LAZOPTS%

set "VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"

rem ---- C compiler: CC, else a 64-bit gcc on the PATH, else MSVC x64. (A
rem      gcc that is not 64-bit, such as the old one FPC puts on the PATH,
rem      is passed over.)
if not defined CC (
  for /f "delims=" %%M in ('gcc -dumpmachine 2^>nul') do (
    echo %%M| findstr /b /i "x86_64" >nul && set "CC=gcc"
  )
)
if not defined CC (
  if exist "!VSWHERE!" (
    for /f "usebackq delims=" %%I in (`"!VSWHERE!" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do (
      set "VSDIR=%%I"
    )
  )
  if defined VSDIR if exist "!VSDIR!\VC\Auxiliary\Build\vcvars64.bat" set "CC=cl"
)
if not defined CC (
  echo build.cmd: no 64-bit C compiler: install MSYS2's MinGW gcc ^(pacman -S mingw-w64-x86_64-gcc^)
  echo           and put its bin folder on the PATH, or Visual Studio's "Desktop development with C++"
  exit /b 1
)
if /i "%CC%"=="cl" (
  where cl.exe >nul 2>nul
  if errorlevel 1 set "NEEDVC=1"
  if "!VSCMD_ARG_TGT_ARCH!" NEQ "x64" set "NEEDVC=1"
  if defined NEEDVC (
    if not defined VSDIR (
      for /f "usebackq delims=" %%I in (`"!VSWHERE!" -latest -products * -property installationPath`) do set "VSDIR=%%I"
    )
    rem (2^>nul: vcvars64 complains when vswhere is not on the PATH, harmlessly)
    call "!VSDIR!\VC\Auxiliary\Build\vcvars64.bat" >nul 2>nul
    if errorlevel 1 (
      echo build.cmd: vcvars64.bat failed
      exit /b 1
    )
  )
)
echo ==^> C compiler: %CC%

rem ---- the C libraries beside otb.exe
echo ==^> SQLite: sqlite3.dll
"%BASH%" tools/build-sqlite.sh
if errorlevel 1 exit /b 1
echo ==^> Lua: lua54.dll
"%BASH%" tools/build-lua.sh
if errorlevel 1 exit /b 1
if defined TS (
  echo ==^> Tree-sitter runtime and grammars
  "%BASH%" tools/build-treesitter.sh
  if errorlevel 1 echo build.cmd: warning: the tree-sitter grammars did not build; otb works without them
) else (
  echo ==^> Tree-sitter: skipped ^(the outline uses ctags or patterns^)
)

rem ---- otb
for /f "delims=" %%G in ('git describe --always --dirty 2^>nul') do set "OTB_GIT=%%G"
echo ==^> Building otb.exe for x86_64-win64, commit %OTB_GIT%
"%LAZBUILD%" %LAZOPTS% --cpu=x86_64 --os=win64 %CLEAN% otb.lpi > lazbuild.log 2>&1
if errorlevel 1 (
  findstr /i /c:"Error:" /c:"Fatal:" lazbuild.log
  echo build.cmd: lazbuild failed; the whole log is in lazbuild.log
  exit /b 1
)
findstr /c:"lines compiled" lazbuild.log
echo ==^> Built otb.exe. Help ^> About shows how it was built.

if defined DIST (
  "%BASH%" tools/make-windows-dist.sh %ZIP%
  if errorlevel 1 exit /b 1
)
endlocal
