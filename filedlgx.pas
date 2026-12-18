unit filedlgx;

{ Extras for the GTK2 open-file dialog (TOpenDialog's GtkFileChooserDialog):

  - a "Path:" entry at the bottom, for a path copied elsewhere. Enter (or
    the Open Path button) opens it: a folder is browsed to, a file is the
    dialog's answer. Relative paths are taken from the folder shown;
    "~/" and file:// URIs work, and so do quotes around the path.
  - optionally (splitting a window) a list of the buffers already open,
    in the lower half of the file area. Selecting one puts its path in the
    entry; a double click or Enter opens it.

  Attach to a dialog before Execute; after Execute, Chosen is the path the
  extras gave ('' when the dialog itself answered or was cancelled). Other
  widgetsets: Attach does nothing (their native dialogs have a name box). }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Dialogs;

type
  TFileDialogExtras = class
  private
    FDialog: TOpenDialog;
    FMustExist: Boolean;
    FBuffers: TStringList;    // full paths of open buffers
    FChosen: string;
    FEntry: Pointer;          // PGtkEntry
    FNote: Pointer;           // PGtkLabel
    FPaned: Pointer;          // PGtkPaned
    FPanedSized: Boolean;
    procedure DialogShow(Sender: TObject);
    procedure Build;
  public
    constructor Create;
    destructor Destroy; override;
    { ABuffers: the open buffers' file names, or nil for no buffer pane }
    procedure Attach(D: TOpenDialog; AMustExist: Boolean; ABuffers: TStrings);
    { the entry's text gave a path: a folder is browsed to (False), a file
      ends the dialog (True); a bad path says so under the entry }
    function UsePath(const AText: string): Boolean;
    property Chosen: string read FChosen;
  end;

{ the path in a pasted text: quotes, file:// and ~/ handled; relative to Base }
function CleanPastedPath(const AText, Base: string): string;

implementation

uses
  StrUtils, URIParser, LazFileUtils
  {$IFDEF LCLGTK2}, glib2, gtk2{$ENDIF};

function CleanPastedPath(const AText, Base: string): string;
var
  S, FN: string;
  P: Integer;
begin
  S := Trim(AText);
  P := Pos(#10, S);
  if P > 0 then S := Trim(Copy(S, 1, P - 1));   // the first of several lines
  if (Length(S) >= 2) and (S[1] in ['"', '''']) and (S[Length(S)] = S[1]) then
    S := Copy(S, 2, Length(S) - 2);
  if AnsiStartsText('file://', S) and URIToFilename(S, FN) then S := FN;
  if S = '' then Exit('');
  if (S = '~') or AnsiStartsStr('~/', S) then
    S := ExcludeTrailingPathDelimiter(GetUserDir) + Copy(S, 2, MaxInt);
  if not FilenameIsAbsolute(S) and (Base <> '') then
    S := IncludeTrailingPathDelimiter(Base) + S;
  Result := ExpandFileName(S);
end;

constructor TFileDialogExtras.Create;
begin
  inherited Create;
  FBuffers := TStringList.Create;
end;

destructor TFileDialogExtras.Destroy;
begin
  FBuffers.Free;
  inherited Destroy;
end;

procedure TFileDialogExtras.Attach(D: TOpenDialog; AMustExist: Boolean; ABuffers: TStrings);
begin
  FDialog := D;
  FMustExist := AMustExist;
  FBuffers.Clear;
  if ABuffers <> nil then
  begin
    FBuffers.Assign(ABuffers);
    if FBuffers.Count = 0 then FBuffers.Add('');   // pane shown, empty
  end;
  {$IFDEF LCLGTK2}
  D.OnShow := @DialogShow;
  {$ENDIF}
end;

procedure TFileDialogExtras.DialogShow(Sender: TObject);
begin
  // called once, when GTK realizes the dialog (its Handle is the dialog)
  if FEntry = nil then Build;
end;

{$IFDEF LCLGTK2}

// GTK 2.12; FPC's gtk2 unit leaves it out
procedure gtk_widget_set_tooltip_text(W: PGtkWidget; Text: PChar); cdecl; external gtklib;

function CurrentFolder(Chooser: Pointer): string;
var
  P: PGChar;
begin
  Result := '';
  P := gtk_file_chooser_get_current_folder(PGtkFileChooser(Chooser));
  if P <> nil then
  begin
    Result := P;
    g_free(P);
  end;
end;

procedure SetNote(X: TFileDialogExtras; const S: string);
begin
  gtk_label_set_text(PGtkLabel(X.FNote), PChar(S));
end;

function TFileDialogExtras.UsePath(const AText: string): Boolean;
var
  Path: string;
begin
  Result := False;
  Path := CleanPastedPath(AText, CurrentFolder(Pointer(FDialog.Handle)));
  if Path = '' then
  begin
    SetNote(Self, 'Paste or type a path, then press Enter.');
    Exit;
  end;
  if DirectoryExists(Path) then
  begin
    gtk_file_chooser_set_current_folder(PGtkFileChooser(Pointer(FDialog.Handle)), PChar(Path));
    gtk_entry_set_text(PGtkEntry(FEntry), '');
    SetNote(Self, '');
    Exit;
  end;
  if FMustExist and not FileExists(Path) then
  begin
    SetNote(Self, 'No such file: ' + Path);
    Exit;
  end;
  if not DirectoryExists(ExtractFileDir(Path)) then
  begin
    SetNote(Self, 'No such folder: ' + ExtractFileDir(Path));
    Exit;
  end;
  FChosen := Path;
  Result := True;
  // ends Execute; LCL reads it as Cancel, FileDialog then takes Chosen
  gtk_dialog_response(PGtkDialog(Pointer(FDialog.Handle)), GTK_RESPONSE_CANCEL);
end;

procedure EntryActivate({%H-}W: PGtkWidget; Data: gpointer); cdecl;
var
  X: TFileDialogExtras;
begin
  X := TFileDialogExtras(Data);
  X.UsePath(gtk_entry_get_text(PGtkEntry(X.FEntry)));
end;

procedure EntryChanged({%H-}W: PGtkWidget; Data: gpointer); cdecl;
begin
  SetNote(TFileDialogExtras(Data), '');
end;

procedure BufferSelected(Sel: PGtkTreeSelection; Data: gpointer); cdecl;
var
  X: TFileDialogExtras;
  Model: PGtkTreeModel;
  It: TGtkTreeIter;
  P: PGChar;
begin
  X := TFileDialogExtras(Data);
  if not gtk_tree_selection_get_selected(Sel, @Model, @It) then Exit;
  P := nil;
  gtk_tree_model_get(Model, @It, [2, @P, -1]);
  if P <> nil then
  begin
    gtk_entry_set_text(PGtkEntry(X.FEntry), P);
    g_free(P);
  end;
end;

procedure BufferActivated(View: PGtkTreeView; Path: PGtkTreePath;
  {%H-}Col: PGtkTreeViewColumn; Data: gpointer); cdecl;
var
  Model: PGtkTreeModel;
  It: TGtkTreeIter;
  P: PGChar;
  S: string;
begin
  Model := gtk_tree_view_get_model(View);
  if not gtk_tree_model_get_iter(Model, @It, Path) then Exit;
  P := nil;
  gtk_tree_model_get(Model, @It, [2, @P, -1]);
  if P = nil then Exit;
  S := P;
  g_free(P);
  TFileDialogExtras(Data).UsePath(S);
end;

{ the first time the pane has a size: split it in half }
procedure PanedAllocated(W: PGtkWidget; Alloc: PGtkAllocation; Data: gpointer); cdecl;
var
  X: TFileDialogExtras;
begin
  X := TFileDialogExtras(Data);
  if X.FPanedSized or (Alloc^.height < 40) then Exit;
  X.FPanedSized := True;
  gtk_paned_set_position(PGtkPaned(W), Alloc^.height div 2);
end;

function BufferPane(X: TFileDialogExtras): PGtkWidget;
var
  Store: PGtkListStore;
  View, Scroll, Box, Lbl: PGtkWidget;
  It: TGtkTreeIter;
  Col: PGtkTreeViewColumn;
  I: Integer;
  FN: string;
begin
  Store := gtk_list_store_new(3, [G_TYPE_STRING, G_TYPE_STRING, G_TYPE_STRING]);
  for I := 0 to X.FBuffers.Count - 1 do
  begin
    FN := X.FBuffers[I];
    if FN = '' then Continue;
    gtk_list_store_append(Store, @It);
    gtk_list_store_set(Store, @It, [0, PChar(ExtractFileName(FN)),
      1, PChar(ExtractFileDir(FN)), 2, PChar(FN), -1]);
  end;
  View := gtk_tree_view_new_with_model(PGtkTreeModel(Store));
  g_object_unref(Store);
  Col := gtk_tree_view_column_new_with_attributes('Name', gtk_cell_renderer_text_new, ['text', 0, nil]);
  gtk_tree_view_column_set_resizable(Col, True);
  gtk_tree_view_column_set_sort_column_id(Col, 0);
  gtk_tree_view_append_column(PGtkTreeView(View), Col);
  Col := gtk_tree_view_column_new_with_attributes('Folder', gtk_cell_renderer_text_new, ['text', 1, nil]);
  gtk_tree_view_column_set_resizable(Col, True);
  gtk_tree_view_column_set_sort_column_id(Col, 1);
  gtk_tree_view_append_column(PGtkTreeView(View), Col);
  gtk_tree_view_set_search_column(PGtkTreeView(View), 0);
  g_signal_connect(gtk_tree_view_get_selection(PGtkTreeView(View)), 'changed',
    G_CALLBACK(@BufferSelected), X);
  g_signal_connect(View, 'row-activated', G_CALLBACK(@BufferActivated), X);

  Scroll := gtk_scrolled_window_new(nil, nil);
  gtk_scrolled_window_set_policy(PGtkScrolledWindow(Scroll), GTK_POLICY_AUTOMATIC, GTK_POLICY_AUTOMATIC);
  gtk_scrolled_window_set_shadow_type(PGtkScrolledWindow(Scroll), GTK_SHADOW_IN);
  gtk_container_add(PGtkContainer(Scroll), View);

  Box := gtk_vbox_new(False, 3);
  Lbl := gtk_label_new('Open buffers (double-click or Enter opens one):');
  gtk_misc_set_alignment(PGtkMisc(Lbl), 0, 0.5);
  gtk_box_pack_start(PGtkBox(Box), Lbl, False, False, 0);
  gtk_box_pack_start(PGtkBox(Box), Scroll, True, True, 0);
  gtk_container_set_border_width(PGtkContainer(Box), 4);
  Result := Box;
end;

procedure TFileDialogExtras.Build;
var
  Dlg, VBox, Chooser, Holder, Row, Lbl, Btn: PGtkWidget;
  Kids, K: PGList;
  I, At: Integer;
  Expand, Fill: gboolean;
  Pad: guint;
  Pack: TGtkPackType;
begin
  if not FDialog.HandleAllocated then Exit;
  Dlg := PGtkWidget(Pointer(FDialog.Handle));
  if not GTK_IS_DIALOG(Dlg) then Exit;
  VBox := PGtkDialog(Dlg)^.vbox;

  // the file area: the GtkFileChooserWidget in the dialog's box
  Chooser := nil;
  At := 0;
  I := 0;
  Kids := gtk_container_get_children(PGtkContainer(VBox));
  K := Kids;
  while K <> nil do
  begin
    if G_TYPE_CHECK_INSTANCE_TYPE(K^.data, gtk_file_chooser_widget_get_type) then
    begin
      Chooser := PGtkWidget(K^.data);
      At := I;
    end;
    Inc(I);
    K := K^.next;
  end;
  g_list_free(Kids);

  if Chooser = nil then Exit;   // not the GTK dialog we know: leave it alone

  // the file area moves into a box of ours, packed where it was, so the
  // path entry can go under it whatever way GTK packed the dialog
  gtk_box_query_child_packing(PGtkBox(VBox), Chooser, @Expand, @Fill, @Pad, @Pack);
  g_object_ref(Chooser);
  gtk_container_remove(PGtkContainer(VBox), Chooser);
  Holder := gtk_vbox_new(False, 0);
  gtk_box_pack_start(PGtkBox(VBox), Holder, True, True, 0);
  gtk_box_set_child_packing(PGtkBox(VBox), Holder, Expand, Fill, Pad, Pack);
  gtk_box_reorder_child(PGtkBox(VBox), Holder, At);

  if FBuffers.Count > 0 then
  begin
    // the file area is the top half of a pane, the open buffers the bottom
    FPaned := gtk_vpaned_new;
    gtk_paned_pack1(PGtkPaned(FPaned), Chooser, True, False);
    gtk_paned_pack2(PGtkPaned(FPaned), BufferPane(Self), True, False);
    gtk_box_pack_start(PGtkBox(Holder), FPaned, True, True, 0);
    g_signal_connect(FPaned, 'size-allocate', G_CALLBACK(@PanedAllocated), Self);
    gtk_window_set_default_size(PGtkWindow(Dlg), -1, 620);
  end
  else
    gtk_box_pack_start(PGtkBox(Holder), Chooser, True, True, 0);
  g_object_unref(Chooser);

  // the path entry, under the file area (above the buttons)
  Row := gtk_hbox_new(False, 6);
  gtk_container_set_border_width(PGtkContainer(Row), 4);
  Lbl := gtk_label_new_with_mnemonic('_Path:');
  gtk_box_pack_start(PGtkBox(Row), Lbl, False, False, 0);
  FEntry := gtk_entry_new;
  gtk_widget_set_tooltip_text(FEntry,
    'Paste a file or folder path here and press Enter. A folder is browsed to; a file is opened.');
  gtk_label_set_mnemonic_widget(PGtkLabel(Lbl), FEntry);
  gtk_box_pack_start(PGtkBox(Row), FEntry, True, True, 0);
  Btn := gtk_button_new_with_mnemonic('Open P_ath');
  gtk_box_pack_start(PGtkBox(Row), Btn, False, False, 0);
  g_signal_connect(FEntry, 'activate', G_CALLBACK(@EntryActivate), Self);
  g_signal_connect(FEntry, 'changed', G_CALLBACK(@EntryChanged), Self);
  g_signal_connect(Btn, 'clicked', G_CALLBACK(@EntryActivate), Self);
  gtk_box_pack_start(PGtkBox(Holder), Row, False, False, 0);

  FNote := gtk_label_new('');
  gtk_misc_set_alignment(PGtkMisc(FNote), 0, 0.5);
  gtk_box_pack_start(PGtkBox(Holder), FNote, False, False, 0);
  gtk_widget_show_all(Holder);
end;

{$ELSE}

function TFileDialogExtras.UsePath(const AText: string): Boolean;
begin
  Result := False;
end;

procedure TFileDialogExtras.Build;
begin
end;

{$ENDIF}

end.
