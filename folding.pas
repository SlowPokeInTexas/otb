unit folding;

{ Code folding and syntax colouring. SynEdit folds what a fold highlighter
  reports, so every (normal sized) buffer gets a TFoldHighlighter. When the
  buffer's language has a lexer (syntax.pas) it colours the tokens, and
  the lexer state at each line end is kept in the line's range (inside a
  block comment, inside a string). Folds come from two sources:

  - regex pairs: a line matching a pair's begin expression opens a fold, a
    later line matching its end expression closes it (nesting like any
    block). The pairs come from the fold pattern file, by file name, or are
    set for one buffer by a script.
  - manual regions: line ranges the user marked (fold_block). They move
    with the text when lines are inserted or deleted above or inside them.

  Folding (which folds are collapsed) belongs to each window; the regions
  belong to the buffer, so every window on a buffer offers the same folds.

  Fold rules: the buffer's own list of folds (kept per file in the context
  database). A rule is either a regex pair (begin / end expressions, every
  block in the file that they enclose) or a line range (a block marked by
  hand, the manual regions above), with a state: expanded, collapsed (first
  line shown) or hidden (no line shown). ApplyRuleStates folds a window the
  way its rules say. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, Math, Types, RegExpr, Masks, Forms, LazFileUtils, SynEditHighlighter,
  SynEditHighlighterFoldBase, SynEditTextBase, LazSynEditText, Graphics, SynEdit,
  SynEditFoldedView, syntax;

