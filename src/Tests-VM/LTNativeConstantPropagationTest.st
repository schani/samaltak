TestCase subclass: #LTNativeConstantPropagationTest
	instanceVariableNames: 'types int u64 x y unknown declarations'
	classVariableNames: ''
	package: 'Tests-VM'!

!LTNativeConstantPropagationTest methodsFor: 'building'!
setUp
	types := CTypeRegistry default.
	int := types at: 'int'.
	u64 := types at: 'uint64_t'.
	declarations := OrderedCollection new.
	x := self local: 'x' type: int.
	y := self local: 'y' type: u64.
	unknown := (CVarRef name: 'unknown' type: int) beGlobalReference; yourself
!
local: name type: type
	declarations add: (CDeclaration name: name type: type initializer: nil).
	^CVarRef name: name type: type
!
binary: op left: left right: right type: type
	^CBinary operator: op left: left right: right type: type
!
set: left to: right
	^CExprStatement expression: (self binary: '=' left: left right: right type: left type)
!
num: number
	^CConst value: number type: int
!
block: statements
	^CBlock new addAll: statements; yourself
!
optimize: statements
	| fn body |
	body := self block: statements.
	fn := TCFunction new setFunction: nil locals: declarations body: body; yourself.
	^(LTNativeConstantPropagation new optimize: fn) body statements
! !

!LTNativeConstantPropagationTest methodsFor: 'tests'!
testPackBytesIntoGuard
	| statements update index shift guard store result |
	statements := OrderedCollection with: (self set: x to: (self num: 0))
		with: (self set: y to: (self num: 0)).
	#(73 193 204 63) do: [:byte |
		index := self binary: '*' left: (self num: 8) right: x type: int.
		shift := self binary: '<<' left: (CConst value: byte type: (types at: 'int64_t'))
			right: index type: (types at: 'int64_t').
		update := self binary: '|' left: y right: shift type: u64.
		statements add: (self set: y to: update).
		statements add: (self set: x to: (self binary: '+' left: x right: (self num: 1) type: int))].
	store := self set: ((CVarRef name: 'out' type: u64) beGlobalReference; yourself) to: y.
	guard := CIf condition: unknown then: (self block: {store}) else: (self block: {CReturn expression: x}).
	statements add: guard.
	result := self optimize: statements.
	self assert: result size equals: 1.
	self assert: result first thenBlock statements first expression right value equals: 16r3FCCC149.
	self assert: result first elseBlock statements first expression value equals: 4.
	self assert: guard thenBlock statements first expression right == y
!
testIntegerConversions
	| narrow flag signed unsigned cmp sum result |
	narrow := self local: 'narrow' type: (types at: 'uint8_t').
	flag := self local: 'flag' type: (types at: 'bool').
	signed := self local: 'signed' type: (types at: 'int8_t').
	unsigned := self local: 'unsigned' type: (types at: 'uint32_t').
	cmp := self binary: '<' left: unsigned right: (self num: -1) type: int.
	sum := self binary: '+' left: narrow right: signed type: int.
	result := self optimize: {
		self set: narrow to: (self num: -1).
		self set: signed to: (CCast to: signed type operand: (self num: 255)).
		self set: unsigned to: (self num: -2).
		self set: flag to: cmp.
		self set: x to: sum.
		CReturn expression: (self binary: '+' left: x right: flag type: int)}.
	self assert: result size equals: 1.
	self assert: result first expression value equals: 255
!
testUnsignedWrapAndSignedDivision
	| unsigned sum div rem result |
	unsigned := self local: 'unsigned' type: (types at: 'uint32_t').
	sum := self binary: '+' left: unsigned right: (self num: 2) type: unsigned type.
	div := self binary: '/' left: x right: (self num: 3) type: int.
	rem := self binary: '%' left: x right: (self num: 3) type: int.
	result := self optimize: {
		self set: unsigned to: (self num: -1).
		self set: x to: (self num: -7).
		CReturn expression: (self binary: '+' left: sum
			right: (self binary: '+' left: div right: rem type: int) type: unsigned type)}.
	self assert: result size equals: 1.
	self assert: result first expression value equals: 16rFFFFFFFE
