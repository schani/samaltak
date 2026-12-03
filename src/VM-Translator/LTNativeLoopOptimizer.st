Object subclass: #LTNativeLoopOptimizer
	instanceVariableNames: 'locals names automatic parameters addressed incomingJumps dynamicJump hasLoop reads serial factored captureNames storage rejectCycles'
	classVariableNames: ''
	package: 'VM-Translator'!

LTNativeLoopOptimizer comment: 'I cache selected nontrapping integer and address expressions in native loop preheaders. I never rewrite the C backend tree.'!

!LTNativeLoopOptimizer methodsFor: 'optimizing'!
optimize: aTCFunction parameters: parameterNames
	| body translated |
	translated := LTNativeInlineExits new optimize: aTCFunction.
	locals := translated locals asOrderedCollection copy.
	names := (locals collect: [:d | d name]) asSet.
	names addAll: parameterNames.
	parameters := parameterNames asSet.
	storage := Dictionary new.
	translated function ifNotNil: [:function |
		parameterNames with: function functionType parameterTypes do: [:name :type | storage at: name put: type]].
	automatic := parameters copy.
	locals do: [:d |
		d isStatic
			ifTrue: [(d initializer class == CDispatchTable) ifTrue: [names addAll: d initializer labels]]
			ifFalse: [automatic add: d name. storage at: d name put: d type]].
	addressed := Set new.
	incomingJumps := Dictionary new.
	dynamicJump := false.
	rejectCycles := true.
	hasLoop := false.
	reads := Dictionary new.
	serial := 0.
	captureNames := OrderedCollection new.
	self recordTree: translated body.
	hasLoop ifFalse: [^translated].
	body := self optimizeNode: translated body.
	body == translated body ifTrue: [^translated].
	^TCFunction new setFunction: aTCFunction function locals: locals body: body; yourself
!
captureNames
	^captureNames
