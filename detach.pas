unit detach;

{ Started from a terminal, otb gives the terminal back at once, as gvim
  does: before the widgetset starts, the process forks, the parent exits,
  and the child runs on in a session of its own (so closing the terminal
  does not take otb with it), with its standard streams on /dev/null.

  It stays attached (in the foreground) with --wait or -f (for git's
  $EDITOR and the like: the caller waits until otb exits), with --run (scripts
  and tests read the exit), with OTB_NO_DETACH set, or when not started from
  a terminal at all (a desktop launcher). See StayAttached (instance.pas).

  This unit must come before Interfaces in the program's uses list: a fork
  after the widgetset has connected to the display is not safe. On Windows
  there is nothing to do; otb is built as a GUI application there. }

{$mode objfpc}{$H+}

interface

implementation

uses
  instance   // first: it may hand over to a running otb and exit
  {$IFDEF UNIX}, BaseUnix, termio{$ENDIF};

{$IFDEF UNIX}
procedure Detach;
var
  Pid: TPid;
  Fd: cint;
begin
  if StayAttached then Exit;
  // not from a terminal (a desktop launcher, a pipe): nothing to give back
  if (IsATTY(0) = 0) and (IsATTY(1) = 0) and (IsATTY(2) = 0) then Exit;
  Pid := fpFork;
  if Pid < 0 then Exit;          // no fork: just run in the foreground
  if Pid > 0 then fpExit(0);     // the parent: back to the shell
  fpSetSid;
  // the PChar form with a mode: the string overloads are inline but never
  // inlined (they call routines private to BaseUnix)
  Fd := fpOpen(PChar('/dev/null'), O_RDWR, 0);
  if Fd >= 0 then
  begin
    fpDup2(Fd, 0);
    fpDup2(Fd, 1);
    fpDup2(Fd, 2);
    if Fd > 2 then fpClose(Fd);
  end;
end;

initialization
  Detach;
{$ENDIF}
end.
