!LTNativeFunction methodsFor: 'expressions'!
expression: aNode
	| type operand |
	(aNode isKindOf: CConst) ifTrue: [^self expressionConstant: aNode].
	(aNode isKindOf: CSizeOf) ifTrue: [^self moveExpressionConstant: (LTNativeLinuxABI sizeOf: aNode operandType)].
	(aNode isKindOf: CBinary) ifTrue: [^self expressionBinary: aNode].
	(aNode isKindOf: CUnary) ifTrue: [^self expressionUnary: aNode].
	(aNode isKindOf: CCast) ifTrue: [
		self expression: aNode operand.
		^self convertExpressionFrom: aNode operand type to: aNode type].
	(aNode isKindOf: CCall) ifTrue: [^self call: aNode].
	(aNode isKindOf: CConditional) ifTrue: [^self expressionConditional: aNode].
	(aNode isKindOf: CStatementExpr) ifTrue: [
		self statement: aNode block.
		aNode result notNil ifTrue: [self expression: aNode result].
		^self].
	(aNode isKindOf: CLabelAddress) ifTrue: [
		| name |
		name := self namedLabel: aNode targetLabel.
		reachability ifNotNil: [reachability addressTaken: name].
		^self emit: 'leaq ' , name , '(%rip), %rax'].
	(aNode isKindOf: CSymbolAddress) ifTrue: [^self symbolAddress: aNode name into: '%rax'].
	type := aNode type.
	(aNode isKindOf: CVarRef) ifTrue: [
		(self isNativeVector: type) ifTrue: [
			operand := self variableOperand: aNode.
			operand notNil ifTrue: [^self loadVectorFrom: operand].
			^self expressionAtAddress: aNode].
		(type isScalar or: [type isArray or: [type isFunction]]) ifTrue: [^self readVariable: aNode]].
	((aNode isKindOf: CIndex) or: [aNode isKindOf: CMember]) ifTrue: [
		^self expressionAtAddress: aNode].
	(aNode isKindOf: CRaw) ifTrue: [
		aNode text = '__builtin_unreachable()' ifTrue: [^self emitTerminal: 'ud2'].
		^self moveExpressionConstant: (self nativeMacroValue: aNode ifAbsent: [^self unsupportedExpression: aNode])].
	^self unsupportedExpression: aNode
!
unsupportedExpression: aNode
	^TranslationError signal: 'native x86-64: unsupported ' , aNode class name , ': ' , aNode cString
!
expressionConstant: aNode
	| v |
	v := aNode value.
	v isString ifTrue: [
		^self emit: 'leaq ' , (module stringLabel: v) , '(%rip), %rax'].
	aNode type isFloat ifTrue: [^self floatConstant: aNode].
	v := self scalarConstant: aNode.
	v isNil ifTrue: [^self unsupportedExpression: aNode].
	^self moveExpressionConstant: v
!
scalarConstant: aNode
	"Answer the register value of an immediate scalar, or nil."
	| v |
	(aNode isKindOf: CSizeOf) ifTrue: [^(LTNativeLinuxABI sizeOf: aNode operandType)].
	(aNode isKindOf: CRaw) ifTrue: [^self nativeMacroValue: aNode ifAbsent: [nil]].
	aNode isConstant ifFalse: [^nil].
	v := aNode value.
	v isNil ifTrue: [^0].
	v == true ifTrue: [^1].
	v == false ifTrue: [^0].
	v isInteger ifFalse: [^nil].
	^aNode type isInteger ifTrue: [aNode type wrap: v] ifFalse: [v]
!
nativeMacroValue: aNode ifAbsent: aBlock
	| value |
	value := LTNativeLinuxABI macro: aNode text ifAbsent: [^aBlock value].
	^aNode type isInteger ifTrue: [aNode type wrap: value] ifFalse: [value]
!
signedBits: value width: bits
	| limit v |
	limit := 1 bitShift: bits - 1.
	v := value bitAnd: limit * 2 - 1.
	^v < limit ifTrue: [v] ifFalse: [v - (limit * 2)]
!
moveExpressionConstant: value
	^self moveExpressionConstant: value into: '%rax'
!
moveExpressionConstant: value into: destination
	| v low |
	v := self signedBits: value width: 64.
	low := self register: destination bytes: 4.
	v = 0 ifTrue: [^self emit: 'xorl ' , low , ', ' , low].
	(value between: 0 and: 16rFFFFFFFF) ifTrue: [
		^self emit: 'movl $' , value printString , ', ' , low].
	(v between: -16r80000000 and: 16r7FFFFFFF) ifTrue: [
		^self emit: 'movq $' , v printString , ', ' , destination].
	^self emit: 'movabsq $' , v printString , ', ' , destination
!
convertExpressionFrom: source to: target
	((self isNativeVector: source) or: [self isNativeVector: target]) ifTrue: [
		^self convertVectorFrom: source to: target].
	target isVoid ifTrue: [^self].
	(source isFloat or: [target isFloat]) ifTrue: [
		(source isFloat and: [target isFloat and: [source size = target size]]) ifTrue: [^self].
		^self convertFloatFrom: source to: target].
	target isPointer ifTrue: [^self].
	target isBool ifTrue: [
		source isBool ifFalse: [self emit: 'testq %rax, %rax'. self setExpressionCondition: 'ne'].
		^self].
	target isInteger ifFalse: [
		^TranslationError signal: 'native x86-64: unsupported conversion to ' , target name].
	target size = 8 ifTrue: [^self].
	(source isBool or: [source isInteger and: [
		source isSigned = target isSigned
			ifTrue: [source size <= target size]
			ifFalse: [source isSigned not and: [source size < target size]]]]) ifTrue: [^self].
	^self normalize: target
!
expressionAtAddress: aNode
	| type storage |
	type := aNode type.
	(type isArray or: [type isFunction]) ifTrue: [^self address: aNode].
	(self isNativeVector: type) ifTrue: [
		^self loadVectorFrom: (self memoryOperandOf: aNode)].
	type isScalar ifFalse: [^self unsupportedExpression: aNode].
	storage := self storageTypeOfExpression: aNode.
	self loadType: storage from: (self memoryOperandOf: aNode).
	^self convertExpressionFrom: storage to: type
