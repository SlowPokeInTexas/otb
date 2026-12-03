unit defaults;

{ Built-in defaults: the Brief keymap and the Multi-Edit style menu bar.
  The editor needs no script to run; init.lua (if a script directory has
  one) can change any of this with app.bind / app.unbind / app.set_menu. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Menus;

procedure LoadDefaultKeys;
procedure LoadDefaultMenu;
{ the Brief keymap in keymap file form (Key = command lines) }
function BriefKeymapText: string;

const
  { the Brief keymap's version: a saved copy of it (keymaps/brief.keys)
    records the version it was saved at ("@keys N"), and gets the keys
    added since, when their key is still free there }
  BriefKeysVersion = 4;
  { the keys added to the Brief keymap after copies of it could be saved:
    version, key, command, and the command the key had before ('' none: a
    new key). A key that still has that old command in a saved copy gets the
    new one; one the user changed is left alone. }
  AddedBriefKeys: array[0..11] of array[0..3] of string = (
    ('1', 'Ctrl+G', 'fold_rules', ''),
    ('1', 'Ctrl+Shift+G', 'fold_rule_add', ''),
    ('2', 'Ctrl+Alt+N', 'next_problem', ''),
    ('2', 'Ctrl+Alt+P', 'previous_problem', ''),
    ('2', 'Alt+F12', 'problem_list', ''),
    ('3', 'Ctrl+[', 'match_open_brace', ''),
    ('3', 'Ctrl+Shift+[', 'match_open_brace', ''),
    ('3', 'Ctrl+]', 'match_close_brace', ''),
    ('3', 'Ctrl+Shift+]', 'match_close_brace', ''),
    ('3', 'Alt+T', 'complete_word', 'translate_forward'),
    // Ctrl+G goes to a line; the fold rules move to Ctrl+Alt+G (in this
    // order: a copy where fold_rules lost Ctrl+G then gets the new key)
    ('4', 'Ctrl+G', 'goto_line', 'fold_rules'),
    ('4', 'Ctrl+Alt+G', 'fold_rules', ''));

implementation

uses
  main;

const
  DefaultKeys: array[0..112] of array[0..1] of string = (
    // cursor movement
    ('Left', 'left'), ('Right', 'right'), ('Up', 'up'), ('Down', 'down'),
    ('Home', 'home'), ('End', 'end_key'), ('PgUp', 'page_up'), ('PgDn', 'page_down'),
    ('Ctrl+PgUp', 'top_of_buffer'), ('Ctrl+PgDn', 'end_of_buffer'),
    ('Ctrl+Home', 'top_of_window'), ('Ctrl+End', 'end_of_window'),
    ('Ctrl+Left', 'word_left'), ('Ctrl+Right', 'word_right'), ('Alt+G', 'goto_line'), ('Ctrl+G', 'goto_line'),
    // scrolling
    ('Ctrl+D', 'scroll_down'), ('Ctrl+E', 'scroll_up'), ('Ctrl+T', 'line_to_top'),
    // blocks: Ctrl+[ and Ctrl+{ to the opening brace, Ctrl+] and Ctrl+} to the closing one
    ('Ctrl+[', 'match_open_brace'), ('Ctrl+Shift+[', 'match_open_brace'),
    ('Ctrl+]', 'match_close_brace'), ('Ctrl+Shift+]', 'match_close_brace'),
    ('Ctrl+B', 'line_to_bottom'), ('Ctrl+C', 'center_line'),
    // editing
    ('Enter', 'enter'), ('Ctrl+Enter', 'open_line'), ('Tab', 'tab'),
    ('Shift+Tab', 'back_tab'), ('Backspace', 'backspace'),
    ('Shift+Backspace', 'backspace'), ('Del', 'delete'), ('Alt+D', 'delete_line'),
    ('Alt+K', 'delete_to_eol'), ('Ctrl+K', 'delete_to_bol'),
    ('Ctrl+Backspace', 'delete_prev_word'), ('Alt+Backspace', 'delete_next_word'),
    ('Alt+I', 'toggle_insert'), ('Alt+Q', 'quote'), ('Alt+U', 'undo'), ('KP*', 'undo'),
    ('Ctrl+U', 'redo'), ('Ctrl+R', 'repeat_command'), ('Esc', 'escape'),
    // marking and the scrap
    ('Alt+M', 'mark'), ('Alt+A', 'mark_noninclusive'), ('Alt+L', 'mark_line'),
    ('Alt+C', 'mark_column'), ('KP+', 'copy'), ('KP-', 'cut'), ('Ins', 'paste'),
    ('Ctrl+Ins', 'copy'), ('Shift+Del', 'cut'), ('Shift+Ins', 'paste_clipboard'),
    ('Ctrl+V', 'paste_special'),
    // search and translate
    ('Alt+S', 'search_forward'), ('F5', 'search_forward'), ('Alt+F5', 'search_backward'),
    ('Shift+F5', 'search_again'), ('Ctrl+F5', 'toggle_case'), ('Ctrl+F6', 'toggle_regex'),
    ('Alt+T', 'complete_word'), ('F6', 'translate_forward'),
    ('Alt+F6', 'translate_backward'), ('Shift+F6', 'translate_again'),
    // bookmarks
    ('Alt+0', 'drop_bookmark'), ('Alt+1', 'drop_bookmark'), ('Alt+2', 'drop_bookmark'),
    ('Alt+3', 'drop_bookmark'), ('Alt+4', 'drop_bookmark'), ('Alt+5', 'drop_bookmark'),
    ('Alt+6', 'drop_bookmark'), ('Alt+7', 'drop_bookmark'), ('Alt+8', 'drop_bookmark'),
    ('Alt+9', 'drop_bookmark'), ('Alt+J', 'jump_bookmark'),
    // buffers and files
    ('Alt+E', 'edit_file'), ('Alt+R', 'read_file'), ('Alt+W', 'write_buffer'),
    ('Alt+O', 'change_output_file'), ('Alt+B', 'buffer_list'), ('Alt+N', 'next_buffer'),
    ('Alt+-', 'prev_buffer'), ('Ctrl+-', 'delete_buffer'), ('Alt+F', 'display_file_name'),
    // windows
    ('F1', 'change_window'), ('F2', 'resize_window'), ('Alt+F2', 'zoom_window'),
    ('F3', 'create_window'), ('F4', 'delete_window'),
    // macros
    ('F7', 'remember'), ('F8', 'playback'),
    // misc
    ('F9', 'reload_scripts'), ('F10', 'execute_command'), ('Alt+H', 'help'),
    ('Alt+V', 'version'),
    // language servers (lsp.pas): definition, references, back
    ('F12', 'goto_definition'), ('Shift+F12', 'find_references'), ('Alt+Left', 'go_back'),
    ('Alt+Right', 'go_forward'),
    // their problems (diagnostics.pas)
    ('Ctrl+Alt+N', 'next_problem'), ('Ctrl+Alt+P', 'previous_problem'),
    ('Alt+F12', 'problem_list'),
    ('Alt+Z', 'shell'), ('Alt+X', 'exit'),
    ('Ctrl+X', 'write_and_exit'), ('Shift+F10', 'menu'), ('Menu', 'menu'),
    // compiling (Brief)
    ('Alt+F10', 'compile'), ('Ctrl+N', 'next_error'), ('Ctrl+P', 'previous_error'),
    // fold rules (cmdfold.pas)
    ('Ctrl+Alt+G', 'fold_rules'), ('Ctrl+Shift+G', 'fold_rule_add')
  );

  { The menu, laid out like Multi-Edit 2008's (Brief keymap). Two spaces of
    indent per level; "Caption|command" is an item, a line without "|" opens
    a submenu, "-" is a separator. }
  DefaultMenu =
    'File'#10 +
    '  &Open...|edit_file'#10 +
    '  &New|new_file'#10 +
    '  Open file &under cursor|open_file_under_cursor'#10 +
    '  &Load...|edit_file'#10 +
    '  Revert to saved|revert'#10 +
    '  Recen&tly Closed...|recently_closed'#10 +
    '  &Save|write_buffer'#10 +
    '  Save &As...|save_as'#10 +
    '  Save Cop&y As...|save_copy_as'#10 +
    '  Sa&ve All|save_all'#10 +
    '  Save &Block to Disk...|write_block'#10 +
    '  &Close|delete_buffer'#10 +
    '  Clos&e All|close_all'#10 +
    '  Propert&ies...|properties_dialog'#10 +
    '  -'#10 +
    '  &Merge...|read_file'#10 +
    '  Sen&d file...|send_file'#10 +
    '  -'#10 +
    '  &Print...|print'#10 +
    '  P&rint Setup...|print_setup'#10 +
    '  -'#10 +
    '  Session Mana&ger...|session_manager'#10 +
    '  Se&ttings'#10 +
    '    &All Settings...|settings'#10 +
    '    Find a Setti&ng...|settings_find'#10 +
    '    -'#10 +
    '    &Keyboard...|keymap_dialog'#10 +
    '    D&isplay'#10 +
    '      &Colors...|colors_dialog'#10 +
    '      &Fonts...|fonts_dialog'#10 +
    '    Window M&ode...|window_mode'#10 +
    '    -'#10 +
    '    Generate &Tags for New Directories|toggle_auto_tags'#10 +
    '    -'#10 +
    '    &Startup Script (init.lua)...|customize'#10 +
    '  Command S&hell|shell'#10 +
    '  E&xit|exit'#10 +
    'Edit'#10 +
    '  &Undo|undo'#10 +
    '  &Redo|redo'#10 +
    '  -'#10 +
    '  Cu&t|cut'#10 +
    '  &Copy|copy'#10 +
    '  &Append|append'#10 +
    '  Cut a&nd Append|cut_append'#10 +
    '  &Paste|paste'#10 +
    '  Paste &Special|paste_special'#10 +
    '  Paste &As...|paste_as'#10 +
    '  Sho&w Buffer|show_scrap'#10 +
    '  -'#10 +
    '  Bloc&k Operations'#10 +
    '    &Indent|indent_block'#10 +
    '    &Undent|undent_block'#10 +
    '    De&lete|delete_block'#10 +
    '    -'#10 +
    '    &Clear Block|clear_block'#10 +
    '    &Fill Block|fill_block'#10 +
    '    Fill Block &Up|fill_block_up'#10 +
    '    Fill Block &Down|fill_block_down'#10 +
    '    Fill &Paragraph|fill_paragraph'#10 +
    '    Fill Se&ries|fill_series'#10 +
    '    Fill &Smart|fill_smart'#10 +
    '    -'#10 +
    '    &Align Operators|align_operators'#10 +
    '  Mark L&ine|mark_line'#10 +
    '  Mark C&olumn|mark_column'#10 +
    '  &Mark Stream|mark'#10 +
    '  &End Marking|end_marking'#10 +
    '  Marking O&ff|escape'#10 +
    '  Persistent &Blocks|persistent_blocks'#10 +
    '  M&ath Operation...|math_dialog'#10 +
    '  -'#10 +
    '  Select A&ll|select_all'#10 +
    '  -'#10 +
    '  R&epeat|repeat_command'#10 +
    'Search'#10 +
    '  Search &Forward...|search_dialog'#10 +
    '  Search &Backward...|search_backward_dialog'#10 +
    '  Search &Again|search_again'#10 +
    '  Translate Forward...|translate_dialog'#10 +
    '  T&ranslate Backward...|translate_backward_dialog'#10 +
    '  Tra&nslate Again...|translate_again'#10 +
    '  Global E&xpression Highlight...|highlight_dialog'#10 +
    '  &Incremental Search|incremental_search'#10 +
    '  Co&mplete'#10 +
    '    &Backward Search|complete_backward'#10 +
    '    &Forward Search|complete_forward'#10 +
    '    &Extend Completion|complete_extend'#10 +
    '  -'#10 +
    '  &File Find...|file_find_dialog'#10 +
    '  File Re&place...|file_replace_dialog'#10 +
    '  -'#10 +
    '  &Search Options...|search_options_dialog'#10 +
    '  -'#10 +
    '  P&ush Position onto Marker Stack|push_position'#10 +
    '  &Get Position from Marker Stack|pop_position'#10 +
    '  -'#10 +
    '  Set Random A&ccess Mark...|set_mark_dialog'#10 +
    '  Re&trieve Random Access Mark...|get_mark_dialog'#10 +
    '  Cl&ear Random Access Mark...|clear_mark_dialog'#10 +
    '  Random Access Marks &Local to Each File|toggle_bookmark_scope'#10 +
    '  -'#10 +
    '  Goto Line &Number...|goto_line_dialog'#10 +
    '  -'#10 +
    '  Fin&d a Setting...|settings_find'#10 +
    'View'#10 +
    '  Pro&ject Pane|view_project'#10 +
    '  Project Pane F&ocus|project_pane_focus'#10 +
    '  S&ymbol Outline|view_outline'#10 +
    '  Symbol Outline Focus|outline_focus'#10 +
    '  Message Pan&e|view_messages'#10 +
    '  Message Pane Foc&us|messages_focus'#10 +
    '  &Gutter|toggle_gutter'#10 +
    '  L&ine Numbers|toggle_line_numbers'#10 +
    '  -'#10 +
    '  Too&l Pane|view_tool_pane'#10 +
    '  &Navigation Pane|view_navigation_pane'#10 +
    '  -'#10 +
    '  &Bookmarks|view_bookmarks'#10 +
    '  &Collapse|view_collapse'#10 +
    '  Find List &0|view_find_list_0'#10 +
    '  Find List &1|view_find_list_1'#10 +
    '  &Ftp Results|view_ftp_results'#10 +
    '  &Output|view_output'#10 +
    '  &Paste Buffers|view_paste_buffers'#10 +
    '  Pre&view Pane|view_preview_pane'#10 +
    '  T&asks|view_tasks'#10 +
    '  -'#10 +
    '  Code &Manager|view_code_manager'#10 +
    '  &System|view_system'#10 +
    '  &Tags|view_tags'#10 +
    'Text'#10 +
    '  &Layout...|layout_dialog'#10 +
    '  C&ollapse...|collapse'#10 +
    '  &Folding'#10 +
    '    &Fold Marked Block|fold_block'#10 +
    '    &Toggle Fold|toggle_fold'#10 +
    '    &Unfold|unfold'#10 +
    '    Fold &All|fold_all'#10 +
    '    U&nfold All|unfold_all'#10 +
    '    -'#10 +
    '    &Remove Fold Region|remove_fold'#10 +
    '    &Clear Fold Regions|clear_folds'#10 +
    '    -'#10 +
    '    Fold Ru&les...|fold_rules'#10 +
    '    Add Fold Rule from &Block...|fold_rule_add'#10 +
    '    Fold Rule from Block as Rege&x|fold_rule_regex'#10 +
    '    Appl&y Fold Rules|fold_rules_apply'#10 +
    '    &Show Fold Rules...|fold_rules_show'#10 +
    '    Fold &Patterns...|fold_patterns'#10 +
    '  He&x mode|hex_mode'#10 +
    '  L&ine Numbers|toggle_line_numbers'#10 +
    '  -'#10 +
    '  Co&mpare files...|compare_files'#10 +
    '  Ne&xt difference|next_difference'#10 +
    '  Pre&vious difference|previous_difference'#10 +
    '  Difference Re&port...|difference_report'#10 +
    '  Composite &Diff|composite_diff'#10 +
    '  -'#10 +
    '  &Sort Text...|sort_dialog'#10 +
    '  Con&vert Tabs|convert_tabs'#10 +
    '  &Center Line|center_text'#10 +
    '  C&hange Case...|change_case_dialog'#10 +
    '  &Time/Date|insert_date'#10 +
    '  &Ruler|ruler'#10 +
    '  Pa&ge Break|page_break'#10 +
    '  -'#10 +
    '  Re&format Paragraph|reformat_paragraph'#10 +
    '  &Justify Paragraph|justify_paragraph'#10 +
    '  U&njustify Paragraph|unjustify_paragraph'#10 +
    'Macro'#10 +
    '  &Run...|run_command_dialog'#10 +
    '  &Load...|load_macro'#10 +
    '  Debug Settings...|macro_debug_settings'#10 +
    '  -'#10 +
    '  Re&corded Macros...|recorded_macros'#10 +
    '  -'#10 +
    '  Recor&d|remember'#10 +
    'Tools'#10 +
    '  &Execute Compiler...|compile_dialog'#10 +
    '  Find Ne&xt Compiler Error|next_error'#10 +
    '  Find &Previous Compiler Error|previous_error'#10 +
    '  -'#10 +
    '  Next Pro&blem|next_problem'#10 +
    '  Previous Problem|previous_problem'#10 +
    '  &List Problems|problem_list'#10 +
    '  Show Problems|toggle_problems'#10 +
    '  -'#10 +
    '  Generate Tags...|tag_regenerate'#10 +
    '  &Go to Symbol...|tag_symbols'#10 +
    '  Stop Tag Generation in Progress|tag_stop'#10 +
    '  -'#10 +
    '  Build &Template|build_template'#10 +
    '  E&dit Templates...|edit_templates'#10 +
    '  &Match Language Structure|match_structure'#10 +
    '  C&omment|comment'#10 +
    '  Lang&uage...|set_language'#10 +
    '  &Format Code|format_code'#10 +
    '  Config Code Formatter|configure_formatter'#10 +
    '  Create &HTML from Code|code_to_html'#10 +
    '  -'#10 +
    '  &Ascii table...|ascii_table'#10 +
    '  &Spell Checker...|spell_check'#10 +
    '  &Calculator...|calculator_dialog'#10 +
    '  &Notebook...|notebook'#10 +
    '  &Linedraw|linedraw'#10 +
    '  -'#10 +
    '  Mana&ge Plugins...|manage_plugins'#10 +
    '  &Reload Plugins|reload_plugins'#10 +
    'Window'#10 +
    '  Ne&w Window...|new_window'#10 +
    '  &Close Window|close_mdi_window'#10 +
    '  Ne&xt Window|next_mdi_window'#10 +
    '  &Go to Window...|window_list'#10 +
    '  -'#10 +
    '  &Split...|create_window'#10 +
    '  &Unsplit|delete_window'#10 +
    '  &List...|buffer_list'#10 +
    '  -'#10 +
    '  &Next|next_buffer'#10 +
    '  &Previous|prev_buffer'#10 +
    '  &Adjacent...|change_window'#10 +
    '  -'#10 +
    '  &Hide|hide_window'#10 +
    '  &Zoom|zoom_window'#10 +
    '  Lin&k...|link_window'#10 +
    '  Unlink|unlink_window'#10 +
    '  -'#10 +
    '  Arrange &Icons|arrange_icons'#10 +
    '  M&inimize All|minimize_all'#10 +
    '  Casca&de|cascade'#10 +
    '  &Tile Vertical|tile_vertical'#10 +
    '  Til&e Horizontal|tile_horizontal'#10 +
    'Help'#10 +
    '  Brief Keys &Guide...|welcome'#10 +
    '  &Contents|help_contents'#10 +
    '  Ex&ternal Programs...|external_programs'#10 +
    '  E&xtension-Specific|help_extension'#10 +
    '  &Search for Help on...|help_search'#10 +
    '  -'#10 +
    '  &Quick Overview|help_overview'#10 +
    '  &Frequently Asked Questions|help_faq'#10 +
    '  Command Map &Report|help'#10 +
    '  Tip of the &Day|tip_of_the_day'#10 +
    '  -'#10 +
    '  &Manage Help Path and Files...|help_paths'#10 +
    '  &Viewers Setup...|help_viewers'#10 +
    '  -'#10 +
    '  &About...|about_dialog'#10;

procedure LoadDefaultKeys;
var
  I: Integer;
begin
  for I := Low(DefaultKeys) to High(DefaultKeys) do
    MainForm.Bind(DefaultKeys[I][0], DefaultKeys[I][1]);
end;

function BriefKeymapText: string;
var
  I: Integer;
begin
  Result := '# Brief (the default)'#10'@name Brief'#10;
  for I := Low(DefaultKeys) to High(DefaultKeys) do
    Result := Result + DefaultKeys[I][0] + ' = ' + DefaultKeys[I][1] + #10;
end;

procedure LoadDefaultMenu;
var
  Lines: TStringList;
  Parents: array[0..15] of TMenuItem;
  I, Depth, P: Integer;
  S, T: string;
  Parent: TMenuItem;
begin
  Lines := TStringList.Create;
  try
    Lines.Text := DefaultMenu;
    for I := 0 to High(Parents) do Parents[I] := nil;
    for I := 0 to Lines.Count - 1 do
    begin
      S := Lines[I];
      T := TrimLeft(S);
      if T = '' then Continue;
      Depth := (Length(S) - Length(T)) div 2;
      if Depth = 0 then Parent := nil else Parent := Parents[Depth - 1];
      if T = '-' then
        MainForm.MenuBar.AddSeparator(Parent)
      else
      begin
        P := Pos('|', T);
        if P > 0 then
          MainForm.MenuBar.AddItem(Parent, Copy(T, 1, P - 1), Copy(T, P + 1, MaxInt))
        else
          Parents[Depth] := MainForm.MenuBar.AddSubmenu(Parent, T);
      end;
    end;
  finally
    Lines.Free;
  end;
end;

end.