!
testDoNotFoldUndefinedArithmetic
	#(('+' 2147483647 1) ('-' -2147483648 1) ('*' 2147483647 2)
		('<<' 1 32) ('<<' 1 -1) ('<<' 1 31) ('<<' -1 1) ('>>' 1 2147483647)
		('/' 3 0) ('/' -2147483648 -1) ('%' -2147483648 -1)) do: [:row |
		| expr result |
		expr := self binary: row first left: x right: (self num: row third) type: int.
		result := self optimize: {self set: x to: (self num: row second). self set: x to: expr}.
		self assert: result size equals: 1.
		self assert: result first expression right class equals: CBinary.
		self assert: result first expression right operator equals: row first].
	self assert: (self optimize: {
		self set: x to: (self num: -2147483648).
		CReturn expression: (CUnary operator: '-' operand: x type: int)}) first expression class equals: CUnary
!
testPropagateReadAcrossCallButNotWritePosition
	| call store result |
	call := CExprStatement expression: (CCall function: 'observe' arguments: {x} type: int).
	store := self set: (CIndex base: (CVarRef name: 'ptr' type: int pointer) index: x type: int) to: x.
	result := self optimize: {self set: x to: (self num: 7). call. store. CReturn expression: x}.
	self assert: result size equals: 4.
	self assert: result second expression arguments first value equals: 7.
	self assert: result third expression left == store expression left.
	self assert: result third expression right value equals: 7.
	self assert: result last expression value equals: 7
!
testDifferentBranchValuesDoNotEscape
	| cond result |
	cond := CIf condition: unknown
		then: (self block: {self set: x to: (self num: 6). self set: unknown to: x})
		else: (self block: {self set: unknown to: x}).
	result := self optimize: {self set: x to: (self num: 5). cond. CReturn expression: x}.
	self assert: result size equals: 3.
	self assert: result second thenBlock statements last expression right value equals: 6.
	self assert: result second elseBlock statements last expression right value equals: 5.
	self assert: result last expression == x
!
testExternalEntryPreventsPropagation
	| label direct indirect |
	label := CLabel name: 'inside'.
	direct := CGoto label: label name.
	indirect := CGoto computed: (CLabelAddress label: label name).
	{direct. indirect} do: [:jump |
		| cond result |
		cond := CIf condition: unknown then: (self block: {label. CReturn expression: x}) else: nil.
		result := self optimize: {
			self set: x to: (self num: 5).
			CIf condition: unknown then: (self block: {jump}) else: nil.
			self set: x to: (self num: 6).
			cond}.
		self assert: result size equals: 4.
		self assert: result last == cond]
!
testLoopAndStatementExpressionAreBarriers
	| loop inner expr result |
	loop := CWhile condition: x body: (self block: {
		self set: x to: (self binary: '-' left: x right: (self num: 1) type: int)}).
	inner := self block: {self set: x to: (self num: 20)}.
	expr := CStatementExpr block: inner result: x type: int.
	result := self optimize: {self set: x to: (self num: 7). loop.
		self set: x to: (self num: 8). self set: unknown to: expr. CReturn expression: x}.
	self assert: result size equals: 5.
	self assert: result second == loop.
	self assert: result fourth expression right == expr.
	self assert: result last expression == x
!
testNestedAssignmentPreventsOperandPropagation
	| expr result |
	expr := self binary: '+' left: (self binary: '=' left: x right: (self num: 20) type: int)
		right: x type: int.
	result := self optimize: {self set: x to: (self num: 7). self set: unknown to: expr. CReturn expression: x}.
	self assert: result size equals: 3.
	self assert: result second expression right == expr.
	self assert: result last expression == x
