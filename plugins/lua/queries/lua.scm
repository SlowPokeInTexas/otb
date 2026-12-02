; outline: @definition.<kind> is the whole definition, @name its name
; (M.f and M:f go under M: the language's scope_separator)
(function_declaration name: (_) @name) @definition.function
(assignment_statement
  (variable_list . name: (_) @name)
  (expression_list . value: (function_definition))) @definition.function
(field name: (_) @name value: (function_definition)) @definition.function
