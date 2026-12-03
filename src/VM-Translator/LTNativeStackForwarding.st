Object subclass: #LTNativeStackForwarding
	instanceVariableNames: 'slots slot register width'
	classVariableNames: ''
	package: 'VM-Translator'!

LTNativeStackForwarding comment: 'I keep one private frame store available for forwarding. A same-width load can use its source register until that register is written or the frame or memory may change. Unmodelled instructions and labels discard the fact.'!

!LTNativeStackForwarding methodsFor: 'forwarding'!
privateSlots: offsets
	slots := offsets.
	self reset
!
reset
	slot := nil
!
store: source bytes: bytes to: destination
	((destination beginsWith: '-') and: [slots includes: destination])
		ifTrue: [self storePrivate: source at: destination bytes: bytes]
		ifFalse: [self reset]
!
storePrivate: source at: destination bytes: bytes
	(self isValueRegister: source) ifFalse: [^self reset].
	slot := destination.
	register := source.
	width := bytes
!
load: source bytes: bytes into: destination
	| operand |
	slot isNil ifTrue: [^source].
	operand := (source = slot and: [bytes = width])
		ifTrue: [register]
		ifFalse: [source].
	"Destinations are full register names even for a narrow load."
	(destination = register or: [(self isValueRegister: destination) not]) ifTrue: [self reset].
	^operand
!
isValueRegister: operand
	^#('%rax' '%rbx' '%rcx' '%rdx' '%rsi' '%rdi' '%r8' '%r9' '%r10' '%r11'
		'%r12' '%r13' '%r14' '%r15') includes: operand
! !
