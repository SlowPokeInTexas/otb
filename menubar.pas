unit menubar;

{ The main menu bar. The default layout is built in (defaults.pas); scripts
  can replace it with app.set_menu. Every item names a command, so the menu
  is just another way to run commands, like a key binding.

  Brief owns the Alt+letter keys, so the top-level menus get no Alt+letter
  mnemonics. The keyboard reaches the menu through the "menu" command
  (Open), and inside an open menu the underlined letters work as usual.

  An item's shortcut text is the key currently bound to its command. It is
  only displayed: LCL never sees it as a TMenuItem.ShortCut, so it cannot
  get in the way of the keymap. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Forms, Menus, LCLType, LCLIntf
  {$IFDEF LCLGtk2}, glib2, gtk2{$ENDIF}
  {$IFDEF LCLWin32}, Windows{$ENDIF};

type
  TMenuCommandEvent = procedure(const Command, Caption: string) of object;
  TKeyForCommand = function(const Command: string): string of object;
  { the caption an item should have now; ACaption is the one it has }
  TCaptionForCommand = function(const Command, ACaption: string): string of object;
  TCommandAvailable = function(const Command: string): Boolean of object;

  { TOtbMenuBar }

  TOtbMenuBar = class
  private
    FForm: TCustomForm;
    FMenu: TMainMenu;
    FCommands: TStringList;   // item Tag -> command name
    FOnCommand: TMenuCommandEvent;
    FIsAvailable: TCommandAvailable;
    FCaptionFor: TCaptionForCommand;
    FKeyFor: TKeyForCommand;  // from the last ShowKeys
    procedure UpdateCaption(M: TMenuItem);
    procedure ItemClick(Sender: TObject);
    procedure SubmenuClick(Sender: TObject);
    function UpdateEnabledIn(Parent: TMenuItem): Boolean;
    function GetRoot: TMenuItem;
    procedure ShowKeysIn(Parent: TMenuItem; KeyFor: TKeyForCommand);
    procedure SetKeyText(Item: TMenuItem; const KeyName: string);
  public
    constructor Create(AForm: TCustomForm);
    destructor Destroy; override;
    procedure Clear;
    { Parent nil adds a top-level menu }
    function AddSubmenu(Parent: TMenuItem; const ACaption: string): TMenuItem;
    procedure AddItem(Parent: TMenuItem; const ACaption, ACommand: string);
    procedure AddSeparator(Parent: TMenuItem);
    { shows the menu bar on the form when it has any menus }
    procedure Attach;
    procedure ShowKeys(KeyFor: TKeyForCommand);
    { grays out the items whose command IsAvailable says no to (and menus
      with nothing available); also done whenever a menu opens }
    procedure UpdateEnabled;
    { opens the first menu for keyboard use }
    procedure Open;
    function IsEmpty: Boolean;
    { the command an item runs ('' for a submenu or separator) }
    function CommandOf(M: TMenuItem): string;
    property Root: TMenuItem read GetRoot;
    property OnCommand: TMenuCommandEvent read FOnCommand write FOnCommand;
    property IsAvailable: TCommandAvailable read FIsAvailable write FIsAvailable;
    { asked whenever the items are brought up to date }
    property CaptionFor: TCaptionForCommand read FCaptionFor write FCaptionFor;
  end;

implementation

{ TOtbMenuBar }

constructor TOtbMenuBar.Create(AForm: TCustomForm);
begin
  FForm := AForm;
  FMenu := TMainMenu.Create(AForm);
  FCommands := TStringList.Create;
  {$IFDEF LCLGtk2}
  // GTK opens a menu bar on F10, before the editor sees the key; F10 is a
  // Brief key. The "menu" command opens the menu instead.
  gtk_settings_set_string_property(gtk_settings_get_default,
    'gtk-menu-bar-accel', '', 'otb');
  {$ENDIF}
end;

destructor TOtbMenuBar.Destroy;
begin
  FCommands.Free;
  inherited Destroy;  // FMenu is owned by the form
end;

procedure TOtbMenuBar.Clear;
begin
  FMenu.Items.Clear;
  FCommands.Clear;
end;

function TOtbMenuBar.IsEmpty: Boolean;
begin
  Result := FMenu.Items.Count = 0;
end;

function TOtbMenuBar.AddSubmenu(Parent: TMenuItem; const ACaption: string): TMenuItem;
begin
  Result := TMenuItem.Create(FMenu);
  Result.Tag := -1;   // not a command
  Result.OnClick := @SubmenuClick;
  if Parent = nil then
  begin
    // no Alt+letter mnemonic on the menu bar: those keys belong to Brief
    Result.Caption := StringReplace(ACaption, '&', '', [rfReplaceAll]);
    FMenu.Items.Add(Result);
  end
  else
  begin
    Result.Caption := ACaption;
    Parent.Add(Result);
  end;
end;

procedure TOtbMenuBar.AddItem(Parent: TMenuItem; const ACaption, ACommand: string);
var
  M: TMenuItem;
begin
  M := TMenuItem.Create(FMenu);
  M.Caption := ACaption;
  M.Tag := FCommands.Add(ACommand);
  M.OnClick := @ItemClick;
  if Parent = nil then FMenu.Items.Add(M) else Parent.Add(M);
end;

procedure TOtbMenuBar.AddSeparator(Parent: TMenuItem);
var
  M: TMenuItem;
begin
  if Parent = nil then Exit;
  M := TMenuItem.Create(FMenu);
  M.Caption := cLineCaption;
  Parent.Add(M);
end;

procedure TOtbMenuBar.Attach;
begin
  if IsEmpty then
    FForm.Menu := nil
  else
    FForm.Menu := FMenu;
end;

function TOtbMenuBar.GetRoot: TMenuItem;
begin
  Result := FMenu.Items;
end;

function TOtbMenuBar.CommandOf(M: TMenuItem): string;
begin
  if (M.Count = 0) and Assigned(M.OnClick) and (M.Tag >= 0) and (M.Tag < FCommands.Count) then
    Result := FCommands[M.Tag]
  else
    Result := '';
end;

{ a menu is opening: bring its items up to date }
procedure TOtbMenuBar.SubmenuClick(Sender: TObject);
begin
  UpdateEnabledIn(TMenuItem(Sender));
end;

procedure TOtbMenuBar.UpdateCaption(M: TMenuItem);
var
  Old, KeyText, S: string;
  P: Integer;
begin
  if not Assigned(FCaptionFor) then Exit;
  Old := M.Caption;
  KeyText := '';
  P := Pos(#9, Old);   // the key, on Windows (see SetKeyText)
  if P > 0 then
  begin
    KeyText := Copy(Old, P, MaxInt);
    SetLength(Old, P - 1);
  end;
  S := FCaptionFor(FCommands[M.Tag], Old);
  if S = Old then Exit;
  M.Caption := S + KeyText;
  // GTK builds the item again for a new caption, without its key
  if Assigned(FKeyFor) then SetKeyText(M, FKeyFor(FCommands[M.Tag]));
end;

{ True when anything in Parent is available }
function TOtbMenuBar.UpdateEnabledIn(Parent: TMenuItem): Boolean;
var
  I: Integer;
  M: TMenuItem;
  E: Boolean;
begin
  Result := False;
  for I := 0 to Parent.Count - 1 do
  begin
    M := Parent.Items[I];
    if M.IsLine then Continue;
    if M.Count > 0 then
      E := UpdateEnabledIn(M)
    else if (M.Tag >= 0) and (M.Tag < FCommands.Count) then
    begin
      UpdateCaption(M);
      E := not Assigned(FIsAvailable) or FIsAvailable(FCommands[M.Tag]);
    end
    else
      E := True;
    if M.Enabled <> E then M.Enabled := E;
    if E then Result := True;
  end;
end;

procedure TOtbMenuBar.UpdateEnabled;
begin
  UpdateEnabledIn(FMenu.Items);
end;

procedure TOtbMenuBar.ItemClick(Sender: TObject);
var
  M: TMenuItem;
begin
  M := TMenuItem(Sender);
  if Assigned(FOnCommand) and (M.Tag >= 0) and (M.Tag < FCommands.Count) then
    FOnCommand(FCommands[M.Tag], StripHotkey(M.Caption));
end;

procedure TOtbMenuBar.SetKeyText(Item: TMenuItem; const KeyName: string);
{$IFDEF LCLGtk2}
var
  W, Box: PGtkWidget;
  Lbl: PGtkLabel;
begin
  // LCL builds each item as an hbox holding the caption label and, for a
  // TMenuItem.ShortCut, a right-aligned label (object data 'LCLShortCutLabel').
  // Fill in that label directly: a real ShortCut would let LCL handle the key
  // itself, ahead of the keymap.
  if not Item.HandleAllocated then Exit;
  W := {%H-}PGtkWidget(Item.Handle);
  Box := g_object_get_data(PGObject(W), 'LCLHBox');
  if Box = nil then Exit;
  Lbl := g_object_get_data(PGObject(W), 'LCLShortCutLabel');
  if KeyName = '' then
  begin
    if Lbl <> nil then
    begin
      gtk_widget_destroy(PGtkWidget(Lbl));
      g_object_set_data(PGObject(W), 'LCLShortCutLabel', nil);
    end;
    Exit;
  end;
  if Lbl = nil then
  begin
    Lbl := PGtkLabel(gtk_label_new(PChar(KeyName)));
    g_object_set_data(PGObject(W), 'LCLShortCutLabel', Lbl);
    gtk_container_add(GTK_CONTAINER(Box), PGtkWidget(Lbl));
    gtk_misc_set_alignment(GTK_MISC(Lbl), 1.0, 0.5);
    gtk_widget_show(PGtkWidget(Lbl));
  end
  else
    gtk_label_set_text(Lbl, PChar(KeyName));
end;
{$ELSE}
var
  S: string;
  P: Integer;
begin
  // Windows menus right-align whatever follows a tab
  S := Item.Caption;
  P := Pos(#9, S);
  if P > 0 then SetLength(S, P - 1);
  if KeyName <> '' then S := S + #9 + KeyName;
  if S <> Item.Caption then Item.Caption := S;
end;
{$ENDIF}

procedure TOtbMenuBar.ShowKeysIn(Parent: TMenuItem; KeyFor: TKeyForCommand);
var
  I: Integer;
  M: TMenuItem;
begin
  for I := 0 to Parent.Count - 1 do
  begin
    M := Parent.Items[I];
    if M.Count > 0 then
      ShowKeysIn(M, KeyFor)
    else if Assigned(M.OnClick) and (M.Tag >= 0) and (M.Tag < FCommands.Count) then
      SetKeyText(M, KeyFor(FCommands[M.Tag]));
  end;
end;

procedure TOtbMenuBar.ShowKeys(KeyFor: TKeyForCommand);
begin
  FKeyFor := KeyFor;
  if FForm.Menu = FMenu then
    ShowKeysIn(FMenu.Items, KeyFor);
end;

procedure TOtbMenuBar.Open;
begin
  if IsEmpty or (FForm.Menu <> FMenu) then Exit;
  {$IFDEF LCLGtk2}
  // what Alt+<mnemonic> would do: activate the menu bar and pop up the
  // first menu in keyboard mode
  if FMenu.Items[0].HandleAllocated then
    gtk_widget_mnemonic_activate({%H-}PGtkWidget(FMenu.Items[0].Handle), False);
  {$ENDIF}
  {$IFDEF LCLWin32}
  PostMessage(FForm.Handle, WM_SYSCOMMAND, SC_KEYMENU, 0);
  {$ENDIF}
end;

end.