!
optimizeNode: node
	(node isKindOf: CBlock) ifTrue: [^self optimizeBlock: node].
	^LTNativeTreeTransform map: node using: [:child | self optimizeNode: child]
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
			LTNativeTreeTransform visit: statement do: [:node |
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
	LTNativeTreeTransform visit: loop do: [:node |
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
	result := self reuseOnRejectIn: result invariant: invariant.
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
	LTNativeTreeTransform map: node using: [:child | self visitCurrentLoop: child do: action. child]
!
replace: key by: reference in: node invariant: invariant
	node ifNil: [^nil].
	(self keyOf: node invariant: invariant) = key ifTrue: [^reference].
	^LTNativeTreeTransform map: node using: [:child | self replace: key by: reference in: child invariant: invariant]
!
freshInvariantName
	| name |
	[serial := serial + 1.
	name := '__lt_invariant_' , serial printString.
	names includes: name] whileTrue.
	names add: name.
	^name
!
newTemporaryOf: type
	| name |
	name := self freshInvariantName.
	captureNames add: name.
	locals add: (CDeclaration name: name type: type initializer: nil).
	^CVarRef name: name type: type
! !

!LTNativeLoopOptimizer methodsFor: 'read-only reject cycles'!
reuseOnRejectIn: loop invariant: invariant
	"Reuse a load only on a read-only mismatch backedge. A match can clobber memory."
	| test match bound init step load use capture exit reject skip run |
	(rejectCycles and: [dynamicJump not and: [loop class == CFor]]) ifFalse: [^loop].
	match := loop body.
	[match class == CBlock and: [match statements size = 1]] whileTrue: [match := match statements first].
	(match class == CIf and: [match elseBlock isNil or: [match elseBlock isEmpty]]) ifFalse: [^loop].
	init := loop init.
	step := loop step.
	bound := loop condition.
	((self privateInduction: init operators: #('=')) and: [
		(self privateInduction: step operators: #('=' '+=' '-=')) and: [
			init left name = step left name and: [self rejectCycleBound: bound]]]) ifFalse: [^loop].
	test := match condition.
	(test class == CBinary and: [(#('==' '!!=') includes: test operator) and: [
		(self plainIndexedRead: test left) and: [(self plainIndexedRead: test right) and: [
			test left type sameAs: test right type]]]]) ifFalse: [^loop].
	load := self fixedRead: test left in: invariant.
	load ifNil: [load := self fixedRead: test right in: invariant].
	load ifNil: [^loop].
	use := self newTemporaryOf: load type.
	captureNames removeLast.
	capture := CExprStatement expression: (CBinary operator: '=' left: use right: load type: use type).
	exit := self freshInvariantName.
	reject := self oppositeOf: test left: (load == test left ifTrue: [use] ifFalse: [test left])
		right: (load == test right ifTrue: [use] ifFalse: [test right]).
	skip := CBlock new
		add: (CExprStatement expression: step);
		add: (CIf condition: (self oppositeOf: bound left: bound left right: bound right)
			then: (CBlock with: (CGoto label: exit)) else: nil);
		yourself.
	run := CBlock new
		add: capture;
		add: (CWhile condition: reject body: skip);
		add: match thenBlock;
		add: (CExprStatement expression: step);
		yourself.
	^CBlock new
		add: (CExprStatement expression: init);
		add: (CWhile condition: bound body: run);
		add: (CLabel name: exit);
		yourself
!
privateInduction: assignment operators: operators
	^assignment class == CBinary and: [(operators includes: assignment operator) and: [
		(assignment left class == CVarRef and: [self privateInteger: assignment left]) and: [
			self privateInteger: assignment right]]]
!
rejectCycleBound: comparison
	^comparison class == CBinary and: [(#('==' '!!=' '<' '<=' '>' '>=') includes: comparison operator) and: [
		(self privateInteger: comparison left) and: [self privateInteger: comparison right]]]
!
privateInteger: node
	(node type isInteger and: [self isOrdinaryWord: node type]) ifFalse: [^false].
	node class == CConst ifTrue: [^node value isInteger].
	^self privateVariable: node
!
privateVariable: node
	| type |
	(self isLocal: node) ifFalse: [^false].
	(addressed includes: node name) ifTrue: [^false].
	type := storage at: node name ifAbsent: [^false].
	^type = node type and: [self isOrdinaryWord: type]
!
isOrdinaryWord: type
	| base |
	(self isWord: type) ifFalse: [^false].
	base := type.
	[
		((base name beginsWith: 'atomic_') or: [
			(base name includesSubstring: '_Atomic') or: [base name includesSubstring: 'volatile']]) ifTrue: [^false].
		base isKindOf: CTypedefType
	] whileTrue: [base := base base].
	^true
!
plainIndexedRead: node
	| type base |
	node class == CIndex ifFalse: [^false].
	type := node type.
	base := node base.
	^(type isInteger and: [#(1 2) includes: type size]) and: [
		(self isOrdinaryWord: type) and: [
			(base type isPointer and: [self privateVariable: base]) and: [
				((self isOrdinaryWord: base type target) and: [type sameAs: base type target]) and: [
					self privateInteger: node index]]]]
!
fixedRead: node in: invariant
	^(node index class == CConst and: [invariant includes: node base name]) ifTrue: [node] ifFalse: [nil]
!
oppositeOf: comparison left: left right: right
	| pair |
	pair := #(('==' '!!=') ('!!=' '==') ('<' '>=') ('<=' '>') ('>' '<=') ('>=' '<'))
		detect: [:each | each first = comparison operator].
	^CBinary operator: pair last left: left right: right type: comparison type
! !

!LTNativeLoopOptimizer methodsFor: 'facts'!
recordTree: node
	self record: node.
	LTNativeTreeTransform map: node using: [:child | self recordTree: child. child]
		ifUnknown: [rejectCycles := false. node]
!
record: node
	(node isKindOf: CRaw) ifTrue: [rejectCycles := false].
	"An unmarked variable can still resolve to a module symbol."
	(node isKindOf: CVarRef) ifTrue: [names add: node name].
	((node isKindOf: CFor) or: [node isKindOf: CWhile]) ifTrue: [hasLoop := true].
	(node isKindOf: CUnary) ifTrue: [
		(node operator = '&' and: [self isLocal: node operand]) ifTrue: [
			addressed add: node operand name]].
	(node class == CLabel) ifTrue: [names add: node name].
	(node class == CLabelAddress) ifTrue: [names add: node targetLabel].
	(node isKindOf: CGoto) ifTrue: [
		node computed
			ifNil: [names add: node label. (incomingJumps at: node label ifAbsentPut: [OrderedCollection new]) add: node]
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
				LTNativeTreeTransform visit: value do: [:node |
					((self isLocal: node) and: [node name = assignment left name]) ifTrue: [
						aliases removeKey: name ifAbsent: []]]]]].
	changed ifFalse: [^body].
	"Remove a forwarded definition only if no other reference remains."
	aliases keysAndValuesDo: [:name :value |
		| original remaining |
		original := 0.
		remaining := 0.
		LTNativeTreeTransform visit: body do: [:node |
			((self isLocal: node) and: [node name = name]) ifTrue: [original := original + 1]].
		original = (reads at: name) ifTrue: [
			LTNativeTreeTransform visit: result do: [:node |
				((self isLocal: node) and: [node name = name]) ifTrue: [remaining := remaining + 1]].
			remaining = 1 ifTrue: [
				result statements removeAllSuchThat: [:statement |
					(self plainAssignment: statement) ifNil: [false] ifNotNil: [:assignment |
						assignment left name = name and: [assignment right == value]]]]]].
	^result
!
hasNoWritesIn: expression
	LTNativeTreeTransform visit: expression do: [:node |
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
	rewritten := LTNativeTreeTransform map: node using: [:child | self simplify: child aliases: available invariant: invariant].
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
