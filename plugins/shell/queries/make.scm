; outline: @definition.<kind> is the whole definition, @name its name
(rule (targets) @name) @definition.target
(define_directive name: (word) @name) @definition.macro
(variable_assignment name: (word) @name) @definition.variable
