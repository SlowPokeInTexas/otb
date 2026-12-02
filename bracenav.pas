unit bracenav;

{ Block navigation and word completion.

  match_open_brace / match_close_brace go to the opening / closing brace of
  the block the cursor is in. On a brace already: from a closing brace to
  its opening one (and the other way); pressed again, they go out a block
  at a time. In Pascal the "braces" are begin / case / try / asm / record /
  class / object / interface ... end, and repeat ... until. Braces and words
  inside comments and strings do not count: the language's own lexer (the
  one that colours the text) says where those are.

  complete_word completes the word before the cursor with a word of the
  file that starts with it: the nearest one before the cursor, else the
  nearest after it. Pressed again straight away, it puts the next one in its
  place (all those before the cursor, nearest first, then those after it),
  and after the last the word as it was typed. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils;

type
  TBlockPair = record
    OpenRow, OpenX, OpenLen: Integer;     // rows 1-based (editor lines), X = byte column
    CloseRow, CloseX, CloseLen: Integer;
  end;
  TBlockPairs = array of TBlockPair;

{ the current buffer's blocks, in the order they open (cached until the
  text changes) }
function CurrentBlocks: TBlockPairs;

implementation

uses
  StrUtils, SynEdit, SynEditTypes, LazUTF8, commands, edcore, cmdbrief, main,
  buffers, languages, syntax;

type
  TTokKind = (ttWord, ttPunct);
  TCodeTok = record
    Row, X, Len: Integer;
    Kind: TTokKind;
    Text: string;     // a word in lower case, or the character
  end;
  TCodeToks = array of TCodeTok;

var
  CacheBuf: TBuffer = nil;
  CacheStamp: Int64 = -1;
  CacheLang: string = '';
  Cache: TBlockPairs = nil;

