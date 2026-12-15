unit ctxnotice;

{ Asking the user where otb keeps editing context (context.pas, the
  context_store option), once.

  The first start of a version that has the choice (0.0.1.22), a window
  explains the two stores and asks:
  - Move to one central database: every .otb folder otb knows of is moved
    into otb.db in the config folder and deleted (others when otb comes to
    them). The window says what that costs: all otb instances share the one
    file, and their writes take turns.
  - Keep a .otb folder in each directory (how otb has always worked). Then a
    second question offers to add .otb/ to the project's .gitignore (when
    the start directory is in a git work tree) or to the user's global git
    ignore file (core.excludesFile from ~/.gitconfig or the XDG git config,
    else git's default ~/.config/git/ignore), or neither.
  Closing the window without choosing keeps the local store and asks again
  next time. The answer can be changed later: File > Settings > Where to
  keep context. Moves of .otb folders found later go to the Messages tab.
  Never when otb runs a script (--run). }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

{ after start-up: the question, when it has not been answered }
procedure MaybeShowContextNotice;
{ directories moved since: a line each in the Messages tab }
procedure ReportMigrations;
{ the global git ignore file (it may not exist yet) }
function GlobalGitIgnore: string;
{ the git work tree Dir is in ('' none) }
function GitRootOf(const Dir: string): string;
{ adds ".otb/" to the ignore file FN (made if need be) unless it ignores
  .otb already; False when it already did }
function AddOtbIgnore(const FN: string): Boolean;

implementation

uses
  Classes, SysUtils, Math, StrUtils, Types, Forms, Controls, StdCtrls, ExtCtrls, Graphics,
  LCLType, LCLIntf,
  context, main, msgpane, cmdextra;

{ again: compiling the units above can reset it (a uses cycle) }
{$WARN 5024 OFF}

type
  TNoticeCall = class
    procedure Show(Data: PtrInt);
  end;

var
  Pending: TNoticeCall = nil;
  Started: Boolean = False;   // the start-up question had its turn

procedure LogMoved(const Dirs: TStringArray);
var
  D: string;
begin
  if MessagePane = nil then Exit;
  for D in Dirs do
    MessagePane.Add(mtMessages, Format('Moved %s%s%s into %s and deleted the folder.',
      [IncludeTrailingPathDelimiter(D), ContextDirName, PathDelim, CentralDbFile]));
end;

{ ---- git ignore files ---- }

