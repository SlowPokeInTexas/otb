unit cmdfold;

{ Folding commands (see folding.pas for where folds come from). They work
  on the active window, or a script's target (buf.with / win.with). Line
  numbers are 1-based.

  Fold rules (per file, kept in its context database): fold_rules opens
  the rules dialog (folddlg.pas), fold_rule_add opens it on a new rule for
  the marked block, fold_rule_regex adds a regex rule made from the marked
  block without the dialog, fold_rules_apply folds the window as the rules
  say, fold_rules_show lists them.

  In a large file the folds are the whole file's (bigfold.pas) and the
  collapsed ones are the buffer's (every window on it shows them alike);
  folding loads the window again without the collapsed lines. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, SynEdit, SynEditFoldedView, commands, edcore, editorframe,
  buffers, folding, cmdbrief;

{ the buffer's fold pairs and rules (a large file's too) }
function CurFolds: TFoldHighlighter;
{ makes lines L1..L2 a manual fold region and folds it }
procedure FoldLines(L1, L2: Int64);
{ folds the innermost fold around Line; False if there is none }
function FoldAt(Line: Int64): Boolean;
{ unfolds the folds that start on Line; False if none was folded }
function UnfoldAt(Line: Int64): Boolean;
function ToggleFoldAt(Line: Int64): Boolean;
function IsFoldedAt(Line: Int64): Boolean;
procedure FoldEverything;
procedure UnfoldEverything;
{ opens the fold pattern file (written with the defaults if missing) }
procedure EditFoldPatterns;
{ replaces the current buffer's fold rules, folds the window as they say
  and stores them with the file; '' or an error (nothing changes then) }
function SetBufferFoldRules(const Rules: TFoldRules): string;
{ folds the current window as its buffer's rules say (Rule < 0: every
  rule); returns how many blocks were set }
function ApplyFoldRules(Rule: Integer = -1): Integer;
{ a begin / end pair for the block of lines L1..L2 (absolute, 1-based) of
  the current buffer, as folding.SuggestFoldRegex }
procedure SuggestForLines(L1, L2: Int64; KeepIndent, WholeLine: Boolean;
  out BeginRe, EndRe: string);
{ adds a regex rule made from lines L1..L2 (1-based) and applies it;
  returns its index }
function AddRegexRuleFromLines(L1, L2: Int64; KeepIndent, WholeLine: Boolean;
  State: TFoldState): Integer;

implementation

uses
  main, context, folddlg, bigfold;

type
  TSynEditAccess = class(TSynEdit);

function FoldView: TSynEditFoldedView;
begin
  Result := TSynEditFoldedView(TSynEditAccess(Ed).FoldedTextBuffer);
end;

function CurFolds: TFoldHighlighter;
begin
  Result := CurBuffer.FoldRules;
end;

{ ---- large files ---- }

function IsBig: Boolean;
begin
  Result := CurBuffer.IsLarge and (CurBuffer.Big <> nil);
end;

{ the window's edits go into the document first: then absolute lines are
  document lines, as the folds are }
function BigFolds: TBigFolds;
begin
  CurBuffer.CommitWindow;
  Result := CurBuffer.Big;
end;

{ the folds of the whole file, waiting for a scan still running }
function ScannedBigFolds: TBigFolds;
begin
  Result := BigFolds;
  if Result.Scanning or not Result.Scanned then
  begin
    Msg('Finding the folds...');
    CurBuffer.FinishFoldScan;
    Msg('');
  end;
end;

procedure BigRefresh;
begin
  MainForm.RefreshLarge(CurBuffer);
end;

function BigFoldAt(Line: Int64): Boolean;
var
  G: TBigFolds;
  I: Integer;
  F: TBigFold;
begin
  G := ScannedBigFolds;
  I := G.OpenAround(Line);
  Result := I >= 0;
  if not Result then Exit;
  F := G.Fold(I);
  G.Collapse(F.First, F.Last, False);
  BigRefresh;