!
expressionUnary: aNode
	| op type suffix |
	op := aNode operator.
	op = '&' ifTrue: [^self address: aNode operand].
	op = '*' ifTrue: [^self expressionAtAddress: aNode].
	op = '!!' ifTrue: [^self expressionBoolean: aNode].
	aNode operand type isFloat ifTrue: [^self floatUnary: aNode].
	(aNode operand type isInteger or: [aNode operand type isBool]) ifFalse: [^self unsupportedExpression: aNode].
	self expression: aNode operand.
	op = '+' ifTrue: [^self convertExpressionFrom: aNode operand type to: aNode type].
	type := self promotedInteger: aNode operand type.
	suffix := self integerSuffix: type.
	op = '-' ifTrue: [self emit: 'neg' , suffix , (self accumulator: type)] ifFalse: [
		op = '~' ifFalse: [^self unsupportedExpression: aNode].
		self emit: 'not' , suffix , (self accumulator: type)].
	self normalize: type.
	^self convertExpressionFrom: type to: aNode type
!
expressionConditional: aNode
	| other done |
	other := self freshLabel.
	done := self freshLabel.
	self branchOn: aNode condition ifTrue: false to: other.
	self expression: aNode trueExpression.
	self convertExpressionFrom: aNode trueExpression type to: aNode type.
	self jump: done.
	self label: other.
	self expression: aNode falseExpression.
	self convertExpressionFrom: aNode falseExpression type to: aNode type.
	^self label: done
! !

!LTNativeFunction methodsFor: 'expression addresses'!
address: aNode
	(aNode isKindOf: CVarRef) ifTrue: [^self addressOfVariable: aNode].
	((aNode isKindOf: CUnary) and: [aNode operator = '*']) ifTrue: [^self expression: aNode operand].
	(aNode isKindOf: CIndex) ifTrue: [
		^self offsetPointer: aNode base by: aNode index subtract: false].
	(aNode isKindOf: CMember) ifTrue: [^self addressOfMember: aNode].
	((aNode isKindOf: CConst) and: [aNode value isString]) ifTrue: [^self expressionConstant: aNode].
	^self unsupportedExpression: aNode
!
memberStructType: aNode
	| type |
	type := aNode base type.
	aNode isArrow ifTrue: [type := type target].
	type isStruct ifFalse: [^self unsupportedExpression: aNode].
	^type
!
storageTypeOfExpression: aNode
	(aNode isKindOf: CMember) ifFalse: [^aNode type].
	^LTNativeLinuxABI storageTypeOf: aNode field in: (self memberStructType: aNode) logicalType: aNode type
!
addressOfMember: aNode
	(aNode type sameAs: (self storageTypeOfExpression: aNode)) ifFalse: [
		^TranslationError signal: 'native x86-64: address of field with different physical type: ' , aNode field].
	^self addAddressOffset: (self memberDisplacement: aNode)
!
memberDisplacement: aNode
	| offset |
	offset := LTNativeLinuxABI offsetOf: aNode field in: (self memberStructType: aNode).
	aNode isArrow
		ifTrue: [self expression: aNode base]
		ifFalse: [self address: aNode base].
	^offset
!
memoryOperandOf: aNode
	| offset base index scale direct |
	direct := self registerMemoryOperandOf: aNode.
	direct notNil ifTrue: [^direct].
	(aNode isKindOf: CMember) ifTrue: [^self displacedMemoryOperand: (self memberDisplacement: aNode)].
	(aNode isKindOf: CIndex) ifTrue: [
		base := aNode base.
		index := aNode index.
		scale := self pointerScale: base type.
		direct := self indexedAddress: base index: index scale: scale materialize: true.
		direct notNil ifTrue: [^direct].
		offset := self scalarConstant: index.
		offset notNil ifTrue: [
			self expression: base.
			^self displacedMemoryOperand: (self signedBits: offset * scale width: 64)].
		(#(1 2 4 8) includes: scale) ifTrue: [
			direct := self scaledVariableAddress: base index: index scale: scale.
			direct notNil ifTrue: [^direct].
			self operandsLeft: base right: index.
			^'(%rax,%rcx,' , scale printString , ')']].
	self address: aNode.
	^'(%rax)'
!
scaledVariableAddress: base index: index scale: scale
	"Materialize at most one non-register operand, preserving the index's extension."
	| baseRegister indexRegister |
	(base class == CVarRef and: [index class == CVarRef]) ifFalse: [^nil].
	baseRegister := self registerOfVariable: base.
	indexRegister := self registerOfVariable: index.
	(baseRegister isNil and: [indexRegister isNil]) ifTrue: [^nil].
	baseRegister ifNil: [self readVariable: base. baseRegister := '%rax'].
	indexRegister ifNil: [self readVariable: index. indexRegister := '%rax'].
	^'(' , baseRegister , ',' , indexRegister , ',' , scale printString , ')'
!
indexedAddress: baseNode index: indexNode scale: scale materialize: allowCode
	"Fold word-sized constant offsets into the address. A narrower integer
	 addition wraps before extension, so it cannot become a displacement."
	| base index offset constant |
	base := self expressionRegister: baseNode width: 8.
	base isNil ifTrue: [
		allowCode ifFalse: [^nil].
		base := self fixedArrayAddress: baseNode.
		base isNil ifTrue: [^nil]].
	index := indexNode.
	offset := 0.
	[(index isKindOf: CBinary) and: [
		(#('+' '-') includes: index operator) and: [
		index type isInteger and: [index type size = 8 and: [
		index left type isInteger and: [index right type isInteger and: [
		index left type size = 8 or: [index right type size = 8]]]]]]]] whileTrue: [
		constant := self scalarConstant: index right.
		constant isNil ifTrue: [^self indexedAddressIn: base index: index scale: scale offset: offset materialize: allowCode].
		offset := index operator = '+' ifTrue: [offset + constant] ifFalse: [offset - constant].
		index := index left].
	constant := self scalarConstant: index.
	constant ifNotNil: [
		offset := self signedBits: (offset + constant) * scale width: 64.
		^(offset between: -16r80000000 and: 16r7FFFFFFF)
			ifTrue: [offset printString , '(' , (self materializeIndexedBase: base) , ')']
			ifFalse: [nil]].
	^self indexedAddressIn: base index: index scale: scale offset: offset materialize: allowCode