const
  { fold block types: a pair's index in AllPairs + 1, or FoldManualBase +
    a line rule's id }
  FoldManualBase = $100000;

type
  { the lexer state window line Index (0-based) starts in, when it does not
    follow from the line before (a large file's window: its first line, the
    line after a collapsed fold) }
  TLineStartState = function(Index: Integer; out State: Integer): Boolean of object;
  TFoldLineMap = function(Line: Int64): Int64 of object;

  TFoldPair = record
    BeginRe, EndRe: string;
    { a language's pair: matches inside comments and strings do not count }
    CodeOnly: Boolean;
  end;
  TFoldPairs = array of TFoldPair;

  TManualFold = record
    Id: Integer;
    First, Last: Integer;   // 0-based line indexes; First stays visible
  end;

  TFoldRuleKind = (frRegex, frLines);
  TFoldState = (fsExpanded, fsCollapsed, fsHidden);

  { one fold rule of a buffer }
  TFoldRule = record
    Kind: TFoldRuleKind;
    Name: string;            // a label ('' none)
    BeginRe, EndRe: string;  // frRegex
    First, Last: Integer;    // frLines: 0-based, they move with the text
    State: TFoldState;
    Id: Integer;             // frLines: given by the highlighter
  end;
  TFoldRules = array of TFoldRule;

  { a block a regex pair encloses (0-based lines) }
  TFoldBlock = record
    First, Last: Integer;
  end;
  TFoldBlocks = array of TFoldBlock;

  { TFoldHighlighter }

  TFoldHighlighter = class(TSynCustomFoldHighlighter)
  private
    FText: string;
    FEol: Boolean;
    FAttr: TSynHighlighterAttributes;
    FPairs: TFoldPairs;
    FBegins, FEnds: array of TRegExpr;
    FAll: TFoldPairs;              // FPairs, then the regex rules' pairs
    FRulePair: array of Integer;   // FAll[Length(FPairs) + I] is FRules[FRulePair[I]]
    FRules: TFoldRules;
    FNextId: Integer;
    FStatesPending: Boolean;
    FLines: TSynEditStrings;
    FView: TSynEditStringsLinked;
    FRescanQueued: Boolean;
    FCustom: Boolean;
    FFileName: string;
    FLangPairs: TFoldPairs;
    FSyntax: ISyntax;
    FAttrs: array[TTokenKind] of TSynHighlighterAttributes;
    FToks: TTokenArray;
    FTokCount: Integer;
    FTokIdx: Integer;
    { while ApplyFolds opens or closes a block: where the match that did it
      lies (0-based, FFoldX2 exclusive; FFoldX2 = 0 when none) }
    FFoldX1, FFoldX2: Integer;
    FOnChange: TNotifyEvent;
    FColourOnly: Boolean;
    FOnLineStart: TLineStartState;
    function InCodeOnlyGap(APos, ALen: Integer): Boolean;
    procedure ApplyFolds;
    procedure CloseType(T: Pointer);
    procedure LineCountChanged(Sender: TSynEditStrings; AIndex, ACount: Integer);
    procedure AsyncRescan(Data: PtrInt);
    procedure FreeRegexes;
    function GetManual(Index: Integer): TManualFold;
    function GetRule(Index: Integer): TFoldRule;
    procedure Compile(const Base: TFoldPairs; const R: TFoldRules);
    function LinesRuleIndex(Index: Integer): Integer;
  protected
    procedure DoInitNode(var Node: TSynFoldNodeInfo; FinishingABlock: Boolean;
      ABlockType: Pointer; aActions: TSynFoldActions; AIsFold: Boolean); override;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    { the text buffer it scans, and a view of it to follow line inserts and
      deletes (they move manual folds) }
    procedure Attach(ALines: TSynEditStrings; AView: TSynEditStringsLinked);
    procedure Detach;
    procedure SetLine(const NewValue: String; LineNumber: Integer); override;
    procedure Next; override;
    function GetEol: Boolean; override;
    function GetToken: String; override;
    procedure GetTokenEx(out TokenStart: PChar; out TokenLength: integer); override;
    function GetTokenAttribute: TSynHighlighterAttributes; override;
    function GetTokenKind: integer; override;
    function GetTokenPos: Integer; override;
    procedure GetTokenBounds(out LogX1, LogX2: Integer); override;
    function GetDefaultAttribute(Index: integer): TSynHighlighterAttributes; override;
    { regex pairs; raises on a bad expression (nothing changes then) }
    procedure SetPairs(const P: TFoldPairs);
    property Pairs: TFoldPairs read FPairs;
    { the pairs for FileName: its language's, then the pattern file's
      (unless a script set them) }
    procedure UseFilePatterns(const AFileName: string);
    { the buffer's language's pairs (used by UseFilePatterns) }
    procedure SetLanguagePairs(const P: TFoldPairs);
    { the language's pairs and the pattern file's, without repeats }
    function DefaultPairs: TFoldPairs;
    { the lexer of the buffer's language (nil: no colouring) }
    procedure SetSyntax(const S: ISyntax);
    property Syntax: ISyntax read FSyntax;
    { the token kinds' colours from syntax.SyntaxStyles }
    procedure ApplyStyles;
    { True once a script set the pairs for this buffer }
    property Custom: Boolean read FCustom write FCustom;
    { manual regions; Add returns the new region's id }
    function AddManual(First, Last: Integer): Integer;
    { removes the innermost manual region holding Line; False if none }
    function RemoveManualAt(Line: Integer): Boolean;
    procedure ClearManual;
    function ManualCount: Integer;
    property Manual[Index: Integer]: TManualFold read GetManual;
    { the fold rules (the manual regions are its line rules) }
    function RuleCount: Integer;
    property Rules[Index: Integer]: TFoldRule read GetRule;
    function GetRules: TFoldRules;
    { replaces the rules; raises on a bad rule (nothing changes then) }
    procedure SetRules(const R: TFoldRules);
    { adds one rule (checked like SetRules); returns its index }
    function AddRule(const R: TFoldRule): Integer;
    procedure DeleteRule(Index: Integer);
    procedure SetRuleState(Index: Integer; AState: TFoldState);
    { the rule a fold block type belongs to; -1 for the language's and the
      pattern file's pairs }
    function RuleOfFoldType(T: Pointer): Integer;
    { the rules' states are to be applied when a window next shows the
      buffer (no stored fold state fits the text) }
    property StatesPending: Boolean read FStatesPending write FStatesPending;
    { re-reads every line (after the pairs or the manual regions changed) }
    procedure Rescan;
    { the pairs in use: Pairs, then the regex rules' pairs (a block type is
      an index here + 1) }
    property AllPairs: TFoldPairs read FAll;
    { colours only, folds nothing (a large file's window: bigfold.pas folds) }
    property ColourOnly: Boolean read FColourOnly write FColourOnly;
    property OnLineStart: TLineStartState read FOnLineStart write FOnLineStart;
    { moves the line rules' lines (0-based) through Map (a large file's
      edits); a rule left with no lines goes }
    procedure RemapLineRules(Map: TFoldLineMap);
    { the pairs or the rules changed (a large file scans for folds again) }
    property OnChange: TNotifyEvent read FOnChange write FOnChange;
  end;

{ the fold pattern file (config directory) }
function FoldPatternFile: string;
function DefaultFoldPatterns: string;
{ the pairs the pattern file gives a file name (all matching sections) }
function PatternsForFile(const FileName: string): TFoldPairs;
{ re-reads the pattern file; every buffer not set by a script picks up its
  new pairs. Returns '' or the first error. }
function ReloadFoldPatterns: string;
{ every highlighter takes the colours in syntax.SyntaxStyles again }
procedure ApplySyntaxStyles;

{ folds Ed's text as its rules say: every block of a rule (Rule < 0: of
  every rule) is expanded, collapsed or hidden; returns how many were set }
function ApplyRuleStates(Ed: TSynEdit; Rule: Integer = -1): Integer;
{ '' when Re is a valid expression, else the reason }
function CheckRegex(const Re: string): string;
{ '' when R can be used, else the reason }
function CheckRule(const R: TFoldRule): string;
{ the blocks a begin / end pair encloses in Lines (nested blocks too; a
  begin and end on one line make no block) }
function FindFoldBlocks(Lines: TStrings; const BeginRe, EndRe: string): TFoldBlocks;
{ a begin / end pair for the block from line First to Last of Lines
  (0-based): the first word of each (WholeLine: the whole line, blanks
  flexible), at its indentation when KeepIndent }
procedure SuggestFoldRegex(Lines: TStrings; First, Last: Integer;
  KeepIndent, WholeLine: Boolean; out BeginRe, EndRe: string);
function FoldStateName(S: TFoldState): string;
function ParseFoldState(const S: string; out St: TFoldState): Boolean;
function NewFoldRule(AKind: TFoldRuleKind): TFoldRule;
{ True for the fold pattern file's name }
function IsFoldPatternFile(const FileName: string): Boolean;

var
  { what the last ReloadFoldPatterns returned }
  LastFoldPatternError: string = '';
  { False while otb starts, until the languages (whose fold pairs the stored
    folds need) are known; windows apply stored folds once it is True }
  FoldsReady: Boolean = True;

implementation

const
  ManualBase = FoldManualBase;

var
  AllFolders: TList = nil;
  PatternText: string = '';
  PatternsLoaded: Boolean = False;

function FoldPatternFile: string;
begin
  Result := IncludeTrailingPathDelimiter(GetAppConfigDir(False)) + 'folding.txt';
end;

function DefaultFoldPatterns: string;
begin
  Result :=
    '# OTB fold patterns.'#10 +
    '#'#10 +
    '# A section [glob glob ...] applies to the files whose name matches one of'#10 +
    '# its globs; every matching section applies. Inside it, a "begin:" line is'#10 +
    '# a regular expression that opens a fold, and the "end:" line after it the'#10 +
    '# expression that closes it. (?i) makes an expression ignore case.'#10 +
    '# Save this file to apply it.'#10 +
    #10 +
    '[*]'#10 +
    'begin: #region\b'#10 +
    'end:   #endregion\b'#10 +
    'begin: \{\{\{'#10 +
    'end:   \}\}\}'#10 +
    #10 +
    '# Languages bring their own pairs (the language plugins); the pairs here'#10 +
    '# are added to them. For example:'#10 +
    '#'#10 +
    '# [*.c *.h]'#10 +
    '# begin: ^#if'#10 +
    '# end:   ^#endif'#10;
end;

procedure EnsurePatterns;
var
  L: TStringList;
begin
  if PatternsLoaded then Exit;
  PatternsLoaded := True;
  PatternText := DefaultFoldPatterns;
  if FileExists(FoldPatternFile) then
  begin
    L := TStringList.Create;
    try
      L.LoadFromFile(FoldPatternFile);
      PatternText := L.Text;
    finally
      L.Free;
    end;
  end;
end;

function PatternsForFile(const FileName: string): TFoldPairs;
var
  L: TStringList;
  I, N: Integer;
  S, Base, Pending: string;
  Active, HavePending: Boolean;
  Globs: TStringArray;
  G: string;
begin
  EnsurePatterns;
  Result := nil;
  Base := ExtractFileName(FileName);
  L := TStringList.Create;
  try
    L.Text := PatternText;
    Active := False;
    HavePending := False;
    Pending := '';
    for I := 0 to L.Count - 1 do
    begin
      S := Trim(L[I]);
      if (S = '') or (S[1] = '#') then Continue;
      if S[1] = '[' then
      begin
        Active := False;
        HavePending := False;
        S := Trim(Copy(S, 2, Length(S) - 2));
        Globs := S.Split([' ', #9], TStringSplitOptions.ExcludeEmpty);
        for G in Globs do
          if (G = '*') or ((Base <> '') and MatchesMask(Base, G, False)) then
            Active := True;
      end
      else if not Active then
        Continue
      else if LowerCase(Copy(S, 1, 6)) = 'begin:' then
      begin
        Pending := Trim(Copy(S, 7, MaxInt));
        HavePending := Pending <> '';
      end
      else if (LowerCase(Copy(S, 1, 4)) = 'end:') and HavePending then
      begin
        N := Length(Result);
        SetLength(Result, N + 1);
        Result[N].BeginRe := Pending;
        Result[N].EndRe := Trim(Copy(S, 5, MaxInt));
        HavePending := False;
      end;
    end;
  finally
    L.Free;
  end;
end;

function IsFoldPatternFile(const FileName: string): Boolean;
begin
  Result := (FileName <> '') and (CompareFilenames(ExpandFileName(FileName), FoldPatternFile) = 0);
end;

function ReloadFoldPatterns: string;
var
  I: Integer;
  H: TFoldHighlighter;
begin
  Result := '';
  LastFoldPatternError := '';
  PatternsLoaded := False;
  EnsurePatterns;
  if AllFolders = nil then Exit;
  for I := 0 to AllFolders.Count - 1 do
  begin
    H := TFoldHighlighter(AllFolders[I]);
    if H.Custom then Continue;
    try
      H.SetPairs(H.DefaultPairs);
    except
      on E: Exception do
        if Result = '' then Result := E.Message;
    end;
  end;
  LastFoldPatternError := Result;
end;

{ TFoldHighlighter }

constructor TFoldHighlighter.Create(AOwner: TComponent);
var
  K: TTokenKind;
begin
  inherited Create(AOwner);
  FAttr := TSynHighlighterAttributes.Create('Text', 'Text');
  AddAttribute(FAttr);
  // one attribute per token kind, named after it (ed.token_at reads it)
  for K := Low(TTokenKind) to High(TTokenKind) do
    if K = tkText then
      FAttrs[K] := FAttr
    else
    begin
      FAttrs[K] := TSynHighlighterAttributes.Create(TokenKindNames[K], TokenKindNames[K]);
      AddAttribute(FAttrs[K]);
    end;
  ApplyStyles;
  if AllFolders = nil then AllFolders := TList.Create;
  AllFolders.Add(Self);
end;

procedure TFoldHighlighter.ApplyStyles;
var
  K: TTokenKind;
  St: TSyntaxStyle;
  Fs: TFontStyles;
begin
  BeginUpdate;
  try
    for K := Low(TTokenKind) to High(TTokenKind) do
    begin
      if K = tkText then Continue;
      St := SyntaxStyles[K];
      if not SyntaxEnabled then
      begin
        St.Color := clNone;
        St.Bold := False;
        St.Italic := False;
      end;
      FAttrs[K].Foreground := St.Color;
      Fs := [];
      if St.Bold then Include(Fs, fsBold);
      if St.Italic then Include(Fs, fsItalic);
      FAttrs[K].Style := Fs;
    end;
  finally
    EndUpdate;
  end;
end;

procedure ApplySyntaxStyles;
var
  I: Integer;
begin
  if AllFolders = nil then Exit;
  for I := 0 to AllFolders.Count - 1 do
    TFoldHighlighter(AllFolders[I]).ApplyStyles;
end;

procedure TFoldHighlighter.SetSyntax(const S: ISyntax);
begin
  if S = FSyntax then Exit;
  FSyntax := S;
  Rescan;
end;

destructor TFoldHighlighter.Destroy;
begin
  Application.RemoveAsyncCalls(Self);
  Detach;
  FreeRegexes;
  if AllFolders <> nil then AllFolders.Remove(Self);
  inherited Destroy;
end;

procedure TFoldHighlighter.FreeRegexes;
var
  I: Integer;
begin
  for I := 0 to High(FBegins) do FBegins[I].Free;
  for I := 0 to High(FEnds) do FEnds[I].Free;
  FBegins := nil;
  FEnds := nil;
  FAll := nil;
  FRulePair := nil;
end;

procedure TFoldHighlighter.Attach(ALines: TSynEditStrings; AView: TSynEditStringsLinked);
begin
  Detach;
  FLines := ALines;
  FView := AView;
  if FView <> nil then
    FView.AddChangeHandler(senrLineCount, @LineCountChanged);
end;

procedure TFoldHighlighter.Detach;
begin
  if FView <> nil then
    FView.RemoveChangeHandler(senrLineCount, @LineCountChanged);
  FView := nil;
  FLines := nil;
end;

function SamePairs(const A, B: TFoldPairs): Boolean; forward;

{ compiles Base ++ R's regex pairs; raises (changing nothing) on a bad one }
procedure TFoldHighlighter.Compile(const Base: TFoldPairs; const R: TFoldRules);
var
  B, E: array of TRegExpr;
  All: TFoldPairs;
  Map: array of Integer;
  I, N: Integer;
begin
  All := Copy(Base);
  N := Length(All);
  Map := nil;
  for I := 0 to High(R) do
    if R[I].Kind = frRegex then
    begin
      SetLength(All, N + 1);
      All[N].BeginRe := R[I].BeginRe;
      All[N].EndRe := R[I].EndRe;
      All[N].CodeOnly := False;
      SetLength(Map, Length(Map) + 1);
      Map[High(Map)] := I;
      Inc(N);
    end;
  SetLength(B, N);
  SetLength(E, N);
  for I := 0 to N - 1 do
  begin
    B[I] := nil;
    E[I] := nil;
  end;
  try
    for I := 0 to N - 1 do
    begin
      B[I] := TRegExpr.Create(All[I].BeginRe);
      B[I].Compile;
      E[I] := TRegExpr.Create(All[I].EndRe);
      E[I].Compile;
    end;
  except
    on Ex: Exception do
    begin
      for I := 0 to N - 1 do
      begin
        B[I].Free;
        E[I].Free;
      end;
      raise Exception.CreateFmt('fold pattern: %s', [Ex.Message]);
    end;
  end;
  FreeRegexes;
  FBegins := B;
  FEnds := E;
  FAll := All;
  FRulePair := Map;
  FPairs := Copy(Base);
end;

procedure TFoldHighlighter.SetPairs(const P: TFoldPairs);
begin
  // unchanged: no rescan (the language registry is applied often)
  if (Length(FBegins) = Length(FAll)) and SamePairs(P, FPairs) then Exit;
  Compile(P, FRules);
  Rescan;
end;

procedure TFoldHighlighter.UseFilePatterns(const AFileName: string);
begin
  FFileName := AFileName;
  if not FCustom then
    SetPairs(DefaultPairs);
end;

procedure TFoldHighlighter.SetLanguagePairs(const P: TFoldPairs);
var
  I: Integer;
begin
  FLangPairs := Copy(P);
  for I := 0 to High(FLangPairs) do FLangPairs[I].CodeOnly := True;
end;

function TFoldHighlighter.DefaultPairs: TFoldPairs;
var
  F: TFoldPairs;
  I, J, N: Integer;
  Dup: Boolean;
begin
  Result := Copy(FLangPairs);
  N := Length(Result);
  F := PatternsForFile(FFileName);
  for I := 0 to High(F) do
  begin
    Dup := False;
    for J := 0 to N - 1 do
      if (Result[J].BeginRe = F[I].BeginRe) and (Result[J].EndRe = F[I].EndRe) then
        Dup := True;
    if Dup then Continue;
    SetLength(Result, N + 1);
    Result[N] := F[I];
    Inc(N);
  end;
end;

function SamePairs(const A, B: TFoldPairs): Boolean;
var
  I: Integer;
begin
  Result := Length(A) = Length(B);
  if Result then
    for I := 0 to High(A) do
      if (A[I].BeginRe <> B[I].BeginRe) or (A[I].EndRe <> B[I].EndRe) or
         (A[I].CodeOnly <> B[I].CodeOnly) then Exit(False);
end;

{ the index in FRules of the Index-th line rule }
function TFoldHighlighter.LinesRuleIndex(Index: Integer): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FRules) do
    if FRules[I].Kind = frLines then
    begin
      if Index = 0 then Exit(I);
      Dec(Index);
    end;
  raise Exception.Create('no such fold region');
end;

function TFoldHighlighter.GetManual(Index: Integer): TManualFold;
var
  I: Integer;
begin
  I := LinesRuleIndex(Index);
  Result.Id := FRules[I].Id;
  Result.First := FRules[I].First;
  Result.Last := FRules[I].Last;
end;

function TFoldHighlighter.ManualCount: Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(FRules) do
    if FRules[I].Kind = frLines then Inc(Result);
end;

function TFoldHighlighter.AddManual(First, Last: Integer): Integer;
var
  R: TFoldRule;
  I: Integer;
begin
  R := NewFoldRule(frLines);
  R.First := First;
  R.Last := Last;
  R.State := fsCollapsed;
  // (AddRule reallocates FRules: index it afterwards)
  I := AddRule(R);
  Result := FRules[I].Id;
end;

function TFoldHighlighter.RemoveManualAt(Line: Integer): Boolean;
var
  I, Best: Integer;
begin
  Best := -1;
  for I := 0 to High(FRules) do
    if (FRules[I].Kind = frLines) and
       (FRules[I].First <= Line) and (FRules[I].Last >= Line) and
       ((Best < 0) or (FRules[I].Last - FRules[I].First <
                       FRules[Best].Last - FRules[Best].First)) then
      Best := I;
  Result := Best >= 0;
  if not Result then Exit;
  Delete(FRules, Best, 1);
  Rescan;
end;

procedure TFoldHighlighter.ClearManual;
var
  I: Integer;
  Changed: Boolean;
begin
  Changed := False;
  for I := High(FRules) downto 0 do
    if FRules[I].Kind = frLines then
    begin
      Delete(FRules, I, 1);
      Changed := True;
    end;
  if Changed then Rescan;
end;

function TFoldHighlighter.RuleCount: Integer;
begin
  Result := Length(FRules);
end;

function TFoldHighlighter.GetRule(Index: Integer): TFoldRule;
begin
  Result := FRules[Index];
end;

function TFoldHighlighter.GetRules: TFoldRules;
begin
  Result := Copy(FRules);
end;

procedure TFoldHighlighter.SetRules(const R: TFoldRules);
var
  N: TFoldRules;
  I, J: Integer;
  Err: string;
  Dup: Boolean;
begin
  N := Copy(R);
  for I := 0 to High(N) do
  begin
    Err := CheckRule(N[I]);
    if Err <> '' then
      raise Exception.CreateFmt('fold rule %d: %s', [I + 1, Err]);
    if N[I].Kind = frLines then
    begin
      // keep an id (folds in the windows are of its type), else a new one
      Dup := N[I].Id <= 0;
      for J := 0 to I - 1 do
        if (N[J].Kind = frLines) and (N[J].Id = N[I].Id) then Dup := True;
      if Dup then
      begin
        Inc(FNextId);
        N[I].Id := FNextId;
      end
      else if N[I].Id > FNextId then
        FNextId := N[I].Id;
    end
    else
      N[I].Id := 0;
  end;
  Compile(FPairs, N);
  FRules := N;
  Rescan;
end;

function TFoldHighlighter.AddRule(const R: TFoldRule): Integer;
var
  N: TFoldRules;
begin
  N := Copy(FRules);
  SetLength(N, Length(N) + 1);
  N[High(N)] := R;
  N[High(N)].Id := 0;
  SetRules(N);
  Result := High(FRules);
end;

procedure TFoldHighlighter.DeleteRule(Index: Integer);
var
  N: TFoldRules;
begin
  if (Index < 0) or (Index > High(FRules)) then
    raise Exception.CreateFmt('no fold rule %d', [Index + 1]);
  N := Copy(FRules);
  Delete(N, Index, 1);
  SetRules(N);
end;

procedure TFoldHighlighter.SetRuleState(Index: Integer; AState: TFoldState);
begin
  if (Index < 0) or (Index > High(FRules)) then
    raise Exception.CreateFmt('no fold rule %d', [Index + 1]);
  if FRules[Index].State = AState then Exit;
  FRules[Index].State := AState;
  // hidden blocks are marked so when the lines are read
  Rescan;
end;

function TFoldHighlighter.RuleOfFoldType(T: Pointer): Integer;
var
  V, I: PtrUInt;
begin
  Result := -1;
  V := PtrUInt(T);
  if V >= ManualBase then
  begin
    for I := 0 to High(FRules) do
      if (FRules[I].Kind = frLines) and (PtrUInt(ManualBase + FRules[I].Id) = V) then
        Exit(I);
  end
  else if (V > PtrUInt(Length(FPairs))) and (V <= PtrUInt(Length(FAll))) then
    Result := FRulePair[V - 1 - PtrUInt(Length(FPairs))];
end;

procedure TFoldHighlighter.DoInitNode(var Node: TSynFoldNodeInfo;
  FinishingABlock: Boolean; ABlockType: Pointer; aActions: TSynFoldActions;
  AIsFold: Boolean);
var
  R: Integer;
begin
  inherited DoInitNode(Node, FinishingABlock, ABlockType, aActions, AIsFold);
  // a rule that hides its blocks: they can be hidden whole
  if FinishingABlock or (FRules = nil) then Exit;
  R := RuleOfFoldType(ABlockType);
  if (R >= 0) and (FRules[R].State = fsHidden) and (sfaFold in Node.FoldAction) then
    Include(Node.FoldAction, sfaFoldHide);
end;

procedure TFoldHighlighter.Rescan;
begin
  if Assigned(FOnChange) then FOnChange(Self);
  if FLines = nil then Exit;
  CurrentLines := FLines;
  ScanAllRanges;
end;

procedure TFoldHighlighter.RemapLineRules(Map: TFoldLineMap);
var
  I: Integer;
  F, L: Int64;
begin
  for I := High(FRules) downto 0 do
    if FRules[I].Kind = frLines then
    begin
      F := Map(Int64(FRules[I].First) + 1) - 1;
      L := Map(Int64(FRules[I].Last) + 1) - 1;
      if (L <= F) or (L > High(Integer)) then
        Delete(FRules, I, 1)
      else
      begin
        FRules[I].First := F;
        FRules[I].Last := L;
      end;
    end;
end;

procedure TFoldHighlighter.AsyncRescan(Data: PtrInt);
begin
  FRescanQueued := False;
  Rescan;
end;

{ lines inserted (ACount > 0) or deleted (ACount < 0) at AIndex }
procedure TFoldHighlighter.LineCountChanged(Sender: TSynEditStrings; AIndex, ACount: Integer);
var
  I, N, Cut: Integer;
  Changed, Any: Boolean;

  function Adjust(X: Integer; IsLast: Boolean): Integer;
  begin
    if X < AIndex then Result := X
    else if X >= AIndex + Cut then Result := X - Cut
    else if IsLast then Result := AIndex - 1   // its line went: ends above
    else Result := AIndex;                     // starts on what follows
  end;

begin
  Any := False;
  for I := 0 to High(FRules) do
    if FRules[I].Kind = frLines then Any := True;
  if not Any then Exit;
  Changed := False;
  if ACount > 0 then
  begin
    for I := 0 to High(FRules) do
    begin
      if FRules[I].Kind <> frLines then Continue;
      // a line inserted at the first line pushes the region down
      if AIndex <= FRules[I].First then
        Inc(FRules[I].First, ACount);
      if AIndex <= FRules[I].Last then
        Inc(FRules[I].Last, ACount);
    end;
  end
  else if ACount < 0 then
  begin
    Cut := -ACount;
    for I := High(FRules) downto 0 do
    begin
      if FRules[I].Kind <> frLines then Continue;
      N := FRules[I].Last;
      FRules[I].First := Adjust(FRules[I].First, False);
      FRules[I].Last := Adjust(N, True);
      if (N >= AIndex) and (N < AIndex + Cut) then Changed := True;
      if FRules[I].Last <= FRules[I].First then
      begin
        Delete(FRules, I, 1);
        Changed := True;
      end;
    end;
  end;
  // regions that lost lines: read everything again once the edit is done
  if Changed and not FRescanQueued then
  begin
    FRescanQueued := True;
    Application.QueueAsyncCall(@AsyncRescan, 0);
  end;
end;

procedure TFoldHighlighter.CloseType(T: Pointer);
var
  D, Level: Integer;
begin
  Level := CurrentCodeFoldBlockLevel;
  D := 0;
  while (D < Level) and (TopCodeFoldBlockType(D) <> T) do Inc(D);
  if D >= Level then Exit;   // not open: ignored
  // blocks opened inside it and not closed end here too
  while D >= 0 do
  begin
    EndCodeFoldBlock;
    Dec(D);
  end;
end;

type
  TFoldEvent = record
    Pos, Len: Integer;
    Pair: Integer;
    IsBegin: Boolean;
  end;

procedure TFoldHighlighter.ApplyFolds;
var
  Ev: array of TFoldEvent;
  N, I, J: Integer;
  T: TFoldEvent;

  function IsWordByte(C: Char): Boolean;
  begin
    Result := C in ['A'..'Z', 'a'..'z', '0'..'9', '_', #$80..#$FF];
  end;

  // the part of a match that names the fold, for SynEdit's fold-pair
  // frame: past leading blanks, a run of symbols ("{", "}}}", "--[[", "#")
  // and the word right after it ("#region", "begin"); the whole match is
  // the rest of the line for some patterns, the start is what counts
  procedure MarkSpan(APos, ALen: Integer);
  var
    A, B, Last: Integer;
  begin
    FFoldX2 := 0;
    Last := APos + ALen - 1;   // 1-based, inclusive
    if Last > Length(FText) then Last := Length(FText);
    A := APos;
    while (A <= Last) and (FText[A] in [' ', #9]) do Inc(A);
    if A > Last then Exit;
    B := A;
    while (B <= Last) and not IsWordByte(FText[B]) and not (FText[B] in [' ', #9]) do Inc(B);
    while (B <= Last) and IsWordByte(FText[B]) do Inc(B);
    FFoldX1 := A - 1;
    FFoldX2 := B - 1;
  end;

  procedure Collect(R: TRegExpr; Pair: Integer; IsBegin: Boolean);
  begin
    if FText = '' then Exit;
    if R.Exec(FText) then
      repeat
        if FAll[Pair].CodeOnly and InCodeOnlyGap(R.MatchPos[0], R.MatchLen[0]) then
          Continue;
        if N >= Length(Ev) then SetLength(Ev, N * 2 + 4);
        Ev[N].Pos := R.MatchPos[0];
        Ev[N].Len := R.MatchLen[0];
        Ev[N].Pair := Pair;
        Ev[N].IsBegin := IsBegin;
        Inc(N);
      until (R.MatchLen[0] <= 0) or not R.ExecNext;
  end;

begin
  // manual regions ending here close first, then the pattern matches in
  // the order they appear, then manual regions starting here open
  for I := 0 to High(FRules) do
    if (FRules[I].Kind = frLines) and (FRules[I].Last = LineIndex) then
      CloseType(Pointer(PtrUInt(ManualBase + FRules[I].Id)));
  N := 0;
  Ev := nil;
  for I := 0 to High(FBegins) do
  begin
    Collect(FBegins[I], I, True);
    Collect(FEnds[I], I, False);
  end;
  // insertion sort by position (a handful per line)
  for I := 1 to N - 1 do
  begin
    T := Ev[I];
    J := I - 1;
    while (J >= 0) and (Ev[J].Pos > T.Pos) do
    begin
      Ev[J + 1] := Ev[J];
      Dec(J);
    end;
    Ev[J + 1] := T;
  end;
  for I := 0 to N - 1 do
  begin
    MarkSpan(Ev[I].Pos, Ev[I].Len);
    if Ev[I].IsBegin then
      StartCodeFoldBlock(Pointer(PtrUInt(Ev[I].Pair + 1)))
    else
      CloseType(Pointer(PtrUInt(Ev[I].Pair + 1)));
  end;
  FFoldX2 := 0;
  for I := 0 to High(FRules) do
    if (FRules[I].Kind = frLines) and (FRules[I].First = LineIndex) and
       (FRules[I].Last > LineIndex) then
      StartCodeFoldBlock(Pointer(PtrUInt(ManualBase + FRules[I].Id)));
end;

// True when a match lies inside a comment or string without touching its
// delimiters: an open brace inside "a{b" or in a // comment does not count,
// while the --[[ that opens a Lua block comment and the ]] closing it do
function TFoldHighlighter.InCodeOnlyGap(APos, ALen: Integer): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to FTokCount - 1 do
    with FToks[I] do
      if (APos >= Start) and (APos < Start + Len) then
      begin
        if not (Kind in [tkComment, tkString]) then Exit(False);
        if APos = Start then Exit(False);
        if Closed and (APos + ALen = Start + Len) then Exit(False);
        Exit(True);
      end;
end;

procedure TFoldHighlighter.SetLine(const NewValue: String; LineNumber: Integer);
var
  StateIn, StateOut: Integer;
begin
  inherited SetLine(NewValue, LineNumber);
  FText := NewValue;
  FTokIdx := 0;
  if FSyntax <> nil then
  begin
    // the state the previous line ended in travels in the range
    if not (Assigned(FOnLineStart) and FOnLineStart(LineNumber, StateIn)) then
      StateIn := PtrInt(CodeFoldRange.RangeType);
    FSyntax.Obj.Tokenize(FText, StateIn, FToks, FTokCount, StateOut);
    CodeFoldRange.RangeType := Pointer(PtrInt(StateOut));
  end
  else
  begin
    // no lexer: the whole line is one token
    FTokCount := 0;
    if FText <> '' then
    begin
      if Length(FToks) = 0 then SetLength(FToks, 16);
      FToks[0].Start := 1;
      FToks[0].Len := Length(FText);
      FToks[0].Kind := tkText;
      FToks[0].Closed := False;
      FTokCount := 1;
    end;
  end;
  if not FColourOnly then ApplyFolds;
end;

procedure TFoldHighlighter.Next;
begin
  Inc(FTokIdx);
end;

function TFoldHighlighter.GetEol: Boolean;
begin
  Result := FTokIdx >= FTokCount;
end;

function TFoldHighlighter.GetToken: String;
begin
  if FTokIdx < FTokCount then
    Result := Copy(FText, FToks[FTokIdx].Start, FToks[FTokIdx].Len)
  else
    Result := '';
end;

procedure TFoldHighlighter.GetTokenEx(out TokenStart: PChar; out TokenLength: integer);
begin
  if FTokIdx < FTokCount then
  begin
    TokenStart := PChar(FText) + FToks[FTokIdx].Start - 1;
    TokenLength := FToks[FTokIdx].Len;
  end
  else
  begin
    TokenStart := nil;
    TokenLength := 0;
  end;
end;

function TFoldHighlighter.GetTokenAttribute: TSynHighlighterAttributes;
begin
  if FTokIdx < FTokCount then
    Result := FAttrs[FToks[FTokIdx].Kind]
  else
    Result := FAttr;
end;

function TFoldHighlighter.GetTokenKind: integer;
begin
  if FTokIdx < FTokCount then Result := Ord(FToks[FTokIdx].Kind) else Result := 0;
end;

function TFoldHighlighter.GetTokenPos: Integer;
begin
  if FTokIdx < FTokCount then Result := FToks[FTokIdx].Start - 1 else Result := Length(FText);
end;

{ a fold's place on its line (the fold-pair frame SynEdit draws when the
  caret is on one end): the match that opened or closed it, not the token
  the scan stands on (ApplyFolds runs before the line's first token) }
procedure TFoldHighlighter.GetTokenBounds(out LogX1, LogX2: Integer);
begin
  if FFoldX2 > FFoldX1 then
  begin
    LogX1 := FFoldX1;
    LogX2 := FFoldX2;
  end
  else
    inherited GetTokenBounds(LogX1, LogX2);
end;

function TFoldHighlighter.GetDefaultAttribute(Index: integer): TSynHighlighterAttributes;
begin
  case Index of
    SYN_ATTR_COMMENT: Result := FAttrs[tkComment];
    SYN_ATTR_STRING: Result := FAttrs[tkString];
    SYN_ATTR_KEYWORD: Result := FAttrs[tkKeyword];
    SYN_ATTR_NUMBER: Result := FAttrs[tkNumber];
    SYN_ATTR_IDENTIFIER, SYN_ATTR_WHITESPACE: Result := FAttr;
    SYN_ATTR_SYMBOL: Result := FAttrs[tkOperator];
  else
    Result := nil;
  end;
end;

{ ---- fold rules ---- }

type
  TSynEditAccess = class(TSynEdit);

const
  StateNames: array[TFoldState] of string = ('expanded', 'collapsed', 'hidden');

function FoldStateName(S: TFoldState): string;
begin
  Result := StateNames[S];
end;

function ParseFoldState(const S: string; out St: TFoldState): Boolean;
var
  T: TFoldState;
begin
  for T := Low(TFoldState) to High(TFoldState) do
    if LowerCase(Trim(S)) = StateNames[T] then
    begin
      St := T;
      Exit(True);
    end;
  // the bool form: true = collapsed
  if (S = '1') or (LowerCase(S) = 'true') then
  begin
    St := fsCollapsed;
    Exit(True);
  end;
  if (S = '0') or (LowerCase(S) = 'false') then
  begin
    St := fsExpanded;
    Exit(True);
  end;
  Result := False;
end;

function NewFoldRule(AKind: TFoldRuleKind): TFoldRule;
begin
  Result := Default(TFoldRule);
  Result.Kind := AKind;
  Result.State := fsCollapsed;
end;

function CheckRegex(const Re: string): string;
var
  R: TRegExpr;
begin
  Result := '';
  if Re = '' then Exit('empty expression');
  R := TRegExpr.Create;
  try
    try
      R.Expression := Re;
      R.Compile;
    except
      on E: Exception do
      begin
        Result := E.Message;
        if Pos('TRegExpr compile: ', Result) = 1 then Delete(Result, 1, 18);
        if Pos('ParseReg: ', Result) = 1 then Delete(Result, 1, 10);
      end;
    end;
  finally
    R.Free;
  end;
end;

function CheckRule(const R: TFoldRule): string;
begin
  Result := '';
  if R.Kind = frRegex then
  begin
    Result := CheckRegex(R.BeginRe);
    if Result <> '' then Exit('begin: ' + Result);
    Result := CheckRegex(R.EndRe);
    if Result <> '' then Exit('end: ' + Result);
  end
  else if R.First < 0 then
    Result := 'the first line must be 1 or more'
  else if R.Last <= R.First then
    Result := 'a fold needs at least two lines';
end;

function FindFoldBlocks(Lines: TStrings; const BeginRe, EndRe: string): TFoldBlocks;
type
  TEv = record
    Pos: Integer;
    IsBegin: Boolean;
  end;
var
  B, E: TRegExpr;
  Stack: array of Integer;
  Ev: array of TEv;
  SP, N, I, J, K: Integer;
  T: TEv;
  S: string;

  procedure Collect(R: TRegExpr; IsBegin: Boolean);
  begin
    if S = '' then Exit;
    if R.Exec(S) then
      repeat
        if N >= Length(Ev) then SetLength(Ev, N * 2 + 4);
        Ev[N].Pos := R.MatchPos[0];
        Ev[N].IsBegin := IsBegin;
        Inc(N);
      until (R.MatchLen[0] <= 0) or not R.ExecNext;
  end;

begin
  Result := nil;
  if (CheckRegex(BeginRe) <> '') or (CheckRegex(EndRe) <> '') then Exit;
  B := TRegExpr.Create(BeginRe);
  E := TRegExpr.Create(EndRe);
  try
    SP := 0;
    SetLength(Stack, 16);
    for I := 0 to Lines.Count - 1 do
    begin
      S := Lines[I];
      N := 0;
      Collect(B, True);
      Collect(E, False);
      // in the order they appear (begins first at one place, as when folding)
      for J := 1 to N - 1 do
      begin
        T := Ev[J];
        K := J - 1;
        while (K >= 0) and (Ev[K].Pos > T.Pos) do
        begin
          Ev[K + 1] := Ev[K];
          Dec(K);
        end;
        Ev[K + 1] := T;
      end;
      for J := 0 to N - 1 do
        if Ev[J].IsBegin then
        begin
          if SP >= Length(Stack) then SetLength(Stack, SP * 2);
          Stack[SP] := I;
          Inc(SP);
        end
        else if SP > 0 then
        begin
          Dec(SP);
          if I > Stack[SP] then
          begin
            SetLength(Result, Length(Result) + 1);
            Result[High(Result)].First := Stack[SP];
            Result[High(Result)].Last := I;
          end;
        end;
    end;
  finally
    B.Free;
    E.Free;
  end;
  // in the order they start
  for I := 1 to High(Result) do
  begin
    J := I - 1;
    while (J >= 0) and (Result[J].First > Result[J + 1].First) do
    begin
      K := Result[J].First; Result[J].First := Result[J + 1].First; Result[J + 1].First := K;
      K := Result[J].Last; Result[J].Last := Result[J + 1].Last; Result[J + 1].Last := K;
      Dec(J);
    end;
  end;
end;

{ the leading blanks as an expression: runs of spaces or tabs counted }
function IndentRe(const Ind: string): string;
var
  I, N: Integer;
  C: Char;
begin
  Result := '';
  I := 1;
  while I <= Length(Ind) do
  begin
    C := Ind[I];
    N := 0;
    while (I <= Length(Ind)) and (Ind[I] = C) do
    begin
      Inc(N);
      Inc(I);
    end;
    if C = #9 then Result := Result + '\t' else Result := Result + ' ';
    if N > 1 then Result := Result + '{' + IntToStr(N) + '}';
  end;
end;

function IsWordChar(C: Char): Boolean;
begin
  Result := C in ['A'..'Z', 'a'..'z', '0'..'9', '_', #$80..#$FF];
end;

// a line's first "word": a run of symbols (an open brace, "#", "--[[") and
// the word right after it ("#region", "begin")
function LeadToken(const T: string): string;
var
  B: Integer;
begin
  B := 1;
  while (B <= Length(T)) and not IsWordChar(T[B]) and not (T[B] in [' ', #9]) do Inc(B);
  while (B <= Length(T)) and IsWordChar(T[B]) do Inc(B);
  Result := Copy(T, 1, B - 1);
end;

function LineRe(const Line: string; KeepIndent, WholeLine: Boolean): string;
var
  T, Ind, Tok, W: string;
  I: Integer;
  InBlank: Boolean;
begin
  T := TrimLeft(Line);
  Ind := Copy(Line, 1, Length(Line) - Length(T));
  T := TrimRight(T);
  if KeepIndent then Result := '^' + IndentRe(Ind) else Result := '^\s*';
  if WholeLine then
  begin
    // blanks inside the line: any run of blanks
    W := '';
    InBlank := False;
    for I := 1 to Length(T) do
      if T[I] in [' ', #9] then
      begin
        if not InBlank then W := W + '\s+';
        InBlank := True;
      end
      else
      begin
        W := W + QuoteRegExprMetaChars(T[I]);
        InBlank := False;
      end;
    Result := Result + W + '\s*$';
  end
  else if (T <> '') and (Pos(' ', T) = 0) and (Pos(#9, T) = 0) and (LeadToken(T) <> T) then
    // one token with something after its word ("end;", "});"): all of it
    Result := Result + QuoteRegExprMetaChars(T) + '\s*$'
  else
  begin
    Tok := LeadToken(T);
    if Tok = '' then Tok := T;
    Result := Result + QuoteRegExprMetaChars(Tok);
    if (Tok <> '') and IsWordChar(Tok[Length(Tok)]) then Result := Result + '\b';
  end;
end;

procedure SuggestFoldRegex(Lines: TStrings; First, Last: Integer;
  KeepIndent, WholeLine: Boolean; out BeginRe, EndRe: string);
var
  A, Z: Integer;
begin
  BeginRe := '';
  EndRe := '';
  if (Lines = nil) or (Lines.Count = 0) then Exit;
  First := EnsureRange(First, 0, Lines.Count - 1);
  Last := EnsureRange(Last, First, Lines.Count - 1);
  // the first and last lines with something on them
  A := First;
  while (A < Last) and (Trim(Lines[A]) = '') do Inc(A);
  Z := Last;
  while (Z > A) and (Trim(Lines[Z]) = '') do Dec(Z);
  BeginRe := LineRe(Lines[A], KeepIndent, WholeLine);
  EndRe := LineRe(Lines[Z], KeepIndent, WholeLine);
  // the same start on both lines: the end has to say more
  if EndRe = BeginRe then
    EndRe := LineRe(Lines[Z], KeepIndent, True);
  if EndRe = BeginRe then
    EndRe := '^\s*$';
end;

function ApplyRuleStates(Ed: TSynEdit; Rule: Integer): Integer;
type
  TAct = record
    Line, Col: Integer;
    State: TFoldState;
  end;
var
  H: TFoldHighlighter;
  FV: TSynEditFoldedView;
  Lines: TSynEditStrings;
  Acts: array of TAct;
  NI: TLazSynFoldNodeInfoList;
  Nd: TSynFoldNodeInfo;
  N, L, K, C, R: Integer;
begin
  Result := 0;
  if (Ed = nil) or not (Ed.Highlighter is TFoldHighlighter) then Exit;
  H := TFoldHighlighter(Ed.Highlighter);
  if H.RuleCount = 0 then Exit;
  FV := TSynEditFoldedView(TSynEditAccess(Ed).FoldedTextBuffer);
  Lines := TSynEditAccess(Ed).TextBuffer;
  H.CurrentLines := Lines;
  N := 0;
  Acts := nil;
  // first what to do (the node lists are reused), then do it
  for L := 0 to Lines.Count - 1 do
  begin
    if H.FoldBlockOpeningCount(L) <= 0 then Continue;
    NI := H.FoldNodeInfo[L];
    C := NI.CountEx([sfaOpenFold, sfaFold]);
    for K := 0 to C - 1 do
    begin
      Nd := NI.NodeInfoEx(K, [sfaOpenFold, sfaFold]);
      if sfaInvalid in Nd.FoldAction then Continue;
      R := H.RuleOfFoldType(Nd.FoldType);
      if (R < 0) or ((Rule >= 0) and (R <> Rule)) then Continue;
      if N >= Length(Acts) then SetLength(Acts, N * 2 + 16);
      Acts[N].Line := L;
      Acts[N].Col := K;
      Acts[N].State := H.Rules[R].State;
      Inc(N);
    end;
  end;
  for K := 0 to N - 1 do
    with Acts[K] do
    begin
      FV.UnFoldAtTextIndex(Line, Col, 1, False, 1);
      FV.UnFoldAtTextIndex(Line, Col, 1, False, 0);
      case State of
        fsCollapsed: FV.FoldAtTextIndex(Line, Col, 1, False, 1);
        fsHidden: FV.FoldAtTextIndex(Line, Col, 1, False, 0);
      end;
    end;
  Result := N;
end;

finalization
  FreeAndNil(AllFolders);
end.
