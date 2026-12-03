Object subclass: #LTNativeConstantPropagation
	instanceVariableNames: 'locals entries facts undo intType reads'
	classVariableNames: ''
	package: 'VM-Translator'!

LTNativeConstantPropagation comment: 'I propagate typed integer values between local assignments and reads, and discard unobservable constant stores.'!

!LTNativeConstantPropagation methodsFor: 'optimizing'!
optimize: aTCFunction
	| body rewritten |
	locals := Dictionary new.
	aTCFunction locals do: [:d |
		d class == CDeclaration ifFalse: [^aTCFunction].
		d isStatic
			ifTrue: [d initializer class == CDispatchTable ifFalse: [^aTCFunction]]
			ifFalse: [
				d initializer ifNotNil: [^aTCFunction].
				(self isPlainInteger: d type) ifTrue: [locals at: d name put: d type]]].
	locals isEmpty ifTrue: [^aTCFunction].
	body := aTCFunction body.
	entries := IdentitySet new.
	(self scan: body depth: 0) ifFalse: [^aTCFunction].
	locals isEmpty ifTrue: [^aTCFunction].
	intType := CIntegerType named: 'int' size: 4 signed: true.
	facts := Dictionary new.
	rewritten := self rewrite: body.
	reads := Set new.
	self collectReads: rewritten.
	rewritten := self discardStoresIn: rewritten.
	rewritten == body ifTrue: [^aTCFunction].
	^TCFunction new setFunction: aTCFunction function locals: aTCFunction locals body: rewritten; yourself