function IsIdentChar(C: Char): Boolean; inline;
begin
  Result := C in ['A'..'Z', 'a'..'z', '0'..'9', '_', #128..#255];
end;

{ the code tokens of the buffer: Pascal: words and = ; ( ); others: braces }
function CodeTokens(B: TBuffer; Pascal: Boolean): TCodeToks;
var
  Syn: ISyntax;
  Toks: TTokenArray;
  Count, State, StateOut, Row, I, P, E, N: Integer;
  S: string;
  Res: TCodeToks;

  procedure Emit(AX, ALen: Integer; AKind: TTokKind; const AText: string);
  begin
    if N >= Length(Res) then SetLength(Res, Length(Res) * 2 + 256);
    Res[N].Row := Row;
    Res[N].X := AX;
    Res[N].Len := ALen;
    Res[N].Kind := AKind;
    Res[N].Text := AText;
    Inc(N);
  end;

  { the code between bytes P1 and P2 of S }
  procedure ScanCode(P1, P2: Integer);
  var
    Q, St: Integer;
  begin
    Q := P1;
    while Q <= P2 do
    begin
      if Pascal and IsIdentChar(S[Q]) then
      begin
        St := Q;
        while (Q <= P2) and IsIdentChar(S[Q]) do Inc(Q);
        Emit(St, Q - St, ttWord, LowerCase(Copy(S, St, Q - St)));
        Continue;
      end;
      if Pascal then
      begin
        if S[Q] in ['=', ';', '(', ')'] then Emit(Q, 1, ttPunct, S[Q]);
      end
      else if S[Q] in ['{', '}'] then Emit(Q, 1, ttPunct, S[Q]);
      Inc(Q);
    end;
  end;

begin
  Res := nil;
  N := 0;
  Syn := nil;
  if B.Language <> nil then Syn := B.Language.Syntax;
  State := 0;
  Toks := nil;
  for Row := 1 to B.Master.Lines.Count do
  begin
    S := B.Master.Lines[Row - 1];
    if Syn = nil then
    begin
      if S <> '' then ScanCode(1, Length(S));
      Continue;
    end;
    Syn.Obj.Tokenize(S, State, Toks, Count, StateOut);
    State := StateOut;
    for I := 0 to Count - 1 do
      if not (Toks[I].Kind in [tkComment, tkString]) then
      begin
        P := Toks[I].Start;
        E := P + Toks[I].Len - 1;
        ScanCode(P, E);
      end;
  end;
  SetLength(Res, N);
  Result := Res;
end;

{ ---- the pairs ---- }

function PairOf(const O, C: TCodeTok): TBlockPair;
begin
  Result.OpenRow := O.Row;
  Result.OpenX := O.X;
  Result.OpenLen := O.Len;
  Result.CloseRow := C.Row;
  Result.CloseX := C.X;
  Result.CloseLen := C.Len;
end;

procedure AddPair(var Pairs: TBlockPairs; var N: Integer; const P: TBlockPair);
begin
  if N >= Length(Pairs) then SetLength(Pairs, Length(Pairs) * 2 + 64);
  Pairs[N] := P;
  Inc(N);
end;

function BracePairs(const T: TCodeToks): TBlockPairs;
var
  Stack: array of Integer;
  SP, I, N: Integer;
begin
  Result := nil;
  N := 0;
  SetLength(Stack, 64);
  SP := 0;
  for I := 0 to High(T) do
    if T[I].Text = '{' then
    begin
      if SP >= Length(Stack) then SetLength(Stack, SP * 2);
      Stack[SP] := I;
      Inc(SP);
    end
    else if (T[I].Text = '}') and (SP > 0) then
    begin
      Dec(SP);
      AddPair(Result, N, PairOf(T[Stack[SP]], T[I]));
    end;
  SetLength(Result, N);
end;

function PascalPairs(const T: TCodeToks): TBlockPairs;
var
  Stack: array of Integer;
  SP, I, J, N, Depth: Integer;
  W, Prev, Next: string;
  Opens: Boolean;

  function TextAt(K: Integer): string;
  begin
    if (K >= 0) and (K <= High(T)) then Result := T[K].Text else Result := '';
  end;

  function Top: string;
  begin
    if SP > 0 then Result := T[Stack[SP - 1]].Text else Result := '';
  end;

begin
  Result := nil;
  N := 0;
  SetLength(Stack, 64);
  SP := 0;
  for I := 0 to High(T) do
  begin
    if T[I].Kind <> ttWord then Continue;
    W := T[I].Text;
    Opens := False;
    if (W = 'begin') or (W = 'try') or (W = 'asm') or (W = 'repeat') or (W = 'record') then
      Opens := True
    else if W = 'case' then
      Opens := Top <> 'record'          // a variant part ends with its record
    else if (W = 'class') or (W = 'object') or (W = 'interface') then
    begin
      // a type: "= class", "= packed object"; not "class function",
      // "of object", the unit's interface, nor "= class;" / "= class of X" /
      // "= class(TBase);" (no body)
      Prev := TextAt(I - 1);
      Opens := (Prev = '=') or ((Prev = 'packed') and (TextAt(I - 2) = '='));
      if Opens then
      begin
        Next := TextAt(I + 1);
        if (Next = ';') or (Next = 'of') then Opens := False
        else if Next = '(' then
        begin
          J := I + 1;
          Depth := 0;
          repeat
            if TextAt(J) = '(' then Inc(Depth)
            else if TextAt(J) = ')' then Dec(Depth);
            Inc(J);
          until (Depth = 0) or (J > High(T));
          if TextAt(J) = ';' then Opens := False;
        end;
      end;
    end
    else if W = 'end' then
    begin
      if (SP > 0) and (Top <> 'repeat') then
      begin
        Dec(SP);
        AddPair(Result, N, PairOf(T[Stack[SP]], T[I]));
      end;
      Continue;
    end
    else if W = 'until' then
    begin
      if Top = 'repeat' then
      begin
        Dec(SP);
        AddPair(Result, N, PairOf(T[Stack[SP]], T[I]));
      end;
      Continue;
    end;
    if Opens then
    begin
      if SP >= Length(Stack) then SetLength(Stack, SP * 2);
      Stack[SP] := I;
      Inc(SP);
    end;
  end;
  SetLength(Result, N);
end;

function CurrentBlocks: TBlockPairs;
var
  B: TBuffer;
  Pascal: Boolean;
  Lang: string;
begin
  B := CurBuffer;
  Lang := B.LanguageId;
  if (B = CacheBuf) and (B.Master.ChangeStamp = CacheStamp) and (Lang = CacheLang) then
    Exit(Cache);
  Pascal := Lang = 'pascal';
  if Pascal then Cache := PascalPairs(CodeTokens(B, True))
  else Cache := BracePairs(CodeTokens(B, False));
  CacheBuf := B;
  CacheStamp := B.Master.ChangeStamp;
  CacheLang := Lang;
  Result := Cache;
end;

{ ---- going there ---- }

{ (row, x) before (row2, x2) }
function Before(R1, X1, R2, X2: Integer): Boolean; inline;
begin
  Result := (R1 < R2) or ((R1 = R2) and (X1 < X2));
end;

procedure JumpTo(Row, X: Integer);
var
  S: string;
begin
  S := Ed.Lines[Row - 1];
  MoveTo(Frm.Buffer.WinBase + Row, 1);
  MoveTo(Frm.Buffer.WinBase + Row, UTF8Length(ExpandTabs(Copy(S, 1, X - 1), TabWidth)) + 1);
  Msg('');
end;

{ the cursor on token (Row, X, Len): on it, or for a word just after it }
function OnTok(R, X, Row, TX, TLen: Integer): Boolean;
begin
  Result := (R = Row) and (X >= TX) and ((X < TX + TLen) or ((TLen > 1) and (X = TX + TLen)));
end;

{ the innermost pair around (R, X): opened before it, closed at or after it }
function Around(const P: TBlockPairs; R, X: Integer; ExcludeOpenAt: Boolean): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(P) do
    if (Before(P[I].OpenRow, P[I].OpenX, R, X) or
        (not ExcludeOpenAt and (P[I].OpenRow = R) and (P[I].OpenX = X))) and
       not Before(P[I].CloseRow, P[I].CloseX + P[I].CloseLen, R, X + 1) then
      // the innermost opens last
      if (Result < 0) or Before(P[Result].OpenRow, P[Result].OpenX, P[I].OpenRow, P[I].OpenX) then
        Result := I;
end;

function NoBlockMessage: string;
begin
  if CurBuffer.LanguageId = 'pascal' then Result := 'Not inside a begin ... end block.'
  else Result := 'Not inside a { } block.';
end;

procedure CmdMatchOpenBrace;
var
  P: TBlockPairs;
  R, X, I, K: Integer;
begin
  P := CurrentBlocks;
  R := Ed.LogicalCaretXY.Y;
  X := Ed.LogicalCaretXY.X;
  // on a closing one: its opening one
  for I := 0 to High(P) do
    if OnTok(R, X, P[I].CloseRow, P[I].CloseX, P[I].CloseLen) then
    begin
      JumpTo(P[I].OpenRow, P[I].OpenX);
      Exit;
    end;
  // on an opening one: the one around it; else the block's
  for I := 0 to High(P) do
    if OnTok(R, X, P[I].OpenRow, P[I].OpenX, P[I].OpenLen) then
    begin
      K := Around(P, P[I].OpenRow, P[I].OpenX, True);
      if K < 0 then Fail('No block around this one.');
      JumpTo(P[K].OpenRow, P[K].OpenX);
      Exit;
    end;
  K := Around(P, R, X, False);
  if K < 0 then Fail(NoBlockMessage);
  JumpTo(P[K].OpenRow, P[K].OpenX);
end;

procedure CmdMatchCloseBrace;
var
  P: TBlockPairs;
  R, X, I, K: Integer;
begin
  P := CurrentBlocks;
  R := Ed.LogicalCaretXY.Y;
  X := Ed.LogicalCaretXY.X;
  // on an opening one: its closing one
  for I := 0 to High(P) do
    if OnTok(R, X, P[I].OpenRow, P[I].OpenX, P[I].OpenLen) then
    begin
      JumpTo(P[I].CloseRow, P[I].CloseX);
      Exit;
    end;
  // on a closing one: the end of the block around it; else the block's
  for I := 0 to High(P) do
    if OnTok(R, X, P[I].CloseRow, P[I].CloseX, P[I].CloseLen) then
    begin
      K := Around(P, P[I].OpenRow, P[I].OpenX, True);
      if K < 0 then Fail('No block around this one.');
      JumpTo(P[K].CloseRow, P[K].CloseX);
      Exit;
    end;
  K := Around(P, R, X, False);
  if K < 0 then Fail(NoBlockMessage);
  JumpTo(P[K].CloseRow, P[K].CloseX);
end;

{ ---- word completion ---- }

var
  CompBuf: TBuffer = nil;
  CompRow: Integer = 0;
  CompX: Integer = 0;          // where the word starts (byte column)
  CompPrefix: string = '';
  CompShown: string = '';      // the word there now
  CompList: TStringList = nil;
  CompIndex: Integer = -1;     // -1: the prefix itself

{ the words starting with Prefix: before the cursor nearest first, then
  after it nearest first; each once }
procedure CollectWords(const Prefix: string; Row, StartX, EndX: Integer; List: TStringList;
  IgnoreCase: Boolean);
var
  Lines: TStrings;
  Words: TStringList;
  R, I, St: Integer;
  S, LP: string;

  procedure WordsOf(const Line: string; FromX, ToX: Integer);
  var
    Q: Integer;
  begin
    Words.Clear;
    Q := FromX;
    while Q <= ToX do
      if IsIdentChar(Line[Q]) then
      begin
        St := Q;
        while (Q <= ToX) and IsIdentChar(Line[Q]) do Inc(Q);
        Words.Add(Copy(Line, St, Q - St));
      end
      else
        Inc(Q);
  end;

  procedure Take(const AWord: string);
  begin
    if (Length(AWord) <= Length(Prefix)) then Exit;
    if IgnoreCase then
    begin
      if LowerCase(Copy(AWord, 1, Length(LP))) <> LP then Exit;
    end
    else if Copy(AWord, 1, Length(Prefix)) <> Prefix then Exit;
    if List.IndexOf(AWord) < 0 then List.Add(AWord);
  end;

begin
  Lines := Ed.Lines;
  LP := LowerCase(Prefix);
  Words := TStringList.Create;
  try
    // backwards: this line before the word, then the lines above
    for R := Row downto 1 do
    begin
      S := Lines[R - 1];
      if R = Row then WordsOf(S, 1, StartX - 1) else WordsOf(S, 1, Length(S));
      for I := Words.Count - 1 downto 0 do Take(Words[I]);
    end;
    // then forwards: this line after the word, then the lines below
    for R := Row to Lines.Count do
    begin
      S := Lines[R - 1];
      if R = Row then WordsOf(S, EndX, Length(S)) else WordsOf(S, 1, Length(S));
      for I := 0 to Words.Count - 1 do Take(Words[I]);
    end;
  finally
    Words.Free;
  end;
end;

procedure ShowCompletion(const W: string);
var
  A, B: TPoint;
begin
  A := Point(CompX, CompRow);
  B := Point(CompX + Length(CompShown), CompRow);
  Ed.SetTextBetweenPoints(A, B, W, [], scamEnd);
  CompShown := W;
end;

procedure CmdCompleteWord;
var
  R, X, St, En: Integer;
  S: string;
  Again: Boolean;
begin
  R := Ed.LogicalCaretXY.Y;
  X := Ed.LogicalCaretXY.X;
  Again := (MainForm.Consecutive > 1) and (CompBuf = CurBuffer) and (CompRow = R) and
    (X = CompX + Length(CompShown)) and (CompList <> nil) and (CompList.Count > 0) and
    (Copy(Ed.Lines[R - 1], CompX, Length(CompShown)) = CompShown);
  if not Again then
  begin
    S := Ed.Lines[R - 1];
    if X > Length(S) + 1 then Fail('No word before the cursor to complete.');
    St := X;
    while (St > 1) and IsIdentChar(S[St - 1]) do Dec(St);
    if St = X then Fail('No word before the cursor to complete.');
    En := X;
    CompBuf := CurBuffer;
    CompRow := R;
    CompX := St;
    CompPrefix := Copy(S, St, X - St);
    CompShown := CompPrefix;
    CompIndex := -1;
    if CompList = nil then CompList := TStringList.Create;
    CompList.Clear;
    CompList.CaseSensitive := True;
    CollectWords(CompPrefix, R, St, En, CompList, False);
    // nothing with that case: any case
    if CompList.Count = 0 then CollectWords(CompPrefix, R, St, En, CompList, True);
    if CompList.Count = 0 then
      FailFmt('No word in the file starts with "%s".', [CompPrefix]);
  end;
  Inc(CompIndex);
  if CompIndex >= CompList.Count then
  begin
    // round again: the word as it was typed
    CompIndex := -1;
    ShowCompletion(CompPrefix);
    Msg(Format('"%s": no more words (again starts over).', [CompPrefix]));
    Exit;
  end;
  ShowCompletion(CompList[CompIndex]);
  if CompList.Count = 1 then Msg('The only word that fits.')
  else Msg(Format('Word %d of %d (again for the next).', [CompIndex + 1, CompList.Count]));
end;

initialization
  RegisterCommand('match_open_brace', @CmdMatchOpenBrace,
    'Go to the opening brace of the block the cursor is in (Pascal: its begin, case, try, ' +
    'record, class... or repeat). On a closing one: its opening one. Again: the block around it.');
  RegisterCommand('match_close_brace', @CmdMatchCloseBrace,
    'Go to the closing brace of the block the cursor is in (Pascal: its end or until). ' +
    'On an opening one: its closing one. Again: the end of the block around it.');
  RegisterCommand('complete_word', @CmdCompleteWord,
    'Complete the word before the cursor with a word of the file: the nearest before the ' +
    'cursor, else after it. Again: the next one.');

finalization
  CompList.Free;
end.
