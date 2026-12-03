VMModule subclass: #LTNativeDispatchFixture
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!LTNativeDispatchFixture methodsFor: 'probe'!
ltDispatchProbe: key targets: targets
	<export>
	<var: #key type: 'int32_t'>
	<var: #targets type: 'void **'>
	<returns: 'int32_t'>
	^key
! !

TestCase subclass: #LTNativeControlTest
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!LTNativeControlTest methodsFor: 'tests'!
testComputedGoto
	| translator original word pointer targets key table update assembly |
	translator := VMTranslator modules: {LTNativeDispatchFixture} header: 'dispatch'.
	translator setArch: #x86_64.
	original := translator prepareTypedFunctions first.
	word := original function returnType.
	targets := CVarRef name: 'targets' type: (original function parameterTypeAt: 2).
	pointer := targets type target.
	key := CVarRef name: 'key' type: word.
	table := CArrayType of: pointer count: 2.
	update := self assignmentTo: key value: (CBinary operator: '-' left: key right: (CConst value: 37 type: word) type: word).
	#('int8_t' 'uint8_t') with: #('movsbq' 'movzbq') do: [:typeName :extend |
		| index transfer change |
		index := CCast to: (translator registry at: typeName) operand: key.
		index := CStatementExpr block: (CBlock with: update) result: index type: index type.
		transfer := CGoto computed: (CIndex base: (CVarRef name: 'ops' type: table) index: index type: pointer).
		assembly := self emit: transfer
			locals: {(CDeclaration name: 'ops' type: table initializer: (CDispatchTable labels: #('first' 'second'))) beStatic; yourself}
			function: original function translator: translator.
		self assert: (assembly includesSubstring: (extend , ' %al, %rax')).
		self assert: (assembly includesSubstring: 'jmp *(%rcx,%rax,8)').
		self assert: (assembly includesSubstring: '.quad .Llt.fn.lt_dispatch_probe.label.first').
		self assert: (assembly includesSubstring: '.quad .Llt.fn.lt_dispatch_probe.label.second').
		self assert: (assembly includesSubstring: '.Llt.fn.lt_dispatch_probe.label.first:').
		self assert: (assembly includesSubstring: '.Llt.fn.lt_dispatch_probe.label.second:').
		change := assembly indexOfSubCollection: 'subl $37,'.
		change = 0 ifTrue: [change := assembly indexOfSubCollection: 'leal -37('].
		self assert: change > 0.
		self assert: change < (assembly indexOfSubCollection: extend)].
	update := self assignmentTo: targets value: (CBinary operator: '+' left: targets
		right: (CConst value: 37 type: word) type: targets type).
	targets := CStatementExpr block: (CBlock with: update) result: targets type: targets type.
	assembly := self emit: (CGoto computed: (CIndex base: targets index: key type: pointer))
		locals: #() function: original function translator: translator.
	self assert: (assembly includesSubstring: '296').
	self assert: (assembly includesSubstring: 'jmp *%rax').
	self deny: (assembly includesSubstring: 'jmp *(%rcx,%rax,8)').
	self assert: (assembly includesSubstring: '.Llt.fn.lt_dispatch_probe.label.first:').
	self assert: (assembly includesSubstring: '.Llt.fn.lt_dispatch_probe.label.second:')
! !

!LTNativeControlTest methodsFor: 'building'!
assignmentTo: variable value: expression
	^CExprStatement expression: (CBinary operator: '=' left: variable right: expression type: variable type)
!
emit: transfer locals: locals function: function translator: translator
	| body |
	body := CBlock new add: transfer; yourself.
	#('first' 'second') doWithIndex: [:name :i |
		body add: (CLabel name: name); add: (CReturn expression: (CConst value: i type: function returnType))].
	^self emitBody: body locals: locals function: function translator: translator
!
emitBody: body locals: locals function: function translator: translator
	| typed |
	typed := TCFunction new setFunction: function locals: locals body: body; yourself.
	^(LTNativeModule new
		setFunctions: {typed} modules: translator translatedModules
		selected: (IdentitySet with: LTNativeDispatchFixture) translator: translator) assembly
! !

VMModule subclass: #LTNativeVolatileFixture
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!LTNativeVolatileFixture methodsFor: 'probe'!
volatileLocalProbe
	<export>
	<var: #x type: 'volatile int32_t'>
	<returns: 'int32_t'>
	| x |
	x := 1.
	^x
! !

!LTNativeControlTest methodsFor: 'tests'!
testVolatileRejectedOnlyInNative
	| translator c before error |
	translator := VMTranslator modules: {LTNativeVolatileFixture} header: 'probe'.
	translator setArch: #x86_64.
	before := CTypeRegistry default.
	c := translator translate.
	error := [translator nativeAssembly. 'accepted'] on: TranslationError do: [:e | e messageText].
	self assert: (error includesSubstring: 'unsupported volatile qualifier in volatile int32_t').
	self assert: CTypeRegistry default == before.
	self assert: translator translate equals: c
!
testVolatileInDeclarators
	| registry |
	registry := LTNativeTypeRegistry new initializeFromImage.
	#('int * volatile' 'int * __volatile' 'int * __volatile__' 'void (*)(const int volatile *)' 'void (* volatile)(void)') do: [:type |
		self should: [registry parse: type] raise: TranslationError].
	self should: [registry parsePrototype: 'void consume(volatile int *p)'] raise: TranslationError.
	self assert: (registry parse: 'void (*)(const int *)') name
		equals: (CTypeRegistry default parse: 'void (*)(const int *)') name
