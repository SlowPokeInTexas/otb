unit syntax;

{ Syntax highlighting: a small table-driven lexer per language.

  A language (lang.define) gives keyword lists by category, its comments,
  its string delimiters and any extra regex rules; TSyntax splits a line
  into tokens from them. Lexing a line starts from the state the previous
  line ended in (inside a block comment or a string that runs on), so the
  state is kept per line by the highlighter (folding.pas).

  At each position, in this order: regex rules (in the order given), block
  comments, line comments, strings, numbers, words (looked up in the
  keyword lists), and any other character is an operator. }

{$mode objfpc}{$H+}
{$interfaces com}

interface

uses
  Classes, SysUtils, Graphics, RegExpr;

type
  TTokenKind = (tkText, tkComment, tkString, tkNumber, tkKeyword, tkType,
    tkBuiltin, tkConstant, tkPreprocessor, tkOperator, tkVariable);

const
  TokenKindNames: array[TTokenKind] of string = ('text', 'comment', 'string',
    'number', 'keyword', 'type', 'builtin', 'constant', 'preprocessor',
    'operator', 'variable');

type
  TToken = record
    Start, Len: Integer;     // 1-based byte position in the line
    Kind: TTokenKind;
    Closed: Boolean;         // a comment / string that ends with its delimiter
  end;
  TTokenArray = array of TToken;

  TDelimited = record
    Open, Close: string;
    Escape: Char;            // #0: none
    Multiline: Boolean;      // runs on to the next line when not closed
  end;

  TSyntaxRule = record
    Pattern: string;
    Kind: TTokenKind;
    Re: TRegExpr;
  end;

  TSyntax = class;

  { reference counted, so a buffer keeps its lexer when the registry is
    rebuilt (script reload) until it gets the new one }
  ISyntax = interface
    ['{9B0E5C0D-2B1C-4E43-A5B3-1F3B6C7A9D21}']
    function Obj: TSyntax;
  end;

  TSyntax = class(TInterfacedObject, ISyntax)
  private
    FWords: TStringList;      // sorted; Objects = kind
    FRuleNext, FRuleLen: array of Integer;
    procedure AddToken(var Toks: TTokenArray; var Count: Integer;
      AStart, ALen: Integer; AKind: TTokenKind; AClosed: Boolean = False);
    function ScanDelimited(const S: string; P: Integer; const D: TDelimited;
      out Closed: Boolean): Integer;
  public
    CaseSensitive: Boolean;
    LineComments: TStringList;
    BlockComments: array of TDelimited;
    Strings: array of TDelimited;
    Rules: array of TSyntaxRule;
    WordChars: set of Char;   // besides letters, digits and _
    constructor Create;
    destructor Destroy; override;
    function Obj: TSyntax;
    { a copy with its own state, for tokenizing in another thread }
    function Clone: TSyntax;
    procedure AddWord(const W: string; Kind: TTokenKind);
    { adds a rule; raises on a bad expression }
    procedure AddRule(const Pattern: string; Kind: TTokenKind);
    function WordKind(const W: string): TTokenKind;
    { tokens of line S covering all of it; StateIn / StateOut: 0 plain,
      1 + k inside block comment k, 1000 + k inside string k }
    procedure Tokenize(const S: string; StateIn: Integer; var Toks: TTokenArray;
      out Count: Integer; out StateOut: Integer);
  end;

  TSyntaxStyle = record
    Color: TColor;            // clNone: the normal text colour
    Bold, Italic: Boolean;
  end;

var
  { colours per token kind (options syn_<kind>) and the switch (option
    syntax); folding.ApplySyntaxStyles puts them on the highlighters }
  SyntaxStyles: array[TTokenKind] of TSyntaxStyle;
  SyntaxEnabled: Boolean = True;

function TokenKindFromName(const S: string; out K: TTokenKind): Boolean;
{ "#RRGGBB bold italic" -> style (colour names and "none" work too) }
function ParseSyntaxStyle(const S: string; out St: TSyntaxStyle): Boolean;
function SyntaxStyleStr(const St: TSyntaxStyle): string;

implementation

const
  StateBlock = 1;
  StateString = 1000;

function TokenKindFromName(const S: string; out K: TTokenKind): Boolean;
var
  I: TTokenKind;
begin
  for I := Low(TTokenKind) to High(TTokenKind) do
    if SameText(TokenKindNames[I], S) then
    begin
      K := I;
      Exit(True);
    end;
  Result := False;
