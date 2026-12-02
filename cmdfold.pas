unit cmdfold;

{ Folding commands (see folding.pas for where folds come from). They work
  on the active window, or a script's target (buf.with / win.with). Line
  numbers are 1-based.

  Fold rules (per file, kept in its context database): fold_rules opens
  the rules dialog (folddlg.pas), fold_rule_add opens it on a new rule for
  the marked block, fold_rule_regex adds a regex rule made from the marked
  block without the dialog, fold_rules_apply folds the window as the rules
  say, fold_rules_show lists them. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, SynEdit, SynEditFoldedView, commands, edcore, editorframe,
  buffers, folding, cmdbrief;

{ the buffer's fold points, or an error for a large file }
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
{ adds a regex rule made from lines L1..L2 (1-based) and applies it;
  returns its index }
function AddRegexRuleFromLines(L1, L2: Int64; KeepIndent, WholeLine: Boolean;
  State: TFoldState): Integer;

implementation

uses
  main, context, folddlg;

type
  TSynEditAccess = class(TSynEdit);

function FoldView: TSynEditFoldedView;
begin
  Result := TSynEditFoldedView(TSynEditAccess(Ed).FoldedTextBuffer);
end;

function CurFolds: TFoldHighlighter;
begin
  Result := CurBuffer.Folds;
  if Result = nil then
    Fail('No folding in a large file.');
end;

procedure FoldLines(L1, L2: Int64);
begin
  CurFolds.AddManual(L1 - 1, L2 - 1);
  FoldView.FoldAtTextIndex(L1 - 1, -1, 1, False, 1);
  if (CurLine > L1) and (CurLine <= L2) then MoveTo(L1, 1);
end;

function FoldAt(Line: Int64): Boolean;
var
  CY: Integer;
begin
  CurFolds;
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
  if CurBuffer.Folds = nil then Exit;
  N := FoldView.OpenFoldCount(Line - 1);
  for I := 0 to N - 1 do
    if FoldView.IsFoldedAtTextIndex(Line - 1, I) then Exit(True);
end;

function UnfoldAt(Line: Int64): Boolean;
begin
  CurFolds;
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
  CurFolds;
  FoldView.FoldAll(0);
  if FoldView.FoldedAtTextIndex[CurLine - 1] then
    MoveTo(FoldView.ExpandedLineForBlockAtLine(CurLine), 1);
end;

procedure UnfoldEverything;
begin
  CurFolds;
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
  CurFolds;
  Result := ApplyRuleStates(Ed, Rule);
  CaretOutOfFolds;
end;

function SetBufferFoldRules(const Rules: TFoldRules): string;
var
  St: string;
begin
  Result := '';
  CurFolds;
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

function AddRegexRuleFromLines(L1, L2: Int64; KeepIndent, WholeLine: Boolean;
  State: TFoldState): Integer;
var
  R: TFoldRule;
  B, E: string;
begin
  if L2 <= L1 then Fail('Mark at least two lines to make a fold rule.');
  SuggestFoldRegex(Ed.Lines, L1 - 1, L2 - 1, KeepIndent, WholeLine, B, E);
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
    Length(FindFoldBlocks(Ed.Lines, R.BeginRe, R.EndRe))]));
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
  B: TFoldBlocks;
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
          Length(FindFoldBlocks(Ed.Lines, R.BeginRe, R.EndRe))])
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
  R := H.Rules[Pick];
  if R.Kind = frLines then MoveTo(R.First + 1, 1)
  else
  begin
    B := FindFoldBlocks(Ed.Lines, R.BeginRe, R.EndRe);
    if Length(B) = 0 then Fail('That rule matches no block.');
    MoveTo(B[0].First + 1, 1);
  end;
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
