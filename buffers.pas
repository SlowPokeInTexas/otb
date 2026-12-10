unit buffers;

{ A buffer is a piece of text that may be shown in any number of windows
  (or in none). The text lives in a hidden "master" TSynEdit; windows attach
  to it with ShareTextBufferFrom, so edits, undo history and the modified
  flag are shared by every window showing the buffer.

  Large files (LargeFileThreshold and up) are not loaded whole. The document
  is a TLargeDoc (piece table over the file on disk) and the master editor
  holds only a window of about LargeWindowBytes around the cursor. Window
  line N is absolute line WinBase + N. Moving the window first commits the
  window's edits to the piece table, then loads the new range.

  Undo history is kept for the life of the buffer (no depth limit). In a large
  file the undo items of one window are only valid while that window is
  loaded, so every window move records a TWinMarker in the undo list (and in
  the redo list when it holds anything). Undoing or redoing a marker commits
  the current window and reloads the exact range the earlier items belong to,
  then records the opposite move, so undo and redo walk back and forth across
  window moves. The piece table always holds the committed text and the
  window is an overlay on it, so a reloaded range is always current.

  Folding a large file (bigfold.pas): the folds of the whole file come from
  a background scan, and a collapsed fold's lines are left out of the
  window (a gap; TWinGap). The window is then the visible lines of its
  range: window line W is absolute line WinToAbs(W), and the hidden lines
  are read from the document. A gap follows its place among the window's
  lines as lines are inserted and deleted (TrackEdit), and goes back
  between the same lines when the window is committed. An edit that
  breaks the line a gap hangs from (the fold's first line) unfolds it
  (CheckOrphans). Markers record the gaps too, so undo and redo reload
  the window exactly as it was.

  Modified is worked out from the history, not from SynEdit's flag (window
  reloads would upset that): FDepth counts the real (non-marker) undo groups,
  FSavedDepth is FDepth when the text matched the file, or -1 once that
  state can no longer be reached (undone below it, then edited). }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, Math, Controls, Forms, Types, LazFileUtils, SynEdit, SynEditTypes,
  SynEditTextBase, LazSynEditText, largefile, folding, languages, gutter, linediff,
  bigfold, mdtables;

var
  LargeFileThreshold: Int64 = 50 * 1024 * 1024;
  LargeWindowBytes: Int64 = 8 * 1024 * 1024;
  LargeProgress: TProgressProc = nil;

