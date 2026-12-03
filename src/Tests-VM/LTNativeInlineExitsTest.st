TestCase subclass: #LTNativeInlineExitsTest
	instanceVariableNames: 'word boolean result value argument inline join'
	classVariableNames: ''
	package: 'Tests-VM'!

!LTNativeInlineExitsTest methodsFor: 'building'!
setUp
	word := CTypeRegistry default at: 'int64_t'.
	boolean := CTypeRegistry default at: 'bool'.
	result := CVarRef name: 'result' type: word.
	value := CVarRef name: 'value' type: word.
	argument := CVarRef name: 'argument' type: word.
	join := CLabel name: 'done'.
	inline := CStatementExpr block: (CBlock new
		add: (CIf condition: argument then: (CBlock new
			add: (self assign: result to: (CConst value: -1 type: word));
			add: (CGoto label: join name); yourself) else: nil);
		add: (self assign: result to: argument);
		add: join; yourself)
		result: result type: word
!
assign: left to: right
	^CExprStatement expression: (CBinary operator: '=' left: left right: right type: left type)
!
guardedReturn
	^CBlock new add: (self assign: value to: inline);
		add: (CIf condition: (CBinary operator: '>=' left: value right: (CConst value: 0 type: word) type: boolean)
			then: (CBlock with: (CReturn expression: value)) else: nil);
		yourself
!
optimize: body locals: declarations
	| f |
	f := TCFunction new setFunction: nil locals: (declarations collect: [:v |
		CDeclaration name: v name type: v type initializer: nil]) body: body; yourself.
	^(LTNativeInlineExits new optimize: f) body
! !

!LTNativeInlineExitsTest methodsFor: 'tests'!
testKnownFalseReturnTestDisappears
	| body replacement |
	body := self guardedReturn.
	replacement := self optimize: body locals: {value. result. argument}.
	self assert: replacement statements first thenBlock statements size equals: 1.
	self assert: replacement statements first thenBlock statements first class equals: CGoto.
	self assert: replacement statements second condition left equals: argument.
	self assert: replacement statements second thenBlock statements first expression equals: argument.
	self assert: replacement statements last equals: join.
	self assert: body statements first expression right equals: inline
!
testOtherReadBlocksElimination
	| body |
	body := self guardedReturn add: (CReturn expression: value); yourself.
	self assert: (self optimize: body locals: {value. result. argument}) == body
!
testOtherJumpToJoinBlocksElimination
	| body |
	body := CBlock new add: (CGoto label: join name); addAll: self guardedReturn statements; yourself.
	self assert: (self optimize: body locals: {value. result. argument}) == body
!
testBooleanConditionKeepsEffectsAndShortCircuit
	| call booleanResult block condition body replacement seen |
	booleanResult := CVarRef name: 'flag' type: boolean.
	call := CCall function: 'change' arguments: #() type: boolean.
	block := CBlock new add: (self assign: booleanResult to: call); add: join; yourself.
	condition := CBinary operator: '&&' left: argument
		right: (CStatementExpr block: block result: booleanResult type: boolean) type: boolean.
	body := CBlock with: (CIf condition: condition then: (CBlock with: (CReturn expression: argument)) else: nil).
	replacement := self optimize: body locals: {argument. booleanResult}.
	self assert: replacement statements first condition equals: argument.
	seen := 0.
	LTNativeTreeTransform visit: replacement do: [:node |
		node == call ifTrue: [seen := seen + 1].
		self deny: node == booleanResult].
	self assert: seen equals: 1
!
testAtomicResultIsNotRemoved
	| atomic types |
	atomic := CTypeRegistry default at: 'atomic_bool'.
	types := {atomic. CTypedefType named: 'flag_t' for: atomic.
		CTypedefType named: 'nested_flag_t' for: (CConstType on: atomic)}.
	types do: [:type |
		| local expr body |
		local := CVarRef name: 'flag' type: type.
		expr := CStatementExpr block: (CBlock new
			add: (self assign: local to: (CConst value: true type: boolean));
			add: join; yourself) result: local type: type.
		body := CBlock with: (CIf condition: expr
			then: (CBlock with: (CReturn expression: argument)) else: nil).
		self assert: (self optimize: body locals: {local. argument}) == body]
!
testAtomicIntegerResultBehindPlainReferenceIsNotRemoved
	| body atomic |
	atomic := CVarRef name: result name type: (CIntegerType named: 'atomic_word' size: 8 signed: true).
	body := self guardedReturn.
	self assert: (self optimize: body locals: {value. atomic. argument}) == body
!
testNonBooleanAssignmentDoesNotBypassConversion
	| local expr body |
	local := CVarRef name: 'flag' type: boolean.
	expr := CStatementExpr block: (CBlock new
		add: (self assign: local to: (CConst value: 2 type: word));
		add: join; yourself) result: local type: boolean.
	body := CBlock with: (CIf condition: expr
		then: (CBlock with: (CReturn expression: argument)) else: nil).
	self assert: (self optimize: body locals: {local. argument}) == body
! !
