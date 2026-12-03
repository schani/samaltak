Object subclass: #LTNativeModule
	instanceVariableNames: 'translator ownModules ownFunctions functions nativeFunctions signatures libraries globals globalNames externalGlobals strings data executable'
	classVariableNames: ''
	package: 'VM-Translator'!

LTNativeModule comment: 'I assemble one x86-64 Linux translation from the typed Lowtalk trees, with one symbol table and string pool.'!

!LTNativeModule methodsFor: 'generating'!
setFunctions: cFunctions modules: tModules selected: selected translator: aTranslator
	translator := aTranslator.
	functions := Dictionary new.
	nativeFunctions := Set new.
	signatures := Dictionary new.
	libraries := Dictionary new.
	globals := Dictionary new.
	globalNames := IdentityDictionary new.
	externalGlobals := Set new.
	strings := Dictionary new.
	ownModules := tModules select: [:m | selected includes: m moduleClass].
	ownModules size = selected size ifFalse: [self fail: 'selected modules are not in the Linux translation'].
	ownFunctions := cFunctions select: [:f | selected includes: f function module moduleClass].
	cFunctions do: [:f |
		| function ours |
		function := f function.
		ours := selected includes: function module moduleClass.
		((ours or: [function isStatic not]) and: [self supportsOSOf: function module moduleClass]) ifTrue: [
			self addFunction: function native: ours]].
	translator referencedExterns do: [:ext |
		(self supportsOSOf: ext library) ifTrue: [self addExtern: ext]].
	self addExtern: (translator externFor: #memset:value:size: library: LibC).
	(self libraryForFunction: 'CPU_COUNT') == LinuxJit ifTrue: [self addCPUCountSignature].
	translator primitives notEmpty ifTrue: [
		self addGlobal: 'vm_primitive_table' type: (translator registry parse: 'PrimitiveEntry[1]') external: true.
		self addGlobal: 'vm_primitive_count' type: (translator registry at: 'int') external: true].
	self indexGlobalsIn: tModules
!
assembly
	^self assemblyIncludingPrimitiveTable: false
!
assemblyWithPrimitiveTable
	^self assemblyIncludingPrimitiveTable: true
!
assemblyIncludingPrimitiveTable: aBoolean
	| s |
	strings := Dictionary new.
	data := WriteStream on: String new.
	ownModules do: [:m | self checkModule: m. (self dataGlobalsOf: m) do: [:g | self emitGlobal: g]].
	s := WriteStream on: String new.
	s nextPutAll: '.text'; lf.
	ownFunctions do: [:f | s nextPutAll: (self assemblyFor: f); lf].
	s nextPutAll: data contents.
	self emitStringsOn: s.
	aBoolean ifTrue: [s nextPutAll: self primitiveTableAssembly].
	s nextPutAll: '.section .note.GNU-stack,"",@progbits'; lf.
	^s contents
!
primitiveTableAssembly
	| primitives |
	primitives := translator primitives select: [:f | ownModules identityIncludes: f module].
	primitives isEmpty ifTrue: [^''].
	^LTNativePrimitiveTable assemblyFor: primitives layout: (translator registry at: 'PrimitiveEntry')
!
assemblyErrors
	| errors report |
	errors := OrderedCollection new.
	report := [:block | block on: TranslationError do: [:e | errors add: e messageText]].
	strings := Dictionary new.
	data := WriteStream on: String new.
	ownModules do: [:m |
		report value: [self checkModule: m].
		(self dataGlobalsOf: m) do: [:g | report value: [self emitGlobal: g]]].
	ownFunctions do: [:f | report value: [self assemblyFor: f]].
	report value: [self primitiveTableAssembly].
	^errors
!
assemblyFor: aTCFunction
	(aTCFunction function hasPragma: #approvedFFIDispatch) ifTrue: [
		^LTNativeApprovedFFI assemblyFor: aTCFunction
			rows: (translator approvedFFIRows select: [:row | row owner = aTCFunction function module name])
			on: self].
	^LTNativeFunction new generate: aTCFunction on: self
!
checkModule: aModule
	| c |
	c := aModule moduleClass.
	(c class includesSelector: #cPreamble) ifFalse: [^self].
	"The cycle counter's native intrinsic replaces the C implementation."
	(c == Scheduler and: [c cPreamble = c cycleCounterPreamble]) ifFalse: [
		self fail: aModule name , ' has a C preamble']
! !

!LTNativeModule methodsFor: 'linkage'!
forExecutable
	"Use only when linking a PIE, not a shared object."
	executable := true.
	^self
!
isExecutable
	^executable == true
! !

!LTNativeModule methodsFor: 'symbols'!
supportsOSOf: aClass
	^aClass targetOS isNil or: [aClass targetOS = #linux]
!
dataGlobalsOf: aModule
	^((aModule globals values reject: [:g | g isModuleReference or: [g isRegister]])
		asSortedCollection: [:a :b | a name <= b name])
!
indexGlobalsIn: tModules
	| visible names |
	visible := OrderedCollection new.
	tModules do: [:m |
		(self supportsOSOf: m moduleClass) ifTrue: [
			| ours |
			ours := ownModules identityIncludes: m.
			(self dataGlobalsOf: m) do: [:g |
				(ours or: [g isUsedOutside]) ifTrue: [visible add: g]]]].
	names := Bag withAll: (visible collect: [:g | self validateSymbol: g cName]).
	visible do: [:g |
		| name |
		name := g cName.
		(g isUsedOutside not and: [
			(names occurrencesOf: name) > 1 or: [(globals includesKey: name) or: [signatures includesKey: name]]]) ifTrue: [
				| prefix i |
				prefix := self validateSymbol: ('lt_private_' , g module cFileName , '_' , name).
				i := 1.
				name := prefix.
				[(names includes: name) or: [(globals includesKey: name) or: [signatures includesKey: name]]] whileTrue: [
					i := i + 1.
					name := prefix , '_' , i printString]].
		self addGlobal: name type: g type external: (ownModules identityIncludes: g module) not.
		globalNames at: g put: name]
!
symbolForVariable: aCVarRef
	| origin |
	origin := aCVarRef globalReference.
	(origin isKindOf: TGlobal) ifFalse: [^aCVarRef name].
	^globalNames at: origin ifAbsent: [
		self fail: origin module name , '>>' , origin name , ' has no storage in this translation']
!
directGlobalSymbolFor: aCVarRef
	| origin name |
	origin := aCVarRef globalReference.
	(origin isKindOf: TGlobal) ifFalse: [^nil].
	origin type == aCVarRef type ifFalse: [^nil].
	(origin isUsedOutside and: [self isExecutable not]) ifTrue: [^nil].
	name := globalNames at: origin ifAbsent: [^nil].
	^(self isExternGlobal: name) ifTrue: [nil] ifFalse: [name]
!
validateSymbol: aString
	(aString isString and: [aString notEmpty and: [
		(aString first isLetter or: [aString first = $_]) and: [
			aString allSatisfy: [:c | c isAscii and: [c isAlphaNumeric or: [c = $_]]]]]]) ifFalse: [
		self fail: 'invalid assembly symbol ' , aString printString].
	^aString
!
addFunction: aTFunction native: aBoolean
	| name |
	name := self validateSymbol: aTFunction cName.
	aBoolean ifTrue: [
		(nativeFunctions includes: name) ifTrue: [self fail: 'duplicate function ' , name].
		nativeFunctions add: name].
	self addSignature: aTFunction functionType named: name.
	functions at: name put: aTFunction
!
addSignature: aCFunctionType named: aString
	(globals includesKey: aString) ifTrue: [self fail: 'duplicate symbol ' , aString].
	(signatures at: aString ifAbsent: [nil]) ifNotNil: [:previous |
		(self samePrototype: previous as: aCFunctionType) ifFalse: [
			self fail: 'conflicting declarations of ' , aString]].
	signatures at: aString put: aCFunctionType
!
samePrototype: a as: b
	^a returnType = b returnType and: [a parameterTypes = b parameterTypes and: [
		a isVariadic = b isVariadic and: [a abi = b abi]]]
!
addGlobal: aString type: aCType external: aBoolean
	self validateSymbol: aString.
	((globals includesKey: aString) or: [signatures includesKey: aString]) ifTrue: [
		self fail: 'duplicate symbol ' , aString].
	globals at: aString put: aCType.
	aBoolean ifTrue: [externalGlobals add: aString]
!
addExtern: aTExtern
	| name type |
	name := aTExtern cName.
	type := aTExtern type.
	aTExtern kind == #function ifTrue: [
		| owners intrinsicLibrary |
		self validateSymbol: name.
		(functions includesKey: name) ifTrue: [self fail: 'duplicate symbol ' , name].
		owners := libraries at: name ifAbsentPut: [IdentitySet new].
		owners add: aTExtern library.
		intrinsicLibrary := self intrinsicLibraryFor: name.
		(owners size > 1 and: [owners includes: intrinsicLibrary]) ifTrue: [
			self fail: 'ambiguous native intrinsic ' , name].
		aTExtern library == intrinsicLibrary ifTrue: [
			(self samePrototype: type as: (self intrinsicPrototypeFor: name)) ifFalse: [
				self fail: 'invalid native intrinsic prototype for ' , name].
			^self].
		(name beginsWith: '__builtin_') ifFalse: [self addSignature: type named: name]].
	aTExtern kind == #variable ifTrue: [
		((externalGlobals includes: name) and: [(globals at: name) = type]) ifTrue: [^self].
		self addGlobal: name type: type external: true]
!
intrinsicLibraryFor: aString
	aString = 'CPU_COUNT' ifTrue: [^LinuxJit].
	aString = 'samaltak_cycles' ifTrue: [^CycleCounter].
	^nil
!
intrinsicPrototypeFor: aString
	| registry |
	registry := translator registry.
	aString = 'CPU_COUNT' ifTrue: [
		^CFunctionType returning: (registry at: 'int') parameters: {self constCPUSetPointer}
			names: #('set') variadic: false].
	^CFunctionType returning: (registry at: 'uint64_t') parameters: #() names: #() variadic: false
!
constCPUSetPointer
	^(CConstType on: (translator registry at: 'cpu_set_t')) pointer
!
addCPUCountSignature
	| registry type name |
	name := '__sched_cpucount'.
	((functions includesKey: name) or: [libraries includesKey: name]) ifTrue: [
		self fail: 'reserved native symbol ' , name].
	registry := translator registry.
	type := CFunctionType
		returning: (registry at: 'int')
		parameters: {registry at: 'size_t'. self constCPUSetPointer}
		names: #('size' 'set')
		variadic: false.
	self addSignature: type named: name
!
signatureFor: aString
	^signatures at: aString ifAbsent: [nil]
!
libraryForFunction: aString
	| owners |
	owners := libraries at: aString ifAbsent: [^nil].
	^owners size = 1 ifTrue: [owners anyOne] ifFalse: [nil]
!
isFunction: aString
	^functions includesKey: aString
!
isGlobal: aString
	^globals includesKey: aString
!
isExternGlobal: aString
	^externalGlobals includes: aString
!
fail: aString
	^TranslationError signal: 'native: ' , aString
! !

!LTNativeModule methodsFor: 'data'!
stringLabel: aString
	^strings at: aString ifAbsentPut: ['.Llt.data.string.' , (strings size + 1) printString]
!
emitStringsOn: aStream
	strings isEmpty ifTrue: [^self].
	aStream nextPutAll: '.section .rodata'; lf.
	(strings associations asSortedCollection: [:a :b | a value <= b value]) do: [:entry |
		aStream nextPutAll: entry value; nextPut: $:; lf.
		self emitBytes: entry key utf8Encoded on: aStream.
		aStream nextPutAll: '    .byte 0'; lf]
!
emitBytes: aByteArray on: aStream
	1 to: aByteArray size by: 16 do: [:start |
		aStream nextPutAll: '    .byte '.
		start to: (start + 15 min: aByteArray size) do: [:i |
			i > start ifTrue: [aStream nextPutAll: ', '].
			aStream print: (aByteArray at: i)].
		aStream lf]
!
emitGlobal: aTGlobal
	| type name value |
	type := self storageType: aTGlobal type.
	name := globalNames at: aTGlobal.
	value := aTGlobal initialValue.
	data nextPutAll: (value isNil ifTrue: ['.bss'] ifFalse: ['.data']); lf.
	aTGlobal isUsedOutside ifTrue: [data nextPutAll: '.globl '; nextPutAll: name; lf].
	data
		nextPutAll: '.balign '; print: (LTNativeLinuxABI alignmentOf: type); lf;
		nextPutAll: '.type '; nextPutAll: name; nextPutAll: ', @object'; lf;
		nextPutAll: name; nextPut: $:; lf.
	self emitInitializer: value type: type global: aTGlobal.
	data nextPutAll: '.size '; nextPutAll: name; nextPutAll: ', '; print: (LTNativeLinuxABI sizeOf: type); lf
!
storageType: aCType
	| type |
	type := aCType.
	[type isKindOf: CTypedefType] whileTrue: [type := type base].
	^type
!
emitInitializer: aLiteral type: aCType global: aTGlobal
	| value |
	aLiteral isNil ifTrue: [^self emitZeros: (LTNativeLinuxABI sizeOf: aCType)].
	aCType isArray ifTrue: [^self emitArray: aLiteral type: aCType global: aTGlobal].
	value := aLiteral isSymbol
		ifTrue: [translator constantNamed: aLiteral in: aTGlobal module moduleClass ifAbsent: [
			^self unsupportedInitializer: aLiteral for: aTGlobal]]
		ifFalse: [aLiteral].
	aCType isPointer ifTrue: [
		(value isString and: [self isCharType: aCType target]) ifTrue: [
			data nextPutAll: '    .quad '; nextPutAll: (self stringLabel: value); lf.
			^self].
		value = 0 ifTrue: [^self emitInteger: 0 size: 8]].
	aCType isInteger ifTrue: [
		(value isInteger and: [value between: -16r8000000000000000 and: 16rFFFFFFFFFFFFFFFF]) ifTrue: [
			^self emitInteger: (aCType wrap: value) size: aCType size]].
	aCType isBool ifTrue: [
		(value == true or: [value == false or: [value isInteger]]) ifTrue: [
			^self emitInteger: ((value == false or: [value = 0]) ifTrue: [0] ifFalse: [1]) size: 1]].
	(aCType isFloat and: [value isInteger or: [value isFloat]]) ifTrue: [
		^self emitInteger: (LTNativeFunction floatBits: value size: aCType size) size: aCType size].
	^self unsupportedInitializer: aLiteral for: aTGlobal
!
emitArray: aLiteral type: aCType global: aTGlobal
	| element written bytes |
	element := self storageType: aCType element.
	(aLiteral isString and: [aLiteral isSymbol not and: [self isCharType: element]]) ifTrue: [
		bytes := aLiteral utf8Encoded.
		bytes size > aCType count ifTrue: [^self unsupportedInitializer: aLiteral for: aTGlobal].
		self emitBytes: bytes on: data.
		^self emitZeros: aCType count - bytes size].
	(aLiteral isArray and: [aLiteral size <= aCType count]) ifFalse: [
		^self unsupportedInitializer: aLiteral for: aTGlobal].
	written := aLiteral size * (LTNativeLinuxABI sizeOf: element).
	aLiteral do: [:each | self emitInitializer: each type: element global: aTGlobal].
	self emitZeros: (LTNativeLinuxABI sizeOf: aCType) - written
!
isCharType: aCType
	| type |
	type := aCType.
	[type isKindOf: CTypedefType] whileTrue: [type := type base].
	^#('char' 'signed char' 'unsigned char') includes: type name
!
emitZeros: anInteger
	anInteger > 0 ifTrue: [data nextPutAll: '    .zero '; print: anInteger; lf]
!
emitInteger: anInteger size: size
	data nextPutAll: (size = 8 ifTrue: ['    .quad '] ifFalse: [#('    .byte ' '    .word ' nil '    .long ') at: size]);
		print: anInteger; lf
!
unsupportedInitializer: aLiteral for: aTGlobal
	^self fail: aTGlobal module name , '>>' , aTGlobal name , ': unsupported initializer ' , aLiteral printString
! !
