!LTNativeFunction methodsFor: 'aggregate assignments'!
aggregateAssignment: aNode
	| left right type size |
	left := aNode left.
	right := aNode right.
	aNode operator = '=' ifFalse: [^self unsupportedExpression: aNode].
	type := self aggregateValueType: left.
	(type isStruct and: [type = (self aggregateValueType: right)]) ifFalse: [^self unsupportedExpression: aNode].
	size := LTNativeLinuxABI sizeOf: type.
	self address: left.
	self pushRax.
	((right isKindOf: CBinary) and: [right operator = '='])
		ifTrue: [self aggregateAssignment: right]
		ifFalse: [self address: right].
	self popInto: '%rdx'.
	"Keep leaf-function register locals intact. The SysV ABI requires DF clear."
	self emit: 'movq %rdi, %r10'.
	self emit: 'movq %rsi, %r11'.
	self emit: 'movq %rax, %rsi'.
	self emit: 'movq %rdx, %rdi'.
	self emit: 'movabsq $' , size printString , ', %rcx'.
	self emit: 'rep movsb'.
	self emit: 'movq %r10, %rdi'.
	self emit: 'movq %r11, %rsi'.
	self emit: 'movq %rdx, %rax'
!
aggregateValueType: aNode
	((aNode isKindOf: CUnary) and: [aNode operator = '*']) ifTrue: [
		| pointer |
		pointer := self valueType: aNode operand type.
		pointer isPointer ifFalse: [^self unsupportedExpression: aNode].
		^self valueType: pointer target].
	^self valueType: aNode type
! !
