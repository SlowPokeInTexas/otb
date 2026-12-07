unit extdeps;

{ The external programs otb runs, and telling the user about missing ones.

  - Universal Ctags: tags (go to definition, symbol search, tags-first
    searches) and the outline of languages with no tree-sitter grammar.
  - a terminal (Linux / Unix): the shell command.
  - git: the vcs_* commands (no menu for now, so it is listed but never
    reported by itself).
  - a language server per language (the languages' lsp lists, from the
    plugins): go to definition, references, hover, errors as you type.

  Each comes with how to install it here: the package manager command for
  the Linux distribution (from /etc/os-release), Homebrew on macOS, winget
  on Windows, or the tool's own installer (npm, pip, go, rustup).

  When they are reported (never when otb runs a script, --run):
  - at the first start (ConfigDir/external records it): a missing ctags or
    terminal;
  - the first time a file of a language is opened with none of its servers
    installed (and the lsp option on), once per language.
  Help > External Programs (external_programs) lists them all, found or not. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, languages;

type
  TExtProgram = record
    Key: string;            // 'ctags', 'terminal', 'git', 'lsp:<language id>'
    Name: string;           // "Universal Ctags", "Go language server"
    Purpose: string;        // what it is for, one line
    Commands: array of string;   // the programs looked for (any one will do)
    Found: string;          // where the first one found is ('' none)
    Problem: string;        // '' when usable; else why not ("missing", ...)
    Install: string;        // the command that installs it here ('' none)
    Notes: array of string; // further lines (other ways, a web page)
  end;
  TExtPrograms = array of TExtProgram;

{ the terminal the shell command starts ('' when there is none): $TERMINAL,
  x-terminal-emulator, then the common ones }
function FindTerminal: string;
{ the program of the ctags command (its first word) }
function CtagsProgram: string;
{ the ctags command's program is installed (on the PATH, or where it says) }
function CtagsFound: Boolean;
{ every external program, looked for now }
function ExternalPrograms: TExtPrograms;
{ Help > External Programs }
procedure ShowExternalPrograms;
{ at start-up (not when running a script): the first time, a dialog for a
  missing ctags or terminal; and from now on, a dialog the first time a
  language with no server installed is opened }
procedure MaybeCheckExternal;
{ lsp.pas: Lang's files have no server (none of its commands is installed) }
procedure NoteServerMissing(Lang: TLanguage);

implementation

uses
  Process, FileUtil, LazFileUtils, Forms, Controls, ExtCtrls, Clipbrd,
  otbdlg, commands, cmdbrief, cmdextra, taggen, lspclient, lsp;

{ again: compiling the units above can reset it (a uses cycle) }
{$WARN 5024 OFF}

const
  CtagsUrl = 'https://github.com/universal-ctags/ctags';
  Terminals: array[0..8] of string = ('x-terminal-emulator', 'konsole',
    'gnome-terminal', 'ptyxis', 'xfce4-terminal', 'kitty', 'alacritty', 'foot',
    'wezterm');

{ ---- this system ---- }

type
  TOsFamily = (ofDebian, ofFedora, ofArch, ofSuse, ofAlpine, ofOtherLinux, ofMac, ofWindows);

var
  FamilyKnown: Boolean = False;
  Family: TOsFamily = ofOtherLinux;
  SystemName: string = '';

{$IFDEF LINUX}
{ a value from /etc/os-release, '' when not there }
function OsRelease(const Key: string): string;
var
  L: TStringList;
  I: Integer;
begin
  Result := '';
  if not FileExists('/etc/os-release') then Exit;
  L := TStringList.Create;
  try
    try
      L.LoadFromFile('/etc/os-release');
    except
      Exit;
    end;
    for I := 0 to L.Count - 1 do
      if Copy(L[I], 1, Length(Key) + 1) = Key + '=' then
      begin
        Result := Copy(L[I], Length(Key) + 2, MaxInt);
        if (Length(Result) >= 2) and (Result[1] in ['"', '''']) then
          Result := Copy(Result, 2, Length(Result) - 2);
        Exit;
      end;
  finally
    L.Free;
  end;
end;
{$ENDIF}

procedure KnowSystem;
{$IFDEF LINUX}
var
  Ids: string;

  function IsOs(const Names: array of string): Boolean;
  var
    N: string;
  begin
    for N in Names do
      if Pos(' ' + N + ' ', Ids) > 0 then Exit(True);
    Result := False;
  end;
{$ENDIF}
begin
  if FamilyKnown then Exit;
  FamilyKnown := True;
  {$IFDEF WINDOWS}
  Family := ofWindows;
  SystemName := 'Windows';
  {$ENDIF}
  {$IFDEF DARWIN}
  Family := ofMac;
  SystemName := 'macOS';
  {$ENDIF}
  {$IFDEF LINUX}
  SystemName := OsRelease('PRETTY_NAME');
  if SystemName = '' then SystemName := 'Linux';
  Ids := ' ' + LowerCase(OsRelease('ID') + ' ' + OsRelease('ID_LIKE')) + ' ';
  if IsOs(['debian', 'ubuntu']) then Family := ofDebian
  else if IsOs(['fedora', 'rhel', 'centos']) then Family := ofFedora
  else if IsOs(['arch']) then Family := ofArch
  else if IsOs(['suse', 'opensuse']) then Family := ofSuse
  else if IsOs(['alpine']) then Family := ofAlpine
  else Family := ofOtherLinux;
  {$ENDIF}
end;

{ the package command for this system, from the package names
  (Debian, Fedora, Arch, SUSE, Alpine, Homebrew, winget); '' = none }
function Pkg(const Deb, Fed, Arch, Suse, Alp, Brew, Win: string): string;
  function Cmd(const Prefix, Name: string): string;
  begin
    if Name = '' then Result := '' else Result := Prefix + Name;
  end;
begin
  KnowSystem;
  case Family of
    ofDebian: Result := Cmd('sudo apt install ', Deb);
    ofFedora: Result := Cmd('sudo dnf install ', Fed);
    ofArch: Result := Cmd('sudo pacman -S ', Arch);
    ofSuse: Result := Cmd('sudo zypper install ', Suse);
    ofAlpine: Result := Cmd('sudo apk add ', Alp);
    ofMac: Result := Cmd('brew install ', Brew);
    ofWindows: Result := Cmd('winget install ', Win);
  else
    Result := '';
  end;
end;

procedure AddNote(var P: TExtProgram; const S: string);
begin
  SetLength(P.Notes, Length(P.Notes) + 1);
  P.Notes[High(P.Notes)] := S;
end;

{ ---- looking for them ---- }

function FindTerminal: string;
var
  T: string;
begin
  Result := '';
  {$IFDEF UNIX}
  T := Trim(GetEnvironmentVariable('TERMINAL'));
  if T <> '' then
  begin
    Result := FindProgram(T);
    if Result <> '' then Exit;
  end;
  for T in Terminals do
  begin
    Result := FindProgram(T);
    if Result <> '' then Exit;
  end;
  Result := FindProgram('xterm');
  {$ENDIF}
end;

{ the program of the ctags command (its first word) }
function CtagsProgram: string;
var
  S: string;
  P: Integer;
begin
  S := Trim(CtagsCmd);
  if (S <> '') and (S[1] in ['"', '''']) then
  begin
    P := Pos(S[1], Copy(S, 2, MaxInt));
    if P > 0 then Exit(Copy(S, 2, P - 1));
  end;
  P := Pos(' ', S);
  if P > 0 then S := Copy(S, 1, P - 1);
  Result := S;
end;

function CtagsFound: Boolean;
begin
  Result := FindProgram(CtagsProgram) <> '';
end;

function CtagsEntry: TExtProgram;
var
  Outp: string;
begin
  Result := Default(TExtProgram);
  Result.Key := 'ctags';
  Result.Name := 'Universal Ctags';
  Result.Purpose := 'tags (go to definition, symbol search) and the outline of languages ' +
    'with no tree-sitter grammar';
  SetLength(Result.Commands, 1);
  Result.Commands[0] := CtagsProgram;
  Result.Found := FindProgram(CtagsProgram);
  if Result.Found = '' then
    Result.Problem := 'not found'
  else
  begin
    Outp := '';
    try
      if not RunCommand(Result.Found, ['--version'], Outp, [poNoConsole]) then Outp := '';
    except
      Outp := '';
    end;
    if Pos('Universal Ctags', Outp) = 0 then
      Result.Problem := 'not Universal Ctags (Exuberant Ctags lacks what otb uses)';
  end;
  Result.Install := Pkg('universal-ctags', 'ctags', 'ctags', 'ctags', 'ctags',
    'universal-ctags', 'UniversalCtags.Ctags');
  {$IFDEF LINUX}
  if GetEnvironmentVariable('WSL_DISTRO_NAME') <> '' then
    AddNote(Result, 'Install it in this WSL system (' +
      GetEnvironmentVariable('WSL_DISTRO_NAME') + '), not in Windows.');
  AddNote(Result, 'Not the snap (snap install universal-ctags): a snap cannot see otb''s');
  AddNote(Result, 'working files, nor projects outside your home folder.');
  {$ENDIF}
  {$IFDEF WINDOWS}
  AddNote(Result, 'Or: scoop install universal-ctags, choco install universal-ctags.');
  {$ENDIF}
  if Result.Install = '' then
    AddNote(Result, 'Install it with your package manager (universal-ctags or ctags).');
  if Result.Found = '' then
    AddNote(Result, 'Meanwhile otb makes tags with tree-sitter, for the languages that have a grammar.');
  AddNote(Result, 'More: ' + CtagsUrl);
end;

function TerminalEntry: TExtProgram;
begin
  Result := Default(TExtProgram);
  Result.Key := 'terminal';
  Result.Name := 'A terminal';
  Result.Purpose := 'the shell command (a terminal in the current file''s folder)';
  SetLength(Result.Commands, 1);
  Result.Commands[0] := '$TERMINAL';
  Result.Found := FindTerminal;
  if Result.Found = '' then Result.Problem := 'not found';
  Result.Install := Pkg('xterm', 'xterm', 'xterm', 'xterm', 'xterm', '', '');
  AddNote(Result, 'Or set TERMINAL to the terminal you use (e.g. export TERMINAL=konsole).');
end;

function GitEntry: TExtProgram;
begin
  Result := Default(TExtProgram);
  Result.Key := 'git';
  Result.Name := 'git';
  Result.Purpose := 'the vcs_* commands (no menu for now)';
  SetLength(Result.Commands, 1);
  Result.Commands[0] := 'git';
  Result.Found := FindProgram('git');
  if Result.Found = '' then Result.Problem := 'not found';
  Result.Install := Pkg('git', 'git', 'git', 'git', 'git', 'git', 'Git.Git');
end;

{ how to install a language server, by its command: Install, and Notes }
procedure ServerInstall(const Cmd: string; var P: TExtProgram);
begin
  if Cmd = 'gopls' then
  begin
    P.Install := 'go install golang.org/x/tools/gopls@latest';
    AddNote(P, 'This needs Go (https://go.dev/dl/); gopls goes in ~/go/bin, which must be on the PATH.');
  end
  else if (Cmd = 'clangd') or (Cmd = 'clice') then
  begin
    P.Install := Pkg('clangd', 'clang-tools-extra', 'clang', 'clang-tools', 'clang-extra-tools',
      'llvm', 'LLVM.LLVM');
    AddNote(P, 'That is clangd. C and C++ also need a compile_commands.json (CMake:');
    AddNote(P, '-DCMAKE_EXPORT_COMPILE_COMMANDS=ON; Make: bear -- make).');
  end
  else if Cmd = 'rust-analyzer' then
  begin
    P.Install := 'rustup component add rust-analyzer';
    AddNote(P, 'This needs rustup (https://rustup.rs).');
  end
  else if Cmd = 'typescript-language-server' then
  begin
    P.Install := 'npm install -g typescript-language-server typescript';
    AddNote(P, 'This needs Node.js (npm).');
  end
  else if (Cmd = 'pyright-langserver') or (Cmd = 'basedpyright-langserver') or (Cmd = 'pylsp') then
  begin
    P.Install := 'npm install -g pyright';
    AddNote(P, 'Or: pip install basedpyright, or pip install python-lsp-server (pylsp).');
  end
  else if Cmd = 'bash-language-server' then
  begin
    P.Install := 'npm install -g bash-language-server';
    AddNote(P, 'This needs Node.js (npm).');
  end
  else if Cmd = 'lua-language-server' then
  begin
    P.Install := Pkg('', '', 'lua-language-server', '', '', 'lua-language-server', '');
    AddNote(P, 'Releases: https://github.com/LuaLS/lua-language-server/releases');
  end
  else if Cmd = 'pasls' then
    AddNote(P, 'Build it with lazbuild from https://github.com/genericptr/pascal-language-server')
  else if Cmd = 'csharp-ls' then
    P.Install := 'dotnet tool install --global csharp-ls'
  else if Cmd = 'intelephense' then
    P.Install := 'npm install -g intelephense'
  else if (Cmd = 'vscode-css-language-server') or (Cmd = 'vscode-json-language-server') or
    (Cmd = 'vscode-html-language-server') then
    P.Install := 'npm install -g vscode-langservers-extracted'
  else if Cmd = 'jdtls' then
  begin
    P.Install := Pkg('', '', '', '', '', 'jdtls', '');
    AddNote(P, 'Eclipse JDT Language Server: https://github.com/eclipse-jdtls/eclipse.jdt.ls');
  end
  else if Cmd = 'sourcekit-lsp' then
    AddNote(P, 'It comes with the Swift toolchain: https://www.swift.org/install/')
  else
    AddNote(P, 'See ' + Cmd + '''s own installation instructions.');
end;

function ServerEntry(Lang: TLanguage): TExtProgram;
var
  I: Integer;
  Names: string;
begin
  Result := Default(TExtProgram);
  Result.Key := 'lsp:' + Lang.Id;
  Result.Name := Lang.Name + ' language server';
  Result.Purpose := 'go to definition, references, hover and errors as you type in ' + Lang.Name;
  SetLength(Result.Commands, Length(Lang.Lsp));
  Names := '';
  for I := 0 to High(Lang.Lsp) do
  begin
    Result.Commands[I] := Lang.Lsp[I].Command;
    if Names <> '' then Names := Names + ', ';
    Names := Names + Lang.Lsp[I].Command;
    if Result.Found = '' then Result.Found := FindProgram(Lang.Lsp[I].Command);
  end;
  if Result.Found = '' then Result.Problem := 'none installed (' + Names + ')';
  if Length(Lang.Lsp) > 0 then ServerInstall(Lang.Lsp[0].Command, Result);
end;

function ExternalPrograms: TExtPrograms;
var
  L: TLanguage;
  N: Integer;

  procedure Add(const P: TExtProgram);
  begin
    SetLength(Result, N + 1);
    Result[N] := P;
    Inc(N);
  end;

var
  I: Integer;
begin
  Result := nil;
  N := 0;
  Add(CtagsEntry);
  {$IFDEF UNIX}
  Add(TerminalEntry);
  {$ENDIF}
  Add(GitEntry);
  for I := 0 to LanguageCount - 1 do
  begin
    L := LanguageAt(I);
    if Length(L.Lsp) > 0 then Add(ServerEntry(L));
  end;
end;

{ ---- what was reported: ConfigDir/external ---- }

function MarkerFile: string;
begin
  Result := ConfigDir + 'external';
end;

function Reported: TStringList;
begin
  Result := TStringList.Create;
  if FileExists(MarkerFile) then
  try
    Result.LoadFromFile(MarkerFile);
  except
    Result.Clear;
  end;
end;

function WasReported(const Key: string): Boolean;
var
  L: TStringList;
begin
  L := Reported;
  try
    Result := L.IndexOf('reported ' + Key) >= 0;
  finally
    L.Free;
  end;
end;

{ records Key as reported (before the dialog opens, so a crash in it does
  not bring it back at every start) }
procedure MarkReported(const Key: string);
var
  L: TStringList;
begin
  L := Reported;
  try
    if L.Count = 0 then
    begin
      L.Add('# otb told about these missing external programs once. Delete a');
      L.Add('# line (or this file) to be told again; Help > External Programs');
      L.Add('# lists them all any time.');
    end;
    if L.IndexOf('reported ' + Key) < 0 then L.Add('reported ' + Key);
    try
      ForceDirectories(ConfigDir);
      L.SaveToFile(MarkerFile);
    except
      // a read-only config folder only means it may be told again
    end;
  finally
    L.Free;
  end;
end;

{ ---- the dialogs ---- }

var
  CopyText: string = '';   // what Copy copies

procedure DialogButton(Dlg: TOtbDialog; const Action: string);
begin
  if Action = 'copy' then
  begin
    Clipboard.AsText := CopyText;
    Msg('Copied: ' + StringReplace(CopyText, LineEnding, '; ', [rfReplaceAll]));
  end;
end;

{ the missing programs Ps, one after another, with how to install them }
procedure ShowMissing(const Title: string; const Ps: array of TExtProgram);
var
  D: TOtbDialog;
  I, NInstall: Integer;
  N: string;
begin
  KnowSystem;
  CopyText := '';
  NInstall := 0;
  D := TOtbDialog.Create(Title, 600, 90);
  try
    for I := 0 to High(Ps) do
    begin
      if I > 0 then D.AddLabel(nil, '');
      D.AddLabel(nil, Ps[I].Name + ': ' + Ps[I].Problem + '.');
      D.AddLabel(nil, 'otb uses it for ' + Ps[I].Purpose + '.');
      if Ps[I].Install <> '' then
      begin
        D.AddLabel(nil, 'To install it on ' + SystemName + ':');
        D.AddInfo(nil, 'install' + IntToStr(I), 'Command:');
        D['install' + IntToStr(I)] := Ps[I].Install;
        if CopyText <> '' then CopyText := CopyText + LineEnding;
        CopyText := CopyText + Ps[I].Install;
        Inc(NInstall);
      end;
      for N in Ps[I].Notes do D.AddLabel(nil, N);
    end;
    D.AddLabel(nil, '');
    D.AddLabel(nil, 'otb finds it once it is installed. Help > External Programs lists them all.');
    if NInstall = 1 then D.AddButton('&Copy Command', 'copy', False, -1, False, 120)
    else if NInstall > 1 then D.AddButton('&Copy Commands', 'copy', False, -1, False, 120);
    D.AddButton('&All Programs...', 'all', False, -1, True, 120);
    D.AddButton('OK', 'ok', True);
    D.OnButton := @DialogButton;
    if D.Execute = 'all' then ShowExternalPrograms;
  finally
    D.Free;
  end;
end;

procedure ShowExternalPrograms;
var
  D: TOtbDialog;
  Ps: TExtPrograms;
  I: Integer;
  S, Caption: string;
  Page: TWinControl;
begin
  KnowSystem;
  Ps := ExternalPrograms;
  CopyText := '';
  D := TOtbDialog.Create('External Programs', 900, 150);
  try
    D.AddLabel(nil, 'Programs otb runs, on ' + SystemName + '. Missing ones turn a feature off;');
    D.AddLabel(nil, 'otb finds them as soon as they are installed (select a command to copy it).');
    Page := D.AddGroup(nil, 'Tools');
    for I := 0 to High(Ps) do
    begin
      if (I > 0) and (Copy(Ps[I].Key, 1, 4) = 'lsp:') and (Copy(Ps[I - 1].Key, 1, 4) <> 'lsp:') then
        Page := D.AddGroup(nil, 'Language servers');
      if Copy(Ps[I].Key, 1, 4) = 'lsp:' then
        Caption := Copy(Ps[I].Name, 1, Length(Ps[I].Name) - Length(' language server')) + ':'
      else
        Caption := Ps[I].Name + ':';
      if Ps[I].Problem = '' then
        S := 'ok: ' + Ps[I].Found
      else
      begin
        S := Ps[I].Problem;
        if Ps[I].Install <> '' then
        begin
          S := S + ' -- install: ' + Ps[I].Install;
          if CopyText <> '' then CopyText := CopyText + LineEnding;
          CopyText := CopyText + Ps[I].Install;
        end
        else if Length(Ps[I].Notes) > 0 then
          S := S + ' -- ' + Ps[I].Notes[High(Ps[I].Notes)];
      end;
      D.AddInfo(Page, 'p' + IntToStr(I), Caption);
      D['p' + IntToStr(I)] := S;
    end;
    if CopyText <> '' then
      D.AddButton('&Copy Missing Commands', 'copy', False, -1, False, 160);
    D.AddButton('OK', 'ok', True);
    D.OnButton := @DialogButton;
    D.Execute;
  finally
    D.Free;
  end;
end;

{ ---- when they are reported ---- }

type
  TReporter = class
    procedure FirstStart(Sender: TObject);
    procedure ServerMissing(Data: PtrInt);
  end;

var
  Reporter: TReporter = nil;
  Timer: TTimer = nil;
  Reporting: Boolean = False;     // on: not a script run
  Pending: TStringList = nil;     // languages waiting for their dialog

procedure TReporter.FirstStart(Sender: TObject);
var
  Ps, Missing: TExtPrograms;
  I, N: Integer;
begin
  Timer.Enabled := False;
  if WasReported('first-start') then Exit;
  MarkReported('first-start');
  SetLength(Ps, 1);
  Ps[0] := CtagsEntry;
  {$IFDEF UNIX}
  SetLength(Ps, 2);
  Ps[1] := TerminalEntry;
  {$ENDIF}
  Missing := nil;
  N := 0;
  for I := 0 to High(Ps) do
    if Ps[I].Problem <> '' then
    begin
      SetLength(Missing, N + 1);
      Missing[N] := Ps[I];
      Inc(N);
      MarkReported(Ps[I].Key);
    end;
  if N = 1 then ShowMissing(Missing[0].Name + ' Not Found', Missing)
  else if N > 1 then ShowMissing('Missing Programs', Missing);
end;

procedure TReporter.ServerMissing(Data: PtrInt);
var
  Id: string;
  L: TLanguage;
begin
  if (Pending = nil) or (Pending.Count = 0) then Exit;
  Id := Pending[0];
  Pending.Delete(0);
  L := FindLanguage(Id);
  if L = nil then Exit;
  ShowMissing('No ' + L.Name + ' Language Server', [ServerEntry(L)]);
end;

procedure NoteServerMissing(Lang: TLanguage);
var
  Key: string;
begin
  if not Reporting or (Lang = nil) or not LspEnabled then Exit;
  Key := 'lsp:' + Lang.Id;
  if (Pending <> nil) and (Pending.IndexOf(Lang.Id) >= 0) then Exit;
  if WasReported(Key) then Exit;
  MarkReported(Key);
  if Pending = nil then Pending := TStringList.Create;
  Pending.Add(Lang.Id);
  // after the file is open and shown
  Application.QueueAsyncCall(@Reporter.ServerMissing, 0);
end;

procedure MaybeCheckExternal;
begin
  Reporting := True;
  if WasReported('first-start') then Exit;
  if Timer = nil then
  begin
    Timer := TTimer.Create(Application);
    // after the main window, and the welcome guide on a first start
    Timer.Interval := 1500;
    Timer.OnTimer := @Reporter.FirstStart;
  end;
  Timer.Enabled := True;
end;

procedure CmdExternalPrograms;
begin
  ShowExternalPrograms;
end;

initialization
  Reporter := TReporter.Create;
  RegisterCommand('external_programs', @CmdExternalPrograms,
    'List the external programs otb uses (ctags, language servers...), whether each is ' +
    'installed, and how to install it on this system.');

finalization
  Pending.Free;
  Reporter.Free;

end.
