!LTNativeFunction methodsFor: 'bulk fills'!
tryConstantArrayFill: loop
	| init test step induction type start bound delta limit final statements store dest base array element value first count |
	init := loop init.
	test := loop condition.
	step := loop step.
	((init class == CBinary and: [init operator = '=']) and: [test class == CBinary and: [step class == CBinary]]) ifFalse: [^false].
	induction := init left.
	(induction class == CVarRef and: [induction isGlobalReference not and: [
		(addressed includes: induction name) not and: [(self variableOperand: induction) notNil]]]) ifFalse: [^false].
	type := induction type.
	((self isFillInteger: type) and: [type = (self variableType: induction)]) ifFalse: [^false].
	((self fillReference: test left matches: induction) and: [
		self fillReference: step left matches: induction]) ifFalse: [^false].
	delta := self fillStep: step.
	delta isNil ifTrue: [^false].
	limit := delta = 1
		ifTrue: [test operator = '<=' ifTrue: [1] ifFalse: [test operator = '<' ifTrue: [0] ifFalse: [^false]]]
		ifFalse: [test operator = '>=' ifTrue: [-1] ifFalse: [test operator = '>' ifTrue: [0] ifFalse: [^false]]].
	start := self fillLiteral: init right.
	bound := self fillLiteral: test right.
	((type includes: start) and: [bound notNil]) ifFalse: [^false].
	type := self commonInteger: type with: test right type.
	((type includes: start) and: [type includes: bound]) ifFalse: [^false].
	final := bound + limit.
	count := (final - start) * delta max: 0.
	count = 0 ifTrue: [final := start].
	"Both endpoints must survive the induction update and comparison without wrapping."
	((type includes: final) and: [(induction type includes: final) and: [
		count = 0 or: [self fillStep: step covers: start to: final]]]) ifFalse: [^false].
	statements := loop body statements.
	statements size = 1 ifFalse: [^false].
	store := statements first.
	store class == CExprStatement ifFalse: [^false].
	store := store expression.
	(store class == CBinary and: [store operator = '=']) ifFalse: [^false].
	dest := store left.
	(dest class == CIndex and: [self fillReference: dest index matches: induction]) ifFalse: [^false].
	base := dest base.
	array := self fillArrayType: base.
	array isNil ifTrue: [^false].
	element := array element.
	((self isFillInteger: element) and: [dest type = element and: [
		array count <= (16r7FFFFFFF // element size)]]) ifFalse: [^false].
	value := self fillLiteral: store right.
	value isNil ifTrue: [^false].
	count > 0 ifTrue: [
		first := delta = 1 ifTrue: [start] ifFalse: [final + 1].
		(first >= 0 and: [first + count <= array count]) ifFalse: [^false].
		self emitArrayFill: base offset: first * element size count: count * element size
			width: element size value: value].
	self finishFill: induction at: final.
	^true
!
isFillInteger: type
	| base |
	base := type.
	[
		(base isConst or: [(base name beginsWith: 'atomic_') or: [base name includesSubstring: 'volatile']]) ifTrue: [^false].
		base isKindOf: CTypedefType
	] whileTrue: [base := base base].
	^base class == CIntegerType and: [#(1 2 4 8) includes: base size]
!
fillLiteral: node
	^(node class == CConst and: [(self isFillInteger: node type) and: [node type includes: node value]])
		ifTrue: [node value]
!
fillReference: node matches: variable
	^node class == CVarRef and: [node isGlobalReference not and: [
		node name = variable name and: [node type = variable type]]]
!
fillStep: step
	| op rhs |
	op := step operator.
	rhs := step right.
	op = '=' ifTrue: [
		(rhs class == CBinary and: [self fillReference: rhs left matches: step left]) ifFalse: [^nil].
		op := rhs operator , '='.
		rhs := rhs right].
	(self fillLiteral: rhs) = 1 ifFalse: [^nil].
	op = '+=' ifTrue: [^1].
	op = '-=' ifTrue: [^-1].
	^nil
!
fillStep: step covers: start to: final
	| rhs type |
	rhs := step right.
	step operator = '=' ifTrue: [
		((self isFillInteger: rhs type) and: [(rhs type includes: start) and: [rhs type includes: final]]) ifFalse: [^false].
		rhs := rhs right].
	type := self commonInteger: step left type with: rhs type.
	^(type includes: start) and: [type includes: final]
!
fillArrayType: base
	| type origin |
	base class == CVarRef ifFalse: [^nil].
	type := base type.
	(type class == CArrayType and: [type count isInteger and: [type count > 0]]) ifFalse: [^nil].
	base isGlobalReference
		ifTrue: [
			origin := base globalReference.
			((origin isKindOf: TGlobal) and: [origin type = type]) ifFalse: [^nil]]
		ifFalse: [
			((self variableType: base) = type and: [(self variableOperand: base) notNil and: [
				(parameters includes: base name) not]]) ifFalse: [^nil]].
	^type
!
finishFill: induction at: final
	| home |
	home := self registerOfVariable: induction.
	home
		ifNil: [
			self moveExpressionConstant: final.
			self storeNormalizedVariable: induction]
		ifNotNil: [self moveExpressionConstant: final into: home]
!
emitArrayFill: base offset: offset count: bytes width: width value: value
	| bits elementBits pattern tail byte |
	bits := width * 8.
	elementBits := value bitAnd: (1 bitShift: bits) - 1.
	pattern := 0.
	1 to: 8 by: width do: [:i | pattern := (pattern bitShift: bits) + elementBits].
	self addressOfVariable: base.
	self addAddressOffset: offset.
	bytes <= 16 ifTrue: [^self emitFillTail: bytes pattern: pattern at: '%rax'].
	"Only %rdi can be a local home. SysV requires DF clear."
	self emit: 'movq %rdi, %r10'.
	self emit: 'movq %rax, %rdi'.
	byte := pattern bitAnd: 255.
	(pattern = (byte * 16r0101010101010101))
		ifTrue: [
			self moveExpressionConstant: byte.
			self moveExpressionConstant: bytes into: '%rcx'.
			self emit: 'rep stosb']
		ifFalse: [
			self moveExpressionConstant: pattern.
			self moveExpressionConstant: bytes // 8 into: '%rcx'.
			self emit: 'rep stosq'.
			tail := bytes \\ 8.
			self emitFillTail: tail pattern: pattern at: '%rdi'].
	self emit: 'movq %r10, %rdi'
!
emitFillTail: bytes pattern: pattern at: register
	| offset width immediate source |
	offset := 0.
	[offset < bytes] whileTrue: [
		width := #(8 4 2 1) detect: [:n | n <= (bytes - offset)].
		immediate := self expressionImmediate: pattern for: (CIntegerType named: 'int' size: width signed: true).
		source := immediate ifNil: [self moveExpressionConstant: pattern into: '%rcx'. '%rcx'].
		self emit: 'mov' , (self suffixForBytes: width) , ' ' , source , ', ' ,
			offset printString , '(' , register , ')'.
		offset := offset + width]
! !
