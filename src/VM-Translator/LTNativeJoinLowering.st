Object subclass: #LTNativeJoinLowering
	instanceVariableNames: 'function types homes escaped body counts windowCounts blockLabels deferred graph'
	classVariableNames: ''
	package: 'VM-Translator'!

LTNativeJoinLowering comment: 'The x86-64 contract for the join planner. Only emitter scratch GPRs that are not canonical homes are allocated. Condition flags never survive a basic block.'!

!LTNativeJoinLowering methodsFor: 'planning'!
on: anEmitter types: typeMap homes: homeMap escaped: escapeSet body: aBody
	function := anEmitter.
	types := typeMap.
	homes := homeMap.
	escaped := escapeSet.
	body := aBody
!
plan: statements from: start to: stop
	| plan allocation |
	plan := LTNativeJoinGraph new build: statements from: start to: stop on: self.
	plan ifNil: [^nil].
	self windowLocals: statements from: start to: stop.
	^[
		allocation := LTNativeJoinAllocation new.
		(allocation prepare: plan on: self)
			ifFalse: [nil]
			ifTrue: [
				LTNativeJoinX64Selection new select: plan.
				allocation assign ifTrue: [plan] ifFalse: [nil]]
	] ensure: [windowCounts := nil]
!
registers
	| blocked |
	blocked := homes values asSet.
	^#('%rax' '%rcx' '%rdx' '%r10') reject: [:name | blocked includes: name]
!
home: node
	| type location |
	node isLvalue ifFalse: [^nil].
	(escaped includes: node name) ifTrue: [^nil].
	type := types at: node name ifAbsent: [^nil].
	location := homes at: node name ifAbsent: [^nil].
	((self exact: node type with: type) and: [
		self supports: type]) ifFalse: [^nil].
	(location endsWith: '(%rip)') ifTrue: [^nil].
	^location
!
windowLocals: statements from: start to: stop
	windowCounts := Dictionary new.
	start to: stop do: [:index | self countLocalsIn: (statements at: index) into: windowCounts]
!
isWindowLocal: name
	windowCounts ifNil: [^false].
	self ensureLocalCounts.
	^(counts at: name ifAbsent: [0]) = (windowCounts at: name ifAbsent: [-1])
!
ensureLocalCounts
	counts ifNil: [
		counts := Dictionary new.
		self countLocalsIn: body into: counts]
!
countLocalsIn: source into: counter
	LTNativeTreeTransform visit: source do: [:node |
		(node class == CVarRef and: [node isGlobalReference not]) ifTrue: [
			counter at: node name put: (counter at: node name ifAbsent: [0]) + 1]]
!
hasNamedEntryIn: node
	LTNativeTreeTransform visit: node do: [:child | child class == CLabel ifTrue: [^true]].
	^false
!
isolatedBinding: assignment in: expression
	| variable name references |
	(assignment class == CBinary and: [assignment operator = '=']) ifFalse: [^false].
	variable := assignment left.
	(variable class == CVarRef and: [variable isGlobalReference not]) ifFalse: [^false].
	(self home: variable) ifNil: [^false].
	self ensureLocalCounts.
	name := variable name.
	references := Dictionary new.
	self countLocalsIn: expression into: references.
	^(references at: name ifAbsent: [0]) = (counts at: name ifAbsent: [-1])
!
validateLabel: name
	function module validateSymbol: name
!
expected: node
	(node class == CCall and: [node function = '__builtin_expect' and: [self validExpect: node]])
		ifFalse: [^nil].
	^self constant: node arguments second
!
validExpect: node
	| hint |
	(node arguments size = 2 and: [node isNoReturn not and: [self supports: node type]]) ifFalse: [^false].
	hint := node arguments second.
	^hint class == CConst and: [
		(self supports: hint type) and: [(self constant: hint) notNil]]
! !

