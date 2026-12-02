{ generated from Multi-Edit 2008 (Src/Colors.s, Defaults/MeConfig.db): the
  colour dialog's basic colours (TColor = COLORREF) and its colour templates,
  except Borland C++ (see there). Brief Blue is not here: it is otb's own
  defaults (editorframe.pas, syntax.pas). }
const
  BasicColors: array[0..47] of TColor = (
    $8080FF, $80FFFF, $80FF80, $80FF00, $FFFF80, $FF8000, $C080FF, $FF80FF,
    $0000FF, $00FFFF, $00FF80, $40FF00, $FFFF00, $C08000, $C08080, $FF00FF,
    $404080, $4080FF, $00FF00, $808000, $804000, $FF8080, $400080, $8000FF,
    $000080, $0080FF, $008000, $408000, $FF0000, $A00000, $800080, $FF0080,
    $000040, $00407F, $004000, $404000, $800000, $400000, $400060, $800040,
    $000000, $008080, $408080, $808080, $808040, $C0C0C0, $400040, $FFFFFF);
  MultiEditTemplates: array[0..6] of TTemplateText = (
    (Name: 'White Background'; Text:
      'fg=#000000'#10 +
      'bg=#FFFFFF'#10 +
      'sel_fg=#FFFFFF'#10 +
      'sel_bg=#000080'#10 +
      'find_fg=#000000'#10 +
      'find_bg=#FF0000'#10 +
      'title_fg=#000000'#10 +
      'title_bg=#C0C0C0'#10 +
      'active_title_fg=#FFFFFF'#10 +
      'active_title_bg=#000080'#10 +
      'gutter_fg='#10 +
      'gutter_bg='#10 +
      'syn_comment=#800000 italic'#10 +
      'syn_string=#008000'#10 +
      'syn_number=#800080'#10 +
      'syn_keyword=#000000 bold'#10 +
      'syn_operator=#0000FF bold'#10 +
      'syn_type=#000000 bold'#10 +
      'syn_builtin=none'#10 +
      'syn_constant=#800080'#10 +
      'syn_preprocessor=#000000 bold'#10 +
      'syn_variable=none'
    ),
    (Name: 'Black Background'; Text:
      'fg=#C0C0C0'#10 +
      'bg=#000000'#10 +
      'sel_fg=#FFFFFF'#10 +
      'sel_bg=#000080'#10 +
      'find_fg=#000000'#10 +
      'find_bg=#FF0000'#10 +
      'title_fg=#000000'#10 +
      'title_bg=#C0C0C0'#10 +
      'active_title_fg=#FFFFFF'#10 +
      'active_title_bg=#000080'#10 +
      'gutter_fg='#10 +
      'gutter_bg='#10 +
      'syn_comment=#FF0000 italic'#10 +
      'syn_string=#00FF40'#10 +
      'syn_number=#FF00FF'#10 +
      'syn_keyword=#FFFF00 bold'#10 +
      'syn_operator=#00FFFF bold'#10 +
      'syn_type=#FFFF00 bold'#10 +
      'syn_builtin=none'#10 +
      'syn_constant=#FF00FF'#10 +
      'syn_preprocessor=#FFFF00 bold'#10 +
      'syn_variable=none'
    ),
    (Name: 'Blue Background'; Text:
      'fg=#FFFFFF'#10 +
      'bg=#0000A0'#10 +
      'sel_fg=#FFFFFF'#10 +
      'sel_bg=#0000FF'#10 +
      'find_fg=#000000'#10 +
      'find_bg=#FF0000'#10 +
      'title_fg=#000000'#10 +
      'title_bg=#C0C0C0'#10 +
      'active_title_fg=#FFFFFF'#10 +
      'active_title_bg=#0000FF'#10 +
      'gutter_fg='#10 +
      'gutter_bg='#10 +
      'syn_comment=#FF0000 italic'#10 +
      'syn_string=#00FF00'#10 +
      'syn_number=#80FFFF'#10 +
      'syn_keyword=#FFFFFF bold'#10 +
      'syn_operator=#00FFFF bold'#10 +
      'syn_type=#FFFFFF bold'#10 +
      'syn_builtin=none'#10 +
      'syn_constant=#80FFFF'#10 +
      'syn_preprocessor=#FFFFFF bold'#10 +
      'syn_variable=none'
    ),
    (Name: 'Light Blue Background'; Text:
      'fg=#000000'#10 +
      'bg=#80FFFF'#10 +
      'sel_fg=#FFFFFF'#10 +
      'sel_bg=#000080'#10 +
      'find_fg=#000000'#10 +
      'find_bg=#FF0000'#10 +
      'title_fg=#000000'#10 +
      'title_bg=#C0C0C0'#10 +
      'active_title_fg=#FFFFFF'#10 +
      'active_title_bg=#000080'#10 +
      'gutter_fg='#10 +
      'gutter_bg='#10 +
      'syn_comment=#800000 italic'#10 +
      'syn_string=#008000'#10 +
      'syn_number=#FF0000'#10 +
      'syn_keyword=#000000 bold'#10 +
      'syn_operator=#0000FF bold'#10 +
      'syn_type=#000000 bold'#10 +
      'syn_builtin=none'#10 +
      'syn_constant=#FF0000'#10 +
      'syn_preprocessor=#000000 bold'#10 +
      'syn_variable=none'
    ),
    (Name: 'Green Background'; Text:
      'fg=#000000'#10 +
      'bg=#408080'#10 +
      'sel_fg=#FFFFFF'#10 +
      'sel_bg=#0000A0'#10 +
      'find_fg=#000000'#10 +
      'find_bg=#FF0000'#10 +
      'title_fg=#000000'#10 +
      'title_bg=#C0C0C0'#10 +
      'active_title_fg=#FFFFFF'#10 +
      'active_title_bg=#0000A0'#10 +
      'gutter_fg='#10 +
      'gutter_bg='#10 +
      'syn_comment=#800000 italic'#10 +
      'syn_string=#00FF40'#10 +
      'syn_number=#800080'#10 +
      'syn_keyword=#000000 bold'#10 +
      'syn_operator=#400080 bold'#10 +
      'syn_type=#000000 bold'#10 +
      'syn_builtin=none'#10 +
      'syn_constant=#800080'#10 +
      'syn_preprocessor=#000000 bold'#10 +
      'syn_variable=none'
    ),
    (Name: 'Visual C++'; Text:
      'fg=#000000'#10 +
      'bg=#FFFFFF'#10 +
      'sel_fg=#FFFFFF'#10 +
      'sel_bg=#000000'#10 +
      'find_fg=#FFFFFF'#10 +
      'find_bg=#000000'#10 +
      'title_fg=#000000'#10 +
      'title_bg=#C0C0C0'#10 +
      'active_title_fg=#FFFFFF'#10 +
      'active_title_bg=#000000'#10 +
      'gutter_fg='#10 +
      'gutter_bg='#10 +
      'syn_comment=#008040 italic'#10 +
      'syn_string=#000000'#10 +
      'syn_number=#0000FF'#10 +
      'syn_keyword=#0000FF bold'#10 +
      'syn_operator=#000000'#10 +
      'syn_type=#0000FF bold'#10 +
      'syn_builtin=none'#10 +
      'syn_constant=#0000FF'#10 +
      'syn_preprocessor=#0000FF bold'#10 +
      'syn_variable=none'
    ),
    // not Multi-Edit's (its "Borland C++ Default" is the white Windows IDE):
    // the DOS Borland C++ IDE, bright yellow on Brief's blue
    (Name: 'Borland C++'; Text:
      'fg=#FFFF55'#10 +
      'bg=#0000AA'#10 +
      'sel_fg=#000000'#10 +
      'sel_bg=#00AAAA'#10 +
      'find_fg=#000000'#10 +
      'find_bg=#FFA500'#10 +
      'title_fg=#C0C0C0'#10 +
      'title_bg=#000055'#10 +
      'active_title_fg=#000000'#10 +
      'active_title_bg=#00AAAA'#10 +
      'gutter_fg='#10 +
      'gutter_bg='#10 +
      'syn_comment=#AAAAAA'#10 +
      'syn_string=#55FFFF'#10 +
      'syn_number=#55FFFF'#10 +
      'syn_keyword=#FFFFFF bold'#10 +
      'syn_operator=none'#10 +
      'syn_type=#FFFFFF'#10 +
      'syn_builtin=none'#10 +
      'syn_constant=#55FFFF'#10 +
      'syn_preprocessor=#55FF55'#10 +
      'syn_variable=none'
    ));
