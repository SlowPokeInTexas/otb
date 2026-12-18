unit largefile;

{ Disk-backed document for files too large to load into SynEdit.

  The text is a piece table: an ordered list of byte ranges taken either from
  the original file (opened read-only, never loaded whole) or from an
  "add" file in the temp directory that holds edited text. Replacing a byte
  range only splits pieces and appends to the add file, so editing cost does
  not depend on the file size.

  A sparse line index over the original file (one checkpoint every
  CheckpointLines lines, built in one pass on open) turns "line N" into a byte
  offset by scanning at most a few KB.

  Saving streams the pieces into a temporary file beside the target, then
  renames it over the target; the line index for the new file is built while
  writing. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, RegExpr
  {$IFDEF UNIX}, BaseUnix{$ENDIF};

const
  CheckpointLines = 1024;

type
  TProgressProc = procedure(const Msg: string) of object;

  { how a file's text is stored. The editor works in UTF-8 without a byte
    order mark; the mark (and UTF-16) is restored when the file is saved. }
  TTextEncoding = (teUTF8, teUTF8BOM, teUTF16LE, teUTF16BE);

  TPiece = record
    Src: Byte;     // 0 = original file, 1 = add file
    Off: Int64;    // offset in the source
    Len: Int64;
    LFs: Int64;    // number of #10 bytes in the piece
  end;

  { the document as it stands, for reading from another thread: the pieces
    and the files they are in (the add file only grows, so the pieces stay
    readable until the document is saved or freed) }
  TDocSnapshot = record
    OrigName, AddName: string;
    Pieces: array of TPiece;
    CRLF: Boolean;
    Size: Int64;
  end;

  { Finds a pattern in single lines (used for searching outside the window) }
  TLineMatcher = class
  private
    FPattern, FLowerPattern: string;
    FCase, FRegex, FWord: Boolean;
    FRE: TRegExpr;
    function WordOK(const S: string; P, Len: Integer): Boolean;
  public
    constructor Create(const APattern: string; ACase, ARegex, AWord: Boolean);
    destructor Destroy; override;
    { 1-based byte index of the first (or last) match in S, 0 if none }
    function First(const S: string): Integer;
    function Last(const S: string): Integer;
    { the first match at or after byte From; the last that ends at or before
      byte Before (a backward search from a caret at Before) }
    function FirstFrom(const S: string; From: Integer): Integer;
    function LastBefore(const S: string; Before: Integer): Integer;
  end;

  { TLargeDoc }

  TLargeDoc = class
  private
    FFileName: string;
    FOrig: TFileStream;
    FAdd: TFileStream;
    FAddName: string;
    FAddSize: Int64;
    FCheck: array of Int64;     // FCheck[i] = offset where line i*CheckpointLines starts (0-based)
    FCheckCount: Integer;
    FPieces: array of TPiece;
    FPieceCount: Integer;
    FCRLF: Boolean;
    FBomLen: Integer;           // a UTF-8 byte order mark before the text
    FOnProgress: TProgressProc;
    procedure Progress(const Msg: string);
    procedure BuildIndex;
    procedure ReadSrc(Src: Byte; Off, Len: Int64; var Buf);
    function CountLFsIn(Src: Byte; Off, Len: Int64): Int64;
    function OrigLFBefore(Off: Int64): Int64;
    function OrigAfterLF(G: Int64): Int64;
    function AfterNthLF(const P: TPiece; N: Int64): Int64;
    function MakePiece(Src: Byte; Off, Len: Int64): TPiece;
    function LastByte: Integer;
  public
    constructor Create(const AFileName: string; AProgress: TProgressProc);
    destructor Destroy; override;
    function Size: Int64;
    function LFCount: Int64;
    { lines as an editor shows them: a final line without #10 counts, an
      empty line after a final #10 does not }
    function LineCount: Int64;
    { byte offset where 1-based Line starts (Size if past the end) }
    function LineStart(Line: Int64): Int64;
    { 1-based line containing byte offset Off }
    function LineOfOffset(Off: Int64): Int64;
    function ReadRange(A, B: Int64): RawByteString;
    procedure Replace(A, B: Int64; const Text: RawByteString);
    procedure SaveAs(const ATarget: string);
    { Searches whole lines in byte range [A, B). Returns the document offset
      of the match, or -1. }
    function FindForward(A, B: Int64; M: TLineMatcher): Int64;
    function FindBackward(A, B: Int64; M: TLineMatcher): Int64;
    function Snapshot: TDocSnapshot;
    property FileName: string read FFileName;
    property CRLF: Boolean read FCRLF;
    { the file starts with a UTF-8 byte order mark (kept out of the text,
      written back on save) }
    function HasBOM: Boolean;
    property OnProgress: TProgressProc read FOnProgress write FOnProgress;
  end;

{ the byte order mark at the start of Head: its length (0: none) and kind }
function DetectBOM(const Head: RawByteString; out Enc: TTextEncoding): Integer;
{ file bytes to editor text (UTF-8, no mark) }
function DecodeFileText(const Raw: RawByteString; out Enc: TTextEncoding): string;
{ editor text to file bytes in encoding Enc, with its mark }
function EncodeFileText(const S: string; Enc: TTextEncoding): RawByteString;
function EncodingName(Enc: TTextEncoding): string;

implementation

uses
  LazUTF8;

function DetectBOM(const Head: RawByteString; out Enc: TTextEncoding): Integer;
begin
  Enc := teUTF8;
  Result := 0;
  if (Length(Head) >= 3) and (Head[1] = #$EF) and (Head[2] = #$BB) and (Head[3] = #$BF) then
  begin
    Enc := teUTF8BOM;
    Result := 3;
  end
  else if (Length(Head) >= 2) and (Head[1] = #$FF) and (Head[2] = #$FE) then
  begin
    Enc := teUTF16LE;
    Result := 2;
  end
  else if (Length(Head) >= 2) and (Head[1] = #$FE) and (Head[2] = #$FF) then
  begin
    Enc := teUTF16BE;
    Result := 2;
  end;
end;

procedure SwapBytes(var U: UnicodeString);
var
  I: Integer;
begin
  for I := 1 to Length(U) do
    U[I] := WideChar(Swap(Word(U[I])));
end;

function DecodeFileText(const Raw: RawByteString; out Enc: TTextEncoding): string;
var
  N: Integer;
  U: UnicodeString;
begin
  N := DetectBOM(Raw, Enc);
  case Enc of
    teUTF16LE, teUTF16BE:
      begin
        SetLength(U, (Length(Raw) - N) div 2);
        if Length(U) > 0 then Move(Raw[N + 1], U[1], Length(U) * 2);
        if Enc = teUTF16BE then SwapBytes(U);
        Result := UTF16ToUTF8(U);
      end;
  else
    Result := Copy(Raw, N + 1, MaxInt);
  end;
end;

function EncodeFileText(const S: string; Enc: TTextEncoding): RawByteString;
var
  U: UnicodeString;
begin
  case Enc of
    teUTF8BOM: Result := #$EF#$BB#$BF + S;
    teUTF16LE, teUTF16BE:
      begin
        U := UTF8ToUTF16(S);
        if Enc = teUTF16BE then
        begin
          SwapBytes(U);
          Result := #$FE#$FF;
        end
        else
          Result := #$FF#$FE;
        SetLength(Result, 2 + Length(U) * 2);
        if Length(U) > 0 then Move(U[1], Result[3], Length(U) * 2);
      end;
  else
    Result := S;
  end;
end;

function EncodingName(Enc: TTextEncoding): string;
const
  Names: array[TTextEncoding] of string = ('utf-8', 'utf-8-bom', 'utf-16le', 'utf-16be');
begin
  Result := Names[Enc];
end;

const
  BlockSize = 4 * 1024 * 1024;

function CountLFsBuf(P: PByte; Len: SizeInt): Int64;
var
  I: SizeInt;
begin
  Result := 0;
  while Len > 0 do
  begin
    I := IndexByte(P^, Len, 10);
    if I < 0 then Break;
    Inc(Result);
    Inc(P, I + 1);
    Dec(Len, I + 1);
  end;
end;

{ TLineMatcher }

constructor TLineMatcher.Create(const APattern: string; ACase, ARegex, AWord: Boolean);
begin
  FPattern := APattern;
  FCase := ACase;
  FRegex := ARegex;
  FWord := AWord;
  FLowerPattern := LowerCase(APattern);
  if FRegex then
  begin
    FRE := TRegExpr.Create(APattern);
    FRE.ModifierI := not ACase;
    FRE.Compile;
  end;
end;

destructor TLineMatcher.Destroy;
begin
  FRE.Free;
  inherited Destroy;
end;

function IsWordChar(C: Char): Boolean;
begin
  Result := C in ['A'..'Z', 'a'..'z', '0'..'9', '_', #128..#255];
end;

function TLineMatcher.WordOK(const S: string; P, Len: Integer): Boolean;
begin
  Result := True;
  if not FWord then Exit;
  if (P > 1) and IsWordChar(S[P - 1]) then Exit(False);
  if (P + Len <= Length(S)) and IsWordChar(S[P + Len]) then Exit(False);
end;

function TLineMatcher.First(const S: string): Integer;
begin
  Result := FirstFrom(S, 1);
end;

function TLineMatcher.Last(const S: string): Integer;
begin
  Result := LastBefore(S, MaxInt);
end;

function TLineMatcher.FirstFrom(const S: string; From: Integer): Integer;
var
  Hay: string;
begin
  Result := 0;
  if From < 1 then From := 1;
  if From > Length(S) + 1 then Exit;
  if FRegex then
  begin
    FRE.InputString := S;
    if FRE.ExecPos(From) then
      repeat
        if WordOK(S, FRE.MatchPos[0], FRE.MatchLen[0]) then
          Exit(FRE.MatchPos[0]);
      until not FRE.ExecNext;
    Exit;
  end;
  if FCase then Hay := S else Hay := LowerCase(S);
  repeat
    if FCase then
      Result := Pos(FPattern, Hay, From)
    else
      Result := Pos(FLowerPattern, Hay, From);
    if (Result = 0) or WordOK(S, Result, Length(FPattern)) then Exit;
    From := Result + 1;
  until False;
end;

function TLineMatcher.LastBefore(const S: string; Before: Integer): Integer;
var
  P: Integer;
  Hay: string;
begin
  Result := 0;
  if FRegex then
  begin
    if FRE.Exec(S) then
      repeat
        if FRE.MatchPos[0] >= Before then Break;
        if (Int64(FRE.MatchPos[0]) + FRE.MatchLen[0] <= Before) and
          WordOK(S, FRE.MatchPos[0], FRE.MatchLen[0]) then
          Result := FRE.MatchPos[0];
      until not FRE.ExecNext;
    Exit;
  end;
  if FCase then Hay := S else Hay := LowerCase(S);
  P := 0;
  repeat
    if FCase then
      P := Pos(FPattern, Hay, P + 1)
    else
      P := Pos(FLowerPattern, Hay, P + 1);
    if (P = 0) or (Int64(P) + Length(FPattern) > Before) then Break;
    if WordOK(S, P, Length(FPattern)) then Result := P;
  until False;
end;

{ TLargeDoc }

constructor TLargeDoc.Create(const AFileName: string; AProgress: TProgressProc);
var
  Head: RawByteString;
  Enc: TTextEncoding;
begin
  FFileName := ExpandFileName(AFileName);
  FOnProgress := AProgress;
  FOrig := TFileStream.Create(FFileName, fmOpenRead or fmShareDenyNone);
  FAddName := GetTempFileName(GetTempDir(False), 'otb');
  // not locked: a fold scan (bigfold.pas) reads it from another thread
  FAdd := TFileStream.Create(FAddName, fmCreate or fmShareDenyNone);
  FBomLen := 0;
  if FOrig.Size >= 2 then
  begin
    SetLength(Head, Min(3, FOrig.Size));
    FOrig.ReadBuffer(Head[1], Length(Head));
    FBomLen := DetectBOM(Head, Enc);
    if Enc in [teUTF16LE, teUTF16BE] then
      // (the destructor closes the streams)
      raise Exception.CreateFmt('%s is UTF-16 and too large to convert for editing.',
        [ExtractFileName(FFileName)]);
  end;
  BuildIndex;
  FPieceCount := 0;
  SetLength(FPieces, 16);
  if FOrig.Size > FBomLen then
  begin
    FPieces[0].Src := 0;
    FPieces[0].Off := FBomLen;
    FPieces[0].Len := FOrig.Size - FBomLen;
    FPieces[0].LFs := OrigLFBefore(FOrig.Size);
    FPieceCount := 1;
  end;
end;

destructor TLargeDoc.Destroy;
begin
  FOrig.Free;
  FAdd.Free;
  if FAddName <> '' then DeleteFile(FAddName);
  inherited Destroy;
end;

function TLargeDoc.Snapshot: TDocSnapshot;
begin
  Result.OrigName := FFileName;
  Result.AddName := FAddName;
  Result.Pieces := Copy(FPieces, 0, FPieceCount);
  Result.CRLF := FCRLF;
  Result.Size := Size;
end;

function TLargeDoc.HasBOM: Boolean;
begin
  Result := FBomLen > 0;
end;

procedure TLargeDoc.Progress(const Msg: string);
begin
  if Assigned(FOnProgress) then FOnProgress(Msg);
end;

procedure TLargeDoc.BuildIndex;
var
  Buf: array of Byte;
  Pos0, Total: Int64;
  N, I, J: SizeInt;
  Line: Int64;
  Prev: Byte;
  CRLFKnown: Boolean;
  P: PByte;
  NextReport: Int64;
begin
  Total := FOrig.Size;
  SetLength(Buf, BlockSize);
  FCheckCount := 1;
  SetLength(FCheck, 1024);
  FCheck[0] := 0;
  Line := 0;
  Pos0 := 0;
  Prev := 0;
  CRLFKnown := False;
  FCRLF := False;
  NextReport := 256 * 1024 * 1024;
  FOrig.Position := 0;
  while Pos0 < Total do
  begin
    N := FOrig.Read(Buf[0], Min(BlockSize, Total - Pos0));
    if N <= 0 then Break;
    P := @Buf[0];
    I := 0;
    while I < N do
    begin
      J := IndexByte(P[I], N - I, 10);
      if J < 0 then Break;
      Inc(I, J);
      if not CRLFKnown then
      begin
        if I > 0 then FCRLF := P[I - 1] = 13 else FCRLF := Prev = 13;
        CRLFKnown := True;
      end;
      Inc(Line);
      if Line mod CheckpointLines = 0 then
      begin
        if FCheckCount >= Length(FCheck) then
          SetLength(FCheck, Length(FCheck) * 2);
        FCheck[FCheckCount] := Pos0 + I + 1;
        Inc(FCheckCount);
      end;
      Inc(I);
    end;
    Prev := P[N - 1];
    Inc(Pos0, N);
    if Pos0 >= NextReport then
    begin
      Progress(Format('Indexing %s: %d of %d MB...',
        [ExtractFileName(FFileName), Pos0 shr 20, Total shr 20]));
      Inc(NextReport, 256 * 1024 * 1024);
    end;
  end;
end;

procedure TLargeDoc.ReadSrc(Src: Byte; Off, Len: Int64; var Buf);
var
  S: TFileStream;
begin
  if Len <= 0 then Exit;
  if Src = 0 then S := FOrig else S := FAdd;
  S.Position := Off;
  S.ReadBuffer(Buf, Len);
end;

function TLargeDoc.CountLFsIn(Src: Byte; Off, Len: Int64): Int64;
var
  Buf: array of Byte;
  N: Int64;
begin
  Result := 0;
  if Len <= 0 then Exit;
  if Src = 0 then
    Exit(OrigLFBefore(Off + Len) - OrigLFBefore(Off));
  SetLength(Buf, Min(Len, BlockSize));
  while Len > 0 do
  begin
    N := Min(Len, Length(Buf));
    ReadSrc(Src, Off, N, Buf[0]);
    Inc(Result, CountLFsBuf(@Buf[0], N));
    Inc(Off, N);
    Dec(Len, N);
  end;
end;

{ number of #10 in the original file before byte offset Off }
function TLargeDoc.OrigLFBefore(Off: Int64): Int64;
var
  Lo, Hi, Mid: Integer;
  Start, Len, N: Int64;
  Buf: array of Byte;
begin
  if Off <= 0 then Exit(0);
  if Off > FOrig.Size then Off := FOrig.Size;
  Lo := 0;
  Hi := FCheckCount - 1;
  while Lo < Hi do
  begin
    Mid := (Lo + Hi + 1) div 2;
    if FCheck[Mid] <= Off then Lo := Mid else Hi := Mid - 1;
  end;
  Result := Int64(Lo) * CheckpointLines;
  Start := FCheck[Lo];
  Len := Off - Start;
  SetLength(Buf, Min(Max(Len, 1), BlockSize));
  while Len > 0 do
  begin
    N := Min(Len, Length(Buf));
    ReadSrc(0, Start, N, Buf[0]);
    Inc(Result, CountLFsBuf(@Buf[0], N));
    Inc(Start, N);
    Dec(Len, N);
  end;
end;

{ offset just after the G-th #10 (1-based) of the original file }
function TLargeDoc.OrigAfterLF(G: Int64): Int64;
var
  Ci: Int64;
  Need, N: Int64;
  Pos0: Int64;
  Buf: array of Byte;
  I, J: SizeInt;
begin
  Ci := Min(G div CheckpointLines, FCheckCount - 1);
  Pos0 := FCheck[Ci];
  Need := G - Ci * CheckpointLines;     // #10s still to skip
  if Need = 0 then Exit(Pos0);
  SetLength(Buf, 256 * 1024);
  while Pos0 < FOrig.Size do
  begin
    N := Min(Length(Buf), FOrig.Size - Pos0);
    ReadSrc(0, Pos0, N, Buf[0]);
    I := 0;
    while I < N do
    begin
      J := IndexByte(Buf[I], N - I, 10);
      if J < 0 then Break;
      Inc(I, J + 1);
      Dec(Need);
      if Need = 0 then Exit(Pos0 + I);
    end;
    Inc(Pos0, N);
  end;
  Result := FOrig.Size;
end;

{ offset inside piece P just after its N-th #10 }
function TLargeDoc.AfterNthLF(const P: TPiece; N: Int64): Int64;
var
  Buf: array of Byte;
  Pos0, Len: Int64;
  I, J: SizeInt;
begin
  if P.Src = 0 then
    Exit(OrigAfterLF(OrigLFBefore(P.Off) + N) - P.Off);
  SetLength(Buf, Min(P.Len, 256 * 1024));
  Pos0 := 0;
  while Pos0 < P.Len do
  begin
    Len := Min(Length(Buf), P.Len - Pos0);
    ReadSrc(P.Src, P.Off + Pos0, Len, Buf[0]);
    I := 0;
    while I < Len do
    begin
      J := IndexByte(Buf[I], Len - I, 10);
      if J < 0 then Break;
      Inc(I, J + 1);
      Dec(N);
      if N = 0 then Exit(Pos0 + I);
    end;
    Inc(Pos0, Len);
  end;
  Result := P.Len;
end;

function TLargeDoc.MakePiece(Src: Byte; Off, Len: Int64): TPiece;
begin
  Result.Src := Src;
  Result.Off := Off;
  Result.Len := Len;
  Result.LFs := CountLFsIn(Src, Off, Len);
end;

function TLargeDoc.Size: Int64;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to FPieceCount - 1 do Inc(Result, FPieces[I].Len);
end;

function TLargeDoc.LFCount: Int64;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to FPieceCount - 1 do Inc(Result, FPieces[I].LFs);
end;

function TLargeDoc.LastByte: Integer;
var
  B: Byte;
  P: TPiece;
begin
  if FPieceCount = 0 then Exit(-1);
  P := FPieces[FPieceCount - 1];
  ReadSrc(P.Src, P.Off + P.Len - 1, 1, B);
  Result := B;
end;

function TLargeDoc.LineCount: Int64;
begin
  Result := LFCount;
  if (Size > 0) and (LastByte <> 10) then Inc(Result);
end;

function TLargeDoc.LineStart(Line: Int64): Int64;
var
  I: Integer;
  Need, AccLF, AccOff: Int64;
begin
  if Line <= 1 then Exit(0);
  Need := Line - 1;
  AccLF := 0;
  AccOff := 0;
  for I := 0 to FPieceCount - 1 do
  begin
    if AccLF + FPieces[I].LFs >= Need then
      Exit(AccOff + AfterNthLF(FPieces[I], Need - AccLF));
    Inc(AccLF, FPieces[I].LFs);
    Inc(AccOff, FPieces[I].Len);
  end;
  Result := AccOff;
end;

function TLargeDoc.LineOfOffset(Off: Int64): Int64;
var
  I: Integer;
  AccOff: Int64;
  P: TPiece;
begin
  Result := 1;
  AccOff := 0;
  for I := 0 to FPieceCount - 1 do
  begin
    P := FPieces[I];
    if AccOff + P.Len <= Off then
      Inc(Result, P.LFs)
    else
    begin
      Inc(Result, CountLFsIn(P.Src, P.Off, Off - AccOff));
      Exit;
    end;
    Inc(AccOff, P.Len);
  end;
end;

function TLargeDoc.ReadRange(A, B: Int64): RawByteString;
var
  I: Integer;
  AccOff, S, E: Int64;
  P: TPiece;
  Dest: Int64;
begin
  Result := '';
  if B <= A then Exit;
  SetLength(Result, B - A);
  Dest := 1;
  AccOff := 0;
  for I := 0 to FPieceCount - 1 do
  begin
    P := FPieces[I];
    S := Max(A, AccOff);
    E := Min(B, AccOff + P.Len);
    if E > S then
    begin
      ReadSrc(P.Src, P.Off + (S - AccOff), E - S, Result[Dest]);
      Inc(Dest, E - S);
    end;
    Inc(AccOff, P.Len);
    if AccOff >= B then Break;
  end;
  if Dest - 1 < Length(Result) then SetLength(Result, Dest - 1);
end;

procedure TLargeDoc.Replace(A, B: Int64; const Text: RawByteString);
var
  NewList: array of TPiece;
  Cnt, I: Integer;
  AccOff, S, E: Int64;
  P, NewP: TPiece;
  Inserted: Boolean;

  procedure Emit(const X: TPiece);
  begin
    if X.Len <= 0 then Exit;
    if Cnt >= Length(NewList) then SetLength(NewList, Length(NewList) * 2 + 8);
    NewList[Cnt] := X;
    Inc(Cnt);
  end;

begin
  NewP.Len := 0;
  if Text <> '' then
  begin
    FAdd.Position := FAddSize;
    FAdd.WriteBuffer(Text[1], Length(Text));
    NewP.Src := 1;
    NewP.Off := FAddSize;
    NewP.Len := Length(Text);
    NewP.LFs := CountLFsBuf(@Text[1], Length(Text));
    Inc(FAddSize, Length(Text));
  end;
  Cnt := 0;
  SetLength(NewList, FPieceCount + 3);
  Inserted := False;
  AccOff := 0;
  for I := 0 to FPieceCount - 1 do
  begin
    P := FPieces[I];
    S := AccOff;
    E := AccOff + P.Len;
    if E <= A then
      Emit(P)                                   // entirely before
    else
    begin
      if S < A then
        Emit(MakePiece(P.Src, P.Off, A - S));   // left fragment
      if not Inserted then
      begin
        Emit(NewP);
        Inserted := True;
      end;
      if E > B then
      begin
        if S >= B then
          Emit(P)                               // entirely after
        else
          Emit(MakePiece(P.Src, P.Off + (B - S), E - B));  // right fragment
      end;
    end;
    AccOff := E;
  end;
  if not Inserted then Emit(NewP);
  FPieces := NewList;
  FPieceCount := Cnt;
end;

procedure TLargeDoc.SaveAs(const ATarget: string);
var
  Target, Temp: string;
  OutS: TFileStream;
  Buf: array of Byte;
  I: Integer;
  Off, Len, N, Written, Line, Total, NextReport: Int64;
  NewCheck: array of Int64;
  NewCount: Integer;
  J, K: SizeInt;
  {$IFDEF UNIX}
  St: Stat;
  HaveMode: Boolean;
  {$ENDIF}
begin
  Target := ExpandFileName(ATarget);
  Temp := Target + '.otb-tmp';
  Total := Size;
  SetLength(Buf, BlockSize);
  SetLength(NewCheck, Max(16, FCheckCount + 16));
  NewCheck[0] := 0;
  NewCount := 1;
  Line := 0;
  Written := 0;
  NextReport := 256 * 1024 * 1024;
  OutS := TFileStream.Create(Temp, fmCreate);
  try
    try
      if FBomLen > 0 then
      begin
        Buf[0] := $EF; Buf[1] := $BB; Buf[2] := $BF;
        OutS.WriteBuffer(Buf[0], 3);
        Written := 3;
      end;
      for I := 0 to FPieceCount - 1 do
      begin
        Off := FPieces[I].Off;
        Len := FPieces[I].Len;
        while Len > 0 do
        begin
          N := Min(Len, BlockSize);
          ReadSrc(FPieces[I].Src, Off, N, Buf[0]);
          OutS.WriteBuffer(Buf[0], N);
          // index the new file while writing it
          K := 0;
          while K < N do
          begin
            J := IndexByte(Buf[K], N - K, 10);
            if J < 0 then Break;
            Inc(K, J + 1);
            Inc(Line);
            if Line mod CheckpointLines = 0 then
            begin
              if NewCount >= Length(NewCheck) then
                SetLength(NewCheck, Length(NewCheck) * 2);
              NewCheck[NewCount] := Written + K;
              Inc(NewCount);
            end;
          end;
          Inc(Written, N);
          Inc(Off, N);
          Dec(Len, N);
          if Written >= NextReport then
          begin
            Progress(Format('Writing %s: %d of %d MB...',
              [ExtractFileName(Target), Written shr 20, Total shr 20]));
            Inc(NextReport, 256 * 1024 * 1024);
          end;
        end;
      end;
      FileFlush(OutS.Handle);
    finally
      OutS.Free;
    end;
  except
    DeleteFile(Temp);
    raise;
  end;

  {$IFDEF UNIX}
  HaveMode := FpStat(Target, St) = 0;
  {$ENDIF}
  // swap the new file in; our read handle must be closed first on Windows
  FreeAndNil(FOrig);
  try
    {$IFDEF WINDOWS}
    if FileExists(Target) and not DeleteFile(Target) then
      raise Exception.CreateFmt('Cannot replace %s', [Target]);
    {$ENDIF}
    if not RenameFile(Temp, Target) then
      raise Exception.CreateFmt('Cannot rename %s to %s', [Temp, Target]);
    {$IFDEF UNIX}
    if HaveMode then FpChmod(Target, St.st_mode and &7777);
    {$ENDIF}
  except
    // keep working from the old file
    FOrig := TFileStream.Create(FFileName, fmOpenRead or fmShareDenyNone);
    DeleteFile(Temp);
    raise;
  end;

  FFileName := Target;
  FOrig := TFileStream.Create(Target, fmOpenRead or fmShareDenyNone);
  FCheck := NewCheck;
  FCheckCount := NewCount;
  FPieceCount := 0;
  if Written > FBomLen then
  begin
    FPieces[0].Src := 0;
    FPieces[0].Off := FBomLen;
    FPieces[0].Len := Written - FBomLen;
    FPieces[0].LFs := Line;
    FPieceCount := 1;
  end;
  FAdd.Size := 0;
  FAddSize := 0;
end;

{ Reads whole lines from [A, B) and calls the matcher on each.
  Lines are split on #10; a trailing #13 is removed in CRLF files. }
function TLargeDoc.FindForward(A, B: Int64; M: TLineMatcher): Int64;
var
  Chunk: RawByteString;
  Pos0, ChunkEnd, LineOff, NextReport: Int64;
  I, J, Col: SizeInt;
  Line: string;
begin
  Result := -1;
  Pos0 := A;
  NextReport := A + 256 * 1024 * 1024;
  while Pos0 < B do
  begin
    ChunkEnd := Min(B, Pos0 + BlockSize);
    Chunk := ReadRange(Pos0, ChunkEnd);
    // only complete lines, unless this is the last chunk or one huge line
    if ChunkEnd < B then
    begin
      J := Length(Chunk);
      while (J > 0) and (Chunk[J] <> #10) do Dec(J);
      if J > 0 then SetLength(Chunk, J);
    end;
    I := 1;
    while I <= Length(Chunk) do
    begin
      J := IndexByte(Chunk[I], Length(Chunk) - I + 1, 10);
      if J < 0 then J := Length(Chunk) - I + 1;
      Line := Copy(Chunk, I, J);
      LineOff := Pos0 + I - 1;
      if (Line <> '') and (Line[Length(Line)] = #13) then SetLength(Line, Length(Line) - 1);
      Col := M.First(Line);
      if Col > 0 then Exit(LineOff + Col - 1);
      Inc(I, J + 1);
    end;
    Inc(Pos0, Length(Chunk));
    if Pos0 >= NextReport then
    begin
      Progress(Format('Searching... %d MB', [(Pos0 - A) shr 20]));
      Inc(NextReport, 256 * 1024 * 1024);
    end;
  end;
end;

function TLargeDoc.FindBackward(A, B: Int64; M: TLineMatcher): Int64;
var
  Chunk: RawByteString;
  S, E, Done: Int64;
  I, J, Col: SizeInt;
  Line: string;
begin
  Result := -1;
  E := B;
  Done := 0;
  while E > A do
  begin
    S := Max(A, E - BlockSize);
    if S > A then
    begin
      // start at a line boundary
      S := LineStart(LineOfOffset(S) + 1);
      if S >= E then S := Max(A, LineStart(LineOfOffset(E - 1)));
    end;
    Chunk := ReadRange(S, E);
    I := 1;
    while I <= Length(Chunk) do
    begin
      J := IndexByte(Chunk[I], Length(Chunk) - I + 1, 10);
      if J < 0 then J := Length(Chunk) - I + 1;
      Line := Copy(Chunk, I, J);
      if (Line <> '') and (Line[Length(Line)] = #13) then SetLength(Line, Length(Line) - 1);
      Col := M.Last(Line);
      if Col > 0 then Result := S + I - 1 + Col - 1;
      Inc(I, J + 1);
    end;
    if Result >= 0 then Exit;
    Inc(Done, E - S);
    if Done mod (256 * 1024 * 1024) < (E - S) then
      Progress(Format('Searching back... %d MB', [Done shr 20]));
    E := S;
  end;
end;

end.
