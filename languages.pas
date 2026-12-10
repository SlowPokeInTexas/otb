unit languages;

{ The language registry. Languages are defined from Lua (lang.define, or a
  plugin's ctx.language) and say what otb needs to know about a kind of
  file: which files are in it, its comments, its fold pairs, how to build
  it and how to read its compiler's errors. Each buffer has a language,
  found from its file name (or its first line), or set by hand.

  The registry is emptied and filled again on every script reload. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Masks, RegExpr, folding, syntax;

type
  TBlockComment = record
    Open, Close: string;
  end;

  { a regex that finds a symbol for the outline: the name is group 1 (or
    the whole match) }
  TSymbolPattern = record
    Re, Kind: string;
  end;

  { a language server (LSP) for the language: the first whose command is
    found on the PATH is used }
  TLspConfig = record
    Command: string;
    Args: array of string;
    RootMarkers: array of string;   // files / dirs that mark a project's root
    LanguageId: string;             // LSP languageId ('' = the language's id)
    InitOptions: string;            // JSON ('' = none)
    Settings: string;               // JSON, for workspace/configuration ('' = none)
    { the project's include directories (includes.pas) go to the server as
      -I flags in this initializationOptions key ('' = not at all), e.g.
      clangd's fallbackFlags }
    IncludeOption: string;
  end;

  TLanguage = class
  public
    Id, Name: string;
    Files: TStringList;          // globs (or exact names, like Makefile)
    FirstLine: string;           // regex tried on line 1 when no glob matches
    LineComment: string;
    BlockComments: array of TBlockComment;
    Folds: TFoldPairs;
    Build: string;               // build command; $f is the file
    ErrorPatterns: TStringList;  // regexes: group 1 file, 2 line, 3 column (optional)
    Syntax: ISyntax;             // the lexer (colours); nil: none
    Symbols: array of TSymbolPattern;  // outline patterns, tried on each line
    { universal ctags for the outline: '' no, '*' let ctags pick its parser
      from the file name, else a --language-force name }
    Ctags: string;
    ScopeSep: string;            // characters joining qualified names (TFoo.Bar)
    { outline nesting for the patterns: False ('indent', the default) - any
      line back at a symbol's indentation ends it; True ('symbols') - only
      the symbols' own indentation counts (Pascal: var / begin / private
      sit at the header's indentation) }
    NestBySymbols: Boolean;
    { tree-sitter for the outline: the grammar library (extension optional),
      its entry function, and the outline query (captures @name and
      @definition.<kind>) }
    TSGrammar, TSEntry, TSQuery: string;
    { tree-sitter for tags: the first rule whose globs match the file's name
      (none: any file) gives the grammar and the tags query (ctags' kind
      names; captures @name, @definition.<kind>, @scope, @signature).
      Without one, the language's tags come from ctags. }
    TSTags: array of record
      Files: TStringArray;
      Grammar, Entry, Query: string;
    end;
    TSNestedComments: Boolean;   // brace comments nest (Free Pascal)
    TSBlankDirectives: Boolean;  // read {$...} as blanks (every $IFDEF branch)
    { Markdown tables shown with their columns lined up (mdtables.pas) }
    AlignTables: Boolean;
    { language servers, in order of preference }
    Lsp: array of TLspConfig;
    constructor Create(const AId: string);
    destructor Destroy; override;
  end;

{ adds L, replacing a language with the same id; raises on a bad regex }
procedure DefineLanguage(L: TLanguage);
function RemoveLanguage(const Id: string): Boolean;
procedure ClearLanguages;
function FindLanguage(const Id: string): TLanguage;
function LanguageCount: Integer;
function LanguageAt(I: Integer): TLanguage;
{ the language of a file: the best matching glob, else a first-line match;
  nil for none }
function DetectLanguage(const FileName, FirstLine: string): TLanguage;
{ how well a glob fits a file's base name: an exact name beats any pattern,
  then the more literal characters the better; -1 when it does not match }
function GlobScore(const Base, Glob: string): Integer;

var
  { called after the registry changed (not while a batch is open) }
  OnLanguagesChanged: procedure = nil;

{ while a batch is open, changes do not call OnLanguagesChanged; the end of
  the outermost batch does, once }
procedure BeginLanguageBatch;
procedure EndLanguageBatch;

implementation

var
  Registry: TList = nil;        // in definition order
  BatchDepth: Integer = 0;
  BatchDirty: Boolean = False;

procedure Changed;
begin
  if BatchDepth > 0 then
    BatchDirty := True
  else if Assigned(OnLanguagesChanged) then
    OnLanguagesChanged();
end;

procedure BeginLanguageBatch;
begin
  Inc(BatchDepth);
end;

procedure EndLanguageBatch;
begin
  if BatchDepth = 0 then Exit;
  Dec(BatchDepth);
  if (BatchDepth = 0) and BatchDirty then
  begin
    BatchDirty := False;
    if Assigned(OnLanguagesChanged) then OnLanguagesChanged();
  end;
end;

{ TLanguage }

constructor TLanguage.Create(const AId: string);
begin
  inherited Create;
  Id := AId;
  Name := AId;
  Files := TStringList.Create;
  ErrorPatterns := TStringList.Create;
end;

destructor TLanguage.Destroy;
begin
  Files.Free;
  ErrorPatterns.Free;
  inherited Destroy;
end;

{ registry }

procedure CheckRegex(const What, Re: string);
var
  R: TRegExpr;
begin
  R := TRegExpr.Create(Re);
  try
    try
      R.Compile;
    except
      on E: Exception do
        raise Exception.CreateFmt('%s: bad regular expression "%s": %s', [What, Re, E.Message]);
    end;
  finally
    R.Free;
  end;
end;

procedure DefineLanguage(L: TLanguage);
var
  I: Integer;
begin
  if Trim(L.Id) = '' then raise Exception.Create('a language needs an id');
  if L.FirstLine <> '' then CheckRegex('first_line', L.FirstLine);
  for I := 0 to L.ErrorPatterns.Count - 1 do CheckRegex('errors', L.ErrorPatterns[I]);
  for I := 0 to High(L.Symbols) do CheckRegex('symbols', L.Symbols[I].Re);
  for I := 0 to High(L.Folds) do
  begin
    CheckRegex('folds', L.Folds[I].BeginRe);
    CheckRegex('folds', L.Folds[I].EndRe);
  end;
  if Registry = nil then Registry := TList.Create;
  RemoveLanguage(L.Id);   // the new definition replaces it (and goes last)
  Registry.Add(L);
  Changed;
end;

function RemoveLanguage(const Id: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if Registry = nil then Exit;
  for I := Registry.Count - 1 downto 0 do
    if TLanguage(Registry[I]).Id = Id then
    begin
      TLanguage(Registry[I]).Free;
      Registry.Delete(I);
      Result := True;
    end;
  if Result then Changed;
end;

procedure ClearLanguages;
var
  I: Integer;
begin
  if Registry = nil then Exit;
  for I := 0 to Registry.Count - 1 do TLanguage(Registry[I]).Free;
  Registry.Clear;
  Changed;
end;

function FindLanguage(const Id: string): TLanguage;
var
  I: Integer;
begin
  Result := nil;
  if (Registry = nil) or (Id = '') then Exit;
  for I := 0 to Registry.Count - 1 do
    if TLanguage(Registry[I]).Id = Id then Exit(TLanguage(Registry[I]));
end;

function LanguageCount: Integer;
begin
  if Registry = nil then Result := 0 else Result := Registry.Count;
end;

function LanguageAt(I: Integer): TLanguage;
begin
  Result := TLanguage(Registry[I]);
end;

{ how well a glob fits: an exact name beats any pattern, then the more
  literal characters the better; -1 when it does not match }
function GlobScore(const Base, Glob: string): Integer;
var
  C: Char;
  Wild: Boolean;
begin
  Result := -1;
  if (Base = '') or (Glob = '') then Exit;
  Wild := False;
  for C in Glob do
    if C in ['*', '?', '['] then Wild := True;
  if not Wild then
  begin
    if SameFileName(Base, Glob) then Result := 10000 + Length(Glob);
    Exit;
  end;
  if not MatchesMask(Base, Glob, False) then Exit;
  Result := 0;
  for C in Glob do
    if not (C in ['*', '?']) then Inc(Result);
end;

function DetectLanguage(const FileName, FirstLine: string): TLanguage;
var
  I, J, Score, Best: Integer;
  L: TLanguage;
  Base: string;
  R: TRegExpr;
begin
  Result := nil;
  if Registry = nil then Exit;
  Base := ExtractFileName(FileName);
  Best := -1;
  // later definitions win ties, so init.lua can take over a plugin's globs
  for I := 0 to Registry.Count - 1 do
  begin
    L := TLanguage(Registry[I]);
    for J := 0 to L.Files.Count - 1 do
    begin
      Score := GlobScore(Base, L.Files[J]);
      if (Score >= 0) and (Score >= Best) then
      begin
        Best := Score;
        Result := L;
      end;
    end;
  end;
  if (Result <> nil) or (FirstLine = '') then Exit;
  for I := Registry.Count - 1 downto 0 do
  begin
    L := TLanguage(Registry[I]);
    if L.FirstLine = '' then Continue;
    R := TRegExpr.Create(L.FirstLine);
    try
      try
        if R.Exec(FirstLine) then Exit(L);
      except
      end;
    finally
      R.Free;
    end;
  end;
end;

finalization
  OnLanguagesChanged := nil;
  if Registry <> nil then
  begin
    ClearLanguages;
    FreeAndNil(Registry);
  end;
end.