end;

function ParseSyntaxStyle(const S: string; out St: TSyntaxStyle): Boolean;
var
  Parts: TStringArray;
  P: string;
  C: TColor;
begin
  St.Color := clNone;
  St.Bold := False;
  St.Italic := False;
  Result := True;
  Parts := LowerCase(Trim(S)).Split([' ', #9], TStringSplitOptions.ExcludeEmpty);
  for P in Parts do
    if P = 'bold' then St.Bold := True
    else if P = 'italic' then St.Italic := True
    else if (P = 'none') or (P = 'default') then St.Color := clNone
    else if (Length(P) = 7) and (P[1] = '#') then
    begin
      C := StrToIntDef('$' + Copy(P, 2, 6), -1);
      if C < 0 then Exit(False);
      // #RRGGBB -> TColor (BGR)
      St.Color := RGBToColor((C shr 16) and $FF, (C shr 8) and $FF, C and $FF);
    end
    else if IdentToColor('cl' + P, LongInt(C)) or IdentToColor(P, LongInt(C)) then
      St.Color := C
    else
      Exit(False);
end;

function SyntaxStyleStr(const St: TSyntaxStyle): string;
begin
  if St.Color = clNone then
    Result := 'none'
  else
    Result := Format('#%.2x%.2x%.2x', [Red(St.Color), Green(St.Color), Blue(St.Color)]);
  if St.Bold then Result := Result + ' bold';
  if St.Italic then Result := Result + ' italic';
end;

{ TSyntax }

constructor TSyntax.Create;
begin
  inherited Create;
  CaseSensitive := True;
  FWords := TStringList.Create;
  FWords.Sorted := True;
  FWords.Duplicates := dupIgnore;
  FWords.CaseSensitive := True;
  LineComments := TStringList.Create;
end;

destructor TSyntax.Destroy;
var
  I: Integer;
begin
  for I := 0 to High(Rules) do Rules[I].Re.Free;
  FWords.Free;
  LineComments.Free;
  inherited Destroy;
end;

function TSyntax.Obj: TSyntax;
begin
  Result := Self;
end;

function TSyntax.Clone: TSyntax;
var
  I: Integer;
begin
  Result := TSyntax.Create;
  try
    Result.CaseSensitive := CaseSensitive;
    Result.FWords.CaseSensitive := FWords.CaseSensitive;
    for I := 0 to FWords.Count - 1 do
      Result.FWords.AddObject(FWords[I], FWords.Objects[I]);
    Result.LineComments.Assign(LineComments);
    Result.BlockComments := Copy(BlockComments);
    Result.Strings := Copy(Strings);
    Result.WordChars := WordChars;
    for I := 0 to High(Rules) do
      Result.AddRule(Rules[I].Pattern, Rules[I].Kind);
  except
    Result.Free;
    raise;
  end;
end;

procedure TSyntax.AddWord(const W: string; Kind: TTokenKind);
var
  K: string;
  I: Integer;
begin
  if W = '' then Exit;
  if CaseSensitive then K := W else K := LowerCase(W);
  if FWords.Find(K, I) then
    FWords.Objects[I] := TObject(PtrInt(Ord(Kind)))   // a later list wins
  else
    FWords.AddObject(K, TObject(PtrInt(Ord(Kind))));
end;

procedure TSyntax.AddRule(const Pattern: string; Kind: TTokenKind);
var
  N: Integer;
  R: TRegExpr;
begin
  R := TRegExpr.Create(Pattern);
  try
    R.Compile;
  except
    on E: Exception do
    begin
      R.Free;
      raise Exception.CreateFmt('bad rule "%s": %s', [Pattern, E.Message]);
    end;
  end;
  N := Length(Rules);
  SetLength(Rules, N + 1);
  Rules[N].Pattern := Pattern;
  Rules[N].Kind := Kind;
  Rules[N].Re := R;
end;

function TSyntax.WordKind(const W: string): TTokenKind;
var
  I: Integer;
  K: string;
begin
  if CaseSensitive then K := W else K := LowerCase(W);
  if FWords.Find(K, I) then
    Result := TTokenKind(PtrInt(FWords.Objects[I]))
  else
    Result := tkText;
end;

procedure TSyntax.AddToken(var Toks: TTokenArray; var Count: Integer;
  AStart, ALen: Integer; AKind: TTokenKind; AClosed: Boolean);
begin
  if ALen <= 0 then Exit;
  // runs of plain text / operators make one token
  if (Count > 0) and (AKind in [tkText, tkOperator]) and (Toks[Count - 1].Kind = AKind) and
     (Toks[Count - 1].Start + Toks[Count - 1].Len = AStart) then
  begin
    Inc(Toks[Count - 1].Len, ALen);
    Exit;
  end;
  if Count >= Length(Toks) then SetLength(Toks, Count * 2 + 16);
  Toks[Count].Start := AStart;
  Toks[Count].Len := ALen;
  Toks[Count].Kind := AKind;
  Toks[Count].Closed := AClosed;
  Inc(Count);
end;

function StartsAt(const S: string; P: Integer; const Sub: string): Boolean; inline;
begin
  Result := (Sub <> '') and (P + Length(Sub) - 1 <= Length(S)) and
    (CompareByte(S[P], Sub[1], Length(Sub)) = 0);
end;

{ from P (just after the opener), the position after the closer; Closed is
  False when the line ends first (the result is then Length(S) + 1) }
function TSyntax.ScanDelimited(const S: string; P: Integer; const D: TDelimited;
  out Closed: Boolean): Integer;
var
  N: Integer;
begin
  N := Length(S);
  while P <= N do
  begin
    if (D.Escape <> #0) and (S[P] = D.Escape) then
      Inc(P, 2)
    else if StartsAt(S, P, D.Close) then
    begin
      Closed := True;
      Exit(P + Length(D.Close));
    end
    else
      Inc(P);
  end;
  Closed := False;
  Result := N + 1;
end;

procedure TSyntax.Tokenize(const S: string; StateIn: Integer; var Toks: TTokenArray;
  out Count: Integer; out StateOut: Integer);
var
  P, N, Q, I, K: Integer;
  C: Char;
  Done, Closed: Boolean;
  W: string;
begin
  Count := 0;
  StateOut := 0;
  N := Length(S);
  P := 1;
  // carried over from the line before
  if (StateIn >= StateBlock) and (StateIn - StateBlock <= High(BlockComments)) and
     (StateIn < StateString) then
  begin
    K := StateIn - StateBlock;
    Q := ScanDelimited(S, 1, BlockComments[K], Closed);
    AddToken(Toks, Count, 1, Q - 1, tkComment, Closed);
    if not Closed then
    begin
      StateOut := StateIn;
      Exit;
    end;
    P := Q;
  end
  else if (StateIn >= StateString) and (StateIn - StateString <= High(Strings)) then
  begin
    K := StateIn - StateString;
    Q := ScanDelimited(S, 1, Strings[K], Closed);
    AddToken(Toks, Count, 1, Q - 1, tkString, Closed);
    if not Closed then
    begin
      StateOut := StateIn;
      Exit;
    end;
    P := Q;
  end;

  SetLength(FRuleNext, Length(Rules));
  SetLength(FRuleLen, Length(Rules));
  for I := 0 to High(Rules) do
  begin
    FRuleNext[I] := 0;   // not searched yet
    Rules[I].Re.InputString := S;   // ExecPos searches the input string
  end;

  while P <= N do
  begin
    C := S[P];
    if C in [' ', #9] then
    begin
      Q := P;
      while (Q <= N) and (S[Q] in [' ', #9]) do Inc(Q);
      AddToken(Toks, Count, P, Q - P, tkText);
      P := Q;
      Continue;
    end;

    // rules: each one's next match is searched once and kept until passed
    Done := False;
    for I := 0 to High(Rules) do
    begin
      if (FRuleNext[I] <> MaxInt) and (FRuleNext[I] < P) then
      begin
        FRuleNext[I] := MaxInt;
        try
          if Rules[I].Re.ExecPos(P) then
          begin
            FRuleNext[I] := Rules[I].Re.MatchPos[0];
            FRuleLen[I] := Rules[I].Re.MatchLen[0];
          end;
        except
        end;
      end;
      if (FRuleNext[I] = P) and (FRuleLen[I] > 0) then
      begin
        AddToken(Toks, Count, P, FRuleLen[I], Rules[I].Kind, True);
        Inc(P, FRuleLen[I]);
        Done := True;
        Break;
      end;
    end;
    if Done then Continue;

    for K := 0 to High(BlockComments) do
      if StartsAt(S, P, BlockComments[K].Open) then
      begin
        Q := ScanDelimited(S, P + Length(BlockComments[K].Open), BlockComments[K], Closed);
        AddToken(Toks, Count, P, Q - P, tkComment, Closed);
        if not Closed then StateOut := StateBlock + K;
        P := Q;
        Done := True;
        Break;
      end;
    if Done then Continue;

    for K := 0 to LineComments.Count - 1 do
      if StartsAt(S, P, LineComments[K]) then
      begin
        AddToken(Toks, Count, P, N - P + 1, tkComment);
        P := N + 1;
        Done := True;
        Break;
      end;
    if Done then Continue;

    for K := 0 to High(Strings) do
      if StartsAt(S, P, Strings[K].Open) then
      begin
        Q := ScanDelimited(S, P + Length(Strings[K].Open), Strings[K], Closed);
        AddToken(Toks, Count, P, Q - P, tkString, Closed);
        if not Closed and Strings[K].Multiline then StateOut := StateString + K;
        P := Q;
        Done := True;
        Break;
      end;
    if Done then Continue;

    // numbers: 12  3.5  1e-9  0x1F  10UL
    if (C in ['0'..'9']) or ((C = '.') and (P < N) and (S[P + 1] in ['0'..'9'])) then
    begin
      Q := P;
      if (C = '0') and (Q < N) and (S[Q + 1] in ['x', 'X', 'b', 'B', 'o', 'O']) then
      begin
        Inc(Q, 2);
        while (Q <= N) and (S[Q] in ['0'..'9', 'a'..'f', 'A'..'F', '_']) do Inc(Q);
      end
      else
      begin
        while (Q <= N) and (S[Q] in ['0'..'9', '_']) do Inc(Q);
        if (Q < N) and (S[Q] = '.') and (S[Q + 1] in ['0'..'9']) then
        begin
          Inc(Q);
          while (Q <= N) and (S[Q] in ['0'..'9', '_']) do Inc(Q);
        end
        else if (Q <= N) and (S[Q] = '.') and (C = '.') then
          Inc(Q);
        if (Q < N) and (S[Q] in ['e', 'E']) and
           ((S[Q + 1] in ['0'..'9']) or ((Q + 1 < N) and (S[Q + 1] in ['+', '-']) and (S[Q + 2] in ['0'..'9']))) then
        begin
          Inc(Q, 2);
          while (Q <= N) and (S[Q] in ['0'..'9']) do Inc(Q);
        end;
      end;
      // suffixes: 10UL, 1.5f, 3i64
      while (Q <= N) and (S[Q] in ['a'..'z', 'A'..'Z', '0'..'9', '_']) do Inc(Q);
      AddToken(Toks, Count, P, Q - P, tkNumber);
      P := Q;
      Continue;
    end;

    // words (UTF-8 letters count as word characters)
    if (C in ['a'..'z', 'A'..'Z', '_']) or (C >= #128) or (C in WordChars) then
    begin
      Q := P;
      while (Q <= N) and ((S[Q] in ['a'..'z', 'A'..'Z', '0'..'9', '_']) or (S[Q] >= #128) or
        (S[Q] in WordChars)) do Inc(Q);
      W := Copy(S, P, Q - P);
      AddToken(Toks, Count, P, Q - P, WordKind(W));
      P := Q;
      Continue;
    end;

    AddToken(Toks, Count, P, 1, tkOperator);
    Inc(P);
  end;
end;

procedure SetStyle(K: TTokenKind; R, G, B: Byte; ABold: Boolean = False);
begin
  SyntaxStyles[K].Color := RGBToColor(R, G, B);
  SyntaxStyles[K].Bold := ABold;
  SyntaxStyles[K].Italic := False;
end;

initialization
  // made for the Brief blue (light grey text on dark blue)
  SyntaxStyles[tkText].Color := clNone;
  SyntaxStyles[tkOperator].Color := clNone;
  SetStyle(tkComment, $9A, $C8, $9A);
  SetStyle(tkString, $FF, $FF, $66);
  SetStyle(tkNumber, $FF, $90, $FF);
  SetStyle(tkKeyword, $FF, $FF, $FF, True);
  SetStyle(tkType, $66, $FF, $FF);
  SetStyle(tkBuiltin, $80, $FF, $80);
  SetStyle(tkConstant, $FF, $B0, $60);
  SetStyle(tkPreprocessor, $FF, $80, $80);
  SetStyle(tkVariable, $C0, $C0, $FF);
end.
