unit includedlg;

{ Project > C/C++ Include Directories (include_dirs): the current project's
  include directories (includes.pas) as a list to tick and untick, add to,
  remove from and scan again. OK saves them in <project>/.otb/includes and
  restarts the project's language server (clangd), which then gets them. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

{ shows the dialog for project Root; True when it was saved }
function EditIncludeDirs(const Root: string): Boolean;

implementation

uses
  Classes, SysUtils, Graphics, Forms, Controls, StdCtrls, ExtCtrls, CheckLst, Dialogs,
  includes, lsp, commands, cmdbrief, edcore;

type
  TIncludeDlg = class
  private
    FRoot: string;
    procedure AddClick(Sender: TObject);
    procedure RemoveClick(Sender: TObject);
    procedure RescanClick(Sender: TObject);
    procedure AllClick(Sender: TObject);
    procedure NoneClick(Sender: TObject);
    procedure ListCheck(Sender: TObject);
    procedure ListSelect(Sender: TObject);
    function Button(Parent: TWinControl; const ACaption: string; AOnClick: TNotifyEvent;
      AAlign: TAlign; Order: Integer): TButton;
    procedure Count;
    procedure AddDir(const Stored: string; Used: Boolean);
    function Scan(var Dirs: TIncludeDirs): Integer;
  public
    Form: TForm;
    List: TCheckListBox;
    Status: TLabel;
    BtnRemove: TButton;
    constructor Create(const ARoot: string);
    destructor Destroy; override;
    function Dirs: TIncludeDirs;
  end;

{ Order: the place along its side (controls aligned to one side keep the
  order of their Top / Left, not of their making) }
function TIncludeDlg.Button(Parent: TWinControl; const ACaption: string;
  AOnClick: TNotifyEvent; AAlign: TAlign; Order: Integer): TButton;
begin
  Result := TButton.Create(Form);
  Result.Caption := ACaption;
  Result.Top := Order * 100;
  Result.Left := Order * 200;
  Result.Parent := Parent;
  Result.Align := AAlign;
  Result.Width := Form.Scale96ToForm(96);
  Result.BorderSpacing.Around := Form.Scale96ToForm(3);
  Result.OnClick := AOnClick;
end;

constructor TIncludeDlg.Create(const ARoot: string);
var
  Top, Side, Bottom: TPanel;
  Lbl: TLabel;
  B: TButton;
  D: TIncludeDirs;
  I: Integer;
begin
  inherited Create;
  FRoot := ARoot;
  Form := TForm.Create(nil);
  Form.Caption := 'C/C++ Include Directories';
  Form.Position := poMainFormCenter;
  Form.BorderIcons := [biSystemMenu];
  Form.Width := Form.Scale96ToForm(680);
  Form.Height := Form.Scale96ToForm(500);
  Form.KeyPreview := True;

  Top := TPanel.Create(Form);
  Top.Parent := Form;
  Top.Align := alTop;
  Top.BevelOuter := bvNone;
  Top.AutoSize := True;
  Top.BorderSpacing.Around := Form.Scale96ToForm(8);
  Lbl := TLabel.Create(Form);
  Lbl.Parent := Top;
  Lbl.Align := alTop;
  Lbl.WordWrap := True;
  Lbl.Caption := 'Project: ' + FRoot + LineEnding +
    'Ticked directories go to the C/C++ language server (clangd) as -I flags, for ' +
    'files that no compile_commands.json or compile_flags.txt covers. Unticked ones ' +
    'stay off, also after Rescan. Kept in ' + IncludesFile(FRoot) + '.';

  Bottom := TPanel.Create(Form);
  Bottom.Parent := Form;
  Bottom.Align := alBottom;
  Bottom.BevelOuter := bvNone;
  Bottom.AutoSize := True;
  Bottom.BorderSpacing.Around := Form.Scale96ToForm(5);
  B := Button(Bottom, 'Cancel', nil, alRight, 2);
  B.ModalResult := mrCancel;
  B.Cancel := True;
  B := Button(Bottom, 'OK', nil, alRight, 1);
  B.ModalResult := mrOK;
  B.Default := True;
  Status := TLabel.Create(Form);
  Status.Parent := Bottom;
  Status.Align := alClient;
  Status.Layout := tlCenter;
  Status.BorderSpacing.Left := Form.Scale96ToForm(4);

  Side := TPanel.Create(Form);
  Side.Parent := Form;
  Side.Align := alRight;
  Side.BevelOuter := bvNone;
  Side.AutoSize := True;
  Side.BorderSpacing.Right := Form.Scale96ToForm(5);
  Button(Side, '&Add...', @AddClick, alTop, 1);
  BtnRemove := Button(Side, '&Remove', @RemoveClick, alTop, 2);
  Button(Side, 'Re&scan', @RescanClick, alTop, 3);
  Button(Side, 'Tick A&ll', @AllClick, alTop, 4);
  Button(Side, 'Untick All', @NoneClick, alTop, 5);

  List := TCheckListBox.Create(Form);
  List.Parent := Form;
  List.Align := alClient;
  List.BorderSpacing.Left := Form.Scale96ToForm(8);
  List.BorderSpacing.Right := Form.Scale96ToForm(3);
  List.OnClickCheck := @ListCheck;
  List.OnClick := @ListSelect;

  // the stored list, else what a scan finds (saved only on OK)
  if not LoadIncludes(FRoot, D) then Scan(D);
  List.Items.BeginUpdate;
  try
    for I := 0 to High(D) do AddDir(D[I].Dir, D[I].Used);
  finally
    List.Items.EndUpdate;
  end;
  if List.Count > 0 then List.ItemIndex := 0;
  ListSelect(nil);
  Count;
end;

destructor TIncludeDlg.Destroy;
begin
  Form.Free;
  inherited Destroy;
end;

procedure TIncludeDlg.AddDir(const Stored: string; Used: Boolean);
var
  I: Integer;
begin
  I := List.Items.Add(Stored);
  List.Checked[I] := Used;
end;

function TIncludeDlg.Scan(var Dirs: TIncludeDirs): Integer;
var
  L: TStringList;
  C: TCursor;
begin
  L := TStringList.Create;
  C := Screen.Cursor;
  Screen.Cursor := crHourGlass;
  try
    ScanHeaderDirs(FRoot, L);
    Result := MergeScanned(Dirs, L);
  finally
    Screen.Cursor := C;
    L.Free;
  end;
end;

function TIncludeDlg.Dirs: TIncludeDirs;
var
  I: Integer;
begin
  SetLength(Result, List.Count);
  for I := 0 to List.Count - 1 do
  begin
    Result[I].Dir := List.Items[I];
    Result[I].Used := List.Checked[I];
  end;
end;

procedure TIncludeDlg.Count;
var
  I, N: Integer;
begin
  N := 0;
  for I := 0 to List.Count - 1 do
    if List.Checked[I] then Inc(N);
  Status.Caption := Format('%d of %d directories in use', [N, List.Count]);
end;

procedure TIncludeDlg.ListCheck(Sender: TObject);
begin
  Count;
end;

procedure TIncludeDlg.ListSelect(Sender: TObject);
begin
  BtnRemove.Enabled := List.ItemIndex >= 0;
end;

procedure TIncludeDlg.AddClick(Sender: TObject);
var
  D: TSelectDirectoryDialog;
  S: string;
  I: Integer;
begin
  D := TSelectDirectoryDialog.Create(nil);
  try
    D.Title := 'Add an include directory';
    D.InitialDir := FRoot;
    if not D.Execute then Exit;
    S := StoredForm(FRoot, D.FileName);
  finally
    D.Free;
  end;
  I := List.Items.IndexOf(S);
  if I < 0 then AddDir(S, True)
  else List.Checked[I] := True;
  if I < 0 then I := List.Count - 1;
  List.ItemIndex := I;
  List.MakeCurrentVisible;
  ListSelect(nil);
  Count;
end;

{ off the list altogether: a scanned one comes back on Rescan (untick it to
  keep it off) }
procedure TIncludeDlg.RemoveClick(Sender: TObject);
var
  I: Integer;
begin
  I := List.ItemIndex;
  if I < 0 then Exit;
  List.Items.Delete(I);
  if I >= List.Count then I := List.Count - 1;
  List.ItemIndex := I;
  ListSelect(nil);
  Count;
end;

procedure TIncludeDlg.RescanClick(Sender: TObject);
var
  D: TIncludeDirs;
  I, N, Was: Integer;
begin
  D := Dirs;
  Was := Length(D);
  N := Scan(D);
  for I := Was to High(D) do AddDir(D[I].Dir, True);
  Count;
  Status.Caption := Status.Caption + Format('; the scan added %d', [N]);
end;

procedure TIncludeDlg.AllClick(Sender: TObject);
begin
  List.CheckAll(cbChecked);
  Count;
end;

procedure TIncludeDlg.NoneClick(Sender: TObject);
begin
  List.CheckAll(cbUnchecked);
  Count;
end;

function EditIncludeDirs(const Root: string): Boolean;
var
  Dlg: TIncludeDlg;
  N: Integer;
begin
  Result := False;
  Dlg := TIncludeDlg.Create(Root);
  try
    if Dlg.Form.ShowModal <> mrOK then Exit;
    SaveIncludes(Root, Dlg.Dirs);
    Result := True;
  finally
    Dlg.Free;
  end;
  N := LspRestartIncludes(Root);
  if N > 0 then
    Msg('Include directories saved; the language server restarts with them.')
  else
    Msg('Include directories saved; the language server gets them when it starts.');
end;

procedure CmdIncludeDirs;
var
  Root: string;
begin
  Root := LspIncludeRoot;
  if (Root = '') or not DirectoryExists(Root) then
    Fail('No project directory for include directories (open a C or C++ file).');
  EditIncludeDirs(Root);
end;

initialization
  RegisterCommand('include_dirs', @CmdIncludeDirs,
    'Show and edit the C/C++ include directories of the current project, which ' +
    'the language server (clangd) gets as -I flags.');
end.
