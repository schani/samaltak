!LTNativeFunction methodsFor: 'statements'!
statement: aNode
	(aNode isKindOf: CBlock) ifTrue: [^aNode statements do: [:s | self statement: s]].
	(aNode isKindOf: CExprStatement) ifTrue: [^self effectExpression: aNode expression].
	(aNode isKindOf: CIf) ifTrue: [^self ifStatement: aNode].
	(aNode isKindOf: CWhile) ifTrue: [^self whileStatement: aNode].
	(aNode isKindOf: CFor) ifTrue: [^self forStatement: aNode].
	(aNode isKindOf: CSwitch) ifTrue: [^self switchStatement: aNode].
	(aNode isKindOf: CReturn) ifTrue: [^self returnStatement: aNode].
	(aNode isKindOf: CGoto) ifTrue: [^self gotoStatement: aNode].
	(aNode isKindOf: CLabel) ifTrue: [^self statementLabel: aNode].
	(aNode isKindOf: CBreak) ifTrue: [^self jump: self breakTarget].
	(aNode isKindOf: CComment) ifTrue: [^self].
	self error: 'unsupported native statement: ' , aNode class name
!
statementLabel: aNode
	| name |
	name := self namedLabel: aNode name.
	reachability ifNotNil: [reachability computedTarget: name].
	self label: name
!
returnStatement: aNode
	aNode expression ifNotNil: [:value | self returnValue: value].
	self jump: returnLabel
!
gotoStatement: aNode
	| target |
	target := aNode computed.
	target ifNil: [^self jump: (self namedLabel: aNode label)].
	(self jumpThroughDispatchTable: target) ifTrue: [^self].
	self expression: target.
	self emitComputedJump: 'jmp *%rax'
!
jumpThroughDispatchTable: aNode
	"Evaluate the index before materializing the static table address."
	| base table |
	(aNode isKindOf: CIndex) ifFalse: [^false].
	base := aNode base.
	((base isKindOf: CVarRef) and: [base type isArray and: [base type target isPointer]]) ifFalse: [^false].
	table := self variableOperand: base.
	(table notNil and: [table endsWith: '(%rip)']) ifFalse: [^false].
	self expression: aNode index.
	self emit: 'leaq ' , table , ', %rcx'.
	self emitComputedJump: 'jmp *(%rcx,%rax,8)'.
	^true
!
emitComputedJump: instruction
	reachability ifNotNil: [reachability computedJump].
	self emitTerminal: instruction
!
jump: aLabel
	self emitBranch: 'jmp' to: aLabel fallsThrough: false
!
breakTarget
	breakLabel ifNil: [self error: 'break outside a native loop or switch'].
	^breakLabel
!
withBreakTarget: aLabel do: aBlock
	| saved |
	saved := breakLabel.
	breakLabel := aLabel.
	^aBlock ensure: [breakLabel := saved]
! !

!LTNativeFunction methodsFor: 'conditionals'!
ifStatement: aNode
	| thenBlock elseBlock target alternative done |
	thenBlock := aNode thenBlock.
	elseBlock := aNode elseBlock.
	(elseBlock isNil or: [elseBlock isEmpty]) ifTrue: [
		^self branchOn: aNode condition when: true lower: thenBlock].
	thenBlock isEmpty ifTrue: [^self branchOn: aNode condition when: false lower: elseBlock].
	target := self directTargetOf: thenBlock.
	target ifNotNil: [
		self branchOn: aNode condition ifTrue: true to: target.
		^self statement: elseBlock].
	target := self directTargetOf: elseBlock.
	target ifNotNil: [
		self branchOn: aNode condition ifTrue: false to: target.
		^self statement: thenBlock].
	alternative := self freshLabel.
	(thenBlock endsControlFlow not and: [elseBlock endsControlFlow]) ifTrue: [
		self branchOn: aNode condition ifTrue: true to: alternative.
		self statement: elseBlock.
		self label: alternative.
		^self statement: thenBlock].
	self branchOn: aNode condition ifTrue: false to: alternative.
	self statement: thenBlock.
	thenBlock endsControlFlow ifFalse: [
		done := self freshLabel.
		self jump: done].
	self label: alternative.
	self statement: elseBlock.
	done ifNotNil: [self label: done]
!
branchOn: aCondition when: aBoolean lower: aBlock
	| target done |
	aBlock isEmpty ifTrue: [^self expression: aCondition].
	target := self directTargetOf: aBlock.
	target ifNotNil: [^self branchOn: aCondition ifTrue: aBoolean to: target].
	done := self freshLabel.
	self branchOn: aCondition ifTrue: aBoolean not to: done.
	self statement: aBlock.
	self label: done
!
directTargetOf: aBlock
	| s |
	aBlock statements size = 1 ifFalse: [^nil].
	s := aBlock statements first.
	(s isKindOf: CBreak) ifTrue: [^self breakTarget].
	((s isKindOf: CGoto) and: [s computed isNil]) ifTrue: [^self namedLabel: s label].
	((s isKindOf: CReturn) and: [s expression isNil]) ifTrue: [^returnLabel].
	^nil
! !

!LTNativeFunction methodsFor: 'loops'!
whileStatement: aNode
	self loop: aNode body condition: aNode condition step: nil
