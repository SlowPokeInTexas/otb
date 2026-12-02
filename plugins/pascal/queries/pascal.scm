; outline: @definition.<kind> is the whole definition, @name its name.
; The language's scope_separator puts TFoo.Bar under a TFoo group.
; Earlier patterns win when two find the same node.

; sections hold what follows them
(interface (kInterface) @name) @definition.section
(implementation (kImplementation) @name) @definition.section
(initialization (kInitialization) @name) @definition.section
(finalization (kFinalization) @name) @definition.section

; types
(declType name: (_) @name type: (declClass (kClass))) @definition.class
(declType name: (_) @name type: (declClass (kObject))) @definition.object
(declType name: (_) @name type: (declClass)) @definition.record
(declType name: (_) @name type: (declIntf)) @definition.interface
(declType name: (_) @name type: (declHelper)) @definition.class
(declType name: (_) @name type: (type (declEnum))) @definition.enum
(declType name: (_) @name) @definition.type

; routines with bodies (nested ones end up inside their parent)
(defProc header: (declProc (kConstructor) name: (_) @name)) @definition.constructor
(defProc header: (declProc (kDestructor) name: (_) @name)) @definition.destructor
(defProc header: (declProc name: (_) @name)) @definition.function

; declarations: in a class, or in the interface section (a defProc's own
; header is a declProc too, so only these places count)
(declSection (declProc (kConstructor) name: (_) @name) @definition.constructor)
(declSection (declProc (kDestructor) name: (_) @name) @definition.destructor)
(declSection (declProc name: (_) @name) @definition.function)
(declClass (declProc name: (_) @name) @definition.function)
(declIntf (declProc name: (_) @name) @definition.function)
(interface (declProc name: (_) @name) @definition.function)
(implementation (declProc name: (_) @name) @definition.function)   ; forward
(declSection (declProp name: (_) @name) @definition.property)
