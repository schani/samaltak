Object subclass: #LTNativeLoopOptimizer
	instanceVariableNames: 'locals names automatic parameters addressed incomingJumps dynamicJump hasLoop reads serial factored captureNames'
	classVariableNames: ''
	package: 'VM-Translator'!

LTNativeLoopOptimizer comment: 'I cache selected nontrapping integer and address expressions in native loop preheaders. I never rewrite the C backend tree.'!

!LTNativeLoopOptimizer methodsFor: 'optimizing'!
optimize: aTCFunction parameters: parameterNames
	| body |
	locals := aTCFunction locals asOrderedCollection copy.
	names := (locals collect: [:d | d name]) asSet.
	names addAll: parameterNames.
	parameters := parameterNames asSet.
	automatic := parameters copy.
	locals do: [:d | d isStatic ifFalse: [automatic add: d name]].
	addressed := Set new.
	incomingJumps := Dictionary new.
	dynamicJump := false.
	hasLoop := false.
	reads := Dictionary new.
	serial := 0.
	captureNames := OrderedCollection new.
	self visit: aTCFunction body do: [:node | self record: node].
	hasLoop ifFalse: [^aTCFunction].
	body := self optimizeNode: aTCFunction body.
	body == aTCFunction body ifTrue: [^aTCFunction].
	^TCFunction new setFunction: aTCFunction function locals: locals body: body; yourself
!
captureNames
	^captureNames
!
optimizeNode: node
	(node isKindOf: CBlock) ifTrue: [^self optimizeBlock: node].
	^self map: node using: [:child | self optimizeNode: child]
!
optimizeBlock: block
	| assigned statements changed |
	assigned := parameters copy.
	statements := CBlock new.
	changed := false.
	block statements do: [:statement |
		| replacement |
		replacement := ((statement isKindOf: CWhile) or: [statement isKindOf: CFor])
			ifTrue: [self optimizeLoop: statement assigned: assigned]
			ifFalse: [self optimizeNode: statement].
		statements add: replacement.
		changed := changed or: [replacement ~~ statement].
		"A named entry can bypass earlier definitions in this block."
		assigned size > parameters size ifTrue: [
			self visit: statement do: [:node |
				(node isKindOf: CLabel) ifTrue: [assigned := parameters copy]]].
		(self plainAssignment: statement) ifNotNil: [:assignment |
			assigned add: assignment left name]].
	^changed ifTrue: [statements] ifFalse: [block]