!
forStatement: aNode
	(self tryConstantArrayFill: aNode) ifTrue: [^self].
	self effectExpression: aNode init.
	self loop: aNode body condition: aNode condition step: aNode step
!
loop: aBody condition: aCondition step: aStep
	| top test done |
	(self trySplitLoop: aBody condition: aCondition step: aStep) ifTrue: [^self].
	top := self freshLabel.
	done := self freshLabel.
	aCondition ifNotNil: [
		test := self freshLabel.
		self jump: test].
	self label: top.
	self withBreakTarget: done do: [self statement: aBody].
	aStep ifNotNil: [self effectExpression: aStep].
	aCondition
		ifNil: [aBody endsControlFlow ifFalse: [self jump: top]]
		ifNotNil: [
			self label: test.
			self branchOn: aCondition ifTrue: true to: top].
	self label: done
!
trySplitLoop: aBody condition: condition step: step
	"Duplicate a cheap latch to avoid an unconditional join on either path."
	| statements tail count increment top test alternative done |
	((condition isKindOf: CBinary) and: [
		(self isExpressionComparison: condition operator) and: [
			(self preservesExpressionScratch: condition left) and: [
				self preservesExpressionScratch: condition right]]]) ifFalse: [^false].
	statements := aBody statements.
	statements isEmpty ifTrue: [^false].
	tail := statements last.
	count := 1.
	increment := step.
	(tail isKindOf: CExprStatement) ifTrue: [
		(step notNil or: [statements size < 2]) ifTrue: [^false].
		increment := tail expression.
		count := 2.
		tail := statements at: statements size - 1].
	((tail isKindOf: CIf) and: [tail thenBlock isEmpty not and: [
		tail elseBlock notNil and: [tail elseBlock isEmpty not]]]) ifFalse: [^false].
	(tail thenBlock endsControlFlow or: [tail elseBlock endsControlFlow]) ifTrue: [^false].
	(increment notNil and: [(self isCheapLoopUpdate: increment) not]) ifTrue: [^false].
	top := self freshLabel.
	test := self freshLabel.
	alternative := self freshLabel.
	done := self freshLabel.
	self jump: test.
	self withBreakTarget: done do: [
		self label: alternative.
		self statement: tail elseBlock.
		increment ifNotNil: [self effectExpression: increment].
		self label: test.
		self branchOn: condition ifTrue: false to: done.
		self label: top.
		(statements allButLast: count) do: [:s | self statement: s].
		self branchOn: tail condition ifTrue: false to: alternative.
		self statement: tail thenBlock.
		increment ifNotNil: [self effectExpression: increment].
		self branchOn: condition ifTrue: true to: top].
	self label: done.
	^true
!
isCheapLoopUpdate: aNode
	| dest type op right |
	(aNode isKindOf: CBinary) ifFalse: [^false].
	type := aNode left type.
	(aNode left isVariable and: [type isInteger and: [type size = 8]]) ifFalse: [^false].
	dest := self registerOfVariable: aNode left.
	dest isNil ifTrue: [^false].
	op := aNode operator.
	right := aNode right.
	op = '='
		ifTrue: [
			((right isKindOf: CBinary) and: [
				(#('+' '-') includes: right operator) and: [
					right left type isInteger and: [right left type size = 8 and: [
						(self expressionRegister: right left width: 8) = dest]]]]) ifFalse: [^false].
			right := right right]
		ifFalse: [(#('+=' '-=') includes: op) ifFalse: [^false]].
	^(right isKindOf: CConst) and: [
		right type isInteger and: [(self directIntegerOperand: right type: type shift: false) notNil]]
! !

!LTNativeFunction methodsFor: 'switches'!
switchStatement: aNode
	| done caseLabels cases default wide |
	done := self freshLabel.
	cases := aNode cases.
	default := aNode defaultBlock.
	caseLabels := cases collect: [:c | self freshLabel].
	wide := aNode expression type size > 4.
	self expression: aNode expression.
	cases with: caseLabels do: [:case :target |
		case key do: [:key | self switchKey: key wide: wide target: target]].
	self withBreakTarget: done do: [
		default ifNotNil: [self statement: default].
		(cases notEmpty and: [default isNil or: [default endsControlFlow not]]) ifTrue: [self jump: done].
		cases doWithIndex: [:case :i |
			self label: (caseLabels at: i).
			self statement: case value.
			(i < cases size and: [case value endsControlFlow not]) ifTrue: [self jump: done]]].
	self label: done
!
switchKey: aConstant wide: aBoolean target: aLabel
	| value |
	(aConstant type isInteger or: [aConstant type isBool]) ifFalse: [self error: 'non-integer native case key'].
	value := self signedBits: (self scalarConstant: aConstant) width: (aBoolean ifTrue: [64] ifFalse: [32]).
	aBoolean
		ifTrue: [
			(value between: -16r80000000 and: 16r7FFFFFFF)
				ifTrue: [self emit: 'cmpq $' , value printString , ', %rax']
				ifFalse: [
					self emit: 'movabsq $' , value printString , ', %rcx'.
					self emit: 'cmpq %rcx, %rax']]
		ifFalse: [self emit: 'cmpl $' , value printString , ', %eax'].
	self emitBranch: 'je' to: aLabel fallsThrough: true
! !
