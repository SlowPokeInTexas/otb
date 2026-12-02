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

  Modified is worked out from the history, not from SynEdit's flag (window
  reloads would upset that): FDepth counts the real (non-marker) undo groups,
  FSavedDepth is FDepth when the text matched the file, or -1 once that
  state can no longer be reached (undone below it, then edited). }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, Controls, Types, LazFileUtils, SynEdit, SynEditTypes,
  SynEditTextBase, LazSynEditText, largefile, folding, languages, gutter, linediff;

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

  { TWinMarker - an undo/redo item that reloads a large file's window range }

  TWinMarker = class(TSynEditUndoItem)
  private
    FBuffer: TBuffer;
    FStartLine, FStartOff, FEndOff: Int64;
    FTruncated: Boolean;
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
    procedure LoadRange(StartLine, S, E: Int64; Truncated: Boolean);
    procedure SwitchWindow(M: TWinMarker);
    procedure SyncUndoState;
    procedure ResetHistory;
    function OpenGroupHasEdits: Boolean;
    procedure SetModified(AValue: Boolean);
    function JoinWindow: RawByteString;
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
    { absolute line for a document line that lies outside the window }
    function DocLineToAbs(DocLine: Int64): Int64;
    procedure CommitWindow;
    procedure LoadWindow(StartLine: Int64);
    { reloads the window around Line, keeping KeepLine in it too if > 0 }
    procedure CenterOn(Line, KeepLine: Int64);
    { undo / redo one step through Ed (any editor showing this buffer);
      window reloads in a large file are passed over, not counted as steps }
    procedure Undo(Ed: TSynEdit);
    procedure Redo(Ed: TSynEdit);
    property Id: Integer read FId;
    property FileName: string read FFileName write SetFileName;
    { fold points (regex pairs, manual regions); nil for a large file }
    property Folds: TFoldHighlighter read FFolds;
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
    property Count: Integer read GetCount;
    property Items[Index: Integer]: TBuffer read GetItem; default;
  end;

function GetFileStamp(const AFileName: string): TFileStamp;
function SameStamp(const A, B: TFileStamp): Boolean;

implementation

{$IFDEF UNIX}
uses
  BaseUnix;
{$ENDIF}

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
  Result := Format('window line %d [%d..%d)', [FStartLine, FStartOff, FEndOff]);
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
  end
  else
  begin
    FFolds.SetLanguagePairs(nil);
    FFolds.SetSyntax(nil);
  end;
  try
    FFolds.UseFilePatterns(FFileName);
  except
    // a bad pattern file: no pattern folds (fold_patterns reports it)
  end;
end;

destructor TBuffer.Destroy;
begin
  FMaster.Highlighter := nil;
  if FFolds <> nil then FFolds.Detach;   // before the view it watches goes
  if FMarks <> nil then FMarks.Detach;
  if FDiagAnchors <> nil then FDiagAnchors.Detach;
  FMaster.Free;
  FMarks.Free;
  FDiagAnchors.Free;
  Diags.Free;
  FFolds.Free;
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
  // no folding in large files (the text is only a window onto the file)
  if FFolds <> nil then
  begin
    FMaster.Highlighter := nil;
    FFolds.Detach;
    FreeAndNil(FFolds);
  end;
  FDiskStamp := GetFileStamp(AFileName);
  FDoc := TLargeDoc.Create(AFileName, LargeProgress);
  FFileName := FDoc.FileName;
  if FDoc.HasBOM then FEncoding := teUTF8BOM else FEncoding := teUTF8;
  LoadWindow(1);
  FMaster.ClearUndo;
  FMaster.Modified := False;
  ResetHistory;
  UpdateLanguage;
end;

procedure TBuffer.SaveToFile(const AFileName: string);
var
  M: TStringStream;
  F: TFileStream;
  Raw: RawByteString;
begin
  if IsLarge then
  begin
    CommitWindow;
    FDoc.OnProgress := LargeProgress;
    FDoc.SaveAs(AFileName);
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
  D := TLargeDoc.Create(FFileName, LargeProgress);
  FDoc.Free;
  FDoc := D;
  if FDoc.HasBOM then FEncoding := teUTF8BOM else FEncoding := teUTF8;
  // nothing of the old window may be committed to the new document
  FWinStamp := FMaster.ChangeStamp;
  FWinLoaded := False;
  CenterOn(Line, 0);
  FMaster.ClearUndo;
  FMaster.Modified := False;
  ResetHistory;
  FDiskStamp := Stamp;
end;

function TBuffer.TotalLines: Int64;
begin
  Result := FWinBase + FMaster.Lines.Count + FLinesAfter;
end;

function TBuffer.DocLineToAbs(DocLine: Int64): Int64;
begin
  if DocLine <= FWinBase then
    Result := DocLine
  else
    Result := DocLine - FWinOrigLines + FMaster.Lines.Count;
end;

function TBuffer.LineText(N: Int64): string;
var
  DocLine, S, E: Int64;
begin
  if (N > FWinBase) and (N <= FWinBase + FMaster.Lines.Count) then
    Exit(FMaster.Lines[N - FWinBase - 1]);
  Result := '';
  if not IsLarge then Exit;
  if N <= FWinBase then
    DocLine := N
  else
    DocLine := N - FMaster.Lines.Count + FWinOrigLines;
  S := FDoc.LineStart(DocLine);
  E := FDoc.LineStart(DocLine + 1);
  Result := FDoc.ReadRange(S, E);
  if (Result <> '') and (Result[Length(Result)] = #10) then SetLength(Result, Length(Result) - 1);
  if (Result <> '') and (Result[Length(Result)] = #13) then SetLength(Result, Length(Result) - 1);
end;

function TBuffer.JoinWindow: RawByteString;
var
  EOL: string;
  I, Total, P, L: Integer;
  S: string;
begin
  if FDoc.CRLF then EOL := #13#10 else EOL := #10;
  Total := 0;
  for I := 0 to FMaster.Lines.Count - 1 do
    Inc(Total, Length(FMaster.Lines[I]) + Length(EOL));
  if (FMaster.Lines.Count > 0) and not FWinEndsNL then
    Dec(Total, Length(EOL));
  SetLength(Result, Total);
  P := 1;
  for I := 0 to FMaster.Lines.Count - 1 do
  begin
    S := FMaster.Lines[I];
    L := Length(S);
    if L > 0 then Move(S[1], Result[P], L);
    Inc(P, L);
    if (I < FMaster.Lines.Count - 1) or FWinEndsNL then
    begin
      Move(EOL[1], Result[P], Length(EOL));
      Inc(P, Length(EOL));
    end;
  end;
end;

procedure TBuffer.CommitWindow;
var
  Text: RawByteString;
begin
  if (FDoc = nil) or (FMaster.ChangeStamp = FWinStamp) then Exit;
  Text := JoinWindow;
  FDoc.Replace(FWinStartOff, FWinEndOff, Text);
  FWinEndOff := FWinStartOff + Length(Text);
  FWinOrigLines := FMaster.Lines.Count;
  FWinStamp := FMaster.ChangeStamp;
end;

procedure TBuffer.LoadWindow(StartLine: Int64);
var
  S, E, DocSize: Int64;
  Data: RawByteString;
  J, L, N: SizeInt;
  Trunc: Boolean;
  M: TWinMarker;
begin
  CommitWindow;
  StartLine := EnsureRange(StartLine, 1, Max(1, FDoc.LineCount));
  DocSize := FDoc.Size;
  S := FDoc.LineStart(StartLine);
  E := Min(DocSize, S + LargeWindowBytes);
  Trunc := False;
  if E < DocSize then
  begin
    // end the window after the last complete line
    Data := FDoc.ReadRange(S, E);
    J := Length(Data);
    while (J > 0) and (Data[J] <> #10) do Dec(J);
    if J > 0 then
      L := J
    else
    begin
      // one line longer than the window: show its start (cut on a UTF-8
      // character boundary); the rest stays on disk untouched
      L := Length(Data);
      while (L > 0) and ((Ord(Data[L]) and $C0) = $80) do Dec(L);
      if (L > 0) and (Ord(Data[L]) >= $C0) then
      begin
        if Ord(Data[L]) >= $F0 then N := 4
        else if Ord(Data[L]) >= $E0 then N := 3
        else N := 2;
        if L + N - 1 > Length(Data) then Dec(L) else L := Length(Data);
      end
      else
        L := Length(Data);
      Trunc := True;
    end;
    E := S + L;
  end;
  if FWinLoaded and (S = FWinStartOff) and (E = FWinEndOff) and
     (StartLine = FWinBase + 1) then
    Exit; // already showing exactly this range
  M := nil;
  if FWinLoaded then M := CaptureWindow;
  LoadRange(StartLine, S, E, Trunc);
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

{ Loads document range [S, E) (StartLine is its first line) into the master
  editor. Undo and redo are not touched: callers record the move. }
procedure TBuffer.LoadRange(StartLine, S, E: Int64; Truncated: Boolean);
var
  Data: RawByteString;
  SL: TStringList;
  I, J: SizeInt;
  Line: string;
  T: TSynEditStrings;
begin
  Data := FDoc.ReadRange(S, E);
  FTruncated := Truncated;
  FWinEndsNL := (Data <> '') and (Data[Length(Data)] = #10);
  SL := TStringList.Create;
  try
    I := 1;
    while I <= Length(Data) do
    begin
      J := IndexByte(Data[I], Length(Data) - I + 1, 10);
      if J < 0 then
      begin
        Line := Copy(Data, I, MaxInt);
        I := Length(Data) + 1;
      end
      else
      begin
        Line := Copy(Data, I, J);
        Inc(I, J + 1);
      end;
      if FDoc.CRLF and (Line <> '') and (Line[Length(Line)] = #13) then
        SetLength(Line, Length(Line) - 1);
      SL.Add(Line);
    end;
    Data := '';
    T := TextLines;
    // Lines.Clear would make every editor on the buffer clear its undo
    // history, so swap the lines without it, and keep the swap itself out of
    // undo and redo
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
    end;
    FWinStamp := FMaster.ChangeStamp;
    FWinBase := StartLine - 1;
    FWinStartOff := S;
    FWinEndOff := E;
    FWinOrigLines := SL.Count;
    FLinesAfter := Max(0, FDoc.LineCount - FWinBase - SL.Count);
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
begin
  Result := TWinMarker.Create;
  Result.FBuffer := Self;
  Result.FStartLine := FWinBase + 1;
  Result.FStartOff := FWinStartOff;
  Result.FEndOff := FWinEndOff;
  Result.FTruncated := FTruncated;
end;

function TBuffer.CopyMarker(M: TWinMarker): TWinMarker;
begin
  Result := TWinMarker.Create;
  Result.FBuffer := Self;
  Result.FStartLine := M.FStartLine;
  Result.FStartOff := M.FStartOff;
  Result.FEndOff := M.FEndOff;
  Result.FTruncated := M.FTruncated;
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
  LoadRange(M.FStartLine, M.FStartOff, M.FEndOff, M.FTruncated);
  if T.IsUndoing then
    PushMarker(T.RedoList, Back)
  else
    PushMarker(T.UndoList, Back);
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

procedure TBuffer.CenterOn(Line, KeepLine: Int64);
var
  Total, Avg, Est, Lo, Hi, D, LoOff, Room: Int64;
begin
  CommitWindow;
  Total := Max(1, FDoc.LineCount);
  Line := EnsureRange(Line, 1, Total);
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
  LoOff := FDoc.LineStart(Lo);
  Room := Max(0, LargeWindowBytes - (FDoc.LineStart(Hi + 1) - LoOff)) div 2;
  Avg := Max(1, FDoc.Size div Total);
  Est := Room div Avg;
  D := Min(Est, Lo - 1);
  while (D > 0) and (LoOff - FDoc.LineStart(Lo - D) > Room) do
    D := D * 3 div 4;
  LoadWindow(Lo - D);
  if (Line <= FWinBase) or (Line > FWinBase + FMaster.Lines.Count) then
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