end;

function BigUnfoldAt(Line: Int64): Boolean;
begin
  Result := BigFolds.Expand(Line);
  if Result then BigRefresh;
end;

{ how many blocks rule R folds }
function RuleBlockCount(R: Integer): Integer;
var
  G: TBigFolds;
  I: Integer;
  Rl: TFoldRule;
begin
  if not IsBig then
  begin
    Rl := CurFolds.Rules[R];
    if Rl.Kind = frLines then Exit(1);
    Exit(Length(FindFoldBlocks(Ed.Lines, Rl.BeginRe, Rl.EndRe)));
  end;
  G := ScannedBigFolds;
  Result := 0;
  for I := 0 to G.Count - 1 do
    if CurFolds.RuleOfFoldType(Pointer(G.Fold(I).Kind)) = R then Inc(Result);
end;

{ the first line of rule R's first block, or 0 }
function RuleFirstLine(R: Integer): Int64;
var
  G: TBigFolds;
  I: Integer;
  Rl: TFoldRule;
  B: TFoldBlocks;
begin
  Rl := CurFolds.Rules[R];
  if Rl.Kind = frLines then Exit(Int64(Rl.First) + 1);
  if not IsBig then
  begin
    B := FindFoldBlocks(Ed.Lines, Rl.BeginRe, Rl.EndRe);
    if Length(B) = 0 then Exit(0);
    Exit(B[0].First + 1);
  end;
  G := ScannedBigFolds;
  for I := 0 to G.Count - 1 do
    if CurFolds.RuleOfFoldType(Pointer(G.Fold(I).Kind)) = R then
      Exit(G.Fold(I).First);
  Result := 0;
end;

procedure FoldLines(L1, L2: Int64);
begin
  if IsBig then
  begin
    BigFolds;
    CurFolds.AddManual(L1 - 1, L2 - 1);
    CurBuffer.Big.Collapse(L1, L2, False);
    BigRefresh;
    Exit;
  end;
  CurFolds.AddManual(L1 - 1, L2 - 1);
  FoldView.FoldAtTextIndex(L1 - 1, -1, 1, False, 1);
  if (CurLine > L1) and (CurLine <= L2) then MoveTo(L1, 1);
end;

function FoldAt(Line: Int64): Boolean;
var
  CY: Integer;
begin
  if IsBig then Exit(BigFoldAt(Line));
  CY := FoldView.ExpandedLineForBlockAtLine(Line);
  Result := CY > 0;
  if not Result then Exit;
  FoldView.FoldAtTextIndex(CY - 1);
  if CurLine > CY then
  begin
    // the caret was inside: it goes to the fold's first line
    if FoldView.FoldedAtTextIndex[CurLine - 1] then MoveTo(CY, 1);
  end;
end;

function IsFoldedAt(Line: Int64): Boolean;
var
  I, N: Integer;
begin
  Result := False;
  if IsBig then
  begin
    // in the window: a gap hangs from the line (the window's edits are
    // not in the document's lines yet)
    if CurBuffer.ShowsLine(Line) then
    begin
      I := CurBuffer.GapAfter(CurBuffer.AbsToWin(Line));
      Exit((I >= 0) and CurBuffer.Gap(I).Header);
    end;
    Exit(CurBuffer.Big.IsCollapsed(Line));
  end;
  if CurBuffer.Folds = nil then Exit;
  N := FoldView.OpenFoldCount(Line - 1);
  for I := 0 to N - 1 do
    if FoldView.IsFoldedAtTextIndex(Line - 1, I) then Exit(True);
end;

function UnfoldAt(Line: Int64): Boolean;
begin
  if IsBig then Exit(BigUnfoldAt(Line));
  Result := IsFoldedAt(Line);
  if Result then FoldView.UnFoldAtTextIndex(Line - 1);
end;

function ToggleFoldAt(Line: Int64): Boolean;
begin
  if IsFoldedAt(Line) then
    Result := UnfoldAt(Line)
  else
    Result := FoldAt(Line);
end;

procedure FoldEverything;
begin
  if IsBig then
  begin
    ScannedBigFolds.CollapseAll;
    BigRefresh;
    Exit;
  end;
  FoldView.FoldAll(0);
  if FoldView.FoldedAtTextIndex[CurLine - 1] then
    MoveTo(FoldView.ExpandedLineForBlockAtLine(CurLine), 1);
end;

procedure UnfoldEverything;
begin
  if IsBig then
  begin
    BigFolds.ExpandAll;
    BigRefresh;
    Exit;
  end;
  FoldView.UnfoldAll;
end;

procedure EditFoldPatterns;
var
  FN: string;
begin
  FN := FoldPatternFile;
  if not FileExists(FN) then
  begin
    ForceDirectories(ExtractFilePath(FN));
    WriteFileText(FN, DefaultFoldPatterns);
  end;
  MainForm.OpenInWindow(MainForm.OpenBuffer(FN));
end;

{ ---- fold rules ---- }

{ the caret in a fold: onto the line the fold shows }
procedure CaretOutOfFolds;
var
  L: Integer;
begin
  // (a large file's window has no folded lines in it)
  if IsBig then Exit;
  L := CurLine;
  if (L < 1) or not FoldView.FoldedAtTextIndex[L - 1] then Exit;
  // up to the nearest line still shown
  while (L > 1) and FoldView.FoldedAtTextIndex[L - 1] do Dec(L);
  MoveTo(L, 1);
end;

{ stores the buffer's context now, so the rules outlive a crash }
procedure SaveRules;
begin
  if (Frm = nil) or (CurBuffer.FileName = '') then Exit;
  Frm.RememberPosition;
  try
    SaveFileContext(CurBuffer);
  except
    on E: Exception do Msg('Fold rules not saved: ' + E.Message);
  end;
end;

function ApplyFoldRules(Rule: Integer): Integer;
begin
  if IsBig then
  begin
    ScannedBigFolds;
    Result := CurBuffer.ApplyBigRuleStates(Rule);
    BigRefresh;
    Exit;
  end;
  Result := ApplyRuleStates(Ed, Rule);
  CaretOutOfFolds;
end;

function SetBufferFoldRules(const Rules: TFoldRules): string;
var
  St: string;
begin
  Result := '';
  if IsBig then
  begin
    BigFolds;
    try
      CurFolds.SetRules(Rules);
    except
      on E: Exception do Exit(E.Message);
    end;
    ApplyFoldRules;
    SaveRules;
    Exit;
  end;
  // the other folds stay as they are (reading the text again drops them)
  St := Ed.FoldState;
  try
    CurFolds.SetRules(Rules);
  except
    on E: Exception do Exit(E.Message);
  end;
  if St <> '' then
  try
    Ed.FoldState := St;
  except
  end;
  ApplyFoldRules;
  SaveRules;
end;

procedure SuggestForLines(L1, L2: Int64; KeepIndent, WholeLine: Boolean;
  out BeginRe, EndRe: string);
var
  Two: TStringList;
  A, Z: Int64;
begin
  L1 := Max(1, L1);
  L2 := Min(L2, LineCount);
  // the first and last lines with something on them (a large file's
  // window may hide the lines between: read only what is needed)
  A := L1;
  while (A < L2) and (A - L1 < 10000) and (Trim(LineText(A)) = '') do Inc(A);
  Z := L2;
  while (Z > A) and (L2 - Z < 10000) and (Trim(LineText(Z)) = '') do Dec(Z);
  Two := TStringList.Create;
  try
    Two.Add(LineText(A));
    Two.Add(LineText(Z));
    SuggestFoldRegex(Two, 0, 1, KeepIndent, WholeLine, BeginRe, EndRe);
  finally
    Two.Free;
  end;
end;

function AddRegexRuleFromLines(L1, L2: Int64; KeepIndent, WholeLine: Boolean;
  State: TFoldState): Integer;
var
  R: TFoldRule;
  B, E: string;
begin
  if L2 <= L1 then Fail('Mark at least two lines to make a fold rule.');
  SuggestForLines(L1, L2, KeepIndent, WholeLine, B, E);
  R := NewFoldRule(frRegex);
  R.BeginRe := B;
  R.EndRe := E;
  R.State := State;
  Result := CurFolds.AddRule(R);
  ApplyFoldRules(Result);
  SaveRules;
end;

type
  TRuleApplier = class
    function Apply(const Rules: TFoldRules): string;
  end;

function TRuleApplier.Apply(const Rules: TFoldRules): string;
begin
  Result := SetBufferFoldRules(Rules);
end;

{ FromBlock: start on a new rule for the marked block, when there is one
  (Strict: a block of one line is an error, not ignored) }
procedure RulesDialog(FromBlock, Strict: Boolean);
var
  L1, L2: Int64;
  A: TRuleApplier;
  N: Integer;
begin
  CurFolds;
  L1 := 0;
  L2 := 0;
  if FromBlock and (HasSelection or (MarkMode <> mmNone)) then
  begin
    BlockLines(L1, L2);
    if L2 <= L1 then
    begin
      if Strict then Fail('Mark at least two lines to make a fold rule from them.');
      L1 := 0;
      L2 := 0;
    end
    else
      SetMark(mmNone);
  end;
  A := TRuleApplier.Create;
  try
    if (L1 > 0) and IsBig then
    begin
      // the dialog reads the block from the window's lines
      L1 := CurBuffer.AbsToWin(L1);
      L2 := CurBuffer.AbsToWin(L2);
    end;
    if FoldRulesDialog('Fold Rules - ' + CurBuffer.DisplayName, CurFolds, Ed.Lines,
      L1 - 1, L2 - 1, @A.Apply) then
    begin
      N := CurFolds.RuleCount;
      if N = 1 then Msg('1 fold rule.') else Msg(Format('%d fold rules.', [N]));
    end;
  finally
    A.Free;
  end;
end;

{ ---- commands ---- }

procedure CmdFoldBlock;
var
  L1, L2: Int64;
begin
  CurFolds;
  if HasSelection or (MarkMode <> mmNone) then
  begin
    BlockLines(L1, L2);
    if L2 <= L1 then
    begin
      Err('Mark at least two lines to fold.');
      Exit;
    end;
    SetMark(mmNone);
    FoldLines(L1, L2);
    Msg(Format('Lines %d-%d folded (Remove Fold Region undoes the region).', [L1, L2]));
  end
  else if FoldAt(CurLine) then
    Msg('')
  else
    Err('No fold here. Mark lines to make one.');
end;

procedure CmdToggleFold;
begin
  if not ToggleFoldAt(CurLine) then Err('No fold here.');
end;

procedure CmdUnfold;
begin
  if not UnfoldAt(CurLine) then Err('Nothing folded on this line.');
end;

procedure CmdFoldAll;
begin
  FoldEverything;
end;

procedure CmdUnfoldAll;
begin
  UnfoldEverything;
end;

procedure CmdRemoveFold;
begin
  UnfoldAt(CurLine);
  if CurFolds.RemoveManualAt(CurLine - 1) then
    Msg('Fold region removed.')
  else
    Err('No marked fold region here (pattern folds come from Fold Patterns).');
end;

procedure CmdClearFolds;
begin
  CurFolds.ClearManual;
  Msg('Fold regions cleared.');
end;

procedure CmdFoldPatterns;
begin
  EditFoldPatterns;
  Msg('Fold patterns: save the file to apply them.');
end;

{ with a block marked, the dialog starts on a new rule for it }
procedure CmdFoldRules;
begin
  RulesDialog(True, False);
end;

procedure CmdFoldRuleAdd;
begin
  RulesDialog(True, True);
end;

procedure CmdFoldRuleRegex;
var
  L1, L2: Int64;
  I: Integer;
  R: TFoldRule;
begin
  CurFolds;
  if not (HasSelection or (MarkMode <> mmNone)) then
    Fail('Mark a block: its first and last lines make the rule.');
  BlockLines(L1, L2);
  SetMark(mmNone);
  I := AddRegexRuleFromLines(L1, L2, True, False, fsCollapsed);
  R := CurFolds.Rules[I];
  Msg(Format('Fold rule %d: %s .. %s (%d blocks)', [I + 1, R.BeginRe, R.EndRe,
    RuleBlockCount(I)]));
end;

procedure CmdFoldRulesApply;
var
  N: Integer;
begin
  if CurFolds.RuleCount = 0 then
    Fail('No fold rules for this file (Fold Rules makes them).');
  N := ApplyFoldRules;
  Msg(Format('Fold rules applied to %d block(s).', [N]));
end;

procedure CmdFoldRulesShow;
var
  H: TFoldHighlighter;
  Items: TStringList;
  I, Pick: Integer;
  R: TFoldRule;
  S: string;
  L: Int64;
begin
  H := CurFolds;
  if H.RuleCount = 0 then
    Fail('No fold rules for this file (Fold Rules makes them).');
  Items := TStringList.Create;
  try
    for I := 0 to H.RuleCount - 1 do
    begin
      R := H.Rules[I];
      if R.Kind = frRegex then
        S := Format('%d. regex  %s .. %s  (%d blocks)', [I + 1, R.BeginRe, R.EndRe,
          RuleBlockCount(I)])
      else
        S := Format('%d. lines  %d-%d', [I + 1, R.First + 1, R.Last + 1]);
      S := S + '  ' + FoldStateName(R.State);
      if R.Name <> '' then S := S + '  "' + R.Name + '"';
      Items.Add(S);
    end;
    Pick := MainForm.Choose('Fold rules (Enter goes to the first block)', Items, 0);
  finally
    Items.Free;
  end;
  if Pick < 0 then Exit;
  L := RuleFirstLine(Pick);
  if L <= 0 then Fail('That rule matches no block.');
  MoveTo(L, 1);
end;

initialization
  RegisterCommand('fold_block', @CmdFoldBlock, 'Fold the marked lines (a fold region you made), or the fold around the cursor.');
  RegisterCommand('collapse', @CmdFoldBlock, 'Fold the marked lines, or the fold around the cursor (same as fold_block).');
  RegisterCommand('toggle_fold', @CmdToggleFold, 'Fold or unfold at the cursor.');
  RegisterCommand('unfold', @CmdUnfold, 'Unfold the fold on the cursor line.');
  RegisterCommand('fold_all', @CmdFoldAll, 'Fold every fold.');
  RegisterCommand('unfold_all', @CmdUnfoldAll, 'Unfold everything.');
  RegisterCommand('remove_fold', @CmdRemoveFold, 'Remove the marked fold region around the cursor.');
  RegisterCommand('clear_folds', @CmdClearFolds, 'Remove every marked fold region in the buffer.');
  RegisterCommand('fold_patterns', @CmdFoldPatterns, 'Edit the regex pairs that make folds (per file type).');
  RegisterCommand('fold_rules', @CmdFoldRules, 'Show and edit this file''s fold rules (regex or line ranges; expanded, collapsed or hidden), with a regex tester.');
  RegisterCommand('fold_rule_add', @CmdFoldRuleAdd, 'Add a fold rule: the marked block (as lines, or a regex made from it), or a new regex rule.');
  RegisterCommand('fold_rule_regex', @CmdFoldRuleRegex, 'Make a regex fold rule from the marked block''s first and last lines and fold every block it matches.');
  RegisterCommand('fold_rules_apply', @CmdFoldRulesApply, 'Fold this window the way the file''s fold rules say.');
  RegisterCommand('fold_rules_show', @CmdFoldRulesShow, 'List this file''s fold rules; Enter goes to a rule''s first block.');
end.
