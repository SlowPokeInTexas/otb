unit about;

{ Help > About: otb's version and build, its inspirations, and the
  open-source software it is built with or loads, as a master-detail view
  (packages above, the selected one's license below). The packages and their
  license texts come from licenses/ via tools/licenses2inc.py. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

const
  {$I version.inc}

{ "otb 0.1.0.12 (commit abc1234, built 2026/11/21 17:40)" }
function VersionLine: string;
{ the four levels of OtbVersion: major, minor, patch, build (0..999) }
procedure VersionParts(out Major, Minor, Patch, Build: Integer);

implementation

uses
  Classes, SysUtils, Forms, Controls, StdCtrls, ExtCtrls, ComCtrls,
  Graphics, Clipbrd, LCLType, LCLIntf, LCLVersion, InterfaceBase, LCLPlatformDef, dynlibs, RegExpr,
  commands, treesitter, main;

type
  TPackageInfo = record
    Name, Version, License, Home, UsedFor, Platform, Text: string;
  end;

{$I licenses.inc}

const
  BuildDate = {$I %DATE%} + ' ' + {$I %TIME%};
  { the OTB_GIT environment variable at compile time (git describe); ''
    otherwise. A typed constant: as a plain one the compiler drops one branch
    of every test on it and warns that it is unreachable. }
  {$PUSH}{$WARN 2054 OFF}  // OTB_GIT is not set in a plain build: ''
  BuildCommit: string = {$I %OTB_GIT%};
  {$POP}
  FpcVersion = {$I %FPCVERSION%};
  Target = {$I %FPCTARGETCPU%} + '-' + {$I %FPCTARGETOS%};

  Inspiration =
    'otb is an ode to BRIEF, the programmer''s editor from UnderWare, Inc. ' +
    '(1985): its keys, its commands and its blue screen live on here. The ' +
    'menus, dialogs and colour templates are borrowed, with admiration, from ' +
    'Multi-Edit, by American Cybernetics (later Multi Edit Software). With ' +
    'thanks to both.';
  Trademarks =
    'BRIEF and Multi-Edit are trademarks of their respective owners; otb is ' +
    'not affiliated with or endorsed by them.';

function CommitText: string;
begin
  if BuildCommit <> '' then Result := BuildCommit else Result := 'not recorded';
end;

procedure VersionParts(out Major, Minor, Patch, Build: Integer);
var
  P: TStringArray;
begin
  P := OtbVersion.Split(['.']);
  Major := 0; Minor := 0; Patch := 0; Build := 0;
  if Length(P) > 0 then Major := StrToIntDef(P[0], 0);
  if Length(P) > 1 then Minor := StrToIntDef(P[1], 0);
  if Length(P) > 2 then Patch := StrToIntDef(P[2], 0);
  if Length(P) > 3 then Build := StrToIntDef(P[3], 0);
end;

{ whether this build's regular expressions (FPC's RegExpr unit) handle
  look-ahead, (?=...) and (?!...): FPC 3.2.4 does, 3.2.2 does not, and most
  language plugins' patterns use it. Tried, not judged by the version. }
function RegexLookahead: Boolean;
var
  R: TRegExpr;
begin
  R := TRegExpr.Create('a(?=b)');
  try
    try
      Result := R.Exec('ab') and not R.Exec('ac');
    except
      Result := False;
    end;
  finally
    R.Free;
  end;
end;

function RegexText: string;
begin
  if RegexLookahead then
    Result := 'Regular expressions: look-ahead works. You''re okay: every language plugin can load.'
  else
    Result := 'Warning: this build''s regular expressions have no look-ahead (FPC ' + FpcVersion +
      '), so most language plugins cannot load. Build otb with FPC 3.2.4 (see BUILDING.md).';
end;

function VersionLine: string;
begin
  Result := 'otb ' + OtbVersion;
  if BuildCommit <> '' then Result := Result + ' (commit ' + BuildCommit + ', built ' + BuildDate + ')'
  else Result := Result + ' (built ' + BuildDate + ')';
end;

{ a symbol of a library otb has loaded already (nil if not) }
function LoadedSymbol(const Libs: array of string; const Sym: string): Pointer;
var
  S: string;
  H: TLibHandle;
begin
  for S in Libs do
  begin
    H := LoadLibrary(S);
    if H <> NilHandle then
    begin
      Result := GetProcedureAddress(H, Sym);
      // the library stays loaded: otb uses it (LoadLibrary only counted it)
      UnloadLibrary(H);
      if Result <> nil then Exit;
    end;
  end;
  Result := nil;
end;

{ "5.4.8", from the library's lua_ident ("$LuaVersion: Lua 5.4.8  Copyright ...") }
function LuaVersion: string;
var
  P: PChar;
  S: string;
  I: Integer;
begin
  Result := '5.4';
  P := LoadedSymbol(['liblua-5.4.so', 'liblua5.4.so.0', 'liblua.so.5.4', 'lua54.dll',
    'liblua.5.4.dylib'], 'lua_ident');
  if P = nil then Exit;
  S := StrPas(P);
  I := Pos('Lua ', S);
  if I = 0 then Exit;
  S := Copy(S, I + 4, 20);
  I := 1;
  while (I <= Length(S)) and (S[I] in ['0'..'9', '.']) do Inc(I);
  if I > 1 then Result := Copy(S, 1, I - 1);
end;

function GtkVersion: string;
var
  Ma, Mi, Mc: PCardinal;
  Lib: array[0..0] of string = ('libgtk-x11-2.0.so.0');
begin
  Result := '';
  Ma := LoadedSymbol(Lib, 'gtk_major_version');
  Mi := LoadedSymbol(Lib, 'gtk_minor_version');
  Mc := LoadedSymbol(Lib, 'gtk_micro_version');
  if (Ma <> nil) and (Mi <> nil) and (Mc <> nil) then
    Result := Format('%d.%d.%d', [Ma^, Mi^, Mc^]);
end;

function WidgetsetName: string;
begin
  Result := LCLPlatformDisplayNames[WidgetSet.LCLPlatform];
end;

function PackageVersion(const P: TPackageInfo): string;
begin
  case P.Version of
    '$fpc': Result := FpcVersion;
    '$lazarus': Result := lcl_version;
    '$lua': Result := LuaVersion;
    '$gtk': Result := GtkVersion;
  else
    Result := P.Version;
  end;
end;

{ whether the package is part of this build }
function PackageHere(const P: TPackageInfo): Boolean;
begin
  case P.Platform of
    'gtk2': Result := WidgetSet.LCLPlatform = lpGtk2;
    'unix': Result := {$IFDEF UNIX}True{$ELSE}False{$ENDIF};
    'windows': Result := {$IFDEF WINDOWS}True{$ELSE}False{$ENDIF};
  else
    Result := True;
  end;
end;

type
  TAboutDialog = class
  private
    FForm: TForm;
    FList: TListView;
    FDetail: TMemo;
    FIdx: array of Integer;     // list row -> Packages index
    procedure ListSelect(Sender: TObject; Item: TListItem; Selected: Boolean);
    procedure CopyClick(Sender: TObject);
    function InfoText: string;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Execute;
  end;

{ T, then T + 1 (an order for top-aligned controls) }
function PostInc(var T: Integer): Integer;
begin
  Result := T;
  Inc(T);
end;

function Px(N: Integer): Integer;
begin
  Result := MulDiv(N, Screen.PixelsPerInch, 96);
end;

function AddLabel(AOwner: TComponent; Parent: TWinControl; const S: string;
  ATop: Integer; Wrap: Boolean = False): TLabel;
begin
  Result := TLabel.Create(AOwner);
  Result.Caption := S;
  Result.Align := alTop;
  Result.Top := ATop;   // keeps the creation order among alTop labels
  Result.WordWrap := Wrap;
  Result.AutoSize := True;
  Result.BorderSpacing.Bottom := Px(2);
  Result.Parent := Parent;
end;

constructor TAboutDialog.Create;
var
  Head, Text, Bottom: TPanel;
  Img: TImage;
  L: TLabel;
  Split: TSplitter;
  B: TButton;
  I, N, T: Integer;
  It: TListItem;
  C: TListColumn;
begin
  FForm := TForm.CreateNew(nil);
  FForm.Caption := 'About otb';
  FForm.Position := poMainFormCenter;
  FForm.Width := Px(760);
  FForm.Height := Px(640);
  FForm.Constraints.MinWidth := Px(520);
  FForm.Constraints.MinHeight := Px(460);

  // the heading: icon, name, version, build, inspiration
  Head := TPanel.Create(FForm);
  Head.BevelOuter := bvNone;
  Head.Align := alTop;
  Head.AutoSize := True;
  Head.BorderSpacing.Around := Px(10);
  Head.Parent := FForm;

  Img := TImage.Create(FForm);
  Img.Align := alLeft;
  Img.Width := Px(64);
  Img.Height := Px(64);
  Img.Stretch := True;
  Img.Proportional := True;
  Img.Center := True;
  Img.BorderSpacing.Right := Px(12);
  Img.Picture.Assign(Application.Icon);
  Img.Parent := Head;

  Text := TPanel.Create(FForm);
  Text.BevelOuter := bvNone;
  Text.Align := alClient;
  Text.AutoSize := True;
  Text.Parent := Head;

  T := 0;
  L := AddLabel(FForm, Text, 'Ode to Brief', PostInc(T));
  L.Font.Size := 16;
  L.Font.Style := [fsBold];
  AddLabel(FForm, Text, 'otb version ' + OtbVersion + '   (major.minor.patch.build)',
    PostInc(T)).Font.Style := [fsBold];
  AddLabel(FForm, Text, 'Built ' + BuildDate + ' from commit ' + CommitText, PostInc(T));
  AddLabel(FForm, Text, 'Built with Free Pascal ' + FpcVersion + ' for ' + Target + ', Lazarus ' +
    lcl_version + ', ' + WidgetsetName + ' widgetset', PostInc(T));
  L := AddLabel(FForm, Text, RegexText, PostInc(T), True);
  if RegexLookahead then L.Font.Color := TColor($2E8B57)   // green
  else
  begin
    L.Font.Color := clRed;
    L.Font.Style := [fsBold];
  end;
  L := AddLabel(FForm, Text, Inspiration, PostInc(T), True);
  L.BorderSpacing.Top := Px(8);
  L := AddLabel(FForm, Text, Trademarks, PostInc(T), True);
  L.Font.Size := 9;
  L.Font.Color := clGrayText;

  Bottom := TPanel.Create(FForm);
  Bottom.BevelOuter := bvNone;
  Bottom.Align := alBottom;
  Bottom.Height := Px(44);
  Bottom.Parent := FForm;
  B := TButton.Create(FForm);
  B.Caption := 'Close';
  B.ModalResult := mrOK;
  B.Default := True;
  B.Cancel := True;
  B.SetBounds(Bottom.ClientWidth - Px(96), Px(8), Px(86), Px(28));
  B.Anchors := [akTop, akRight];
  B.Parent := Bottom;
  B := TButton.Create(FForm);
  B.Caption := '&Copy Version Info';
  B.AutoSize := True;
  B.Left := Px(10);
  B.Top := Px(8);
  B.OnClick := @CopyClick;
  B.Parent := Bottom;

  // master: the packages
  L := TLabel.Create(FForm);
  L.Caption := 'Open-source software in this build (select one for its license):';
  L.Align := alTop;
  L.Top := 10000;
  L.BorderSpacing.Left := Px(10);
  L.BorderSpacing.Top := Px(4);
  L.Parent := FForm;

  FList := TListView.Create(FForm);
  FList.ViewStyle := vsReport;
  FList.ReadOnly := True;
  FList.RowSelect := True;
  FList.HideSelection := False;
  FList.Align := alTop;
  FList.Top := 10001;
  FList.Height := Px(170);
  FList.BorderSpacing.Left := Px(10);
  FList.BorderSpacing.Right := Px(10);
  C := FList.Columns.Add;
  C.Caption := 'Package';
  C.Width := Px(240);
  C := FList.Columns.Add;
  C.Caption := 'Version';
  C.Width := Px(110);
  C := FList.Columns.Add;
  C.Caption := 'License';
  C.Width := Px(300);
  FList.Parent := FForm;

  Split := TSplitter.Create(FForm);
  Split.Align := alTop;
  Split.Top := 10002;
  Split.Parent := FForm;

  // detail: the selected package's license
  FDetail := TMemo.Create(FForm);
  FDetail.Align := alClient;
  FDetail.ReadOnly := True;
  FDetail.ScrollBars := ssAutoBoth;
  FDetail.WordWrap := False;
  FDetail.BorderSpacing.Left := Px(10);
  FDetail.BorderSpacing.Right := Px(10);
  {$IFDEF WINDOWS}FDetail.Font.Name := 'Consolas';{$ELSE}FDetail.Font.Name := 'Monospace';{$ENDIF}
  FDetail.Parent := FForm;

  N := 0;
  for I := 0 to High(Packages) do
    if PackageHere(Packages[I]) then
    begin
      SetLength(FIdx, N + 1);
      FIdx[N] := I;
      Inc(N);
      It := FList.Items.Add;
      It.Caption := Packages[I].Name;
      It.SubItems.Add(PackageVersion(Packages[I]));
      It.SubItems.Add(Packages[I].License);
    end;
  FList.OnSelectItem := @ListSelect;
  if FList.Items.Count > 0 then
  begin
    FList.Items[0].Selected := True;
    ListSelect(FList, FList.Items[0], True);   // no event before the list is shown
  end;
  FForm.ActiveControl := FList;
end;

destructor TAboutDialog.Destroy;
begin
  FForm.Free;
  inherited Destroy;
end;

procedure TAboutDialog.ListSelect(Sender: TObject; Item: TListItem; Selected: Boolean);
var
  P: TPackageInfo;
  S, Info: string;
begin
  if not Selected or (Item = nil) then Exit;
  P := Packages[FIdx[Item.Index]];
  S := P.Name + LineEnding +
    'Version:   ' + PackageVersion(P) + LineEnding +
    'License:   ' + P.License + LineEnding +
    'Home page: ' + P.Home + LineEnding +
    'Used for:  ' + P.UsedFor + LineEnding;
  if P.Name = 'tree-sitter' then
  begin
    if TSAvailable then Info := 'loaded from ' + TSRuntimeInfo
    else Info := 'not loaded (' + TSRuntimeInfo + ')';
    S := S + 'Runtime:   ' + Info + LineEnding;
  end;
  S := S + StringOfChar('-', 72) + LineEnding + LineEnding +
    StringReplace(P.Text, #10, LineEnding, [rfReplaceAll]);
  FDetail.Lines.Text := S;
  FDetail.SelStart := 0;
end;

function TAboutDialog.InfoText: string;
var
  I: Integer;
begin
  Result := VersionLine + LineEnding +
    'Free Pascal ' + FpcVersion + ' for ' + Target + ', Lazarus ' + lcl_version + ', ' +
    WidgetsetName + LineEnding + RegexText + LineEnding;
  for I := 0 to High(FIdx) do
    Result := Result + Packages[FIdx[I]].Name + ' ' + PackageVersion(Packages[FIdx[I]]) +
      ' (' + Packages[FIdx[I]].License + ')' + LineEnding;
end;

procedure TAboutDialog.CopyClick(Sender: TObject);
begin
  Clipboard.AsText := InfoText;
end;

procedure TAboutDialog.Execute;
begin
  FForm.ShowModal;
end;

procedure CmdAboutDialog;
var
  D: TAboutDialog;
begin
  if MainForm.Playing then Exit;
  D := TAboutDialog.Create;
  try
    D.Execute;
  finally
    D.Free;
  end;
end;

initialization
  RegisterCommand('about_dialog', @CmdAboutDialog,
    'About otb: version, build, and the open-source software it uses, with licenses.');
end.