function ExpandTilde(const S: string): string;
begin
  if (Copy(S, 1, 2) = '~/') or (Copy(S, 1, 2) = '~\') then
    Result := IncludeTrailingPathDelimiter(GetUserDir) + Copy(S, 3, MaxInt)
  else
    Result := S;
end;

{ core.excludesFile in a git config file ('' none) }
function ExcludesIn(const Cfg: string): string;
var
  L: TStringList;
  I, P: Integer;
  S, Section: string;
begin
  Result := '';
  if not FileExists(Cfg) then Exit;
  L := TStringList.Create;
  try
    try
      L.LoadFromFile(Cfg);
    except
      Exit;
    end;
    Section := '';
    for I := 0 to L.Count - 1 do
    begin
      S := Trim(L[I]);
      if (S = '') or (S[1] in ['#', ';']) then Continue;
      if S[1] = '[' then
      begin
        Section := LowerCase(Trim(Copy(S, 2, Pos(']', S + ']') - 2)));
        Continue;
      end;
      if Section <> 'core' then Continue;
      P := Pos('=', S);
      if (P > 0) and (LowerCase(Trim(Copy(S, 1, P - 1))) = 'excludesfile') then
      begin
        Result := Trim(Copy(S, P + 1, MaxInt));
        if (Length(Result) >= 2) and (Result[1] = '"') and (Result[Length(Result)] = '"') then
          Result := Copy(Result, 2, Length(Result) - 2);
        Result := ExpandTilde(Result);
      end;
    end;
  finally
    L.Free;
  end;
end;

function XdgConfigHome: string;
begin
  Result := GetEnvironmentVariable('XDG_CONFIG_HOME');
  if Result = '' then Result := IncludeTrailingPathDelimiter(GetUserDir) + '.config';
  Result := ExcludeTrailingPathDelimiter(Result);
end;

function GlobalGitIgnore: string;
begin
  // ~/.gitconfig wins over the XDG one, as in git
  Result := ExcludesIn(IncludeTrailingPathDelimiter(GetUserDir) + '.gitconfig');
  if Result = '' then
    Result := ExcludesIn(XdgConfigHome + PathDelim + 'git' + PathDelim + 'config');
  if Result = '' then
    Result := XdgConfigHome + PathDelim + 'git' + PathDelim + 'ignore';
end;

function GitRootOf(const Dir: string): string;
var
  D, P: string;
begin
  Result := '';
  if Dir = '' then Exit;
  D := ExcludeTrailingPathDelimiter(ExpandFileName(Dir));
  repeat
    // a directory, or a file (a worktree or submodule)
    if DirectoryExists(D + PathDelim + '.git') or FileExists(D + PathDelim + '.git') then
      Exit(D);
    P := ExtractFileDir(D);
    if (P = D) or (P = '') then Exit;
    D := P;
  until False;
end;

function AddOtbIgnore(const FN: string): Boolean;
var
  L: TStringList;
  I: Integer;
  S: string;
begin
  Result := False;
  L := TStringList.Create;
  try
    if FileExists(FN) then L.LoadFromFile(FN);
    for I := 0 to L.Count - 1 do
    begin
      S := Trim(L[I]);
      if (S = '.otb') or (S = '.otb/') or (S = '/.otb') or (S = '/.otb/') or
        (S = '**/.otb') or (S = '**/.otb/') then Exit;
    end;
    ForceDirectories(ExtractFileDir(FN));
    // a last line without its line break: keep it apart
    if (L.Count > 0) and (Trim(L[L.Count - 1]) <> '') then L.Add('');
    L.Add('# otb: editing context (session, folds, tags) kept per directory');
    L.Add('.otb/');
    L.LineBreak := #10;
    L.SaveToFile(FN);
    Result := True;
  finally
    L.Free;
  end;
end;

{ ---- the question ---- }

const
  NoticeWidth = 640;

type
  TParas = array of string;

{ a dialog: Paras as paragraphs, each sized to its text, buttons below
  (AddButton), one under the other }
function NewDialog(const Caption: string; const Paras: TParas; out Buttons: TPanel): TForm;
var
  I, W, Y, Gap: Integer;
  L: TLabel;
  R: TRect;
begin
  Result := TForm.Create(nil);
  Result.Caption := Caption;
  Result.BorderStyle := bsDialog;
  Result.Position := poScreenCenter;
  Result.ClientWidth := MainForm.Scale96ToForm(NoticeWidth);
  Result.BorderWidth := MainForm.Scale96ToForm(12);
  W := Result.ClientWidth - 2 * Result.BorderWidth;
  Gap := MainForm.Scale96ToForm(10);
  Y := Gap div 2;
  for I := 0 to High(Paras) do
  begin
    L := TLabel.Create(Result);
    L.Parent := Result;
    L.WordWrap := True;
    L.AutoSize := False;
    L.ShowAccelChar := False;
    L.Caption := Paras[I];
    L.Canvas.Font := L.Font;
    R := Rect(0, 0, W, 0);
    DrawText(L.Canvas.Handle, PChar(Paras[I]), Length(Paras[I]), R,
      DT_CALCRECT or DT_WORDBREAK or DT_NOPREFIX);
    // a line to spare: GTK's wrapping need not match the measure
    L.SetBounds(0, Y, W, R.Bottom + L.Canvas.TextHeight('Wg'));
    Inc(Y, L.Height + Gap);
  end;
  Buttons := TPanel.Create(Result);
  Buttons.Parent := Result;
  Buttons.BevelOuter := bvNone;
  Buttons.SetBounds(0, Y, W, 0);
  Result.Tag := Y;
end;

function AddButton(F: TForm; P: TPanel; const Caption: string; R: TModalResult): TButton;
var
  H, N, W: Integer;
begin
  H := MainForm.Scale96ToForm(32) + MainForm.Scale96ToForm(6);   // a button and the gap
  W := F.ClientWidth - 2 * F.BorderWidth;
  N := P.ControlCount;   // buttons above this one
  F.ClientHeight := F.Tag + (N + 1) * H + 2 * F.BorderWidth;
  P.SetBounds(0, F.Tag, W, (N + 1) * H);
  Result := TButton.Create(F);
  Result.Parent := P;
  Result.Caption := Caption;
  Result.ModalResult := R;
  Result.SetBounds(0, N * H, W, H - MainForm.Scale96ToForm(6));
end;

function StoreQuestion: TParas;
begin
  Result := [
    'otb remembers each directory''s session (open files and windows), each file''s ' +
    'place and folds, the C/C++ include directories and the tags. Where should it keep ' +
    'them?',
    'One central database (' + CentralDbFile + '): nothing is written into your ' +
    'directories, so no .otb folders show up in listings, git status or searches, and ' +
    'read-only directories get context too. Existing .otb folders are moved into it and ' +
    'deleted.',
    'The cost: every otb instance you run uses that one file. SQLite lets them all read ' +
    'at once, but writes take turns across all of them, so while one instance writes a ' +
    'big tree''s tags, saving the session or tags in another can wait (up to a few ' +
    'seconds), and a problem with that file affects every directory at once.',
    'A .otb folder in each directory (how otb has always worked): each directory has a ' +
    'database of its own, so instances in different directories never wait on each ' +
    'other. The folder is hidden, but git and some tools see it; otb can add it to a ' +
    '.gitignore next.',
    'You can change this later: File > Settings > Where to keep context.'];
end;

{ after "keep local": .otb into a .gitignore? }
procedure AskGitIgnore;
var
  F: TForm;
  Buttons: TPanel;
  Root, Proj, Glob, Done: string;
  R: TModalResult;
begin
  Root := GitRootOf(SessionDir);
  Glob := GlobalGitIgnore;
  if Root <> '' then Proj := IncludeTrailingPathDelimiter(Root) + '.gitignore' else Proj := '';
  if Proj <> '' then
    F := NewDialog('Ignore .otb folders in git?', [
      'Git sees the .otb folders otb keeps in your directories. Add ".otb/" to an ignore ' +
      'file so they stay out of git status and commits?',
      'This project''s .gitignore: ' + Proj,
      'Your global git ignore file, for every repository: ' + Glob], Buttons)
  else
    F := NewDialog('Ignore .otb folders in git?', [
      'Git sees the .otb folders otb keeps in your directories. Add ".otb/" to your global ' +
      'git ignore file, for every repository, so they stay out of git status and commits? ' +
      '(This directory is not in a git work tree.)',
      'Your global git ignore file: ' + Glob], Buttons);
  try
    if Proj <> '' then
      AddButton(F, Buttons, 'Add it to this project''s .gitignore', mrYes);
    AddButton(F, Buttons, 'Add it to my global git ignore file', mrAll);
    F.ActiveControl := AddButton(F, Buttons, 'Neither', mrNo);
    TButton(F.ActiveControl).Cancel := True;
    TButton(F.ActiveControl).Default := True;
    PrepareModal(F);
    R := F.ShowModal;
  finally
    F.Free;
  end;
  Done := '';
  try
    if (R = mrYes) and (Proj <> '') then Done := Proj
    else if R = mrAll then Done := Glob;
    if Done = '' then Exit;
    if AddOtbIgnore(Done) then MainForm.ShowMsg('Added .otb/ to ' + Done + '.')
    else MainForm.ShowMsg(Done + ' already ignores .otb.');
  except
    on E: Exception do MainForm.ShowMsg('Could not write ' + Done + ': ' + E.Message, True);
  end;
end;

procedure TNoticeCall.Show(Data: PtrInt);
var
  F: TForm;
  Buttons: TPanel;
  R: TModalResult;
  Dirs: TStringArray;
begin
  Pending := nil;
  try
    F := NewDialog('Where should otb keep editing context?', StoreQuestion, Buttons);
    try
      AddButton(F, Buttons, 'Move everything to one central database', mrYes);
      // Enter keeps things as they are: moving deletes folders
      F.ActiveControl := AddButton(F, Buttons, 'Keep a .otb folder in each directory', mrNo);
      TButton(F.ActiveControl).Default := True;
      PrepareModal(F);
      R := F.ShowModal;
    finally
      F.Free;
    end;
    if R = mrYes then
    begin
      MainForm.ShowMsg('Moving this directory''s context into ' + CentralDbFile + '...');
      MainForm.PumpMessages;
      // this directory's at once; the other directories' in the background
      SetStore(True);
      Dirs := TakeMigrated;
      LogMoved(Dirs);
      MainForm.ShowMsg(Format('Context is kept in %s now; %d .otb folder(s) moved in (Messages tab), ' +
        'the other directories'' in the background.', [CentralDbFile, Length(Dirs)]));
    end
    else if R = mrNo then
    begin
      SetStore(False);
      AskGitIgnore;
    end;
    // closed: asked again next start
  finally
    Free;
  end;
end;

procedure MaybeShowContextNotice;
begin
  Started := True;
  if not ContextEnabled or StoreChosen or (Pending <> nil) then Exit;
  Pending := TNoticeCall.Create;
  Application.QueueAsyncCall(@Pending.Show, 0);
end;

procedure ReportMigrations;
var
  Dirs: TStringArray;
begin
  if not Started then Exit;
  Dirs := TakeMigrated;
  if Length(Dirs) > 0 then LogMoved(Dirs);
end;

initialization
  OnMovedInBackground := @LogMoved;

end.
