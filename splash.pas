unit splash;

{ The start-up window: shown before the main window is made, it says which
  step of start-up is running (and, for a long one, what it is at), so a
  slow start is never a blank wait. Each step is timed; the times of the
  last start go to <config dir>/startup.log, and a slow start says in the
  status bar which step took the time.

  The splash is painted by pumping the widgetset's own messages only: the
  LCL's queue of async calls waits, since the main form is still being made
  while the steps run. }

{$mode objfpc}{$H+}

interface

{ shows the start-up window (after Application.Initialize) }
procedure ShowSplash;
{ a start-up step begins: shown and timed }
procedure SplashStep(const What: string);
{ what the running step is at (a directory, a file); shown at most every
  tenth of a second. Does nothing once the splash is gone, or off the main
  thread. }
procedure SplashDetail(const S: string);
{ keeps the window painted through a long step, with the seconds it has
  run so far (at most every tenth of a second; main thread only) }
procedure SplashPulse;
{ closes the start-up window and writes startup.log; returns '' or, when the
  start was slow, a line saying how long it took and what took the time }
function HideSplash: string;
{ True while the start-up window is up }
function SplashShowing: Boolean;

implementation

uses
  Classes, SysUtils, Forms, Controls, StdCtrls, ExtCtrls, Graphics,
  InterfaceBase, LCLType;

const
  {$I version.inc}
  SlowStart = 3000;   // ms: a start this long gets a status bar line
  DetailEvery = 100;  // ms between detail repaints

var
  Form: TForm = nil;
  StepLabel, DetailLabel: TLabel;
  StartTick, StepTick, DetailTick, PulseTick: QWord;
  CurStep: string = '';
  Times: TStringList = nil;   // "<ms>`t<step>" for the log

type
  TModalWatch = class
    { a dialog during start-up: the splash, on top, would hide it }
    procedure ModalBegin(Sender: TObject);
  end;

var
  Watch: TModalWatch = nil;

procedure TModalWatch.ModalBegin(Sender: TObject);
begin
  if Form <> nil then Form.Hide;
end;

procedure Pump;
var
  C: TLCLHandle;
begin
  if Form = nil then Exit;
  C := WidgetSet.BeginMessageProcess;
  try
    WidgetSet.AppProcessMessages;
  finally
    WidgetSet.EndMessageProcess(C);
  end;
end;

procedure EndStep;
var
  Now_: QWord;
begin
  if CurStep = '' then Exit;
  Now_ := GetTickCount64;
  Times.Add(Format('%6d ms  %s', [Now_ - StepTick, CurStep]));
  Times.Objects[Times.Count - 1] := TObject(PtrUInt(Now_ - StepTick));
  CurStep := '';
end;

procedure ShowSplash;
var
  P: TPanel;
  T: TLabel;
begin
  StartTick := GetTickCount64;
  StepTick := StartTick;
  Times := TStringList.Create;
  CurStep := 'Making the main window';
  try
    Form := TForm.CreateNew(nil);
    Form.BorderStyle := bsNone;
    // on top: otb started from a window in the background (a terminal, an
    // IDE) may not take the foreground, and the splash must still be seen
    Form.FormStyle := fsStayOnTop;
    Form.Position := poScreenCenter;
    Form.ShowInTaskBar := stAlways;
    Form.Caption := 'otb';
    Form.Width := Form.Scale96ToForm(440);
    Form.Height := Form.Scale96ToForm(150);
    Form.Color := clWindow;
    P := TPanel.Create(Form);
    P.Parent := Form;
    P.Align := alClient;
    P.BevelOuter := bvRaised;
    P.BevelInner := bvLowered;
    P.Color := clWindow;
    P.ParentColor := False;
    P.BorderSpacing.Around := 0;
    T := TLabel.Create(Form);
    T.Parent := P;
    T.Left := Form.Scale96ToForm(24);
    T.Top := Form.Scale96ToForm(20);
    T.Font.Height := -Form.Scale96ToForm(28);
    T.Font.Style := [fsBold];
    T.Font.Color := clWindowText;
    T.Caption := 'otb';
    with TLabel.Create(Form) do
    begin
      Parent := P;
      AnchorSideLeft.Control := T;
      AnchorSideLeft.Side := asrRight;
      BorderSpacing.Left := Form.Scale96ToForm(10);
      AnchorSideBottom.Control := T;
      AnchorSideBottom.Side := asrBottom;
      BorderSpacing.Bottom := Form.Scale96ToForm(5);
      Anchors := [akLeft, akBottom];
      Font.Color := clGrayText;
      Caption := OtbVersion;
    end;
    StepLabel := TLabel.Create(Form);
    StepLabel.Parent := P;
    StepLabel.Left := T.Left;
    StepLabel.Top := Form.Scale96ToForm(76);
    StepLabel.Font.Color := clWindowText;
    StepLabel.Caption := CurStep + '...';
    DetailLabel := TLabel.Create(Form);
    DetailLabel.Parent := P;
    DetailLabel.AutoSize := False;
    DetailLabel.Left := T.Left;
    DetailLabel.Top := Form.Scale96ToForm(100);
    DetailLabel.Width := Form.Width - 2 * T.Left;
    DetailLabel.Height := Form.Scale96ToForm(20);
    DetailLabel.Font.Color := clGrayText;
    DetailLabel.ShowAccelChar := False;
    DetailLabel.Caption := '';
    Watch := TModalWatch.Create;
    Application.AddOnModalBeginHandler(@Watch.ModalBegin);
    Form.Show;
    Form.Update;
    Pump;
  except
    FreeAndNil(Form);   // no splash is no reason not to start
  end;
