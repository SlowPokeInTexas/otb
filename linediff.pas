unit linediff;

{ The differences between two lists of lines, as hunks (Myers' algorithm).
  Used to reload a file that changed on disk by editing only the lines that
  differ, so cursors, bookmarks and folds elsewhere stay on their text. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math;

type
  { 0-based; OldCount lines at OldStart became NewCount lines at NewStart }
  TLineHunk = record
    OldStart, OldCount, NewStart, NewCount: Integer;
  end;
  TLineHunks = array of TLineHunk;

  TLineFunc = function(I: Integer): string of object;

function DiffLines(OldLine: TLineFunc; OldCount: Integer; NewLines: TStrings): TLineHunks;
{ where 1-based old line L is now }
function MapLine(const H: TLineHunks; L: Int64): Int64;

implementation

const
  MaxDiff = 1000;   // more differing lines than this: one hunk for them all

function DiffLines(OldLine: TLineFunc; OldCount: Integer; NewLines: TStrings): TLineHunks;
var
  P, N, M, D, K, X, Y, PX, PK, Off, Limit, I, J, Cnt: Integer;
  V: array of Integer;
  Trace: array of array of Integer;
  Del, Ins: array of Boolean;
  Found: Boolean;

  procedure Add(AOld, AOldN, ANew, ANewN: Integer);
  begin
    if Cnt >= Length(Result) then SetLength(Result, Max(8, Cnt * 2));
    Result[Cnt].OldStart := AOld;
    Result[Cnt].OldCount := AOldN;
    Result[Cnt].NewStart := ANew;
    Result[Cnt].NewCount := ANewN;
    Inc(Cnt);
  end;

begin
  Result := nil;
  Cnt := 0;
  N := OldCount;
  M := NewLines.Count;
  P := 0;
  while (P < N) and (P < M) and (OldLine(P) = NewLines[P]) do Inc(P);
  while (N > P) and (M > P) and (OldLine(N - 1) = NewLines[M - 1]) do
  begin
    Dec(N);
    Dec(M);
  end;
  Dec(N, P);
  Dec(M, P);
  if (N = 0) and (M = 0) then Exit;
  Found := False;
  D := 0;
  if (N > 0) and (M > 0) then
  begin
    Limit := Min(MaxDiff, N + M);
    Off := Limit + 1;
    SetLength(V, 2 * Limit + 3);
    SetLength(Trace, Limit + 1);
    for D := 0 to Limit do
    begin
      // V[-D-1 .. D+1] as the round before left it
      Trace[D] := Copy(V, Off - D - 1, 2 * D + 3);
      K := -D;
      while K <= D do
      begin
        if (K = -D) or ((K <> D) and (V[Off + K - 1] < V[Off + K + 1])) then
          X := V[Off + K + 1]
        else
          X := V[Off + K - 1] + 1;
        Y := X - K;
        while (X < N) and (Y >= 0) and (Y < M) and (OldLine(P + X) = NewLines[P + Y]) do
        begin
          Inc(X);
          Inc(Y);
        end;
        V[Off + K] := X;
        if (X >= N) and (Y >= M) then
        begin
          Found := True;
          Break;
        end;
        Inc(K, 2);
      end;
      if Found then Break;
    end;
  end;
  if not Found then
  begin
    Add(P, N, P, M);
    SetLength(Result, Cnt);
    Exit;
  end;
  // walk back, noting which lines went and which came
  SetLength(Del, N);
  SetLength(Ins, M);
  X := N;
  Y := M;
  for I := D downto 1 do
  begin
    K := X - Y;
    Off := I + 1;   // Trace[I] starts at diagonal -I-1
    if (K = -I) or ((K <> I) and (Trace[I][Off + K - 1] < Trace[I][Off + K + 1])) then
      PK := K + 1
    else
      PK := K - 1;
    PX := Trace[I][Off + PK];
    Y := PX - PK;
    if PK = K + 1 then Ins[Y] := True else Del[PX] := True;
    X := PX;
  end;
  I := 0;
  J := 0;
  while (I < N) or (J < M) do
    if ((I < N) and Del[I]) or ((J < M) and Ins[J]) then
    begin
      X := I;
      Y := J;
      while ((I < N) and Del[I]) or ((J < M) and Ins[J]) do
        if (I < N) and Del[I] then Inc(I) else Inc(J);
      Add(P + X, I - X, P + Y, J - Y);
    end
    else
    begin
      Inc(I);
      Inc(J);
    end;
  SetLength(Result, Cnt);
end;

function MapLine(const H: TLineHunks; L: Int64): Int64;
var
  I: Integer;
  Delta: Int64;
begin
  Dec(L);
  Delta := 0;
  for I := 0 to High(H) do
  begin
    if L < H[I].OldStart then Break;
    if L < Int64(H[I].OldStart) + H[I].OldCount then
      // on a changed line: the same place among the new ones
      Exit(1 + H[I].NewStart + Min(L - H[I].OldStart, Max(0, H[I].NewCount - 1)));
    Delta := Int64(H[I].NewStart) + H[I].NewCount - H[I].OldStart - H[I].OldCount;
  end;
  Result := L + Delta + 1;
end;

end.
