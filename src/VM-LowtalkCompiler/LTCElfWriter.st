Object subclass: #LTCElfWriter
	instanceVariableNames: 'module encodedFunctions sections textSection cstrSection rodataSection dataSection bssSection symbols symbolIndex strStream'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCElfWriter comment: 'I write a relocatable ELF64 x86-64 object file (.o) from an LTCModule and its LTCEncodedFunctions: .text, .rodata.str1.1 (C strings), .rodata (constant literals, jump tables), .data, .bss, their .rela sections, .symtab and an empty .note.GNU-stack. Each section is an Array {name. type. flags. alignment. bytes (or size for .bss). relocations}; each symbol {name. bind. type. sectionIndex. value. size}.'!

!LTCElfWriter class methodsFor: 'writing'!
writeModule: anLTCModule functions: encodedFuncs toFile: filePath
	| bytes |
	bytes := self new buildObjectFor: anLTCModule functions: encodedFuncs.
	File writeBytes: bytes to: filePath.
	^bytes size
!
buildBytesForModule: anLTCModule functions: encodedFuncs
	^self new buildObjectFor: anLTCModule functions: encodedFuncs
! !

!LTCElfWriter methodsFor: 'building'!
buildObjectFor: anLTCModule functions: encodedFuncs
	| locals globals |
	module := anLTCModule.
	encodedFunctions := encodedFuncs.
	locals := OrderedCollection new.
	globals := OrderedCollection new.
	"Section indices: 1 .text, 2 .rodata.str1.1, 3 .rodata, 4 .data, 5 .bss, 6 .note.GNU-stack."
	textSection := self buildTextLocals: locals globals: globals.
	cstrSection := self buildCStringsLocals: locals.
	rodataSection := self buildRodataLocals: locals.
	self buildDataAndBssLocals: locals globals: globals.
	sections := OrderedCollection new.
	sections add: textSection; add: cstrSection; add: rodataSection; add: dataSection; add: bssSection.
	sections add: {'.note.GNU-stack'. 1. 0. 1. ByteArray new. #()}.
	self buildSymbolTableLocals: locals globals: globals.
	^self serialize
! !

!LTCElfWriter methodsFor: 'building sections'!
buildTextLocals: locals globals: globals
	| off relocs bytes offsets maxAlign |
	off := 0.
	maxAlign := 16.
	offsets := encodedFunctions collect: [:ef |
		| start |
		maxAlign := maxAlign max: ef alignment.
		start := self align: off to: ef alignment.
		off := start + ef codeBytes size.
		start].
	bytes := ByteArray new: off withAll: 16rCC.
	relocs := OrderedCollection new.
	encodedFunctions doWithIndex: [:ef :i |
		| base cb |
		base := offsets at: i.
		cb := ef codeBytes.
		cb size > 0 ifTrue: [bytes replaceFrom: base + 1 to: base + cb size with: cb startingAt: 1].
		(ef isStatic ifTrue: [locals] ifFalse: [globals]) add: {ef name. ef isStatic ifTrue: [0] ifFalse: [1]. 2. 1. base. cb size}.
		ef relocations do: [:rel |
			relocs add: {base + (rel at: 1). rel at: 2. self relocationType: (rel at: 3). rel size >= 4 ifTrue: [rel at: 4] ifFalse: [0]}]].
	^{'.text'. 1. 6. maxAlign. bytes. relocs}
!
buildCStringsLocals: locals
	| s |
	s := WriteStream on: (ByteArray new: 4096).
	module strings doWithIndex: [:str :i |
		locals add: {'L_.str.' , i printString. 0. 1. 2. s position. str size + 1}.
		1 to: str size do: [:j | s nextPut: ((str at: j) asciiValue bitAnd: 16rFF)].
		s nextPut: 0].
	^{'.rodata.str1.1'. 1. 2. 1. s contents. #()}
!
buildRodataLocals: locals
	"Constant literals, then jump tables (absolute addresses of their target blocks)."
	| off align placed bytes relocs |
	off := 0.
	align := 8.
	placed := OrderedCollection new.
	module literals do: [:lit |
		off := self align: off to: lit alignment.
		align := align max: lit alignment.
		placed add: {lit bytes. off}.
		locals add: {lit name. 0. 1. 3. off. lit bytes size}.
		off := off + lit bytes size].
	off := self align: off to: 8.
	relocs := OrderedCollection new.
	encodedFunctions do: [:ef |
		ef jumpTables do: [:jt |
			locals add: {jt at: 1. 0. 1. 3. off. (jt at: 2) size * 8}.
			(jt at: 2) do: [:blkOff |
				relocs add: {off. ef name. 1. blkOff}.
				off := off + 8]]].
	bytes := ByteArray new: off.
	placed do: [:pair |
		| b |
		b := pair at: 1.
		b size > 0 ifTrue: [bytes replaceFrom: (pair at: 2) + 1 to: (pair at: 2) + b size with: b startingAt: 1]].
	^{'.rodata'. 1. 2. align. bytes. relocs}
!
buildDataAndBssLocals: locals globals: globals
	"Initialized globals go to .data (pointer relocations: the 64-bit value stored at the offset is the addend), the others to .bss."
	| abi dataOff bssOff dataAlign bssAlign dataList bytes relocs |
	abi := module abi.
	dataOff := 0.
	bssOff := 0.
	dataAlign := 8.
	bssAlign := 8.
	dataList := OrderedCollection new.
	((module globals select: [:g | g byteSize <= 16]) , (module globals reject: [:g | g byteSize <= 16])) do: [:g |
		| align sym off |
		align := (g alignment max: 8) min: 64.
		off := (module globalLayout at: g) at: 2.
		g isZeroInit
			ifTrue: [
				bssAlign := bssAlign max: align.
				sym := {abi mangleSymbol: g name. nil. 1. 5. off. g byteSize}.
				bssOff := bssOff max: off + g byteSize]
			ifFalse: [
				dataAlign := dataAlign max: align.
				dataList add: {g. off}.
				sym := {abi mangleSymbol: g name. nil. 1. 4. off. g byteSize}.
				dataOff := dataOff max: off + g byteSize].
		sym at: 2 put: (g isStatic ifTrue: [0] ifFalse: [1]).
		(g isStatic ifTrue: [locals] ifFalse: [globals]) add: sym].
	bytes := ByteArray new: dataOff.
	relocs := OrderedCollection new.
	dataList do: [:pair |
		| g off init |
		g := pair at: 1.
		off := pair at: 2.
		init := g initData.
		init size > 0 ifTrue: [bytes replaceFrom: off + 1 to: off + init size with: init startingAt: 1].
		g relocations do: [:rel |
			| rOff symName addend |
			rOff := off + (rel at: 1).
			symName := (rel at: 3) == #string
				ifTrue: ['L_.str.' , (rel at: 2) printString]
				ifFalse: [abi mangleSymbol: (rel at: 2)].
			addend := self int64At: rOff in: bytes.
			bytes uint64At: rOff + 1 put: 0.
			relocs add: {rOff. symName. 1. addend}]].
	dataSection := {'.data'. 1. 3. dataAlign. bytes. relocs}.
	bssSection := {'.bss'. 8. 3. bssAlign. bssOff. #()}
!
relocationType: aKind
	aKind == #pc32 ifTrue: [^2].
	aKind == #plt32 ifTrue: [^4].
	aKind == #gotpcrelx ifTrue: [^42].
	aKind == #abs32 ifTrue: [^10].
	aKind == #abs32s ifTrue: [^11].
	aKind == #abs64 ifTrue: [^1].
	^self error: 'unknown x86-64 relocation kind: ' , aKind printString
! !

!LTCElfWriter methodsFor: 'symbols'!
buildSymbolTableLocals: locals globals: globals
	"Null symbol, section symbols, locals, defined globals, then the undefined symbols the relocations reference, in order of first use."
	| weak |
	symbols := OrderedCollection new.
	symbolIndex := Dictionary new.
	strStream := WriteStream on: (ByteArray new: 4096).
	strStream nextPut: 0.
	symbols add: {''. 0. 0. 0. 0. 0}.
	1 to: 5 do: [:i | symbols add: {''. 0. 3. i. 0. 0}].
	locals do: [:sym | self addSymbol: sym].
	globals do: [:sym | self addSymbol: sym].
	weak := Set new.
	module weakExternSymbols do: [:w | weak add: (module abi mangleSymbol: w)].
	sections do: [:sec |
		(sec at: 6) do: [:rel |
			(symbolIndex includesKey: (rel at: 2)) ifFalse: [
				self addSymbol: {rel at: 2. ((weak includes: (rel at: 2)) ifTrue: [2] ifFalse: [1]). 0. 0. 0. 0}]]]
!
addSymbol: aSymbol
	(symbolIndex includesKey: (aSymbol at: 1)) ifTrue: [^self].
	symbolIndex at: (aSymbol at: 1) put: symbols size.
	symbols add: aSymbol
!
firstGlobalIndex
	| i |
	i := symbols findFirst: [:sym | (sym at: 2) ~= 0].
	^i = 0 ifTrue: [symbols size] ifFalse: [i - 1]
!
addString: aString
	| pos |
	aString isEmpty ifTrue: [^0].
	pos := strStream position.
	1 to: aString size do: [:i | strStream nextPut: ((aString at: i) asciiValue bitAnd: 16rFF)].
	strStream nextPut: 0.
	^pos
! !

!LTCElfWriter methodsFor: 'serializing'!
serialize
	"Lay out: ELF header, section contents, .rela sections, .symtab, .strtab, .shstrtab, section headers."
	| shstr headers off symBytes strBytes shstrBytes out nameOff symtabIndex |
	shstr := WriteStream on: (ByteArray new: 256).
	shstr nextPut: 0.
	nameOff := [:aName |
		| pos |
		pos := shstr position.
		aName do: [:c | shstr nextPut: c asciiValue].
		shstr nextPut: 0.
		pos].
	"headers: {nameOffset. type. flags. offset. size. link. info. alignment. entsize. bytes}"
	headers := OrderedCollection new.
	off := 64.
	sections do: [:sec |
		| bytes size |
		bytes := sec at: 5.
		size := bytes isInteger ifTrue: [bytes] ifFalse: [bytes size].
		off := self align: off to: (sec at: 4).
		headers add: {nameOff value: (sec at: 1). sec at: 2. sec at: 3. off. size. 0. 0. sec at: 4. 0. bytes isInteger ifTrue: [nil] ifFalse: [bytes]}.
		bytes isInteger ifFalse: [off := off + size]].
	symtabIndex := sections size + 1 + (sections count: [:sec | (sec at: 6) notEmpty]).
	sections doWithIndex: [:sec :i |
		(sec at: 6) notEmpty ifTrue: [
			| bytes |
			bytes := self relocationBytes: (sec at: 6).
			off := self align: off to: 8.
			headers add: {nameOff value: '.rela' , (sec at: 1). 4. 16r40. off. bytes size. symtabIndex. i. 8. 24. bytes}.
			off := off + bytes size]].
	symBytes := self symbolBytes.
	strBytes := strStream contents.
	off := self align: off to: 8.
	headers add: {nameOff value: '.symtab'. 2. 0. off. symBytes size. symtabIndex + 1. self firstGlobalIndex. 8. 24. symBytes}.
	off := off + symBytes size.
	headers add: {nameOff value: '.strtab'. 3. 0. off. strBytes size. 0. 0. 1. 0. strBytes}.
	off := off + strBytes size.
	headers add: {nameOff value: '.shstrtab'. 3. 0. off. 0. 0. 0. 1. 0. nil}.
	shstrBytes := shstr contents.
	(headers last) at: 5 put: shstrBytes size; at: 10 put: shstrBytes.
	off := self align: off + shstrBytes size to: 8.
	out := ByteArray new: off + ((headers size + 1) * 64).
	"ELF header"
	out replaceFrom: 1 to: 4 with: #[16r7F 16r45 16r4C 16r46] startingAt: 1.
	out at: 5 put: 2; at: 6 put: 1; at: 7 put: 1.
	out uint16At: 17 put: 1.     "ET_REL"
	out uint16At: 19 put: 62.    "EM_X86_64"
	out uint32At: 21 put: 1.
	out uint64At: 41 put: off.   "e_shoff"
	out uint16At: 53 put: 64.    "e_ehsize"
	out uint16At: 59 put: 64.    "e_shentsize"
	out uint16At: 61 put: headers size + 1.
	out uint16At: 63 put: headers size.  "e_shstrndx: .shstrtab is last"
	headers doWithIndex: [:h :i |
		| p bytes |
		bytes := h at: 10.
		(bytes notNil and: [bytes size > 0]) ifTrue: [
			out replaceFrom: (h at: 4) + 1 to: (h at: 4) + bytes size with: bytes startingAt: 1].
		p := off + (i * 64).
		out uint32At: p + 1 put: (h at: 1).
		out uint32At: p + 5 put: (h at: 2).
		out uint64At: p + 9 put: (h at: 3).
		out uint64At: p + 25 put: (h at: 4).
		out uint64At: p + 33 put: (h at: 5).
		out uint32At: p + 41 put: (h at: 6).
		out uint32At: p + 45 put: (h at: 7).
		out uint64At: p + 49 put: (h at: 8).
		out uint64At: p + 57 put: (h at: 9)].
	^out
!
relocationBytes: relocs
	| bytes |
	bytes := ByteArray new: relocs size * 24.
	relocs doWithIndex: [:rel :i |
		| p |
		p := (i - 1) * 24.
		bytes uint64At: p + 1 put: (rel at: 1).
		bytes uint32At: p + 9 put: (rel at: 3).
		bytes uint32At: p + 13 put: (symbolIndex at: (rel at: 2)).
		bytes uint64At: p + 17 put: (rel at: 4)].
	^bytes
!
symbolBytes
	| bytes |
	bytes := ByteArray new: symbols size * 24.
	symbols doWithIndex: [:sym :i |
		| p |
		p := (i - 1) * 24.
		bytes uint32At: p + 1 put: (self addString: (sym at: 1)).
		bytes at: p + 5 put: ((sym at: 2) bitShift: 4) + (sym at: 3).
		bytes uint16At: p + 7 put: (sym at: 4).
		bytes uint64At: p + 9 put: (sym at: 5).
		bytes uint64At: p + 17 put: (sym at: 6)].
	^bytes
! !

!LTCElfWriter methodsFor: 'private'!
align: anInteger to: alignment
	^(anInteger + alignment - 1) // alignment * alignment
!
int64At: byteOffset in: aByteArray
	| v |
	v := (aByteArray uint32At: byteOffset + 1) + ((aByteArray uint32At: byteOffset + 5) bitShift: 32).
	v >= (1 bitShift: 63) ifTrue: [v := v - (1 bitShift: 64)].
	^v
! !