!
optimizeLoop: loop assigned: assigned
	| jumps labels written invariant body condition step init best reference unchanged result |
	jumps := IdentitySet new.
	labels := OrderedCollection new.
	written := Set new.
	self visit: loop do: [:node |
		(node isKindOf: CGoto) ifTrue: [jumps add: node].
		(node isKindOf: CLabel) ifTrue: [labels add: node name].
		self writtenName: node ifPresent: [:name | written add: name]].
	(labels anySatisfy: [:name |
		dynamicJump or: [(incomingJumps at: name ifAbsent: [#()]) anySatisfy: [:jump | (jumps includes: jump) not]]])
			ifTrue: [^self optimizeNode: loop].
	invariant := assigned reject: [:name | (written includes: name) or: [addressed includes: name]].
	factored := nil.
	body := self simplifyLoopBody: loop body invariant: invariant.
	condition := self simplify: loop condition aliases: nil invariant: invariant.
	init := (loop isKindOf: CFor) ifTrue: [loop init] ifFalse: [nil].
	step := (loop isKindOf: CFor) ifTrue: [loop step] ifFalse: [nil].
	best := factored ifNil: [self candidateIn: {condition. body. step} invariant: invariant].
	best ifNotNil: [
		reference := self newTemporaryOf: best second type.
		body := self replace: best first by: reference in: body invariant: invariant.
		condition := self replace: best first by: reference in: condition invariant: invariant.
		step := self replace: best first by: reference in: step invariant: invariant].
	unchanged := body == loop body and: [condition == loop condition and: [
		(loop isKindOf: CFor) not or: [step == loop step]]].
	result := unchanged
		ifTrue: [loop]
		ifFalse: [(loop isKindOf: CFor)
			ifTrue: [CFor init: init condition: condition step: step body: body]
			ifFalse: [CWhile condition: condition body: body]].
	result := self optimizeNode: result.
	reference ifNil: [^result].
	^CBlock new
		add: (CExprStatement expression: (CBinary operator: '=' left: reference right: best second type: reference type));
		add: result;
		yourself
!
candidateIn: roots invariant: invariant
	| candidates best bestScore |
	candidates := Dictionary new.
	best := nil.
	bestScore := 1.
	roots do: [:root |
		self visitCurrentLoop: root do: [:node |
			| key cost score |
			key := self keyOf: node invariant: invariant.
			key ifNotNil: [
				cost := self costOf: node.
				cost > 0 ifTrue: [
					score := (candidates at: key ifAbsent: [0]) + cost.
					candidates at: key put: score.
					score > bestScore ifTrue: [bestScore := score. best := {key. node}]]]]].
	^best
!
visitCurrentLoop: node do: action
	((node isNil or: [node isKindOf: CStatementExpr]) or: [
		(node isKindOf: CWhile) or: [node isKindOf: CFor]]) ifTrue: [^self].
	action value: node.
	(node isKindOf: CIf) ifTrue: [^self visitCurrentLoop: node condition do: action].
	(node isKindOf: CSwitch) ifTrue: [^self visitCurrentLoop: node expression do: action].
	(node isKindOf: CConditional) ifTrue: [^self visitCurrentLoop: node condition do: action].
	(self isShortCircuit: node) ifTrue: [^self visitCurrentLoop: node left do: action].
	self map: node using: [:child | self visitCurrentLoop: child do: action. child]
!
replace: key by: reference in: node invariant: invariant
	node ifNil: [^nil].
	(self keyOf: node invariant: invariant) = key ifTrue: [^reference].
	^self map: node using: [:child | self replace: key by: reference in: child invariant: invariant]
!
newTemporaryOf: type
	| name |
	[serial := serial + 1.
	name := '__lt_invariant_' , serial printString.
	names includes: name] whileTrue.
	names add: name.
	captureNames add: name.
	locals add: (CDeclaration name: name type: type initializer: nil).
	^CVarRef name: name type: type
! !

!LTNativeLoopOptimizer methodsFor: 'facts'!
record: node
	((node isKindOf: CFor) or: [node isKindOf: CWhile]) ifTrue: [hasLoop := true].
	(node isKindOf: CUnary) ifTrue: [
		(node operator = '&' and: [self isLocal: node operand]) ifTrue: [
			addressed add: node operand name]].
	(node isKindOf: CGoto) ifTrue: [
		node computed
			ifNil: [(incomingJumps at: node label ifAbsentPut: [OrderedCollection new]) add: node]
			ifNotNil: [dynamicJump := true]].
	(self isLocal: node) ifTrue: [
		reads at: node name put: (reads at: node name ifAbsent: [0]) + 1]
!
isLocal: node
	^node class == CVarRef and: [node isGlobalReference not and: [automatic includes: node name]]
!
writtenName: node ifPresent: aBlock
	((node isKindOf: CBinary) and: [(#('=' '+=' '-=') includes: node operator) and: [
		self isLocal: node left]]) ifTrue: [aBlock value: node left name]
!
plainAssignment: statement
	| node |
	(statement isKindOf: CExprStatement) ifFalse: [^nil].
	node := statement expression.
	^((node isKindOf: CBinary) and: [node operator = '=' and: [self isLocal: node left]])
		ifTrue: [node]
		ifFalse: [nil]
!
keyOf: node invariant: invariant
	| type left right operand |
	(node isKindOf: CExpr) ifFalse: [^nil].
	type := node type.
	(self isWord: type) ifFalse: [^nil].
	(self isLocal: node) ifTrue: [
		^(invariant includes: node name) ifTrue: [{#local. type. node name}] ifFalse: [nil]].
	(node isKindOf: CConst) ifTrue: [
		^(node value isInteger and: [type isInteger]) ifTrue: [{#constant. type. type wrap: node value}] ifFalse: [nil]].
	(node isKindOf: CCast) ifTrue: [
		operand := self keyOf: node operand invariant: invariant.
		^operand ifNotNil: [{#cast. type. operand}]].
	(node isKindOf: CUnary) ifTrue: [
		((#('-' '~') includes: node operator) and: [type isInteger and: [node operand type isInteger]]) ifFalse: [^nil].
		operand := self keyOf: node operand invariant: invariant.
		^operand ifNotNil: [{node operator. type. operand}]].
	(node isKindOf: CBinary) ifFalse: [^nil].
	"Native ALU arithmetic wraps and LEA does not dereference. Exclude
	 division, shifts, pointer differences, comparisons, and conversions from FP."
	type isPointer
		ifTrue: [
			((#('+' '-') includes: node operator) and: [node left type isPointer and: [node right type isInteger]]) ifFalse: [^nil]]
		ifFalse: [
			((#('+' '-' '*' '&' '^' '|') includes: node operator) and: [
				node left type isInteger and: [node right type isInteger]]) ifFalse: [^nil]].
	left := self keyOf: node left invariant: invariant.
	left ifNil: [^nil].
	right := self keyOf: node right invariant: invariant.
	^right ifNotNil: [{node operator. type. left. right}]
!
isWord: type
	| base |
	type ifNil: [^false].
	((type isInteger or: [type isPointer]) and: [#(1 2 4 8) includes: type size]) ifFalse: [^false].
	base := type.
	[base isKindOf: CTypedefType] whileTrue: [
		(#('atomic_int' 'atomic_bool') includes: base name) ifTrue: [^false].
		base := base base].
	^(#('atomic_int' 'atomic_bool') includes: base name) not
!
costOf: node
	"Score repeated ALU work and wide immediates."
	(node isKindOf: CConst) ifTrue: [
		^(node type isInteger and: [node type size = 8 and: [
			((node value bitAnd: 16rFFFFFFFFFFFFFFFF) + 16r80000000 bitAnd: 16rFFFFFFFFFFFFFFFF) > 16rFFFFFFFF]])
				ifTrue: [2]
				ifFalse: [0]].
	(node isKindOf: CBinary) ifTrue: [
		^1 + (self costOf: node left) + (self costOf: node right)].
	(node isKindOf: CUnary) ifTrue: [^1 + (self costOf: node operand)].
	^0
! !

!LTNativeLoopOptimizer methodsFor: 'simplifying'!
simplifyLoopBody: body invariant: invariant
	| aliases prefix changed result |
	aliases := Dictionary new.
	prefix := true.
	changed := false.
	result := CBlock new.
	body statements do: [:statement |
		| assignment replacement eligible |
		assignment := self plainAssignment: statement.
		eligible := prefix and: [assignment notNil and: [self hasNoWritesIn: assignment right]].
		replacement := self simplify: statement aliases: (eligible ifTrue: [aliases] ifFalse: [nil])
			invariant: invariant.
		changed := changed or: [statement ~~ replacement].
		result add: replacement.
		prefix := eligible.
		prefix ifTrue: [
			aliases removeKey: assignment left name ifAbsent: [].
			"Forward pure prefix values until a write invalidates them."
			(self isPrefixValue: assignment right) ifTrue: [
				((reads at: assignment left name ifAbsent: [0]) > 1 and: [
					(addressed includes: assignment left name) not and: [
					assignment left type = assignment right type]]) ifTrue: [
					aliases at: assignment left name put: assignment right]].
			aliases keys copy do: [:name |
				| value |
				value := aliases at: name.
				self visit: value do: [:node |
					((self isLocal: node) and: [node name = assignment left name]) ifTrue: [
						aliases removeKey: name ifAbsent: []]]]]].
	changed ifFalse: [^body].
	"Remove a forwarded definition only if no other reference remains."
	aliases keysAndValuesDo: [:name :value |
		| original remaining |
		original := 0.
		remaining := 0.
		self visit: body do: [:node |
			((self isLocal: node) and: [node name = name]) ifTrue: [original := original + 1]].
		original = (reads at: name) ifTrue: [
			self visit: result do: [:node |
				((self isLocal: node) and: [node name = name]) ifTrue: [remaining := remaining + 1]].
			remaining = 1 ifTrue: [
				result statements removeAllSuchThat: [:statement |
					(self plainAssignment: statement) ifNil: [false] ifNotNil: [:assignment |
						assignment left name = name and: [assignment right == value]]]]]].
	^result
!
hasNoWritesIn: expression
	self visit: expression do: [:node |
		((node isKindOf: CStatementExpr) or: [(node isKindOf: CBinary) and: [
			#('=' '+=' '-=') includes: node operator]]) ifTrue: [^false]].
	^true
!
isPrefixValue: value
	| safe |
	safe := automatic reject: [:n | addressed includes: n].
	^(self keyOf: value invariant: safe) notNil
!
simplify: node aliases: aliases invariant: invariant
	| rewritten folded available |
	available := ((node isKindOf: CConditional) or: [self isShortCircuit: node]) ifTrue: [nil] ifFalse: [aliases].
	rewritten := self map: node using: [:child | self simplify: child aliases: available invariant: invariant].
	(rewritten isKindOf: CBinary) ifFalse: [^rewritten].
	folded := self foldOffsets: rewritten.
	folded ~~ rewritten ifTrue: [^folded].
	^aliases ifNil: [rewritten] ifNotNil: [self factorPointer: rewritten aliases: aliases invariant: invariant]
!
isShortCircuit: node
	^(node isKindOf: CBinary) and: [#('&&' '||') includes: node operator]
!
foldOffsets: node
	| left right inner value |
	((#('+' '-') includes: node operator) and: [node type isInteger and: [node type size = 8]]) ifFalse: [^node].
	left := node left.
	right := node right.
	((left isKindOf: CBinary) and: [(#('+' '-') includes: left operator) and: [
		left type = node type and: [left left type isInteger and: [left left type size = 8]]]]) ifFalse: [^node].
	inner := left right.
	((self isIntegerConstant: inner) and: [self isIntegerConstant: right]) ifFalse: [^node].
	value := inner type wrap: inner value.
	left operator = '-' ifTrue: [value := value negated].
	value := value + ((node operator = '-' ifTrue: [-1] ifFalse: [1]) * (right type wrap: right value)).
	^CBinary operator: '+' left: left left right: (CConst value: (node type wrap: value) type: node type) type: node type
!
isIntegerConstant: node
	^(node isKindOf: CConst) and: [node type isInteger and: [node value isInteger]]
!
factorPointer: node aliases: aliases invariant: invariant
	| left right base varying fixed key |
	(node operator = '+' and: [node type isPointer]) ifFalse: [^node].
	left := self aliasOf: node left in: aliases.
	right := self aliasOf: node right in: aliases.
	((left isKindOf: CBinary) and: [left operator = '+' and: [
		left type = node type and: [left left type = node type and: [
		left right type isInteger and: [right type isInteger]]]]]) ifFalse: [^node].
	base := left left.
	varying := left right.
	((self keyOf: base invariant: invariant) notNil and: [
		(self keyOf: right invariant: invariant) notNil and: [
		(self keyOf: varying invariant: invariant) isNil]]) ifFalse: [^node].
	"An alias at the prefix must not re-evaluate a load or any other effect."
	(self isPrefixValue: varying) ifFalse: [^node].
	fixed := CBinary operator: '+' left: base right: right type: node type.
	(self costOf: fixed) < 2 ifTrue: [^node].
	key := self keyOf: fixed invariant: invariant.
	(factored notNil and: [factored first ~= key]) ifTrue: [^node].
	factored := {key. fixed}.
	^CBinary operator: '+' left: fixed right: varying type: node type
!
aliasOf: node in: aliases
	(self isLocal: node) ifFalse: [^node].
	^aliases at: node name ifAbsent: [node]
! !

!LTNativeLoopOptimizer methodsFor: 'tree traversal'!
visit: node do: action
	node ifNil: [^self].
	action value: node.
	self map: node using: [:child | self visit: child do: action. child]
!
map: node using: transform
	(node isKindOf: CBlock) ifTrue: [
		^self mapChildren: node statements of: node using: transform build: [:children |
			CBlock new addAll: children; yourself]].
	(node isKindOf: CExprStatement) ifTrue: [
		^self mapChildren: {node expression} of: node using: transform build: [:c |
			CExprStatement expression: c first]].
	(node isKindOf: CBinary) ifTrue: [
		^self mapChildren: {node left. node right} of: node using: transform build: [:c |
			CBinary operator: node operator left: c first right: c last type: node type]].
	(node isKindOf: CUnary) ifTrue: [
		^self mapChildren: {node operand} of: node using: transform build: [:c |
			CUnary operator: node operator operand: c first type: node type]].
	(node isKindOf: CCast) ifTrue: [
		^self mapChildren: {node operand} of: node using: transform build: [:c |
			CCast to: node type operand: c first]].
	(node isKindOf: CCall) ifTrue: [
		| callee args |
		callee := node function.
		args := callee isString ifTrue: [node arguments] ifFalse: [{callee} , node arguments].
		^self mapChildren: args of: node using: transform build: [:c |
			(CCall function: (callee isString ifTrue: [callee] ifFalse: [c first])
				arguments: (callee isString ifTrue: [c] ifFalse: [c allButFirst]) type: node type)
					noReturn: node isNoReturn; yourself]].
	(node isKindOf: CIndex) ifTrue: [
		^self mapChildren: {node base. node index} of: node using: transform build: [:c |
			CIndex base: c first index: c last type: node type]].
	(node isKindOf: CMember) ifTrue: [
		^self mapChildren: {node base} of: node using: transform build: [:c |
			CMember base: c first field: node field arrow: node isArrow type: node type]].
	(node isKindOf: CConditional) ifTrue: [
		^self mapChildren: {node condition. node trueExpression. node falseExpression} of: node using: transform build: [:c |
			CConditional condition: c first ifTrue: c second ifFalse: c last type: node type]].
	(node isKindOf: CStatementExpr) ifTrue: [
		^self mapChildren: {node block. node result} of: node using: transform build: [:c |
			CStatementExpr block: c first result: c last type: node type]].
	(node isKindOf: CWhile) ifTrue: [
		^self mapChildren: {node condition. node body} of: node using: transform build: [:c |
			CWhile condition: c first body: c last]].
	(node isKindOf: CFor) ifTrue: [
		^self mapChildren: {node init. node condition. node step. node body} of: node using: transform build: [:c |
			CFor init: c first condition: c second step: (c at: 3) body: c last]].
	(node isKindOf: CIf) ifTrue: [
		^self mapChildren: {node condition. node thenBlock. node elseBlock} of: node using: transform build: [:c |
			CIf condition: c first then: c second else: c last]].
	(node isKindOf: CSwitch) ifTrue: [
		^self mapChildren: {node expression. node defaultBlock} , (node cases collect: [:case | case value])
			of: node using: transform build: [:c |
				CSwitch expression: c first cases: (node cases collectWithIndex: [:case :i | case key -> (c at: i + 2)])
					default: c second]].
	(node isKindOf: CReturn) ifTrue: [
		^self mapChildren: {node expression} of: node using: transform build: [:c |
			CReturn expression: c first]].
	(node isKindOf: CGoto) ifTrue: [
		^self mapChildren: {node computed} of: node using: transform build: [:c |
			CGoto computed: c first]].
	^node
!
mapChildren: children of: node using: transform build: construct
	| mapped |
	mapped := nil.
	children doWithIndex: [:child :i |
		| replacement |
		replacement := child ifNotNil: [transform value: child].
		replacement ~~ child ifTrue: [
			mapped ifNil: [mapped := children asArray copy].
			mapped at: i put: replacement]].
	^mapped ifNil: [node] ifNotNil: [construct value: mapped]
! !
