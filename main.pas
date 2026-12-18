unit main;

{ Main window: hosts the tiled editor windows, the Brief-style message /
  prompt line and the status bar. Owns buffers, the keymap and the Lua host.

  Keys and menu items run commands. Commands are built in (Pascal, see
  commands.pas); a user's Lua command of the same name replaces one. The
  editor runs no Lua unless the user provides some (init.lua, commands). }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, StrUtils, Math, Forms, Controls, Graphics, Dialogs, ExtCtrls,
  StdCtrls, ComCtrls, LCLType, LCLIntf, LazUTF8, LazFileUtils, Clipbrd, URIParser,
  SynEdit, SynEditKeyCmds, SynEditPointClasses,
  buffers, editorframe, winlayout, mdiwin, luahost, keynames, menubar;

type
  { the footer of MainForm.Choose for the item Index }
  TChooseFooter = function(Index: Integer): string of object;

  { key binding -> command, sorted by key (byte order). Replaces
    TFPGMap<string, string>, whose inline methods reach protected parts of
    TFPSMap and so are never inlined outside fgl (compiler note 6058). }
  TKeyMapEntry = record
    Key, Data: string;
  end;

  TKeyMap = class
  private
    FItems: array of TKeyMapEntry;
    FCount: Integer;
    function GetKey(Index: Integer): string;
    function GetData(Index: Integer): string;
    { True with the key's index, else False with where it would go }
    function Find(const AKey: string; out Index: Integer): Boolean;
  public
    function IndexOf(const AKey: string): Integer;
    function TryGetData(const AKey: string; out AData: string): Boolean;
    procedure AddOrSetData(const AKey, AData: string);
    procedure Delete(Index: Integer);
    procedure Clear;
    property Count: Integer read FCount;
    property Keys[Index: Integer]: string read GetKey;
    property Data[Index: Integer]: string read GetData;
  end;

  { TMainForm }

  TMainForm = class(TForm)
    HiddenHost: TPanel;
    MsgLabel: TLabel;
    MsgPanel: TPanel;
    PromptEdit: TEdit;
    PromptLabel: TLabel;
    StatusBar: TStatusBar;
    WindowHost: TPanel;
    ZoomHost: TPanel;
    procedure FormCloseQuery(Sender: TObject; var CanClose: Boolean);
    procedure FormCreate(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
    procedure FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure FormShow(Sender: TObject);
    procedure PromptEditKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure WindowHostClick(Sender: TObject);
    procedure ZoomHostClick(Sender: TObject);
  private
    FBuffers: TBufferList;
    FFrames: TList;
    FActive: TEditorFrame;
    FLua: TLuaHost;
    FKeyMap: TKeyMap;
    FLastCommand: string;
    FConsecutive: Integer;
    FBusy: Integer;
    FSuppressChar: Boolean;
    FCapturing: Boolean;
    FCapturedKey: string;
    FPrompting: Boolean;
    FPromptOK: Boolean;
    FAbort: Boolean;
    FRecording: Boolean;
    FMacro: TStringList;
    FMacroKeyIndex: Integer;
    FPlayQueue: TStringList;
    FPlayPos: Integer;
    FPlaying: Boolean;
    FZoomFrame: TEditorFrame;
    FZoomParent: TWinControl;
    FPendingFrames: TList;
    FPendingBuffers: TList;
    FUndoBuffer: TBuffer;
    FUndoOpen: Boolean;
    FExitApproved: Boolean;
    FContextSaved: Boolean;
    FExitPending: Boolean;
    FReloadPending: Boolean;
    FLastError: string;
    FCurrentKey: string;
    FLargeCheckQueued: Boolean;
    FEditLocks: Integer;        // BeginEditLock calls not yet ended
    FStopRequested: Boolean;    // Esc, or closing the window, while locked
    FHintPanel: Integer;        // the status bar panel under the mouse
    FMsgWidth: Integer;         // the message panel's chosen width (96 dpi pixels)
    FMsgDrag: Boolean;          // dragging the message panel's edge
    FMsgDragX, FMsgDragW: Integer;   // where the drag began, and the width then
    FMenuBar: TOtbMenuBar;
    FBindOrder: TStringList;   // keys in the order they were bound
    FMenuKeysDirty: Boolean;
    // files opened since the last report of how fast that was
    FOpenCount: Integer;
    FOpenUs: Int64;
    FOpenFile: string;
    FOpenLines: Int64;
    FOpenBytes: Int64;
    FOpenMsg: string;           // the message line when the first one began
    FOpenQueued: Boolean;
    FMenuCmd, FMenuCaption: string;
    FMenuDepth: Integer;
    FUseDialogs: Boolean;
    FDialogMap: TStringList;
    FMode: string;              // '' or the key mode (vi: normal, visual)
    FMdi: Boolean;              // window mode: Multi-Edit style MDI children
    FPendingControls: TList;    // split panels and MDI children to free
    FNbr: TList;
    FTargets: TList;            // script target stack (TEditorFrame)
    FTargetOwned: TList;        // per target: Pointer(1) = a work view to free
    FStartMode: string;         // the keymap's starting mode
    FKeymapName: string;
    FPrefixes: TStringList;     // the leading keys of multi-key bindings
    FPrefixesDirty: Boolean;
    procedure ChildActivateRequest(Sender: TObject);
    procedure ChildCloseRequest(Sender: TObject);
    procedure ChildStateChange(Sender: TObject);
    procedure StatusBarMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Integer);
    procedure StatusBarMouseDown(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
    procedure StatusBarMouseUp(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
    procedure StatusBarDblClick(Sender: TObject);
    procedure StatusBarResize(Sender: TObject);
    function OnMsgEdge(X: Integer): Boolean;
    function MaxMsgWidth: Integer;
    procedure SetMsgWidth(W: Integer; Save: Boolean);
    procedure FitMsgPanel;
    procedure StatusBarShowHint(var HintStr: string; var CanShow: Boolean;
      var HintInfo: THintInfo);
    function StatusPanelRect(Index: Integer): TRect;
    procedure WindowHostResize(Sender: TObject);
    procedure FormBoundsChanged(Sender: TObject);
    procedure DisposeTree(C: TControl);
    function ChildFrame(C: TMdiChild): TEditorFrame;
    function CreateChild: TMdiChild;
    function GetEditFrame: TEditorFrame;
    procedure NoTarget;
    function ModeKey(const AMode, Key: string): string;
    procedure BuildPrefixes;
    procedure AsyncMenuCommand(Data: PtrInt);
    procedure AsyncOpenMenu(Data: PtrInt);
    procedure FrameKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure FrameUTF8KeyPress(Sender: TObject; var UTF8Key: TUTF8Char);
    procedure TypingOverBlock;
    procedure FrameActivate(Sender: TObject);
    procedure FrameStatus(Sender: TObject);
    procedure ExecuteTop(const ACmd: string; KeyIndex: Integer);
    procedure AfterCommand;
    procedure FreePending;
    procedure RetireFrame(F: TEditorFrame);
    procedure InitScripts;
    procedure SetupScriptDirs;
    procedure RunStartupScript(Data: PtrInt);
    procedure RestoreFileLayouts;
    procedure LargeProgressMsg(const Msg: string);
    procedure AsyncLargeCheck(Data: PtrInt);
    function NextEntry(const Kind: Char; out Value: string): Boolean;
  public
    { the last gutter click (absolute 1-based line, part name) and the
      command run on a click ('' : a script mark's hint is shown) }
    GutterClickLine: Int64;
    GutterClickPart: string;
    GutterClickCommand: string;
    { runs a command once the menu that chose it has closed }
    procedure MenuCommand(const ACommand, ACaption: string);
    { the key bound to a command, for menus ('' if none) }
    function KeyForCommand(const Command: string): string;
    procedure FocusActive;
    { a script error: the message line, the Errors tab in full, stderr }
    procedure ReportError(const Err: string);
    procedure GutterClicked(Sender: TObject; Line: Integer; const Part: string);
    { redraws every window's gutter (marks or gutter options changed) }
    procedure RefreshGutters;
    { runs a command for the project pane (ignored while one runs) }
    { runs a command for a pane, then focuses the editor (unless KeepFocus) }
    procedure RunPaneCommand(const ACmd: string; KeepFocus: Boolean = False);
    function ActiveEditor: TSynEdit;
    procedure UpdateStatus;
    function ClipboardText: string;
    function CommandExists(const ACmd: string): Boolean;
    procedure ListAllCommands(List: TStrings);
    { runs a line of Lua typed at the command prompt; "=expr" shows values }
    procedure RunLuaLine(const Code: string);
    procedure RunLuaFile(const FileName: string);
    { lets the window repaint and take input while a tool runs }
    procedure PumpMessages;
    property Macro: TStringList read FMacro;
    procedure ShowMsg(const S: string; IsError: Boolean = False);
    function GetKey(const APrompt: string): string;
    function Prompt(const APrompt, ADefault: string; out Value: string): Boolean;
    { Footer (if given) tells what to show below the list, in a smaller font,
      about the item selected }
    function Choose(const ATitle: string; Items: TStrings; Selected: Integer;
      Footer: TChooseFooter = nil): Integer;
    { dialogs: while a macro plays, the next entry (of Kind) answers instead
      of the user (True); RecordEntry adds an answer to a macro being recorded }
    function PlayEntry(Kind: Char; out Value: string): Boolean;
    procedure RecordEntry(const Entry: string);
    { True while a command started from the menu runs: its questions then
      come up as dialogs instead of on the message line }
    { True while a menu command runs, and always with the dialogs option
      on: prompts then show dialogs instead of the message line }
    function FromMenu: Boolean;
    { no command, prompt or macro is running (timers may touch the text) }
    function Idle: Boolean;
    procedure BeginBusy;
    procedure EndBusy;
    { editing is off in every window (they can still be scrolled) until
      EndEditLock, while a tool works on the files; nests }
    procedure BeginEditLock;
    procedure EndEditLock;
    function EditLocked: Boolean;
    { while locked: the user asked the tool to stop (Esc, or closing otb) }
    property StopRequested: Boolean read FStopRequested;
    { the whole text of a status bar panel that is too narrow to show it,
      else '' }
    function TruncatedStatus(Index: Integer): string;
    { what goes on in the background: the last status bar panel ('' none) }
    procedure ShowActivity(const S: string);
    { with the dialogs option on, a key bound to a Brief prompt command runs
      its dialog command instead (unless Lua overrides the command) }
    function KeyCommand(const ACmd: string): string;
    { the key-to-dialog table KeyCommand uses (name=dialog command) }
    procedure SetDialogCommand(const ACmd, ADialog: string);
    procedure ResetDialogMap;
    property DialogMap: TStringList read FDialogMap;
    { runs a command as if it was chosen from the menu (once the current
      command or script is done) }
    procedure QueueMenuCommand(const ACmd: string);
    { ShowBuffers: an open dialog also lists the open buffers (splitting) }
    function FileDialog(SaveMode, MustExist: Boolean; const ATitle, AFileName: string;
      out FileName: string; ShowBuffers: Boolean = False): Boolean;
    function RunCommand(const ACmd: string): Boolean;
    function RunKey(const KeyName: string): Boolean;
    procedure Bind(const KeySpec, Command: string);
    procedure Unbind(const KeySpec: string);
    { "mode:Key Key2" -> canonical form ('' when not understood). A mode
      prefix (lower case) puts the binding in that mode's table; several
      space separated keys make a multi-key binding (Ctrl+K Ctrl+C). }
    function NormalizeBinding(const Spec: string): string;
    { removes every binding (before loading another keymap) }
    procedure ClearKeys;
    { the command bound to Key (or a key sequence) in the current mode }
    function LookupKey(const Key: string; out Cmd: string): Boolean;
    { Key starts a multi-key binding in the current mode }
    function IsKeyPrefix(const Key: string): Boolean;
    { after First (a prefix), reads keys until they make a binding }
    function ReadChord(const First: string; out Cmd: string): Boolean;
    { key modes: '' is the plain table; in another mode only that mode's
      bindings work and unbound keys do nothing (vi normal mode) }
    procedure SetMode(const AMode: string);
    property Mode: string read FMode;
    property StartMode: string read FStartMode write FStartMode;
    property KeymapName: string read FKeymapName write FKeymapName;
    property BindOrder: TStringList read FBindOrder;
    procedure SetActiveFrame(F: TEditorFrame);
    function NewFrame: TEditorFrame;
    { window mode: Brief tiles (False) or Multi-Edit MDI children (True) }
    procedure SetWindowMode(AMdi: Boolean);
    { MDI: a new child window showing B, placed like a new MDI window }
    function NewChild(B: TBuffer): TMdiChild;
    { shows B the way the window mode opens files: a new MDI child (or the
      one already showing it), or the active window in Brief mode }
    procedure OpenInWindow(B: TBuffer);
    function ActiveChild: TMdiChild;
    procedure ActivateChild(C: TMdiChild);
    { makes C the active window (its last focused tile) }
    procedure ChildActivate(C: TMdiChild);
    function CloseChild(C: TMdiChild): Boolean;
    procedure ListChildren(List: TList);
    procedure UpdateChildren;
    procedure ArrangeChildren(const How: string);
    function SplitActive(Dir: TDirection; out Msg: string): Boolean;
    function FocusDir(Dir: TDirection): Boolean;
    function DeleteDir(Dir: TDirection; out Msg: string): Boolean;
    { the window next to the active one on side Dir (the one DeleteDir removes) }
    { the frames of the tile tree FActive is in (do not free or keep) }
    function NeighborFrames: TList;
    function NeighborOf(Dir: TDirection): TEditorFrame;
    function CloseActiveWindow: Boolean;
    function MoveActiveEdge(Edge: TDirection; Cells: Integer): Boolean;
    function ToggleZoom: Boolean;
    procedure Unzoom;
    { says on the message line how fast the files just opened were }
    procedure ReportOpen(Data: PtrInt);
    function OpenBuffer(const FileName: string): TBuffer;
    function NewBuffer: TBuffer;
    procedure CloseBuffer(B: TBuffer);
    procedure ShowBufferInActive(B: TBuffer);
    function ToggleRecording: Boolean;
    function Playback: Boolean;
    function PlayEntries(Entries: TStrings): Boolean;
    procedure EndUndoGroup;
    procedure ApplyOptionsAll;
    { large files: move the buffer's window so AbsLine is inside it (and
      KeepLine too, if > 0), keeping every window on that buffer in place }
    procedure RecenterLarge(B: TBuffer; AbsLine, KeepLine: Int64);
    { large files: loads B's window again after its collapsed folds changed,
      keeping every window on it in place (buffers.LargeRefresh) }
    procedure RefreshLarge(B: TBuffer);
    { large files: opens the folds that hide any of absolute lines A..Z }
    procedure RevealLarge(B: TBuffer; A, Z: Int64);
    { repaints the windows on B (its folds changed) }
    procedure RepaintLarge(B: TBuffer);
    { raises a modal dialog that has just opened (PrepareModal) }
    procedure RaiseModal(Data: PtrInt);
    procedure BigFoldsChangedEv(Sender: TObject);
    procedure BigFoldClicked(Sender: TObject; Line: Integer; const Part: string);
    { recenters when AbsLine is outside F's window, or (WithMargin) close
      to an edge of it }
    procedure EnsureLargeWindow(F: TEditorFrame; AbsLine: Int64; WithMargin: Boolean);
    procedure RequestExit;
    procedure RequestReload;
    { opens the menu bar for keyboard use, once the current command is done }
    procedure OpenMenu;
    { refresh the key names shown in the menu after the next command }
    procedure MenuKeysChanged;
    { menu items: gray out what has no command or does not apply now }
    function MenuItemAvailable(const Cmd: string): Boolean;
    { menu items whose caption depends on the state of things }
    function MenuItemCaption(const Cmd, ACaption: string): string;
    property MenuBar: TOtbMenuBar read FMenuBar;
    { the window commands work on: the active one, or while a script runs
      buf.with / win.with, its target }
    property ActiveFrame: TEditorFrame read GetEditFrame;
    { the window that has the focus, whatever a script targets }
    property FocusFrame: TEditorFrame read FActive;
    { script targets (buf.with / win.with): commands and ed.* act on the
      target until PopTarget. A buffer gets an invisible view of its own;
      window layout commands refuse while a target is set. }
    procedure PushTargetBuffer(B: TBuffer);
    procedure PushTargetFrame(F: TEditorFrame);
    procedure PopTarget;
    function Targeting: Boolean;
    function FrameById(AId: Integer): TEditorFrame;
    property Buffers: TBufferList read FBuffers;
    property Frames: TList read FFrames;
    property Mdi: Boolean read FMdi;
    { the "dialogs" option (default on) }
    property UseDialogs: Boolean read FUseDialogs write FUseDialogs;
    property KeyMap: TKeyMap read FKeyMap;
    property Lua: TLuaHost read FLua;
    property LastCommand: string read FLastCommand;
    property Consecutive: Integer read FConsecutive;
    property Recording: Boolean read FRecording;
    property Playing: Boolean read FPlaying;
    property LastError: string read FLastError;
    property CurrentKey: string read FCurrentKey write FCurrentKey;
  end;

var
  MainForm: TMainForm;

{ True when otb runs in WSL }
function OnWsl: Boolean;
{ readies a dialog made in code for ShowModal: it belongs to the main
  window (so the window manager keeps it above it, and they move to the
  front together), and it is raised and focused once it is up. In WSL
  (WSLg) a tool window's border becomes a normal one: there a tool window
  could open behind the main window, which the modal state had disabled,
  so neither seemed to respond. }
procedure PrepareModal(F: TForm);

implementation

uses
  {$IFDEF UNIX}BaseUnix, Unix,{$ENDIF} welcome, ctxnotice, diagnostics, luaapi, appearance, about, lsp, commands, defaults, edcore, cmdbrief, cmdextra, cmdtools, cmddlg,
  cmdemul, keymaps, cmdmdi, cmdfold, context, plugins, languages, folding,
  projpane, gutter, msgpane, outline, filewatch, instance, openfiles, taggen, tagfresh, settings, bracenav,
  extdeps, bigfold, viewtabs, viewcmds, splash, searchrace, SynEditTypes, filedlgx{$IFDEF LCLGTK2}, gtk2{$ENDIF};

{ again: compiling the units above can reset it (a uses cycle) }
{$WARN 5024 OFF}

{$R *.lfm}

{ TKeyMap }

function TKeyMap.GetKey(Index: Integer): string;
begin
  if (Index < 0) or (Index >= FCount) then
    raise EListError.CreateFmt('key index %d out of bounds', [Index]);
  Result := FItems[Index].Key;
end;

function TKeyMap.GetData(Index: Integer): string;
begin
  if (Index < 0) or (Index >= FCount) then
    raise EListError.CreateFmt('key index %d out of bounds', [Index]);
  Result := FItems[Index].Data;
end;

function TKeyMap.Find(const AKey: string; out Index: Integer): Boolean;
var
  Lo, Hi, Mid, C: Integer;
begin
  Lo := 0;
  Hi := FCount - 1;
  while Lo <= Hi do
  begin
    Mid := (Lo + Hi) div 2;
    C := CompareStr(FItems[Mid].Key, AKey);
    if C = 0 then
    begin
      Index := Mid;
      Exit(True);
    end;
    if C < 0 then Lo := Mid + 1 else Hi := Mid - 1;
  end;
  Index := Lo;
  Result := False;
end;

function TKeyMap.IndexOf(const AKey: string): Integer;
begin
  if not Find(AKey, Result) then Result := -1;
end;

function TKeyMap.TryGetData(const AKey: string; out AData: string): Boolean;
var
  I: Integer;
begin
  Result := Find(AKey, I);
  if Result then AData := FItems[I].Data else AData := '';
end;

procedure TKeyMap.AddOrSetData(const AKey, AData: string);
var
  I, J: Integer;
begin
  if Find(AKey, I) then
  begin
    FItems[I].Data := AData;
    Exit;
  end;
  if FCount = Length(FItems) then SetLength(FItems, Max(16, FCount * 2));
  for J := FCount downto I + 1 do FItems[J] := FItems[J - 1];
  FItems[I].Key := AKey;
  FItems[I].Data := AData;
  Inc(FCount);
end;

procedure TKeyMap.Delete(Index: Integer);
var
  J: Integer;
begin
  if (Index < 0) or (Index >= FCount) then
    raise EListError.CreateFmt('key index %d out of bounds', [Index]);
  for J := Index to FCount - 2 do FItems[J] := FItems[J + 1];
  Dec(FCount);
  FItems[FCount] := Default(TKeyMapEntry);
end;

procedure TKeyMap.Clear;
begin
  FItems := nil;
  FCount := 0;
end;

{ the remembered window mode ('brief' or 'mdi'); see the window_mode command }
function ReadWindowModeFile: string;
begin
  Result := '';
  if FileExists(ConfigDir + 'windowmode') then
    Result := ReadFileText(ConfigDir + 'windowmode');
end;

{ TMainForm - setup }

procedure LanguagesChanged; forward;

procedure TMainForm.FormCreate(Sender: TObject);
var
  I: Integer;
  B: TBuffer;
  F: TEditorFrame;
  Opened: TList;
  Named: TStringList;
  Scripted: Boolean;
  FilesNamed: Boolean;
begin
  FBuffers := TBufferList.Create(HiddenHost);
  FFrames := TList.Create;
  FPendingControls := TList.Create;
  FTargets := TList.Create;
  FTargetOwned := TList.Create;
  WindowHost.OnResize := @WindowHostResize;
  OnChangeBounds := @FormBoundsChanged;
  FMdi := LowerCase(Trim(ReadWindowModeFile)) = 'mdi';
  FPendingFrames := TList.Create;
  FPendingBuffers := TList.Create;
  FMacro := TStringList.Create;
  FPlayQueue := TStringList.Create;
  FKeyMap := TKeyMap.Create;
  FBindOrder := TStringList.Create;
  FPrefixes := TStringList.Create;
  FPrefixes.Sorted := True;
  FPrefixes.Duplicates := dupIgnore;
  // the mode panel also shows NORMAL / VISUAL (vi keymap)
  StatusBar.Panels[2].Width := Scale96ToForm(72);
  // hovering over a cut-off message shows all of it
  FHintPanel := -1;
  StatusBar.ShowHint := True;
  StatusBar.OnMouseMove := @StatusBarMouseMove;
  // the message panel (the leftmost): a new message widens it to fit (as far
  // as the window allows); dragging its right edge sets its width, kept in
  // ConfigDir/statusbar, which it never gets narrower than; a double-click
  // on the edge fits it to the message again
  StatusBar.OnMouseDown := @StatusBarMouseDown;
  StatusBar.OnMouseUp := @StatusBarMouseUp;
  StatusBar.OnDblClick := @StatusBarDblClick;
  StatusBar.OnResize := @StatusBarResize;
  FMsgWidth := 0;
  try
    if FileExists(ConfigDir + 'statusbar') then
      FMsgWidth := StrToIntDef(Trim(ReadFileText(ConfigDir + 'statusbar')), 0);
  except
    FMsgWidth := 0;
  end;
  if FMsgWidth <= 0 then FMsgWidth := ScaleFormTo96(StatusBar.Panels[0].Width);
  FitMsgPanel;
  Application.AddOnShowHintHandler(@StatusBarShowHint);
  FMenuBar := TOtbMenuBar.Create(Self);
  FMenuBar.OnCommand := @MenuCommand;
  FMenuBar.IsAvailable := @MenuItemAvailable;
  FMenuBar.CaptionFor := @MenuItemCaption;
  FMacroKeyIndex := -1;
  FUseDialogs := True;   // the dialogs option: prompts show dialogs
  FDialogMap := TStringList.Create;
  ResetDialogMap;
  OnGutterClickHook := @GutterClicked;
  OnBigFoldClickHook := @BigFoldClicked;
  LargeProgress := @LargeProgressMsg;
  LargeRefresh := @RefreshLarge;
  BigFoldStatus := @ShowActivity;
  BigFoldsChanged := @BigFoldsChangedEv;
  // the prompt line: the theme's panel colour, the prompt itself on bright
  // yellow (black on yellow reads in light and dark themes)
  MsgPanel.Color := clBtnFace;
  MsgPanel.Font.Color := clBtnText;
  MsgLabel.Font.Color := clBtnText;
  PromptLabel.Transparent := False;
  PromptLabel.Color := clYellow;
  PromptLabel.Font.Color := clBlack;

  OnLanguagesChanged := @LanguagesChanged;
  // editing context: kept in otb.db (context.pas), under this directory and
  // each file's
  SessionDir := GetCurrentDir;
  SplashStep('Clearing what an earlier otb left');
  CleanWorkTemp;   // working files a crashed otb left
  // the project pane, left of every editing window
  SplashStep('Loading the project pane');
  ProjectPane := TProjectPane.CreatePane(Self, Self);
  ProjectPane.SetRoot(SessionDir);
  ProjectPane.LoadState;
  OutlineView.LoadState;
  // the message pane, across the bottom above the status bar
  MessagePane := TMessagePane.CreatePane(Self, Self, MsgPanel);
  // the prompt line shows only while a typed prompt waits; messages go to
  // the status bar and the message pane
  MsgPanel.Visible := False;
  MessagePane.LoadState;
  for I := 1 to ParamCount do
    if ParamStr(I) = '--no-context' then ContextEnabled := False;
  // .otb folders (otb before 0.0.1.22) here and above here are brought up
  // to date (with the central store: moved into otb.db) now, as their
  // context is used at once. Those of the other directories where tags were
  // made: with the central store in the background, once the window is up;
  // with the local one when otb comes to each. The notice comes once the
  // window is up.
  SplashStep('Looking for older .otb folders to move');
  try
    MigrateLegacyAbove(SessionDir);
  except
  end;
  // the size and place it had when last closed here
  SplashStep('Restoring the window');
  try
    RestoreMainWindow;
  except
  end;

  // windows/buffers first, so init.lua can talk to them; their stored
  // folds wait for the languages
  FoldsReady := False;
  Opened := TList.Create;
  Named := TStringList.Create;
  try
    SplashStep('Opening files');
    CommandLineFiles(Named);
    FilesNamed := Named.Count > 0;
    for I := 0 to Named.Count - 1 do
      try
        SplashDetail(Named[I]);
        Opened.Add(OpenBuffer(Named[I]));
      except
        on E: Exception do ShowMsg(E.Message, True);
      end;
    if Opened.Count = 0 then Opened.Add(NewBuffer);
    if FMdi then
    begin
      // a window per file; a single one fills the window area
      WindowHost.Color := clAppWorkspace;
      for I := 0 to Opened.Count - 1 do
        NewChild(TBuffer(Opened[I]));
      if Opened.Count = 1 then ActiveChild.Maximize;
    end
    else
    begin
      F := NewFrame;
      F.Parent := WindowHost;
      F.Align := alClient;
      F.ShowBuffer(TBuffer(Opened[0]));
      SetActiveFrame(F);
    end;
  finally
    Named.Free;
    Opened.Free;
  end;

  SplashStep('Loading settings, scripts and plugins');
  FLua := TLuaHost.Create;
  InitScripts;
  FoldsReady := True;
  for I := 0 to FFrames.Count - 1 do
    with TEditorFrame(FFrames[I]) do
      if Buffer <> nil then
      begin
        ApplyStoredFolds;
        Editor.CaretXY := Point(Buffer.Caret.X, Max(1, Buffer.AbsToWin(Buffer.Caret.Y)));
        Editor.TopLine := Max(1, Buffer.AbsToWin(Buffer.TopLine));
      end;
  SplashStep('Watching files');
  InitFileWatch;
  InitOpenFiles;
  SplashStep('Checking the tags');
  AutoTagDir(SessionDir);   // after init.lua, which may set the option
  // no files named: carry on where the last session here stopped
  if FilesNamed then SplashStep('Restoring the files' + #39 + ' layouts')
  else SplashStep('Restoring the session');
  if not FilesNamed then
  try
    RestoreSession;
  except
    on E: Exception do ShowMsg('Session not restored: ' + E.Message, True);
  end
  else
  begin
    // named files: each one's window gets the split stored with the file
    RestoreFileLayouts;
    // and exiting keeps the directory's session unless the windows change
    SessionFromFiles := True;
    NoteSessionStart;
  end;
  Scripted := False;
  for I := 1 to ParamCount - 1 do
    if ParamStr(I) = '--run' then
    begin
      Application.QueueAsyncCall(@RunStartupScript, 0);
      Scripted := True;
    end;
  // the first time on this system: the Brief keys guide, and a look for ctags
  SplashStep('Finishing');
  MigrateRememberedInBackground;
  if not Scripted then
  begin
    MaybeShowWelcome;
    MaybeCheckExternal;
    MaybeShowContextNotice;
  end;
end;

{ files named at start-up: rebuilds the split stored with each file in the
  window that shows it (the Brief window area, or each MDI window) }
procedure TMainForm.RestoreFileLayouts;
var
  L, Fr: TList;
  I: Integer;
begin
  L := TList.Create;
  Fr := TList.Create;
  try
    if FMdi then
    begin
      ListChildren(L);
      for I := 0 to L.Count - 1 do
      begin
        Fr.Clear;
        ChildFrames(TMdiChild(L[I]), Fr);
        if Fr.Count = 1 then
        try
          RestoreFileLayout(TEditorFrame(Fr[0]));
        except
        end;
      end;
      UpdateChildren;
    end
    else if FFrames.Count = 1 then
    try
      RestoreFileLayout(TEditorFrame(FFrames[0]));
    except
    end;
  finally
    Fr.Free;
    L.Free;
  end;
end;

{ --run <file.lua>: run a Lua file once the window is up (used for tests
  and automation). It runs like a command. }
procedure TMainForm.RunStartupScript(Data: PtrInt);
var
  I: Integer;
  FN, Err: string;
begin
  FN := '';
  for I := 1 to ParamCount - 1 do
    if ParamStr(I) = '--run' then FN := ParamStr(I + 1);
  if FN = '' then Exit;
  Inc(FBusy);
  try
    if not FLua.RunFile(FN, Err) then ReportError(Err);
  finally
    Dec(FBusy);
    AfterCommand;
  end;
end;

procedure TMainForm.FormDestroy(Sender: TObject);
var
  I: Integer;
begin
  OnLanguagesChanged := nil;
  Application.RemoveOnShowHintHandler(@StatusBarShowHint);
  StopBackgroundMigration;
  SaveSearchCase;
  DoneTags;
  DoneFileWatch;
  DoneOpenFiles;
  LspShutdown;   // servers get shutdown / exit
  FreePending;
  for I := 0 to FFrames.Count - 1 do
    TEditorFrame(FFrames[I]).Free;
  FFrames.Clear;
  FBuffers.Free;
  FLua.Free;
  FKeyMap.Free;
  FBindOrder.Free;
  FPrefixes.Free;
  FMenuBar.Free;
  FMacro.Free;
  FPlayQueue.Free;
  FFrames.Free;
  FPendingFrames.Free;
  FPendingBuffers.Free;
  FPendingControls.Free;
  FNbr.Free;
  FTargets.Free;
  FTargetOwned.Free;
  FDialogMap.Free;
end;

{ kept for the session: the size to come back to after a maximized run }
procedure TMainForm.FormBoundsChanged(Sender: TObject);
begin
  NoteMainWindowBounds;
end;

procedure TMainForm.FormShow(Sender: TObject);
var
  Slow: string;
begin
  // the window is up: the start-up one goes, and a slow start says why
  if SplashShowing then
  begin
    Slow := HideSplash;
    if Slow <> '' then ShowMsg(Slow);
  end;
  // the menu items have widgets only now, so their key text can be set
  FMenuBar.ShowKeys(@KeyForCommand);
  FocusActive;
  UpdateStatus;
end;

procedure TMainForm.SetupScriptDirs;
var
  D: string;
begin
  FLua.ScriptDirs.Clear;
  // user overrides first
  D := GetEnvironmentVariable('OTB_SCRIPTS');
  if (D <> '') and DirectoryExists(D) then
    FLua.ScriptDirs.Add(ExcludeTrailingPathDelimiter(D));
  D := IncludeTrailingPathDelimiter(GetAppConfigDir(False)) + 'scripts';
  if DirectoryExists(D) then FLua.ScriptDirs.Add(D);
  D := BundledFile('scripts');
  if D <> '' then FLua.ScriptDirs.Add(ExcludeTrailingPathDelimiter(D));
end;

procedure TMainForm.InitScripts;
var
  Err, FN: string;
begin
  // built-in defaults first; init.lua (optional) adjusts them
  FMenuBar.Clear;
  LoadStartupKeymap;   // Brief unless another keymap was chosen
  LoadDefaultMenu;
  ResetDialogMap;
  LoadAppearance;      // colors.ini and fonts.ini, which init.lua can override
  LoadSearchCase;      // the case the last search used (the first time only)
  LoadSettings;        // settings.ini (the Settings dialog's), which init.lua can override
  SetupScriptDirs;
  ShutdownPlugins(FLua);   // a reload: the old state's plugins go first
  // and the views scripts made (their callbacks die with the state)
  if MessagePane <> nil then MessagePane.RemoveScriptViews;
  if ProjectPane <> nil then ProjectPane.RemoveScriptViews;
  // languages come from the scripts: buffers find theirs again at the end
  BeginLanguageBatch;
  ClearLanguages;
  FLua.Open;
  RegisterLuaApi(FLua);
  if not FLua.FinishRegistration(Err) then
    ReportError('Lua prelude: ' + Err)
  else
  begin
    // plugins, then init.lua (which can change what they set up)
    Err := LoadPlugins(FLua);
    if Err <> '' then ReportError('Plugin loader: ' + Err);
    FN := FLua.FindScript('init.lua');
    if (FN <> '') and not FLua.RunFile(FN, Err) then
      ReportError(Err);
  end;
  EndLanguageBatch;
  FMenuBar.Attach;
  FMenuBar.ShowKeys(@KeyForCommand);
  FMenuBar.UpdateEnabled;
  FMenuKeysDirty := False;
  LspInit;   // before the options go on the windows: they take its context menu
  ApplyOptionsAll;
end;

procedure LanguagesChanged;
var
  States: TStringList;
  F: TEditorFrame;
  I: Integer;
begin
  if (MainForm = nil) or (MainForm.Buffers = nil) then Exit;
  // new fold pairs read the text again, which drops the windows' folds:
  // keep them
  States := TStringList.Create;
  try
    for I := 0 to MainForm.FFrames.Count - 1 do
    begin
      F := TEditorFrame(MainForm.FFrames[I]);
      if (F.Buffer <> nil) and (F.Buffer.Folds <> nil) then
        States.AddObject(F.Editor.FoldState, F);
    end;
    MainForm.Buffers.UpdateLanguages;
    for I := 0 to States.Count - 1 do
    begin
      F := TEditorFrame(States.Objects[I]);
      if States[I] <> '' then
      try
        F.Editor.FoldState := States[I];
      except
      end;
    end;
  finally
    States.Free;
  end;
end;

{ status / messages }

procedure TMainForm.ShowMsg(const S: string; IsError: Boolean);
begin
  if IsError then
  begin
    MsgLabel.Font.Color := TColor($3030E0);   // a red that reads on light and dark
    Beep;
  end
  else
    MsgLabel.Font.Color := clBtnText;
  MsgLabel.Caption := S;
  StatusBar.Panels[0].Text := S;
  FitMsgPanel;
  if (MessagePane <> nil) and (Trim(S) <> '') then
    if IsError then MessagePane.Add(mtMessages, '! ' + S)
    else MessagePane.Add(mtMessages, S);
end;

function TMainForm.StatusPanelRect(Index: Integer): TRect;
var
  I: Integer;
begin
  Result := StatusBar.ClientRect;
  for I := 0 to Index - 1 do
    Inc(Result.Left, StatusBar.Panels[I].Width);
  // the last panel takes the rest
  if Index < StatusBar.Panels.Count - 1 then
    Result.Right := Min(Result.Right, Result.Left + StatusBar.Panels[Index].Width);
end;

function TMainForm.TruncatedStatus(Index: Integer): string;
var
  R: TRect;
begin
  Result := '';
  if (Index < 0) or (Index >= StatusBar.Panels.Count) then Exit;
  Result := StatusBar.Panels[Index].Text;
  R := StatusPanelRect(Index);
  // the panel's frame and the space around its text take a few pixels
  if (Pos(#10, Result) = 0) and
     (StatusBar.Canvas.TextWidth(Result) + Scale96ToForm(8) <= R.Right - R.Left) then
    Result := '';
end;

procedure TMainForm.ShowActivity(const S: string);
var
  P: TStatusPanel;
begin
  P := StatusBar.Panels[StatusBar.Panels.Count - 1];
  if P.Text <> S then P.Text := S;
end;

{ the right edge of the message panel is under X (a few pixels either side) }
function TMainForm.OnMsgEdge(X: Integer): Boolean;
begin
  Result := Abs(X - StatusBar.Panels[0].Width) <= Scale96ToForm(4);
end;

{ the widest the message panel can be: the panels after it keep their
  widths, and the last (activity) one keeps a little room }
function TMainForm.MaxMsgWidth: Integer;
var
  I: Integer;
begin
  Result := StatusBar.ClientWidth - Scale96ToForm(40);
  for I := 1 to StatusBar.Panels.Count - 2 do
    Dec(Result, StatusBar.Panels[I].Width);
end;

{ W in form pixels; Save keeps it as the chosen width (and in the config) }
procedure TMainForm.SetMsgWidth(W: Integer; Save: Boolean);
begin
  W := Max(Scale96ToForm(80), W);
  if Save then
  begin
    FMsgWidth := ScaleFormTo96(W);
    try
      ForceDirectories(ConfigDir);
      WriteFileText(ConfigDir + 'statusbar', IntToStr(FMsgWidth));
    except
    end;
  end;
  // a narrow window: the panels at the right stay in view
  W := Max(Scale96ToForm(80), Min(W, MaxMsgWidth));
  if StatusBar.Panels[0].Width <> W then StatusBar.Panels[0].Width := W;
end;

{ a new message is seen whole: the panel widens to fit it (as far as the
  window allows), and is never narrower than the width chosen by dragging;
  a shorter message puts it back to that width }
procedure TMainForm.FitMsgPanel;
var
  S: string;
  P: Integer;
begin
  if FMsgDrag then Exit;
  S := StatusBar.Panels[0].Text;
  P := Pos(#10, S);
  if P > 0 then S := Copy(S, 1, P - 1);   // the panel shows the first line
  SetMsgWidth(Max(Scale96ToForm(FMsgWidth),
    StatusBar.Canvas.TextWidth(S) + Scale96ToForm(16)), False);
end;

procedure TMainForm.StatusBarResize(Sender: TObject);
begin
  // the window changed: fit the message again (or back to the chosen width)
  if not FMsgDrag then FitMsgPanel;
end;

procedure TMainForm.StatusBarMouseDown(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
begin
  if (Button = mbLeft) and OnMsgEdge(X) then
  begin
    FMsgDrag := True;
    FMsgDragX := X;
    FMsgDragW := StatusBar.Panels[0].Width;
    SetCaptureControl(StatusBar);   // the release reaches us outside the bar too
    Application.CancelHint;
  end;
end;

procedure TMainForm.StatusBarMouseUp(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
begin
  if not FMsgDrag then Exit;
  FMsgDrag := False;
  SetCaptureControl(nil);
  SetMsgWidth(FMsgDragW + X - FMsgDragX, True);
end;

procedure TMainForm.StatusBarDblClick(Sender: TObject);
var
  P: TPoint;
begin
  P := StatusBar.ScreenToClient(Mouse.CursorPos);
  if not OnMsgEdge(P.X) then Exit;
  FMsgDrag := False;
  // as wide as the message (at least as wide as it is now)
  SetMsgWidth(Max(StatusBar.Panels[0].Width,
    StatusBar.Canvas.TextWidth(StatusBar.Panels[0].Text) + Scale96ToForm(16)), True);
end;

procedure TMainForm.StatusBarMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Integer);
var
  P: Integer;
begin
  if FMsgDrag then
  begin
    SetMsgWidth(FMsgDragW + X - FMsgDragX, False);
    Exit;
  end;
  if OnMsgEdge(X) then StatusBar.Cursor := crSizeWE else StatusBar.Cursor := crDefault;
  // LCL keeps one hint per control: moving to another panel starts afresh
  P := StatusBar.GetPanelIndexAt(X, Y);
  if P = FHintPanel then Exit;
  FHintPanel := P;
  Application.CancelHint;
  Application.ActivateHint(Mouse.CursorPos);
end;

procedure TMainForm.StatusBarShowHint(var HintStr: string; var CanShow: Boolean;
  var HintInfo: THintInfo);
var
  P: Integer;
begin
  if HintInfo.HintControl <> StatusBar then Exit;
  P := StatusBar.GetPanelIndexAt(HintInfo.CursorPos.X, HintInfo.CursorPos.Y);
  HintStr := TruncatedStatus(P);
  CanShow := HintStr <> '';
  if not CanShow then Exit;
  HintInfo.CursorRect := StatusPanelRect(P);
  // time to read it, and no wider than the window
  HintInfo.HideTimeout := Max(5000, 60 * Length(HintStr));
  HintInfo.HintMaxWidth := Max(Scale96ToForm(200), Width - Scale96ToForm(40));
end;

procedure TMainForm.ReportError(const Err: string);
var
  First: string;
  P: Integer;
begin
  FLastError := Err;
  First := Err;
  P := Pos(#10, First);
  if P > 0 then SetLength(First, P - 1);
  ShowMsg(First, True);
  if MessagePane <> nil then MessagePane.Add(mtErrors, Err);
  {$IFDEF UNIX}
  if IsConsole or (TextRec(StdErr).Mode <> fmClosed) then
    WriteLn(StdErr, Err);
  {$ENDIF}
end;

procedure TMainForm.UpdateStatus;
var
  Ed: TSynEdit;
begin
  if (FActive = nil) or (FActive.Buffer = nil) then Exit;
  Ed := FActive.Editor;
  StatusBar.Panels[1].Text := Format('Line: %d  Col: %d',
    [FActive.Buffer.WinToAbs(Ed.CaretY), Ed.CaretX]);
  if FEditLocks > 0 then
    StatusBar.Panels[2].Text := 'Locked'
  else if FMode <> '' then
    StatusBar.Panels[2].Text := UpperCase(FMode)
  else if Ed.InsertMode then
    StatusBar.Panels[2].Text := 'Ins'
  else
    StatusBar.Panels[2].Text := 'Ovr';
  StatusBar.Panels[3].Text := MarkModeToStr(FActive.MarkMode);
  if FRecording then StatusBar.Panels[4].Text := 'REC'
  else StatusBar.Panels[4].Text := '';
  if FActive.Buffer <> nil then
    Caption := 'OTB - ' + FActive.Buffer.DisplayName;
  UpdateChildren;
end;

procedure TMainForm.FocusActive;
begin
  if (FActive <> nil) and not FPrompting and Visible and
     FActive.Editor.IsVisible and FActive.Editor.CanFocus then
    FActive.Editor.SetFocus;
end;

function TMainForm.ActiveEditor: TSynEdit;
begin
  Result := FActive.Editor;
end;

procedure TMainForm.FrameActivate(Sender: TObject);
begin
  if (Sender <> FActive) and (FBusy = 0) then
    SetActiveFrame(TEditorFrame(Sender));
end;

procedure TMainForm.FrameStatus(Sender: TObject);
var
  I: Integer;
  F: TEditorFrame;
begin
  F := TEditorFrame(Sender);
  // every window on the buffer needs its title (modified flag); undo back to
  // the saved text clears the flag without a SynEdit "modified" change
  for I := 0 to FFrames.Count - 1 do
    if TEditorFrame(FFrames[I]).Buffer = F.Buffer then
      TEditorFrame(FFrames[I]).UpdateTitle;
  if F = FActive then UpdateStatus;
  if (F.Buffer <> nil) and F.Buffer.IsLarge and (FBusy = 0) and not FLargeCheckQueued then
  begin
    FLargeCheckQueued := True;
    Application.QueueAsyncCall(@AsyncLargeCheck, PtrInt(F));
  end;
end;

{ Typing, mouse clicks and wheel scrolling move inside a large file's
  window without running a command; this catches up afterwards. }
procedure TMainForm.AsyncLargeCheck(Data: PtrInt);
var
  F: TEditorFrame;
  B: TBuffer;
  Ed: TSynEdit;
  Margin, Mid: Integer;
begin
  FLargeCheckQueued := False;
  F := TEditorFrame(Data);
  if (FBusy > 0) or FPrompting or FCapturing or (FFrames.IndexOf(F) < 0) then Exit;
  B := F.Buffer;
  if not B.IsLarge then Exit;
  Ed := F.Editor;
  Margin := Max(200, Ed.LinesInWindow * 3);
  // scrolled (wheel / scrollbar) near an edge with the cursor elsewhere:
  // bring the cursor to the middle of the screen, as Brief does
  if ((Ed.TopLine + Ed.LinesInWindow > Ed.Lines.Count - Margin) and (B.LinesAfter > 0)) or
     ((Ed.TopLine < Margin) and (B.WinBase > 0)) then
    if (Ed.CaretY < Ed.TopLine) or (Ed.CaretY >= Ed.TopLine + Ed.LinesInWindow) then
    begin
      Mid := Ed.TopLine + Ed.LinesInWindow div 2;
      Ed.CaretXY := Point(Ed.CaretX, Max(1, Min(Mid, Ed.Lines.Count)));
    end;
  Inc(FBusy);
  try
    EnsureLargeWindow(F, B.WinToAbs(Ed.CaretY), True);
  finally
    Dec(FBusy);
  end;
  if F = FActive then UpdateStatus;
end;

procedure TMainForm.LargeProgressMsg(const Msg: string);
begin
  ShowMsg(Msg);
  if Visible then
  begin
    StatusBar.Repaint;
    Application.ProcessMessages;
  end;
end;

type
  TFramePos = record
    F: TEditorFrame;
    AbsY, AnchorAbs: Int64;
    X, TopOff: Integer;
    // a selection made without a mark (absolute lines)
    HasSel: Boolean;
    SelBY, SelEY: Int64;
    SelBX, SelEX: Integer;
    SelMode: TSynSelectionMode;
  end;
  TFramePosArray = array of TFramePos;

{ where every window on large buffer B is, in absolute lines }
function OnWsl: Boolean;
begin
  Result := GetEnvironmentVariable('WSL_DISTRO_NAME') <> '';
end;

procedure PrepareModal(F: TForm);
begin
  if (MainForm <> nil) and (F <> MainForm) then
  begin
    F.PopupMode := pmExplicit;
    F.PopupParent := MainForm;
  end;
  if OnWsl then
    case F.BorderStyle of
      bsSizeToolWin: F.BorderStyle := bsSizeable;
      bsToolWindow: F.BorderStyle := bsSingle;
    end;
  // runs inside ShowModal's loop, once the window is shown
  if MainForm <> nil then
    Application.QueueAsyncCall(@MainForm.RaiseModal, PtrInt(F));
end;

procedure TMainForm.RaiseModal(Data: PtrInt);
var
  I: Integer;
  F: TForm;
begin
  // the dialog may be gone already
  F := nil;
  for I := 0 to Screen.FormCount - 1 do
    if PtrInt(Screen.Forms[I]) = Data then F := Screen.Forms[I];
  if (F = nil) or not F.Visible or not (fsModal in F.FormState) then Exit;
  {$IFDEF LCLGTK2}
  // LCL leaves a modal form transient only for the application's window
  // group (WM_TRANSIENT_FOR is GTK's hidden leader window); a window
  // manager that does not stack by group (WSLg) may then put it behind
  // the main window. Name the main window as its parent.
  if F.HandleAllocated and HandleAllocated then
  begin
    gtk_window_set_transient_for(PGtkWindow(F.Handle), PGtkWindow(Handle));
    gtk_window_present(PGtkWindow(F.Handle));
  end;
  {$ENDIF}
  F.BringToFront;
  if F.CanFocus then F.SetFocus;
end;

function SaveLargePlaces(Frames: TList; B: TBuffer): TFramePosArray;
var
  I, N: Integer;
  F: TEditorFrame;
begin
  Result := nil;
  SetLength(Result, Frames.Count);
  N := 0;
  for I := 0 to Frames.Count - 1 do
  begin
    F := TEditorFrame(Frames[I]);
    if F.Buffer <> B then Continue;
    Result[N].F := F;
    Result[N].AbsY := B.WinToAbs(F.Editor.CaretY);
    Result[N].X := F.Editor.CaretX;
    Result[N].TopOff := F.Editor.CaretY - F.Editor.TopLine;
    if F.MarkMode <> mmNone then
      Result[N].AnchorAbs := B.WinToAbs(F.Anchor.Y)
    else
      Result[N].AnchorAbs := -1;
    Result[N].HasSel := (F.MarkMode = mmNone) and F.Editor.SelAvail;
    if Result[N].HasSel then
    begin
      Result[N].SelBY := B.WinToAbs(F.Editor.BlockBegin.Y);
      Result[N].SelBX := F.Editor.BlockBegin.X;
      Result[N].SelEY := B.WinToAbs(F.Editor.BlockEnd.Y);
      Result[N].SelEX := F.Editor.BlockEnd.X;
      Result[N].SelMode := F.Editor.SelectionMode;
    end;
    Inc(N);
  end;
  SetLength(Result, N);
end;

{ puts the windows back after B's window moved or its folds changed; a
  line now in a collapsed fold goes to the fold's first line }
procedure RestoreLargePlaces(B: TBuffer; const Pos: TFramePosArray);
var
  I, L, Cnt: Integer;
  F: TEditorFrame;
  Lost: Boolean;
  WB, WE: Int64;
begin
  Cnt := B.Master.Lines.Count;
  Lost := False;
  for I := 0 to High(Pos) do
  begin
    F := Pos[I].F;
    L := EnsureRange(B.AbsToWin(Pos[I].AbsY), 1, Max(1, Cnt));
    F.Editor.CaretXY := Point(Pos[I].X, L);
    F.Editor.TopLine := Max(1, L - Pos[I].TopOff);
    if Pos[I].AnchorAbs > 0 then
    begin
      if (B.AbsToWin(Pos[I].AnchorAbs) >= 1) and (B.AbsToWin(Pos[I].AnchorAbs) <= Cnt) then
        F.SetAnchorLine(B.AbsToWin(Pos[I].AnchorAbs))
      else
      begin
        F.SetMark(mmNone);
        Lost := True;
      end;
    end
    else if Pos[I].HasSel then
    begin
      WB := B.AbsToWin(Pos[I].SelBY);
      WE := B.AbsToWin(Pos[I].SelEY);
      if (WB >= 1) and (WE >= WB) and (WE <= Cnt) then
      begin
        F.Editor.BlockBegin := Point(Pos[I].SelBX, WB);
        F.Editor.BlockEnd := Point(Pos[I].SelEX, WE);
        F.Editor.SelectionMode := Pos[I].SelMode;
      end
      else
      begin
        // not in the window any more: its window lines are other text now
        F.Editor.BlockBegin := F.Editor.LogicalCaretXY;
        F.Editor.BlockEnd := F.Editor.LogicalCaretXY;
      end;
    end
    else if F.Editor.SelAvail then
    begin
      F.Editor.BlockBegin := F.Editor.LogicalCaretXY;
      F.Editor.BlockEnd := F.Editor.LogicalCaretXY;
    end;
  end;
  if Lost then
    MainForm.ShowMsg('Mark removed: the block is larger than the large-file window.', True);
end;

procedure TMainForm.RecenterLarge(B: TBuffer; AbsLine, KeepLine: Int64);
var
  Pos: TFramePosArray;
begin
  if not B.IsLarge then Exit;
  Pos := SaveLargePlaces(FFrames, B);
  ShowMsg('Loading...');
  if GetEnvironmentVariable('OTB_KEYLOG') <> '' then
    WriteLn(StdErr, 'recenter at ', AbsLine, ' keep ', KeepLine, ' base was ', B.WinBase);
  B.CenterOn(AbsLine, KeepLine);
  ShowMsg('');
  RestoreLargePlaces(B, Pos);
end;

procedure TMainForm.RefreshLarge(B: TBuffer);
var
  Pos: TFramePosArray;
begin
  if not B.IsLarge then Exit;
  Pos := SaveLargePlaces(FFrames, B);
  B.RefreshWindow;
  RestoreLargePlaces(B, Pos);
  RepaintLarge(B);
end;

procedure TMainForm.RevealLarge(B: TBuffer; A, Z: Int64);
var
  Pos: TFramePosArray;
begin
  if not B.IsLarge or (B.Big = nil) then Exit;
  Pos := SaveLargePlaces(FFrames, B);
  B.CommitWindow;
  if B.Big.Reveal(A, Z) then B.RefreshWindow;
  RestoreLargePlaces(B, Pos);
  RepaintLarge(B);
end;

{ a click in a large file's fold column: opens the collapsed fold on that
  line, or collapses the fold starting there }
procedure TMainForm.BigFoldClicked(Sender: TObject; Line: Integer; const Part: string);
var
  F: TEditorFrame;
  B: TBuffer;
  G, I: Integer;
  Abs: Int64;
  Fd: TBigFold;
begin
  F := TEditorFrame(Sender);
  B := F.Buffer;
  if (FBusy > 0) or (B = nil) or not B.IsLarge or (B.Big = nil) then Exit;
  if F <> FActive then SetActiveFrame(F);
  G := B.GapAfter(Line);
  B.CommitWindow;
  Abs := B.WinToAbs(Line);
  if (G >= 0) and B.Gap(G).Header then
  begin
    if B.Big.Expand(Abs) then RefreshLarge(B);
    Exit;
  end;
  B.FinishFoldScan;
  I := B.Big.StartingAt(Abs);
  if I < 0 then Exit;
  Fd := B.Big.Fold(I);
  B.Big.Collapse(Fd.First, Fd.Last, False);
  RefreshLarge(B);
end;

procedure TMainForm.BigFoldsChangedEv(Sender: TObject);
var
  I: Integer;
begin
  for I := 0 to FFrames.Count - 1 do
    with TEditorFrame(FFrames[I]) do
      if (Buffer <> nil) and (Buffer.Big = Sender) then Editor.Invalidate;
end;

procedure TMainForm.RepaintLarge(B: TBuffer);
var
  I: Integer;
begin
  for I := 0 to FFrames.Count - 1 do
    if TEditorFrame(FFrames[I]).Buffer = B then
      TEditorFrame(FFrames[I]).Editor.Invalidate;
end;

procedure TMainForm.EnsureLargeWindow(F: TEditorFrame; AbsLine: Int64; WithMargin: Boolean);
var
  B: TBuffer;
  L, Cnt: Int64;
  M: Integer;
  Keep: Int64;
begin
  B := F.Buffer;
  if not B.IsLarge then Exit;
  L := B.AbsToWin(AbsLine);
  Cnt := B.Master.Lines.Count;
  if WithMargin then M := Max(200, F.Editor.LinesInWindow * 3) else M := 0;
  if B.HidesLine(AbsLine) or ((L < 1) and (B.WinBase > 0)) or
     ((L > Cnt) and (B.LinesAfter > 0)) or
     (WithMargin and (L <= M) and (B.WinBase > 0)) or
     (WithMargin and (L > Cnt - M) and (B.LinesAfter > 0)) then
  begin
    Keep := -1;
    if F.MarkMode <> mmNone then Keep := B.WinToAbs(F.Anchor.Y);
    RecenterLarge(B, AbsLine, Keep);
  end;
end;

procedure TMainForm.SetActiveFrame(F: TEditorFrame);
begin
  NoTarget;
  if (FActive <> nil) and (FFrames.IndexOf(FActive) >= 0) then
    FActive.SetActive(False);
  FActive := F;
  F.SetActive(True);
  if FMdi and (ChildOf(F) <> nil) then
  begin
    ChildOf(F).LastFrame := F;
    ActivateChild(ChildOf(F));
  end;
  FocusActive;
  UpdateStatus;
end;

{ key handling }

procedure TMainForm.FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  // Esc stops the tool editing is locked for, wherever the focus is
  if (FEditLocks > 0) and not FCapturing and (Key = VK_ESCAPE) then
  begin
    FStopRequested := True;
    FSuppressChar := True;
    Key := 0;
    Exit;
  end;
  if not FCapturing or IsModifierKey(Key) then Exit;
  FCapturedKey := KeyToName(Key, Shift);
  FCapturing := False;
  FSuppressChar := True;
  Key := 0;
end;

procedure TMainForm.FrameKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
var
  KName, Cmd: string;
  KeyIdx: Integer;
begin
  if IsModifierKey(Key) then Exit;
  FSuppressChar := False;
  if FBusy > 0 then
  begin
    Key := 0;
    FSuppressChar := True;
    Exit;
  end;
  if Sender <> FActive then SetActiveFrame(TEditorFrame(Sender));
  KName := KeyToName(Key, Shift);
  if GetEnvironmentVariable('OTB_KEYLOG') <> '' then
    WriteLn(StdErr, 'key: ', KName, ' (vk ', Key, ')');
  if IsKeyPrefix(KName) or LookupKey(KName, Cmd) then
  begin
    // the first key of a multi-key binding reads the rest (chord_prefix)
    if IsKeyPrefix(KName) then Cmd := 'chord_prefix' else Cmd := KeyCommand(Cmd);
    Key := 0;
    FSuppressChar := True;
    KeyIdx := -1;
    FCurrentKey := KName;
    if FRecording then
      KeyIdx := FMacro.Add('K:' + KName);
    ExecuteTop(Cmd, KeyIdx);
  end
  else if FMode <> '' then
  begin
    // a mode such as vi's normal mode: keys it does not bind do nothing
    Key := 0;
    FSuppressChar := True;
  end
  else if (Shift * [ssCtrl, ssAlt] <> []) and not (ssAltGr in Shift) then
  begin
    Key := 0;
    FSuppressChar := True;
    ShowMsg(KName + ' is not assigned.');
  end;
end;

procedure TMainForm.FrameUTF8KeyPress(Sender: TObject; var UTF8Key: TUTF8Char);
begin
  if FSuppressChar then
  begin
    UTF8Key := '';
    FSuppressChar := False;
    Exit;
  end;
  if FBusy > 0 then
  begin
    UTF8Key := '';
    Exit;
  end;
  if (UTF8Key <> '') and (UTF8Key[1] >= ' ') then
  begin
    TypingOverBlock;
    if FRecording then FMacro.Add('C:' + UTF8Key);
    FLastCommand := '';
    FConsecutive := 0;
  end;
end;

{ persistent blocks off: typing replaces the marked block }
procedure TMainForm.TypingOverBlock;
begin
  if (not EditorOptions.PersistentBlocks or ShiftSelecting) and (FActive <> nil) and
     (FActive.MarkMode <> mmNone) and FActive.Editor.SelAvail then
  begin
    // a large file: the folds collapsed inside the block go with it
    if FActive.Buffer.IsLarge and (FActive.Buffer.GapCount > 0) then
      RevealLarge(FActive.Buffer, FActive.Buffer.WinToAbs(FActive.Editor.BlockBegin.Y),
        FActive.Buffer.WinToAbs(FActive.Editor.BlockEnd.Y));
    FActive.Editor.SelText := '';
    FActive.SetMark(mmNone);
  end;
end;

procedure TMainForm.PromptEditKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  case Key of
    VK_RETURN:
      begin
        FPromptOK := True;
        FPrompting := False;
        Key := 0;
      end;
    VK_ESCAPE:
      begin
        FPromptOK := False;
        FPrompting := False;
        Key := 0;
      end;
  end;
end;

procedure TMainForm.WindowHostClick(Sender: TObject);
begin

end;

procedure TMainForm.ZoomHostClick(Sender: TObject);
begin

end;

{ command execution }

procedure TMainForm.ExecuteTop(const ACmd: string; KeyIndex: Integer);
var
  F: TEditorFrame;
begin
  F := FActive;
  FAbort := False;
  Inc(FBusy);
  FMacroKeyIndex := KeyIndex;
  FUndoBuffer := F.Buffer;
  F.Editor.BeginUndoBlock;
  FUndoOpen := True;
  try
    RunCommand(ACmd);
  finally
    EndUndoGroup;
    Dec(FBusy);
    FMacroKeyIndex := -1;
    AfterCommand;
  end;
end;

function TMainForm.CommandExists(const ACmd: string): Boolean;
begin
  Result := FLua.CommandExists(ACmd) or (FindCommand(ACmd) <> nil);
end;

procedure TMainForm.ListAllCommands(List: TStrings);
var
  L: TStringList;
begin
  L := TStringList.Create;
  try
    FLua.ListCommands(L);
    L.Sorted := True;
    L.Duplicates := dupIgnore;
    ListBuiltinCommands(L);
    List.Assign(L);
  finally
    L.Free;
  end;
end;

{ A user's Lua command wins over the built-in of the same name. }
function TMainForm.RunCommand(const ACmd: string): Boolean;
var
  SL1, SL2: Int64;
  SC1, SC2: Integer;
  Err: string;
  Proc: TCommandProc;
  F: TEditorFrame;
begin
  F := ActiveFrame;
  if ACmd = FLastCommand then
    Inc(FConsecutive)
  else
    FConsecutive := 1;
  if F <> nil then
  begin
    F.DropTransientSelection;
    // keep a large file's window ahead of the cursor
    if F.Buffer.IsLarge then
      EnsureLargeWindow(F, F.Buffer.WinToAbs(F.Editor.CaretY), True);
  end;
  // persistent blocks off: moving the cursor drops an ended block
  if (F <> nil) and not EditorOptions.PersistentBlocks and F.MarkFixed and
     (AnsiIndexStr(ACmd, ['left', 'right', 'up', 'down', 'home', 'end_key', 'page_up',
       'page_down', 'word_left', 'word_right', 'top_of_buffer', 'end_of_buffer',
       'top_of_window', 'end_of_window', 'goto_line']) >= 0) then
    F.SetMark(mmNone);
  // Left / Right on a Shift+arrow selection go to its start / end (CUA)
  if ShiftSelecting and (F <> nil) and HasSelection and
     ((ACmd = 'left_wrap') or (ACmd = 'right_wrap')) then
  begin
    SelectionRange(SL1, SC1, SL2, SC2);
    F.SetMark(mmNone);
    ShiftSelecting := False;
    if ACmd = 'left_wrap' then MoveTo(SL1, SC1) else MoveTo(SL2, SC2);
    Exit(True);
  end;
  // a Shift+arrow selection goes away when the cursor moves without Shift
  if ShiftSelecting and (F <> nil) and
     (AnsiIndexStr(ACmd, ['left', 'right', 'up', 'down', 'home', 'end_key', 'page_up',
       'page_down', 'word_left', 'word_right', 'top_of_buffer', 'end_of_buffer',
       'top_of_window', 'end_of_window', 'left_wrap', 'right_wrap', 'smart_home',
       'end_of_line', 'beginning_of_line', 'escape']) >= 0) then
  begin
    F.SetMark(mmNone);
    ShiftSelecting := False;
  end;
  Err := '';
  if FLua.CommandExists(ACmd) then
    Result := FLua.RunCommand(ACmd, Err)
  else
  begin
    Proc := FindCommand(ACmd);
    if Proc = nil then
    begin
      Result := False;
      Err := Format('No such command "%s".', [ACmd]);
    end
    else
      try
        Proc();
        Result := True;
      except
        on E: Exception do
        begin
          Result := False;
          Err := E.Message;
        end;
      end;
  end;
  FLastCommand := ACmd;
  if not Result then
  begin
    if Pos('aborted', Err) > 0 then
      ShowMsg('Command cancelled.')
    else
      ReportError(Err);
  end;
end;

procedure TMainForm.RunLuaLine(const Code: string);
var
  C, Err: string;
begin
  C := Code;
  if (C <> '') and (C[1] = '=') then
    C := 'local t = table.pack(' + Copy(C, 2, MaxInt) + ') ' +
      'local o = {} for i = 1, t.n do o[i] = tostring(t[i]) end ' +
      'ui.message(table.concat(o, "  "))';
  if not FLua.RunString(C, 'command line', Err) then
    ReportError(Err);
end;

procedure TMainForm.RunLuaFile(const FileName: string);
var
  Err: string;
begin
  if not FLua.RunFile(FileName, Err) then ReportError(Err);
end;

procedure TMainForm.PumpMessages;
begin
  Application.ProcessMessages;
end;

function TMainForm.ClipboardText: string;
begin
  try
    Result := NormNL(Clipboard.AsText);
  except
    Result := '';
  end;
end;

function TMainForm.RunKey(const KeyName: string): Boolean;
var
  Cmd: string;
begin
  if IsKeyPrefix(KeyName) then Cmd := 'chord_prefix'
  else if not LookupKey(KeyName, Cmd) then Exit(False)
  else Cmd := KeyCommand(Cmd);
  FCurrentKey := KeyName;
  Result := RunCommand(Cmd);
end;

procedure TMainForm.EndUndoGroup;
begin
  if not FUndoOpen then Exit;
  FUndoOpen := False;
  // the block was opened on the buffer's shared undo list; close it through
  // the master editor, which always shares that list
  if FUndoBuffer <> nil then
    FUndoBuffer.Master.EndUndoBlock;
  FUndoBuffer := nil;
end;

procedure TMainForm.AfterCommand;
begin
  FreePending;
  if FMenuKeysDirty then
  begin
    FMenuKeysDirty := False;
    FMenuBar.ShowKeys(@KeyForCommand);
  end;
  if FReloadPending then
  begin
    FReloadPending := False;
    InitScripts;
  end;
  if FActive <> nil then
  begin
    if FActive.Buffer.IsLarge then
      EnsureLargeWindow(FActive, FActive.Buffer.WinToAbs(FActive.Editor.CaretY), True);
    FActive.ApplyMark;
    FocusActive;
  end;
  UpdateStatus;
  if FExitPending then
  begin
    FExitPending := False;
    Close;
  end;
end;

procedure TMainForm.FreePending;
var
  I: Integer;
begin
  if FBusy > 0 then Exit;
  for I := 0 to FPendingFrames.Count - 1 do
    TEditorFrame(FPendingFrames[I]).Free;
  FPendingFrames.Clear;
  for I := 0 to FPendingControls.Count - 1 do
    TControl(FPendingControls[I]).Free;
  FPendingControls.Clear;
  for I := 0 to FPendingBuffers.Count - 1 do
    TBuffer(FPendingBuffers[I]).Free;
  FPendingBuffers.Clear;
end;

procedure TMainForm.RetireFrame(F: TEditorFrame);
begin
  F.RememberPosition;
  FFrames.Remove(F);
  F.Visible := False;
  F.Parent := nil;
  FPendingFrames.Add(F);
  FreePending;
end;

{ interaction used by ui.* }

function TMainForm.NextEntry(const Kind: Char; out Value: string): Boolean;
var
  E: string;
begin
  Result := False;
  Value := '';
  if FPlayPos >= FPlayQueue.Count then
  begin
    FAbort := True;
    raise Exception.Create('aborted: macro ended while waiting for input');
  end;
  E := FPlayQueue[FPlayPos];
  if (Length(E) < 2) or (E[1] <> Kind) then
  begin
    FAbort := True;
    raise Exception.Create('aborted: macro out of step');
  end;
  Inc(FPlayPos);
  Value := Copy(E, 3, MaxInt);
  Result := True;
end;

function TMainForm.PlayEntry(Kind: Char; out Value: string): Boolean;
begin
  Value := '';
  Result := FPlaying;
  if Result then NextEntry(Kind, Value);
end;

procedure TMainForm.RecordEntry(const Entry: string);
begin
  if FRecording then FMacro.Add(Entry);
end;

procedure TMainForm.QueueMenuCommand(const ACmd: string);
begin
  MenuCommand(ACmd, ACmd);
end;

procedure TMainForm.GutterClicked(Sender: TObject; Line: Integer; const Part: string);
var
  F: TEditorFrame;
  M: TGutterMark;
begin
  F := TEditorFrame(Sender);
  GutterClickLine := F.Buffer.WinToAbs(Line);
  GutterClickPart := Part;
  if FBusy > 0 then Exit;
  if F <> FActive then SetActiveFrame(F);
  if GutterClickCommand <> '' then
  begin
    FCurrentKey := '';
    ExecuteTop(GutterClickCommand, -1);
  end
  else if F.Buffer.Marks.Find(GutterClickLine - 1, M) and (M.Hint <> '') then
    ShowMsg(M.Hint);
end;

procedure TMainForm.RefreshGutters;
var
  I: Integer;
begin
  ApplyOptionsAll;
  for I := 0 to FFrames.Count - 1 do
    TEditorFrame(FFrames[I]).Editor.Invalidate;
end;

procedure TMainForm.RunPaneCommand(const ACmd: string; KeepFocus: Boolean);
begin
  if FBusy > 0 then Exit;
  FCurrentKey := '';
  ExecuteTop(ACmd, -1);
  if not KeepFocus then FocusActive;
end;

function TMainForm.Idle: Boolean;
begin
  Result := (FBusy = 0) and (FActive <> nil) and not (FPrompting or FCapturing or
    FPlaying or FUndoOpen or FExitApproved or Targeting);
end;

procedure TMainForm.BeginBusy;
begin
  Inc(FBusy);
end;

procedure TMainForm.EndBusy;
begin
  Dec(FBusy);
end;

procedure TMainForm.BeginEditLock;
var
  I: Integer;
begin
  BeginBusy;   // no keys, menu commands, reloads or file drops
  Inc(FEditLocks);
  if FEditLocks > 1 then Exit;
  FStopRequested := False;
  // and nothing from the mouse or an input method either
  for I := 0 to FFrames.Count - 1 do
    TEditorFrame(FFrames[I]).Editor.ReadOnly := True;
  UpdateStatus;
end;

procedure TMainForm.EndEditLock;
var
  I: Integer;
begin
  Dec(FEditLocks);
  if FEditLocks = 0 then
  begin
    for I := 0 to FFrames.Count - 1 do
      TEditorFrame(FFrames[I]).Editor.ReadOnly := False;
    UpdateStatus;
  end;
  EndBusy;
end;

function TMainForm.EditLocked: Boolean;
begin
  Result := FEditLocks > 0;
end;

function TMainForm.FromMenu: Boolean;
begin
  Result := (FMenuDepth > 0) or FUseDialogs;
end;

const
  DefaultDialogMap: array[0..15, 0..1] of string = (
    ('search_forward', 'search_dialog'),
    ('search_backward', 'search_backward_dialog'),
    ('translate_forward', 'translate_dialog'),
    ('translate_backward', 'translate_backward_dialog'),
    ('goto_line', 'goto_line_dialog'),
    ('clear_bookmark', 'clear_mark_dialog'),
    ('file_find', 'file_find_dialog'),
    ('file_replace', 'file_replace_dialog'),
    ('expression_highlight', 'highlight_dialog'),
    ('math_operation', 'math_dialog'),
    ('sort_text', 'sort_dialog'),
    ('change_case', 'change_case_dialog'),
    ('compile', 'compile_dialog'),
    ('calculator', 'calculator_dialog'),
    ('execute_command', 'run_command_dialog'),
    ('layout', 'layout_dialog'));

procedure TMainForm.ResetDialogMap;
var
  I: Integer;
begin
  FDialogMap.Clear;
  for I := 0 to High(DefaultDialogMap) do
    FDialogMap.Values[DefaultDialogMap[I, 0]] := DefaultDialogMap[I, 1];
  MenuKeysChanged;
end;

procedure TMainForm.SetDialogCommand(const ACmd, ADialog: string);
var
  I: Integer;
begin
  I := FDialogMap.IndexOfName(ACmd);
  if ADialog = '' then
  begin
    if I >= 0 then FDialogMap.Delete(I);
  end
  else
    FDialogMap.Values[ACmd] := ADialog;
  MenuKeysChanged;
end;

function TMainForm.KeyCommand(const ACmd: string): string;
var
  D: string;
begin
  Result := ACmd;
  if not FUseDialogs or FLua.CommandExists(ACmd) then Exit;
  D := FDialogMap.Values[ACmd];
  if (D <> '') and CommandExists(D) then Result := D;
end;

function TMainForm.GetKey(const APrompt: string): string;
begin
  if FPlaying then
  begin
    NextEntry('K', Result);
    Exit;
  end;
  if APrompt <> '' then ShowMsg(APrompt);
  FocusActive;
  FCapturing := True;
  FCapturedKey := '';
  try
    while FCapturing and not FAbort and not Application.Terminated do
      Application.HandleMessage;
  finally
    FCapturing := False;
  end;
  if FAbort or Application.Terminated then
    raise Exception.Create('aborted');
  Result := FCapturedKey;
  if FRecording then FMacro.Add('K:' + Result);
end;

function TMainForm.Prompt(const APrompt, ADefault: string; out Value: string): Boolean;
var
  E: string;
begin
  Value := '';
  if FPlaying then
  begin
    if (FPlayPos < FPlayQueue.Count) and AnsiStartsStr('X:', FPlayQueue[FPlayPos]) then
    begin
      Inc(FPlayPos);
      Exit(False);
    end;
    NextEntry('P', Value);
    Exit(True);
  end;
  MsgLabel.Visible := False;
  // the prompt line, just above the status bar
  MsgPanel.Visible := True;
  MsgPanel.Top := StatusBar.Top - 1;
  PromptLabel.Caption := ' ' + APrompt + ' ';
  PromptEdit.Text := ADefault;
  PromptEdit.Visible := True;
  FPromptOK := False;
  FPrompting := True;
  if Visible and PromptEdit.CanFocus then
    PromptEdit.SetFocus;
  PromptEdit.SelectAll;
  try
    while FPrompting and not FAbort and not Application.Terminated do
      Application.HandleMessage;
  finally
    FPrompting := False;
    E := PromptEdit.Text;
    PromptEdit.Visible := False;
    PromptLabel.Caption := '';
    MsgLabel.Caption := '';
    MsgLabel.Visible := True;
    MsgPanel.Visible := False;
    FocusActive;
  end;
  if FAbort or Application.Terminated then
    raise Exception.Create('aborted');
  Result := FPromptOK;
  if Result then Value := E;
  if FRecording then
    if Result then FMacro.Add('P:' + Value) else FMacro.Add('X:');
end;

type
  TChooseHelper = class
    Form: TForm;
    List: TListBox;
    Info: TLabel;             // the footer; nil without one
    Footer: TChooseFooter;
    procedure FormShow(Sender: TObject);
    procedure SelectionChange(Sender: TObject; User: Boolean);
    procedure ListDblClick(Sender: TObject);
    procedure ListKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
  end;

const
  FooterLines = 4;

{ the fonts are known once the form is up }
procedure TChooseHelper.FormShow(Sender: TObject);
var
  H: Integer;
begin
  H := Abs(GetFontData(List.Font.Reference.Handle).Height);
  if H = 0 then H := Abs(Screen.SystemFont.Height);
  if H = 0 then H := 13;
  Info.Font.Height := -Max(8, Round(H * 0.82));
  Info.Constraints.MinHeight := Info.Canvas.TextHeight('Wg') * FooterLines;
  Info.Height := Info.Constraints.MinHeight;
  SelectionChange(nil, False);
end;

procedure TChooseHelper.SelectionChange(Sender: TObject; User: Boolean);
begin
  if List.ItemIndex >= 0 then Info.Caption := Footer(List.ItemIndex)
  else Info.Caption := '';
end;

procedure TChooseHelper.ListDblClick(Sender: TObject);
begin
  if List.ItemIndex >= 0 then Form.ModalResult := mrOK;
end;

procedure TChooseHelper.ListKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if (Key = VK_RETURN) and (List.ItemIndex >= 0) then
  begin
    Form.ModalResult := mrOK;
    Key := 0;
  end
  else if Key = VK_ESCAPE then
  begin
    Form.ModalResult := mrCancel;
    Key := 0;
  end;
end;

{ If the system clipboard holds the path (or a file:// URI) of an existing
  file or folder - e.g. copied in the file manager - return it. }
function ClipboardPath: string;
var
  S, FN: string;
  P: Integer;
begin
  Result := '';
  try
    S := Trim(Clipboard.AsText);
  except
    Exit;
  end;
  P := Pos(#10, S);
  if P > 0 then S := Trim(Copy(S, 1, P - 1));   // first of several copied files
  if (S = '') or (Length(S) > 4096) then Exit;
  if AnsiStartsText('file://', S) then
  begin
    if not URIToFilename(S, FN) then Exit;
    S := FN;
  end;
  if FileExists(S) or DirectoryExists(S) then
    Result := ExpandFileName(S);
end;

{ Modal OS file dialog. The dialog's own name/location fields support the
  usual cut/copy/paste; in addition, when no file name is given, a path that
  is on the clipboard is used as the starting point. In keystroke macros the
  chosen name is recorded and replayed like a prompt answer. }
function TMainForm.FileDialog(SaveMode, MustExist: Boolean; const ATitle,
  AFileName: string; out FileName: string; ShowBuffers: Boolean): Boolean;
var
  D: TOpenDialog;
  Start: string;
  X: TFileDialogExtras;
  Names: TStringList;
  I: Integer;
begin
  FileName := '';
  if FPlaying then
  begin
    if (FPlayPos < FPlayQueue.Count) and AnsiStartsStr('X:', FPlayQueue[FPlayPos]) then
    begin
      Inc(FPlayPos);
      Exit(False);
    end;
    NextEntry('P', FileName);
    Exit(True);
  end;
  X := nil;
  if SaveMode then
    D := TSaveDialog.Create(nil)
  else
    D := TOpenDialog.Create(nil);
  try
    D.Title := ATitle;
    D.Options := [ofEnableSizing, ofViewDetail];
    if SaveMode then
      D.Options := D.Options + [ofOverwritePrompt, ofPathMustExist]
    else if MustExist then
      D.Options := D.Options + [ofFileMustExist, ofPathMustExist];
    Start := AFileName;
    if Start = '' then Start := ClipboardPath;
    if (Start = '') and (FActive <> nil) and (FActive.Buffer.FileName <> '') then
      Start := ExtractFilePath(FActive.Buffer.FileName);
    if Start = '' then Start := GetCurrentDir;
    Start := ExpandFileName(Start);
    if DirectoryExists(Start) then
      D.InitialDir := Start
    else
    begin
      D.InitialDir := ExtractFilePath(Start);
      D.FileName := ExtractFileName(Start);
    end;
    // open dialogs: a Path box for a pasted path, and when splitting the
    // open buffers under the file area (filedlgx)
    if not SaveMode then
    begin
      X := TFileDialogExtras.Create;
      Names := nil;
      if ShowBuffers then
      begin
        Names := TStringList.Create;
        for I := 0 to FBuffers.Count - 1 do
          if FBuffers[I].FileName <> '' then Names.Add(FBuffers[I].FileName);
      end;
      X.Attach(D, MustExist, Names);
      Names.Free;
    end;
    Result := D.Execute;
    if Result then
      FileName := D.FileName
    else if (X <> nil) and (X.Chosen <> '') then
    begin
      FileName := X.Chosen;
      Result := True;
    end;
  finally
    D.Free;
    X.Free;
    FocusActive;
  end;
  if FRecording then
    if Result then FMacro.Add('P:' + FileName) else FMacro.Add('X:');
end;

function TMainForm.Choose(const ATitle: string; Items: TStrings; Selected: Integer;
  Footer: TChooseFooter): Integer;
var
  H: TChooseHelper;
  S: string;
begin
  if FPlaying then
  begin
    NextEntry('I', S);
    Exit(StrToIntDef(S, -1));
  end;
  H := TChooseHelper.Create;
  H.Form := TForm.CreateNew(nil);
  try
    H.Form.Caption := ATitle;
    H.Form.Position := poMainFormCenter;
    H.Form.Width := Min(Width - 40, 700);
    H.Form.Height := Min(Height - 40, 400);
    H.Form.BorderStyle := bsSizeToolWin;
    H.List := TListBox.Create(H.Form);
    H.List.Parent := H.Form;
    H.List.Align := alClient;
    H.List.Font.Name := EditorOptions.FontName;
    H.List.Font.Pitch := fpFixed;
    H.List.Items.Assign(Items);
    if (Selected >= 0) and (Selected < Items.Count) then
      H.List.ItemIndex := Selected
    else if Items.Count > 0 then
      H.List.ItemIndex := 0;
    H.List.OnDblClick := @H.ListDblClick;
    H.List.OnKeyDown := @H.ListKeyDown;
    if Assigned(Footer) then
    begin
      H.Footer := Footer;
      H.Info := TLabel.Create(H.Form);
      H.Info.Parent := H.Form;
      H.Info.AutoSize := False;
      H.Info.Align := alBottom;
      H.Info.BorderSpacing.Around := 4;
      H.Info.WordWrap := True;
      H.Info.ShowAccelChar := False;   // '&' is code here
      H.Info.Font.Name := EditorOptions.FontName;
      H.Info.Font.Pitch := fpFixed;
      H.List.OnSelectionChange := @H.SelectionChange;
      H.Form.OnShow := @H.FormShow;
    end;
    H.Form.ActiveControl := H.List;
    PrepareModal(H.Form);
    if H.Form.ShowModal = mrOK then
      Result := H.List.ItemIndex
    else
      Result := -1;
  finally
    H.Form.Free;
    H.Free;
  end;
  if FRecording then FMacro.Add('I:' + IntToStr(Result));
end;

{ keymap }

function TMainForm.ModeKey(const AMode, Key: string): string;
begin
  if AMode = '' then Result := Key else Result := AMode + ':' + Key;
end;

function TMainForm.NormalizeBinding(const Spec: string): string;
var
  P, I: Integer;
  AMode, Rest, K: string;
  Parts: TStringList;
begin
  Result := '';
  AMode := '';
  Rest := Trim(Spec);
  P := Pos(':', Rest);
  if P > 1 then
  begin
    AMode := Copy(Rest, 1, P - 1);
    for I := 1 to Length(AMode) do
      if not (AMode[I] in ['a'..'z', '_']) then
      begin
        AMode := '';
        Break;
      end;
    if AMode <> '' then Rest := Copy(Rest, P + 1, MaxInt);
  end;
  Parts := TStringList.Create;
  try
    Parts.Delimiter := ' ';
    Parts.StrictDelimiter := True;
    Parts.DelimitedText := Rest;
    K := '';
    for I := 0 to Parts.Count - 1 do
    begin
      if Parts[I] = '' then Continue;
      if NormalizeKeyName(Parts[I]) = '' then Exit('');
      if K <> '' then K := K + ' ';
      K := K + NormalizeKeyName(Parts[I]);
    end;
  finally
    Parts.Free;
  end;
  if K <> '' then Result := ModeKey(AMode, K);
end;

procedure TMainForm.Bind(const KeySpec, Command: string);
var
  K: string;
begin
  K := NormalizeBinding(KeySpec);
  if K = '' then
    raise Exception.CreateFmt('invalid key "%s"', [KeySpec]);
  FKeyMap.AddOrSetData(K, Command);
  FBindOrder.Add(K);
  FMenuKeysDirty := True;
  FPrefixesDirty := True;
end;

procedure TMainForm.Unbind(const KeySpec: string);
var
  K: string;
  I: Integer;
begin
  K := NormalizeBinding(KeySpec);
  I := FKeyMap.IndexOf(K);
  if I >= 0 then FKeyMap.Delete(I);
  FMenuKeysDirty := True;
  FPrefixesDirty := True;
end;

procedure TMainForm.ClearKeys;
begin
  FKeyMap.Clear;
  FBindOrder.Clear;
  FMenuKeysDirty := True;
  FPrefixesDirty := True;
end;

procedure TMainForm.BuildPrefixes;
var
  I, P: Integer;
  K: string;
begin
  FPrefixes.Clear;
  for I := 0 to FKeyMap.Count - 1 do
  begin
    K := FKeyMap.Keys[I];
    P := Length(K);
    while P > 0 do
    begin
      if K[P] = ' ' then FPrefixes.Add(Copy(K, 1, P - 1));
      Dec(P);
    end;
  end;
  FPrefixesDirty := False;
end;

function TMainForm.LookupKey(const Key: string; out Cmd: string): Boolean;
begin
  Result := FKeyMap.TryGetData(ModeKey(FMode, Key), Cmd);
end;

function TMainForm.IsKeyPrefix(const Key: string): Boolean;
begin
  if FPrefixesDirty then BuildPrefixes;
  Result := FPrefixes.IndexOf(ModeKey(FMode, Key)) >= 0;
end;

function TMainForm.ReadChord(const First: string; out Cmd: string): Boolean;
var
  Seq, K: string;
begin
  Seq := First;
  Cmd := '';
  repeat
    K := GetKey(Seq + ' ...');
    if K = 'Esc' then
    begin
      ShowMsg('');
      Exit(False);
    end;
    Seq := Seq + ' ' + K;
  until not IsKeyPrefix(Seq);
  Result := LookupKey(Seq, Cmd);
  if Result then Cmd := KeyCommand(Cmd);
  FCurrentKey := Seq;
  if Result then ShowMsg('') else ShowMsg(Seq + ' is not assigned.');
end;

procedure TMainForm.SetMode(const AMode: string);
var
  I: Integer;
  Shape: TSynEditCaretType;
begin
  FMode := AMode;
  if AMode = '' then Shape := ctVerticalLine else Shape := ctBlock;
  for I := 0 to FFrames.Count - 1 do
    TEditorFrame(FFrames[I]).Editor.InsertCaret := Shape;
  UpdateStatus;
end;

{ the key shown next to a menu item: the first one bound to the command }
function TMainForm.KeyForCommand(const Command: string): string;
var
  I: Integer;
  C, K: string;
begin
  // the keymap's starting mode first (vi: normal), then the plain table
  if FStartMode <> '' then
    for I := 0 to FBindOrder.Count - 1 do
    begin
      K := FBindOrder[I];
      if (Pos(FStartMode + ':', K) = 1) and FKeyMap.TryGetData(K, C) and (KeyCommand(C) = Command) then
        Exit(Copy(K, Length(FStartMode) + 2, MaxInt));
    end;
  for I := 0 to FBindOrder.Count - 1 do
  begin
    K := FBindOrder[I];
    // a key whose command runs this one's dialog shows on the dialog's item
    if (Pos(':', K) = 0) and FKeyMap.TryGetData(K, C) and (KeyCommand(C) = Command) then
      Exit(K);
  end;
  Result := '';
end;

{ menu }

procedure TMainForm.MenuCommand(const ACommand, ACaption: string);
begin
  // run it once the menu has closed (the command may even rebuild the menu)
  FMenuCmd := ACommand;
  FMenuCaption := ACaption;
  Application.QueueAsyncCall(@AsyncMenuCommand, 0);
end;

procedure TMainForm.AsyncMenuCommand(Data: PtrInt);
begin
  if (FActive = nil) or (FBusy > 0) or FPrompting or FCapturing then
  begin
    ShowMsg('Finish the current command first.', True);
    Exit;
  end;
  if not CommandExists(FMenuCmd) then
  begin
    ShowMsg(Format('%s: not implemented yet (command "%s").',
      [FMenuCaption, FMenuCmd]));
    FocusActive;
    Exit;
  end;
  FCurrentKey := '';
  // a menu command is part of a keystroke macro, like a key
  if FRecording then FMacro.Add('M:' + FMenuCmd);
  Inc(FMenuDepth);
  try
    ExecuteTop(FMenuCmd, -1);
  finally
    Dec(FMenuDepth);
  end;
end;

function TMainForm.MenuItemAvailable(const Cmd: string): Boolean;
begin
  Result := CommandExists(Cmd) and (FMdi or not MdiOnlyCommand(Cmd)) and
    CommandEnabled(Cmd);
end;

const
  AutoTagsCaption = 'Generate Tags for New Directories';

function TMainForm.MenuItemCaption(const Cmd, ACaption: string): string;
begin
  Result := ACaption;
  // a caption the user's own menu gives it stays
  if (Cmd = 'tag_regenerate') and
     ((ACaption = 'Generate Tags...') or (ACaption = 'Re-generate Tags...')) then
    Result := GenerateTagsTitle + '...'
  else if (Cmd = 'toggle_auto_tags') and AnsiStartsStr(AutoTagsCaption, ACaption) then
    if AutoTags then Result := AutoTagsCaption + ' (on)'
    else Result := AutoTagsCaption + ' (off)'
  else if (Cmd = 'toggle_problems') and AnsiStartsStr('Show Problems', ACaption) then
    if ProblemsShown then Result := 'Show Problems (on)'
    else Result := 'Show Problems (off)';
end;

procedure TMainForm.MenuKeysChanged;
begin
  FMenuKeysDirty := True;
end;

procedure TMainForm.OpenMenu;
begin
  Application.QueueAsyncCall(@AsyncOpenMenu, 0);
end;

procedure TMainForm.AsyncOpenMenu(Data: PtrInt);
begin
  FMenuBar.Open;
end;

{ windows }

function TMainForm.NewFrame: TEditorFrame;
begin
  Result := TEditorFrame.Create(nil);
  Result.OnEditorKeyDown := @FrameKeyDown;
  Result.OnEditorUTF8KeyPress := @FrameUTF8KeyPress;
  Result.OnActivate := @FrameActivate;
  Result.OnStatus := @FrameStatus;
  if FMode <> '' then Result.Editor.InsertCaret := ctBlock;
  FFrames.Add(Result);
end;

function TMainForm.SplitActive(Dir: TDirection; out Msg: string): Boolean;
var
  N, Old: TEditorFrame;
  Need: Integer;
begin
  NoTarget;
  Msg := '';
  Unzoom;
  Old := FActive;
  if Dir in [dirUp, dirDown] then
  begin
    Need := 2 * (Old.TitlePanel.Height + 3 * Old.Editor.LineHeight);
    Result := Old.Height >= Need;
  end
  else
  begin
    Need := 2 * 12 * Old.Editor.CharWidth;
    Result := Old.Width >= Need;
  end;
  if not Result then
  begin
    Msg := 'Window would be too small.';
    Exit;
  end;
  N := NewFrame;
  SplitWindow(Old, N, Dir);
  N.ShowBuffer(Old.Buffer);
  N.Editor.CaretXY := Old.Editor.CaretXY;
  N.Editor.TopLine := Old.Editor.TopLine;
  SetActiveFrame(N);
  Old.Editor.EnsureCursorPosVisible;
  UpdateChildren;
end;

function TMainForm.FocusDir(Dir: TDirection): Boolean;
var
  Ed: TSynEdit;
  P: TPoint;
  N: TEditorFrame;
begin
  NoTarget;
  Unzoom;
  Ed := FActive.Editor;
  P := Ed.ClientToScreen(Ed.ScreenXYToPixels(Ed.TextXYToScreenXY(Ed.CaretXY)));
  N := FindNeighbor(NeighborFrames, FActive, Dir, P);
  Result := N <> nil;
  if Result then SetActiveFrame(N);
end;

function TMainForm.NeighborOf(Dir: TDirection): TEditorFrame;
var
  Ed: TSynEdit;
  P: TPoint;
begin
  NoTarget;
  Unzoom;
  Ed := FActive.Editor;
  P := Ed.ClientToScreen(Ed.ScreenXYToPixels(Ed.TextXYToScreenXY(Ed.CaretXY)));
  Result := FindNeighbor(NeighborFrames, FActive, Dir, P);
end;

function TMainForm.DeleteDir(Dir: TDirection; out Msg: string): Boolean;
var
  N: TEditorFrame;
begin
  N := NeighborOf(Dir);
  Result := False;
  if N = nil then
    Msg := 'No window there.'
  else if not CanAbsorb(FActive, N) then
    Msg := 'Window edges do not line up; cannot delete.'
  else
  begin
    RemoveWindow(N);
    RetireFrame(N);
    Result := True;
    FocusActive;
  end;
end;

function FirstLeaf(C: TControl): TEditorFrame;
begin
  while C is TSplitPanel do
    C := TSplitPanel(C).First;
  Result := TEditorFrame(C);
end;

function TMainForm.CloseActiveWindow: Boolean;
var
  Old: TEditorFrame;
  S: TSplitPanel;
  Sibling: TControl;
begin
  NoTarget;
  Unzoom;
  Old := FActive;
  // the only tile of an MDI child: close the child
  if FMdi and not (Old.Parent is TSplitPanel) then
    Exit(CloseChild(ActiveChild));
  Result := (FFrames.Count > 1) and (Old.Parent is TSplitPanel);
  if not Result then Exit;
  S := TSplitPanel(Old.Parent);
  if S.First = Old then Sibling := S.Second else Sibling := S.First;
  RemoveWindow(Old);
  RetireFrame(Old);
  FActive := nil;
  SetActiveFrame(FirstLeaf(Sibling));
end;

function TMainForm.MoveActiveEdge(Edge: TDirection; Cells: Integer): Boolean;
var
  Px: Integer;
begin
  NoTarget;
  Unzoom;
  if Edge in [dirUp, dirDown] then
    Px := Cells * FActive.Editor.LineHeight
  else
    Px := Cells * FActive.Editor.CharWidth;
  Result := MoveEdge(FActive, Edge, Px);
end;

function TMainForm.ToggleZoom: Boolean;
var
  C: TMdiChild;
begin
  NoTarget;
  if FMdi then
  begin
    // MDI: zoom maximizes / restores the child window
    C := ActiveChild;
    if C.State = msMaximized then C.Restore else C.Maximize;
    Result := C.State = msMaximized;
    FocusActive;
    Exit;
  end;
  if FZoomFrame <> nil then
  begin
    Unzoom;
    Exit(False);
  end;
  Result := FFrames.Count > 1;
  if not Result then Exit;
  FZoomFrame := FActive;
  FZoomParent := FActive.Parent;
  FActive.Parent := ZoomHost;
  FActive.Align := alClient;
  WindowHost.Visible := False;
  ZoomHost.Visible := True;
  FocusActive;
end;

procedure TMainForm.Unzoom;
var
  F: TEditorFrame;
begin
  if FZoomFrame = nil then Exit;
  F := FZoomFrame;
  FZoomFrame := nil;
  if FZoomParent is TSplitPanel then
    TSplitPanel(FZoomParent).Relayout
  else
  begin
    F.Parent := FZoomParent;
    F.Align := alClient;
  end;
  ZoomHost.Visible := False;
  WindowHost.Visible := True;
  FocusActive;
end;

{ script targets }

function TMainForm.GetEditFrame: TEditorFrame;
begin
  if (FTargets <> nil) and (FTargets.Count > 0) then
    Result := TEditorFrame(FTargets[FTargets.Count - 1])
  else
    Result := FActive;
end;

function TMainForm.Targeting: Boolean;
begin
  Result := FTargets.Count > 0;
end;

procedure TMainForm.NoTarget;
begin
  if Targeting then
    raise Exception.Create('not available while a script works on a buffer or view (buf.with / win.with)');
end;

procedure TMainForm.PushTargetBuffer(B: TBuffer);
var
  F: TEditorFrame;
begin
  F := TEditorFrame.Create(nil);
  try
    F.Parent := HiddenHost;
    F.SetBounds(0, 0, 800, 600);
    F.ApplyOptions(EditorOptions);
    F.ShowBuffer(B);
  except
    F.Free;
    raise;
  end;
  F.Editor.BeginUndoBlock;
  FTargets.Add(F);
  FTargetOwned.Add(Pointer(1));
end;

procedure TMainForm.PushTargetFrame(F: TEditorFrame);
begin
  F.Editor.BeginUndoBlock;
  FTargets.Add(F);
  FTargetOwned.Add(nil);
end;

procedure TMainForm.PopTarget;
var
  F: TEditorFrame;
  Owned: Boolean;
begin
  if FTargets.Count = 0 then Exit;
  F := TEditorFrame(FTargets[FTargets.Count - 1]);
  Owned := FTargetOwned[FTargetOwned.Count - 1] <> nil;
  FTargets.Delete(FTargets.Count - 1);
  FTargetOwned.Delete(FTargetOwned.Count - 1);
  F.Editor.EndUndoBlock;
  if Owned then
    F.Free
  else if F.Buffer <> nil then
    F.ApplyMark;
end;

function TMainForm.FrameById(AId: Integer): TEditorFrame;
var
  I: Integer;
begin
  for I := 0 to FFrames.Count - 1 do
    if TEditorFrame(FFrames[I]).ViewId = AId then
      Exit(TEditorFrame(FFrames[I]));
  Result := nil;
end;

{ MDI windows }

function TMainForm.NeighborFrames: TList;
var
  C: TMdiChild;
begin
  if not FMdi then Exit(FFrames);
  // only the tiles of the same child: other children may overlap it
  if FNbr = nil then FNbr := TList.Create;
  FNbr.Clear;
  C := ActiveChild;
  if C <> nil then ChildFrames(C, FNbr);
  Result := FNbr;
end;

function TMainForm.ActiveChild: TMdiChild;
begin
  if FActive = nil then Exit(nil);
  Result := ChildOf(FActive);
end;

procedure TMainForm.ListChildren(List: TList);
var
  I: Integer;
begin
  for I := 0 to WindowHost.ControlCount - 1 do
    if WindowHost.Controls[I] is TMdiChild then
      List.Add(WindowHost.Controls[I]);
end;

function TMainForm.ChildFrame(C: TMdiChild): TEditorFrame;
var
  L: TList;
begin
  Result := C.LastFrame;
  if (Result <> nil) and (FFrames.IndexOf(Result) >= 0) and (ChildOf(Result) = C) then Exit;
  L := TList.Create;
  try
    ChildFrames(C, L);
    if L.Count > 0 then Result := TEditorFrame(L[0]) else Result := nil;
  finally
    L.Free;
  end;
end;

function TMainForm.CreateChild: TMdiChild;
begin
  Result := TMdiChild.Create(nil);
  Result.Parent := WindowHost;
  Result.OnActivateRequest := @ChildActivateRequest;
  Result.OnCloseRequest := @ChildCloseRequest;
  Result.OnStateChange := @ChildStateChange;
end;

function TMainForm.NewChild(B: TBuffer): TMdiChild;
var
  F: TEditorFrame;
  Prev: TMdiChild;
  L: TList;
  N, Step: Integer;
begin
  NoTarget;
  Prev := ActiveChild;
  L := TList.Create;
  try
    ListChildren(L);
    N := L.Count;
  finally
    L.Free;
  end;
  Result := CreateChild;
  F := NewFrame;
  F.Parent := Result.Body;
  F.Align := alClient;
  F.ShowBuffer(B);
  Result.LastFrame := F;
  Step := Result.CaptionHeight;
  Result.SetNormalBounds(Bounds((N mod 8) * Step, (N mod 8) * Step,
    Max(300, WindowHost.ClientWidth * 3 div 4), Max(150, WindowHost.ClientHeight * 3 div 4)));
  // like MDI: while the windows are maximized a new one is too
  if (Prev <> nil) and (Prev.State = msMaximized) then Result.Maximize;
  SetActiveFrame(F);
end;

procedure TMainForm.OpenInWindow(B: TBuffer);
var
  I: Integer;
  F: TEditorFrame;
  L: TList;
  Cur: TBuffer;
begin
  NoTarget;
  if not FMdi then
  begin
    ShowBufferInActive(B);
    Exit;
  end;
  if FActive.Buffer = B then Exit;
  // a file that has a window already: go there
  for I := 0 to FFrames.Count - 1 do
  begin
    F := TEditorFrame(FFrames[I]);
    if F.Buffer = B then
    begin
      SetActiveFrame(F);
      Exit;
    end;
  end;
  // an untouched empty window (the start-up one) is reused
  Cur := FActive.Buffer;
  L := TList.Create;
  try
    ChildFrames(ActiveChild, L);
    if (L.Count = 1) and (Cur.FileName = '') and not Cur.Modified and
       (Cur.Master.Lines.Count <= 1) and (Cur.Master.Text = '') then
    begin
      ShowBufferInActive(B);
      Exit;
    end;
  finally
    L.Free;
  end;
  NewChild(B);
end;

procedure TMainForm.ActivateChild(C: TMdiChild);
var
  L: TList;
  I: Integer;
  WasMax: Boolean;
begin
  L := TList.Create;
  try
    ListChildren(L);
    WasMax := False;
    for I := 0 to L.Count - 1 do
      if TMdiChild(L[I]).Active and (L[I] <> Pointer(C)) then
      begin
        WasMax := TMdiChild(L[I]).State = msMaximized;
        TMdiChild(L[I]).Active := False;
      end;
  finally
    L.Free;
  end;
  if C.State = msMinimized then C.Restore;
  if WasMax and (C.State = msNormal) then C.Maximize;
  C.Active := True;
  C.BringToFront;
end;

procedure TMainForm.ChildActivate(C: TMdiChild);
var
  F: TEditorFrame;
begin
  F := ChildFrame(C);
  if F = nil then Exit;
  if F <> FActive then SetActiveFrame(F) else ActivateChild(C);
end;

procedure TMainForm.ChildActivateRequest(Sender: TObject);
begin
  if FBusy > 0 then Exit;
  ChildActivate(TMdiChild(Sender));
  FocusActive;
  UpdateStatus;
end;

procedure TMainForm.ChildCloseRequest(Sender: TObject);
begin
  if FBusy > 0 then Exit;
  ChildActivateRequest(Sender);
  // closing frees the window whose button was clicked: do it as a command
  QueueMenuCommand('close_mdi_window');
end;

procedure TMainForm.ChildStateChange(Sender: TObject);
var
  C, Other: TMdiChild;
  L: TList;
  I: Integer;
begin
  C := TMdiChild(Sender);
  if (C.State <> msMinimized) or (C <> ActiveChild) then Exit;
  // the active window was minimized: the top normal one takes over
  Other := nil;
  L := TList.Create;
  try
    ListChildren(L);
    for I := L.Count - 1 downto 0 do
      if TMdiChild(L[I]).State <> msMinimized then
      begin
        Other := TMdiChild(L[I]);
        Break;
      end;
  finally
    L.Free;
  end;
  if Other <> nil then
  begin
    C.Active := False;
    SetActiveFrame(ChildFrame(Other));
  end;
end;

procedure TMainForm.WindowHostResize(Sender: TObject);
var
  L: TList;
  I: Integer;
begin
  if not FMdi then Exit;
  L := TList.Create;
  try
    ListChildren(L);
    for I := 0 to L.Count - 1 do
      TMdiChild(L[I]).Refit;
  finally
    L.Free;
  end;
  ArrangeMdiIcons(WindowHost);
end;

procedure TMainForm.DisposeTree(C: TControl);
var
  S: TSplitPanel;
begin
  if C is TEditorFrame then
    RetireFrame(TEditorFrame(C))
  else if C is TSplitPanel then
  begin
    S := TSplitPanel(C);
    DisposeTree(S.First);
    DisposeTree(S.Second);
    S.Visible := False;
    S.Parent := nil;
    FPendingControls.Add(S);
  end;
end;

function TMainForm.CloseChild(C: TMdiChild): Boolean;
var
  L: TList;
  I: Integer;
  NextC: TMdiChild;
  WasMax: Boolean;
begin
  Result := False;
  if C = nil then Exit;
  NextC := nil;
  L := TList.Create;
  try
    ListChildren(L);
    // the next window: the top one that is not minimized, else any
    for I := L.Count - 1 downto 0 do
      if L[I] <> Pointer(C) then
      begin
        if NextC = nil then
          NextC := TMdiChild(L[I])
        else if (NextC.State = msMinimized) and (TMdiChild(L[I]).State <> msMinimized) then
          NextC := TMdiChild(L[I]);
      end;
  finally
    L.Free;
  end;
  if NextC = nil then Exit;   // the last window stays
  WasMax := C.State = msMaximized;
  Inc(FBusy);
  try
    DisposeTree(C.Root);
    C.Visible := False;
    C.Parent := nil;
    FPendingControls.Add(C);
  finally
    Dec(FBusy);
  end;
  FActive := nil;
  if WasMax and (NextC.State <> msMaximized) then NextC.Maximize;
  SetActiveFrame(ChildFrame(NextC));
  FreePending;
  Result := True;
end;

procedure TMainForm.UpdateChildren;
var
  L, Fr: TList;
  I, J: Integer;
  C: TMdiChild;
  F: TEditorFrame;
  T, Names: string;
  Single: Boolean;
begin
  if not FMdi then Exit;
  L := TList.Create;
  Fr := TList.Create;
  try
    ListChildren(L);
    for I := 0 to L.Count - 1 do
    begin
      C := TMdiChild(L[I]);
      Fr.Clear;
      ChildFrames(C, Fr);
      Single := Fr.Count = 1;
      Names := '';
      for J := 0 to Fr.Count - 1 do
      begin
        F := TEditorFrame(Fr[J]);
        // one tile: the child's caption is its title
        if F.TitlePanel.Visible = Single then F.TitlePanel.Visible := not Single;
        if F.Buffer = nil then Continue;
        T := F.Buffer.DisplayName;
        if F.Buffer.Modified then T := T + ' *';
        if Pos(#1 + T + #1, #1 + StringReplace(Names, ' | ', #1, [rfReplaceAll]) + #1) > 0 then
          Continue;
        if Names <> '' then Names := Names + ' | ';
        Names := Names + T;
      end;
      C.Title := Names;
    end;
  finally
    Fr.Free;
    L.Free;
  end;
end;

procedure TMainForm.ArrangeChildren(const How: string);
var
  L: TList;
  I: Integer;
begin
  if How = 'cascade' then CascadeChildren(WindowHost)
  else if How = 'tile_vertical' then TileChildren(WindowHost, True)
  else if How = 'tile_horizontal' then TileChildren(WindowHost, False)
  else if How = 'icons' then ArrangeMdiIcons(WindowHost)
  else if How = 'minimize_all' then
  begin
    L := TList.Create;
    try
      ListChildren(L);
      for I := 0 to L.Count - 1 do
        if TMdiChild(L[I]).State <> msMinimized then
        begin
          TMdiChild(L[I]).Active := False;
          TMdiChild(L[I]).Minimize;
        end;
    finally
      L.Free;
    end;
  end;
  if ActiveChild <> nil then ActiveChild.BringToFront;
  FocusActive;
end;

procedure TMainForm.SetWindowMode(AMdi: Boolean);
var
  L: TList;
  I: Integer;
  C, Keep: TMdiChild;
  Root: TControl;
begin
  NoTarget;
  if AMdi = FMdi then Exit;
  Unzoom;
  if AMdi then
  begin
    // the current tiles become the first MDI window
    Root := nil;
    for I := 0 to WindowHost.ControlCount - 1 do
      if (WindowHost.Controls[I] is TEditorFrame) or (WindowHost.Controls[I] is TSplitPanel) then
        Root := WindowHost.Controls[I];
    FMdi := True;
    WindowHost.Color := clAppWorkspace;
    C := CreateChild;
    if Root <> nil then
    begin
      Root.Parent := C.Body;
      Root.Align := alClient;
    end;
    C.LastFrame := FActive;
    C.Maximize;
  end
  else
  begin
    // the active window's tiles become the Brief window area; the other
    // windows close (their buffers stay open)
    Keep := ActiveChild;
    L := TList.Create;
    Inc(FBusy);
    try
      ListChildren(L);
      for I := 0 to L.Count - 1 do
        if L[I] <> Pointer(Keep) then
        begin
          C := TMdiChild(L[I]);
          DisposeTree(C.Root);
          C.Visible := False;
          C.Parent := nil;
          FPendingControls.Add(C);
        end;
    finally
      Dec(FBusy);
      L.Free;
    end;
    Root := Keep.Root;
    Root.Parent := WindowHost;
    Root.Align := alClient;
    Keep.Visible := False;
    Keep.Parent := nil;
    FPendingControls.Add(Keep);
    FMdi := False;
    WindowHost.Color := clDefault;
    for I := 0 to FFrames.Count - 1 do
      TEditorFrame(FFrames[I]).TitlePanel.Visible := True;
  end;
  SetActiveFrame(FActive);
  FreePending;
  UpdateChildren;
  FMenuBar.UpdateEnabled;
end;

{ buffers }

{ microseconds from some fixed moment }
function MicroNow: Int64;
{$IFDEF UNIX}
var
  TV: TTimeVal;
begin
  fpgettimeofday(@TV, nil);
  Result := Int64(TV.tv_sec) * 1000000 + TV.tv_usec;
end;
{$ELSE}
begin
  Result := Int64(GetTickCount64) * 1000;
end;
{$ENDIF}

function TMainForm.OpenBuffer(const FileName: string): TBuffer;
var
  WasOpen: Boolean;
  T0: Int64;
begin
  WasOpen := FBuffers.FindByFile(ExpandFileName(FileName)) <> nil;
  if not WasOpen and (FOpenCount = 0) then FOpenMsg := MsgLabel.Caption;
  T0 := MicroNow;
  Result := FBuffers.OpenFile(FileName);
  if WasOpen then Exit;
  LoadFileContext(Result);
  ReportMigrations;   // a .otb folder met for the first time: say so
  // how long it took, said once the command is done (several: together)
  Inc(FOpenUs, MicroNow - T0);
  Inc(FOpenCount);
  FOpenFile := ExtractFileName(Result.FileName);
  FOpenLines := Result.TotalLines;
  FOpenBytes := FileSizeUtf8(Result.FileName);
  if not FOpenQueued then
  begin
    FOpenQueued := True;
    Application.QueueAsyncCall(@ReportOpen, 0);
  end;
end;

{ "a.pas: 1,234 lines (45 KB) opened in 1.8 ms." on the message line; after
  what the command said, when it said something }
procedure TMainForm.ReportOpen(Data: PtrInt);

  function Took(Us: Int64): string;
  begin
    if Us < 1000 then Result := Format('%d µs', [Max(Us, 1)])
    else if Us < 100000 then Result := Format('%.1f ms', [Us / 1000])
    else Result := Format('%.2f s', [Us / 1000000]);
  end;

  function Size(B: Int64): string;
  begin
    if B < 1024 then Result := Format('%d B', [B])
    else if B < 1024 * 1024 then Result := Format('%.0f KB', [B / 1024])
    else Result := Format('%.1f MB', [B / (1024 * 1024)]);
  end;

var
  S: string;
begin
  FOpenQueued := False;
  if FOpenCount = 0 then Exit;
  if FOpenCount = 1 then
    S := Format('%s: %.0n lines (%s) opened in %s', [FOpenFile, FOpenLines + 0.0,
      Size(FOpenBytes), Took(FOpenUs)])
  else
    S := Format('%d files opened in %s', [FOpenCount, Took(FOpenUs)]);
  S := S + '.';
  if (MsgLabel.Caption <> FOpenMsg) and (Trim(MsgLabel.Caption) <> '') then
    S := MsgLabel.Caption + '   [' + S + ']';
  FOpenCount := 0;
  FOpenUs := 0;
  ShowMsg(S);
end;

function TMainForm.NewBuffer: TBuffer;
begin
  Result := FBuffers.NewBuffer;
end;

procedure TMainForm.ShowBufferInActive(B: TBuffer);
begin
  NoTarget;
  if FActive.Buffer = B then Exit;
  // keep the undo group on whatever buffer the command started with
  FActive.ShowBuffer(B);
  UpdateStatus;
end;

procedure TMainForm.CloseBuffer(B: TBuffer);
var
  I, Idx: Integer;
  Other: TBuffer;
begin
  for I := 0 to FTargets.Count - 1 do
    if TEditorFrame(FTargets[I]).Buffer = B then
      raise Exception.Create('cannot close a buffer a script is working on (buf.with / win.with)');
  if FBuffers.Count = 1 then
    Other := NewBuffer
  else
  begin
    Idx := FBuffers.IndexOf(B);
    Other := FBuffers[(Idx + 1) mod FBuffers.Count];
  end;
  // its context, from the view that shows it (the active one first)
  if (FActive <> nil) and (FActive.Buffer = B) then
    FActive.RememberPosition
  else
    for I := 0 to FFrames.Count - 1 do
      if TEditorFrame(FFrames[I]).Buffer = B then
      begin
        TEditorFrame(FFrames[I]).RememberPosition;
        Break;
      end;
  try
    SaveFileContext(B);
  except
    // context is a convenience: closing goes on
  end;
  for I := 0 to FFrames.Count - 1 do
    if TEditorFrame(FFrames[I]).Buffer = B then
      TEditorFrame(FFrames[I]).ShowBuffer(Other);
  for I := 0 to FPendingFrames.Count - 1 do
    if TEditorFrame(FPendingFrames[I]).Buffer = B then
      TEditorFrame(FPendingFrames[I]).ShowBuffer(Other);
  NoteClosedFile(B.FileName);
  FBuffers.Extract(B);
  FPendingBuffers.Add(B);
  FreePending;
end;

{ macros }

function TMainForm.ToggleRecording: Boolean;
var
  I: Integer;
begin
  if FPlaying then Exit(FRecording);
  if FRecording then
  begin
    FRecording := False;
    // drop the key that stopped the recording
    if (FMacroKeyIndex >= 0) and (FMacroKeyIndex < FMacro.Count) then
      for I := FMacro.Count - 1 downto FMacroKeyIndex do
        FMacro.Delete(I);
    ShowMsg(Format('Keystroke macro defined (%d steps).', [FMacro.Count]));
  end
  else
  begin
    FMacro.Clear;
    FRecording := True;
    ShowMsg('Defining keystroke macro...');
  end;
  Result := FRecording;
  UpdateStatus;
end;

function TMainForm.Playback: Boolean;
begin
  Result := False;
  if FMacro.Count = 0 then
  begin
    ShowMsg('No keystroke macro defined.');
    Exit;
  end;
  Result := PlayEntries(FMacro);
end;

{ Entries: 'K:<key>' runs a key, 'C:<text>' types text, 'P:<text>' answers a
  prompt, 'X:' cancels a prompt, 'I:<n>' picks list item n (0-based),
  'M:<command>' runs a menu command, 'D:<name=value,...>' answers a dialog. }
function TMainForm.PlayEntries(Entries: TStrings): Boolean;
var
  WasRec: Boolean;
  E: string;
  P, N: Integer;
begin
  Result := False;
  if FPlaying then Exit;
  FPlayQueue.Assign(Entries);
  FPlayPos := 0;
  FPlaying := True;
  WasRec := FRecording;
  FRecording := False;
  try
    while (FPlayPos < FPlayQueue.Count) and not FAbort do
    begin
      E := FPlayQueue[FPlayPos];
      Inc(FPlayPos);
      if Length(E) < 2 then Continue;
      case E[1] of
        'K': RunKey(Copy(E, 3, MaxInt));
        'M':
          begin
            Inc(FMenuDepth);
            try
              RunCommand(Copy(E, 3, MaxInt));
            finally
              Dec(FMenuDepth);
            end;
          end;
        'C':
          begin
            // type it, so overstrike and auto-indent behave as when recorded
            TypingOverBlock;
            P := 3;
            while P <= Length(E) do
            begin
              N := Max(1, CodepointBytes(@E[P]));
              FActive.Editor.CommandProcessor(ecChar, Copy(E, P, N), nil);
              Inc(P, N);
            end;
          end;
      end;
    end;
    Result := not FAbort;
  finally
    FPlaying := False;
    FRecording := WasRec;
  end;
end;

{ options / lifetime }

procedure TMainForm.ApplyOptionsAll;
var
  I: Integer;
begin
  for I := 0 to FFrames.Count - 1 do
    TEditorFrame(FFrames[I]).ApplyOptions(EditorOptions);
  ApplySyntaxStyles;
  ApplyUIFonts;
end;

procedure TMainForm.RequestExit;
begin
  FExitApproved := True;
  if FBusy > 0 then
    FExitPending := True
  else
    Close;
end;

procedure TMainForm.RequestReload;
begin
  if FBusy > 0 then
    FReloadPending := True
  else
    InitScripts;
end;

procedure TMainForm.FormCloseQuery(Sender: TObject; var CanClose: Boolean);
begin
  if FExitApproved then
  begin
    CanClose := True;
    if not FContextSaved then
    begin
      FContextSaved := True;
      DoneTags;   // before the context goes in the same database
      try
        SaveContext;
      except
      end;
      SaveMainWindowGlobal;
      ShutdownPlugins(FLua);
    end;
    Exit;
  end;
  CanClose := False;
  if FBusy > 0 then
  begin
    FAbort := True;  // break out of any prompt first
    if FEditLocks > 0 then FStopRequested := True;
    Exit;
  end;
  // closing the window behaves like the exit key
  ExecuteTop('exit', -1);
end;

end.
