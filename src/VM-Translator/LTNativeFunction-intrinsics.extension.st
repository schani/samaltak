!LTNativeFunction methodsFor: 'intrinsics'!
emitIntrinsic: aCCall
	| name args overflow source bytes |
	name := aCCall function.
	name isString ifFalse: [^false].
	args := aCCall arguments.
	name = '__builtin_expect' ifTrue: [
		self expression: args first.
		args second isConstant ifFalse: [
			self pushRax.
			self expression: args second.
			self popInto: '%rax'].
		^true].
	(name = '__builtin_ctz' or: [name = '__builtin_ctzll']) ifTrue: [
		bytes := name = '__builtin_ctz' ifTrue: [4] ifFalse: [8].
		source := self expressionRegister: args first width: bytes.
		source ifNil: [self expression: args first. source := '%rax'].
		self emit: 'bsf' , (self suffixForBytes: bytes) , ' ' ,
			(self register: source bytes: bytes) , ', ' , (self register: '%rax' bytes: bytes).
		^true].
	name = '__builtin_unreachable' ifTrue: [self emitTerminal: 'ud2'. ^true].
	name = '__sync_synchronize' ifTrue: [self emit: 'mfence'. ^true].
	name = '__builtin___clear_cache' ifTrue: [
		args do: [:arg | self expression: arg].
		^true].
	(name = '__builtin_ia32_rdtsc' or: [
		name = 'samaltak_cycles' and: [(module libraryForFunction: name) == CycleCounter]]) ifTrue: [
		self emit: 'rdtsc'.
		self emit: 'shlq $32, %rdx'.
		self emit: 'orq %rdx, %rax'.
		^true].
	(name = 'lt_bits_of_double' or: [name = '__builtin_sqrt']) ifTrue: [
		self expression: args first.
		self convertExpressionFrom: args first type to: (CTypeRegistry default at: 'double').
		name = '__builtin_sqrt' ifTrue: [
			self emit: 'movq %rax, %xmm0'.
			self emit: 'sqrtsd %xmm0, %xmm0'.
			self emit: 'movq %xmm0, %rax'].
		^true].
	name = 'lt_double_from_bits' ifTrue: [
		self expression: args first.
		self convertExpressionFrom: args first type to: (CTypeRegistry default at: 'uint64_t').
		^true].
	name = 'lt_mul64' ifTrue: [self intrinsicMul64: args. ^true].
	name = 'lt_div128' ifTrue: [self intrinsicDiv128: args. ^true].
	(name = 'CPU_COUNT' and: [(module libraryForFunction: name) == LinuxJit]) ifTrue: [
		self intrinsicCPUCount: aCCall.
		^true].
	(#('atomic_load_explicit' 'atomic_store_explicit' 'atomic_exchange') includes: name) ifTrue: [
		self intrinsicAtomic: name arguments: args.
		^true].
	overflow := #(('__builtin_add_overflow' 'addq') ('__builtin_sub_overflow' 'subq') ('__builtin_mul_overflow' 'imulq'))
		detect: [:each | each first = name] ifNone: [^false].
	self intrinsicOverflow: args instruction: overflow second.
	^true
!
intrinsicCPUCount: aCCall
	"glibc CPU_COUNT(set) expands to __sched_cpucount(sizeof(cpu_set_t), set)."
	| registry bytes |
	registry := CTypeRegistry default.
	bytes := CSizeOf operandType: (registry at: 'cpu_set_t') type: (registry at: 'size_t').
	self call: (CCall function: '__sched_cpucount' arguments: (Array with: bytes with: aCCall arguments first) type: aCCall type) preservingAt: aCCall
!
intrinsicMul64: args
	self intrinsicOperands: args into: #('%rax' '%rdx' '%rcx' '%r11' '%r10').
	self emit: 'mulq %rdx'.
	self emit: 'addq %rcx, %rax'.
	self emit: 'adcq $0, %rdx'.
	self emit: 'addq %r11, %rax'.
	self emit: 'adcq $0, %rdx'.
	self emit: 'movq %rdx, (%r10)'
!
intrinsicDiv128: args
	self intrinsicOperands: args into: #('%rdx' '%rax' '%rcx' '%r10').
	self emit: 'divq %rcx'.
	self emit: 'movq %rdx, (%r10)'
!
intrinsicOverflow: args instruction: op
	self intrinsicOperands: args into: #('%rax' '%rcx' '%r10').
	self emit: op , ' %rcx, %rax'.
	self emit: 'movq %rax, (%r10)'.
	self emit: 'seto %al'.
	self emit: 'movzbl %al, %eax'
!
intrinsicOperands: args into: registers
	"Evaluate every operand before filling the scratch registers."
	args allButLast do: [:each | self expression: each. self pushRax].
	self expression: args last.
	self emit: 'movq %rax, ' , registers last.
	registers allButLast reverseDo: [:r | self popInto: r]
!
intrinsicAtomic: name arguments: args
	| type order value |
	type := args first type target.
	(#('atomic_int' 'atomic_bool') includes: type name) ifFalse: [
		^TranslationError signal: 'native x86-64: unsupported atomic type ' , type name].
	name = 'atomic_exchange' ifFalse: [
		order := args last.
		((order isKindOf: CRaw) and: [order text = 'memory_order_relaxed']) ifFalse: [
			^TranslationError signal: 'native x86-64: unsupported atomic memory order']].
	self expression: args first.
	"Aligned loads and stores are already atomic on x86-64, and xchg with memory is implicitly locked."
	name = 'atomic_load_explicit' ifTrue: [^self loadType: type from: '(%rax)'].
	self pushRax.
	value := args second.
	self expression: value.
	self convertExpressionFrom: value type to: type.
	self popInto: '%rcx'.
	name = 'atomic_store_explicit' ifTrue: [^self storeType: type to: '(%rcx)'].
	self emit: 'xchg' , (self suffixForBytes: type size) , ' ' , (self register: '%rax' bytes: type size) , ', (%rcx)'.
	self loadType: type from: '%rax'
! !
