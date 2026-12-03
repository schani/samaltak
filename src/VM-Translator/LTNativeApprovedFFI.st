Object subclass: #LTNativeApprovedFFI
	instanceVariableNames: 'module stream'
	classVariableNames: ''
	package: 'VM-Translator'!

!LTNativeApprovedFFI class methodsFor: 'emitting'!
assemblyFor: aTCFunction rows: validatedRows on: aModuleEmitter
	^self new assemblyFor: aTCFunction function rows: validatedRows on: aModuleEmitter
! !

!LTNativeApprovedFFI methodsFor: 'emitting'!
assemblyFor: function rows: validatedRows on: aModuleEmitter
	| rows name done |
	module := aModuleEmitter.
	self checkDispatch: function.
	name := module validateSymbol: function cName.
	rows := validatedRows reject: [:row | row isTestOnly].
	(rows allSatisfy: [:row | row owner = function module name]) ifFalse: [
		self fail: function printString , ': mismatched approved FFI export owner'].
	stream := WriteStream on: String new.
	self instruction: '.text'.
	rows do: [:row | self witnessFor: row].
	self begin: name global: function isStatic not.
	rows isEmpty
		ifTrue: [self instructions: #('xorl %eax, %eax' 'ret')]
		ifFalse: [
			done := '.Llt_ffi_done_' , name.
			self instructions: #('pushq %r12' 'pushq %r13' 'pushq %r14'
				'movq %rdi, %r12' 'movl %esi, %r13d' 'movq %rdx, %r14').
			rows do: [:row | self lookup: row done: done].
			self instruction: 'xorl %eax, %eax'.
			self label: done.
			self instructions: #('popq %r14' 'popq %r13' 'popq %r12' 'ret')].
	self end: name.
	^stream contents
!
lookup: row done: done
	| again match ordinary sig symbol |
	again := self rowLabel: row suffix: 'next'.
	match := self rowLabel: row suffix: 'match'.
	ordinary := self rowLabel: row suffix: 'ordinary'.
	sig := row packedSignature.
	symbol := module validateSymbol: row nativeSymbol.
	self instruction: 'cmpl $' , sig printString , ', %r13d'.
	(sig bitAnd: 15) = 12 ifTrue: [
		"Nullable signed values keep the original signed ABI for older images."
		self instruction: 'je ' , match.
		self instruction: 'cmpl $' , (sig - 9) printString , ', %r13d'].
	self instruction: 'jne ' , again.
	self label: match.
	self instruction: 'movq %r12, %rdi'.
	self loadString: row name into: '%rsi'.
	self instructions: #('call strcmp@PLT' 'testl %eax, %eax').
	self instruction: 'jne ' , again.
	self instruction: 'leaq ' , symbol , '(%rip), %rax'.
	self instruction: 'movq %rax, (%r14)'.
	self loadString: 'SAMALTAK_FFI_NATIVE_TRACE' into: '%rdi'.
	self instructions: #('call getenv@PLT' 'testq %rax, %rax').
	self instruction: 'jz ' , ordinary.
	self instruction: 'cmpb $49, (%rax)'.
	self instruction: 'jne ' , ordinary.
	self instruction: 'cmpb $0, 1(%rax)'.
	self instruction: 'jne ' , ordinary.
	self instruction: 'leaq ' , (self rowLabel: row suffix: 'witness') , '(%rip), %rax'.
	self instruction: 'movq %rax, (%r14)'.
	self label: ordinary.
	self instruction: 'movl $' , row id printString , ', %eax'.
	self instruction: 'jmp ' , done.
	self label: again
!
witnessFor: row
	| name regs |
	name := self rowLabel: row suffix: 'witness'.
	regs := #('%rdi' '%rsi' '%rdx' '%rcx' '%r8' '%r9').
	self begin: name global: false.
	"Preserve all SysV argument registers, then restore the entry stack and tail-call the export."
	regs do: [:reg | self instruction: 'pushq ' , reg].
	self instruction: 'subq $72, %rsp'.
	0 to: 7 do: [:i |
		self instruction: 'movq %xmm' , i printString , ', ' , (i * 8) printString , '(%rsp)'].
	self loadString: (String with: Character lf) , 'ffi-native-entry ' , row id printString , (String with: Character lf) into: '%rdi'.
	self instructions: #('movq stderr@GOTPCREL(%rip), %rsi' 'movq (%rsi), %rsi' 'call fputs@PLT').
	0 to: 7 do: [:i |
		self instruction: 'movq ' , (i * 8) printString , '(%rsp), %xmm' , i printString].
	self instruction: 'addq $72, %rsp'.
	regs reverseDo: [:reg | self instruction: 'popq ' , reg].
	self instruction: 'jmp ' , (module validateSymbol: row nativeSymbol).
	self end: name
! !

!LTNativeApprovedFFI methodsFor: 'validation'!
checkDispatch: function
	| spec type |
	spec := #('const char *' 'uint32_t' 'uint64_t *').
	type := function functionType.
	((function arguments collect: [:arg | function declaredTypeOf: arg]) asArray = spec
		and: [(function pragmaAt: #returns:) = #('int32_t')
		and: [type isVariadic not and: [type abi isNil]]]) ifFalse: [
			self fail: function printString , ': invalid approved FFI lookup ABI']
!
fail: aString
	^TranslationError signal: aString
! !

!LTNativeApprovedFFI methodsFor: 'assembly'!
instruction: aString
	stream tab; nextPutAll: aString; lf
!
instructions: strings
	strings do: [:line | self instruction: line]
!
label: name
	stream nextPutAll: name; nextPut: $:; lf
!
begin: name global: global
	self instruction: '.p2align 4'.
	global ifTrue: [self instruction: '.globl ' , name].
	self instruction: '.type ' , name , ', @function'.
	self label: name
!
end: name
	self instruction: '.size ' , name , ', .-' , name
!
rowLabel: row suffix: suffix
	^'.Llt_ffi_' , row id printString , '_' , suffix
!
loadString: aString into: register
	self instruction: 'leaq ' , (module stringLabel: aString) , '(%rip), ' , register
! !