! !

CLibrary subclass: #LTNativeVolatileLibrary
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!LTNativeVolatileLibrary methodsFor: 'externs'!
probe: cell
	<c: 'int lt_volatile_extern(volatile int *cell)'>
! !

VMModule subclass: #LTNativeVolatileExternFixture
	instanceVariableNames: 'library'
	classVariableNames: ''
	package: 'Tests-VM'!

!LTNativeVolatileExternFixture class methodsFor: 'declaring'!
declarations
	^#((library LTNativeVolatileLibrary))
! !

!LTNativeVolatileExternFixture methodsFor: 'probe'!
externProbe: cell
	<export>
	<var: #cell type: 'int *'>
	<returns: 'int'>
	^library probe: cell
! !

!LTNativeControlTest methodsFor: 'tests'!
testVolatileExternRejectedOnlyWhenReferenced
	| translator message |
	translator := VMTranslator modules: {LTNativeDispatchFixture} header: 'probe'.
	self assert: (translator nativeAssembly includesSubstring: 'lt_dispatch_probe:').
	translator := VMTranslator modules: {LTNativeVolatileExternFixture} header: 'probe'.
	message := [translator nativeAssembly. 'accepted'] on: TranslationError do: [:e | e messageText].
	self assert: (message includesSubstring: 'unsupported volatile qualifier in int lt_volatile_extern')
