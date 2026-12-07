unit instance;

{ One otb for everything: started while another otb runs, otb hands the files
  on its command line to that one and exits.

  It starts an instance of its own with --Ni, when no otb runs (or none
  answers), and whenever it stays attached to its caller (--wait, --run...):
  the caller waits for this process, so it must do the editing. Only an otb
  started in the same directory takes the files: the directory is the
  editing session (its context and project pane), so a start in another one
  is a new instance, as with --Ni.

  This unit's initialization does the handing over, before the widgetset
  starts and before detach.pas forks; it must not use LCL units.

  Every instance listens, and the one last used gets the files. On Unix that
  is a socket per process, for one display, in a directory only the user can
  open; its time is the last use. A request is the file names, ended by the
  client closing its side; the answer says the files are taken. Without it
  in time the client opens the files itself, and the request is dropped when
  it is read at last, as the answer cannot be sent. On Windows it is a
  WM_COPYDATA message to a hidden window, the last used one topmost. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils;

{ otb was asked to stay in the foreground }
function StayAttached: Boolean;
{ the files named on the command line, with full paths }
procedure CommandLineFiles(List: TStrings);

{ listens for other starts of otb; False: it cannot }
function StartListening: Boolean;
procedure StopListening;
function Listening: Boolean;
{ this instance was used last }
procedure NoteInstanceUsed;
{ the next request, if one waits (its files, perhaps none, go in Files) }
function NextRequest(Files: TStrings): Boolean;

implementation

uses
  {$IFDEF UNIX}BaseUnix, Unix, Sockets,{$ENDIF}
  {$IFDEF WINDOWS}Windows, Messages,{$ENDIF}
  LazUTF8, LazFileUtils;

const
  Magic = 'OTB2';               // OTB1 had no directory: such an otb answers nothing
  Elsewhere = 'OTB2-elsewhere';  // the answer of an otb started in another directory
  AnswerTimeout = 5000;        // ms
  MaxRequest = 1024 * 1024;

function StayAttached: Boolean;
var
  I: Integer;
  S: string;
begin
  Result := SysUtils.GetEnvironmentVariable('OTB_NO_DETACH') <> '';
  for I := 1 to ParamCount do
  begin
    S := ParamStr(I);
    if (S = '--wait') or (S = '-f') or (S = '--foreground') or (S = '--run') then
      Result := True;
  end;
end;

procedure CommandLineFiles(List: TStrings);
var
  I: Integer;
  S: string;
begin
  for I := 1 to ParamCount do
  begin
    S := ParamStrUTF8(I);
    if (S = '') or (S[1] = '-') then Continue;
    if (I > 1) and (ParamStr(I - 1) = '--run') then Continue;
    List.Add(ExpandFileNameUTF8(S));
  end;
end;

function NewInstanceAsked: Boolean;
var
  I: Integer;
begin
  Result := StayAttached;
  for I := 1 to ParamCount do
    if SameText(ParamStr(I), '--Ni') then Result := True;
end;

{ the directory otb was started in (otb never changes it) }
function StartDir: string;
begin
  Result := ExcludeTrailingPathDelimiter(GetCurrentDir);
end;

{ Magic, the directory it was started in, then each name, all ended by #0 }
function EncodeRequest(Files: TStrings): RawByteString;
var
  I: Integer;
begin
  Result := Magic + #0 + StartDir + #0;
  for I := 0 to Files.Count - 1 do
    Result := Result + Files[I] + #0;
end;

function DecodeRequest(const Data: RawByteString; out Dir: string; Files: TStrings): Boolean;
var
  P, Q: Integer;
begin
  Result := False;
  Dir := '';
  if (Copy(Data, 1, Length(Magic) + 1) <> Magic + #0) or
    (Data[Length(Data)] <> #0) then Exit;
  P := Length(Magic) + 2;
  Q := P;
  while Data[Q] <> #0 do Inc(Q);
  Dir := Copy(Data, P, Q - P);
  P := Q + 1;
  while P <= Length(Data) do
  begin
    Q := P;
    while Data[Q] <> #0 do Inc(Q);
    if Q > P then Files.Add(Copy(Data, P, Q - P));
    P := Q + 1;
  end;
  Result := True;
end;

{ the request comes from a start in this otb's directory }
function SameDir(const Dir: string): Boolean;
begin
  Result := SameFileName(ExcludeTrailingPathDelimiter(Dir), StartDir);
end;

{$IFDEF UNIX}

const
  {$IFDEF LINUX}
  SendFlags = MSG_NOSIGNAL;
  {$ELSE}
  SendFlags = 0;
  {$ENDIF}
  {$IFDEF DARWIN}
  SO_NOSIGPIPE = $1022;
  {$ENDIF}

var
  ListenFd: cint = -1;
  ListenPath: string = '';

{ where the sockets are: the user's own directory ('' : there is none safe) }
function SocketDir: string;
var
  St: BaseUnix.TStat;
begin
  Result := SysUtils.GetEnvironmentVariable('XDG_RUNTIME_DIR');
  if Result = '' then
  begin
    Result := ExcludeTrailingPathDelimiter(GetTempDir(False)) + '/otb-' + IntToStr(fpGetUid);
    fpMkdir(Result, &700);
  end;
  // not a link, the user's, and closed to everyone else
  if (fpLStat(Result, St) <> 0) or not fpS_ISDIR(St.st_mode) or
    (St.st_uid <> fpGetUid) or ((St.st_mode and &077) <> 0) then
    Result := '';
end;

{ one display's instances: a window elsewhere would not be seen }
function SocketPrefix: string;
var
  D: string;
  I: Integer;
begin
  D := SysUtils.GetEnvironmentVariable('DISPLAY');
  I := Length(D);
  if (I > 2) and (Copy(D, I - 1, 2) = '.0') then SetLength(D, I - 2);
  for I := 1 to Length(D) do
    if not (D[I] in ['0'..'9', 'a'..'z', 'A'..'Z']) then D[I] := '_';
  Result := 'otb-' + Copy(D, 1, 30) + '-';
end;

function UnixAddress(const Path: string; out Addr: TUnixSockAddr; out Len: LongInt): Boolean;
begin
  FillChar(Addr, SizeOf(Addr), 0);
  Len := 0;
  Result := Length(Path) < SizeOf(Addr.path);
  if not Result then Exit;
  // what Str2UnixSockAddr (deprecated) did: family, path, NUL
  Addr.family := AF_UNIX;
  if Path <> '' then Move(Path[1], Addr.path, Length(Path));
  Addr.path[Length(Path)] := #0;
  Len := SizeOf(Addr.family) + Length(Path) + 1;
end;

procedure SetTimeouts(Fd: cint; Ms: Integer);
var
  TV: TTimeVal;
  {$IFDEF DARWIN}On1: cint;{$ENDIF}
begin
  TV.tv_sec := Ms div 1000;
  TV.tv_usec := (Ms mod 1000) * 1000;
  fpSetSockOpt(Fd, SOL_SOCKET, SO_RCVTIMEO, @TV, SizeOf(TV));
  fpSetSockOpt(Fd, SOL_SOCKET, SO_SNDTIMEO, @TV, SizeOf(TV));
  {$IFDEF DARWIN}
  On1 := 1;
  fpSetSockOpt(Fd, SOL_SOCKET, SO_NOSIGPIPE, @On1, SizeOf(On1));
  {$ENDIF}
end;

{ programs otb starts must not keep its sockets open }
procedure CloseOnExec(Fd: cint);
begin
  fpFcntl(Fd, F_SETFD, 1 { FD_CLOEXEC });
end;

function SendAll(Fd: cint; const Data: RawByteString): Boolean;
var
  P: Integer;
  N: ssize_t;
begin
  P := 1;
  while P <= Length(Data) do
  begin
    N := fpSend(Fd, @Data[P], Length(Data) - P + 1, SendFlags);
    if (N < 0) and (SocketError = ESysEINTR) then Continue;
    if N <= 0 then Exit(False);
    Inc(P, N);
  end;
  Result := True;
end;

{ reads until the other side closes; False: an error, or too much }
function ReceiveAll(Fd: cint; out Data: RawByteString): Boolean;
var
  Buf: array[0..4095] of Char;
  N: ssize_t;
  Part: RawByteString;
begin
  Data := '';
  repeat
    N := fpRecv(Fd, @Buf, SizeOf(Buf), 0);
    if (N < 0) and (SocketError = ESysEINTR) then Continue;
    if N < 0 then Exit(False);
    if N = 0 then Exit(True);
    SetString(Part, PChar(@Buf[0]), N);
    Data := Data + Part;
  until Length(Data) > MaxRequest;
  Result := False;
end;

function SendTo(const Path: string; const Request: RawByteString): Boolean;
var
  Fd: cint;
  Addr: TUnixSockAddr;
  Len: LongInt;
  Answer: RawByteString;
begin
  Result := False;
  if not UnixAddress(Path, Addr, Len) then Exit;
  Fd := fpSocket(AF_UNIX, SOCK_STREAM, 0);
  if Fd < 0 then Exit;
  try
    CloseOnExec(Fd);
    SetTimeouts(Fd, AnswerTimeout);
    if fpConnect(Fd, psockaddr(@Addr), Len) <> 0 then
    begin
      // nobody behind it: what a killed otb left
      if SocketError = ESysECONNREFUSED then fpUnlink(Path);
      Exit;
    end;
    Result := SendAll(Fd, Request) and (fpShutdown(Fd, 1) = 0) and
      ReceiveAll(Fd, Answer) and (Answer = Magic);
  finally
    fpClose(Fd);
  end;
end;

{ hands the request to the instance used last that answers }
function HandOver(const Request: RawByteString): Boolean;
var
  Dir, Path: string;
  R: TSearchRec;
  L: TStringList;
  St: BaseUnix.TStat;
  I: Integer;
begin
  Result := False;
  Dir := SocketDir;
  if Dir = '' then Exit;
  L := TStringList.Create;
  try
    if SysUtils.FindFirst(Dir + '/' + SocketPrefix + '*.sock', faAnyFile, R) = 0 then
    begin
      repeat
        Path := Dir + '/' + R.Name;
        if (fpLStat(Path, St) = 0) and fpS_ISSOCK(St.st_mode) then
          L.Add(Format('%.16d', [Int64(St.st_mtime)]) + Path);
      until SysUtils.FindNext(R) <> 0;
      SysUtils.FindClose(R);
    end;
    L.Sort;
    for I := L.Count - 1 downto 0 do
      if SendTo(Copy(L[I], 17, MaxInt), Request) then Exit(True);
  finally
    L.Free;
  end;
end;

function StartListening: Boolean;
var
  Addr: TUnixSockAddr;
  Len: LongInt;
  Dir: string;
begin
  if ListenFd >= 0 then Exit(True);
  Result := False;
  Dir := SocketDir;
  if Dir = '' then Exit;
  ListenPath := Dir + '/' + SocketPrefix + IntToStr(fpGetPid) + '.sock';
  if not UnixAddress(ListenPath, Addr, Len) then Exit;
  ListenFd := fpSocket(AF_UNIX, SOCK_STREAM, 0);
  if ListenFd < 0 then Exit;
  CloseOnExec(ListenFd);
  fpFcntl(ListenFd, F_SETFL, fpFcntl(ListenFd, F_GETFL) or O_NONBLOCK);
  fpUnlink(ListenPath);   // this process id's, so nobody's
  Result := (fpBind(ListenFd, psockaddr(@Addr), Len) = 0) and
    (fpListen(ListenFd, 16) = 0);
  if not Result then StopListening;
end;

procedure StopListening;
begin
  if ListenFd < 0 then Exit;
  fpClose(ListenFd);
  ListenFd := -1;
  fpUnlink(ListenPath);
end;

function Listening: Boolean;
begin
  Result := ListenFd >= 0;
end;

procedure NoteInstanceUsed;
begin
  if ListenFd >= 0 then fpUtime(ListenPath, nil);
end;

function NextRequest(Files: TStrings): Boolean;
var
  Fd: cint;
  Data: RawByteString;
  Dir: string;
begin
  Result := False;
  if ListenFd < 0 then Exit;
  repeat
    Files.Clear;
    Fd := fpAccept(ListenFd, nil, nil);
    if Fd < 0 then Exit;
    try
      CloseOnExec(Fd);
      // BSD hands on the listener's mode
      fpFcntl(Fd, F_SETFL, fpFcntl(Fd, F_GETFL) and not O_NONBLOCK);
      SetTimeouts(Fd, 500);
      // no answer possible: the client gave up and opened the files itself
      Result := ReceiveAll(Fd, Data) and DecodeRequest(Data, Dir, Files);
      // started in another directory: it goes on to another otb, or a new one
      if Result and not SameDir(Dir) then
      begin
        SendAll(Fd, Elsewhere);
        Result := False;
      end;
      Result := Result and SendAll(Fd, Magic);
    finally
      fpClose(Fd);
    end;
  until Result;
end;

{$ENDIF}
{$IFDEF WINDOWS}

const
  WindowClass: PWideChar = 'OtbInstanceWindow';
  CopyDataId = $4F544231;

var
  Wnd: HWND = 0;
  Requests: TStringList = nil;   // encoded; #0 kept

// not in FPC's Windows unit
function AllowSetForegroundWindow(Pid: DWORD): BOOL; stdcall; external 'user32.dll';

function InstanceWndProc(H: HWND; Msg: UINT; W: WPARAM; L: LPARAM): LRESULT; stdcall;
var
  C: PCopyDataStruct;
  Data: RawByteString;
  Dir: string;
  Files: TStringList;
begin
  Result := 0;
  if Msg = WM_COPYDATA then
  begin
    C := PCopyDataStruct(L);
    if (Requests = nil) or (C^.dwData <> CopyDataId) or (C^.cbData = 0) or
      (C^.cbData > MaxRequest) then Exit;
    SetString(Data, PAnsiChar(C^.lpData), C^.cbData);
    // started in another directory: the sender goes on to another otb
    Files := TStringList.Create;
    try
      if not DecodeRequest(Data, Dir, Files) or not SameDir(Dir) then Exit;
    finally
      Files.Free;
    end;
    Requests.Add(Data);
    Result := 1;
  end
  else
    Result := DefWindowProcW(H, Msg, W, L);
end;

function HandOver(const Request: RawByteString): Boolean;
var
  H: HWND;
  Pid: DWORD;
  C: TCopyDataStruct;
  Answer: DWORD_PTR;
begin
  Result := False;
  C.dwData := CopyDataId;
  C.cbData := Length(Request);
  C.lpData := PAnsiChar(Request);
  H := 0;
  repeat
    H := FindWindowExW(0, H, WindowClass, nil);
    if H = 0 then Exit;
    // this process may take the foreground; let that one do it instead
    Pid := 0;
    GetWindowThreadProcessId(H, @Pid);
    AllowSetForegroundWindow(Pid);
    Answer := 0;
    Result := (SendMessageTimeoutW(H, WM_COPYDATA, 0, LPARAM(@C),
      SMTO_ABORTIFHUNG, AnswerTimeout, @Answer) <> 0) and (Answer = 1);
  until Result;
end;

function StartListening: Boolean;
var
  C: TWndClassW;
begin
  if Wnd <> 0 then Exit(True);
  FillChar(C, SizeOf(C), 0);
  C.lpfnWndProc := @InstanceWndProc;
  C.hInstance := HInstance;
  C.lpszClassName := WindowClass;
  Windows.RegisterClassW(C);   // fails harmlessly the second time
  if Requests = nil then Requests := TStringList.Create;
  Wnd := CreateWindowExW(WS_EX_TOOLWINDOW, WindowClass, nil, WS_POPUP,
    0, 0, 0, 0, 0, 0, HInstance, nil);
  Result := Wnd <> 0;
end;

procedure StopListening;
begin
  if Wnd <> 0 then DestroyWindow(Wnd);
  Wnd := 0;
end;

function Listening: Boolean;
begin
  Result := Wnd <> 0;
end;

procedure NoteInstanceUsed;
begin
  // FindWindowEx goes from the top down
  if Wnd <> 0 then
    SetWindowPos(Wnd, HWND_TOP, 0, 0, 0, 0, SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE);
end;

function NextRequest(Files: TStrings): Boolean;
var
  Data: RawByteString;
  Dir: string;
begin
  Result := False;
  while not Result and (Requests <> nil) and (Requests.Count > 0) do
  begin
    Files.Clear;
    Data := Requests[0];
    Requests.Delete(0);
    Result := DecodeRequest(Data, Dir, Files);
  end;
end;

{$ENDIF}

procedure Start;
var
  Files: TStringList;
  Done: Boolean;
begin
  if NewInstanceAsked then Exit;
  Files := TStringList.Create;
  try
    CommandLineFiles(Files);
    Done := HandOver(EncodeRequest(Files));
  finally
    Files.Free;
  end;
  if Done then Halt(0);
end;

initialization
  Start;

finalization
  StopListening;
  {$IFDEF WINDOWS}
  FreeAndNil(Requests);
  {$ENDIF}
end.
