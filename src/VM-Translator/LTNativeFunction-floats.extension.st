!LTNativeFunction class methodsFor: 'floating point'!
floatBits: value size: size
	| single bytes |
	size = 8 ifTrue: [^value asFloat asIEEEBits].
	single := value.
	(value isInteger and: [value abs highBit > 53]) ifTrue: [
		"Round wide integers straight to the single-precision significand."
		| magnitude shift significand remainder half |
		magnitude := value abs.
		shift := magnitude highBit - 24.
		significand := magnitude bitShift: shift negated.
		remainder := magnitude - (significand bitShift: shift).
		half := 1 bitShift: shift - 1.
		(remainder > half or: [remainder = half and: [significand odd]]) ifTrue: [
			significand := significand + 1].
		single := significand bitShift: shift.
		value < 0 ifTrue: [single := single negated]].
	bytes := ByteArray new: 4.
	bytes float32At: 1 put: single asFloat.
	^bytes uint32At: 1
! !

!LTNativeFunction methodsFor: 'floating point'!
floatConstant: aNode
	^self moveExpressionConstant: (self class floatBits: aNode value size: aNode type size)
!
floatSuffix: aType
	^aType size = 4 ifTrue: ['ss'] ifFalse: ['sd']
!
moveFloat: aType from: source to: destination
	| instruction src dst |
	src := source.
	dst := destination.
	instruction := aType size = 4
		ifTrue: [
			src = '%rax' ifTrue: [src := '%eax'].
			src = '%rcx' ifTrue: [src := '%ecx'].
			dst = '%rax' ifTrue: [dst := '%eax'].
			'movd ']
		ifFalse: ['movq '].
	^self emit: instruction , src , ', ' , dst
