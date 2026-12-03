TestCase subclass: #LTNativeLocalForwardingTest
	instanceVariableNames: 'temp index base byte zero one load save'
	classVariableNames: ''
	package: 'Tests-VM'!

!LTNativeLocalForwardingTest methodsFor: 'building'!
setUp
	byte := CTypeRegistry default at: 'uint8_t'.
	temp := CVarRef name: 'v' type: byte.
	index := CVarRef name: 'i' type: (CTypeRegistry default at: 'int64_t').
	base := CVarRef name: 'p' type: byte pointer.
	zero := CConst value: 0 type: index type.
	one := CConst value: 1 type: index type.
	load := CIndex base: base index: zero type: byte.
	save := self assign: temp from: load
!
assign: lhs from: rhs
	^CExprStatement expression: (CBinary operator: '=' left: lhs right: rhs type: lhs type)
!
binary: op with: rhs
	^CBinary operator: op left: index right: rhs type: index type
!
block: statements
	^CBlock new addAll: statements; yourself
!
forward: body
	| fn |
	fn := TCFunction new setFunction: nil
		locals: {CDeclaration name: temp name type: temp type initializer: nil} body: body; yourself.
	^(LTNativeLocalForwarding new optimize: fn parameters: {index name -> index type. base name -> base type}) body
! !

!LTNativeLocalForwardingTest methodsFor: 'tests'!
testSinkLoadThroughIndependentPlainAssignment
	| update store body changed |
	update := self assign: index from: (self binary: '+' with: one).
	store := self assign: (CIndex base: base index: index type: byte) from: temp.
	body := self block: {save. update. store}.
	changed := self forward: body.
	self assert: body statements size equals: 3.
	self assert: changed statements size equals: 2.
	self assert: changed statements first == update.
	self assert: changed statements last expression right == load
!
testForwardIntoStatementExpressionResult
	| block expr result |
	block := self block: {save}.
	expr := CStatementExpr block: block result: temp type: byte.
	result := (self forward: (self block: {CReturn expression: expr})) statements last expression.
	self assert: result block isEmpty.
	self assert: result result == load.
	self assert: block statements size equals: 1
!
testPreserveNarrowing
	| result |
	result := (self forward: (self block: {self assign: temp from: index. CReturn expression: temp}))
		statements last expression.
	self assert: result class equals: CCast.
	self assert: result type equals: byte.
	self assert: result operand == index
!
testDoNotMovePastEffects
	| global division branch call body |
	global := (CVarRef name: 'global' type: index type) beGlobalReference; yourself.
	division := self assign: index from: (self binary: '/' with: one).
	branch := CIf condition: index then: (CBlock new) else: nil.
	call := CExprStatement expression: (CCall function: 'external' arguments: #() type: byte).
	{division. branch. call. self assign: index from: global.
	 self assign: load from: one. CLabel name: 'entry'} do: [:barrier |
		body := self block: {save. barrier. CReturn expression: temp}.
		self assert: (self forward: body) == body]
!
testDontMoveAcrossOperandMutation
	| body |
	body := self block: {save. self assign: base from: (CConst value: 0 type: base type).
		CReturn expression: temp}.
	self assert: (self forward: body) == body
!
testAddressTakenOrAdditionalReadOrWriteDisqualifies
	| address body |
	address := CUnary operator: '&' operand: temp type: byte pointer.
	{CExprStatement expression: address. CReturn expression: temp. save} do: [:later |
		body := self block: {save. CReturn expression: temp. later}.
		self assert: (self forward: body) == body]
!
testDontMoveIntoConditionalUse
	| choice body |
	choice := CConditional condition: index ifTrue: temp ifFalse: one type: byte.
	body := self block: {save. CReturn expression: choice}.
	self assert: (self forward: body) == body
!
testDontMoveBeforeAnotherLoad
	| sum body |
	sum := CBinary operator: '+' left: load right: temp type: byte.
	body := self block: {save. CReturn expression: sum}.
	self assert: (self forward: body) == body
!
testOnlyEagerControlOperandsCanConsume
	| condition jump body output |
	condition := CIf condition: temp then: CBlock new else: nil.
	jump := CGoto computed: (CCast to: base type operand: temp).
	{condition. jump} do: [:sink |
		body := self block: {save. sink}.
		output := self forward: body.
		self assert: output statements size equals: 1].
	self assert: (self forward: (self block: {save. condition})) statements first condition == load.
	self assert: (self forward: (self block: {save. jump})) statements first computed operand == load
!
testOpaqueNodeCanHideAnotherUse
	| body |
	body := self block: {save. CReturn expression: temp.
		CExprStatement expression: (CRaw pureText: 'opaque(v)' type: byte)}.
	self assert: (self forward: body) == body
!
testLongChainStaysBounded
	| block declarations previous fn result additions |
	block := CBlock new.
	declarations := OrderedCollection new.
	previous := index.
	1 to: 160 do: [:i |
		| next sum |
		next := CVarRef name: 't', i printString type: index type.
		declarations add: (CDeclaration name: next name type: next type initializer: nil).
		sum := CBinary operator: '+' left: previous right: one type: index type.
		block add: (self assign: next from: sum).
		previous := next].
	block add: (CReturn expression: previous).
	fn := TCFunction new setFunction: nil locals: declarations body: block; yourself.
	result := (LTNativeLocalForwarding new optimize: fn parameters: {index name -> index type}) body.
	self assert: result statements size < 80.
	self assert: result statements size > 1.
	self assert: block statements size equals: 161.
	additions := 0.
	result statements do: [:statement |
		| expression count |
		expression := statement expression.
		statement class == CExprStatement ifTrue: [expression := expression right].
		count := 0.
		LTNativeTreeTransform visit: expression do: [:node |
			count := count + 1.
			(node class == CBinary and: [node operator = '+']) ifTrue: [additions := additions + 1]].
		self assert: count <= 24].
	self assert: additions equals: 160
!
testDoNotForwardQualifiedLocals
	| atomic volatile body |
	atomic := CTypedefType named: 'wrapped_atomic' for: (CTypeRegistry default at: 'atomic_int').
	volatile := CTypedefType named: 'volatile uint8_t' for: byte.
	{atomic. volatile} do: [:type |
		temp := CVarRef name: 'v' type: type.
		body := self block: {self assign: temp from: (CConst value: 1 type: type).
			CReturn expression: temp}.
		self assert: (self forward: body) == body]
! !