!LTNativeJoinLowering methodsFor: 'types and operands'!
supports: type
	| base |
	type ifNil: [^false].
	((type isInteger or: [type isPointer or: [type isBool]]) and: [
		#(1 2 4 8) includes: type size]) ifFalse: [^false].
	(type isPointer and: [type size ~= 8]) ifTrue: [^false].
	(type isBool and: [type size ~= 1]) ifTrue: [^false].
	base := type.
	[
		((base name includesSubstring: 'atomic_') or: [
			(base name includesSubstring: '_Atomic') or: [
				base name includesSubstring: 'volatile']]) ifTrue: [^false].
		base isKindOf: CTypedefType
	] whileTrue: [base := base base].
	^true
!
exact: left with: right
	^left = right and: [left isInteger
		ifTrue: [left sameAs: right]
		ifFalse: [left size = right size]]
!
sameRepresentation: source as: type
	^type size = 8 or: [
		type isBool ifTrue: [source isBool] ifFalse: [
			source isBool or: [source isInteger and: [
				source isSigned = type isSigned
					ifTrue: [source size <= type size]
					ifFalse: [source isSigned not and: [source size < type size]]]]]]
!
wordType
	^CIntegerType named: 'uint64_t' size: 8 signed: false
!
constant: node
	| number |
	(#(CConst CRaw CSizeOf) includes: node class name) ifFalse: [^nil].
	(self supports: node type) ifFalse: [^nil].
	number := function scalarConstant: node.
	(node type isBool and: [(#(0 1) includes: number) not]) ifTrue: [^nil].
	^number
!
immediate: number
	^number between: -16r80000000 and: 16r7FFFFFFF
!
displacement: number
	| signed |
	signed := function signedBits: number width: 64.
	^(self immediate: signed) ifTrue: [signed] ifFalse: [nil]
!
global: node
	^function globalMemoryOperand: node
!
fixedArray: node
	^function fixedArrayAddress: node
!
fieldOffset: node
	^LTNativeLinuxABI offsetOf: node field in: (function memberStructType: node)
!
storageOf: node
	^function storageTypeOfExpression: node
!
scale: type
	^function pointerScale: type
!
returnType
	^function returnType
!
commonInteger: left with: right
	^function commonInteger: left with: right
!
promotedInteger: type
	^function promotedInteger: type
!
isComparison: operator
	^function isExpressionComparison: operator
!
condition: operator signed: signed
	^function expressionConditionFor: operator signed: signed reversed: false
! !

!LTNativeJoinLowering methodsFor: 'emission'!
emit: aGraph
	| blocks entry after |
	graph := aGraph.
	blocks := graph blocks.
	blockLabels := IdentityDictionary new.
	deferred := OrderedCollection new.
	entry := blocks first.
	after := graph exit.
	(blocks anySatisfy: [:block | block name notNil and: [block parameters notEmpty]]) ifTrue: [
		"Named external and computed edges always enter with canonical homes."
		blocks do: [:block |
			(block name notNil and: [block parameters notEmpty]) ifTrue: [
				deferred add: [self namedEntry: block. self emitEdge: block entry next: nil]]]].
	function resetJoinForwarding.
	self emitEdge: entry entry next: entry.
	blocks doWithIndex: [:block :i |
		self emitBlock: block next: (blocks at: i + 1 ifAbsent: [nil])].
	deferred do: [:each | each value].
	function label: (self labelOf: after).
	graph := nil.
	blockLabels := nil.
	deferred := nil
!
labelOf: block
	^blockLabels at: block ifAbsentPut: [
		(block name notNil and: [block parameters isEmpty])
			ifTrue: [function namedLabel: block name]
			ifFalse: [function freshLabel]]
!
namedEntry: block
	function statementLabel: (CLabel name: block name)
!
emitBlock: block next: next
	| term yes no |
	(block name notNil and: [block parameters isEmpty])
		ifTrue: [self namedEntry: block]
		ifFalse: [function label: (self labelOf: block)].
	block legacy ifNotNil: [:node | function legacyJoinStatement: node].
	block steps do: [:step |
		(step root == step and: [
			step opcode ~~ #put and: [step last > 0 or: [#(#load #store #writeFixed) includes: step opcode]]]) ifTrue: [
				self emitValue: step]].
	term := block terminator.
	term first == #jump ifTrue: [^self emitEdge: block edges first next: next].
	term first == #return ifTrue: [
		term second ifNotNil: [:result | self move: result root binding to: '%rax' type: result type].
		^function jump: function returnLabel].
	yes := block edges first.
	no := block edges second.
	self emitBranchFlags: term.
	yes target == next ifTrue: [
		function jumpExpressionCondition: term second ifTrue: false to: (self takenEdge: no).
		^self emitEdge: yes next: next].
	function jumpExpressionCondition: term second ifTrue: true to: (self takenEdge: yes).
	self emitEdge: no next: next
!
emitBranchFlags: term
	| lhs |
	lhs := term fourth root binding.
	term first == #branch ifTrue: [^self compare: term third left: lhs right: term fifth root binding].
	term first == #maskBranch ifTrue: [
		^function emit: 'testb $' , term third printString , ', ' , (function register: lhs bytes: 1)].
	self error: 'invalid join terminator'
!
takenEdge: edge
	| label |
	(edge writes isEmpty and: [edge copies isEmpty]) ifTrue: [^self labelOf: edge target].
	label := function freshLabel.
	deferred add: [function label: label. self emitEdge: edge next: nil].
	^label
!
emitEdge: edge next: next
	edge writes do: [:item |
		| operand value |
		value := item second.
		operand := value root binding.
		(operand beginsWith: '$') ifTrue: [
			operand := '$' , (function signedBits: value root detail width: value type size * 8) printString].
		function storeType: value type from: operand to: item first].
	edge copies do: [:move |
		move third == #swap
			ifTrue: [function emit: 'xchgq ' , move second , ', ' , move first]
			ifFalse: [self move: move second to: move first type: move third]].
	edge target == next ifFalse: [function jump: (self labelOf: edge target)]
!
move: source to: destination type: type
	source = destination ifTrue: [^self].
	(source beginsWith: '%') ifTrue: [^function emit: 'movq ' , source , ', ' , destination].
	(source beginsWith: '$') ifTrue: [^function emit: 'movq ' , source , ', ' , destination].
	function loadType: type from: source into: destination
!
compare: type left: lhs right: rhs
	| a b suffix |
	a := function register: lhs bytes: type size.
	b := function register: rhs bytes: type size.
	suffix := function suffixForBytes: type size.
	function emit: (b = '$0'
		ifTrue: ['test' , suffix , ' ' , a , ', ' , a]
		ifFalse: ['cmp' , suffix , ' ' , b , ', ' , a])
!
set: code into: destination
	| low |
	low := function register: destination bytes: 1.
	function emit: 'set' , code , ' ' , low.
	function emit: 'movzbl ' , low , ', ' , (function register: destination bytes: 4)
!
memory: datum operands: operands
	| offset |
	datum first ifNotNil: [^datum first].
	offset := datum second = 0 ifTrue: [''] ifFalse: [datum second printString].
	^offset , '(' , operands first ,
		(datum third = 0 ifTrue: [''] ifFalse: [',' , operands second , ',' , datum third printString]) , ')'
!
emitValue: value
	| op type inputs detail dest address |
	op := value opcode.
	type := value type.
	inputs := value inputs collect: [:arg | arg root binding].
	detail := value detail.
	dest := value binding.
	op == #fixed ifTrue: [^self].
	op == #writeFixed ifTrue: [^self move: inputs first to: detail type: type].
	op == #constant ifTrue: [
		(dest beginsWith: '$') ifFalse: [function moveExpressionConstant: detail into: dest].
		^self].
	op == #home ifTrue: [^function loadType: type from: detail into: dest].
	op == #register ifTrue: [^self move: inputs first to: dest type: type].
	op == #convert ifTrue: [
		type isBool ifTrue: [
			self compare: self wordType left: inputs first right: '$0'.
			^self set: 'ne' into: dest].
		^function loadType: type from: inputs first into: dest].
	op == #compare ifTrue: [
		self compare: detail second left: inputs first right: inputs second.
		^self set: detail first into: dest].
	op == #binary ifTrue: [^self binary: detail type: type operands: inputs into: dest].
	op == #unary ifTrue: [^self unary: detail type: type operand: inputs first into: dest].
	address := self memory: detail operands: inputs.
	op == #address ifTrue: [^function emit: 'leaq ' , address , ', ' , dest].
	op == #load ifTrue: [^function loadType: type from: address into: dest].
	op == #store ifTrue: [^function storeType: type from: inputs last to: address].
	self error: 'invalid join operation'
!
binary: operator type: type operands: inputs into: dest
	| lhs rhs suffix |
	lhs := function register: dest bytes: type size.
	rhs := function register: inputs second bytes: type size.
	suffix := function suffixForBytes: type size.
	(operator = '+' and: [(rhs beginsWith: '$') not])
		ifTrue: [
			function emit: 'lea' , suffix , ' (' , inputs first , ',' , inputs second , '), ' , lhs]
		ifFalse: [
			self move: inputs first to: dest type: type.
			function emitIntegerOperator: operator type: type operand: rhs destination: lhs].
	self normalizeArithmetic: type in: dest
!
unary: operator type: type operand: source into: dest
	| suffix reg |
	self move: source to: dest type: type.
	operator = '+' ifTrue: [^self].
	suffix := function suffixForBytes: type size.
	reg := function register: dest bytes: type size.
	function emit: (operator = '-' ifTrue: ['neg'] ifFalse: ['not']) , suffix , ' ' , reg.
	self normalizeArithmetic: type in: dest
!
normalizeArithmetic: type in: dest
	(type size = 4 and: [type isSigned]) ifTrue: [function loadType: type from: dest into: dest]
! !
