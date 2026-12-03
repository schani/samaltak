TestCase subclass: #LTNativeLoopOptimizerTest
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!LTNativeLoopOptimizerTest methodsFor: 'building'!
word
	^CTypeRegistry default at: 'int64_t'
!
pointer
	^CPointerType to: (CTypeRegistry default at: 'uint8_t')
!
word: name
	^CVarRef name: name type: self word
!
constant: value
	^CConst value: value type: self word
!
binary: operator left: left right: right
	^CBinary operator: operator left: left right: right type: left type
!
assignmentTo: local value: value
	^CExprStatement expression: (self binary: '=' left: local right: value)
!
repeatedInLoop: expression
	^CWhile condition: (self word: 'run') body: (CBlock new
		add: (CExprStatement expression: expression);
		add: (CExprStatement expression: expression);
		yourself)
!
optimize: body parameters: parameters locals: variables
	| function declarations |
	declarations := variables collect: [:v | CDeclaration name: v name type: v type initializer: nil].
	function := TCFunction new setFunction: nil locals: declarations body: body; yourself.
	^LTNativeLoopOptimizer new optimize: function parameters: parameters
! !

!LTNativeLoopOptimizerTest methodsFor: 'tests'!
testFactorInvariantPointerBaseThroughPrefixTemporaries
	| base index width position distance load loop body output capture expressions |
	base := CVarRef name: 'base' type: self pointer.
	index := self word: 'index'.
	width := self word: 'width'.
	position := CVarRef name: 'position' type: self pointer.
	distance := self word: 'distance'.
	load := CUnary operator: '*' operand: (self binary: '+' left: position right: distance) type: self pointer target.
	loop := CWhile condition: (self word: 'run') body: (CBlock new
		add: (self assignmentTo: position value: (self binary: '+' left: base right: index));
		add: (self assignmentTo: distance value: (self binary: '-' left: width right: (self constant: 1)));
		add: (self assignmentTo: (self word: 'result') value: load);
		add: (self assignmentTo: index value: (self binary: '+' left: index right: (self constant: 1)));
		yourself).
	body := CBlock with: loop.
	output := self optimize: body parameters: #('base' 'index' 'width' 'run')
		locals: {position. distance. self word: 'result'}.
	self assert: body statements size equals: 1.
	self assert: output body statements size equals: 2.
	capture := output body statements first expression.
	self assert: capture right cString equals: 'base + (width - 1LL)'.
	expressions := output body statements last body statements.
	self assert: expressions size equals: 3.
	self assert: expressions second expression right operand left name equals: capture left name.
	self assert: expressions second expression right operand right name equals: 'index'
!
testWideConstantIsCached
	| body output |
	body := CBlock with: (self repeatedInLoop: (self constant: 16r7F7F7F7F7F7F7F7F)).
	output := self optimize: body parameters: #('run') locals: #().
	self assert: output body statements size equals: 2.
	self assert: output body statements first expression right value equals: 16r7F7F7F7F7F7F7F7F
