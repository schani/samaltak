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
promote: names in: body tables: tables
	^LTNativeAllocation new promote: names body: body parameters: #() incoming: #()
		dispatchTables: tables registers: #('%rdi') clobber: [:callee | true]
!
call
	^CExprStatement expression: (CCall function: 'foreign_call' arguments: #() type: self word)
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
!
testPromotesCallFreeSpillsInComputedDispatch
	| type table jump body promotion |
	type := CArrayType of: (CPointerType to: (CTypeRegistry default at: 'void')) count: 1.
	table := (CDeclaration name: 'ops' type: type initializer: (CDispatchTable labels: #('again'))) beStatic; yourself.
	jump := CGoto computed: (CIndex base: (CVarRef name: 'ops' type: type)
		index: (CConst value: 0 type: self word) type: type target).
	body := CBlock new
		add: self call;
		add: (CLabel name: 'again');
		add: (self assign: 'first' value: self constant);
		add: (CExprStatement expression: (self var: 'first'));
		add: (self assign: 'second' value: self constant);
		add: (CExprStatement expression: (self var: 'second'));
		add: jump;
		yourself.
	promotion := self promote: #('first' 'second') in: body tables: {table}.
	self assert: promotion first size equals: 2.
	self assert: promotion first values asSet equals: #('%rdi') asSet.
	self assert: (promotion second at: body statements first expression) isEmpty
!
testDoesNotPromoteUnsafeSpills
	| body promotion |
	body := CBlock new
		add: (self assign: 'crosses_call' value: self constant);
		add: self call;
		add: (CExprStatement expression: (self var: 'crosses_call'));
		add: (CIf condition: (self var: 'flag')
			then: (CBlock with: (self assign: 'possibly_undefined' value: self constant)) else: nil);
		add: (CExprStatement expression: (self var: 'possibly_undefined'));
		add: (self assign: 'addressed' value: self constant);
		add: (CExprStatement expression: (CUnary operator: '&' operand: (self var: 'addressed')
			type: (CPointerType to: self word)));
		add: (CExprStatement expression: (self var: 'addressed'));
		add: (self assign: 'far' value: self constant);
		yourself.
	1 to: 300 do: [:i | body add: (CLabel name: 'point_' , i printString)].
	body add: (CReturn expression: (self var: 'far')).
	promotion := self promote: #('crosses_call' 'possibly_undefined' 'addressed' 'far') in: body tables: #().
	self assert: promotion first isEmpty
!
testExistingLoopPromotionKeepsItsRegister
	| body loop promotion |
	loop := CBlock new
		add: (self assign: 'hot' value: self constant);
		add: (CExprStatement expression: (self var: 'hot'));
		add: (CExprStatement expression: (self var: 'hot'));
		yourself.
	body := CBlock new
		add: self call;
		add: (self assign: 'other' value: self constant);
		add: (CWhile condition: (self var: 'flag') body: loop);
		yourself.
	20 timesRepeat: [body add: (CExprStatement expression: (self var: 'other'))].
	promotion := self promote: #('other' 'hot') in: body tables: #().
	self assert: promotion first size equals: 1.
	self assert: (promotion first at: 'hot') equals: '%rdi'
!
testForStepBreakKeepsOuterValueLiveAcrossCall
	| call step outer body promotion |
	call := self call.
	step := CStatementExpr block: (CBlock with: CBreak new) result: self constant type: self word.
	outer := CBlock new.
	10 timesRepeat: [outer add: (CExprStatement expression: (self var: 'kept'))].
	outer
		add: (CFor init: self constant condition: (self var: 'flag') step: step body: (CBlock with: call));
		add: (self assign: 'kept' value: self constant);
		add: CBreak new.
	body := CBlock new
		add: (self assign: 'kept' value: self constant);
		add: (CWhile condition: nil body: outer);
		add: (CReturn expression: (self var: 'kept'));
		yourself.
	promotion := self promote: #('kept') in: body tables: #().
	self assert: (promotion first at: 'kept') equals: '%rdi'.
	self assert: (promotion second at: call expression) asArray equals: #('%rdi')
! !

LTNativeFunction subclass: #LTNativeRegisterMoveEmitter
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!LTNativeRegisterMoveEmitter methodsFor: 'testing'!
initialize
	super initialize.
	stream := WriteStream on: String new.
	parameters := #('start' 'base').
	types := Dictionary newFrom: {'start' -> self word. 'base' -> self word}.
	callerSlots := Dictionary newFrom: {'%rdi' -> '-8(%rbp)'. '%rsi' -> '-16(%rbp)'}.
	locations := Dictionary newFrom: {'start' -> '%rdi'. 'base' -> '%rsi'}
!
word
	^CTypeRegistry default at: 'int64_t'
!
incoming: sources homes: homes
	incomingLocations := sources.
	parameters with: homes do: [:n :r | locations at: n put: r].
	self loadParameters
!
callArguments: args preserving: preserved
	^self placeDirectArguments: args types: (args collect: [:a | self word])
		into: #('%rdi' '%rsi') preserving: preserved
!
spill: name type: type
	types at: name put: type.
	locations at: name put: '-24(%rbp)'
!
assembly
	^stream contents lines collect: [:line | line trimBoth]
! !

!LTNativeAllocationTest methodsFor: 'ABI register moves'!
testIncomingMoveReordersWithoutSpilling
	| emitter |
	emitter := LTNativeRegisterMoveEmitter new.
	emitter incoming: #('%r8' '%rdx') homes: #('%rdi' '%r8').
	self assert: emitter assembly asArray equals: #('movq %r8, %rdi' 'movq %rdx, %r8')
!
testIncomingMoveCycleUsesSavedSource
	| emitter |
	emitter := LTNativeRegisterMoveEmitter new.
	emitter incoming: #('%rdi' '%rsi') homes: #('%rsi' '%rdi').
	self assert: emitter assembly asArray equals: #('movq %rsi, -16(%rbp)' 'movq %rdi, %rsi' 'movq -16(%rbp), %rdi')
!
testDirectArgumentReadsOldDestinationAndPreservesIt
	| emitter offset |
	emitter := LTNativeRegisterMoveEmitter new.
	offset := CBinary operator: '+' left: (self var: 'start') right: self constant type: self word.
	self assert: (emitter callArguments: {self constant. offset} preserving: #('%rdi')).
	self assert: emitter assembly asArray equals: #('movq %rdi, -8(%rbp)' 'leaq 17(%rdi), %rsi' 'movq $17, %rdi')
!
testDirectArgumentCycleOrEffectFallsBackWithoutEmission
	| emitter call |
	emitter := LTNativeRegisterMoveEmitter new.
	self deny: (emitter callArguments: {self var: 'base'. self var: 'start'} preserving: #('%rdi')).
	call := CCall function: 'side_effect' arguments: #() type: self word.
	self deny: (emitter callArguments: {self constant. call} preserving: #('%rdi')).
	self assert: emitter assembly isEmpty
!
testDirectArgumentReadsBothAddressRegisters
	| pointer offset emitter |
	pointer := CPointerType to: self word.
	offset := CBinary operator: '+' left: (CVarRef name: 'start' type: pointer)
		right: (self var: 'base') type: pointer.
	emitter := LTNativeRegisterMoveEmitter new.
	self assert: (emitter callArguments: {self constant. offset} preserving: #()).
	self assert: emitter assembly asArray equals: #('leaq (%rdi,%rsi,8), %rsi' 'movq $17, %rdi').
	emitter := LTNativeRegisterMoveEmitter new.
	self assert: (emitter callArguments: {offset. self constant} preserving: #()).
	self assert: emitter assembly asArray equals: #('leaq (%rdi,%rsi,8), %rdi' 'movq $17, %rsi')
!
testIncomingMoveLoadsStackArgumentWithoutClobber
	| emitter |
	emitter := LTNativeRegisterMoveEmitter new.
	emitter incoming: #(0 '%rdi') homes: #('%rdi' '%rsi').
	self assert: emitter assembly asArray equals: #('movq %rdi, %rsi' 'movq 16(%rbp), %rdi')
!
testDirectArgumentLeavesSpillAndAtomicCastOnFallback
	| emitter atomic ref |
	emitter := LTNativeRegisterMoveEmitter new.
	emitter spill: 'base' type: self word.
	self deny: (emitter callArguments: {self constant. self var: 'base'} preserving: #('%rdi')).
	atomic := CTypedefType named: 'cell_value' for: (CTypeRegistry default at: 'atomic_int').
	emitter spill: 'base' type: atomic.
	ref := CCast to: self word operand: (CVarRef name: 'base' type: atomic).
	self deny: (emitter callArguments: {self constant. ref} preserving: #('%rdi')).
	self assert: emitter assembly isEmpty
! !