!
indexedAddressIn: base index: index scale: scale offset: elements materialize: allowCode
	| offset register baseRegister shift sibScale |
	offset := self signedBits: elements * scale width: 64.
	(offset between: -16r80000000 and: 16r7FFFFFFF) ifFalse: [^nil].
	((#(1 2 4 8) includes: scale) or: [allowCode]) ifFalse: [^nil].
	register := self expressionRegister: index width: 8.
	register ifNil: [
		allowCode ifFalse: [^nil].
		"A computed index with effects can change a local base. A fixed array's
		 address cannot change and does not read its contents."
		((base beginsWith: '%') and: [index isPure not]) ifTrue: [^nil].
		self expression: index.
		register := '%rax'].
	sibScale := scale.
	(#(1 2 4 8) includes: scale) ifFalse: [
		self loadWordFrom: register into: '%rax'.
		shift := self powerOfTwoShift: scale.
		shift
			ifNotNil: [self emit: 'shlq $' , shift printString , ', %rax']
			ifNil: [
				(scale between: 1 and: 16r7FFFFFFF)
					ifTrue: [self emit: 'imulq $' , scale printString , ', %rax, %rax']
					ifFalse: [
						self moveExpressionConstant: scale into: '%rcx'.
						self emit: 'imulq %rcx, %rax']].
		register := '%rax'.
		sibScale := 1].
	baseRegister := self materializeIndexedBase: base.
	^(offset = 0 ifTrue: [''] ifFalse: [offset printString]) ,
		'(' , baseRegister , ',' , register , ',' , sibScale printString , ')'
!
fixedArrayAddress: aNode
	| symbol |
	(aNode class == CVarRef and: [aNode type isArray]) ifFalse: [^nil].
	aNode isGlobalReference ifTrue: [
		symbol := module directGlobalSymbolFor: aNode.
		^symbol ifNotNil: [symbol , '(%rip)']].
	"An array parameter is a mutable pointer, not an array in the frame."
	(self variableType: aNode) isArray ifFalse: [^nil].
	^self variableOperand: aNode
!
materializeIndexedBase: operand
	(operand beginsWith: '%') ifTrue: [^operand].
	self emit: 'leaq ' , operand , ', %rcx'.
	^'%rcx'
!
registerMemoryOperandOf: aNode
	"Select an address that needs no instructions and uses only allocated registers."
	| base offset |
	(aNode isKindOf: CIndex) ifTrue: [
		^self indexedAddress: aNode base index: aNode index scale: (self pointerScale: aNode base type) materialize: false].
	((aNode isKindOf: CUnary) and: [aNode operator = '*']) ifTrue: [
		^self registerDereferenceOperand: aNode operand].
	((aNode isKindOf: CMember) and: [aNode isArrow]) ifTrue: [
		base := self expressionRegister: aNode base width: 8.
		base isNil ifTrue: [^nil].
		offset := LTNativeLinuxABI offsetOf: aNode field in: (self memberStructType: aNode).
		(offset between: 0 and: 16r7FFFFFFF) ifTrue: [^offset printString , '(' , base , ')']].
	^nil
!
registerDereferenceOperand: pointer
	| address base offset scale |
	base := self expressionRegister: pointer width: 8.
	base notNil ifTrue: [^'(' , base , ')'].
	address := pointer.
	[(address isKindOf: CCast) and: [address type isPointer and: [
		address operand type isPointerLike or: [
			address operand type isInteger and: [address operand type size = 8]]]]] whileTrue: [
		address := address operand].
	((address isKindOf: CBinary) and: [(#('+' '-') includes: address operator)]) ifFalse: [^nil].
	address left type isPointerLike
		ifTrue: [
			(address type isPointer and: [address right type isInteger]) ifFalse: [^nil].
			scale := self pointerScale: address left type]
		ifFalse: [
			(address type isInteger and: [address type size = 8 and: [
				address left type isInteger and: [address right type isInteger and: [
				(self commonInteger: address left type with: address right type) size = 8]]]]) ifFalse: [^nil].
			scale := 1].
	base := self expressionRegister: address left width: 8.
	base isNil ifTrue: [^nil].
	offset := self scalarConstant: address right.
	offset isNil ifTrue: [^nil].
	offset := offset * scale.
	address operator = '-' ifTrue: [offset := offset negated].
	offset := self signedBits: offset width: 64.
	^(offset between: -16r80000000 and: 16r7FFFFFFF)
		ifTrue: [offset printString , '(' , base , ')']
		ifFalse: [nil]
!
displacedMemoryOperand: offset
	offset = 0 ifTrue: [^'(%rax)'].
	(offset between: -16r80000000 and: 16r7FFFFFFF) ifTrue: [^offset printString , '(%rax)'].
	self addAddressOffset: offset.
	^'(%rax)'
!
addAddressOffset: offset
	offset = 0 ifTrue: [^self].
	(offset between: -16r80000000 and: 16r7FFFFFFF) ifTrue: [
		^self emit: 'addq $' , offset printString , ', %rax'].
	self emit: 'movabsq $' , offset printString , ', %rcx'.
	^self emit: 'addq %rcx, %rax'
!
pointerScale: aType
	^LTNativeLinuxABI sizeOf: aType target
!
offsetPointer: base by: index subtract: subtract
	| scale offset operand |
	scale := self pointerScale: base type.
	(self tryOffsetPointer: base by: index scale: scale subtract: subtract into: '%rax') ifTrue: [^self].
	offset := self scalarConstant: index.
	offset notNil ifTrue: [
		offset := offset * scale.
		subtract ifTrue: [offset := offset negated].
		offset := self signedBits: offset width: 64.
		self expression: base.
		^self addAddressOffset: offset].
	(subtract not and: [#(1 2 4 8) includes: scale]) ifTrue: [
		operand := self scaledVariableAddress: base index: index scale: scale.
		operand notNil ifTrue: [^self emit: 'leaq ' , operand , ', %rax']].
	self operandsLeft: base right: index.
	^self scalePointerIndex: scale subtract: subtract register: '%rcx'
!
tryOffsetPointer: base by: index scale: scale subtract: subtract into: destination
	| operand offset register |
	subtract ifFalse: [
		operand := self indexedAddress: base index: index scale: scale materialize: true.
		operand isNil ifTrue: [^false].
		self emit: 'leaq ' , operand , ', ' , destination.
		^true].
	offset := self scalarConstant: index.
	offset isNil ifTrue: [^false].
	offset := self signedBits: (offset * scale) negated width: 64.
	(offset between: -16r80000000 and: 16r7FFFFFFF) ifFalse: [^false].
	register := self expressionRegister: base width: 8.
	register isNil ifTrue: [^false].
	self emit: 'leaq ' , offset printString , '(' , register , '), ' , destination.
	^true
!
scalePointerIndex: aScale subtract: subtract register: index
	(subtract and: [aScale = 1]) ifTrue: [^self emit: 'subq ' , index , ', %rax'].
	(#(1 2 4 8) includes: aScale) ifTrue: [
		subtract ifTrue: [self emit: 'negq ' , index].
		^self emit: 'leaq (%rax,' , index , ',' , aScale printString , '), %rax'].
	(aScale between: 1 and: 16r7FFFFFFF)
		ifTrue: [self emit: 'imulq $' , aScale printString , ', ' , index]
		ifFalse: [
			self emit: 'movabsq $' , aScale printString , ', %rdx'.
			self emit: 'imulq %rdx, ' , index].
	^self emit: (subtract ifTrue: ['subq '] ifFalse: ['addq ']) , index , ', %rax'
!
pointerDifference: aNode
	| scale shift |
	scale := self pointerScale: aNode left type.
	self operandsLeft: aNode left right: aNode right.
	self emit: 'subq %rcx, %rax'.
	scale = 1 ifTrue: [^self].
	shift := self powerOfTwoShift: scale.
	shift notNil ifTrue: [^self emit: 'sarq $' , shift printString , ', %rax'].
	self emit: 'movabsq $' , scale printString , ', %rcx'.
	self emit: 'cqto'.
	^self emit: 'idivq %rcx'
! !

!LTNativeFunction methodsFor: 'integer expressions'!
preservesExpressionScratch: aNode
	(aNode isKindOf: CVarRef) ifTrue: [
		^aNode type isScalar and: [aNode type isFloat not]].
	(aNode isKindOf: CConst) ifTrue: [^aNode type isFloat not].
	(aNode isKindOf: CCast) ifTrue: [
		^aNode type isFloat not and: [self preservesExpressionScratch: aNode operand]].
	^false
!
operandsLeft: left right: right
	"Leave the operands in %rax and %rcx. C does not order these evaluations."
	(self preservesExpressionScratch: left) ifTrue: [
		self expression: right.
		self emit: 'movq %rax, %rcx'.
		^self expression: left].
	self expression: left.
	(self preservesExpressionScratch: right) ifTrue: [
		self emit: 'movq %rax, %rdx'.
		self expression: right.
		self emit: 'movq %rax, %rcx'.
		^self emit: 'movq %rdx, %rax'].
	self pushRax.
	self expression: right.
	self emit: 'movq %rax, %rcx'.
	^self popInto: '%rax'
!
promotedInteger: type
	(type isBool or: [type size < 4]) ifTrue: [
		^CIntegerType named: 'int' size: 4 signed: true].
	^type
!
commonInteger: left with: right
	| a b |
	a := self promotedInteger: left.
	b := self promotedInteger: right.
	a size = b size ifTrue: [^a isSigned ifTrue: [b] ifFalse: [a]].
	^a size > b size ifTrue: [a] ifFalse: [b]
!
integerSuffix: type
	^type size = 8 ifTrue: ['q'] ifFalse: ['l']
!
accumulator: type
	^type size = 8 ifTrue: [' %rax'] ifFalse: [' %eax']
!
expressionImmediate: value for: type
	| v |
	v := self signedBits: value width: type size * 8.
	(v between: -16r80000000 and: 16r7FFFFFFF) ifFalse: [^nil].
	^'$' , v printString
!
expressionRegister: aNode width: width
	"An allocated register containing the desired low bytes, including through no-op casts."
	| source target |
	(aNode isKindOf: CVarRef) ifTrue: [^self registerOfVariable: aNode].
	(aNode isKindOf: CCast) ifFalse: [^nil].
	source := aNode operand type.
	target := aNode type.
	(source isFloat or: [target isFloat]) ifTrue: [^nil].
	(target isPointer or: [target isBool and: [source isBool]]) ifTrue: [
		^self expressionRegister: aNode operand width: width].
	(target isInteger and: [source isPointerLike and: [target size >= width]]) ifTrue: [
		^self expressionRegister: aNode operand width: width].
	(target isInteger and: [source isInteger or: [source isBool]]) ifFalse: [^nil].
	(target size >= width or: [source isBool or: [
		source isSigned = target isSigned
			ifTrue: [source size <= target size]
			ifFalse: [source isSigned not and: [source size < target size]]]]) ifTrue: [
		^self expressionRegister: aNode operand width: width].
	^nil
!
directIntegerOperand: aNode type: type shift: shift
	| value operand |
	value := self scalarConstant: aNode.
	value notNil ifTrue: [
		^shift
			ifTrue: ['$' , (value bitAnd: type size * 8 - 1) printString]
			ifFalse: [self expressionImmediate: value for: type]].
	shift ifTrue: [^nil].
	operand := self expressionRegister: aNode width: type size.
	operand notNil ifTrue: [^self register: operand bytes: type size].
	(aNode isVariable and: [aNode type isScalar and: [aNode type size = type size]]) ifTrue: [
		^self variableOperand: aNode].
	^nil
!
integerOperandLeft: left right: right type: type shift: shift
	| value operand |
	operand := self directIntegerOperand: right type: type shift: shift.
	operand notNil ifTrue: [self expression: left. ^operand].
	value := self scalarConstant: right.
	value notNil ifTrue: [
		self expression: left.
		self emit: 'movabsq $' , (self signedBits: value width: 64) printString , ', %rcx'.
		^'%rcx'].
	self operandsLeft: left right: right.
	^shift
		ifTrue: ['%cl']
		ifFalse: [type size = 8 ifTrue: ['%rcx'] ifFalse: ['%ecx']]
!
expressionBinary: aNode
	| left right op type operand shift swap leftReg rightReg offset |
	left := aNode left.
	right := aNode right.
	op := aNode operator.
	(#('=' '+=' '-=') includes: op) ifTrue: [^self assignmentExpression: aNode].
	(#('&&' '||') includes: op) ifTrue: [^self expressionBoolean: aNode].
	(left type isFloat or: [right type isFloat]) ifTrue: [^self floatBinary: aNode].
	(self isExpressionComparison: op) ifTrue: [
		^self setExpressionCondition: (self compareExpression: aNode)].
	left type isPointerLike ifTrue: [
		(op = '-' and: [right type isPointerLike]) ifTrue: [^self pointerDifference: aNode].
		((op = '+' or: [op = '-']) and: [right type isInteger]) ifTrue: [
			^self offsetPointer: left by: right subtract: op = '-'].
		^self unsupportedExpression: aNode].
	(op = '+' and: [right type isPointerLike and: [left type isInteger]]) ifTrue: [
		^self offsetPointer: right by: left subtract: false].
	((left type isInteger or: [left type isBool]) and: [right type isInteger or: [right type isBool]])
		ifFalse: [^self unsupportedExpression: aNode].
	shift := op = '<<' or: [op = '>>'].
	type := shift
		ifTrue: [self promotedInteger: left type]
		ifFalse: [self commonInteger: left type with: right type].
	(op = '/' or: [op = '%']) ifTrue: [
		self divideExpression: aNode type: type.
		^self finishInteger: type result: aNode type].
	(#('+' '-') includes: op) ifTrue: [
		leftReg := self expressionRegister: left width: type size.
		leftReg notNil ifTrue: [
			offset := self scalarConstant: right.
			offset notNil ifTrue: [
				op = '-' ifTrue: [offset := offset negated].
				offset := self signedBits: offset width: type size * 8.
				(offset between: -16r80000000 and: 16r7FFFFFFF) ifTrue: [
					self emit: 'lea' , (self integerSuffix: type) , ' ' ,
						offset printString , '(' , leftReg , '),' , (self accumulator: type).
					^self finishInteger: type result: aNode type]].
			rightReg := self expressionRegister: right width: type size.
			(op = '+' and: [rightReg notNil]) ifTrue: [
				self emit: 'lea' , (self integerSuffix: type) , ' (' , leftReg , ',' , rightReg , '),' ,
					(self accumulator: type).
				^self finishInteger: type result: aNode type]]].
	((#('+' '*' '&' '|' '^') includes: op) and: [
		(self directIntegerOperand: right type: type shift: false) isNil and: [
			(self directIntegerOperand: left type: type shift: false) notNil]]) ifTrue: [
		swap := left. left := right. right := swap].
	operand := self integerOperandLeft: left right: right type: type shift: shift.
	self emitIntegerOperator: op type: type operand: operand.
	^self finishInteger: type result: aNode type
!
finishInteger: type result: result
	"32-bit ALU operations already zero-extend; only signed 32-bit results need another instruction."
	(type size = 4 and: [type isSigned]) ifTrue: [self normalize: type].
	^self convertExpressionFrom: type to: result
!
emitIntegerOperator: op type: type operand: operand
	^self emitIntegerOperator: op type: type operand: operand destination: (self accumulator: type) allButFirst
!
emitIntegerOperator: op type: type operand: operand destination: destination
	| instruction |
	instruction := (#(('+' 'add') ('-' 'sub') ('*' 'imul') ('&' 'and') ('|' 'or') ('^' 'xor') ('<<' 'sal'))
		detect: [:pair | pair first = op] ifNone: [nil]).
	instruction isNil
		ifTrue: [
			op = '>>' ifFalse: [^TranslationError signal: 'native x86-64: unsupported operator ' , op].
			instruction := type isSigned ifTrue: ['sar'] ifFalse: ['shr']]
		ifFalse: [instruction := instruction last].
	^self emit: instruction , (self integerSuffix: type) , ' ' , operand , ', ' , destination
!
powerOfTwoShift: value
	(value > 0 and: [(value bitAnd: value - 1) = 0]) ifFalse: [^nil].
	^value highBit - 1
!
divideExpression: aNode type: type
	| value shift remainder suffix accumulator operand |
	value := self scalarConstant: aNode right.
	value notNil ifTrue: [value := type wrap: value].
	shift := value ifNotNil: [self powerOfTwoShift: value].
	remainder := aNode operator = '%'.
	suffix := self integerSuffix: type.
	accumulator := self accumulator: type.
	(shift notNil and: [shift = 0 or: [type isSigned not or: [remainder not and: [shift <= 31]]]]) ifTrue: [
		self expression: aNode left.
		shift = 0 ifTrue: [
			remainder ifTrue: [^self emit: 'xorl %eax, %eax'].
			"Keep the 32-bit result zero-extended even if the operand was signed."
			type size = 4 ifTrue: [self emit: 'movl %eax, %eax'].
			^self].
		remainder ifTrue: [
			operand := self expressionImmediate: value - 1 for: type.
			operand isNil ifTrue: [
				self emit: 'movabsq $' , (value - 1) printString , ', %rcx'.
				operand := '%rcx'].
			^self emit: 'and' , suffix , ' ' , operand , ',' , accumulator].
		type isSigned ifTrue: [
			"Bias negative dividends before shifting to truncate toward zero."
			self emit: 'lea' , suffix , ' ' , (value - 1) printString , '(%rax), ' ,
				(type size = 8 ifTrue: ['%rdx'] ifFalse: ['%edx']).
			self emit: 'test' , suffix , accumulator , ',' , accumulator.
			self emit: 'cmovs' , suffix , (type size = 8 ifTrue: [' %rdx,'] ifFalse: [' %edx,']) , accumulator].
		^self emit: (type isSigned ifTrue: ['sar'] ifFalse: ['shr']) , suffix , ' $' , shift printString , ',' , accumulator].
	self operandsLeft: aNode left right: aNode right.
	type isSigned
		ifTrue: [self emit: (type size = 8 ifTrue: ['cqto'] ifFalse: ['cltd'])]
		ifFalse: [self emit: 'xorl %edx, %edx'].
	self emit: (type isSigned ifTrue: ['idiv'] ifFalse: ['div']) , suffix ,
		(type size = 8 ifTrue: [' %rcx'] ifFalse: [' %ecx']).
	remainder ifTrue: [self emit: (type size = 8 ifTrue: ['movq %rdx, %rax'] ifFalse: ['movl %edx, %eax'])]
! !

!LTNativeFunction methodsFor: 'expression assignments'!
effectExpression: aNode
	(aNode isKindOf: CBinary) ifTrue: [
		(#('=' '+=' '-=') includes: aNode operator) ifTrue: [self rejectDirectAtomicStoreTo: aNode left type].
		(self tryUpdateRegister: aNode) ifTrue: [^self].
		(self tryMoveToRegister: aNode) ifTrue: [^self]].
	^self expression: aNode
!
tryMoveToRegister: aNode
	| left right dest source value storage |
	aNode operator = '=' ifFalse: [^false].
	left := aNode left.
	left isVariable ifFalse: [^false].
	(left type isInteger or: [left type isPointer]) ifFalse: [^false].
	dest := self registerOfVariable: left.
	dest isNil ifTrue: [^false].
	right := aNode right.
	(left type isInteger and: [left type size >= 4 and: [
		right type isInteger and: [right type size >= 4]]]) ifTrue: [
		(self moveVectorMask: right into: dest) ifTrue: [^true]].
	(right type isInteger or: [right type isPointer]) ifFalse: [^false].
	left type size = 8
		ifTrue: [
			value := self scalarConstant: right.
			value notNil ifTrue: [self moveExpressionConstant: value into: dest. ^true].
			source := self expressionRegister: right width: 8]
		ifFalse: [
			(right type sameAs: left type) ifFalse: [^false].
			(right isVariable and: [left type = right type and: [dest = (self registerOfVariable: right)]])
				ifTrue: [^true]].
	source notNil ifTrue: [
		self loadWordFrom: source into: dest.
		^true].
	(right class == CBinary and: [
		right type isPointer and: [right left type isPointerLike and: [right right type isInteger and: [
			(#('+' '-') includes: right operator)]]]]) ifTrue: [
		(self tryOffsetPointer: right left by: right right scale: (self pointerScale: right left type)
			subtract: right operator = '-' into: dest) ifTrue: [^true]].
	((right isKindOf: CIndex) or: [(right isKindOf: CMember) or: [
		(right isKindOf: CUnary) and: [right operator = '*']]]) ifFalse: [^false].
	storage := self storageTypeOfExpression: right.
	((right type sameAs: storage) and: [left type size = 8 or: [left type sameAs: storage]]) ifFalse: [^false].
	self loadType: storage from: (self memoryOperandOf: right) into: dest.
	^true
!
tryUpdateRegister: aNode
	| dest type left right op operand |
	left := aNode left.
	type := left type.
	(type isInteger and: [type size = 8 and: [left isVariable]]) ifFalse: [^false].
	dest := self registerOfVariable: left.
	dest isNil ifTrue: [^false].
	right := aNode right.
	op := aNode operator.
	op = '=' ifTrue: [
		((right isKindOf: CBinary) and: [right left type isInteger and: [right left type size = 8 and: [
			(self expressionRegister: right left width: 8) = dest]]])
			ifFalse: [^false].
		op := right operator.
		(#('+' '-' '*' '&' '|' '^') includes: op) ifFalse: [^false].
		right := right right] ifFalse: [
		(#('+=' '-=') includes: op) ifFalse: [^false].
		op := op = '+=' ifTrue: ['+'] ifFalse: ['-']].
	right type isInteger ifFalse: [^false].
	operand := self directIntegerOperand: right type: type shift: false.
	operand isNil ifTrue: [
		right isPure ifFalse: [^false].
		self expression: right.
		operand := '%rax'].
	self emitIntegerOperator: op type: type operand: operand destination: dest.
	^true
!
assignmentExpression: aNode
	| left right type simple storage operand |
	left := aNode left.
	right := aNode right.
	type := left type.
	self rejectDirectAtomicStoreTo: type.
	type isStruct ifTrue: [^self aggregateAssignment: aNode].
	(self isNativeVector: type) ifTrue: [
		aNode operator = '=' ifFalse: [^self unsupportedExpression: aNode].
		operand := left isVariable ifTrue: [self variableOperand: left] ifFalse: [nil].
		operand notNil ifTrue: [
			self expression: right.
			self convertExpressionFrom: right type to: type.
			^self storeVectorTo: operand].
		self address: left.
		self pushRax.
		self expression: right.
		self convertExpressionFrom: right type to: type.
		self popInto: '%rax'.
		^self storeVectorTo: '(%rax)'].
	type isScalar ifFalse: [^self unsupportedExpression: aNode].
	storage := self storageTypeOfExpression: left.
	aNode operator = '=' ifTrue: [
		left isVariable ifTrue: [
			self expression: right.
			self convertExpressionFrom: right type to: type.
			^self storeNormalizedVariable: left].
		right isPure ifTrue: [
			operand := self registerMemoryOperandOf: left.
			operand notNil ifTrue: [
				self expression: right.
				self convertExpressionFrom: right type to: type.
				^self storeType: storage to: operand]].
		self address: left.
		simple := type isFloat not and: [self preservesExpressionScratch: right].
		simple
			ifTrue: [self emit: 'movq %rax, %rcx']
			ifFalse: [self pushRax].
		self expression: right.
		self convertExpressionFrom: right type to: type.
		simple ifFalse: [self popInto: '%rcx'].
		^self storeType: storage to: '(%rcx)'].
	(type isFloat or: [right type isFloat]) ifTrue: [^self unsupportedExpression: aNode].
	left isVariable ifTrue: [
		self readVariable: left.
		self compoundExpression: aNode.
		^self storeNormalizedVariable: left].
	self address: left.
	self pushRax.
	self loadType: storage from: '(%rax)'.
	self convertExpressionFrom: storage to: type.
	self compoundExpression: aNode.
	self popInto: '%rcx'.
	^self storeType: storage to: '(%rcx)'
!
rejectDirectAtomicStoreTo: aCType
	((self valueType: aCType) name beginsWith: 'atomic_') ifTrue: [
		^TranslationError signal: 'native x86-64: direct atomic assignment requires an explicit atomic intrinsic']
!
compoundExpression: aNode
	"Compute and convert the update with the old value already in %rax."
	| left right type op value operand scale |
	left := aNode left.
	right := aNode right.
	op := aNode operator first = $+ ifTrue: ['+'] ifFalse: ['-'].
	left type isPointer ifTrue: [
		scale := self pointerScale: left type.
		value := self scalarConstant: right.
		value notNil ifTrue: [
			value := value * scale.
			op = '-' ifTrue: [value := value negated].
			^self addAddressOffset: (self signedBits: value width: 64)].
		self evaluateRightPreservingAccumulator: right.
		^self scalePointerIndex: scale subtract: op = '-' register: '%rcx'].
	type := self commonInteger: left type with: right type.
	value := self scalarConstant: right.
	value notNil ifTrue: [operand := self expressionImmediate: value for: type].
	operand isNil ifTrue: [
		self evaluateRightPreservingAccumulator: right.
		operand := type size = 8 ifTrue: ['%rcx'] ifFalse: ['%ecx']].
	self emitIntegerOperator: op type: type operand: operand.
	^self finishInteger: type result: left type
!
evaluateRightPreservingAccumulator: right
	| simple |
	simple := self preservesExpressionScratch: right.
	simple ifTrue: [self emit: 'movq %rax, %rdx'] ifFalse: [self pushRax].
	self expression: right.
	self emit: 'movq %rax, %rcx'.
	simple ifTrue: [^self emit: 'movq %rdx, %rax'].
	^self popInto: '%rax'
! !

!LTNativeFunction methodsFor: 'expression conditions'!
isExpressionComparison: op
	^#('==' '!!=' '<' '<=' '>' '>=') includes: op
!
branchOn: aNode ifTrue: polarity to: destination
	| op around condition value |
	(aNode isKindOf: CUnary) ifTrue: [
		aNode operator = '!!' ifTrue: [
			^self branchOn: aNode operand ifTrue: polarity not to: destination]].
	(aNode isKindOf: CBinary) ifTrue: [
		op := aNode operator.
		(#('&&' '||') includes: op) ifTrue: [
			(op = '||') = polarity ifTrue: [
				self branchOn: aNode left ifTrue: polarity to: destination.
				^self branchOn: aNode right ifTrue: polarity to: destination].
			around := self freshLabel.
			self branchOn: aNode left ifTrue: polarity not to: around.
			self branchOn: aNode right ifTrue: polarity to: destination.
			^self label: around].
		(op = '&' and: [self emitImmediateMaskTest: aNode]) ifTrue: [
			^self jumpExpressionCondition: 'ne' ifTrue: polarity to: destination].
		(self isExpressionComparison: op) ifTrue: [
			(aNode left type isFloat or: [aNode right type isFloat]) ifTrue: [
				^self floatBranchOn: aNode ifTrue: polarity to: destination].
			condition := self compareExpression: aNode.
			^self jumpExpressionCondition: condition ifTrue: polarity to: destination]].
	(aNode type notNil and: [self isNativeVector: aNode type]) ifTrue: [^self unsupportedExpression: aNode].
	(aNode type notNil and: [aNode type isFloat]) ifTrue: [
		^self floatBranchOn: aNode ifTrue: polarity to: destination].
	value := self scalarConstant: aNode.
	value notNil ifTrue: [
		(value ~= 0) = polarity ifTrue: [self jump: destination].
		^self].
	self expression: aNode.
	self emit: 'testq %rax, %rax'.
	^self jumpExpressionCondition: 'ne' ifTrue: polarity to: destination
!
expressionBoolean: aNode
	| otherwise done |
	(aNode isKindOf: CUnary) ifTrue: [
		(aNode operand type isBool) ifTrue: [
			self expression: aNode operand.
			^self emit: 'xorl $1, %eax']].
	otherwise := self freshLabel.
	done := self freshLabel.
	self branchOn: aNode ifTrue: false to: otherwise.
	self emit: 'movl $1, %eax'.
	self jump: done.
	self label: otherwise.
	self emit: 'xorl %eax, %eax'.
	^self label: done
!
compareExpression: aNode
	"Set flags for the comparison and answer the x86 condition code."
	| type operand op left leftReg value destination narrow memory |
	op := aNode operator.
	(#('==' '!!=') includes: op) ifTrue: [
		((self isIntegerZero: aNode right) and: [self emitImmediateMaskTest: aNode left]) ifTrue: [
			^self expressionConditionFor: op signed: false reversed: false].
		((self isIntegerZero: aNode left) and: [self emitImmediateMaskTest: aNode right]) ifTrue: [
			^self expressionConditionFor: op signed: false reversed: false]].
	narrow := self narrowMemoryComparison: aNode.
	narrow notNil ifTrue: [^narrow].
	left := aNode left.
	type := (left type isPointerLike or: [aNode right type isPointerLike])
		ifTrue: [CIntegerType named: 'uintptr_t' size: 8 signed: false]
		ifFalse: [self commonInteger: left type with: aNode right type].
	leftReg := self expressionRegister: left width: type size.
	value := self scalarConstant: aNode right.
	(type isSigned not and: [(op = '<' or: [op = '>=']) and: [
		value notNil and: [(type wrap: value) = (1 bitShift: type size * 8 - 1)]]]) ifTrue: [
		destination := leftReg
			ifNil: [self expression: left. (self accumulator: type) allButFirst]
			ifNotNil: [self register: leftReg bytes: type size].
		self emit: 'test' , (self integerSuffix: type) , ' ' , destination , ', ' , destination.
		^op = '<' ifTrue: ['ns'] ifFalse: ['s']].
	operand := self directIntegerOperand: aNode right type: type shift: false.
	(value notNil and: [operand notNil and: [
		left isVariable and: [left isGlobalReference and: [left type isScalar and: [left type size = type size]]]]]) ifTrue: [
		memory := self globalMemoryOperand: left.
		memory notNil ifTrue: [
			self emit: 'cmp' , (self integerSuffix: type) , ' ' , operand , ', ' , memory.
			^self expressionConditionFor: op signed: type isSigned reversed: false]].
	(leftReg notNil and: [operand notNil or: [aNode right isPure]])
		ifTrue: [
			destination := self register: leftReg bytes: type size.
			operand ifNil: [
				self expression: aNode right.
				operand := (self accumulator: type) allButFirst]]
		ifFalse: [
			operand := self integerOperandLeft: left right: aNode right type: type shift: false.
			destination := (self accumulator: type) allButFirst].
	operand = '$0'
		ifTrue: [self emit: 'test' , (self integerSuffix: type) , ' ' , destination , ', ' , destination]
		ifFalse: [self emit: 'cmp' , (self integerSuffix: type) , ' ' , operand , ', ' , destination].
	^self expressionConditionFor: op signed: type isSigned reversed: false
!
narrowMemoryComparison: aNode
	"Equal narrow representations preserve the ordering of C's integer promotions."
	| left right type memory swap destination value home |
	left := aNode left.
	right := aNode right.
	type := left type.
	(type isInteger and: [right type isInteger and: [
		(#(1 2) includes: type size) and: [type sameAs: right type]]]) ifFalse: [^nil].
	home := self narrowCompareHome: left ofType: type.
	home notNil ifTrue: [^self narrowComparison: aNode home: home memory: right reversed: false].
	home := self narrowCompareHome: right ofType: type.
	home notNil ifTrue: [^self narrowComparison: aNode home: home memory: left reversed: true].
	((self isIndirectScalar: left) and: [self isIndirectScalar: right]) ifFalse: [^nil].
	((type sameAs: (self storageTypeOfExpression: left)) and: [
		type sameAs: (self storageTypeOfExpression: right)]) ifFalse: [^nil].
	swap := false.
	memory := self registerMemoryOperandOf: right.
	memory isNil ifTrue: [
		memory := self registerMemoryOperandOf: left.
		memory notNil ifTrue: [swap := true]].
	value := swap ifTrue: [right] ifFalse: [left].
	self expression: value.
	destination := '%rax'.
	memory isNil ifTrue: [
		self pushRax.
		memory := self memoryOperandOf: right.
		destination := '%r10'.
		self popInto: destination].
	self emit: 'cmp' , (self suffixForBytes: type size) , ' ' , memory , ', ' ,
		(self register: destination bytes: type size).
	^self expressionConditionFor: aNode operator signed: type isSigned reversed: swap
!
narrowCompareHome: node ofType: type
	node class == CVarRef ifFalse: [^nil].
	((self variableType: node) sameAs: type) ifFalse: [^nil].
	^self registerOfVariable: node
!
narrowComparison: comparison home: register memory: node reversed: reverse
	| type operand |
	type := comparison left type.
	((self isIndirectScalar: node) and: [type sameAs: (self storageTypeOfExpression: node)]) ifFalse: [^nil].
	operand := self registerMemoryOperandOf: node.
	operand ifNil: [^nil].
	self emit: 'cmp' , (self suffixForBytes: type size) , ' ' , operand , ', ' ,
		(self register: register bytes: type size).
	^self expressionConditionFor: comparison operator signed: type isSigned reversed: reverse
!
isIndirectScalar: aNode
	^aNode isPure and: [
		(aNode isKindOf: CIndex) or: [(aNode isKindOf: CMember) or: [
			(aNode isKindOf: CUnary) and: [aNode operator = '*']]]]
!
expressionConditionFor: op signed: signed reversed: reverse
	op = '==' ifTrue: [^'e'].
	op = '!!=' ifTrue: [^'ne'].
	^(#(('<' 'l' 'b' 'g' 'a') ('<=' 'le' 'be' 'ge' 'ae')
		('>' 'g' 'a' 'l' 'b') ('>=' 'ge' 'ae' 'le' 'be'))
		detect: [:row | row first = op])
			at: (reverse ifTrue: [signed ifTrue: [4] ifFalse: [5]] ifFalse: [signed ifTrue: [2] ifFalse: [3]])
!
setExpressionCondition: condition
	self emit: 'set' , condition , ' %al'.
	^self emit: 'movzbl %al, %eax'
!
jumpExpressionCondition: condition ifTrue: polarity to: destination
	| code |
	code := polarity
		ifTrue: [condition]
		ifFalse: [(#(('e' 'ne') ('ne' 'e') ('l' 'ge') ('le' 'g') ('g' 'le') ('ge' 'l')
					('b' 'ae') ('be' 'a') ('a' 'be') ('ae' 'b') ('s' 'ns') ('ns' 's')) detect: [:pair | pair first = condition]) last].
	^self emitBranch: 'j' , code to: destination fallsThrough: true
! !

!LTNativeFunction methodsFor: 'mask tests'!
isIntegerZero: aNode
	^aNode class == CConst and: [(aNode type isInteger or: [aNode type isBool]) and: [
		(self scalarConstant: aNode) = 0]]
!
emitImmediateMaskTest: aNode
	| value constant swap type result bits mask width destination |
	(aNode class == CBinary and: [aNode operator = '&']) ifFalse: [^false].
	value := aNode left.
	constant := aNode right.
	constant class == CConst ifFalse: [swap := value. value := constant. constant := swap].
	(constant class == CConst and: [constant type isInteger or: [constant type isBool]]) ifFalse: [^false].
	(value type isInteger or: [value type isBool]) ifFalse: [^false].
	result := aNode type.
	(result isInteger or: [result isBool]) ifFalse: [^false].
	type := self commonInteger: value type with: constant type.
	bits := (result isBool ifTrue: [type size] ifFalse: [type size min: result size]) * 8.
	mask := (self scalarConstant: constant) ifNil: [^false].
	mask := mask bitAnd: (1 bitShift: bits) - 1.
	width := #(1 2 4 8) detect: [:bytes | mask < (1 bitShift: bytes * 8)] ifNone: [^false].
	width = 8 ifTrue: [
		mask := self signedBits: mask width: 64.
		(mask between: -16r80000000 and: 16r7FFFFFFF) ifFalse: [^false]].
	destination := self expressionRegister: value width: width.
	destination ifNil: [destination := self maskMemoryOperand: value width: width].
	destination ifNil: [self expression: value. destination := '%rax'].
	self emit: 'test' , (self suffixForBytes: width) , ' $' , mask printString , ', ' ,
		(self register: destination bytes: width).
	^true
!
maskMemoryOperand: value width: width
	| storage |
	storage := value class == CVarRef
		ifTrue: [self variableType: value]
		ifFalse: [self storageTypeOfExpression: value].
	(width <= storage size and: [(self canAllocateRegisterFor: storage) and: [
		storage sameAs: value type]]) ifFalse: [^nil].
	value class == CVarRef ifTrue: [^self variableOperand: value].
	^self registerMemoryOperandOf: value
! !
