unit projpane;

{ The side pane, docked to the left of all editing windows, with a view per
  tab (viewtabs.pas): Project, a tree of the directory otb was started in
  (with the outline of the current file under it), and the views scripts
  and plugins add (view.define with pane = "left"). Every tab can be closed and
  opened again, as in the message pane. It collapses to a thin strip with a
  button that opens it again; the state, width, current tab and closed tabs
  are kept in ConfigDir/projectpane.

  Directories are read when they are first expanded (and again on each
  expansion, so new files show up). Hidden entries (".name") are left out.
  Double-click or Enter opens a file in the active window; Esc goes back to
  the editor.

  The outline of the current file (outline.pas) sits under the tree.

  Commands: view_project (open on Project / collapse), project_pane_focus,
  project_pane_refresh, project_open_file (used by the pane). }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, Controls, ExtCtrls, ComCtrls, StdCtrls, Buttons, Graphics,
  LCLType, LazFileUtils, FileUtil, Math, viewtabs;

type
  TProjectPane = class(TViewPane)
  private
    FPage: TPanel;           // the Project view: the tree, the outline under it
    FProjectView: TPaneView;
    FActRefresh, FActCollapse: Integer;
    FTree: TTreeView;
    FBar: TPanel;            // shown when collapsed
    FBtnExpand: TSpeedButton;
    FSplitter: TSplitter;
    FRoot: string;
    FCollapsed: Boolean;
    FOpenWidth: Integer;
    FShowHidden: Boolean;
    procedure SetOpenWidth(AValue: Integer);
    procedure SetShowHidden(AValue: Boolean);
    function FindNode(const Path: string; Expand: Boolean): TTreeNode;
    procedure ProjectShown(V: TPaneView; AShown: Boolean);
    procedure BtnCollapseClick(Sender: TObject);
    procedure BtnExpandClick(Sender: TObject);
    procedure BtnRefreshClick(Sender: TObject);
    procedure TreeExpanding(Sender: TObject; Node: TTreeNode; var AllowExpansion: Boolean);
    procedure TreeDblClick(Sender: TObject);
    procedure TreeKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure SplitterMoved(Sender: TObject);
    procedure Fill(PNode: TTreeNode; const Dir: string);
    function NodePath(N: TTreeNode): string;
    procedure OpenNode(N: TTreeNode);
    procedure SetCollapsed(AValue: Boolean);
  protected
    function GetPaneCollapsed: Boolean; override;
    procedure SetPaneCollapsed(AValue: Boolean); override;
  public
    constructor CreatePane(AOwner: TComponent; AParent: TWinControl);
    procedure SetRoot(const Dir: string);
    procedure Refresh;
    { selects the node of FileName, expanding its directories }
    procedure Reveal(const FileName: string);
    procedure FocusTree;
    { the file tree's and the outline's font; '' / 0 for the default }
    procedure SetTreeFont(const AName: string; ASize: Integer);
    procedure LoadState;
    procedure SaveState; override;
    { opens the pane on the Project view (its tab again if it was closed) }
    procedure ShowProject;
    { the entries of Dir as the pane lists them: directories first (Objects
      <> nil), then files }
    procedure ListDir(const Dir: string; List: TStrings);
    { the selected entry's full path, '' for none }
    function SelectedPath: string;
    { expands (or collapses) the directory Path; False if it is not there }
    function SetExpanded(const Path: string; AExpand: Boolean): Boolean;
    property Collapsed: Boolean read FCollapsed write SetCollapsed;
    { the width when open }
    property OpenWidth: Integer read FOpenWidth write SetOpenWidth;
    { list .hidden entries too }
    property ShowHidden: Boolean read FShowHidden write SetShowHidden;
    property Root: string read FRoot;
    property Tree: TTreeView read FTree;
    property ProjectView: TPaneView read FProjectView;
  end;

var
  ProjectPane: TProjectPane = nil;
  { the file project_open_file opens (set by the pane) }
  PaneFile: string = '';

implementation

uses
  Forms, main, commands, cmdbrief, cmdextra, edcore, buffers, outline;

{ again: compiling the units above can reset it (a uses cycle) }
{$WARN 5024 OFF}

const
  StripWidth = 22;
  DefaultWidth = 220;
  DirMark = 'dir';

{ TProjectPane }

constructor TProjectPane.CreatePane(AOwner: TComponent; AParent: TWinControl);
begin
  inherited Create(AOwner);
  BevelOuter := bvNone;
  Caption := '';
  FOpenWidth := DefaultWidth;
  Width := FOpenWidth;
  Align := alLeft;
  Parent := AParent;

  FStrip.Parent := Self;
  FActRefresh := FStrip.AddAction(#$E2#$9F#$B3, 'Refresh: read the directory (or this view) again', @BtnRefreshClick);  // ⟳
  FActCollapse := FStrip.AddAction(#$C2#$AB, 'Collapse the side pane', @BtnCollapseClick);    // «

  FPage := TPanel.Create(Self);
  FPage.BevelOuter := bvNone;
  FPage.Caption := '';

  FTree := TTreeView.Create(Self);
  FTree.Parent := FPage;
  FTree.Align := alClient;
  FTree.ReadOnly := True;
  FTree.RowSelect := True;
  FTree.ShowRoot := True;
  FTree.HideSelection := False;
  FTree.ToolTips := True;
  FTree.BorderStyle := bsNone;
  FTree.ScrollBars := ssAutoBoth;
  FTree.OnExpanding := @TreeExpanding;
  FTree.OnDblClick := @TreeDblClick;
  FTree.OnKeyDown := @TreeKeyDown;

  // the outline of the current file, under the file tree
  OutlineView := TOutlineView.CreateView(AOwner, FPage);

  FProjectView := TPaneView.Create('project', 'Project', vkBuiltin);
  FProjectView.Content := FPage;
  FProjectView.OnShown := @ProjectShown;
  FStrip.AddView(FProjectView);

  FBar := TPanel.Create(Self);
  FBar.Parent := Self;
  FBar.Align := alClient;
  FBar.BevelOuter := bvNone;
  FBar.Caption := '';
  FBar.Visible := False;
  FBtnExpand := TSpeedButton.Create(Self);
  FBtnExpand.Parent := FBar;
  FBtnExpand.Align := alTop;
  FBtnExpand.Height := 24;
  FBtnExpand.Flat := True;
  FBtnExpand.Caption := #$C2#$BB;            // »
  FBtnExpand.Hint := 'Show the side pane';
  FBtnExpand.ShowHint := True;
  FBtnExpand.OnClick := @BtnExpandClick;

  FSplitter := TSplitter.Create(AOwner);
  FSplitter.Parent := AParent;
  FSplitter.Align := alLeft;
  FSplitter.Width := 4;
  FSplitter.Left := Left + Width + 1;
  FSplitter.MinSize := 60;
  FSplitter.ResizeStyle := rsUpdate;
  FSplitter.OnMoved := @SplitterMoved;

  FStrip.ContentShown := True;
  ViewPanes[vhLeft] := Self;
end;

procedure TProjectPane.ProjectShown(V: TPaneView; AShown: Boolean);
begin
  // the outline works only while it can be seen
  if OutlineView <> nil then OutlineView.PaneShown(AShown);
end;

function TProjectPane.GetPaneCollapsed: Boolean;
begin
  Result := FCollapsed;
end;

procedure TProjectPane.SetPaneCollapsed(AValue: Boolean);
begin
  Collapsed := AValue;
end;

procedure TProjectPane.ShowProject;
begin
  ShowView(FProjectView, False);
end;

procedure TProjectPane.SetRoot(const Dir: string);
begin
  FRoot := ExcludeTrailingPathDelimiter(ExpandFileName(Dir));
  if FRoot = '' then FRoot := PathDelim;
  FProjectView.Title := ExtractFileName(FRoot);
  if FProjectView.Title = '' then FProjectView.Title := FRoot;
  FProjectView.Hint := 'Project: ' + FRoot;
  FStrip.Changed;
  Refresh;
end;

{ directories first, then files, each sorted without regard to case }
procedure TProjectPane.ListDir(const Dir: string; List: TStrings);
var
  Info: TSearchRec;
  Dirs, Files: TStringList;
  I: Integer;
begin
  List.Clear;
  Dirs := TStringList.Create;
  Files := TStringList.Create;
  try
    Dirs.CaseSensitive := False;
    Files.CaseSensitive := False;
    if FindFirstUTF8(IncludeTrailingPathDelimiter(Dir) + GetAllFilesMask,
      faAnyFile, Info) = 0 then
    try
      repeat
        if (Info.Name = '') or (Info.Name = '.') or (Info.Name = '..') then Continue;
        if (Info.Name[1] = '.') and not FShowHidden then Continue;
        if (Info.Attr and faDirectory) <> 0 then Dirs.Add(Info.Name)
        else Files.Add(Info.Name);
      until FindNextUTF8(Info) <> 0;
    finally
      FindCloseUTF8(Info);
    end;
    Dirs.Sort;
    Files.Sort;
    for I := 0 to Dirs.Count - 1 do List.AddObject(Dirs[I], TObject(1));
    for I := 0 to Files.Count - 1 do List.Add(Files[I]);
  finally
    Files.Free;
    Dirs.Free;
  end;
end;

procedure TProjectPane.Fill(PNode: TTreeNode; const Dir: string);
var
  L: TStringList;
  I: Integer;
  N: TTreeNode;
begin
  L := TStringList.Create;
  try
    ListDir(Dir, L);
    FTree.Items.BeginUpdate;
    try
      if PNode = nil then FTree.Items.Clear
      else PNode.DeleteChildren;
      for I := 0 to L.Count - 1 do
      begin
        N := FTree.Items.AddChild(PNode, L[I]);
        if L.Objects[I] <> nil then
        begin
          N.Data := Pointer(1);   // a directory
          N.HasChildren := True;  // read when expanded
        end;
      end;
    finally
      FTree.Items.EndUpdate;
    end;
  finally
    L.Free;
  end;
end;

function TProjectPane.SelectedPath: string;
begin
  if FTree.Selected = nil then Result := '' else Result := NodePath(FTree.Selected);
end;

{ the node of Path (under the root), expanding the directories on the way
  when Expand; nil when it is not in the tree }
function TProjectPane.FindNode(const Path: string; Expand: Boolean): TTreeNode;
var
  Rel, Part: string;
  N, C: TTreeNode;
  P: Integer;
begin
  Result := nil;
  if FRoot = '' then Exit;
  Rel := ExcludeTrailingPathDelimiter(ExpandFileName(Path));
  if CompareFilenames(Copy(Rel, 1, Length(FRoot) + 1),
    IncludeTrailingPathDelimiter(FRoot)) <> 0 then Exit;
  Delete(Rel, 1, Length(FRoot) + 1);
  N := nil;
  while Rel <> '' do
  begin
    P := Pos(PathDelim, Rel);
    if P = 0 then P := Length(Rel) + 1;
    Part := Copy(Rel, 1, P - 1);
    Delete(Rel, 1, P);
    if N = nil then C := FTree.Items.GetFirstNode else
    begin
      if not N.Expanded then
      begin
        if not Expand then Exit;
        N.Expand(False);
      end;
      C := N.GetFirstChild;
    end;
    while (C <> nil) and (C.Text <> Part) do C := C.GetNextSibling;
    if C = nil then Exit;
    N := C;
  end;
  Result := N;
end;

function TProjectPane.SetExpanded(const Path: string; AExpand: Boolean): Boolean;
var
  N: TTreeNode;
begin
  N := FindNode(Path, True);
  Result := (N <> nil) and (N.Data <> nil);
  if Result then N.Expanded := AExpand;
end;

procedure TProjectPane.SetOpenWidth(AValue: Integer);
begin
  FOpenWidth := Max(60, AValue);
  if not FCollapsed then
  begin
    Width := FOpenWidth;
    FSplitter.Left := Left + Width + 1;
  end;
  SaveState;
end;

procedure TProjectPane.SetShowHidden(AValue: Boolean);
begin
  if FShowHidden = AValue then Exit;
  FShowHidden := AValue;
  Refresh;
end;

function TProjectPane.NodePath(N: TTreeNode): string;
begin
  Result := '';
  while N <> nil do
  begin
    if Result = '' then Result := N.Text
    else Result := N.Text + PathDelim + Result;
    N := N.Parent;
  end;
  Result := IncludeTrailingPathDelimiter(FRoot) + Result;
end;

procedure TProjectPane.Refresh;
var
  Open: TStringList;
  Sel: string;
  I: Integer;
  N: TTreeNode;
begin
  if FRoot = '' then Exit;
  // keep the expanded directories and the selection
  Open := TStringList.Create;
  try
    for I := 0 to FTree.Items.Count - 1 do
      if FTree.Items[I].Expanded then Open.Add(NodePath(FTree.Items[I]));
    if FTree.Selected <> nil then Sel := NodePath(FTree.Selected) else Sel := '';
    Fill(nil, FRoot);
    I := 0;
    while I < FTree.Items.Count do
    begin
      N := FTree.Items[I];
      if (N.Data <> nil) and (Open.IndexOf(NodePath(N)) >= 0) then N.Expand(False);
      Inc(I);
    end;
    if Sel <> '' then Reveal(Sel);
  finally
    Open.Free;
  end;
end;

procedure TProjectPane.TreeExpanding(Sender: TObject; Node: TTreeNode;
  var AllowExpansion: Boolean);
begin
  if Node.Data <> nil then Fill(Node, NodePath(Node));
  AllowExpansion := True;
end;

procedure TProjectPane.OpenNode(N: TTreeNode);
begin
  if N = nil then Exit;
  if N.Data <> nil then
  begin
    N.Expanded := not N.Expanded;
    Exit;
  end;
  PaneFile := NodePath(N);
  MainForm.RunPaneCommand('project_open_file');
end;

procedure TProjectPane.TreeDblClick(Sender: TObject);
begin
  OpenNode(FTree.Selected);
end;

procedure TProjectPane.TreeKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if Key = VK_RETURN then
  begin
    Key := 0;
    OpenNode(FTree.Selected);
  end
  else if Key = VK_ESCAPE then
  begin
    Key := 0;
    MainForm.FocusActive;
  end;
end;

procedure TProjectPane.Reveal(const FileName: string);
var
  N: TTreeNode;
begin
  N := FindNode(FileName, True);
  if N <> nil then
  begin
    FTree.Selected := N;
    N.MakeVisible;
  end;
end;

procedure TProjectPane.SetTreeFont(const AName: string; ASize: Integer);
begin
  if AName <> '' then FTree.Font.Name := AName else FTree.Font.Name := 'default';
  FTree.Font.Size := ASize;
  if ASize < 0 then FTree.Font.Size := 0;
  if OutlineView <> nil then OutlineView.SetTreeFont(AName, ASize);
end;

procedure TProjectPane.FocusTree;
begin
  ShowProject;
  if FTree.CanFocus then FTree.SetFocus;
  if (FTree.Selected = nil) and (FTree.Items.Count > 0) then
    FTree.Selected := FTree.Items.GetFirstNode;
end;

procedure TProjectPane.SetCollapsed(AValue: Boolean);
begin
  if FCollapsed = AValue then Exit;
  FCollapsed := AValue;
  if FCollapsed then
  begin
    if Width > StripWidth then FOpenWidth := Width;
    if ContainsControl(Screen.ActiveControl) then MainForm.FocusActive;
    FStrip.ContentShown := False;
    FStrip.Visible := False;
    FBar.Visible := True;
    Width := StripWidth;
    FSplitter.Visible := False;
  end
  else
  begin
    FBar.Visible := False;
    FStrip.Visible := True;
    Width := FOpenWidth;
    FSplitter.Visible := True;
    FSplitter.Left := Left + Width + 1;
    FStrip.ContentShown := True;
  end;
  SaveState;
end;

procedure TProjectPane.BtnCollapseClick(Sender: TObject);
begin
  Collapsed := True;
  MainForm.FocusActive;
end;

procedure TProjectPane.BtnExpandClick(Sender: TObject);
begin
  Collapsed := False;
  MainForm.FocusActive;
end;

procedure TProjectPane.BtnRefreshClick(Sender: TObject);
var
  V: TPaneView;
begin
  V := FStrip.Active;
  if (V = nil) or (V = FProjectView) then Refresh
  else if Assigned(OnScriptViewEvent) then OnScriptViewEvent(V, 'refresh', '', 0, nil);
end;

procedure TProjectPane.SplitterMoved(Sender: TObject);
begin
  if not FCollapsed then
  begin
    FOpenWidth := Width;
    SaveState;
  end;
end;

{ "open 220 closed=docker active=project" or "collapsed 220" }
procedure TProjectPane.LoadState;
var
  S: string;
  W: TStringList;
begin
  S := '';
  if FileExists(ConfigDir + 'projectpane') then
  try
    S := Trim(ReadFileText(ConfigDir + 'projectpane'));
  except
    S := '';
  end;
  W := TStringList.Create;
  try
    W.Delimiter := ' ';
    W.StrictDelimiter := True;
    W.DelimitedText := S;
    if W.Count >= 2 then
    begin
      FOpenWidth := StrToIntDef(W[1], DefaultWidth);
      if FOpenWidth < 60 then FOpenWidth := DefaultWidth;
    end;
    LoadViewWords(W);
    // no saved state yet (a first start): collapsed
    if W.Count = 0 then S := 'collapsed' else S := W[0];
  finally
    W.Free;
  end;
  if not FCollapsed then Width := FOpenWidth;
  FCollapsed := not (S = 'collapsed');   // force SetCollapsed to act
  SetCollapsed(S = 'collapsed');
end;

procedure TProjectPane.SaveState;
var
  S: string;
begin
  if FCollapsed then S := 'collapsed' else S := 'open';
  try
    ForceDirectories(ConfigDir);
    WriteFileText(ConfigDir + 'projectpane', S + ' ' + IntToStr(FOpenWidth) + ViewWords);
  except
  end;
end;

{ ---- commands ---- }

procedure CmdViewProject;
begin
  if ProjectPane = nil then Exit;
  // open on Project; collapse when Project is what it shows
  if ProjectPane.Collapsed or (ProjectPane.Strip.Active <> ProjectPane.ProjectView) then
    ProjectPane.ShowProject
  else
    ProjectPane.Collapsed := True;
  if ProjectPane.Collapsed then Msg('Project pane collapsed.')
  else
  begin
    if MainForm.ActiveFrame.Buffer.FileName <> '' then
      ProjectPane.Reveal(MainForm.ActiveFrame.Buffer.FileName);
    Msg('Project pane: ' + ProjectPane.Root);
  end;
end;

procedure CmdProjectPaneFocus;
begin
  if ProjectPane = nil then Exit;
  ProjectPane.ShowProject;
  if MainForm.ActiveFrame.Buffer.FileName <> '' then
    ProjectPane.Reveal(MainForm.ActiveFrame.Buffer.FileName);
  ProjectPane.FocusTree;
  Msg('Project pane: Enter opens, Esc returns to the editor.');
end;

procedure CmdProjectPaneRefresh;
begin
  if ProjectPane <> nil then ProjectPane.Refresh;
end;

procedure CmdProjectOpenFile;
var
  B: TBuffer;
begin
  if PaneFile = '' then Exit;
  B := MainForm.OpenBuffer(PaneFile);
  MainForm.OpenInWindow(B);
  if B.TotalLines = 1 then
    Msg(Format('%s: 1 line', [B.FileName]))
  else
    Msg(Format('%s: %d lines', [B.FileName, B.TotalLines]));
end;

initialization
  RegisterCommand('view_project', @CmdViewProject, 'Open or collapse the project pane (the start directory''s files).');
  RegisterCommand('project_pane_focus', @CmdProjectPaneFocus, 'Move to the project pane (Enter opens a file, Esc returns).');
  RegisterCommand('project_pane_refresh', @CmdProjectPaneRefresh, 'Read the project pane''s directories again.');
  RegisterCommand('project_open_file', @CmdProjectOpenFile, 'Open the file chosen in the project pane.');
end.
