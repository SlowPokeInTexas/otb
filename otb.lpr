program otb;

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  {$IFDEF HASAMIGA}
  athreads,
  {$ENDIF}
  appenv,     // in an AppImage: child processes get the original environment
  instance,   // hands the files to a running otb: must come before detach
  detach,     // gives a terminal back at once: must come before Interfaces
  Interfaces, // this includes the LCL widgetset
  Forms, main, editorframe, buffers, winlayout, luahost, luaapi, lua54,
  keynames, largefile;

{$R *.res}

begin
  RequireDerivedFormResource:=True;
  Application.Title:='OTB';
  Application.Scaled:=True;
  {$PUSH}{$WARN 5044 OFF}
  Application.MainFormOnTaskbar:=True;
  {$POP}
  Application.Initialize;
  Application.CreateForm(TMainForm, MainForm);
  Application.Run;
end.
