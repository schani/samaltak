Object subclass: #LTNativeLinuxABI
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'VM-Translator'!

LTNativeLinuxABI comment: 'I describe the x86-64 GNU/Linux LP64 target independently of the host and the simulator. Only the glibc structures and opaque storage used by the headless VM are defined here.'!

!LTNativeLinuxABI class methodsFor: 'layout'!
sizeOf: aCType
	^(self layoutOf: aCType) first
!
alignmentOf: aCType
	^(self layoutOf: aCType) second
!
offsetOf: fieldName in: aCStructType
	| data absent |
	data := self layoutOf: aCStructType.
	absent := [TranslationError signal: 'native x86-64: unknown field ' , aCStructType name , '.' , fieldName].
	data size = 3 ifFalse: [^absent value].
	^data third at: fieldName asString ifAbsent: absent
!
storageTypeOf: fieldName in: aCStructType logicalType: aCType
	| struct |
	struct := aCStructType.
	[struct isKindOf: CTypedefType] whileTrue: [struct := struct base].
	(struct isExtern and: [struct name = 'struct timeval' and: [fieldName = 'tv_usec']]) ifTrue: [
		(aCType isInteger and: [aCType isSigned and: [aCType size <= 8]]) ifFalse: [
			^TranslationError signal: 'native x86-64: unsupported type for struct timeval.tv_usec'].
		^struct registry at: 'int64_t'].
	^aCType
! !

!LTNativeLinuxABI class methodsFor: 'private - layout'!
layoutOf: aCType
	(aCType isKindOf: CTypedefType) ifTrue: [^self layoutOf: aCType base].
	aCType isArray ifTrue: [
		| element |
		element := self layoutOf: aCType element.
		^{element first * aCType count. element second}].
	aCType isStruct ifTrue: [
		^aCType layoutFor: self ifAbsentPut: [
			aCType isExtern ifTrue: [self externLayoutOf: aCType] ifFalse: [self layoutOfVMStruct: aCType]]].
	aCType isOpaque ifTrue: [^self externLayoutOf: aCType].
	aCType isPointer ifTrue: [^#(8 8)].
	(aCType isInteger or: [aCType isBool or: [aCType isFloat]]) ifTrue: [
		"Registry scalars use LP64 widths; on this target their natural alignment equals their size."
		^Array with: aCType size with: aCType size].
	^self unknownLayout: aCType
!
externLayoutOf: aCType
	| row fields |
	row := self externLayouts detect: [:each | each first = aCType name] ifNone: [^self unknownLayout: aCType].
	row size = 3 ifTrue: [^row allButFirst].
	fields := Dictionary new.
	row fourth do: [:field | fields at: field first asString put: field second].
	^{row second. row third. fields}
!
externLayouts
	"Rows: C name, size, alignment, optional C field offsets."
	^#(
		('struct timespec' 16 8 ((tv_sec 0) (tv_nsec 8)))
		('struct timeval' 16 8 ((tv_sec 0) (tv_usec 8)))
		('struct itimerspec' 32 8 ((it_interval 0) (it_value 16)))
		(pthread_attr_t 56 8)
		(pthread_mutex_t 40 8)
		(pthread_mutexattr_t 4 4)
		(pthread_cond_t 48 8)
		(pthread_condattr_t 4 4)
		(cpu_set_t 128 8)
		(__m128i 16 16))
!
layoutOfVMStruct: aCStructType
	| structClass registry decls offset alignment fields |
	structClass := aCStructType structClass.
	registry := aCStructType registry.
	decls := structClass fields.
	decls isEmpty ifTrue: [^self unknownLayout: aCStructType].
	offset := 0.
	alignment := 1.
	fields := Dictionary new.
	decls do: [:spec |
		| group size align members |
		group := spec first == #union ifTrue: [spec allButFirst] ifFalse: [Array with: spec].
		group isEmpty ifTrue: [^self unknownLayout: aCStructType].
		size := 0.
		align := 1.
		members := group collect: [:member |
			| layout |
			layout := self layoutOf: (registry parse: member second).
			size := size max: layout first.
			align := align max: layout second.
			(structClass cNameOfField: member first) asString].
		alignment := alignment max: align.
		offset := self round: offset to: align.
		members do: [:name | fields at: name put: offset].
		offset := offset + (self round: size to: align)].
	^{self round: offset to: alignment. alignment. fields}
!
round: size to: alignment
	^((size + alignment - 1) // alignment) * alignment
!
unknownLayout: aCType
	| kind |
	kind := (aCType isStruct and: [aCType isExtern]) ifTrue: ['extern struct '] ifFalse: [''].
	^TranslationError signal: 'native x86-64: unknown layout of ' , kind , aCType name
! !

!LTNativeLinuxABI class methodsFor: 'libc'!
macro: aName ifAbsent: aBlock
	^(self macroValues detect: [:each | each first = aName] ifNone: [^aBlock value]) second
!
macroValues
	^#(
		(PROT_READ 1) (PROT_WRITE 2) (PROT_EXEC 4)
		(MAP_PRIVATE 2) (MAP_ANON 16r20) (MAP_FIXED 16r10) (MAP_NORESERVE 16r4000) (MAP_FAILED -1)
		(MADV_DONTNEED 4)
		(CLOCK_MONOTONIC 1) (CLOCK_THREAD_CPUTIME_ID 3) (TFD_CLOEXEC 16r80000)
		(SEEK_SET 0) (RTLD_NOW 2) (RTLD_LOCAL 0)
		(memory_order_relaxed 0))
! !
