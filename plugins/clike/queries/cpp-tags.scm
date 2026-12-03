; C++ tags for tree-sitter (also C headers, *.h): the C patterns, then
; classes, namespaces and member functions. @name the tag,
; @definition.<kind> its definition, @signature the parameters, @scope a
; qualifier (Foo of Foo::Bar). Declarations marked extern are dropped.
(preproc_def name: (identifier) @name) @definition.macro
(preproc_function_def name: (identifier) @name) @definition.macro
(struct_specifier name: (type_identifier) @name body: (_)) @definition.struct
(union_specifier name: (type_identifier) @name body: (_)) @definition.union
(enum_specifier name: (type_identifier) @name body: (_)) @definition.enum
(enumerator name: (identifier) @name) @definition.enumerator

(type_definition declarator: (type_identifier) @name) @definition.typedef
(type_definition declarator: (pointer_declarator declarator: (type_identifier) @name)) @definition.typedef
(type_definition declarator: (pointer_declarator declarator: (pointer_declarator declarator: (type_identifier) @name))) @definition.typedef
(type_definition declarator: (array_declarator declarator: (type_identifier) @name)) @definition.typedef
(type_definition declarator: (function_declarator declarator: (type_identifier) @name)) @definition.typedef
(type_definition declarator: (function_declarator declarator: (parenthesized_declarator (pointer_declarator declarator: (type_identifier) @name)))) @definition.typedef

(field_declaration declarator: (field_identifier) @name) @definition.member
(field_declaration declarator: (pointer_declarator declarator: (field_identifier) @name)) @definition.member
(field_declaration declarator: (pointer_declarator declarator: (pointer_declarator declarator: (field_identifier) @name))) @definition.member
(field_declaration declarator: (array_declarator declarator: (field_identifier) @name)) @definition.member
(field_declaration declarator: (array_declarator declarator: (array_declarator declarator: (field_identifier) @name))) @definition.member
(field_declaration declarator: (function_declarator declarator: (parenthesized_declarator (pointer_declarator declarator: (field_identifier) @name)))) @definition.member

(function_definition declarator: (function_declarator declarator: (identifier) @name parameters: (_) @signature)) @definition.function
(function_definition declarator: (pointer_declarator declarator: (function_declarator declarator: (identifier) @name parameters: (_) @signature))) @definition.function
(function_definition declarator: (pointer_declarator declarator: (pointer_declarator declarator: (function_declarator declarator: (identifier) @name parameters: (_) @signature)))) @definition.function

(translation_unit (declaration declarator: (init_declarator declarator: (identifier) @name)) @definition.variable)
(translation_unit (declaration declarator: (init_declarator declarator: (pointer_declarator declarator: (identifier) @name))) @definition.variable)
(translation_unit (declaration declarator: (init_declarator declarator: (array_declarator declarator: (identifier) @name))) @definition.variable)
(translation_unit (declaration declarator: (identifier) @name) @definition.variable)
(translation_unit (declaration declarator: (pointer_declarator declarator: (identifier) @name)) @definition.variable)
(translation_unit (declaration declarator: (array_declarator declarator: (identifier) @name)) @definition.variable)
(namespace_definition (declaration_list (declaration declarator: (init_declarator declarator: (identifier) @name)) @definition.variable))

(class_specifier name: (type_identifier) @name body: (_)) @definition.class
(class_specifier name: (qualified_identifier scope: (_) @scope name: (_) @name) body: (_)) @definition.class
(struct_specifier name: (qualified_identifier scope: (_) @scope name: (_) @name) body: (_)) @definition.struct
(namespace_definition name: (namespace_identifier) @name) @definition.namespace
(namespace_definition name: (nested_namespace_specifier) @name) @definition.namespace
(alias_declaration name: (type_identifier) @name) @definition.typedef
(field_declaration declarator: (reference_declarator (field_identifier) @name)) @definition.member

(function_definition declarator: (function_declarator declarator: (field_identifier) @name parameters: (_) @signature)) @definition.function
(function_definition declarator: (function_declarator declarator: (destructor_name) @name parameters: (_) @signature)) @definition.function
(function_definition declarator: (function_declarator declarator: (operator_name) @name parameters: (_) @signature)) @definition.function
(function_definition declarator: (function_declarator declarator: (qualified_identifier scope: (_) @scope name: (_) @name) parameters: (_) @signature)) @definition.function
(function_definition declarator: (pointer_declarator declarator: (function_declarator declarator: (field_identifier) @name parameters: (_) @signature))) @definition.function
(function_definition declarator: (pointer_declarator declarator: (function_declarator declarator: (qualified_identifier scope: (_) @scope name: (_) @name) parameters: (_) @signature))) @definition.function
(function_definition declarator: (reference_declarator (function_declarator declarator: (identifier) @name parameters: (_) @signature))) @definition.function
(function_definition declarator: (reference_declarator (function_declarator declarator: (field_identifier) @name parameters: (_) @signature))) @definition.function
(function_definition declarator: (reference_declarator (function_declarator declarator: (qualified_identifier scope: (_) @scope name: (_) @name) parameters: (_) @signature))) @definition.function