!
testAddressAndQualifiedStorageExcluded
	| address call result |
	address := CUnary operator: '&' operand: x type: int pointer.
	call := CExprStatement expression: (CCall function: 'modify' arguments: {address} type: int).
	result := self optimize: {self set: x to: (self num: 7). call. CReturn expression: x}.
	self assert: result size equals: 3.
	self assert: result last expression == x.
	{CTypedefType named: 'wrapped' for: (types at: 'atomic_int').
	 CTypedefType named: 'volatile int' for: int.
	 CConstType on: int} do: [:type |
		| qualified |
		qualified := self local: type name type: type.
		result := self optimize: {self set: qualified to: (self num: 7). CReturn expression: qualified}.
		self assert: result size equals: 2.
		self assert: result last expression == qualified]
!
testAlternateTypeCanAddressLocalImplicitly
	| overlay member result |
	overlay := CVarRef name: x name type: (types parse: 'struct timespec').
	member := CMember base: overlay field: 'tv_sec' arrow: false type: int.
	result := self optimize: {self set: x to: (self num: 7).
		self set: member to: (self num: 9). CReturn expression: x}.
	self assert: result size equals: 3.
	self assert: result last expression == x
!
testAddressEscapesInStatementExpression
	| address expr result |
	address := CUnary operator: '&' operand: x type: int pointer.
	expr := CStatementExpr block: (self block: {}) result: address type: address type.
	result := self optimize: {self set: x to: (self num: 7).
		CExprStatement expression: (CCall function: 'modify' arguments: {expr} type: int).
		self set: x to: (self num: 9). CReturn expression: x}.
	self assert: result size equals: 4.
	self assert: result last expression == x
!
testOverlappedConstantStore
	| first final tail result |
	first := self set: x to: (self num: 1).
	final := self set: x to: (self num: 2).
	tail := CWhile condition: unknown body: (self block: {CReturn expression: x}).
	result := self optimize: {first. self set: y to: (CConst value: 8 type: u64). final. tail}.
	self assert: result asArray equals: {final. tail}.
	result := self optimize: {first. CLabel name: 'alternate'. final. tail}.
	self assert: result size equals: 4
!
testCompoundAssignmentNarrows
	| narrow update result |
	narrow := self local: 'narrow' type: (types at: 'uint8_t').
	update := CExprStatement expression: (self binary: '+=' left: narrow
		right: (self num: 3) type: narrow type).
	result := self optimize: {self set: narrow to: (self num: 254). update. CReturn expression: narrow}.
	self assert: result size equals: 1.
	self assert: result first expression value equals: 1
!
testUnknownLocalValueKillsFact
	| result |
	result := self optimize: {
		self set: x to: (self num: 7).
		self set: x to: unknown.
		CReturn expression: x}.
	self assert: result last expression == x
!
testKnownGuardDoesNotDeleteArmOrTrap
	| guard condition trap result |
	trap := CExprStatement expression: (CRaw text: '__builtin_unreachable()' type: (types at: 'void')).
	condition := self binary: '==' left: x right: (self num: 6) type: int.
	guard := CIf condition: condition then: (self block: {trap}) else: nil.
	result := self optimize: {self set: x to: (self num: 7). guard}.
	self assert: result first condition value equals: 0.
	self assert: result first thenBlock statements first == trap
!
testDeepTreeBailsOut
	| expr result |
	expr := x.
	145 timesRepeat: [expr := CUnary operator: '+' operand: expr type: int].
	result := self optimize: {self set: x to: (self num: 7). CReturn expression: expr}.
	self assert: result size equals: 2.
	self assert: result last expression == expr
!
testOpaqueTreeIsUnchanged
	| result |
	result := self optimize: {self set: x to: (self num: 7). CReturn expression: x.
		CExprStatement expression: (CRaw text: 'opaque(x)' type: int)}.
	self assert: result size equals: 3.
	self assert: result second expression == x
! !
