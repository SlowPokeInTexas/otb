unit commands;

{ The built-in command table: name -> Pascal procedure.

  Keys and menu items name commands. When one runs, a Lua command of the
  same name (commands/<name>.lua in a script directory, or one defined with
  app.define) wins, so users can replace any built-in; otherwise the
  built-in Pascal procedure runs. Lua can always reach a built-in directly
  as cmd.<name>(). }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils;

type
  TCommandProc = procedure;
  { whether a command can do anything now (menus gray it out when not) }
  TCommandCheck = function: Boolean;

procedure RegisterCommand(const Name: string; Proc: TCommandProc; const Help: string);
{ Check decides whether Name is enabled; without one it always is }
procedure RegisterCommandCheck(const Name: string; Check: TCommandCheck);
function CommandEnabled(const Name: string): Boolean;
function FindCommand(const Name: string): TCommandProc;
function CommandHelp(const Name: string): string;
procedure ListBuiltinCommands(List: TStrings);

implementation

type
  TCommandInfo = class
    Proc: TCommandProc;
    Help: string;
    Check: TCommandCheck;
  end;

var
  Table: TStringList = nil;

procedure RegisterCommand(const Name: string; Proc: TCommandProc; const Help: string);
var
  I: Integer;
  Info: TCommandInfo;
begin
  if Table = nil then
  begin
    Table := TStringList.Create;
    Table.Sorted := True;
    Table.OwnsObjects := True;
  end;
  I := Table.IndexOf(Name);
  if I >= 0 then
    Info := TCommandInfo(Table.Objects[I])
  else
  begin
    Info := TCommandInfo.Create;
    Table.AddObject(Name, Info);
  end;
  Info.Proc := Proc;
  Info.Help := Help;
end;

procedure RegisterCommandCheck(const Name: string; Check: TCommandCheck);
var
  I: Integer;
begin
  if Table = nil then Exit;
  I := Table.IndexOf(Name);
  if I >= 0 then TCommandInfo(Table.Objects[I]).Check := Check;
end;

function CommandEnabled(const Name: string): Boolean;
var
  I: Integer;
begin
  Result := True;
  if Table = nil then Exit;
  I := Table.IndexOf(Name);
  if (I >= 0) and Assigned(TCommandInfo(Table.Objects[I]).Check) then
    Result := TCommandInfo(Table.Objects[I]).Check();
end;

function FindCommand(const Name: string): TCommandProc;
var
  I: Integer;
begin
  Result := nil;
  if Table = nil then Exit;
  I := Table.IndexOf(Name);
  if I >= 0 then Result := TCommandInfo(Table.Objects[I]).Proc;
end;

function CommandHelp(const Name: string): string;
var
  I: Integer;
begin
  Result := '';
  if Table = nil then Exit;
  I := Table.IndexOf(Name);
  if I >= 0 then Result := TCommandInfo(Table.Objects[I]).Help;
end;

procedure ListBuiltinCommands(List: TStrings);
begin
  if Table <> nil then List.AddStrings(Table);
end;

finalization
  Table.Free;

end.