end;

procedure SplashStep(const What: string);
begin
  if Times = nil then Exit;
  EndStep;
  CurStep := What;
  StepTick := GetTickCount64;
  if Form = nil then Exit;
  StepLabel.Caption := What + '...';
  DetailLabel.Caption := '';
  DetailTick := 0;
  Form.Update;
  Pump;
end;

procedure SplashDetail(const S: string);
var
  Now_: QWord;
begin
  if (Form = nil) or not Form.Visible or (GetCurrentThreadId <> MainThreadID) then Exit;
  Now_ := GetTickCount64;
  if Now_ - DetailTick < DetailEvery then Exit;
  DetailTick := Now_;
  DetailLabel.Caption := S;
  Form.Update;
  Pump;
end;

procedure SplashPulse;
var
  Now_: QWord;
begin
  if (Form = nil) or not Form.Visible or (GetCurrentThreadId <> MainThreadID) then Exit;
  Now_ := GetTickCount64;
  if Now_ - PulseTick < DetailEvery then Exit;
  PulseTick := Now_;
  if Now_ - StepTick >= 1000 then
    StepLabel.Caption := Format('%s... %d s', [CurStep, (Now_ - StepTick) div 1000]);
  Form.Update;
  Pump;
end;

function SplashShowing: Boolean;
begin
  Result := Form <> nil;
end;

function HideSplash: string;
var
  Total, Slowest: QWord;
  I: Integer;
  SlowName, FN: string;
begin
  Result := '';
  if Times = nil then Exit;
  EndStep;
  if Watch <> nil then Application.RemoveOnModalBeginHandler(@Watch.ModalBegin);
  FreeAndNil(Watch);
  FreeAndNil(Form);
  Total := GetTickCount64 - StartTick;
  Slowest := 0;
  SlowName := '';
  for I := 0 to Times.Count - 1 do
    if PtrUInt(Times.Objects[I]) > Slowest then
    begin
      Slowest := PtrUInt(Times.Objects[I]);
      SlowName := Copy(Times[I], Pos('ms  ', Times[I]) + 4, MaxInt);
    end;
  Times.Insert(0, Format('otb %s started %s in %d ms', [OtbVersion,
    FormatDateTime('yyyy-mm-dd hh:nn:ss', SysUtils.Now), Total]));
  FN := IncludeTrailingPathDelimiter(GetAppConfigDir(False)) + 'startup.log';
  try
    ForceDirectories(ExtractFileDir(FN));
    Times.SaveToFile(FN);
  except
  end;
  if (Total >= SlowStart) and (SlowName <> '') then
    Result := Format('Start-up took %.1f s; the longest step was %s (%.1f s). The times are in %s',
      [Total / 1000, LowerCase(SlowName[1]) + Copy(SlowName, 2, MaxInt),
       Slowest / 1000, FN]);
  FreeAndNil(Times);
end;

finalization
  FreeAndNil(Form);
  FreeAndNil(Watch);
  FreeAndNil(Times);
end.