type

  { what a file on disk looked like, to notice changes to it }
  TFileStamp = record
    Exists: Boolean;
    Size, Time, Nanos, Node: Int64;
  end;

  TBuffer = class;

  { lines left out of a large file's window (a collapsed fold) }
  TWinGap = record
    K: Integer;              // visible window lines before it
    KOrig: Integer;          // K when the window was loaded / last committed
    Lines: Int64;            // lines it hides
    StartOff, EndOff: Int64; // their bytes in the document (loaded / committed)
    DocFirst: Int64;         // document line of the first one (same)
    Header: Boolean;         // window line K is the fold's first line
    HeaderText: string;      // that line's text when loaded
    Orphan: Boolean;         // an edit broke line K: unfold it (CheckOrphans)
    StateAfter: Integer;     // the lexer state the line after it starts in
  end;
  TWinGaps = array of TWinGap;

  { what a large file's window holds }
  TWinLayout = record
    StartLine, StartOff, EndOff: Int64;
    Truncated: Boolean;
    Gaps: TWinGaps;
  end;

  { TWinMarker - an undo/redo item that reloads a large file's window range }

  TWinMarker = class(TSynEditUndoItem)
  private
    FBuffer: TBuffer;
    FLayout: TWinLayout;
  protected
    function DebugString: String; override;
  public
    function PerformUndo(Caller: TObject): Boolean; override;
  end;

  { TBuffer }

  TBuffer = class
  private
    FId: Integer;
    FFileName: string;
    FMaster: TSynEdit;
    FCaret: TPoint;      // last caret (physical; absolute line), restored when shown again
    FTopLine: Integer;
    // large-file mode
    FDoc: TLargeDoc;
    FWinBase: Int64;           // lines before the window
    FWinStartOff, FWinEndOff: Int64;  // document byte range the window was loaded from
    FWinOrigLines: Integer;    // window line count when loaded / last committed
    FLinesAfter: Int64;        // document lines after the window
    FWinEndsNL: Boolean;
    FWinStamp: Int64;
    FDepth: Integer;           // real (non-marker) groups in the undo list
    FSavedDepth: Integer;      // FDepth that matches the file; -1: none
    FSavePending: Boolean;     // saved inside an open undo group
    FLastCount: Integer;       // undo list ItemCount after the last change
    FTopMarker: Boolean;       // its top group was marker-only
    FTruncated: Boolean;
    FWinLoaded: Boolean;
    FOrigAddedUndo: TNotifyEvent;
    FGaps: TWinGaps;           // collapsed folds left out of the window
    FGapLines: Int64;          // lines in them
    FColour: TFoldHighlighter; // a large file's colours (folds nothing)
    FWinState0: Integer;       // the lexer state its window starts in
    FBig: TBigFolds;           // a large file's folds
    FLoading: Boolean;         // the window's lines are being swapped
    // line count changes in the window since it was loaded or committed
    // (X: 0-based index, Y: lines added or, below 0, removed)
    FLineEv: array of TPoint;
    FLineEvCount: Integer;
    FLineEvLost: Boolean;
    // a join waiting to see if the joined line's own text goes next (a
    // whole line deleted)
    FJoinPending: Boolean;
    FJoinLine, FJoinCount, FJoinBytes: Integer;
    FOrphanQueued: Boolean;
    FCommitMap: array of record
      OldStart, OldCount, NewStart, NewCount: Int64;
    end;
    FCommitDelta: Int64;
    FTitle: string;
    FEncoding: TTextEncoding;
    FFolds: TFoldHighlighter;
    FMarks: TGutterMarks;
    FDiagAnchors: TGutterMarks;
    FFoldState: string;
    FLanguageId: string;
    FLanguageFixed: Boolean;
    FDiskStamp: TFileStamp;
    procedure SetFileName(const AValue: string);
    function RawLine(I: Integer): string;
    procedure ReadDiskLines(Lines: TStrings; out Enc: TTextEncoding);
    procedure ApplyFoldPatterns;
    function GetModified: Boolean;
    function TextLines: TSynEditStrings;
    function CaptureWindow: TWinMarker;
    function CopyMarker(M: TWinMarker): TWinMarker;
    procedure PushMarker(AList: TSynEditUndoList; M: TWinMarker);
    procedure UndoAdded(Sender: TObject);
    procedure LoadLayout(const L: TWinLayout);
    procedure PlanWindow(StartLine: Int64; out L: TWinLayout);
    function SameLayout(const L: TWinLayout): Boolean;
    procedure SwitchWindow(M: TWinMarker);
    procedure SyncUndoState;
    procedure ResetHistory;
    function OpenGroupHasEdits: Boolean;
    procedure SetModified(AValue: Boolean);
    function JoinLines(First, Last: Integer; EndNL: Boolean): RawByteString;
    function GetFolds: TFoldHighlighter;
    { large-file folding }
    procedure TrackEdit(Sender: TSynEditStrings; aLinePos, aBytePos, aCount,
      aLineBrkCnt: Integer; aText: String);
    procedure FlushJoin;
    procedure LinesInserted(P, C, N: Integer);
    procedure LinesJoined(P, N: Integer);
    procedure LinesDeleted(P, N: Integer);
    procedure AddLineEvent(Index, Count: Integer);
    procedure QueueOrphanCheck;
    procedure OrphanCheck(Data: PtrInt);
    function MapCommitLine(Line: Int64): Int64;
    procedure BigScanRequested(Sender: TObject);
    procedure BigScanned(Sender: TObject);
    function ColourLineStart(Index: Integer; out State: Integer): Boolean;
    { the lexer states the window and the line after each gap start in }
    procedure SetWinStates(StartLine: Int64);
    procedure FoldRulesChanged(Sender: TObject);
    procedure SyncCollapses(const L: TWinLayout);
    function VisibleBytes(A, B: Int64): Int64;
    function StartBefore(Line, Room: Int64): Int64;
  public
    constructor Create(AId: Integer; AHost: TWinControl);
    destructor Destroy; override;
    function DisplayName: string;
    procedure LoadFromFile(const AFileName: string);
    procedure OpenLarge(const AFileName: string);
    procedure SaveToFile(const AFileName: string);
    { takes over the file's text by editing the lines that differ, as one
      undo step; H: what changed. False: nothing did. The buffer ends up
      unmodified (filewatch keeps the windows' positions) }
    function ReloadText(out H: TLineHunks): Boolean;
    { opens a large file again, showing Line; its history is cleared }
    procedure ReloadLarge(Line: Int64);
    { the text is the same as the file's }
    function MatchesDisk: Boolean;
    { the file as it is now is what the buffer was last read from or saved to }
    procedure NoteDiskStamp;
    function IsLarge: Boolean;
    function TotalLines: Int64;
    { text of absolute line N (1-based), also outside the window }
    function LineText(N: Int64): string;
    { absolute line for a document line that lies outside the window, or
      in one of its gaps }
    function DocLineToAbs(DocLine: Int64): Int64;
    { absolute line of window line W (1-based) }
    function WinToAbs(W: Int64): Int64;
    { the window line that shows absolute line A: 0 or less before the
      window, over the line count after it; a hidden line (in a gap) gives
      the line before its gap (the fold's first line), or the line after it
      when there is none before }
    function AbsToWin(A: Int64): Int64;
    { absolute line A is in the window and shown (not in a gap) }
    function ShowsLine(A: Int64): Boolean;
    { absolute line A is in one of the window's gaps }
    function HidesLine(A: Int64): Boolean;
    { the document line of window line W, or -1 if it is new since the
      window was loaded or committed (or the edits are too many to follow) }
    function WinDocLine(W: Integer): Int64;
    procedure CommitWindow;
    procedure LoadWindow(StartLine: Int64);
    { loads the window again from its first line: the collapsed folds
      changed (callers restore the editors' positions) }
    procedure RefreshWindow;
    { reloads the window around Line, keeping KeepLine in it too if > 0;
      collapsed folds that hide Line are unfolded }
    procedure CenterOn(Line, KeepLine: Int64);
    { the gaps in the window, in order }
    function GapCount: Integer;
    function Gap(I: Integer): TWinGap;
    { the gap after window line W, or -1 }
    function GapAfter(W: Integer): Integer;
    { the window's absolute line range of gap I }
    procedure GapRange(I: Integer; out A, B: Int64);
    { a large file's folds (nil otherwise) }
    property Big: TBigFolds read FBig;
    { waits for a pending or running fold scan of a large file }
    procedure FinishFoldScan;
    { applies the fold rules' states to a large file's folds (Rule < 0:
      every rule); returns how many folds were set }
    function ApplyBigRuleStates(Rule: Integer): Integer;
    { undo / redo one step through Ed (any editor showing this buffer);
      window reloads in a large file are passed over, not counted as steps }
    procedure Undo(Ed: TSynEdit);
    procedure Redo(Ed: TSynEdit);
    property Id: Integer read FId;
    property FileName: string read FFileName write SetFileName;
    { fold points (regex pairs, manual regions) as the editor's highlighter;
      nil for a large file }
    property Folds: TFoldHighlighter read GetFolds;
    { the fold pairs and rules, also of a large file (where they are not
      the editor's highlighter) }
    property FoldRules: TFoldHighlighter read FFolds;
    { what colours the buffer's windows: Folds, or a large file's
      colour-only highlighter }
    function Highlighter: TFoldHighlighter;
    { the lexer state document line DocLine starts in, as far as the last
      fold scan knows (0 when it does not) }
    function LexStateAt(DocLine: Int64): Integer;
    { script marks in the gutter (gutter.mark) }
    property Marks: TGutterMarks read FMarks;
    { where the language server's problems start: one hidden mark per
      problem, moving with the text like the script marks (diagnostics.pas) }
    property DiagAnchors: TGutterMarks read FDiagAnchors;
  public
    { the problems shown on it (a TBufferDiags of diagnostics.pas; freed
      with the buffer) }
    Diags: TObject;
    { which folds were collapsed in the window that showed it last }
    property FoldState: string read FFoldState write FFoldState;
    { finds the language again (unless set by hand) and applies its folds }
    procedure UpdateLanguage;
    { sets the language by hand; '' goes back to finding it from the file }
    procedure SetLanguage(const AId: string);
    { nil when the buffer has none (or its language was removed) }
    function Language: TLanguage;
    property LanguageId: string read FLanguageId;
    property LanguageFixed: Boolean read FLanguageFixed;
    { name shown for a buffer without a file, e.g. compiler output }
    property Title: string read FTitle write FTitle;
    { how the file is stored (byte order mark, UTF-16); the text is always
      UTF-8 without a mark, the file gets its encoding back when saved }
    property Encoding: TTextEncoding read FEncoding write FEncoding;
    property Master: TSynEdit read FMaster;
    property Modified: Boolean read GetModified write SetModified;
    property Caret: TPoint read FCaret write FCaret;
    property TopLine: Integer read FTopLine write FTopLine;
    property Doc: TLargeDoc read FDoc;
    property WinBase: Int64 read FWinBase;
    property LinesAfter: Int64 read FLinesAfter;
    property WinStartOff: Int64 read FWinStartOff;
    property WinEndOff: Int64 read FWinEndOff;
    property Truncated: Boolean read FTruncated;
    { the file when it was last read or written here }
    property DiskStamp: TFileStamp read FDiskStamp write FDiskStamp;
  public
    // filewatch's notes: the file at the last look, how many looks found it
    // changed, and the state the user was last told about
    SeenStamp, ToldStamp: TFileStamp;
    WatchCount: Integer;
    WatchTold: Boolean;
  end;

  TBufferList = class
  private
    FItems: TList;
    FHost: TWinControl;
    FNextId: Integer;
    function GetCount: Integer;
    function GetItem(Index: Integer): TBuffer;
  public
    constructor Create(AHost: TWinControl);
    destructor Destroy; override;
    function NewBuffer: TBuffer;
    function OpenFile(const AFileName: string): TBuffer;
    function FindById(AId: Integer): TBuffer;
    function FindByFile(const AFileName: string): TBuffer;
    function IndexOf(B: TBuffer): Integer;
    procedure Remove(B: TBuffer);
    procedure Extract(B: TBuffer);
    { every buffer finds its language again (the registry changed) }
    procedure UpdateLanguages;
    { the table_view option changed: Markdown tables lined up or not }
    procedure ApplyTableView;
    property Count: Integer read GetCount;
    property Items[Index: Integer]: TBuffer read GetItem; default;
  end;

function GetFileStamp(const AFileName: string): TFileStamp;
function SameStamp(const A, B: TFileStamp): Boolean;

var
  { loads a large buffer's window again (its collapsed folds changed),
    keeping its editors where they were (main.pas) }
  LargeRefresh: procedure(B: TBuffer) of object = nil;

implementation

uses
  {$IFDEF UNIX}BaseUnix,{$ENDIF} syntax;

{ again: compiling the units above can reset it (a uses cycle) }
{$WARN 5024 OFF}

{$IFDEF UNIX}
function GetFileStamp(const AFileName: string): TFileStamp;
var
  St: TStat;
begin
  Result := Default(TFileStamp);
  if (FpStat(AFileName, St) <> 0) or not FpS_ISREG(St.st_mode) then Exit;
  Result.Exists := True;
  Result.Size := St.st_size;
  Result.Time := St.st_mtime;
  {$IFDEF LINUX}
  Result.Nanos := St.st_mtime_nsec;
  {$ENDIF}
  Result.Node := Int64(St.st_ino);
end;
{$ELSE}
function GetFileStamp(const AFileName: string): TFileStamp;
var
  SR: TSearchRec;
begin
  Result := Default(TFileStamp);
  if FindFirstUTF8(AFileName, faAnyFile, SR) = 0 then
  begin
    if SR.Attr and faDirectory = 0 then
    begin
      Result.Exists := True;
      Result.Size := SR.Size;
      Result.Time := SR.Time;
      {$IFDEF WINDOWS}
      // SR.Time counts in steps of two seconds
      Result.Nanos := (Int64(SR.FindData.ftLastWriteTime.dwHighDateTime) shl 32) or
        SR.FindData.ftLastWriteTime.dwLowDateTime;
      {$ENDIF}
    end;
    FindCloseUTF8(SR);
  end;
end;
{$ENDIF}

function SameStamp(const A, B: TFileStamp): Boolean;
begin
  Result := (A.Exists = B.Exists) and (not A.Exists or
    ((A.Size = B.Size) and (A.Time = B.Time) and (A.Nanos = B.Nanos) and (A.Node = B.Node)));
end;

type
  TSynEditAccess = class(TSynEdit);

function IsMarkerGroup(G: TSynEditUndoGroup): Boolean;
var
  I: Integer;
begin
  Result := False;
  if G = nil then Exit;
  for I := 0 to G.Count - 1 do
    if G.Items[I] is TWinMarker then
      Result := True
    else if not G.Items[I].IsCaretInfo then
      Exit(False);
end;

{ TWinMarker }

function TWinMarker.DebugString: String;
begin
  Result := Format('window line %d [%d..%d), %d gaps',
    [FLayout.StartLine, FLayout.StartOff, FLayout.EndOff, Length(FLayout.Gaps)]);
end;

function TWinMarker.PerformUndo(Caller: TObject): Boolean;
begin
  FBuffer.SwitchWindow(Self);
  Result := True;
end;

{ TBuffer }

constructor TBuffer.Create(AId: Integer; AHost: TWinControl);
begin
  FId := AId;
  FMaster := TSynEdit.Create(nil);
  FMaster.TabViewClass := TTableTabExpander;
  FMaster.Visible := False;
  FMaster.Parent := AHost;
  FMaster.Options := FMaster.Options + [eoScrollPastEol];
  // keep the whole history (the list is shared by every window on the buffer)
  FMaster.MaxUndo := MaxInt;
  FOrigAddedUndo := TextLines.UndoList.OnAddedUndo;
  TextLines.UndoList.OnAddedUndo := @UndoAdded;
  ResetHistory;
  FCaret := Point(1, 1);
  FTopLine := 1;
  FFolds := TFoldHighlighter.Create(nil);
  FFolds.Attach(TextLines, TSynEditAccess(FMaster).TextView);
  FMaster.Highlighter := FFolds;
  FMarks := TGutterMarks.Create(Self);
  FMarks.Attach(TSynEditAccess(FMaster).TextView);
  FDiagAnchors := TGutterMarks.Create(Self);
  FDiagAnchors.Attach(TSynEditAccess(FMaster).TextView);
  UpdateLanguage;
end;

procedure TBuffer.SetFileName(const AValue: string);
begin
  if FFileName = AValue then Exit;
  FFileName := AValue;
  NoteDiskStamp;
  UpdateLanguage;
end;

procedure TBuffer.UpdateLanguage;
var
  L: TLanguage;
  First: string;
begin
  if not FLanguageFixed then
  begin
    First := '';
    if TotalLines >= 1 then First := LineText(1);
    L := DetectLanguage(FFileName, First);
    if L <> nil then FLanguageId := L.Id else FLanguageId := '';
  end;
  ApplyFoldPatterns;
end;

procedure TBuffer.SetLanguage(const AId: string);
begin
  if (AId <> '') and (FindLanguage(AId) = nil) then
    raise Exception.CreateFmt('no language "%s"', [AId]);
  FLanguageFixed := AId <> '';
  FLanguageId := AId;
  UpdateLanguage;
end;

function TBuffer.Language: TLanguage;
begin
  Result := FindLanguage(FLanguageId);
end;

procedure TBuffer.ApplyFoldPatterns;
var
  L: TLanguage;
begin
  if FFolds = nil then Exit;
  L := Language;
  if L <> nil then
  begin
    FFolds.SetLanguagePairs(L.Folds);
    FFolds.SetSyntax(L.Syntax);
    if FColour <> nil then FColour.SetSyntax(L.Syntax);
  end
  else
  begin
    FFolds.SetLanguagePairs(nil);
    FFolds.SetSyntax(nil);
    if FColour <> nil then FColour.SetSyntax(nil);
  end;
  // Markdown tables shown lined up (mdtables.pas)
  SetTableAlign(TextLines, TableViewEnabled and (L <> nil) and L.AlignTables);
  try
    FFolds.UseFilePatterns(FFileName);
  except
    // a bad pattern file: no pattern folds (fold_patterns reports it)
  end;
end;

destructor TBuffer.Destroy;
begin
  // the scan reads the document's files
  FreeAndNil(FBig);
  Application.RemoveAsyncCalls(Self);
  if FDoc <> nil then
    TSynEditAccess(FMaster).TextView.RemoveEditHandler(@TrackEdit);
  FMaster.Highlighter := nil;
  SetTableAlign(TextLines, False);
  if FFolds <> nil then FFolds.Detach;   // before the view it watches goes
  if FColour <> nil then FColour.Detach;
  if FMarks <> nil then FMarks.Detach;
  if FDiagAnchors <> nil then FDiagAnchors.Detach;
  FMaster.Free;
  FMarks.Free;
  FDiagAnchors.Free;
  Diags.Free;
  FFolds.Free;
  FColour.Free;
  FDoc.Free;
  inherited Destroy;
end;

function TBuffer.GetModified: Boolean;
begin
  if FSavePending then
    Result := False
  else
    Result := (FSavedDepth < 0) or (FDepth <> FSavedDepth) or OpenGroupHasEdits;
end;

procedure TBuffer.SetModified(AValue: Boolean);
begin
  FSavePending := False;
  if AValue then
    FSavedDepth := -1
  else if OpenGroupHasEdits then
    FSavePending := True   // the state to remember is the group being built
  else
    FSavedDepth := FDepth;
  FMaster.Modified := AValue;
end;

{ edits made in a command that is still running (its undo group is open) }
function TBuffer.OpenGroupHasEdits: Boolean;
var
  G: TSynEditUndoGroup;
  I: Integer;
begin
  Result := False;
  G := TextLines.UndoList.CurrentGroup;
  if G = nil then Exit;
  for I := 0 to G.Count - 1 do
    if not (G.Items[I].IsCaretInfo or (G.Items[I] is TWinMarker)) then
      Exit(True);
end;

procedure TBuffer.SyncUndoState;
var
  L: TSynEditUndoList;
begin
  L := TextLines.UndoList;
  FLastCount := L.ItemCount;
  FTopMarker := IsMarkerGroup(L.PeekItem);
end;

{ after the undo history was cleared: the text now matches the file }
procedure TBuffer.ResetHistory;
begin
  FDepth := 0;
  FSavedDepth := 0;
  FSavePending := False;
  SyncUndoState;
end;

function TBuffer.DisplayName: string;
begin
  if (FFileName = '') and (FTitle <> '') then
    Result := FTitle
  else if FFileName = '' then
    Result := '<untitled>'
  else
    Result := FFileName;
  if IsLarge then Result := Result + ' [large]';
end;

function TBuffer.IsLarge: Boolean;
begin
  Result := FDoc <> nil;
end;

procedure TBuffer.LoadFromFile(const AFileName: string);
var
  F: TFileStream;
  Raw: RawByteString;
  S: TStringStream;
  Stamp: TFileStamp;
begin
  Stamp := GetFileStamp(AFileName);   // before reading: a later change shows
  F := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Raw, F.Size);
    if F.Size > 0 then F.ReadBuffer(Raw[1], F.Size);
  finally
    F.Free;
  end;
  S := TStringStream.Create(DecodeFileText(Raw, FEncoding));
  try
    FMaster.Lines.LoadFromStream(S);
  finally
    S.Free;
  end;
  SetFileName(AFileName);
  FDiskStamp := Stamp;
  FMaster.ClearUndo;
  FMaster.Modified := False;
  ResetHistory;
end;

procedure TBuffer.OpenLarge(const AFileName: string);
begin
  // the fold pairs and rules stay, but the editor folds nothing itself:
  // collapsed folds are left out of the window (bigfold.pas); it colours
  // with a highlighter that gets the window's lexer states from the scan
  FMaster.Highlighter := nil;
  FFolds.Detach;
  FColour := TFoldHighlighter.Create(nil);
  FColour.ColourOnly := True;
  FColour.OnLineStart := @ColourLineStart;
  FColour.Attach(TextLines, nil);
  FMaster.Highlighter := FColour;
  FDiskStamp := GetFileStamp(AFileName);
  FDoc := TLargeDoc.Create(AFileName, LargeProgress);
  FFileName := FDoc.FileName;
  if FDoc.HasBOM then FEncoding := teUTF8BOM else FEncoding := teUTF8;
  FBig := TBigFolds.Create;
  FBig.OnScanRequest := @BigScanRequested;
  FBig.OnScanned := @BigScanned;
  FFolds.OnChange := @FoldRulesChanged;
  TSynEditAccess(FMaster).TextView.AddEditHandler(@TrackEdit);
  LoadWindow(1);
  FMaster.ClearUndo;
  FMaster.Modified := False;
  ResetHistory;
  UpdateLanguage;
  FBig.RequestScan(50);
end;

procedure TBuffer.SaveToFile(const AFileName: string);
var
  M: TStringStream;
  F: TFileStream;
  Raw: RawByteString;
  Rescan: Boolean;
begin
  if IsLarge then
  begin
    CommitWindow;
    // a scan reads the document's files, and saving empties the add file
    Rescan := (FBig <> nil) and not FBig.Scanned;
    if FBig <> nil then FBig.StopScan;
    FDoc.OnProgress := LargeProgress;
    try
      FDoc.SaveAs(AFileName);
    finally
      if Rescan then FBig.RequestScan;
    end;
    FFileName := FDoc.FileName;
  end
  else
  begin
    if FEncoding = teUTF8 then
      FMaster.Lines.SaveToFile(AFileName)
    else
    begin
      M := TStringStream.Create('');
      try
        FMaster.Lines.SaveToStream(M);
        Raw := EncodeFileText(M.DataString, FEncoding);
      finally
        M.Free;
      end;
      F := TFileStream.Create(AFileName, fmCreate);
      try
        if Raw <> '' then F.WriteBuffer(Raw[1], Length(Raw));
      finally
        F.Free;
      end;
    end;
    SetFileName(AFileName);
  end;
  NoteDiskStamp;
  SetModified(False);
  FMaster.MarkTextAsSaved;
end;

procedure TBuffer.NoteDiskStamp;
begin
  if FFileName = '' then FDiskStamp := Default(TFileStamp)
  else FDiskStamp := GetFileStamp(FFileName);
  WatchTold := False;
  WatchCount := 0;
end;

function TBuffer.RawLine(I: Integer): string;
begin
  Result := TextLines[I];
end;

{ the file's lines, split as LoadFromFile does }
procedure TBuffer.ReadDiskLines(Lines: TStrings; out Enc: TTextEncoding);
var
  F: TFileStream;
  Raw: RawByteString;
begin
  F := TFileStream.Create(FFileName, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Raw, F.Size);
    if F.Size > 0 then F.ReadBuffer(Raw[1], F.Size);
  finally
    F.Free;
  end;
  Lines.Text := DecodeFileText(Raw, Enc);
end;

function TBuffer.MatchesDisk: Boolean;
var
  L: TStringList;
  Enc: TTextEncoding;
begin
  L := TStringList.Create;
  try
    ReadDiskLines(L, Enc);
    Result := (Enc = FEncoding) and
      (DiffLines(@RawLine, TextLines.Count, L) = nil);
  finally
    L.Free;
  end;
end;

function TBuffer.ReloadText(out H: TLineHunks): Boolean;
var
  L: TStringList;
  T: TSynEditStrings;
  I, J, K: Integer;
  Enc: TTextEncoding;
  Stamp: TFileStamp;
begin
  H := nil;
  Stamp := GetFileStamp(FFileName);
  L := TStringList.Create;
  try
    ReadDiskLines(L, Enc);
    T := TextLines;
    H := DiffLines(@RawLine, T.Count, L);
    Result := H <> nil;
    if Result then
    begin
      // Straight in the text buffer: an editor's own edits would trim
      // trailing spaces and replace tabs. Bottom up, so the line numbers
      // of the hunks still to do stay right.
      FMaster.BeginUndoBlock;
      T.BeginUpdate;
      try
        for I := High(H) downto 0 do
        begin
          K := Min(H[I].OldCount, H[I].NewCount);
          if H[I].OldCount > K then
            T.EditLinesDelete(H[I].OldStart + K + 1, H[I].OldCount - K);
          if H[I].NewCount > K then
          begin
            T.EditLinesInsert(H[I].OldStart + K + 1, H[I].NewCount - K);
            for J := K to H[I].NewCount - 1 do
              if L[H[I].NewStart + J] <> '' then
                T.EditInsert(1, H[I].OldStart + J + 1, L[H[I].NewStart + J]);
          end;
          // lines that changed in place keep their marks
          for J := 0 to K - 1 do
            if T[H[I].OldStart + J] <> L[H[I].NewStart + J] then
            begin
              T.EditDelete(1, H[I].OldStart + J + 1, Length(T[H[I].OldStart + J]));
              if L[H[I].NewStart + J] <> '' then
                T.EditInsert(1, H[I].OldStart + J + 1, L[H[I].NewStart + J]);
            end;
        end;
      finally
        T.EndUpdate;
        FMaster.EndUndoBlock;
      end;
      SetModified(False);
      FMaster.MarkTextAsSaved;
    end;
    FEncoding := Enc;
    FDiskStamp := Stamp;
  finally
    L.Free;
  end;
end;

procedure TBuffer.ReloadLarge(Line: Int64);
var
  D: TLargeDoc;
  Stamp: TFileStamp;
begin
  Stamp := GetFileStamp(FFileName);
  // the folds were of the old text
  if FBig <> nil then FBig.Clear;
  D := TLargeDoc.Create(FFileName, LargeProgress);
  FDoc.Free;
  FDoc := D;
  if FDoc.HasBOM then FEncoding := teUTF8BOM else FEncoding := teUTF8;
  // nothing of the old window may be committed to the new document
  FWinStamp := FMaster.ChangeStamp;
  FWinLoaded := False;
  FGaps := nil;
  FGapLines := 0;
  CenterOn(Line, 0);
  FMaster.ClearUndo;
  FMaster.Modified := False;
  ResetHistory;
  FDiskStamp := Stamp;
  if FBig <> nil then FBig.RequestScan(50);
end;

{ ---- folding a large file ---- }

procedure TBuffer.BigScanRequested(Sender: TObject);
var
  Input: TBigScanInput;
  I, N: Integer;
  R: TFoldRule;
begin
  if (FDoc = nil) or (FBig = nil) then Exit;
  Input.Snap := FDoc.Snapshot;
  Input.Pairs := FFolds.AllPairs;
  Input.Syntax := FFolds.Syntax;
  Input.Manual := nil;
  N := 0;
  for I := 0 to FFolds.RuleCount - 1 do
  begin
    R := FFolds.Rules[I];
    if R.Kind <> frLines then Continue;
    SetLength(Input.Manual, N + 1);
    Input.Manual[N].First := Int64(R.First) + 1;
    Input.Manual[N].Last := Int64(R.Last) + 1;
    Input.Manual[N].Kind := PtrUInt(FoldManualBase + R.Id);
    Inc(N);
  end;
  FBig.StartScan(Input);
end;

procedure TBuffer.BigScanned(Sender: TObject);
var
  Old: array of Integer;
  G: Integer;
  Changed: Boolean;
begin
  // colours: the window's lexer states are known now (or anew)
  if (FColour <> nil) and (FColour.Syntax <> nil) then
  begin
    SetLength(Old, Length(FGaps) + 1);
    Old[0] := FWinState0;
    for G := 0 to High(FGaps) do Old[G + 1] := FGaps[G].StateAfter;
    // (gap and window lines are the document's the scan read)
    SetWinStates(FWinBase + 1);
    Changed := (FWinState0 <> Old[0]) or (Length(FGaps) + 1 <> Length(Old));
    if not Changed then
      for G := 0 to High(FGaps) do
        if FGaps[G].StateAfter <> Old[G + 1] then Changed := True;
    if Changed then
    begin
      FColour.Rescan;
      if Assigned(BigFoldsChanged) then BigFoldsChanged(FBig);
    end;
  end;
  // no stored folds fitted the file: fold as the rules say
  if FFolds.StatesPending then
  begin
    FFolds.StatesPending := False;
    if (ApplyBigRuleStates(-1) > 0) and Assigned(LargeRefresh) then
      LargeRefresh(Self);
  end;
end;

procedure TBuffer.FoldRulesChanged(Sender: TObject);
begin
  if FBig <> nil then FBig.RequestScan;
end;

procedure TBuffer.FinishFoldScan;
begin
  if (FBig = nil) or FBig.Scanned then Exit;
  // a scan that is only asked for starts now
  if not FBig.Running then BigScanRequested(nil);
  FBig.WaitScan;
end;

function TBuffer.ApplyBigRuleStates(Rule: Integer): Integer;
var
  I, R: Integer;
  F: TBigFold;
  Acts: TBigStateActs;
begin
  Result := 0;
  if (FBig = nil) or (FFolds.RuleCount = 0) then Exit;
  SetLength(Acts, FBig.Count);
  for I := 0 to FBig.Count - 1 do
  begin
    F := FBig.Fold(I);
    R := FFolds.RuleOfFoldType(Pointer(F.Kind));
    if (R < 0) or ((Rule >= 0) and (R <> Rule)) then Continue;
    Acts[Result].First := F.First;
    Acts[Result].Last := F.Last;
    Acts[Result].State := FFolds.Rules[R].State;
    Inc(Result);
  end;
  SetLength(Acts, Result);
  if Result > 0 then FBig.ApplyStates(Acts);
end;

{ ---- the gaps follow the window's line edits ----

  Every change to the window's lines comes as an edit report: line breaks
  (aLineBrkCnt > 0) at line P, byte position C, or line joins (< 0) of the
  lines after P into P. At byte position 1 they are lines inserted before
  P, or lines P.. deleted. A whole line deleted comes as a join after its
  text and then that text deleted from position 1 (FJoinPending waits to
  see which). Line P here is 1-based; a gap after window line K sits
  between lines K and K + 1. }

procedure TBuffer.TrackEdit(Sender: TSynEditStrings; aLinePos, aBytePos, aCount,
  aLineBrkCnt: Integer; aText: String);
begin
  if FLoading or (FDoc = nil) then Exit;
  if FJoinPending then
  begin
    FJoinPending := False;
    if (aLineBrkCnt = 0) and (aLinePos = FJoinLine) and (aBytePos = 1) and
       (aCount = -FJoinBytes) then
    begin
      // the joined line's own text went: lines FJoinLine.. were deleted
      LinesDeleted(FJoinLine, FJoinCount);
      Exit;
    end;
    LinesJoined(FJoinLine, FJoinCount);
  end;
  if aLineBrkCnt > 0 then
    LinesInserted(aLinePos, aBytePos, aLineBrkCnt)
  else if aLineBrkCnt < 0 then
  begin
    if aBytePos <= 1 then
      LinesDeleted(aLinePos, -aLineBrkCnt)
    else
    begin
      FJoinPending := True;
      FJoinLine := aLinePos;
      FJoinCount := -aLineBrkCnt;
      FJoinBytes := aBytePos - 1;
    end;
  end;
end;

procedure TBuffer.FlushJoin;
begin
  if not FJoinPending then Exit;
  FJoinPending := False;
  LinesJoined(FJoinLine, FJoinCount);
end;

procedure TBuffer.AddLineEvent(Index, Count: Integer);
begin
  if FLineEvLost then Exit;
  if FLineEvCount >= 20000 then
  begin
    FLineEvLost := True;
    Exit;
  end;
  if FLineEvCount >= Length(FLineEv) then SetLength(FLineEv, FLineEvCount * 2 + 16);
  FLineEv[FLineEvCount] := Point(Index, Count);
  Inc(FLineEvCount);
end;

{ N lines broken off at line P, byte position C }
procedure TBuffer.LinesInserted(P, C, N: Integer);
var
  I: Integer;
begin
  if C <= 1 then
  begin
    // new lines before P: P moves down
    AddLineEvent(P - 1, N);
    for I := 0 to High(FGaps) do
      if P <= FGaps[I].K then Inc(FGaps[I].K, N);
  end
  else
  begin
    // P split: the new lines come after it; a gap after P stays after the
    // line that ends where P ended (the last new one)
    AddLineEvent(P, N);
    for I := 0 to High(FGaps) do
      if P < FGaps[I].K then
        Inc(FGaps[I].K, N)
      else if P = FGaps[I].K then
      begin
        Inc(FGaps[I].K, N);
        FGaps[I].Orphan := True;
        QueueOrphanCheck;
      end;
  end;
end;

{ the N lines after P joined onto P }
procedure TBuffer.LinesJoined(P, N: Integer);
var
  I: Integer;
begin
  AddLineEvent(P, -N);
  for I := 0 to High(FGaps) do
    if P + N < FGaps[I].K then
      Dec(FGaps[I].K, N)
    else if P < FGaps[I].K then
    begin
      // the fold's line went onto P
      FGaps[I].K := P;
      FGaps[I].Orphan := True;
      QueueOrphanCheck;
    end
    else if P = FGaps[I].K then
    begin
      // joined across the gap
      FGaps[I].Orphan := True;
      QueueOrphanCheck;
    end;
end;

{ lines P .. P + N - 1 deleted }
procedure TBuffer.LinesDeleted(P, N: Integer);
var
  I: Integer;
begin
  AddLineEvent(P - 1, -N);
  for I := 0 to High(FGaps) do
    if P + N - 1 < FGaps[I].K then
      Dec(FGaps[I].K, N)
    else if P <= FGaps[I].K then
    begin
      // the line before the gap went
      FGaps[I].K := P - 1;
      FGaps[I].Orphan := True;
      QueueOrphanCheck;
    end;
end;

procedure TBuffer.QueueOrphanCheck;
begin
  if FOrphanQueued then Exit;
  FOrphanQueued := True;
  Application.QueueAsyncCall(@OrphanCheck, 0);
end;

{ after an edit broke the line a gap hangs from: if that line still reads
  as the fold's first line, nothing happened to the fold; else the fold
  opens (its lines go back into the window where the gap is) }
procedure TBuffer.OrphanCheck(Data: PtrInt);
var
  I: Integer;
  Any: Boolean;
  F: Int64;
begin
  FOrphanQueued := False;
  if (FDoc = nil) or (FBig = nil) then Exit;
  FlushJoin;
  Any := False;
  for I := 0 to High(FGaps) do
    if FGaps[I].Orphan then
    begin
      if FGaps[I].Header and (FGaps[I].K >= 1) and (FGaps[I].K <= FMaster.Lines.Count) and
         (FMaster.Lines[FGaps[I].K - 1] = FGaps[I].HeaderText) then
        FGaps[I].Orphan := False
      else
        Any := True;
    end;
  if not Any then Exit;
  // the gaps go back where they are now; then their folds open
  CommitWindow;
  for I := 0 to High(FGaps) do
    if FGaps[I].Orphan then
    begin
      if FGaps[I].Header then F := FGaps[I].DocFirst - 1 else F := FGaps[I].DocFirst;
      if not FBig.Expand(F) then
        FBig.Reveal(FGaps[I].DocFirst, FGaps[I].DocFirst + FGaps[I].Lines - 1);
    end;
  if Assigned(LargeRefresh) then LargeRefresh(Self) else RefreshWindow;
end;

function TBuffer.TotalLines: Int64;
begin
  Result := FWinBase + FMaster.Lines.Count + FGapLines + FLinesAfter;
end;

function TBuffer.Highlighter: TFoldHighlighter;
begin
  if FColour <> nil then Result := FColour else Result := GetFolds;
end;

function TBuffer.LexStateAt(DocLine: Int64): Integer;
var
  At: Int64;
  Data: RawByteString;
  S: string;
  I, J, St, StOut, N: Integer;
  Toks: TTokenArray;
begin
  Result := 0;
  if (FBig = nil) or (FDoc = nil) or (FColour = nil) or (FColour.Syntax = nil) then Exit;
  if (DocLine <= 1) or not FBig.LexStateBefore(DocLine, At, St) then Exit;
  Result := St;
  if At >= DocLine then Exit;
  // from there to the line, through the lexer (under LexStep lines)
  Data := FDoc.ReadRange(FDoc.LineStart(At), FDoc.LineStart(DocLine));
  Toks := nil;
  I := 1;
  while I <= Length(Data) do
  begin
    J := IndexByte(Data[I], Length(Data) - I + 1, 10);
    if J < 0 then J := Length(Data) - I + 1;
    S := Copy(Data, I, J);
    if FDoc.CRLF and (S <> '') and (S[Length(S)] = #13) then SetLength(S, Length(S) - 1);
    FColour.Syntax.Obj.Tokenize(S, St, Toks, N, StOut);
    St := StOut;
    Inc(I, J + 1);
  end;
  Result := St;
end;

procedure TBuffer.SetWinStates(StartLine: Int64);
var
  G: Integer;
begin
  FWinState0 := LexStateAt(StartLine);
  for G := 0 to High(FGaps) do
    FGaps[G].StateAfter := LexStateAt(FGaps[G].DocFirst + FGaps[G].Lines);
end;

function TBuffer.ColourLineStart(Index: Integer; out State: Integer): Boolean;
var
  Lo, Hi, M: Integer;
begin
  State := 0;
  if Index = 0 then
  begin
    State := FWinState0;
    Exit(True);
  end;
  // the line after a gap (the gap after window line Index)
  Lo := 0;
  Hi := High(FGaps);
  while Lo <= Hi do
  begin
    M := (Lo + Hi) div 2;
    if FGaps[M].K = Index then
    begin
      State := FGaps[M].StateAfter;
      Exit(True);
    end;
    if FGaps[M].K < Index then Lo := M + 1 else Hi := M - 1;
  end;
  Result := False;
end;

function TBuffer.GetFolds: TFoldHighlighter;
begin
  if FDoc <> nil then Result := nil else Result := FFolds;
end;

function TBuffer.GapCount: Integer;
begin
  FlushJoin;
  Result := Length(FGaps);
end;

function TBuffer.Gap(I: Integer): TWinGap;
begin
  FlushJoin;
  Result := FGaps[I];
end;

function TBuffer.GapAfter(W: Integer): Integer;
var
  I: Integer;
begin
  FlushJoin;
  for I := 0 to High(FGaps) do
    if FGaps[I].K = W then Exit(I)
    else if FGaps[I].K > W then Break;
  Result := -1;
end;

procedure TBuffer.GapRange(I: Integer; out A, B: Int64);
var
  J: Integer;
begin
  FlushJoin;
  A := FWinBase + FGaps[I].K + 1;
  for J := 0 to I - 1 do Inc(A, FGaps[J].Lines);
  B := A + FGaps[I].Lines - 1;
end;

function TBuffer.WinToAbs(W: Int64): Int64;
var
  I: Integer;
begin
  FlushJoin;
  Result := FWinBase + W;
  for I := 0 to High(FGaps) do
    if FGaps[I].K < W then Inc(Result, FGaps[I].Lines) else Break;
end;

function TBuffer.AbsToWin(A: Int64): Int64;
var
  I: Integer;
  Off: Int64;
begin
  FlushJoin;
  Off := FWinBase;
  for I := 0 to High(FGaps) do
  begin
    if A <= Off + FGaps[I].K then Exit(A - Off);
    if A <= Off + FGaps[I].K + FGaps[I].Lines then
      Exit(Max(1, Min(FGaps[I].K, FMaster.Lines.Count)));
    Inc(Off, FGaps[I].Lines);
  end;
  Result := A - Off;
end;

function TBuffer.HidesLine(A: Int64): Boolean;
var
  I: Integer;
  Off: Int64;
begin
  FlushJoin;
  Result := False;
  Off := FWinBase;
  for I := 0 to High(FGaps) do
  begin
    if A <= Off + FGaps[I].K then Exit;
    if A <= Off + FGaps[I].K + FGaps[I].Lines then Exit(True);
    Inc(Off, FGaps[I].Lines);
  end;
end;

function TBuffer.ShowsLine(A: Int64): Boolean;
var
  W: Int64;
begin
  W := AbsToWin(A);
  Result := (W >= 1) and (W <= FMaster.Lines.Count) and not HidesLine(A);
end;

function TBuffer.WinDocLine(W: Integer): Int64;
var
  I, O: Integer;
begin
  FlushJoin;
  if FDoc = nil then Exit(W);
  if FLineEvLost then Exit(-1);
  // back through the line edits to the line as loaded
  O := W - 1;
  for I := FLineEvCount - 1 downto 0 do
    with FLineEv[I] do
      if Y > 0 then
      begin
        if O >= X + Y then Dec(O, Y)
        else if O >= X then Exit(-1);
      end
      else if O >= X then
        Inc(O, -Y);
  Result := FWinBase + O + 1;
  for I := 0 to High(FGaps) do
    if FGaps[I].KOrig <= O then Inc(Result, FGaps[I].Lines) else Break;
end;

function TBuffer.DocLineToAbs(DocLine: Int64): Int64;
var
  I: Integer;
  Off: Int64;
begin
  FlushJoin;
  if DocLine <= FWinBase then Exit(DocLine);
  // in a gap: its lines are as committed
  Off := 0;
  for I := 0 to High(FGaps) do
  begin
    if (DocLine >= FGaps[I].DocFirst) and (DocLine < FGaps[I].DocFirst + FGaps[I].Lines) then
      Exit(FWinBase + FGaps[I].K + Off + 1 + (DocLine - FGaps[I].DocFirst));
    Inc(Off, FGaps[I].Lines);
  end;
  Result := DocLine - FWinOrigLines + FMaster.Lines.Count;
end;

function TBuffer.LineText(N: Int64): string;
var
  DocLine, S, E, Off: Int64;
  I: Integer;
begin
  FlushJoin;
  Result := '';
  if not IsLarge then
  begin
    if (N >= 1) and (N <= FMaster.Lines.Count) then Result := FMaster.Lines[N - 1];
    Exit;
  end;
  if N <= FWinBase then
    DocLine := N
  else
  begin
    DocLine := -1;
    Off := FWinBase;
    for I := 0 to High(FGaps) do
    begin
      if N <= Off + FGaps[I].K then Break;
      if N <= Off + FGaps[I].K + FGaps[I].Lines then
      begin
        DocLine := FGaps[I].DocFirst + (N - Off - FGaps[I].K - 1);
        Break;
      end;
      Inc(Off, FGaps[I].Lines);
    end;
    if DocLine < 0 then
    begin
      if N - Off <= FMaster.Lines.Count then
        Exit(FMaster.Lines[N - Off - 1]);
      DocLine := N - FMaster.Lines.Count + FWinOrigLines;
    end;
  end;
  S := FDoc.LineStart(DocLine);
  E := FDoc.LineStart(DocLine + 1);
  Result := FDoc.ReadRange(S, E);
  if (Result <> '') and (Result[Length(Result)] = #10) then SetLength(Result, Length(Result) - 1);
  if (Result <> '') and (Result[Length(Result)] = #13) then SetLength(Result, Length(Result) - 1);
end;

{ window lines First..Last (1-based) as document text: each ends in a line
  end, the last one only when EndNL }
function TBuffer.JoinLines(First, Last: Integer; EndNL: Boolean): RawByteString;
var
  EOL: string;
  I, Total, P, L: Integer;
  S: string;
begin
  Result := '';
  if Last < First then Exit;
  if FDoc.CRLF then EOL := #13#10 else EOL := #10;
  Total := 0;
  for I := First - 1 to Last - 1 do
    Inc(Total, Length(FMaster.Lines[I]) + Length(EOL));
  if not EndNL then Dec(Total, Length(EOL));
  SetLength(Result, Total);
  P := 1;
  for I := First - 1 to Last - 1 do
  begin
    S := FMaster.Lines[I];
    L := Length(S);
    if L > 0 then Move(S[1], Result[P], L);
    Inc(P, L);
    if (I < Last - 1) or EndNL then
    begin
      Move(EOL[1], Result[P], Length(EOL));
      Inc(P, Length(EOL));
    end;
  end;
end;

{ Writes the window's text into the document: the stretch before each gap
  and the one after the last, from the end back (the earlier offsets stay
  right), so the hidden lines are never rewritten. The folds and the line
  rules move with the lines (MapCommitLine). }
procedure TBuffer.CommitWindow;
var
  N, J, K0, K1: Integer;
  A, B, Pos, DocLine, OldLine, Len: Int64;
  Text: RawByteString;
  NewLen: array of Int64;
begin
  FlushJoin;
  if (FDoc = nil) or (FMaster.ChangeStamp = FWinStamp) then Exit;
  N := Length(FGaps);
  SetLength(NewLen, N + 1);
  SetLength(FCommitMap, 2 * N + 1);
  // the old line ranges (chunk j at 2j, gap j at 2j + 1)
  OldLine := FWinBase + 1;
  for J := 0 to N do
  begin
    if J = 0 then K0 := 0 else K0 := FGaps[J - 1].KOrig;
    if J < N then K1 := FGaps[J].KOrig else K1 := FWinOrigLines;
    FCommitMap[2 * J].OldStart := OldLine;
    FCommitMap[2 * J].OldCount := K1 - K0;
    Inc(OldLine, K1 - K0);
    if J < N then
    begin
      FCommitMap[2 * J + 1].OldStart := OldLine;
      FCommitMap[2 * J + 1].OldCount := FGaps[J].Lines;
      Inc(OldLine, FGaps[J].Lines);
    end;
  end;
  for J := N downto 0 do
  begin
    if J = 0 then K0 := 0 else K0 := FGaps[J - 1].K;
    if J < N then K1 := FGaps[J].K else K1 := FMaster.Lines.Count;
    if J = 0 then A := FWinStartOff else A := FGaps[J - 1].EndOff;
    if J < N then B := FGaps[J].StartOff else B := FWinEndOff;
    // before a gap every line ends in a line end
    Text := JoinLines(K0 + 1, K1, (J < N) or FWinEndsNL);
    FDoc.Replace(A, B, Text);
    NewLen[J] := Length(Text);
  end;
  // where things are now
  Pos := FWinStartOff;
  DocLine := FWinBase + 1;
  for J := 0 to N do
  begin
    if J = 0 then K0 := 0 else K0 := FGaps[J - 1].K;
    if J < N then K1 := FGaps[J].K else K1 := FMaster.Lines.Count;
    FCommitMap[2 * J].NewStart := DocLine;
    FCommitMap[2 * J].NewCount := K1 - K0;
    Inc(Pos, NewLen[J]);
    Inc(DocLine, K1 - K0);
    if J < N then
    begin
      Len := FGaps[J].EndOff - FGaps[J].StartOff;
      FGaps[J].StartOff := Pos;
      FGaps[J].EndOff := Pos + Len;
      Pos := FGaps[J].EndOff;
      FCommitMap[2 * J + 1].NewStart := DocLine;
      FCommitMap[2 * J + 1].NewCount := FGaps[J].Lines;
      FGaps[J].DocFirst := DocLine;
      FGaps[J].KOrig := FGaps[J].K;
      Inc(DocLine, FGaps[J].Lines);
    end;
  end;
  FWinEndOff := Pos;
  FCommitDelta := FMaster.Lines.Count - FWinOrigLines;
  if FBig <> nil then
  begin
    FBig.Remap(@MapCommitLine);
    // the folds the gaps show collapsed start where the gaps say (lines
    // moved inside a stretch only map roughly)
    for J := 0 to N - 1 do
      if not FGaps[J].Orphan then
        FBig.Anchor(FGaps[J].DocFirst, FGaps[J].DocFirst + FGaps[J].Lines - 1, FGaps[J].Header);
    FFolds.OnChange := nil;
    try
      FFolds.RemapLineRules(@MapCommitLine);
    finally
      FFolds.OnChange := @FoldRulesChanged;
    end;
    FBig.RequestScan;
  end;
  FCommitMap := nil;
  FWinOrigLines := FMaster.Lines.Count;
  FWinStamp := FMaster.ChangeStamp;
  FLineEvCount := 0;
  FLineEvLost := False;
end;

{ a document line before CommitWindow to the line after it: lines in a
  stretch of the window keep their place in it (cut to its new length) }
function TBuffer.MapCommitLine(Line: Int64): Int64;
var
  I: Integer;
begin
  if (FCommitMap = nil) or (Line < FCommitMap[0].OldStart) then Exit(Line);
  for I := 0 to High(FCommitMap) do
    with FCommitMap[I] do
      if Line < OldStart + OldCount then
      begin
        if Odd(I) then Exit(NewStart + (Line - OldStart));
        if NewCount = 0 then Exit(NewStart);
        Exit(NewStart + Min(Line - OldStart, NewCount - 1));
      end;
  Result := Line + FCommitDelta;
end;

procedure TBuffer.LoadWindow(StartLine: Int64);
var
  L: TWinLayout;
  M: TWinMarker;
begin
  CommitWindow;
  StartLine := EnsureRange(StartLine, 1, Max(1, FDoc.LineCount));
  PlanWindow(StartLine, L);
  if FWinLoaded and SameLayout(L) then
    Exit; // already showing exactly this range
  M := nil;
  if FWinLoaded then M := CaptureWindow;
  LoadLayout(L);
  if M <> nil then
  begin
    // The undo items so far belong to the old range: undoing past this point
    // reloads it. Pending redo items belong to it too, so redo reloads it
    // first.
    if TextLines.RedoList.CanUndo then
      PushMarker(TextLines.RedoList, CopyMarker(M));
    PushMarker(TextLines.UndoList, M);
  end;
end;

procedure TBuffer.RefreshWindow;
begin
  if FDoc = nil then Exit;
  LoadWindow(FWinBase + 1);
end;

{ The window from StartLine: about LargeWindowBytes of shown lines, leaving
  out what the collapsed folds hide. A start inside a gap moves to the
  fold's first line (or past the gap when that is hidden too). }
procedure TBuffer.PlanWindow(StartLine: Int64; out L: TWinLayout);
var
  G: TBigGaps;
  J, N, Cnt: Integer;
  Total, Cur, CurOff, SegEnd, SegEndOff, Budget, E: Int64;
  Data: RawByteString;
  P, Q, NB: SizeInt;
begin
  L := Default(TWinLayout);
  Total := Max(1, FDoc.LineCount);
  if FBig <> nil then G := FBig.Gaps else G := nil;
  if G <> nil then
  begin
    J := FBig.GapAt(StartLine);
    if J >= 0 then
    begin
      if G[J].Header and (G[J].First > 1) then StartLine := G[J].First - 1
      else if G[J].Last < Total then StartLine := G[J].Last + 1
      else if G[J].First > 1 then StartLine := G[J].First - 1;
    end;
  end;
  L.StartLine := StartLine;
  L.StartOff := FDoc.LineStart(StartLine);
  Budget := LargeWindowBytes;
  Cur := StartLine;
  CurOff := L.StartOff;
  if G <> nil then J := FBig.GapFrom(Cur) else J := 0;
  N := 0;
  Cnt := 0;   // lines read so far (0: none yet)
  while True do
  begin
    if J < Length(G) then SegEnd := G[J].First - 1 else SegEnd := Total;
    SegEndOff := FDoc.LineStart(SegEnd + 1);
    if SegEndOff - CurOff > Budget then
    begin
      // the window ends in this stretch, after its last complete line
      Data := FDoc.ReadRange(CurOff, CurOff + Budget);
      P := Length(Data);
      while (P > 0) and (Data[P] <> #10) do Dec(P);
      if P > 0 then
        E := CurOff + P
      else if (Cnt = 0) and (N = 0) then
      begin
        // one line longer than the window: show its start (cut on a UTF-8
        // character boundary); the rest stays on disk untouched
        Q := Length(Data);
        while (Q > 0) and ((Ord(Data[Q]) and $C0) = $80) do Dec(Q);
        if (Q > 0) and (Ord(Data[Q]) >= $C0) then
        begin
          if Ord(Data[Q]) >= $F0 then NB := 4
          else if Ord(Data[Q]) >= $E0 then NB := 3
          else NB := 2;
          if Q + NB - 1 > Length(Data) then Dec(Q) else Q := Length(Data);
        end
        else
          Q := Length(Data);
        E := CurOff + Q;
        L.Truncated := True;
      end
      else
        E := CurOff;
      Break;
    end;
    Dec(Budget, SegEndOff - CurOff);
    if SegEnd >= Cur then Inc(Cnt, SegEnd - Cur + 1);
    if J >= Length(G) then
    begin
      E := SegEndOff;
      Break;
    end;
    SetLength(L.Gaps, N + 1);
    L.Gaps[N] := Default(TWinGap);
    L.Gaps[N].StartOff := SegEndOff;
    L.Gaps[N].EndOff := FDoc.LineStart(G[J].Last + 1);
    L.Gaps[N].Lines := G[J].Last - G[J].First + 1;
    L.Gaps[N].DocFirst := G[J].First;
    L.Gaps[N].Header := G[J].Header and (G[J].First - 1 >= StartLine);
    CurOff := L.Gaps[N].EndOff;
    Cur := G[J].Last + 1;
    Inc(N);
    Inc(J);
    if Cur > Total then
    begin
      E := CurOff;
      Break;
    end;
  end;
  L.EndOff := E;
end;

function TBuffer.SameLayout(const L: TWinLayout): Boolean;
var
  I: Integer;
begin
  Result := (L.StartOff = FWinStartOff) and (L.EndOff = FWinEndOff) and
    (L.StartLine = FWinBase + 1) and (Length(L.Gaps) = Length(FGaps));
  if not Result then Exit;
  for I := 0 to High(FGaps) do
    if (L.Gaps[I].StartOff <> FGaps[I].StartOff) or (L.Gaps[I].EndOff <> FGaps[I].EndOff) then
      Exit(False);
end;

{ Loads a window layout into the master editor: the document's lines from
  L.StartLine to L.EndOff, without the gaps. Undo and redo are not touched:
  callers record the move. }
procedure TBuffer.LoadLayout(const L: TWinLayout);
var
  Data: RawByteString;
  SL: TStringList;
  I, J: SizeInt;
  G, NG: Integer;
  Line: string;
  T: TSynEditStrings;
  A, B, Hidden: Int64;

  procedure AddLines(const D: RawByteString);
  begin
    I := 1;
    while I <= Length(D) do
    begin
      J := IndexByte(D[I], Length(D) - I + 1, 10);
      if J < 0 then
      begin
        Line := Copy(D, I, MaxInt);
        I := Length(D) + 1;
      end
      else
      begin
        Line := Copy(D, I, J);
        Inc(I, J + 1);
      end;
      if FDoc.CRLF and (Line <> '') and (Line[Length(Line)] = #13) then
        SetLength(Line, Length(Line) - 1);
      SL.Add(Line);
    end;
  end;

begin
  FlushJoin;
  NG := Length(L.Gaps);
  FGaps := Copy(L.Gaps);
  FTruncated := L.Truncated;
  FWinEndsNL := True;
  SL := TStringList.Create;
  try
    Hidden := 0;
    for G := 0 to NG do
    begin
      if G = 0 then A := L.StartOff else A := L.Gaps[G - 1].EndOff;
      if G < NG then B := L.Gaps[G].StartOff else B := L.EndOff;
      Data := FDoc.ReadRange(A, B);
      if (G = NG) and (Data <> '') then
        FWinEndsNL := Data[Length(Data)] = #10;
      AddLines(Data);
      if G < NG then
      begin
        FGaps[G].K := SL.Count;
        FGaps[G].KOrig := SL.Count;
        FGaps[G].Orphan := False;
        if FGaps[G].Header and (SL.Count > 0) then
          FGaps[G].HeaderText := SL[SL.Count - 1]
        else
          FGaps[G].Header := False;
        Inc(Hidden, FGaps[G].Lines);
      end;
    end;
    Data := '';
    // before the lines go in: the highlighter reads these as it scans them
    SetWinStates(L.StartLine);
    T := TextLines;
    // Lines.Clear would make every editor on the buffer clear its undo
    // history, so swap the lines without it, and keep the swap itself out of
    // undo and redo
    FLoading := True;
    T.UndoList.Lock;
    T.RedoList.Lock;
    T.BeginUpdate;
    try
      if T.Count > 0 then T.DeleteLines(0, T.Count);
      if SL.Count > 0 then T.InsertStrings(0, SL);
    finally
      T.EndUpdate;
      T.RedoList.Unlock;
      T.UndoList.Unlock;
      FLoading := False;
    end;
    FWinStamp := FMaster.ChangeStamp;
    FWinBase := L.StartLine - 1;
    FWinStartOff := L.StartOff;
    FWinEndOff := L.EndOff;
    FWinOrigLines := SL.Count;
    FGapLines := Hidden;
    FLinesAfter := Max(0, FDoc.LineCount - FWinBase - SL.Count - Hidden);
    FLineEvCount := 0;
    FLineEvLost := False;
    FJoinPending := False;
    FWinLoaded := True;
  finally
    SL.Free;
  end;
end;

function TBuffer.TextLines: TSynEditStrings;
begin
  Result := TSynEditAccess(FMaster).TextBuffer;
end;

{ the loaded range, as it stands after CommitWindow }
function TBuffer.CaptureWindow: TWinMarker;
var
  I: Integer;
begin
  FlushJoin;
  Result := TWinMarker.Create;
  Result.FBuffer := Self;
  Result.FLayout.StartLine := FWinBase + 1;
  Result.FLayout.StartOff := FWinStartOff;
  Result.FLayout.EndOff := FWinEndOff;
  Result.FLayout.Truncated := FTruncated;
  Result.FLayout.Gaps := Copy(FGaps);
  for I := 0 to High(Result.FLayout.Gaps) do
    Result.FLayout.Gaps[I].Header := FGaps[I].Header and not FGaps[I].Orphan;
end;

function TBuffer.CopyMarker(M: TWinMarker): TWinMarker;
begin
  Result := TWinMarker.Create;
  Result.FBuffer := Self;
  Result.FLayout := M.FLayout;
  Result.FLayout.Gaps := Copy(M.FLayout.Gaps);
end;

{ Adds M to AList, unless the latest thing recorded there is a marker too:
  replaying M and then that marker ends in that marker's range, so M adds
  nothing (and long scrolls through a file do not pile up markers). }
procedure TBuffer.PushMarker(AList: TSynEditUndoList; M: TWinMarker);
begin
  if AList.GetLastChange is TWinMarker then
  begin
    M.Free;
    Exit;
  end;
  AList.AddChange(M, True);
  AList.ForceGroupEnd;
end;

{ A window move is not an edit, so recording one must not throw the redo
  list away the way a new edit does. }
procedure TBuffer.UndoAdded(Sender: TObject);
var
  L: TSynEditUndoList;
  Old, NewReal: Boolean;
  Cnt: Integer;
begin
  L := TSynEditUndoList(Sender);
  Old := L.IsInsideRedo;
  // a new real group, or a real edit merged into a marker-only group
  Cnt := L.ItemCount;
  if Cnt > FLastCount then
    NewReal := not IsMarkerGroup(L.PeekItem)
  else
    NewReal := (Cnt = FLastCount) and FTopMarker and not IsMarkerGroup(L.PeekItem);
  if NewReal then
  begin
    // a new edit (not a redo) drops the redo list: if the saved state was
    // in it, it is gone
    if not Old and (FSavedDepth > FDepth) then FSavedDepth := -1;
    Inc(FDepth);
  end;
  if FSavePending and (Cnt >= FLastCount) and not IsMarkerGroup(L.PeekItem) then
  begin
    FSavePending := False;
    FSavedDepth := FDepth;
  end;
  SyncUndoState;
  if IsMarkerGroup(L.PeekItem) then L.IsInsideRedo := True;
  try
    if Assigned(FOrigAddedUndo) then FOrigAddedUndo(Sender);
  finally
    L.IsInsideRedo := Old;
  end;
end;

{ Runs while SynEdit undoes or redoes M: go back to M's range and record the
  opposite move in the list being built (redo while undoing, undo while
  redoing). }
procedure TBuffer.SwitchWindow(M: TWinMarker);
var
  Back: TWinMarker;
  T: TSynEditStrings;
begin
  if FDoc = nil then Exit;
  T := TextLines;
  CommitWindow;
  Back := CaptureWindow;
  LoadLayout(M.FLayout);
  SyncCollapses(M.FLayout);
  if T.IsUndoing then
    PushMarker(T.RedoList, Back)
  else
    PushMarker(T.UndoList, Back);
end;

{ after a marker brought back an earlier window: the folds it shows
  collapsed are collapsed, those it shows open in it are open }
procedure TBuffer.SyncCollapses(const L: TWinLayout);
var
  I, J: Integer;
  A, B, F: Int64;
  Keep: Boolean;
  C: TBigCollapses;
begin
  if FBig = nil then Exit;
  A := FWinBase + 1;
  B := FWinBase + FMaster.Lines.Count + FGapLines;
  C := nil;
  for I := 0 to FBig.CollapsedCount - 1 do
  begin
    F := FBig.Collapses[I].First;
    Keep := (F < A) or (F > B);
    if not Keep then
      for J := 0 to High(FGaps) do
        if (F >= FGaps[J].DocFirst - 1) and (F <= FGaps[J].DocFirst + FGaps[J].Lines - 1) then
          Keep := True;
    if Keep then
    begin
      SetLength(C, Length(C) + 1);
      C[High(C)] := FBig.Collapses[I];
    end;
  end;
  for J := 0 to High(FGaps) do
  begin
    SetLength(C, Length(C) + 1);
    if FGaps[J].Header then
      C[High(C)].First := FGaps[J].DocFirst - 1
    else
      C[High(C)].First := FGaps[J].DocFirst;
    C[High(C)].Last := FGaps[J].DocFirst + FGaps[J].Lines - 1;
    C[High(C)].Hidden := not FGaps[J].Header;
  end;
  FBig.SetCollapses(C);
end;

procedure TBuffer.Undo(Ed: TSynEdit);
var
  L: TSynEditUndoList;
  WasMarker: Boolean;
begin
  L := TextLines.UndoList;
  repeat
    WasMarker := IsMarkerGroup(L.PeekItem);
    if L.CanUndo and not WasMarker then Dec(FDepth);
    Ed.Undo;
    SyncUndoState;
  until not (WasMarker and L.CanUndo);
end;

procedure TBuffer.Redo(Ed: TSynEdit);
var
  L: TSynEditUndoList;
  WasMarker: Boolean;
begin
  L := TextLines.RedoList;
  repeat
    WasMarker := IsMarkerGroup(L.PeekItem);
    Ed.Redo;        // UndoAdded counts the group it puts back
    SyncUndoState;
  until not (WasMarker and L.CanUndo);
end;

{ the bytes of lines A..B that the collapsed folds leave shown }
function TBuffer.VisibleBytes(A, B: Int64): Int64;
var
  G: TBigGaps;
  J: Integer;
  X, Y: Int64;
begin
  Result := FDoc.LineStart(B + 1) - FDoc.LineStart(A);
  if FBig = nil then Exit;
  G := FBig.Gaps;
  for J := FBig.GapFrom(A) to High(G) do
  begin
    if G[J].First > B then Break;
    X := Max(A, G[J].First);
    Y := Min(B, G[J].Last);
    if Y >= X then Dec(Result, FDoc.LineStart(Y + 1) - FDoc.LineStart(X));
  end;
end;

{ the line to start a window at so that about Room bytes of shown lines
  come before Line }
function TBuffer.StartBefore(Line, Room: Int64): Int64;
var
  G: TBigGaps;
  J: Integer;
  Cur, SegStart, SegBytes, Off: Int64;
begin
  if FBig <> nil then G := FBig.Gaps else G := nil;
  Cur := Line;
  while True do
  begin
    // the shown stretch that ends just before Cur
    if G <> nil then J := FBig.GapFrom(Cur) - 1 else J := -1;
    if J >= 0 then SegStart := G[J].Last + 1 else SegStart := 1;
    SegBytes := FDoc.LineStart(Cur) - FDoc.LineStart(SegStart);
    if SegBytes >= Room then
    begin
      Off := FDoc.LineStart(Cur) - Room;
      Result := Max(SegStart, Min(Cur, FDoc.LineOfOffset(Off) + 1));
      Exit;
    end;
    Dec(Room, SegBytes);
    if J < 0 then Exit(1);
    // on past the gap: its fold's first line is the next shown line up
    Cur := G[J].First;
    if Cur <= 1 then Exit(1);
  end;
end;

procedure TBuffer.CenterOn(Line, KeepLine: Int64);
var
  Total, Lo, Hi, Room: Int64;
begin
  CommitWindow;
  Total := Max(1, FDoc.LineCount);
  Line := EnsureRange(Line, 1, Total);
  // a line in a collapsed fold: open it
  if FBig <> nil then FBig.Reveal(Line, Line);
  Lo := Line;
  Hi := Line;
  if KeepLine > 0 then
  begin
    KeepLine := EnsureRange(KeepLine, 1, Total);
    Lo := Min(Line, KeepLine);
    Hi := Max(Line, KeepLine);
  end;
  // put about half of the room not needed for Lo..Hi before Lo, measured
  // in bytes (line lengths vary), so the window is centred on the lines
  Room := Max(0, LargeWindowBytes - VisibleBytes(Lo, Hi)) div 2;
  LoadWindow(StartBefore(Lo, Room));
  if not ShowsLine(Line) then
    LoadWindow(Line);
end;

{ TBufferList }

constructor TBufferList.Create(AHost: TWinControl);
begin
  FItems := TList.Create;
  FHost := AHost;
  FNextId := 1;
end;

destructor TBufferList.Destroy;
var
  I: Integer;
begin
  for I := 0 to FItems.Count - 1 do
    TBuffer(FItems[I]).Free;
  FItems.Free;
  inherited Destroy;
end;

function TBufferList.GetCount: Integer;
begin
  Result := FItems.Count;
end;

function TBufferList.GetItem(Index: Integer): TBuffer;
begin
  Result := TBuffer(FItems[Index]);
end;

function TBufferList.NewBuffer: TBuffer;
begin
  Result := TBuffer.Create(FNextId, FHost);
  Inc(FNextId);
  FItems.Add(Result);
end;

function TBufferList.OpenFile(const AFileName: string): TBuffer;
var
  Full: string;
begin
  Full := ExpandFileName(AFileName);
  Result := FindByFile(Full);
  if Result <> nil then Exit;
  Result := NewBuffer;
  try
    if not FileExists(Full) then
      Result.FileName := Full // new file, created on first write
    else if FileSizeUtf8(Full) >= LargeFileThreshold then
      Result.OpenLarge(Full)
    else
      Result.LoadFromFile(Full);
  except
    Remove(Result);
    raise;
  end;
end;

function TBufferList.FindById(AId: Integer): TBuffer;
var
  I: Integer;
begin
  for I := 0 to FItems.Count - 1 do
    if TBuffer(FItems[I]).Id = AId then
      Exit(TBuffer(FItems[I]));
  Result := nil;
end;

function TBufferList.FindByFile(const AFileName: string): TBuffer;
var
  I: Integer;
begin
  for I := 0 to FItems.Count - 1 do
    if (TBuffer(FItems[I]).FileName <> '') and
       (CompareFilenames(TBuffer(FItems[I]).FileName, AFileName) = 0) then
      Exit(TBuffer(FItems[I]));
  Result := nil;
end;

procedure TBufferList.UpdateLanguages;
var
  I: Integer;
begin
  for I := 0 to FItems.Count - 1 do
    TBuffer(FItems[I]).UpdateLanguage;
end;

procedure TBufferList.ApplyTableView;
var
  I: Integer;
  L: TLanguage;
begin
  for I := 0 to FItems.Count - 1 do
  begin
    L := TBuffer(FItems[I]).Language;
    SetTableAlign(TBuffer(FItems[I]).TextLines, TableViewEnabled and (L <> nil) and L.AlignTables);
  end;
end;

function TBufferList.IndexOf(B: TBuffer): Integer;
begin
  Result := FItems.IndexOf(B);
end;

procedure TBufferList.Remove(B: TBuffer);
begin
  FItems.Remove(B);
  B.Free;
end;

procedure TBufferList.Extract(B: TBuffer);
begin
  FItems.Remove(B);
end;

end.