!
testVolatileTypedefRejectedDuringRegistryInitialization
	| translator |
	LTNativeVolatileFixture class compile: 'typedefs ^#((lt_volatile_alias ''int * volatile''))' classified: 'declaring'.
	[translator := VMTranslator modules: {LTNativeVolatileFixture} header: 'probe'.
	self assert: (translator registry parse: 'lt_volatile_alias') isPointer.
	self should: [translator nativeAssembly] raise: TranslationError]
		ensure: [LTNativeVolatileFixture class removeSelector: #typedefs. CTypeRegistry reset]
! !

VMModule subclass: #LTNativeMaskFixture
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!LTNativeMaskFixture methodsFor: 'probes'!
maskRegister: word
	<export>
	<var: #word type: 'uint64_t'>
	<returns: 'int32_t'>
	(word bitAnd: 7) = 0 ifTrue: [^11].
	^19
!
maskMemory: words
	<export>
	<var: #words type: 'uint64_t *'>
	<returns: 'bool'>
	^((words at: 0) bitAnd: 16r8000) ~= 0
!
maskSigned: byte
	<export>
	<var: #byte type: 'int8_t'>
	<returns: 'bool'>
	^(0 = (byte bitAnd: 16r8000))
!
maskNegative: word
	<export>
	<var: #word type: 'uint64_t'>
	<returns: 'bool'>
	^(word bitAnd: -2) ~= 0
!
maskLarge: word
	<export>
	<var: #word type: 'uint64_t'>
	<returns: 'bool'>
	^(word bitAnd: 16r8000000000000000) ~= 0
!
maskEffect: words
	<export>
	<var: #words type: 'uint64_t *'>
	<returns: 'bool'>
	^((self maskBump: words) bitAnd: 7) ~= 0
!
maskBump: words
	<function>
	<var: #words type: 'uint64_t *'>
	<returns: 'uint64_t'>
	| old |
	old := words at: 0.
	words at: 0 put: old + 1.
	^old
! !

!LTNativeControlTest methodsFor: 'tests'!
testImmediateMaskTests
	| translator assembly |
	translator := VMTranslator modules: {LTNativeMaskFixture} header: 'mask'.
	translator setArch: #x86_64; setOS: #linux.
	assembly := translator nativeAssembly.
	self assert: (assembly includesSubstring: 'testb $7, %dil').
	self assert: (assembly includesSubstring: 'testw $32768, 0(%rdi)').
	self assert: (assembly includesSubstring: 'testw $32768, %di').
	self assert: (assembly includesSubstring: 'testq $-2, %rdi').
	self assert: (assembly includesSubstring: 'movabsq $-9223372036854775808, %rax').
	self assert: (assembly includesSubstring: 'call mask_bump').
	self assert: (assembly includesSubstring: 'testb $7, %al')
! !

!LTNativeControlTest methodsFor: 'tests'!
testImmediateMaskTruthBranch
	| translator original word condition branch assembly |
	translator := VMTranslator modules: {LTNativeDispatchFixture} header: 'mask'.
	translator setArch: #x86_64.
	original := translator prepareTypedFunctions first.
	word := original function returnType.
	condition := CBinary operator: '&' left: (CVarRef name: 'key' type: word)
		right: (CConst value: 7 type: word) type: word.
	branch := CIf condition: condition
		then: (CBlock with: (CReturn expression: (CConst value: 3 type: word))) else: nil.
	assembly := self emit: branch locals: #() function: original function translator: translator.
	self assert: (assembly includesSubstring: 'testb $7, %dil')
! !

!LTNativeControlTest methodsFor: 'reachability'!
reachabilityAssembly: build
	| translator function parts |
	translator := VMTranslator modules: {LTNativeDispatchFixture} header: 'reachability'.
	translator setArch: #x86_64.
	function := translator prepareTypedFunctions first function.
	parts := build value: function.
	^self emitBody: (CBlock new addAll: parts first; yourself) locals: parts second
		function: function translator: translator
!
testUnreachableCycle
	| assembly |
	assembly := self reachabilityAssembly: [:function |
		| word |
		word := function returnType.
		{{CReturn expression: (CConst value: 31 type: word).
			CLabel name: 'dead_first'.
			CGoto label: 'dead_second'.
			CLabel name: 'dead_second'.
			CGoto label: 'dead_first'}.
		#()}].
	self assert: (assembly includesSubstring: 'movl $31, %eax').
	self deny: (assembly includesSubstring: '.label.dead_')
!
testBackwardGotoAndLabelFallthrough
	| assembly |
	assembly := self reachabilityAssembly: [:function |
		| key word branch |
		word := function returnType.
		key := CVarRef name: 'key' type: word.
		branch := CIf condition: key then: (CBlock with: (CGoto label: 'back')) else: nil.
		{{CGoto label: 'check'.
			CReturn expression: (CConst value: 61 type: word).
			CLabel name: 'back'.
			CLabel name: 'through'.
			CReturn expression: (CConst value: 62 type: word).
			CLabel name: 'check'.
			branch.
			CReturn expression: (CConst value: 63 type: word)}.
		#()}].
	self deny: (assembly includesSubstring: 'movl $61, %eax').
	self assert: (assembly includesSubstring: '.label.back:').
	self assert: (assembly includesSubstring: '.label.through:').
	self assert: (assembly includesSubstring: 'movl $62, %eax').
	self assert: (assembly includesSubstring: 'movl $63, %eax')
!
testAddressTakenWithoutComputedGoto
	| assembly |
	assembly := self reachabilityAssembly: [:function |
		| word pointer targets slot address |
		word := function returnType.
		targets := CVarRef name: 'targets' type: (function parameterTypeAt: 2).
		pointer := targets type target.
		slot := CIndex base: targets index: (CConst value: 0 type: word) type: pointer.
		address := (CLabelAddress label: 'address_taken') type: pointer.
		{{self assignmentTo: slot value: address.
			CReturn expression: (CConst value: 71 type: word).
			CLabel name: 'address_taken'.
			CReturn expression: (CConst value: 72 type: word)}.
		#()}].
	self assert: (assembly includesSubstring: 'leaq .Llt.fn.lt_dispatch_probe.label.address_taken(%rip),').
	self assert: (assembly includesSubstring: '.label.address_taken:').
	self assert: (assembly includesSubstring: 'movl $72, %eax')
!
testUnusedDispatchTableKeepsTargets
	| assembly |
	assembly := self reachabilityAssembly: [:function |
		| word table |
		word := function returnType.
		table := CArrayType of: (function parameterTypeAt: 2) target count: 1.
		{{CReturn expression: (CConst value: 81 type: word).
			CReturn expression: (CConst value: 82 type: word).
			CLabel name: 'table_target'.
			CReturn expression: (CConst value: 83 type: word)}.
		{(CDeclaration name: 'ops' type: table initializer: (CDispatchTable labels: #('table_target'))) beStatic; yourself}}].
	self deny: (assembly includesSubstring: 'movl $82, %eax').
	self assert: (assembly includesSubstring: '.quad .Llt.fn.lt_dispatch_probe.label.table_target').
	self assert: (assembly includesSubstring: '.label.table_target:').
	self assert: (assembly includesSubstring: 'movl $83, %eax')
!
testUnreachableStillValidates
	self should: [self reachabilityAssembly: [:function |
		| word |
		word := function returnType.
		{{CReturn expression: (CConst value: 91 type: word).
			CReturn expression: (CRaw text: 'asm("int3")' type: word)}.
		#()}]] raise: TranslationError
!
testUnresolvedDeadJumpIsNotHidden
	| assembly |
	assembly := self reachabilityAssembly: [:function |
		{{CReturn expression: (CConst value: 101 type: function returnType).
			CGoto label: 'missing'}.
		#()}].
	self assert: (assembly includesSubstring: 'jmp .Llt.fn.lt_dispatch_probe.label.missing')
! !

VMModule subclass: #LTNativeAddressFixture
	instanceVariableNames: 'slots'
	classVariableNames: ''
	package: 'Tests-VM'!

!LTNativeAddressFixture class methodsFor: 'declaring'!
declarations
	^#((slots 'uint64_t[8]'))
! !

!LTNativeAddressFixture methodsFor: 'probes'!
loadSlot: key
	<export>
	<var: #key type: 'uint64_t'>
	<returns: 'uint64_t'>
	^slots at: (key bitAnd: 7)
!
previousSlot: p distance: distance
	<export>
	<var: #p type: 'uint64_t *'>
	<var: #distance type: 'int32_t'>
	<returns: 'uint64_t'>
	^p at: distance negated
!
nextSlot: p
	<export>
	<var: #p type: 'uint64_t *'>
	<returns: 'uint64_t'>
	| cursor |
	cursor := p + 1.
	^cursor value bitXor: (cursor at: 1)
!
slotAtByteAddress: address
	<export>
	<var: #address type: 'uintptr_t'>
	<returns: 'uint64_t'>
	^(self cCoerce: address + 8 to: 'uint64_t *') value
! !

!LTNativeControlTest methodsFor: 'tests'!
testIndexedAddressSelection
	| translator assembly |
	translator := VMTranslator modules: {LTNativeAddressFixture} header: 'address'.
	translator setArch: #x86_64; setOS: #linux.
	assembly := translator nativeAssembly.
	self assert: (assembly includesSubstring: 'leaq slots(%rip), %rcx').
	self assert: (assembly includesSubstring: 'movq (%rcx,%rax,8), %rax').
	self assert: (assembly includesSubstring: 'movq (%rdi,%rax,8), %rax').
	self assert: (assembly includesSubstring: 'leaq 8(%rdi), %rdi').
	self assert: (assembly includesSubstring: 'movq 8(%rdi), %rax')
! !
