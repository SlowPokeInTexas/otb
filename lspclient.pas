unit lspclient;

{ A Language Server Protocol client's transport: starts a server process and
  talks JSON-RPC to it over stdin / stdout ("Content-Length" framed).

  Two threads per server read its stdout (the messages) and its stderr (a
  log, read so the server never blocks on a full pipe). They only queue
  what they read; everything else happens on the main thread: Poll takes
  the queued messages and hands them out, responses to the handler given
  with the request, notifications and the server's own requests to the
  OnNotification / OnServerRequest events. Writes go straight to the
  server's stdin.

  Plain FCL (TProcess, fpjson), so it works the same on Linux and Windows. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, SyncObjs, Process, fpjson, jsonparser;

type
  TLspServer = class;

  { Result is nil for a null result or an error (then Error is set); it
    belongs to the caller of the handler only for the duration of the call }
  TLspResponseEvent = procedure(Server: TLspServer; Result: TJSONData;
    const Error: string; Tag: PtrInt) of object;
  TLspNotifyEvent = procedure(Server: TLspServer; const Method: string;
    Params: TJSONData) of object;
  { a request from the server: return the result (it is sent, then freed;
    nil sends null); set Error to answer with an error instead }
  TLspServerRequestEvent = function(Server: TLspServer; const Method: string;
    Params: TJSONData; out Error: string): TJSONData of object;
  TLspLogEvent = procedure(Server: TLspServer; const Line: string) of object;

  TLspState = (lsNew, lsStarting, lsReady, lsFailed, lsStopped);

  { reads one of the server's output pipes into the server's queue }
  TLspReader = class(TThread)
  private
    FServer: TLspServer;
    FStream: TStream;
    FIsLog: Boolean;
  protected
    procedure Execute; override;
  public
    constructor Create(AServer: TLspServer; AStream: TStream; IsLog: Boolean);
  end;

  TLspPending = record
    Id: Integer;
    Handler: TLspResponseEvent;
    Tag: PtrInt;
    Method: string;
  end;

  TLspServer = class
  private
    FProc: TProcess;
    FOut, FErr: TLspReader;
    FLock: TCriticalSection;
    FQueue: TStringList;        // complete messages (JSON text), from FOut
    FLogQueue: TStringList;     // stderr lines, from FErr
    FNextId: Integer;
    FPending: array of TLspPending;
    FState: TLspState;
    FExited: Boolean;
    FError: string;
    FOnNotification: TLspNotifyEvent;
    FOnServerRequest: TLspServerRequestEvent;
    FOnLog: TLspLogEvent;
    procedure Send(Msg: TJSONObject);
    procedure HandleMessage(const Text: string);
    procedure QueueMessage(const Text: string);
    procedure QueueLog(const Line: string);
    procedure ReaderDone;
  public
    Name: string;               // for messages: the command's file name
    Command: string;
    Args: TStringList;
    Root: string;               // the project root (a directory)
    Tag: PtrInt;                // free for the owner
    constructor Create(const ACommand: string; const AArgs: array of string; const ARoot: string);
    destructor Destroy; override;
    { starts the process; False with Err if it cannot }
    function Start(out Err: string): Boolean;
    { sends a request; Params is taken over (nil: no params). Returns its id }
    function Request(const Method: string; Params: TJSONData;
      Handler: TLspResponseEvent; ATag: PtrInt = 0): Integer;
    procedure Notify(const Method: string; Params: TJSONData);
    { forgets the handler of a request (the response is then dropped) }
    procedure Cancel(Id: Integer);
    { hands out what the readers queued; call from the main thread }
    procedure Poll;
    { asks the server to shut down and exit, then ends the process }
    procedure Stop;
    function Running: Boolean;
    function PendingCount: Integer;
    property State: TLspState read FState write FState;
    property Error: string read FError write FError;
    property OnNotification: TLspNotifyEvent read FOnNotification write FOnNotification;
    property OnServerRequest: TLspServerRequestEvent read FOnServerRequest write FOnServerRequest;
    property OnLog: TLspLogEvent read FOnLog write FOnLog;
  end;

{ the path of Exe if it is on the PATH (or a path that exists), else '' }
function FindProgram(const Exe: string): string;

implementation

function FindProgram(const Exe: string): string;
begin
  if Exe = '' then Exit('');
  if (ExtractFilePath(Exe) <> '') then
  begin
    if FileExists(Exe) then Result := Exe else Result := '';
    Exit;
  end;
  Result := ExeSearch(Exe, GetEnvironmentVariable('PATH'));
  {$IFDEF WINDOWS}
  if Result = '' then Result := ExeSearch(Exe + '.exe', GetEnvironmentVariable('PATH'));
  if Result = '' then Result := ExeSearch(Exe + '.cmd', GetEnvironmentVariable('PATH'));
  {$ENDIF}
end;

{ TLspReader }

constructor TLspReader.Create(AServer: TLspServer; AStream: TStream; IsLog: Boolean);
begin
  FServer := AServer;
  FStream := AStream;
  FIsLog := IsLog;
  FreeOnTerminate := False;
  inherited Create(False);
end;

procedure TLspReader.Execute;
var
  Buf: array[0..65535] of Byte;
  Data: RawByteString;
  N, P, Len, I: Integer;
  Head, Line: string;
begin
  Data := '';
  while not Terminated do
  begin
    // blocks until the server writes; 0 once the pipe is closed (it exited)
    N := FStream.Read(Buf, SizeOf(Buf));
    if N <= 0 then Break;
    SetLength(Head, N);
    Move(Buf, Head[1], N);
    Data := Data + Head;
    if FIsLog then
    begin
      repeat
        P := Pos(#10, Data);
        if P = 0 then Break;
        Line := TrimRight(Copy(Data, 1, P - 1));
        Delete(Data, 1, P);
        if Line <> '' then FServer.QueueLog(Line);
      until False;
      Continue;
    end;
    // Content-Length: N \r\n (other headers) \r\n\r\n body
    repeat
      P := Pos(#13#10#13#10, Data);
      if P = 0 then Break;
      Head := LowerCase(Copy(Data, 1, P - 1));
      I := Pos('content-length:', Head);
      if I = 0 then
      begin
        Delete(Data, 1, P + 3);   // not a header we understand: skip it
        Continue;
      end;
      Line := Copy(Head, I + 15, MaxInt);
      I := Pos(#13, Line);
      if I > 0 then SetLength(Line, I - 1);
      Len := StrToIntDef(Trim(Line), -1);
      if Len < 0 then
      begin
        Delete(Data, 1, P + 3);
        Continue;
      end;
      if Length(Data) < P + 3 + Len then Break;   // the body is not all here yet
      FServer.QueueMessage(Copy(Data, P + 4, Len));
      Delete(Data, 1, P + 3 + Len);
    until False;
  end;
  if not FIsLog then FServer.ReaderDone;
end;

{ TLspServer }

constructor TLspServer.Create(const ACommand: string; const AArgs: array of string;
  const ARoot: string);
var
  S: string;
begin
  inherited Create;
  Command := ACommand;
  Name := ChangeFileExt(ExtractFileName(ACommand), '');
  Args := TStringList.Create;
  for S in AArgs do Args.Add(S);
  Root := ARoot;
  FLock := TCriticalSection.Create;
  FQueue := TStringList.Create;
  FLogQueue := TStringList.Create;
  FNextId := 1;
  FState := lsNew;
end;

destructor TLspServer.Destroy;
begin
  if FProc <> nil then
  begin
    if FProc.Running then FProc.Terminate(1);
    // the readers end when the pipes close
    if FOut <> nil then FOut.WaitFor;
    if FErr <> nil then FErr.WaitFor;
  end;
  FOut.Free;
  FErr.Free;
  FProc.Free;
  FQueue.Free;
  FLogQueue.Free;
  FLock.Free;
  Args.Free;
  inherited Destroy;
end;

function TLspServer.Start(out Err: string): Boolean;
var
  Exe: string;
begin
  Result := False;
  Err := '';
  Exe := FindProgram(Command);
  if Exe = '' then
  begin
    Err := Command + ' not found';
    Exit;
  end;
  FProc := TProcess.Create(nil);
  FProc.Executable := Exe;
  FProc.Parameters.Assign(Args);
  FProc.CurrentDirectory := Root;
  FProc.Options := [poUsePipes, poNoConsole];
  try
    FProc.Execute;
  except
    on E: Exception do
    begin
      Err := Command + ': ' + E.Message;
      FreeAndNil(FProc);
      Exit;
    end;
  end;
  FOut := TLspReader.Create(Self, FProc.Output, False);
  FErr := TLspReader.Create(Self, FProc.Stderr, True);
  FState := lsStarting;
  Result := True;
end;

function TLspServer.Running: Boolean;
begin
  Result := (FProc <> nil) and not FExited and FProc.Running;
end;

procedure TLspServer.QueueMessage(const Text: string);
begin
  FLock.Enter;
  try
    FQueue.Add(Text);
  finally
    FLock.Leave;
  end;
end;

procedure TLspServer.QueueLog(const Line: string);
begin
  FLock.Enter;
  try
    FLogQueue.Add(Line);
  finally
    FLock.Leave;
  end;
end;

procedure TLspServer.ReaderDone;
begin
  FLock.Enter;
  try
    FExited := True;
  finally
    FLock.Leave;
  end;
end;

procedure TLspServer.Send(Msg: TJSONObject);
var
  Body, Head: string;
begin
  try
    if (FProc = nil) or FExited then Exit;
    Msg.Add('jsonrpc', '2.0');
    Body := Msg.AsJSON;
    Head := 'Content-Length: ' + IntToStr(Length(Body)) + #13#10#13#10;
    try
      FProc.Input.Write(Head[1], Length(Head));
      FProc.Input.Write(Body[1], Length(Body));
    except
      // the server went away: the reader notices and Poll reports it
    end;
  finally
    Msg.Free;
  end;
end;

function TLspServer.Request(const Method: string; Params: TJSONData;
  Handler: TLspResponseEvent; ATag: PtrInt): Integer;
var
  M: TJSONObject;
  N: Integer;
begin
  Result := FNextId;
  Inc(FNextId);
  N := Length(FPending);
  SetLength(FPending, N + 1);
  FPending[N].Id := Result;
  FPending[N].Handler := Handler;
  FPending[N].Tag := ATag;
  FPending[N].Method := Method;
  M := TJSONObject.Create;
  M.Add('id', Result);
  M.Add('method', Method);
  if Params <> nil then M.Add('params', Params);
  Send(M);
end;

procedure TLspServer.Notify(const Method: string; Params: TJSONData);
var
  M: TJSONObject;
begin
  M := TJSONObject.Create;
  M.Add('method', Method);
  if Params <> nil then M.Add('params', Params);
  Send(M);
end;

procedure TLspServer.Cancel(Id: Integer);
var
  I: Integer;
begin
  for I := 0 to High(FPending) do
    if FPending[I].Id = Id then FPending[I].Handler := nil;
end;

function TLspServer.PendingCount: Integer;
begin
  Result := Length(FPending);
end;

procedure TLspServer.HandleMessage(const Text: string);
var
  D: TJSONData;
  M: TJSONObject;
  Id, I: Integer;
  P: TLspPending;
  R: TJSONData;
  Err, Method: string;
  Reply, E: TJSONObject;
begin
  try
    D := GetJSON(Text);
  except
    Exit;   // not JSON: ignore it
  end;
  try
    if not (D is TJSONObject) then Exit;
    M := TJSONObject(D);
    Method := M.Get('method', '');
    if (Method = '') and (M.Find('id') <> nil) then
    begin
      // a response to one of our requests
      Id := M.Get('id', -1);
      for I := 0 to High(FPending) do
        if FPending[I].Id = Id then
        begin
          P := FPending[I];
          Delete(FPending, I, 1);
          if Assigned(P.Handler) then
          begin
            Err := '';
            R := M.Find('result');
            if (M.Find('error') <> nil) and (M.Find('error') is TJSONObject) then
              Err := TJSONObject(M.Find('error')).Get('message', 'error');
            if (R <> nil) and (R.JSONType = jtNull) then R := nil;
            P.Handler(Self, R, Err, P.Tag);
          end;
          Break;
        end;
    end
    else if M.Find('id') <> nil then
    begin
      // the server asks us something: always answer
      Err := '';
      R := nil;
      if Assigned(FOnServerRequest) then
        R := FOnServerRequest(Self, Method, M.Find('params'), Err)
      else
        Err := 'unsupported';
      Reply := TJSONObject.Create;
      Reply.Add('id', M.Find('id').Clone);
      if Err <> '' then
      begin
        R.Free;
        E := TJSONObject.Create;
        E.Add('code', -32601);
        E.Add('message', Err);
        Reply.Add('error', E);
      end
      else if R <> nil then Reply.Add('result', R)
      else Reply.Add('result', TJSONNull.Create);
      Send(Reply);
    end
    else if Assigned(FOnNotification) then
      FOnNotification(Self, Method, M.Find('params'));
  finally
    D.Free;
  end;
end;

procedure TLspServer.Poll;
var
  Msgs, Logs: TStringList;
  I: Integer;
  Gone: Boolean;
begin
  Msgs := TStringList.Create;
  Logs := TStringList.Create;
  try
    FLock.Enter;
    try
      Msgs.Assign(FQueue);
      FQueue.Clear;
      Logs.Assign(FLogQueue);
      FLogQueue.Clear;
      Gone := FExited;
    finally
      FLock.Leave;
    end;
    if Assigned(FOnLog) then
      for I := 0 to Logs.Count - 1 do FOnLog(Self, Logs[I]);
    for I := 0 to Msgs.Count - 1 do HandleMessage(Msgs[I]);
    if Gone and (FState in [lsStarting, lsReady]) then
    begin
      if FState = lsStarting then FError := Name + ' exited while starting'
      else FError := Name + ' exited';
      FState := lsFailed;
      // nobody will answer now: tell the waiting handlers
      while Length(FPending) > 0 do
      begin
        if Assigned(FPending[0].Handler) then
          FPending[0].Handler(Self, nil, FError, FPending[0].Tag);
        Delete(FPending, 0, 1);
      end;
    end;
  finally
    Msgs.Free;
    Logs.Free;
  end;
end;

procedure TLspServer.Stop;
var
  T: QWord;
begin
  if FProc = nil then Exit;
  if Running and (FState = lsReady) then
  begin
    Request('shutdown', nil, nil);
    // a short wait for the answer, then exit (the server ends itself)
    T := GetTickCount64;
    while (GetTickCount64 - T < 1000) and (PendingCount > 0) and Running do
    begin
      Sleep(10);
      Poll;
    end;
    Notify('exit', nil);
    T := GetTickCount64;
    while (GetTickCount64 - T < 1000) and FProc.Running do Sleep(10);
  end;
  if FProc.Running then FProc.Terminate(1);
  FState := lsStopped;
end;

end.