!
scan: node depth: depth
	| kind entry address storage |
	"Cap recursive traversal, not the length of straight-line code."
	depth > 128 ifTrue: [^false].
	kind := node class.
	(kind == CVarRef and: [node isGlobalReference not]) ifTrue: [
		storage := locals at: node name ifAbsent: [nil].
		"An alternate type can take the same named storage's address implicitly."
		(storage notNil and: [storage ~~ node type]) ifTrue: [locals removeKey: node name]].
	entry := kind == CLabel or: [kind == CSwitch].
	kind == CSwitch ifTrue: [
		(node cases allSatisfy: [:case | case key allSatisfy: [:key | key class == CConst]]) ifFalse: [^false]].
	kind == CRaw ifTrue: [
		(node text = '__builtin_unreachable()' or: [
			(LTNativeLinuxABI macro: node text ifAbsent: [nil]) notNil]) ifFalse: [^false]].
	kind == CBinary ifTrue: [
		((self isAssignment: node) or: [self isReadOperator: node operator]) ifFalse: [^false]].
	kind == CUnary ifTrue: [
		(#('+' '-' '*' '&' '~' '!!') includes: node operator) ifFalse: [^false].
		node operator = '&' ifTrue: [
			address := node operand.
			[address class == CMember and: [address isArrow not]] whileTrue: [address := address base].
			(address class == CVarRef and: [address isGlobalReference not]) ifTrue: [
				locals removeKey: address name ifAbsent: []]]].
	LTNativeTreeTransform map: node using: [:child |
		(self scan: child depth: depth + 1) ifFalse: [^false].
		(entries includes: child) ifTrue: [entry := true].
		child] ifUnknown: [^false].
	entry ifTrue: [entries add: node].
	^true
!
isPlainInteger: type
	| base |
	base := type.
	[base notNil] whileTrue: [
		(base isConst or: [
			(base name beginsWith: 'atomic_') or: [
				(base name includesSubstring: 'volatile') or: [base name includesSubstring: '_Atomic']]]) ifTrue: [^false].
		base class == CTypedefType ifFalse: [
			^base class == CBoolType or: [base class == CIntegerType and: [#(1 2 4 8) includes: base size]]].
		base := base base].
	^false
!
isLocal: ref
	^ref class == CVarRef and: [ref isGlobalReference not and: [ref type notNil and: [
		(locals at: ref name ifAbsent: [nil]) == ref type]]]
!
isKnownLvalue: node
	^node class == CVarRef or: [node class == CIndex or: [node class == CMember or: [
		node class == CUnary and: [node operator = '*']]]]
!
isAssignment: node
	^node class == CBinary and: [#('=' '+=' '-=') includes: node operator]
!
isReadOperator: op
	^#('+' '-' '*' '/' '%' '&' '|' '^' '<<' '>>' '<' '<=' '==' '!!=' '>' '>=' '&&' '||') includes: op
! !

!LTNativeConstantPropagation methodsFor: 'propagation'!
forgetFacts
	facts isEmpty ifFalse: [facts := Dictionary new]
!
record: value for: name
	| previous |
	previous := facts at: name ifAbsent: [nil].
	previous = value ifTrue: [^self].
	undo ifNotNil: [undo add: {facts. name. previous}].
	value ifNil: [facts removeKey: name ifAbsent: []] ifNotNil: [facts at: name put: value]
!
rewriteArm: block
	"Rollback only touched bindings; a large function can have thousands of locals."
	| saved savedUndo result |
	saved := facts.
	savedUndo := undo.
	undo := OrderedCollection new.
	result := self rewrite: block.
	undo reverseDo: [:change |
		change third
			ifNil: [change first removeKey: change second ifAbsent: []]
			ifNotNil: [change first at: change second put: change third]].
	facts := saved.
	undo := savedUndo.
	^result
!
rewrite: node
	| kind |
	kind := node class.
	kind == CBlock ifTrue: [^LTNativeTreeTransform map: node using: [:child | self rewrite: child]].
	kind == CExprStatement ifTrue: [
		^LTNativeTreeTransform map: node using: [:expr | self rewriteStatementExpression: expr]].
	kind == CIf ifTrue: [^self rewriteIf: node].
	kind == CComment ifTrue: [^node].
	kind == CReturn ifTrue: [
		| result |
		result := LTNativeTreeTransform map: node using: [:expr | self rewriteRead: expr].
		self forgetFacts.
		^result].
	self forgetFacts.
	(kind == CWhile or: [kind == CFor or: [kind == CSwitch]]) ifTrue: [
		"No facts enter a loop or switch arm; its successors get no facts either."
		^LTNativeTreeTransform map: node using: [:child |
			| result |
			result := (child isKindOf: CExpr) ifTrue: [child] ifFalse: [self rewrite: child].
			self forgetFacts.
			result]].
	^node
!
rewriteIf: node
	| condition result |
	(entries includes: node) ifTrue: [self forgetFacts].
	condition := self rewriteRead: node condition.
	result := LTNativeTreeTransform map: node using: [:child |
		child == node condition ifTrue: [condition] ifFalse: [self rewriteArm: child]].
	self forgetFacts.
	^result
!
isReadOnly: node
	"Calls and memory accesses cannot change a local whose address never escapes.
	Nested assignments and statement expressions can; don't assume operand order."
	(node class == CStatementExpr or: [self isAssignment: node]) ifTrue: [^false].
	LTNativeTreeTransform map: node using: [:child |
		(self isReadOnly: child) ifFalse: [^false].
		child].
	^true
!
rewriteRead: expr
	(self isReadOnly: expr) ifTrue: [^self rewriteValue: expr].
	self forgetFacts.
	^expr
!
rewriteStatementExpression: expr
	| lhs rhs constant value op |
	(self isAssignment: expr) ifFalse: [^self rewriteRead: expr].
	lhs := expr left.
	rhs := expr right.
	((self isKnownLvalue: lhs) and: [(self isReadOnly: lhs) and: [self isReadOnly: rhs]]) ifFalse: [
		self forgetFacts.
		^expr].
	rhs := self rewriteValue: rhs.
	op := expr operator.
	((self isLocal: lhs) and: [lhs type = expr type]) ifTrue: [
		value := self constantValue: rhs.
		op = '=' ifFalse: [
			constant := facts at: lhs name ifAbsent: [nil].
			value := (constant isNil or: [value isNil]) ifTrue: [nil] ifFalse: [
				self integer: (op copyFrom: 1 to: 1) left: constant type: lhs type right: value type: rhs type]].
		value ifNotNil: [
			value := self convert: value to: lhs type.
			(op = '=' and: [rhs class == CConst and: [rhs type = lhs type]]) ifFalse: [
				rhs := CConst value: value type: lhs type].
			op := '='].
		self record: value for: lhs name] ifFalse: [
		(lhs class == CVarRef and: [lhs isGlobalReference not]) ifTrue: [
			self record: nil for: lhs name]].
	(rhs == expr right and: [op = expr operator]) ifTrue: [^expr].
	^CBinary operator: op left: lhs right: rhs type: expr type
!
rewriteValue: node
	| value mapped |
	(self isLocal: node) ifTrue: [
		value := facts at: node name ifAbsent: [^node].
		^CConst value: value type: node type].
	(node class == CUnary and: [node operator = '&']) ifTrue: [^node].
	mapped := LTNativeTreeTransform map: node using: [:child | self rewriteValue: child].
	^self fold: mapped
! !

!LTNativeConstantPropagation methodsFor: 'constant folding'!
convert: value to: type
	"Linux LP64, including two's-complement signed narrowing."
	^type isBool ifTrue: [value = 0 ifTrue: [0] ifFalse: [1]] ifFalse: [type wrap: value]
!
constantValue: node
	| v |
	node class == CConst ifFalse: [^nil].
	(self isPlainInteger: node type) ifFalse: [^nil].
	v := node value.
	v == true ifTrue: [^1].
	v == false ifTrue: [^0].
	v isInteger ifFalse: [^nil].
	node type isBool ifTrue: [^((v = 0) or: [v = 1]) ifTrue: [v] ifFalse: [nil]].
	^node type wrap: v
!
fold: node
	| kind value |
	kind := node class.
	(kind == CBinary or: [kind == CUnary or: [kind == CCast]]) ifFalse: [^node].
	(self isPlainInteger: node type) ifFalse: [^node].
	value := kind == CBinary
		ifTrue: [self foldBinary: node]
		ifFalse: [self foldUnary: node].
	^value ifNil: [node] ifNotNil: [CConst value: (self convert: value to: node type) type: node type]
!
foldUnary: node
	| value op type |
	value := self constantValue: node operand.
	value ifNil: [^nil].
	node class == CCast ifTrue: [^value].
	op := node operator.
	op = '+' ifTrue: [^value].
	op = '!!' ifTrue: [^value = 0 ifTrue: [1] ifFalse: [0]].
	type := self promoted: node operand type.
	op = '~' ifTrue: [^type wrap: value bitInvert].
	op = '-' ifFalse: [^nil].
	(type isSigned and: [value = type minimum]) ifTrue: [^nil].
	^type wrap: value negated
!
foldBinary: node
	| a b |
	a := self constantValue: node left.
	a ifNil: [^nil].
	b := self constantValue: node right.
	b ifNil: [^nil].
	^self integer: node operator left: a type: node left type right: b type: node right type
!
promoted: type
	^type size < 4 ifTrue: [intType] ifFalse: [type]
!
common: left with: right
	| a b |
	a := self promoted: left.
	b := self promoted: right.
	a size = b size ifTrue: [^a isSigned ifTrue: [b] ifFalse: [a]].
	^a size > b size ifTrue: [a] ifFalse: [b]
!
integer: op left: a type: left right: b type: right
	| shift type x y v |
	shift := op = '<<' or: [op = '>>'].
	type := shift ifTrue: [self promoted: left] ifFalse: [self common: left with: right].
	x := type wrap: a.
	y := (shift ifTrue: [self promoted: right] ifFalse: [type]) wrap: b.
	shift ifTrue: [
		(y between: 0 and: type size * 8 - 1) ifFalse: [^nil].
		op = '>>' ifTrue: [^x bitShift: y negated]. "Arithmetic right shift on x86-64."
		x < 0 ifTrue: [^nil]].
	(#('/' '%') includes: op) ifTrue: [
		(y = 0 or: [type isSigned and: [x = type minimum and: [y = -1]]]) ifTrue: [^nil].
		^op = '/' ifTrue: [x quo: y] ifFalse: [x rem: y]].
	op = '&' ifTrue: [^x bitAnd: y].
	op = '|' ifTrue: [^x bitOr: y].
	op = '^' ifTrue: [^x bitXor: y].
	op = '==' ifTrue: [^x = y ifTrue: [1] ifFalse: [0]].
	op = '!!=' ifTrue: [^x = y ifTrue: [0] ifFalse: [1]].
	op = '<' ifTrue: [^x < y ifTrue: [1] ifFalse: [0]].
	op = '<=' ifTrue: [^x <= y ifTrue: [1] ifFalse: [0]].
	op = '>' ifTrue: [^x > y ifTrue: [1] ifFalse: [0]].
	op = '>=' ifTrue: [^x >= y ifTrue: [1] ifFalse: [0]].
	op = '&&' ifTrue: [^(x ~= 0 and: [y ~= 0]) ifTrue: [1] ifFalse: [0]].
	op = '||' ifTrue: [^(x ~= 0 or: [y ~= 0]) ifTrue: [1] ifFalse: [0]].
	v := op = '+' ifTrue: [x + y] ifFalse: [
		op = '-' ifTrue: [x - y] ifFalse: [
			op = '*' ifTrue: [x * y] ifFalse: [
				op = '<<' ifTrue: [x bitShift: y] ifFalse: [^nil]]]].
	(type isSigned and: [(type includes: v) not]) ifTrue: [^nil].
	^type wrap: v
! !

!LTNativeConstantPropagation methodsFor: 'dead stores'!
collectReads: node
	(self isLocal: node) ifTrue: [reads add: node name. ^self].
	(node class == CBinary and: [node operator = '=' and: [self isLocal: node left]]) ifTrue: [
		^self collectReads: node right].
	"Count even unreachable reads, and reads under alternate entry or loop edges."
	(node class == CVarRef and: [node isGlobalReference not and: [locals includesKey: node name]]) ifTrue: [
		reads add: node name].
	LTNativeTreeTransform map: node using: [:child | self collectReads: child. child]
!
constantStore: statement
	| expr |
	statement class == CExprStatement ifFalse: [^nil].
	expr := statement expression.
	(expr class == CBinary and: [expr operator = '=' and: [(self isLocal: expr left) and: [expr left type = expr type and: [
		(self constantValue: expr right) notNil]]]]) ifFalse: [^nil].
	^expr left name
!
discardStoresIn: node
	| kept overwritten changed |
	node class == CBlock ifFalse: [
		^LTNativeTreeTransform map: node using: [:child | self discardStoresIn: child]].
	kept := OrderedCollection new.
	overwritten := Set new.
	changed := false.
	node statements reverseDo: [:statement |
		| name rewritten |
		name := self constantStore: statement.
		(name notNil and: [(reads includes: name) not or: [overwritten includes: name]])
			ifTrue: [changed := true]
			ifFalse: [
				rewritten := statement.
				name ifNil: [
					overwritten isEmpty ifFalse: [overwritten := Set new].
					rewritten := self discardStoresIn: statement] ifNotNil: [overwritten add: name].
				rewritten ~~ statement ifTrue: [changed := true].
				kept add: rewritten]].
	changed ifFalse: [^node].
	^CBlock new addAll: kept reversed; yourself
! !
