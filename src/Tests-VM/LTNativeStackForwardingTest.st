LTNativeFunction subclass: #LTNativeStackForwardingTestEmitter
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!LTNativeStackForwardingTestEmitter methodsFor: 'testing'!
assemblyFor: aBlock
	| word int |
	word := CTypeRegistry default at: 'uint64_t'.
	int := CTypeRegistry default at: 'int32_t'.
	types := Dictionary newFrom: {'word' -> word. 'escaped' -> word. 'otherWord' -> word. 'int' -> int}.
	locations := Dictionary newFrom: {'word' -> '-8(%rbp)'. 'escaped' -> '-16(%rbp)'.
		'otherWord' -> '-16(%rbp)'. 'int' -> '-20(%rbp)'}.
	addressed := Set with: 'escaped'.
	localBytes := 20.
	temporaryBytes := 0.
	maximumTemporaryBytes := 0.
	self prepareStackForwarding.
	stream := WriteStream on: String new.
	aBlock value: self.
	^stream contents
! !

TestCase subclass: #LTNativeStackForwardingTest
	instanceVariableNames: 'word int unsigned'
	classVariableNames: ''
	package: 'Tests-VM'!

!LTNativeStackForwardingTest methodsFor: 'building'!
setUp
	word := CTypeRegistry default at: 'uint64_t'.
	int := CTypeRegistry default at: 'int32_t'.
	unsigned := CTypeRegistry default at: 'uint32_t'
!
check: aBlock emits: instructions
	| expected |
	expected := WriteStream on: String new.
	instructions do: [:each | expected tab; nextPutAll: each; lf].
	self assert: (LTNativeStackForwardingTestEmitter new assemblyFor: aBlock) equals: expected contents
! !

!LTNativeStackForwardingTest methodsFor: 'tests'!
testWordMoveAndSelfReload
	self check: [:e |
		e storeType: word from: '%rax' to: '-8(%rbp)'.
		e loadType: word from: '-8(%rbp)' into: '%rcx'.
		e loadType: word from: '-8(%rbp)' into: '%rax']
		emits: #('movq %rax, -8(%rbp)' 'movq %rax, %rcx')
!
testNarrowForwardingStillExtends
	self check: [:e |
		e storeType: int from: '%r8' to: '-20(%rbp)'.
		e loadType: int from: '-20(%rbp)' into: '%r9'.
		e loadType: unsigned from: '-20(%rbp)' into: '%r8']
		emits: #('movl %r8d, -20(%rbp)' 'movslq %r8d, %r9' 'movl %r8d, %r8d')
!
testNormalizingWriteClobbersCachedRegister
	self check: [:e |
		e storeType: word from: '%r8' to: '-8(%rbp)'.
		e loadType: unsigned from: '%r8' into: '%r8'.
		e loadType: word from: '-8(%rbp)' into: '%rax']
		emits: #('movq %r8, -8(%rbp)' 'movl %r8d, %r8d' 'movq -8(%rbp), %rax')
!
testFrameRegisterWrite
	self check: [:e |
		e storeType: word from: '%rax' to: '-8(%rbp)'.
		e loadWordFrom: '%rcx' into: '%rbp'.
		e loadType: word from: '-8(%rbp)' into: '%rax']
		emits: #('movq %rax, -8(%rbp)' 'movq %rcx, %rbp' 'movq -8(%rbp), %rax')
!
testEmitterBarriers
	#('call other' 'jmp *%rax' 'jne alternate' 'xorl %eax, %eax' 'movb $7, -7(%rbp)'
		'xchgq %r11, (%rcx)' '.p2align 4') do: [:instruction |
		self check: [:e |
			e storeType: word from: '%rax' to: '-8(%rbp)'.
			e emit: instruction.
			e loadType: word from: '-8(%rbp)' into: '%rax']
			emits: {'movq %rax, -8(%rbp)'. instruction. 'movq -8(%rbp), %rax'}]
!
testLabelIsAJoin
	| assembly |
	assembly := LTNativeStackForwardingTestEmitter new assemblyFor: [:e |
		e storeType: word from: '%rax' to: '-8(%rbp)'.
		e label: 'join'.
		e loadType: word from: '-8(%rbp)' into: '%rax'].
	self assert: (assembly includesSubstring: ('join:' , (String with: Character lf) , (String with: Character tab)
		, 'movq -8(%rbp), %rax'))
!
testWidthAndPrivateStorageMustMatch
	self check: [:e |
		e storeType: word from: '%rax' to: '-8(%rbp)'.
		e loadType: int from: '-8(%rbp)' into: '%rcx'.
		e storeType: word from: '%rax' to: '-16(%rbp)'.
		e loadType: word from: '-16(%rbp)' into: '%rax'.
		e storeType: word from: '%rax' to: '-8(%rbp)'.
		e storeType: word from: '%rcx' to: '(%rdx)'.
		e loadType: word from: '-8(%rbp)' into: '%rax']
		emits: #('movq %rax, -8(%rbp)' 'movslq -8(%rbp), %rcx'
			'movq %rax, -16(%rbp)' 'movq -16(%rbp), %rax'
			'movq %rax, -8(%rbp)' 'movq %rcx, (%rdx)' 'movq -8(%rbp), %rax')
!
testCompilerOwnedTemporary
	self check: [:e |
		e pushRax.
		e popInto: '%rcx']
		emits: #('movq %rax, -32(%rbp)' 'movq %rax, %rcx')
! !
