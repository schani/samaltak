TestCase subclass: #LTNativeAllocationTest
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!LTNativeAllocationTest methodsFor: 'building'!
word
	^CTypeRegistry default at: 'int64_t'
!
var: name
	^CVarRef name: name type: self word
!
assign: name value: expression
	^CExprStatement expression: (CBinary operator: '=' left: (self var: name) right: expression type: self word)
!
constant
	^CConst value: 17 type: self word
!
allocate: names in: body registers: registers
	^LTNativeAllocation new allocate: names body: body
		parameters: #() incoming: #() registers: registers dispatchTables: #()
!
backedgeBody: jump
	^CBlock new
		add: (self assign: 'kept' value: self constant);
		add: (CLabel name: 'again');
		add: (CExprStatement expression: (self var: 'kept'));
		add: (self assign: 'scratch' value: self constant);
		add: (CExprStatement expression: (self var: 'scratch'));
		add: jump;
		yourself
! !

!LTNativeAllocationTest methodsFor: 'tests'!
testManyDisjointLocalsReuseOneRegister
	| body names allocations |
	body := CBlock new.
	names := (1 to: 500) collect: [:i |
		| name |
		name := 'tmp_' , i printString.
		body add: (self assign: name value: self constant).
		body add: (CExprStatement expression: (self var: name)).
		name].
	allocations := self allocate: names in: body registers: #('%rbx').
	self assert: allocations size equals: names size.
	self assert: allocations values asSet equals: #('%rbx') asSet
!
testBackwardGotoKeepsValueLiveAcrossLaterWrite
	| body allocations |
	body := self backedgeBody: (CGoto label: 'again').
	allocations := self allocate: #('kept' 'scratch') in: body registers: #('%rbx').
	self assert: (allocations includesKey: 'kept').
	self deny: (allocations includesKey: 'scratch')
!
testNestedStatementExpressionKeepsLoopValueLive
	| inner expression body allocations |
	inner := CBlock new
		add: (CExprStatement expression: (self var: 'kept'));
		add: (self assign: 'scratch' value: self constant);
		yourself.
	expression := CStatementExpr block: inner result: (self var: 'scratch') type: self word.
	body := CBlock new
		add: (self assign: 'kept' value: self constant);
		add: (CWhile condition: nil body: (CBlock with: (CExprStatement expression: expression)));
		yourself.
	allocations := self allocate: #('kept' 'scratch') in: body registers: #('%rbx').
	self assert: (allocations includesKey: 'kept').
	self deny: (allocations includesKey: 'scratch')
!
testDispatchTableBackedgeAllowsOtherLocalsToReuse
	| type table jump body allocations |
	type := CArrayType of: (CPointerType to: (CTypeRegistry default at: 'void')) count: 1.
	table := (CDeclaration name: 'ops' type: type initializer: (CDispatchTable labels: #('again'))) beStatic; yourself.
	jump := CGoto computed: (CIndex base: (CVarRef name: 'ops' type: type)
		index: (CConst value: 0 type: self word) type: type target).
	body := self backedgeBody: jump.
	body
		add: (self assign: 'other' value: self constant);
		add: (CExprStatement expression: (self var: 'other')).
	allocations := LTNativeAllocation new allocate: #('kept' 'scratch' 'other') body: body
		parameters: #() incoming: #() registers: #('%rbx' '%r12') dispatchTables: {table}.
	self assert: (allocations at: 'kept') ~= (allocations at: 'scratch').
	self assert: (allocations at: 'scratch') equals: (allocations at: 'other')
!
testUnknownIndirectJumpDisablesReuse
	| body allocations |
	body := self backedgeBody: (CGoto computed: (self var: 'target')).
	allocations := self allocate: #('kept' 'scratch') in: body registers: #('%rbx').
	self assert: (allocations includesKey: 'kept').
	self deny: (allocations includesKey: 'scratch')
!
testArgumentsHaveDistinctEntryHomesAndPermitReuse
	| body allocations |
	body := CBlock new
		add: (CExprStatement expression: (self var: 'a'));
		add: (CExprStatement expression: (self var: 'b'));
		add: (CExprStatement expression: (self var: 'stack'));
		add: (self assign: 'tmp' value: self constant);
		add: (CReturn expression: (self var: 'tmp'));
		yourself.
	allocations := LTNativeAllocation new allocate: #('tmp' 'stack' 'b' 'a') body: body
		parameters: #('a' 'b' 'stack') incoming: #('%rdi' '%rsi' 0)
		registers: #('%rdi' '%rsi' '%rbx') dispatchTables: #().
	self assert: (allocations at: 'a') equals: '%rdi'.
	self assert: (allocations at: 'b') equals: '%rsi'.
	self assert: (allocations at: 'stack') equals: '%rbx'.
	self assert: (allocations at: 'tmp') equals: '%rdi'
!
testAddressedLocalCannotGetARegister
	| body allocations |
	body := CBlock new
		add: (self assign: 'addressed' value: self constant);
		add: (CExprStatement expression: (CUnary operator: '&' operand: (self var: 'addressed')
			type: (CPointerType to: self word)));
		add: (self assign: 'tmp' value: self constant);
		add: (CReturn expression: (self var: 'tmp'));
		yourself.
	allocations := self allocate: #('addressed' 'tmp') in: body registers: #('%rbx').
	self deny: (allocations includesKey: 'addressed').
	self assert: (allocations at: 'tmp') equals: '%rbx'
!
testForStepInterferesWithNextIteration
	| loop step body allocations |
	step := CBinary operator: '=' left: (self var: 'scratch') right: self constant type: self word.
	loop := CBlock new
		add: (CExprStatement expression: (self var: 'kept'));
		add: (CIf condition: (self var: 'flag') then: (CBlock with: CBreak new) else: nil);
		yourself.
	body := CBlock new
		add: (self assign: 'kept' value: self constant);
		add: (CFor init: self constant condition: (self var: 'flag') step: step body: loop);
		yourself.
	allocations := self allocate: #('kept' 'scratch') in: body registers: #('%rbx').
	self assert: (allocations includesKey: 'kept').
	self deny: (allocations includesKey: 'scratch')
!
testAtomicLocalCannotGetARegister
	| body type allocations |
	type := CTypeRegistry default at: 'atomic_int'.
	body := CBlock with: (CExprStatement expression: (CVarRef name: 'flag' type: type)).
	allocations := self allocate: #('flag') in: body registers: #('%rbx').
	self assert: allocations isEmpty
! !