!
testDivisionAndLoadAreNotSpeculated
	| division load body base |
	base := CVarRef name: 'base' type: self pointer.
	division := self binary: '/' left: (self word: 'numerator') right: (self word: 'denominator').
	load := CIndex base: base index: (self constant: 0) type: self pointer target.
	body := CBlock new add: (self repeatedInLoop: division); add: (self repeatedInLoop: load); yourself.
	self assert: ((self optimize: body parameters: #('numerator' 'denominator' 'base' 'run') locals: #()) body == body)
!
testMutatedParameterIsNotInvariant
	| value sum loop body |
	value := self word: 'value'.
	sum := self binary: '+' left: value right: (self constant: 1).
	loop := self repeatedInLoop: sum.
	loop body add: (self assignmentTo: value value: sum).
	body := CBlock with: loop.
	self assert: ((self optimize: body parameters: #('value' 'run') locals: #()) body == body)
!
testForInitializerCanChangeAParameter
	| value repeated loop body |
	value := self word: 'value'.
	repeated := self repeatedInLoop: (self binary: '+' left: value right: (self constant: 1)).
	loop := CFor init: (self assignmentTo: value value: (self constant: 3)) expression
		condition: repeated condition step: nil body: repeated body.
	body := CBlock with: loop.
	self assert: ((self optimize: body parameters: #('value' 'run') locals: #()) body == body)
!
testAddressTakenParameterIsNotInvariant
	| value sum address loop body |
	value := self word: 'value'.
	sum := self binary: '+' left: value right: (self constant: 1).
	address := CUnary operator: '&' operand: value type: (CPointerType to: self word).
	loop := self repeatedInLoop: sum.
	loop body add: (CExprStatement expression: (CCall function: 'change' arguments: {address} type: self word)).
	body := CBlock with: loop.
	self assert: ((self optimize: body parameters: #('value' 'run') locals: #()) body == body)
!
testLoopPreheaderUsesOnlyDefinitelyAssignedLocals
	| local sum assignment loop branch body output |
	local := self word: 'local'.
	sum := self binary: '+' left: local right: (self constant: 1).
	assignment := self assignmentTo: local value: (self constant: 4).
	loop := self repeatedInLoop: sum.
	branch := CIf condition: (self word: 'branch') then: (CBlock with: assignment) else: nil.
	body := CBlock new add: branch; add: loop; yourself.
	self assert: ((self optimize: body parameters: #('branch' 'run') locals: {local}) body == body).
	body := CBlock new add: assignment; add: loop; yourself.
	output := self optimize: body parameters: #('run') locals: {local}.
	self assert: output body statements size equals: 3
!
testLabelAfterDefinitionBreaksDominance
	| local loop body |
	local := self word: 'local'.
	loop := self repeatedInLoop: (self binary: '+' left: local right: (self constant: 1)).
	body := CBlock new
		add: (CGoto label: 'skip');
		add: (self assignmentTo: local value: (self constant: 7));
		add: (CLabel name: 'skip');
		add: loop;
		yourself.
	self assert: ((self optimize: body parameters: #('run') locals: {local}) body == body)
!
testExternalJumpCannotBypassCapture
	| loop body label |
	loop := self repeatedInLoop: (self binary: '+' left: (self word: 'value') right: (self constant: 1)).
	label := CLabel name: 'inside'.
	loop body statements addFirst: label.
	{CGoto label: 'inside'. CGoto computed: (self word: 'target')} do: [:jump |
		body := CBlock new add: jump; add: loop; yourself.
		self assert: ((self optimize: body parameters: #('value' 'run' 'target') locals: #()) body == body)].
	body := CBlock with: loop.
	self assert: (self optimize: body parameters: #('value' 'run') locals: #()) body statements size equals: 2
! !

!LTNativeLoopOptimizerTest methodsFor: 'read-only reject cycles'!
rejectLoopWithNeedleType: needleType matching: match
	| p last hay needle byte test |
	p := self word: 'p'.
	last := self word: 'last'.
	hay := CVarRef name: 'hay' type: self pointer.
	needle := CVarRef name: 'needle' type: needleType.
	byte := self pointer target.
	test := self binary: '==' left: (CIndex base: hay index: p type: byte)
		right: (CIndex base: needle index: (self constant: 0) type: byte).
	^CFor init: (self binary: '=' left: p right: (self constant: 0))
		condition: (self binary: '<=' left: p right: last)
		step: (self binary: '+=' left: p right: (self constant: 1))
		body: (CBlock with: (CIf condition: test then: match else: nil))
!
optimizeRejectFixture: body needleType: needleType
	^self optimize: body parameters: #('hay' 'needle' 'last') locals: {
		CVarRef name: 'hay' type: self pointer.
		CVarRef name: 'needle' type: needleType.
		self word: 'last'. self word: 'p'}
!
testRejectCycleLeavesBreakInOuterLoop
	| loop outer body stop |
	stop := CBreak new.
	loop := self rejectLoopWithNeedleType: self pointer matching: (CBlock with: stop).
	body := (self optimizeRejectFixture: (CBlock with: loop) needleType: self pointer) body.
	outer := body statements second.
	self assert: outer class == CWhile.
	self assert: outer body statements second class == CWhile.
	self assert: outer body statements third == stop.
	self assert: outer condition == loop condition
!
testExternalNamedOrComputedEntryRejectsLoadReuse
	| loop body |
	loop := self rejectLoopWithNeedleType: self pointer
		matching: (CBlock new add: (CLabel name: 'inside'); add: CBreak new; yourself).
	{CGoto label: 'inside'. CGoto computed: (self word: 'last')} do: [:jump |
		body := CBlock new add: jump; add: loop; yourself.
		self assert: (self optimizeRejectFixture: body needleType: self pointer) body == body]
!
testEscapedOrWrittenBaseRejectsLoadReuse
	| needle address loop body |
	needle := CVarRef name: 'needle' type: self pointer.
	address := CUnary operator: '&' operand: needle type: (CPointerType to: self pointer).
	loop := self rejectLoopWithNeedleType: self pointer matching: (CBlock with: CBreak new).
	body := CBlock new add: (CExprStatement expression: address); add: loop; yourself.
	self assert: (self optimizeRejectFixture: body needleType: self pointer) body == body.
	loop := self rejectLoopWithNeedleType: self pointer matching: (CBlock with:
		(self assignmentTo: needle value: (CVarRef name: 'hay' type: self pointer))).
	body := CBlock with: loop.
	self assert: (self optimizeRejectFixture: body needleType: self pointer) body == body
!
testEffectfulConditionOrStepRejectsLoadReuse
	| loop effect altered body |
	loop := self rejectLoopWithNeedleType: self pointer matching: (CBlock with: CBreak new).
	effect := CCall function: 'effect' arguments: #() type: self word.
	altered := CFor init: loop init
		condition: (self binary: '<=' left: (self word: 'p') right: effect)
		step: loop step body: loop body.
	body := CBlock with: altered.
	self assert: (self optimizeRejectFixture: body needleType: self pointer) body == body.
	altered := CFor init: loop init condition: loop condition
		step: (self binary: '+=' left: (self word: 'p') right: effect) body: loop body.
	body := CBlock with: altered.
	self assert: (self optimizeRejectFixture: body needleType: self pointer) body == body
!
testTypedAtomicOrVolatilePointeeRejectsLoadReuse
	#('atomic_uchar' 'volatile uint8_t') do: [:name |
		| alias pointer loop body |
		alias := CTypedefType named: 'aliased_byte' for: (CIntegerType named: name size: 1 signed: false).
		pointer := CPointerType to: alias.
		loop := self rejectLoopWithNeedleType: pointer matching: (CBlock with: CBreak new).
		body := CBlock with: loop.
		self assert: (self optimizeRejectFixture: body needleType: pointer) body == body]
! !

!LTNativeLoopOptimizerTest methodsFor: 'read-only reject cycles'!
testBareGlobalNameIsReserved
	| loop body output |
	loop := self rejectLoopWithNeedleType: self pointer matching: (CBlock with: CBreak new).
	body := CBlock new add: loop;
		add: (CReturn expression: (CVarRef name: '__lt_invariant_1' type: self pointer target));
		yourself.
	output := self optimizeRejectFixture: body needleType: self pointer.
	self assert: output body statements second class == CWhile.
	self deny: (output locals anySatisfy: [:decl | decl name = '__lt_invariant_1'])
!
testOpaqueRawDisablesLoadReuse
	| loop body |
	loop := self rejectLoopWithNeedleType: self pointer matching: (CBlock with: CBreak new).
	body := CBlock new add: loop;
		add: (CReturn expression: (CRaw pureText: 'PROT_EXEC' type: self word));
		yourself.
	self assert: (self optimizeRejectFixture: body needleType: self pointer) body == body
! !