!
floatUnary: aNode
	| type |
	type := aNode type.
	(#('+' '-') includes: aNode operator) ifFalse: [^self unsupportedExpression: aNode].
	self expression: aNode operand.
	self convertFloatFrom: aNode operand type to: type.
	aNode operator = '+' ifTrue: [^self].
	"Flip just the sign bit, including for zero and NaN."
	type size = 4 ifTrue: [^self emit: 'xorl $0x80000000, %eax'].
	^self emit: 'btcq $63, %rax'
!
floatBinary: aNode
	| op type mnemonic |
	op := aNode operator.
	type := self floatOperandsOf: aNode.
	mnemonic := #(('+' 'add') ('-' 'sub') ('*' 'mul') ('/' 'div'))
		detect: [:pair | pair first = op] ifNone: [nil].
	mnemonic ifNil: [^self floatComparison: op type: type].
	self emit: mnemonic second , (self floatSuffix: type) , ' %xmm1, %xmm0'.
	^self moveFloat: type from: '%xmm0' to: '%rax'
!
floatOperandsOf: aNode
	| lt rt type |
	lt := aNode left type.
	rt := aNode right type.
	type := (lt isFloat and: [rt isFloat not or: [lt size >= rt size]]) ifTrue: [lt] ifFalse: [rt].
	self operandsLeft: (self floatOperand: aNode left as: type) right: (self floatOperand: aNode right as: type).
	self moveFloat: type from: '%rax' to: '%xmm0'.
	self moveFloat: type from: '%rcx' to: '%xmm1'.
	^type
!
floatOperand: aNode as: aType
	(aNode type isFloat and: [aNode type size = aType size]) ifTrue: [^aNode].
	^CCast to: aType operand: aNode
!
floatComparison: op type: aType
	| code |
	code := #(('==' 'e') ('!!=' 'ne') ('<' 'b') ('<=' 'be') ('>' 'a') ('>=' 'ae'))
		detect: [:pair | pair first = op]
		ifNone: [^TranslationError signal: 'native x86-64: unsupported FP operator ' , op].
	self emit: 'ucomi' , (self floatSuffix: aType) , ' %xmm1, %xmm0'.
	self emit: 'set' , code second , ' %al'.
	"Unordered sets ZF and CF as well as PF."
	(#('==' '<' '<=') includes: op) ifTrue: [
		self emit: 'setnp %cl'.
		self emit: 'andb %cl, %al'].
	op = '!!=' ifTrue: [
		self emit: 'setp %cl'.
		self emit: 'orb %cl, %al'].
	^self emit: 'movzbl %al, %eax'
!
floatNonzero: aType
	self moveFloat: aType from: '%rax' to: '%xmm0'.
	self emit: 'pxor %xmm1, %xmm1'.
	^self floatComparison: '!!=' type: aType
!
floatBranchOn: aNode ifTrue: aBoolean to: aLabel
	aNode type isFloat
		ifTrue: [
			self expression: aNode.
			self floatNonzero: aNode type]
		ifFalse: [self floatBinary: aNode].
	self emit: 'testl %eax, %eax'.
	^self emit: (aBoolean ifTrue: ['jne '] ifFalse: ['je ']) , aLabel
! !

!LTNativeFunction methodsFor: 'floating point conversions'!
convertFloatFrom: source to: target
	source isFloat ifTrue: [
		target isFloat ifTrue: [
			source size = target size ifTrue: [^self].
			self moveFloat: source from: '%rax' to: '%xmm0'.
			self emit: 'cvt' , (self floatSuffix: source) , '2' , (self floatSuffix: target) , ' %xmm0, %xmm0'.
			^self moveFloat: target from: '%xmm0' to: '%rax'].
		target isBool ifTrue: [^self floatNonzero: source].
		target isInteger ifTrue: [^self floatToIntegerFrom: source to: target]].
	(target isFloat and: [source isInteger or: [source isBool]]) ifTrue: [
		^self integerToFloatFrom: source to: target].
	^TranslationError signal: 'native x86-64: unsupported FP conversion from ' , source name , ' to ' , target name
!
isUnsigned64: aType
	^aType isInteger and: [aType size = 8 and: [aType isSigned not]]
!
integerToFloatFrom: source to: target
	| suffix nonnegative done |
	"Integer values in %rax are already widened according to their type."
	suffix := self floatSuffix: target.
	(self isUnsigned64: source) ifTrue: [
		nonnegative := self freshLabel.
		done := self freshLabel.
		self emit: 'testq %rax, %rax'.
		self emitBranch: 'jns' to: nonnegative fallsThrough: true.
		"Shift into the signed range, keeping a sticky bit for correct rounding."
		self emit: 'movl %eax, %ecx'.
		self emit: 'andl $1, %ecx'.
		self emit: 'shrq $1, %rax'.
		self emit: 'orq %rcx, %rax'.
		self emit: 'cvtsi2' , suffix , 'q %rax, %xmm0'.
		self emit: 'add' , suffix , ' %xmm0, %xmm0'.
		self jump: done.
		self label: nonnegative].
	self emit: 'cvtsi2' , suffix , 'q %rax, %xmm0'.
	done ifNotNil: [self label: done].
	^self moveFloat: target from: '%xmm0' to: '%rax'
!
floatToIntegerFrom: source to: target
	| suffix ordinary done |
	suffix := self floatSuffix: source.
	self moveFloat: source from: '%rax' to: '%xmm0'.
	(self isUnsigned64: target) ifTrue: [
		ordinary := self freshLabel.
		done := self freshLabel.
		"Values in [2^63, 2^64) are converted after removing their high bit."
		self moveExpressionConstant: (source size = 4 ifTrue: [16r5F000000] ifFalse: [16r43E0000000000000]).
		self moveFloat: source from: '%rax' to: '%xmm1'.
		self emit: 'ucomi' , suffix , ' %xmm1, %xmm0'.
		self emitBranch: 'jb' to: ordinary fallsThrough: true.
		self emit: 'sub' , suffix , ' %xmm1, %xmm0'.
		self emit: 'cvtt' , suffix , '2siq %xmm0, %rax'.
		self emit: 'btsq $63, %rax'.
		self jump: done.
		self label: ordinary].
	self emit: 'cvtt' , suffix , '2siq %xmm0, %rax'.
	done ifNotNil: [self label: done].
	^self normalize: target
! !

!LTNativeFunction methodsFor: 'scalar SysV ABI'!
sysVLocationsFor: types
	"Register names or byte offsets from the first stack argument."
	| integerRegisters integer fp stack |
	integerRegisters := #('%rdi' '%rsi' '%rdx' '%rcx' '%r8' '%r9').
	integer := fp := stack := 0.
	^types collect: [:type |
		(type isFloat and: [fp < 8])
			ifTrue: [fp := fp + 1. '%xmm' , (fp - 1) printString]
			ifFalse: [
				(type isFloat not and: [integer < integerRegisters size])
					ifTrue: [integer := integer + 1. integerRegisters at: integer]
					ifFalse: [stack := stack + 8. stack - 8]]]
!
sysVArgumentType: valueType fixedType: aTypeOrNil
	aTypeOrNil ifNotNil: [^aTypeOrNil].
	(valueType isFloat and: [valueType size = 4]) ifTrue: [^CTypeRegistry default at: 'double'].
	(valueType isBool or: [valueType isInteger and: [valueType size < 4]]) ifTrue: [^CTypeRegistry default at: 'int'].
	^valueType
!
sysVFPRegisterCount: locations
	^(locations select: [:location | location isString and: [location beginsWith: '%xmm']]) size
! !
