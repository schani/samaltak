!LTNativeFunction methodsFor: 'vectors'!
isNativeVector: aType
	| type |
	type := aType.
	[type isKindOf: CTypedefType] whileTrue: [type := type base].
	^type class == COpaqueType and: [type name = '__m128i']
!
loadVectorFrom: source
	^self emit: 'movdqu ' , source , ', %xmm15'
!
storeVectorTo: destination
	^self emit: 'movdqu %xmm15, ' , destination
!
convertVectorFrom: source to: target
	(target isVoid or: [(self isNativeVector: source) and: [self isNativeVector: target]]) ifTrue: [^self].
	^TranslationError signal: 'native x86-64: unsupported vector conversion from ' , source name , ' to ' , target name
!
moveVectorMask: value into: destination
	| call |
	call := value.
	[call class == CCast and: [call operand type isInteger and: [call operand type size >= 4]]] whileTrue: [
		call := call operand].
	(call class == CCall and: [call function = '_mm_movemask_epi8' and: [
		(module libraryForFunction: call function) == Sse2]]) ifFalse: [^false].
	^self emitVectorMask: call into: destination
!
emitVectorMask: call into: destination
	| args type |
	args := call arguments.
	type := call type.
	(args size = 1 and: [(self isNativeVector: args first type) and: [
		type isInteger and: [type size = 4 and: [type isSigned]]]]) ifFalse: [^self unsupportedExpression: call].
	self expression: args first.
	self emit: 'pmovmskb %xmm15, ' , (self register: destination bytes: 4).
	^true
!
vectorIntrinsic: aCall
	^self vectorIntrinsic: aCall into: '%xmm15'
!
vectorIntrinsic: aCall into: destination
	| name args type source |
	name := aCall function.
	(name isString and: [(module libraryForFunction: name) == Sse2]) ifFalse: [^false].
	args := aCall arguments.
	type := aCall type.
	name = '_mm_movemask_epi8' ifTrue: [^self emitVectorMask: aCall into: '%rax'].
	(self isNativeVector: type) ifFalse: [^self unsupportedExpression: aCall].
	name = '_mm_set1_epi8' ifTrue: [
		(args size = 1 and: [args first type isInteger]) ifFalse: [^self unsupportedExpression: aCall].
		"Only the low byte reaches the replicated vector lanes."
		source := self expressionRegister: args first width: 1.
		source ifNil: [self expression: args first. source := '%rax'].
		self emit: 'movd ' , (self register: source bytes: 4) , ', ' , destination.
		self emit: 'punpcklbw ' , destination , ', ' , destination.
		self emit: 'punpcklwd ' , destination , ', ' , destination.
		self emit: 'pshufd $0, ' , destination , ', ' , destination.
		^true].
	name = '_mm_loadu_si128' ifTrue: [
		(args size = 1 and: [args first type isPointerLike and: [self isNativeVector: args first type target]])
			ifFalse: [^self unsupportedExpression: aCall].
		self emit: 'movdqu ' , (self vectorLoadOperand: args first) , ', ' , destination.
		^true].
	((#('_mm_cmpeq_epi8' '_mm_and_si128') includes: name) and: [
		args size = 2 and: [args allSatisfy: [:arg | self isNativeVector: arg type]]])
		ifFalse: [^self unsupportedExpression: aCall].
	self vectorOperands: args
		instruction: (name = '_mm_cmpeq_epi8' ifTrue: ['pcmpeqb'] ifFalse: ['pand'])
		into: destination.
	^true
!
vectorLoadOperand: pointer
	| base |
	base := pointer.
	"Pointer casts change the type, not the address. Index in units of the original type."
	[(base isKindOf: CCast) and: [base operand type isPointerLike]] whileTrue: [base := base operand].
	((base isKindOf: CBinary) and: [base operator = '+' and: [
		base left type isPointerLike and: [base right type isInteger]]]) ifTrue: [
		^self memoryOperandOf: (CIndex base: base left index: base right type: base left type target)].
	^self memoryOperandOf: (CUnary operator: '*' operand: base type: base type target)
!
vectorExpression: aNode into: destination
	destination = '%xmm15' ifTrue: [^self expression: aNode].
	((aNode isKindOf: CCall) and: [self vectorIntrinsic: aNode into: destination]) ifTrue: [^self].
	self expression: aNode.
	^self emit: 'movdqa %xmm15, ' , destination
!
vectorOperands: args instruction: opcode into: destination
	| right operand |
	right := args last.
	operand := self alignedVectorOperand: right.
	operand notNil ifTrue: [
		self vectorExpression: args first into: destination.
		^self emit: opcode , ' ' , operand , ', ' , destination].
	(destination = '%xmm15' and: [self preservesVectorScratch: right]) ifTrue: [
		self vectorExpression: args first into: '%xmm14'.
		self expression: right.
		^self emit: opcode , ' %xmm14, %xmm15'].
	self vectorExpression: args first into: destination.
	self withTemporaryBytes: 16 alignment: 16 do: [:temp |
		self emit: 'movdqa ' , destination , ', ' , temp.
		self vectorExpression: right into: destination.
		self emit: opcode , ' ' , temp , ', ' , destination]
!
alignedVectorOperand: aNode
	"Local homes are aligned; legacy SSE2 memory operands require this."
	| operand |
	aNode isVariable ifFalse: [^nil].
	operand := self variableOperand: aNode.
	^(operand notNil and: [operand endsWith: '(%rbp)']) ifTrue: [operand] ifFalse: [nil]
!
preservesVectorScratch: aNode
	"Only expressions known not to call out or use %xmm14 can share the scratch register."
	| name args |
	(aNode isVariable or: [aNode isConstant]) ifTrue: [^true].
	(aNode isKindOf: CCast) ifTrue: [^self preservesVectorScratch: aNode operand].
	(aNode isKindOf: CBinary) ifTrue: [
		^(#('+' '-') includes: aNode operator) and: [
			(self preservesVectorScratch: aNode left) and: [self preservesVectorScratch: aNode right]]].
	(aNode isKindOf: CCall) ifFalse: [^false].
	name := aNode function.
	(name isString and: [(module libraryForFunction: name) == Sse2]) ifFalse: [^false].
	args := aNode arguments.
	(#('_mm_loadu_si128' '_mm_set1_epi8' '_mm_movemask_epi8') includes: name) ifTrue: [
		^args size = 1 and: [self preservesVectorScratch: args first]].
	^(#('_mm_cmpeq_epi8' '_mm_and_si128') includes: name) and: [
		args size = 2 and: [(self alignedVectorOperand: args last) notNil and: [self preservesVectorScratch: args first]]]
! !
