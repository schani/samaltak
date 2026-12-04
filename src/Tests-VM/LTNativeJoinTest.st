TestCase subclass: #LTNativeJoinTest
	instanceVariableNames: 'word byte bool left right choice x y tmp target homes types'
	classVariableNames: ''
	package: 'Tests-VM'!

!LTNativeJoinTest methodsFor: 'fixtures'!
setUp
	word := CIntegerType named: 'uint64_t' size: 8 signed: false.
	byte := CIntegerType named: 'int8_t' size: 1 signed: true.
	bool := CBoolType new.
	homes := Dictionary new.
	types := Dictionary new.
	left := self local: 'left' type: word pointer at: '%rdi'.
	right := self local: 'right' type: word pointer at: '%rsi'.
	choice := self local: 'choice' type: bool at: '%r8'.
	x := self local: 'x' type: word at: '-8(%rbp)'.
	y := self local: 'y' type: word at: '-16(%rbp)'.
	tmp := self local: 'tmp' type: word at: '-24(%rbp)'
!
local: name type: type at: home
	types at: name put: type.
	homes at: name put: home.
	^CVarRef name: name type: type
!
number: number
	^CConst value: number type: word
!
wordAt: pointer
	^CIndex base: pointer index: (self number: 0) type: word
!
set: variable to: expression
	^CExprStatement expression: (CBinary operator: '=' left: variable right: expression type: variable type)
!
goto: name
	^CGoto label: name
!
return: expression
	^CReturn expression: expression
!
body: statements
	^CBlock new addAll: statements; yourself
!
plan: body
	target := LTNativeJoinLowering new on: self types: types homes: homes escaped: Set new body: body.
	^target plan: body statements from: 1 to: body statements size
!
module
	^self
!
validateSymbol: name
	^name
!
returnType
	^word
!
scalarConstant: node
	^node class == CConst ifTrue: [node value] ifFalse: [nil]
!
pointerScale: pointerType
	^pointerType target size
!
signedBits: value width: bits
	^value
!
storageTypeOfExpression: node
	^node type
!
isExpressionComparison: operator
	^operator = '=='
!
commonInteger: left with: right
	^word
!
expressionConditionFor: operator signed: signed reversed: reversed
	^'e'
! !

!LTNativeJoinTest methodsFor: 'tests'!
testNamedJoinGetsDifferentVersionsInOneRegister
	| body condition graph join incoming argument |
	condition := CIf condition: choice then: (self body: {
		self set: x to: (self wordAt: left).
		self goto: 'merge'}) else: nil.
	body := self body: {
		condition.
		self set: x to: (self wordAt: right).
		CLabel name: 'merge'.
		self return: x}.
	graph := self plan: body.
	self assert: graph notNil.
	join := graph blocks detect: [:block | block name = 'merge'].
	incoming := OrderedCollection new.
	graph blocks do: [:block |
		block edges do: [:edge | edge target == join ifTrue: [incoming add: edge]]].
	self assert: join parameters size equals: 1.
	argument := join parameters first.
	self assert: argument type equals: word.
	self assert: incoming size equals: 2.
	self deny: incoming first arguments first root == incoming second arguments first root.
	incoming do: [:edge |
		self assert: edge arguments first root opcode equals: #load.
		self assert: edge arguments first root binding equals: argument binding.
		self assert: edge writes isEmpty.
		self assert: edge copies isEmpty]
!
testLoopRenamesSwappedArguments
	| graph header backEdge copies |
	graph := self plan: (self body: {
		self set: x to: (self wordAt: left).
		self set: y to: (self wordAt: right).
		CLabel name: 'loop'.
		CIf condition: choice then: (self body: {self return: x}) else: nil.
		self set: tmp to: x.
		self set: x to: y.
		self set: y to: tmp.
		self goto: 'loop'}).
	self assert: graph notNil.
	header := graph blocks detect: [:block | block name = 'loop'].
	backEdge := graph blocks last edges first.
	self assert: backEdge target == header.
	copies := backEdge copies.
	self assert: copies size equals: 1.
	self assert: copies first third equals: #swap
!
testParallelCopiesPreserveFanoutBeforeCycle
	| moves copies |
	moves := {
		{'%rax'. '%rcx'. word}.
		{'%rcx'. '%rax'. word}.
		{'%rdx'. '%rax'. word}}.
	copies := LTNativeJoinAllocation new parallelCopies: moves.
	self assert: copies size equals: 2.
	self assert: copies first first equals: '%rdx'.
	self assert: copies second third equals: #swap
!
testMalformedIndirectReadRemainsLegacyEvenIfUnused
	| graph malformed badStmt |
	malformed := CIndex base: left index: (self number: 0) type: byte.
	badStmt := self set: x to: malformed.
	graph := self plan: (self body: {
		badStmt.
		self set: x to: (self wordAt: left).
		CLabel name: 'merge'.
		self return: x}).
	self assert: graph notNil.
	self assert: (graph blocks anySatisfy: [:block | block legacy == badStmt])
! !

!LTNativeJoinTest methodsFor: 'tests'!
testExternalExitPublishesValueForOpaqueEntry
	| body graph exit publish |
	body := self body: {
		CIf condition: choice
			then: (self body: {self set: x to: (self wordAt: left)})
			else: (self body: {self set: x to: (self wordAt: right)}).
		self set: (self wordAt: right) to: x.
		CIf condition: choice then: (self body: {self goto: 'outside'}) else: nil.
		CIf condition: (CBinary operator: '/' left: (self wordAt: left) right: (self number: 7) type: word)
			then: (self body: {CLabel name: 'interior'. self return: x}) else: nil.
		self return: (self number: 0).
		CLabel name: 'outside'.
		self goto: 'interior'}.
	target := LTNativeJoinLowering new on: self types: types homes: homes escaped: Set new body: body.
	graph := target plan: body statements from: 1 to: 5.
	self assert: graph notNil.
	exit := graph blocks detect: [:block |
		block edges anySatisfy: [:edge | edge target name = 'outside']].
	publish := exit edges detect: [:edge | edge target name = 'outside'].
	self assert: (publish writes anySatisfy: [:store | store first = (homes at: 'x')])
! !
