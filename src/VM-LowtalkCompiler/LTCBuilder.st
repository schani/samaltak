Object subclass: #LTCBuilder
	instanceVariableNames: 'translator module abi function currentTModule staticGlobalsByModule currentBlock labels breakStack localCTypes localIRTypes allocaMap pinnedMap externVarMap opsTableAddr includeTestExports'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCBuilder comment: 'I lower VMTranslator output (TModules, TGlobals, TCFunctions, primitives, TApprovedFFI) into an LTCModule of SSA LTCFunctions.'!

!LTCBuilder class methodsFor: 'instance creation'!
translator: aVMTranslator abi: anABI
	^self new setTranslator: aVMTranslator abi: anABI
! !

!LTCBuilder methodsFor: 'initialization'!
setTranslator: aVMTranslator abi: anABI
	translator := aVMTranslator.
	abi := anABI.
	module := LTCModule abi: anABI.
	staticGlobalsByModule := IdentityDictionary new.
	includeTestExports := false
!
includeTestExports: aBoolean
	includeTestExports := aBoolean
! !

!LTCBuilder methodsFor: 'building module'!
buildModuleFromFunctions: cFunctions
	"Lower all globals, primitives, approved FFI, and functions into module."
	self buildGlobals.
	self buildPrimitiveTable.
	self predeclareFunctions: cFunctions.
	cFunctions do: [:cf | self buildFunction: cf].
	^module
!
buildGlobals
	translator translatedModules do: [:tmod |
		(tmod globals values asSortedCollection: [:a :b | a name <= b name]) do: [:g |
			(g isModuleReference or: [g isRegister]) ifFalse: [
				self buildGlobal: g inModule: tmod]]]
!
buildGlobal: aTGlobal inModule: aTModule
	| sz align isStatic symName glob |
	sz := abi sizeOfType: aTGlobal type.
	align := abi alignmentOfType: aTGlobal type.
	isStatic := aTGlobal isUsedOutside not.
	symName := isStatic
		ifTrue: [aTModule name , '__' , aTGlobal cName]
		ifFalse: [aTGlobal cName].
	glob := LTCGlobal name: symName size: sz alignment: align static: isStatic.
	glob cType: aTGlobal type.
	aTGlobal initialValue notNil ifTrue: [
		| bytes |
		bytes := ByteArray new: sz.
		self writeLiteral: aTGlobal initialValue type: aTGlobal type into: bytes at: 0 global: glob.
		glob initData: bytes].
	module addGlobal: glob.
	isStatic ifTrue: [
		(staticGlobalsByModule at: aTModule ifAbsentPut: [Dictionary new])
			at: aTGlobal cName put: glob]
!
resolveGlobal: aName
	currentTModule notNil ifTrue: [
		(staticGlobalsByModule at: currentTModule ifAbsent: [nil]) ifNotNil: [:map |
			(map at: aName ifAbsent: [nil]) ifNotNil: [:glob | ^glob]]].
	^module globalNamed: aName
!
writeLiteral: aLiteral type: aCType into: aByteArray at: byteOffset global: anLTCGlobal
	| t strIdx |
	t := aCType.
	t isConst ifTrue: [t := t base].
	t isArray ifTrue: [
		| elem elemSz |
		elem := t element.
		elemSz := abi sizeOfType: elem.
		aLiteral doWithIndex: [:v :i |
			self writeLiteral: v type: elem into: aByteArray at: byteOffset + ((i - 1) * elemSz) global: anLTCGlobal].
		^self].
	aLiteral isString ifTrue: [
		aLiteral isSymbol ifTrue: [
			"Symbol constant (e.g. classVar constant)"
			| val |
			val := self resolveConstantSymbol: aLiteral.
			^self writeScalar: val type: t into: aByteArray at: byteOffset].
		"String literal -> char * relocation"
		strIdx := module internString: aLiteral.
		anLTCGlobal addRelocationAt: byteOffset target: strIdx kind: #string.
		^self].
	self writeScalar: aLiteral type: t into: aByteArray at: byteOffset
!
writeScalar: aValue type: aCType into: aByteArray at: byteOffset
	| t v |
	t := aCType.
	t isConst ifTrue: [t := t base].
	t isFloat ifTrue: [
		t size = 4
			ifTrue: [aByteArray float32At: byteOffset + 1 put: aValue asFloat]
			ifFalse: [aByteArray float64At: byteOffset + 1 put: aValue asFloat].
		^self].
	t isBool ifTrue: [
		aByteArray at: byteOffset + 1 put: (aValue == true ifTrue: [1] ifFalse: [0]).
		^self].
	v := aValue == true ifTrue: [1] ifFalse: [aValue == false ifTrue: [0] ifFalse: [aValue ifNil: [0]]].
	t size = 1 ifTrue: [aByteArray at: byteOffset + 1 put: (v bitAnd: 16rFF). ^self].
	t size = 2 ifTrue: [
		aByteArray at: byteOffset + 1 put: (v bitAnd: 16rFF).
		aByteArray at: byteOffset + 2 put: ((v bitShift: -8) bitAnd: 16rFF).
		^self].
	t size = 4 ifTrue: [
		aByteArray uint32At: byteOffset + 1 put: (v bitAnd: 16rFFFFFFFF).
		^self].
	aByteArray uint64At: byteOffset + 1 put: (v bitAnd: 16rFFFFFFFFFFFFFFFF)
!
resolveConstantSymbol: aSymbol
	translator constants do: [:assoc | assoc key = aSymbol asString ifTrue: [^assoc value]].
	self error: 'unknown constant symbol in global initializer: ' , aSymbol asString
!
buildPrimitiveTable
	| prims entryType entrySz numOff flagsOff nameOff fnOff bytes tableGlob countGlob countBytes |
	prims := translator primitives.
	prims isEmpty ifTrue: [^self].
	entryType := translator registry at: 'PrimitiveEntry'.
	entrySz := abi sizeOfType: entryType.
	numOff := abi fieldOffsetOf: 'number' in: entryType.
	flagsOff := abi fieldOffsetOf: 'flags' in: entryType.
	nameOff := abi fieldOffsetOf: 'name' in: entryType.
	fnOff := abi fieldOffsetOf: 'function' in: entryType.
	bytes := ByteArray new: (prims size * entrySz).
	tableGlob := LTCGlobal name: 'vm_primitive_table' size: bytes size alignment: 8 static: false.
	tableGlob cType: (CArrayType of: entryType count: prims size).
	prims doWithIndex: [:f :i |
		| p base flags strIdx |
		p := f primitive.
		base := (i - 1) * entrySz.
		flags := ((p at: 3) ifTrue: [1] ifFalse: [0]) + ((p at: 4) ifTrue: [2] ifFalse: [0]).
		bytes uint32At: base + numOff + 1 put: ((p at: 1) bitAnd: 16rFFFFFFFF).
		bytes uint32At: base + flagsOff + 1 put: (flags bitAnd: 16rFFFFFFFF).
		strIdx := module internString: (p at: 2).
		tableGlob addRelocationAt: base + nameOff target: strIdx kind: #string.
		tableGlob addRelocationAt: base + fnOff target: f cName kind: #func].
	tableGlob initData: bytes.
	module addGlobal: tableGlob.
	countBytes := ByteArray new: 4.
	countBytes uint32At: 1 put: prims size.
	countGlob := LTCGlobal name: 'vm_primitive_count' size: 4 alignment: 4 static: false.
	countGlob cType: (translator registry at: 'int').
	countGlob initData: countBytes.
	module addGlobal: countGlob
!
predeclareFunctions: cFunctions
	cFunctions do: [:cf |
		| tf ft retType pTypes fn |
		tf := cf function.
		ft := tf functionType.
		retType := LTCType fromCType: ft returnType.
		pTypes := ft parameterTypes collect: [:pt | LTCType fromCType: pt].
		fn := LTCFunction module: module name: tf cName returnType: retType paramTypes: pTypes.
		fn paramNames: (tf arguments collect: [:a | LowtalkNames snake: a]) asArray.
		fn isStatic: tf isStatic.
		fn isExport: (tf hasPragma: #export) | (tf cName = 'main') | (tf primitive notNil).
		fn isNoReturn: (tf hasPragma: #noreturn).
		module addFunction: fn]
! !

!LTCBuilder methodsFor: 'building function'!
buildFunction: aTCFunction
	| tf fn |
	tf := aTCFunction function.
	currentTModule := tf module.
	fn := module functionNamed: tf cName.
	(tf hasPragma: #approvedFFIDispatch) ifTrue: [
		^self buildApprovedFFIDispatch: fn tFunction: tf].
	function := fn.
	labels := Dictionary new.
	breakStack := OrderedCollection new.
	localCTypes := Dictionary new.
	localIRTypes := Dictionary new.
	allocaMap := Dictionary new.
	pinnedMap := Dictionary new.
	opsTableAddr := nil.
	self prepareFunction: aTCFunction.
	self lowerBlock: aTCFunction body.
	self finishFunction: aTCFunction
!
prepareFunction: aTCFunction
	| tf ft entry addrTaken jtDecl pinnedNames nextPinReg |
	tf := aTCFunction function.
	ft := tf functionType.
	"Detect any static label-address jump table (computed goto dispatch)."
	jtDecl := aTCFunction locals detect: [:d |
		d isStatic and: [d initializer notNil and: [d initializer includesSubstring: '&&']]] ifNone: [nil].
	jtDecl notNil ifTrue: [function hasComputedGoto: true].
	"Collect all label names upfront so forward gotos resolve immediately."
	entry := function newBlock: 'entry'.
	currentBlock := entry.
	self collectLabelsIn: aTCFunction body.
	"Scan for address-taken variables."
	addrTaken := Set new.
	self collectAddressTakenIn: aTCFunction body into: addrTaken.
	"Set up parameters."
	tf arguments doWithIndex: [:arg :i |
		| pName ct irT pInst |
		pName := LowtalkNames snake: arg.
		ct := ft parameterTypes at: i.
		irT := LTCType fromCType: ct.
		localCTypes at: pName put: ct.
		localIRTypes at: pName put: irT.
		pInst := self emit: #param type: irT operands: #() aux: i.
		function params add: pInst.
		(addrTaken includes: pName)
			ifTrue: [
				| al addr |
				al := function newAlloca: pName size: (abi sizeOfType: ct) alignment: (abi alignmentOfType: ct).
				al cType: ct.
				allocaMap at: pName put: al.
				addr := self emit: #allocaAddr type: #ptr operands: #() aux: al.
				self emit: #store type: #void operands: {addr. pInst} aux: 0]
			ifFalse: [self writeVar: pName value: pInst in: entry]].
	"In computed-goto dispatch functions, automatically pin the hottest dispatch-carried state locals (and on ARM64 the jump table base) to callee-saved GPRs (abi pinRegisters)."
	nextPinReg := 1.
	jtDecl notNil ifTrue: [
		pinnedNames := self selectPinnedLocalsForComputedGoto: aTCFunction addrTaken: addrTaken jumpTableDecl: jtDecl.
		pinnedNames do: [:nm |
			pinnedMap at: nm put: (abi pinRegisters at: nextPinReg).
			function pinnedVars at: nm put: (abi pinRegisters at: nextPinReg).
			function pinnedRegs add: (abi pinRegisters at: nextPinReg).
			nextPinReg := nextPinReg + 1]].
	"Set up locals."
	aTCFunction locals do: [:decl |
		| nm ct |
		nm := decl name.
		ct := decl type.
		decl == jtDecl ifTrue: [
			| targetBlocks jt |
			targetBlocks := self parseOpsTableInitializer: decl initializer.
			jt := function newJumpTable: targetBlocks.
			opsTableAddr := self emit: #jumpTableAddr type: #ptr operands: #() aux: jt.
			abi pinsJumpTableBase ifTrue: [
				jt pinnedReg: (abi pinRegisters at: nextPinReg).
				function pinnedRegs add: (abi pinRegisters at: nextPinReg).
				self emit: #writePinned type: #void operands: {opsTableAddr} aux: (abi pinRegisters at: nextPinReg).
				nextPinReg := nextPinReg + 1]]
		ifFalse: [
			localCTypes at: nm put: ct.
			localIRTypes at: nm put: (LTCType fromCType: ct).
			(pinnedMap includesKey: nm) ifFalse: [
				| needsAlloca |
				needsAlloca := (addrTaken includes: nm) or: [ct isStruct or: [ct isArray]].
				needsAlloca ifTrue: [
					| al |
					al := function newAlloca: nm size: (abi sizeOfType: ct) alignment: (abi alignmentOfType: ct).
					al cType: ct.
					allocaMap at: nm put: al]]]]
!
parseOpsTableInitializer: aString
	"Parse '{ &&label1, &&label2, ... }' into an Array of 256 LTCBlocks."
	| targets i len |
	targets := OrderedCollection new: 256.
	i := 1.
	len := aString size.
	[i <= len] whileTrue: [
		(i < len and: [(aString at: i) = $& and: [(aString at: i + 1) = $&]])
			ifTrue: [
				| start nm |
				i := i + 2.
				start := i.
				[i <= len and: [(aString at: i) isLetter or: [(aString at: i) isDigit or: [(aString at: i) = $_]]]] whileTrue: [i := i + 1].
				nm := aString copyFrom: start to: i - 1.
				targets add: (labels at: nm)]
			ifFalse: [i := i + 1]].
	^targets asArray
!
finishFunction: aTCFunction
	"Ensure every block is terminated and seal SSA."
	currentBlock isTerminated ifFalse: [
		function returnType == #void
			ifTrue: [self emit: #ret type: #void operands: #() aux: nil]
			ifFalse: [self emit: #unreachable type: #void operands: #() aux: nil]].
	function blocks do: [:b |
		b isTerminated ifFalse: [
			currentBlock := b.
			function returnType == #void
				ifTrue: [self emit: #ret type: #void operands: #() aux: nil]
				ifFalse: [self emit: #unreachable type: #void operands: #() aux: nil]]].
	function rebuildCFGEdges.
	self sealAllBlocks
!
collectLabelsIn: aNode
	aNode isNil ifTrue: [^self].
	(aNode isKindOf: CLabel) ifTrue: [
		labels at: aNode name ifAbsentPut: [function newBlock: aNode name].
		^self].
	(aNode isKindOf: CBlock) ifTrue: [aNode statements do: [:s | self collectLabelsIn: s]. ^self].
	(aNode isKindOf: CIf) ifTrue: [
		self collectLabelsIn: aNode condition.
		self collectLabelsIn: aNode thenBlock.
		self collectLabelsIn: aNode elseBlock.
		^self].
	(aNode isKindOf: CWhile) ifTrue: [
		self collectLabelsIn: aNode condition.
		self collectLabelsIn: aNode body.
		^self].
	(aNode isKindOf: CFor) ifTrue: [
		self collectLabelsIn: aNode init.
		self collectLabelsIn: aNode condition.
		self collectLabelsIn: aNode step.
		self collectLabelsIn: aNode body.
		^self].
	(aNode isKindOf: CSwitch) ifTrue: [
		self collectLabelsIn: aNode expression.
		aNode cases do: [:c | self collectLabelsIn: c value].
		self collectLabelsIn: aNode defaultBlock.
		^self].
	(aNode isKindOf: CExprStatement) ifTrue: [^self collectLabelsIn: aNode expression].
	(aNode isKindOf: CReturn) ifTrue: [^self collectLabelsIn: aNode expression].
	(aNode isKindOf: CStatementExpr) ifTrue: [
		self collectLabelsIn: aNode block.
		self collectLabelsIn: aNode result.
		^self].
	(aNode isKindOf: CBinary) ifTrue: [
		self collectLabelsIn: aNode left.
		self collectLabelsIn: aNode right.
		^self].
	(aNode isKindOf: CUnary) ifTrue: [^self collectLabelsIn: aNode operand].
	(aNode isKindOf: CCast) ifTrue: [^self collectLabelsIn: aNode operand].
	(aNode isKindOf: CCall) ifTrue: [
		aNode function isString ifFalse: [self collectLabelsIn: aNode function].
		aNode arguments do: [:a | self collectLabelsIn: a].
		^self].
	(aNode isKindOf: CIndex) ifTrue: [
		self collectLabelsIn: aNode base.
		self collectLabelsIn: aNode index.
		^self].
	(aNode isKindOf: CMember) ifTrue: [^self collectLabelsIn: aNode base].
	(aNode isKindOf: CConditional) ifTrue: [
		self collectLabelsIn: aNode condition.
		self collectLabelsIn: aNode ifTrue.
		self collectLabelsIn: aNode ifFalse.
		^self]
!
collectAddressTakenIn: aNode into: aSet
	aNode isNil ifTrue: [^self].
	(aNode isKindOf: CUnary) ifTrue: [
		(aNode operator = '&' and: [aNode operand isVariable]) ifTrue: [aSet add: aNode operand name].
		^self collectAddressTakenIn: aNode operand into: aSet].
	(aNode isKindOf: CBlock) ifTrue: [aNode statements do: [:s | self collectAddressTakenIn: s into: aSet]. ^self].
	(aNode isKindOf: CIf) ifTrue: [
		self collectAddressTakenIn: aNode condition into: aSet.
		self collectAddressTakenIn: aNode thenBlock into: aSet.
		self collectAddressTakenIn: aNode elseBlock into: aSet.
		^self].
	(aNode isKindOf: CWhile) ifTrue: [
		self collectAddressTakenIn: aNode condition into: aSet.
		self collectAddressTakenIn: aNode body into: aSet.
		^self].
	(aNode isKindOf: CFor) ifTrue: [
		self collectAddressTakenIn: aNode init into: aSet.
		self collectAddressTakenIn: aNode condition into: aSet.
		self collectAddressTakenIn: aNode step into: aSet.
		self collectAddressTakenIn: aNode body into: aSet.
		^self].
	(aNode isKindOf: CSwitch) ifTrue: [
		self collectAddressTakenIn: aNode expression into: aSet.
		aNode cases do: [:c | self collectAddressTakenIn: c value into: aSet].
		self collectAddressTakenIn: aNode defaultBlock into: aSet.
		^self].
	(aNode isKindOf: CExprStatement) ifTrue: [^self collectAddressTakenIn: aNode expression into: aSet].
	(aNode isKindOf: CReturn) ifTrue: [^self collectAddressTakenIn: aNode expression into: aSet].
	(aNode isKindOf: CStatementExpr) ifTrue: [
		self collectAddressTakenIn: aNode block into: aSet.
		self collectAddressTakenIn: aNode result into: aSet.
		^self].
	(aNode isKindOf: CBinary) ifTrue: [
		self collectAddressTakenIn: aNode left into: aSet.
		self collectAddressTakenIn: aNode right into: aSet.
		^self].
	(aNode isKindOf: CCast) ifTrue: [^self collectAddressTakenIn: aNode operand into: aSet].
	(aNode isKindOf: CCall) ifTrue: [
		"Note: __builtin_*_overflow takes &r, but we lower it directly without taking r's address."
		(aNode function isString and: [#('__builtin_add_overflow' '__builtin_sub_overflow' '__builtin_mul_overflow') includes: aNode function]) ifTrue: [
			self collectAddressTakenIn: (aNode arguments at: 1) into: aSet.
			self collectAddressTakenIn: (aNode arguments at: 2) into: aSet.
			^self].
		aNode function isString ifFalse: [self collectAddressTakenIn: aNode function into: aSet].
		aNode arguments do: [:a | self collectAddressTakenIn: a into: aSet].
		^self].
	(aNode isKindOf: CIndex) ifTrue: [
		self collectAddressTakenIn: aNode base into: aSet.
		self collectAddressTakenIn: aNode index into: aSet.
		^self].
	(aNode isKindOf: CMember) ifTrue: [^self collectAddressTakenIn: aNode base into: aSet].
	(aNode isKindOf: CConditional) ifTrue: [
		self collectAddressTakenIn: aNode condition into: aSet.
		self collectAddressTakenIn: aNode ifTrue into: aSet.
		self collectAddressTakenIn: aNode ifFalse into: aSet.
		^self]
!
selectPinnedLocalsForComputedGoto: aTCFunction addrTaken: addrTaken jumpTableDecl: jtDecl
	"Select the non-address-taken 64-bit scalar locals that are most frequently live-in across computed-goto labels (as many as abi pinRegisters leaves)."
	| cands liveIn refs written ranked max |
	cands := Set new.
	aTCFunction locals do: [:decl |
		(decl ~~ jtDecl and: [(addrTaken includes: decl name) not]) ifTrue: [
			| ct irT |
			ct := decl type.
			(ct isStruct not and: [ct isArray not]) ifTrue: [
				irT := LTCType fromCType: ct.
				((LTCType is64Bit: irT) and: [(LTCType isFloat: irT) not]) ifTrue: [
					cands add: decl name]]]].
	cands isEmpty ifTrue: [^#()].
	liveIn := Dictionary new.
	refs := Dictionary new.
	written := Set new.
	self analyzeDispatchStateIn: aTCFunction body candidates: cands written: written liveIn: liveIn refs: refs.
	ranked := (cands select: [:nm | (liveIn at: nm ifAbsent: [0]) > 0]) asOrderedCollection.
	ranked sort: [:a :b |
		| sa sb |
		sa := ((liveIn at: a ifAbsent: [0]) * 4) + (refs at: a ifAbsent: [0]).
		sb := ((liveIn at: b ifAbsent: [0]) * 4) + (refs at: b ifAbsent: [0]).
		sa = sb ifTrue: [a < b] ifFalse: [sa > sb]].
	max := abi pinRegisters size - (abi pinsJumpTableBase ifTrue: [1] ifFalse: [0]).
	^ranked size > max ifTrue: [(ranked copyFrom: 1 to: max) asArray] ifFalse: [ranked asArray]
!
analyzeDispatchStateIn: aNode candidates: cands written: written liveIn: liveIn refs: refs
	aNode isNil ifTrue: [^self].
	(aNode isKindOf: CLabel) ifTrue: [
		written removeAll.
		^self].
	(aNode isKindOf: CVarRef) ifTrue: [
		| nm |
		nm := aNode name.
		(cands includes: nm) ifTrue: [
			refs at: nm put: (refs at: nm ifAbsent: [0]) + 1.
			(written includes: nm) ifFalse: [
				liveIn at: nm put: (liveIn at: nm ifAbsent: [0]) + 1]].
		^self].
	(aNode isKindOf: CBlock) ifTrue: [
		aNode statements do: [:s |
			self analyzeDispatchStateIn: s candidates: cands written: written liveIn: liveIn refs: refs].
		^self].
	(aNode isKindOf: CExprStatement) ifTrue: [
		^self analyzeDispatchStateIn: aNode expression candidates: cands written: written liveIn: liveIn refs: refs].
	(aNode isKindOf: CReturn) ifTrue: [
		^self analyzeDispatchStateIn: aNode expression candidates: cands written: written liveIn: liveIn refs: refs].
	(aNode isKindOf: CIf) ifTrue: [
		| wThen wElse |
		self analyzeDispatchStateIn: aNode condition candidates: cands written: written liveIn: liveIn refs: refs.
		wThen := written copy.
		self analyzeDispatchStateIn: aNode thenBlock candidates: cands written: wThen liveIn: liveIn refs: refs.
		aNode elseBlock notNil ifTrue: [
			wElse := written copy.
			self analyzeDispatchStateIn: aNode elseBlock candidates: cands written: wElse liveIn: liveIn refs: refs.
			wThen do: [:nm | (wElse includes: nm) ifTrue: [written add: nm]]].
		^self].
	(aNode isKindOf: CWhile) ifTrue: [
		self analyzeDispatchStateIn: aNode condition candidates: cands written: written liveIn: liveIn refs: refs.
		self analyzeDispatchStateIn: aNode body candidates: cands written: written copy liveIn: liveIn refs: refs.
		^self].
	(aNode isKindOf: CFor) ifTrue: [
		self analyzeDispatchStateIn: aNode init candidates: cands written: written liveIn: liveIn refs: refs.
		self analyzeDispatchStateIn: aNode condition candidates: cands written: written liveIn: liveIn refs: refs.
		self analyzeDispatchStateIn: aNode body candidates: cands written: written copy liveIn: liveIn refs: refs.
		self analyzeDispatchStateIn: aNode step candidates: cands written: written copy liveIn: liveIn refs: refs.
		^self].
	(aNode isKindOf: CSwitch) ifTrue: [
		self analyzeDispatchStateIn: aNode expression candidates: cands written: written liveIn: liveIn refs: refs.
		aNode cases do: [:c |
			self analyzeDispatchStateIn: c value candidates: cands written: written copy liveIn: liveIn refs: refs].
		self analyzeDispatchStateIn: aNode defaultBlock candidates: cands written: written copy liveIn: liveIn refs: refs.
		^self].
	(aNode isKindOf: CStatementExpr) ifTrue: [
		self analyzeDispatchStateIn: aNode block candidates: cands written: written liveIn: liveIn refs: refs.
		self analyzeDispatchStateIn: aNode result candidates: cands written: written liveIn: liveIn refs: refs.
		^self].
	(aNode isKindOf: CBinary) ifTrue: [
		(aNode operator = '=' and: [aNode left isKindOf: CVarRef]) ifTrue: [
			| nm |
			self analyzeDispatchStateIn: aNode right candidates: cands written: written liveIn: liveIn refs: refs.
			nm := aNode left name.
			(cands includes: nm) ifTrue: [
				refs at: nm put: (refs at: nm ifAbsent: [0]) + 1.
				written add: nm].
			^self].
		((aNode operator = '+=' or: [aNode operator = '-=']) and: [aNode left isKindOf: CVarRef]) ifTrue: [
			| nm |
			self analyzeDispatchStateIn: aNode right candidates: cands written: written liveIn: liveIn refs: refs.
			nm := aNode left name.
			(cands includes: nm) ifTrue: [
				refs at: nm put: (refs at: nm ifAbsent: [0]) + 1.
				(written includes: nm) ifFalse: [liveIn at: nm put: (liveIn at: nm ifAbsent: [0]) + 1].
				written add: nm].
			^self].
		self analyzeDispatchStateIn: aNode left candidates: cands written: written liveIn: liveIn refs: refs.
		self analyzeDispatchStateIn: aNode right candidates: cands written: written liveIn: liveIn refs: refs.
		^self].
	(aNode isKindOf: CUnary) ifTrue: [
		^self analyzeDispatchStateIn: aNode operand candidates: cands written: written liveIn: liveIn refs: refs].
	(aNode isKindOf: CCast) ifTrue: [
		^self analyzeDispatchStateIn: aNode operand candidates: cands written: written liveIn: liveIn refs: refs].
	(aNode isKindOf: CCall) ifTrue: [
		aNode function isString ifFalse: [
			self analyzeDispatchStateIn: aNode function candidates: cands written: written liveIn: liveIn refs: refs].
		(aNode function isString and: [#('__builtin_add_overflow' '__builtin_sub_overflow' '__builtin_mul_overflow') includes: aNode function])
			ifTrue: [
				| outArg |
				self analyzeDispatchStateIn: (aNode arguments at: 1) candidates: cands written: written liveIn: liveIn refs: refs.
				self analyzeDispatchStateIn: (aNode arguments at: 2) candidates: cands written: written liveIn: liveIn refs: refs.
				outArg := aNode arguments at: 3.
				((outArg isKindOf: CUnary) and: [outArg operand isKindOf: CVarRef]) ifTrue: [
					| nm |
					nm := outArg operand name.
					(cands includes: nm) ifTrue: [
						refs at: nm put: (refs at: nm ifAbsent: [0]) + 1.
						written add: nm]]]
			ifFalse: [
				aNode arguments do: [:a |
					self analyzeDispatchStateIn: a candidates: cands written: written liveIn: liveIn refs: refs]].
		^self].
	(aNode isKindOf: CIndex) ifTrue: [
		self analyzeDispatchStateIn: aNode base candidates: cands written: written liveIn: liveIn refs: refs.
		self analyzeDispatchStateIn: aNode index candidates: cands written: written liveIn: liveIn refs: refs.
		^self].
	(aNode isKindOf: CMember) ifTrue: [
		^self analyzeDispatchStateIn: aNode base candidates: cands written: written liveIn: liveIn refs: refs].
	(aNode isKindOf: CConditional) ifTrue: [
		self analyzeDispatchStateIn: aNode condition candidates: cands written: written liveIn: liveIn refs: refs.
		self analyzeDispatchStateIn: aNode ifTrue candidates: cands written: written copy liveIn: liveIn refs: refs.
		self analyzeDispatchStateIn: aNode ifFalse candidates: cands written: written copy liveIn: liveIn refs: refs.
		^self]
! !

!LTCBuilder methodsFor: 'SSA construction'!
writeVar: aName value: anInst in: aBlock
	aBlock varDefs at: aName put: anInst resolve
!
readVar: aName type: irType in: aBlock
	(aBlock varDefs includesKey: aName) ifTrue: [^(aBlock varDefs at: aName) resolve].
	^self readVarRecursive: aName type: irType in: aBlock
!
readVarRecursive: aName type: irType in: aBlock
	| val |
	aBlock sealed
		ifFalse: [
			| phi |
			phi := function newInst: #phi type: irType operands: #() aux: #().
			aBlock addPhi: phi.
			aBlock incompletePhis at: aName put: phi.
			val := phi]
		ifTrue: [
			aBlock predecessors isEmpty
				ifTrue: [val := self zeroConstOfType: irType inBlock: aBlock]
				ifFalse: [
					aBlock predecessors size = 1
						ifTrue: [val := self readVar: aName type: irType in: aBlock predecessors first]
						ifFalse: [
							| phi |
							phi := function newInst: #phi type: irType operands: #() aux: #().
							aBlock addPhi: phi.
							self writeVar: aName value: phi in: aBlock.
							val := self addPhiOperands: aName type: irType phi: phi in: aBlock]]].
	self writeVar: aName value: val in: aBlock.
	^val
!
addPhiOperands: aName type: irType phi: aPhi in: aBlock
	| preds vals |
	preds := aBlock predecessors asArray.
	"In computed-goto functions, dispatch targets have all computedGoto blocks as predecessors; skip those edges for non-pinned local phis."
	function hasComputedGoto ifTrue: [
		preds := preds reject: [:p | p terminator notNil and: [p terminator op == #computedGoto]]].
	preds isEmpty ifTrue: [
		| z |
		z := self zeroConstOfType: irType inBlock: aBlock.
		aBlock phis remove: aPhi ifAbsent: [].
		aPhi replaceWith: z.
		^z].
	vals := preds collect: [:p | self readVar: aName type: irType in: p].
	aPhi operands: vals.
	aPhi aux: preds.
	^self tryRemoveTrivialPhi: aPhi in: aBlock
!
tryRemoveTrivialPhi: aPhi in: aBlock
	| same |
	same := nil.
	aPhi operands do: [:op |
		| v |
		v := op resolve.
		(v == same or: [v == aPhi]) ifFalse: [
			same notNil ifTrue: [^aPhi].
			same := v]].
	same isNil ifTrue: [same := self zeroConstOfType: aPhi type inBlock: aBlock].
	aBlock phis remove: aPhi ifAbsent: [].
	aPhi replaceWith: same.
	^same
!
sealAllBlocks
	"Once the full CFG is built, seal all blocks and fill all incomplete phis."
	function blocks do: [:b | b sealed: true].
	function blocks do: [:b |
		b incompletePhis keys asSortedCollection do: [:varName |
			self addPhiOperands: varName type: (b incompletePhis at: varName) type phi: (b incompletePhis at: varName) in: b].
		b incompletePhis removeAll].
	"Resolve all forwarded operands and clean up any newly trivial phis."
	self simplifyPhis
!
simplifyPhis
	| changed |
	changed := true.
	[changed] whileTrue: [
		changed := false.
		function blocks do: [:b |
			b phis copy do: [:phi |
				| same |
				phi resolveOperands.
				same := nil.
				phi operands do: [:op |
					(op == same or: [op == phi]) ifFalse: [
						same notNil ifTrue: [same := #notTrivial] ifFalse: [same := op]]].
				same ~~ #notTrivial ifTrue: [
					same isNil ifTrue: [same := self zeroConstOfType: phi type inBlock: b].
					b phis remove: phi ifAbsent: [].
					phi replaceWith: same.
					changed := true]]]].
	function blocks do: [:b |
		b phis do: [:p | p resolveOperands].
		b instructions do: [:inst | inst resolveOperands]]
!
zeroConstOfType: irType inBlock: aBlock
	| inst |
	inst := (LTCType isFloat: irType)
		ifTrue: [function newInst: #constFloat type: irType operands: #() aux: 0.0]
		ifFalse: [function newInst: #constInt type: irType operands: #() aux: 0].
	"Insert in entry block before terminator so it dominates everywhere."
	function entryBlock addInstBeforeTerminator: inst.
	^inst
! !

!LTCBuilder methodsFor: 'emitting'!
emit: opSymbol type: typeSymbol operands: opArray aux: auxVal
	| inst |
	inst := function newInst: opSymbol type: typeSymbol operands: opArray aux: auxVal.
	currentBlock addInst: inst.
	^inst
!
emitConstInt: anInteger type: irType
	^self emit: #constInt type: irType operands: #() aux: anInteger
!
emitConstFloat: aFloat type: irType
	^self emit: #constFloat type: irType operands: #() aux: aFloat asFloat
!
emitBr: targetBlock
	currentBlock isTerminated ifTrue: [^self].
	self emit: #br type: #void operands: #() aux: targetBlock
!
emitCbr: condInst true: tBlock false: fBlock hint: hintSymbol
	currentBlock isTerminated ifTrue: [^self].
	self emit: #cbr type: #void operands: {condInst} aux: {tBlock. fBlock. hintSymbol}
! !

!LTCBuilder methodsFor: 'lowering statements'!
lowerBlock: aCBlock
	aCBlock isNil ifTrue: [^self].
	aCBlock statements do: [:stmt | self lowerStatement: stmt]
!
lowerStatement: aStmt
	(aStmt isKindOf: CLabel) ifTrue: [^self lowerLabel: aStmt].
	(aStmt isKindOf: CComment) ifTrue: [^self].
	(aStmt isKindOf: CDeclaration) ifTrue: [^self].
	currentBlock isTerminated ifTrue: [
		"Dead code after terminator; only labels inside compound statements matter."
		(aStmt isKindOf: CBlock) ifTrue: [^self lowerBlock: aStmt].
		^self].
	(aStmt isKindOf: CBlock) ifTrue: [^self lowerBlock: aStmt].
	(aStmt isKindOf: CExprStatement) ifTrue: [^self lowerExprStatement: aStmt].
	(aStmt isKindOf: CIf) ifTrue: [^self lowerIf: aStmt].
	(aStmt isKindOf: CWhile) ifTrue: [^self lowerWhile: aStmt].
	(aStmt isKindOf: CFor) ifTrue: [^self lowerFor: aStmt].
	(aStmt isKindOf: CSwitch) ifTrue: [^self lowerSwitch: aStmt].
	(aStmt isKindOf: CReturn) ifTrue: [^self lowerReturn: aStmt].
	(aStmt isKindOf: CGoto) ifTrue: [^self lowerGoto: aStmt].
	(aStmt isKindOf: CBreak) ifTrue: [^self lowerBreak].
	self error: 'unhandled CStatement: ' , aStmt class name
!
lowerLabel: aCLabel
	| target |
	target := labels at: aCLabel name.
	currentBlock isTerminated ifFalse: [self emitBr: target].
	currentBlock := target
!
lowerExprStatement: aStmt
	| expr |
	expr := aStmt expression.
	(expr isKindOf: CRaw) ifTrue: [
		expr text = '__builtin_unreachable()' ifTrue: [
			self emit: #unreachable type: #void operands: #() aux: nil.
			^self]].
	self lowerExpr: expr
!
lowerIf: aCIf
	| hint condExpr cond thenB elseB mergeB |
	hint := nil.
	condExpr := aCIf condition.
	(condExpr isKindOf: CCall) ifTrue: [
		condExpr function = '__builtin_expect' ifTrue: [
			| expectVal |
			expectVal := condExpr arguments second.
			(expectVal isConstant and: [expectVal value = 1]) ifTrue: [hint := #likely].
			(expectVal isConstant and: [expectVal value = 0]) ifTrue: [hint := #unlikely].
			condExpr := condExpr arguments first]].
	cond := self lowerCondition: condExpr.
	thenB := function newBlock: 'if_then'.
	mergeB := function newBlock: 'if_merge'.
	(aCIf elseBlock isNil or: [aCIf elseBlock isEmpty])
		ifTrue: [
			hint == #unlikely ifTrue: [thenB isCold: true].
			self emitCbr: cond true: thenB false: mergeB hint: hint.
			currentBlock := thenB.
			self lowerBlock: aCIf thenBlock.
			self emitBr: mergeB.
			currentBlock := mergeB]
		ifFalse: [
			elseB := function newBlock: 'if_else'.
			hint == #unlikely ifTrue: [thenB isCold: true].
			hint == #likely ifTrue: [elseB isCold: true].
			self emitCbr: cond true: thenB false: elseB hint: hint.
			currentBlock := thenB.
			self lowerBlock: aCIf thenBlock.
			self emitBr: mergeB.
			currentBlock := elseB.
			self lowerBlock: aCIf elseBlock.
			self emitBr: mergeB.
			currentBlock := mergeB]
!
lowerWhile: aCWhile
	| condB bodyB afterB |
	aCWhile condition isNil
		ifTrue: [
			"for (;;) infinite loop"
			bodyB := function newBlock: 'loop_body'.
			afterB := function newBlock: 'loop_after'.
			self emitBr: bodyB.
			currentBlock := bodyB.
			breakStack addLast: afterB.
			self lowerBlock: aCWhile body.
			breakStack removeLast.
			self emitBr: bodyB.
			currentBlock := afterB]
		ifFalse: [
			| cond |
			condB := function newBlock: 'while_cond'.
			bodyB := function newBlock: 'while_body'.
			afterB := function newBlock: 'while_after'.
			self emitBr: condB.
			currentBlock := condB.
			cond := self lowerCondition: aCWhile condition.
			self emitCbr: cond true: bodyB false: afterB hint: #likely.
			currentBlock := bodyB.
			breakStack addLast: afterB.
			self lowerBlock: aCWhile body.
			breakStack removeLast.
			self emitBr: condB.
			currentBlock := afterB]
!
lowerFor: aCFor
	| condB bodyB stepB afterB cond |
	aCFor init notNil ifTrue: [self lowerExpr: aCFor init].
	condB := function newBlock: 'for_cond'.
	bodyB := function newBlock: 'for_body'.
	stepB := function newBlock: 'for_step'.
	afterB := function newBlock: 'for_after'.
	self emitBr: condB.
	currentBlock := condB.
	aCFor condition notNil
		ifTrue: [
			cond := self lowerCondition: aCFor condition.
			self emitCbr: cond true: bodyB false: afterB hint: #likely]
		ifFalse: [self emitBr: bodyB].
	currentBlock := bodyB.
	breakStack addLast: afterB.
	self lowerBlock: aCFor body.
	breakStack removeLast.
	self emitBr: stepB.
	currentBlock := stepB.
	aCFor step notNil ifTrue: [self lowerExpr: aCFor step].
	self emitBr: condB.
	currentBlock := afterB
!
lowerSwitch: aCSwitch
	| exprVal afterB defaultB caseEntries idx |
	exprVal := self lowerExpr: aCSwitch expression.
	afterB := function newBlock: 'sw_after'.
	defaultB := aCSwitch defaultBlock notNil
		ifTrue: [function newBlock: 'sw_default']
		ifFalse: [afterB].
	caseEntries := OrderedCollection new.
	aCSwitch cases do: [:assoc |
		| caseB |
		caseB := function newBlock: 'sw_case'.
		assoc key do: [:constNode |
			caseEntries add: (constNode value -> caseB)]].
	self emit: #switch type: #void operands: {exprVal} aux: {caseEntries asArray. defaultB}.
	breakStack addLast: afterB.
	"Emit each case block (Lowtalk cases never fall through)"
	idx := 1.
	aCSwitch cases do: [:assoc |
		| caseB |
		caseB := (caseEntries at: idx) value.
		idx := idx + assoc key size.
		currentBlock := caseB.
		self lowerBlock: assoc value.
		self emitBr: afterB].
	aCSwitch defaultBlock notNil ifTrue: [
		currentBlock := defaultB.
		self lowerBlock: aCSwitch defaultBlock.
		self emitBr: afterB].
	breakStack removeLast.
	currentBlock := afterB
!
lowerReturn: aCReturn
	aCReturn expression isNil
		ifTrue: [self emit: #ret type: #void operands: #() aux: nil]
		ifFalse: [
			| v |
			v := self lowerExpr: aCReturn expression.
			v := self convert: v to: function returnType.
			self emit: #ret type: #void operands: {v} aux: nil]
!
lowerGoto: aCGoto
	aCGoto computed isNil
		ifTrue: [self emitBr: (labels at: aCGoto label)]
		ifFalse: [
			| idx jt |
			"computed is ops[idxExpr]"
			idx := self lowerExpr: aCGoto computed index.
			idx := self convert: idx to: #u64.
			jt := function jumpTables first.
			self emit: #computedGoto type: #void operands: {idx} aux: jt]
!
lowerBreak
	self emitBr: breakStack last
! !

!LTCBuilder methodsFor: 'lowering expressions'!
lowerCondition: aCExpr
	"Evaluate aCExpr as a #bool (0 or 1)."
	| v |
	v := self lowerExpr: aCExpr.
	v type == #bool ifTrue: [^v].
	(LTCType isFloat: v type) ifTrue: [
		| zero |
		zero := self emitConstFloat: 0.0 type: v type.
		^self emit: #fcmp type: #bool operands: {v. zero} aux: #ne].
	^self emit: #icmp type: #bool operands: {v. self emitConstInt: 0 type: v type} aux: #ne
!
lowerExpr: aCExpr
	(aCExpr isKindOf: CConst) ifTrue: [^self lowerConst: aCExpr].
	(aCExpr isKindOf: CVarRef) ifTrue: [^self lowerVarRef: aCExpr].
	(aCExpr isKindOf: CRaw) ifTrue: [^self lowerRaw: aCExpr].
	(aCExpr isKindOf: CBinary) ifTrue: [^self lowerBinary: aCExpr].
	(aCExpr isKindOf: CUnary) ifTrue: [^self lowerUnary: aCExpr].
	(aCExpr isKindOf: CCast) ifTrue: [^self lowerCast: aCExpr].
	(aCExpr isKindOf: CCall) ifTrue: [^self lowerCall: aCExpr].
	(aCExpr isKindOf: CIndex) ifTrue: [^self lowerIndex: aCExpr].
	(aCExpr isKindOf: CMember) ifTrue: [^self lowerMember: aCExpr].
	(aCExpr isKindOf: CConditional) ifTrue: [^self lowerConditional: aCExpr].
	(aCExpr isKindOf: CStatementExpr) ifTrue: [^self lowerStatementExpr: aCExpr].
	self error: 'unhandled CExpr: ' , aCExpr class name
!
lowerConst: aCConst
	| v irT |
	v := aCConst value.
	irT := LTCType fromCType: aCConst type.
	v isNil ifTrue: [^self emitConstInt: 0 type: #ptr].
	v == true ifTrue: [^self emitConstInt: 1 type: #bool].
	v == false ifTrue: [^self emitConstInt: 0 type: #bool].
	v isString ifTrue: [
		| strIdx |
		strIdx := module internString: v.
		^self emit: #stringAddr type: #ptr operands: #() aux: strIdx].
	v isFloat ifTrue: [^self emitConstFloat: v type: (irT == #f32 ifTrue: [#f32] ifFalse: [#f64])].
	^self emitConstInt: v type: (irT == #void ifTrue: [#i64] ifFalse: [irT])
!
lowerVarRef: aCVarRef
	| nm ct irT extAddr |
	nm := aCVarRef name.
	"1. Pinned interpreter register"
	(pinnedMap includesKey: nm) ifTrue: [
		^self emit: #readPinned type: (localIRTypes at: nm) operands: #() aux: (pinnedMap at: nm)].
	"2. Stack alloca (local array decays to pointer, scalar loads)"
	(allocaMap includesKey: nm) ifTrue: [
		| al addr |
		al := allocaMap at: nm.
		addr := self emit: #allocaAddr type: #ptr operands: #() aux: al.
		ct := localCTypes at: nm.
		(ct isArray or: [ct isStruct]) ifTrue: [^addr].
		^self emit: #load type: (localIRTypes at: nm) operands: {addr} aux: 0].
	"3. SSA local / parameter"
	(localIRTypes includesKey: nm) ifTrue: [
		^self readVar: nm type: (localIRTypes at: nm) in: currentBlock].
	"4. Module global (or vm_primitive_table / vm_primitive_count)"
	(self resolveGlobal: nm) ifNotNil: [:glob |
		| addr |
		addr := self emit: #globalAddr type: #ptr operands: #() aux: glob.
		ct := glob cType.
		(ct notNil and: [ct isArray or: [ct isStruct]]) ifTrue: [^addr].
		irT := LTCType fromCType: aCVarRef type.
		^self emit: #load type: irT operands: {addr} aux: 0].
	"5. Function pointer to a defined Lowtalk function"
	(module isDefinedFunction: nm) ifTrue: [
		^self emit: #funcAddr type: #ptr operands: #() aux: nm].
	"6. Extern C variable (e.g. stdout, stderr, environ) or extern function pointer"
	ct := aCVarRef type.
	(ct notNil and: [ct isPointer and: [ct target isFunction]]) ifTrue: [
		module noteExtern: nm.
		^self emit: #funcAddr type: #ptr operands: #() aux: nm].
	"Extern global variable: address loaded via GOT, then dereferenced."
	module noteExtern: nm.
	extAddr := self emit: #globalAddr type: #ptr operands: #() aux: nm.
	irT := LTCType fromCType: ct.
	^self emit: #load type: irT operands: {extAddr} aux: 0
!
lowerRaw: aCRaw
	| txt irT val |
	txt := aCRaw text.
	irT := LTCType fromCType: aCRaw type.
	txt = '__builtin_unreachable()' ifTrue: [
		self emit: #unreachable type: #void operands: #() aux: nil.
		^self emitConstInt: 0 type: #i64].
	txt = 'errno' ifTrue: [
		"macOS: (*__error()); glibc: (*__errno_location())"
		| errPtr fnName |
		fnName := abi isLinux ifTrue: ['__errno_location'] ifFalse: ['__error'].
		module noteExtern: fnName.
		errPtr := self emit: #call type: #ptr operands: #() aux: {fnName. false. 0. #(). true. false}.
		^self emit: #load type: #i32 operands: {errPtr} aux: 0].
	(txt beginsWith: 'sizeof(') ifTrue: [
		| tName ct sz |
		tName := txt copyFrom: 8 to: txt size - 1.
		ct := translator registry parse: tName.
		sz := abi sizeOfType: ct.
		^self emitConstInt: sz type: #u64].
	(txt beginsWith: 'sizeof ') ifTrue: [
		| varName al sz |
		varName := txt copyFrom: 8 to: txt size.
		al := allocaMap at: varName ifAbsent: [nil].
		sz := al notNil
			ifTrue: [al byteSize]
			ifFalse: [abi sizeOfType: (localCTypes at: varName)].
		^self emitConstInt: sz type: #u64].
	"C macro constant"
	val := abi macroValue: txt ifAbsent: [self error: 'unknown C macro: ' , txt].
	val isString ifTrue: [^self emit: #stringAddr type: #ptr operands: #() aux: (module internString: val)].
	^self emitConstInt: val type: irT
!
lvalueAddress: aCExpr
	(aCExpr isKindOf: CVarRef) ifTrue: [
		| nm |
		nm := aCExpr name.
		(allocaMap includesKey: nm) ifTrue: [
			^self emit: #allocaAddr type: #ptr operands: #() aux: (allocaMap at: nm)].
		(self resolveGlobal: nm) ifNotNil: [:glob |
			^self emit: #globalAddr type: #ptr operands: #() aux: glob].
		module noteExtern: nm.
		^self emit: #globalAddr type: #ptr operands: #() aux: nm].
	(aCExpr isKindOf: CUnary) ifTrue: [
		aCExpr operator = '*' ifTrue: [^self lowerExpr: aCExpr operand]].
	(aCExpr isKindOf: CIndex) ifTrue: [
		| basePtr idx elemCT elemSz offset |
		basePtr := self arrayOrPointerValue: aCExpr base.
		idx := self lowerExpr: aCExpr index.
		idx := self widenIndex: idx.
		elemCT := aCExpr type.
		elemSz := abi sizeOfType: elemCT.
		offset := elemSz = 1
			ifTrue: [idx]
			ifFalse: [self emit: #mul type: #i64 operands: {idx. self emitConstInt: elemSz type: #i64} aux: nil].
		^self emit: #add type: #ptr operands: {basePtr. offset} aux: nil].
	(aCExpr isKindOf: CMember) ifTrue: [
		| basePtr baseCT structCT off |
		aCExpr arrow
			ifTrue: [
				basePtr := self lowerExpr: aCExpr base.
				baseCT := aCExpr base type.
				baseCT isConst ifTrue: [baseCT := baseCT base].
				structCT := baseCT target.
				structCT isConst ifTrue: [structCT := structCT base]]
			ifFalse: [
				basePtr := self lvalueAddress: aCExpr base.
				structCT := aCExpr base type.
				structCT isConst ifTrue: [structCT := structCT base]].
		off := abi fieldOffsetOf: aCExpr field in: structCT.
		off = 0 ifTrue: [^basePtr].
		^self emit: #add type: #ptr operands: {basePtr. self emitConstInt: off type: #i64} aux: nil].
	self error: 'cannot take address of: ' , aCExpr printString
!
arrayOrPointerValue: aCExpr
	"Evaluate aCExpr as a pointer: if its CType is an array lvalue (e.g. struct member array), take its address."
	| ct |
	ct := aCExpr type.
	ct isConst ifTrue: [ct := ct base].
	ct isArray ifTrue: [^self lvalueAddress: aCExpr].
	^self lowerExpr: aCExpr
!
widenIndex: idxInst
	idxInst type == #i64 ifTrue: [^idxInst].
	idxInst type == #u64 ifTrue: [^idxInst].
	(LTCType isSigned: idxInst type) ifTrue: [^self emit: #sext type: #i64 operands: {idxInst} aux: nil].
	^self emit: #zext type: #i64 operands: {idxInst} aux: nil
!
lowerIndex: aCIndex
	| addr ct |
	addr := self lvalueAddress: aCIndex.
	ct := aCIndex type.
	ct isConst ifTrue: [ct := ct base].
	(ct isArray or: [ct isStruct]) ifTrue: [^addr].
	^self emit: #load type: (LTCType fromCType: ct) operands: {addr} aux: 0
!
lowerMember: aCMember
	| addr ct |
	addr := self lvalueAddress: aCMember.
	ct := aCMember type.
	ct isConst ifTrue: [ct := ct base].
	(ct isArray or: [ct isStruct]) ifTrue: [^addr].
	^self emit: #load type: (LTCType fromCType: ct) operands: {addr} aux: 0
!
lowerUnary: aCUnary
	| op arg |
	op := aCUnary operator.
	op = '&' ifTrue: [^self lvalueAddress: aCUnary operand].
	op = '*' ifTrue: [
		| ptr ct |
		ptr := self lowerExpr: aCUnary operand.
		ct := aCUnary type.
		ct isConst ifTrue: [ct := ct base].
		(ct isArray or: [ct isStruct]) ifTrue: [^ptr].
		^self emit: #load type: (LTCType fromCType: ct) operands: {ptr} aux: 0].
	op = '!!' ifTrue: [
		| c |
		c := self lowerCondition: aCUnary operand.
		^self emit: #xor type: #bool operands: {c. self emitConstInt: 1 type: #bool} aux: nil].
	arg := self lowerExpr: aCUnary operand.
	op = '-' ifTrue: [
		| irT |
		irT := LTCType fromCType: aCUnary type.
		arg := self convert: arg to: irT.
		(LTCType isFloat: irT) ifTrue: [^self emit: #fneg type: irT operands: {arg} aux: nil].
		^self emit: #neg type: irT operands: {arg} aux: nil].
	op = '~' ifTrue: [
		| irT |
		irT := LTCType fromCType: aCUnary type.
		arg := self convert: arg to: irT.
		^self emit: #not type: irT operands: {arg} aux: nil].
	self error: 'unhandled unary operator: ' , op
!
lowerCast: aCCast
	| v targetType |
	v := self lowerExpr: aCCast operand.
	targetType := LTCType fromCType: aCCast type.
	^self convert: v to: targetType
!
convert: anInst to: targetType
	| srcType srcSz dstSz |
	srcType := anInst type.
	srcType == targetType ifTrue: [^anInst].
	targetType == #void ifTrue: [^anInst].
	"Float <-> Float"
	((LTCType isFloat: srcType) and: [LTCType isFloat: targetType]) ifTrue: [
		^targetType == #f64
			ifTrue: [self emit: #fpext type: #f64 operands: {anInst} aux: nil]
			ifFalse: [self emit: #fptrunc type: #f32 operands: {anInst} aux: nil]].
	"Int -> Float"
	(LTCType isFloat: targetType) ifTrue: [
		^(LTCType isSigned: srcType)
			ifTrue: [self emit: #sitofp type: targetType operands: {anInst} aux: nil]
			ifFalse: [self emit: #uitofp type: targetType operands: {anInst} aux: nil]].
	"Float -> Int"
	(LTCType isFloat: srcType) ifTrue: [
		targetType == #bool ifTrue: [
			| z |
			z := self emitConstFloat: 0.0 type: srcType.
			^self emit: #fcmp type: #bool operands: {anInst. z} aux: #ne].
		^(LTCType isSigned: targetType)
			ifTrue: [self emit: #fptosi type: targetType operands: {anInst} aux: nil]
			ifFalse: [self emit: #fptoui type: targetType operands: {anInst} aux: nil]].
	"Int/Ptr/Bool -> Bool"
	targetType == #bool ifTrue: [
		^self emit: #icmp type: #bool operands: {anInst. self emitConstInt: 0 type: srcType} aux: #ne].
	"Int/Ptr/Bool <-> Int/Ptr/Bool"
	srcSz := LTCType byteSize: srcType.
	dstSz := LTCType byteSize: targetType.
	dstSz < srcSz ifTrue: [^self emit: #trunc type: targetType operands: {anInst} aux: nil].
	dstSz > srcSz ifTrue: [
		^(LTCType isSigned: srcType)
			ifTrue: [self emit: #sext type: targetType operands: {anInst} aux: nil]
			ifFalse: [self emit: #zext type: targetType operands: {anInst} aux: nil]].
	"Same byte width, different signedness or ptr <-> u64/i64: retype copy/nop"
	^self emit: #copy type: targetType operands: {anInst} aux: nil
!
lowerBinary: aCBinary
	| op |
	op := aCBinary operator.
	op = '=' ifTrue: [^self lowerAssign: aCBinary].
	(op = '+=' or: [op = '-=']) ifTrue: [^self lowerCompoundAssign: aCBinary].
	(op = '&&' or: [op = '||']) ifTrue: [^self lowerLogical: aCBinary].
	(#('==' '!!=' '<' '<=' '>' '>=') includes: op) ifTrue: [^self lowerComparison: aCBinary].
	^self lowerArithmetic: aCBinary
!
lowerAssign: aCBinary
	| lhs rhs lhsCT addr irT |
	lhs := aCBinary left.
	lhsCT := lhs type.
	lhsCT isConst ifTrue: [lhsCT := lhsCT base].
	"Struct assignment (*p = *q)"
	lhsCT isStruct ifTrue: [
		| dstAddr srcAddr sz |
		dstAddr := self lvalueAddress: lhs.
		srcAddr := self lvalueAddress: aCBinary right.
		sz := abi sizeOfType: lhsCT.
		self emit: #memcpy type: #void operands: {dstAddr. srcAddr} aux: sz.
		^dstAddr].
	"SSA / pinned local variable assignment"
	(lhs isKindOf: CVarRef) ifTrue: [
		| nm |
		nm := lhs name.
		(pinnedMap includesKey: nm) ifTrue: [
			rhs := self convert: (self lowerExpr: aCBinary right) to: (localIRTypes at: nm).
			self emit: #writePinned type: #void operands: {rhs} aux: (pinnedMap at: nm).
			^rhs].
		((allocaMap includesKey: nm) not and: [localIRTypes includesKey: nm]) ifTrue: [
			rhs := self convert: (self lowerExpr: aCBinary right) to: (localIRTypes at: nm).
			self writeVar: nm value: rhs in: currentBlock.
			^rhs]].
	"Memory store"
	addr := self lvalueAddress: lhs.
	irT := LTCType fromCType: lhsCT.
	rhs := self convert: (self lowerExpr: aCBinary right) to: irT.
	self emit: #store type: #void operands: {addr. rhs} aux: 0.
	^rhs
!
lowerCompoundAssign: aCBinary
	| lhs op lhsCT irT delta cur newVal addr |
	lhs := aCBinary left.
	op := aCBinary operator = '+=' ifTrue: [#add] ifFalse: [#sub].
	lhsCT := lhs type.
	lhsCT isConst ifTrue: [lhsCT := lhsCT base].
	irT := LTCType fromCType: lhsCT.
	"SSA / pinned local"
	(lhs isKindOf: CVarRef) ifTrue: [
		| nm |
		nm := lhs name.
		(pinnedMap includesKey: nm) ifTrue: [
			cur := self emit: #readPinned type: irT operands: #() aux: (pinnedMap at: nm).
			newVal := self applyAddSub: op left: cur leftCType: lhsCT rightNode: aCBinary right resultType: irT.
			self emit: #writePinned type: #void operands: {newVal} aux: (pinnedMap at: nm).
			^newVal].
		((allocaMap includesKey: nm) not and: [localIRTypes includesKey: nm]) ifTrue: [
			cur := self readVar: nm type: irT in: currentBlock.
			newVal := self applyAddSub: op left: cur leftCType: lhsCT rightNode: aCBinary right resultType: irT.
			self writeVar: nm value: newVal in: currentBlock.
			^newVal]].
	"Memory lvalue: compute address once."
	addr := self lvalueAddress: lhs.
	cur := self emit: #load type: irT operands: {addr} aux: 0.
	newVal := self applyAddSub: op left: cur leftCType: lhsCT rightNode: aCBinary right resultType: irT.
	self emit: #store type: #void operands: {addr. newVal} aux: 0.
	^newVal
!
applyAddSub: opSym left: curVal leftCType: lhsCT rightNode: rNode resultType: irT
	| rhs |
	rhs := self lowerExpr: rNode.
	lhsCT isPointer ifTrue: [
		| elemSz scaled |
		elemSz := abi sizeOfType: lhsCT target.
		scaled := self widenIndex: rhs.
		elemSz > 1 ifTrue: [scaled := self emit: #mul type: #i64 operands: {scaled. self emitConstInt: elemSz type: #i64} aux: nil].
		^self emit: opSym type: #ptr operands: {curVal. scaled} aux: nil].
	rhs := self convert: rhs to: irT.
	(LTCType isFloat: irT) ifTrue: [
		^self emit: (opSym == #add ifTrue: [#fadd] ifFalse: [#fsub]) type: irT operands: {curVal. rhs} aux: nil].
	^self emit: opSym type: irT operands: {curVal. rhs} aux: nil
!
lowerLogical: aCBinary
	| isAnd lhs lhsEndB rhsB mergeB rhs rhsEndB shortConst phi |
	isAnd := aCBinary operator = '&&'.
	lhs := self lowerCondition: aCBinary left.
	lhsEndB := currentBlock.
	rhsB := function newBlock: (isAnd ifTrue: ['and_rhs'] ifFalse: ['or_rhs']).
	mergeB := function newBlock: (isAnd ifTrue: ['and_merge'] ifFalse: ['or_merge']).
	shortConst := self emitConstInt: (isAnd ifTrue: [0] ifFalse: [1]) type: #bool.
	isAnd
		ifTrue: [self emitCbr: lhs true: rhsB false: mergeB hint: nil]
		ifFalse: [self emitCbr: lhs true: mergeB false: rhsB hint: nil].
	currentBlock := rhsB.
	rhs := self lowerCondition: aCBinary right.
	rhsEndB := currentBlock.
	self emitBr: mergeB.
	currentBlock := mergeB.
	phi := function newInst: #phi type: #bool operands: {shortConst. rhs} aux: {lhsEndB. rhsEndB}.
	mergeB addPhi: phi.
	^phi
!
lowerComparison: aCBinary
	| op lNode rNode lCT rCT lVal rVal cmpT condSym |
	op := aCBinary operator.
	lNode := aCBinary left.
	rNode := aCBinary right.
	lCT := lNode type. lCT isConst ifTrue: [lCT := lCT base].
	rCT := rNode type. rCT isConst ifTrue: [rCT := rCT base].
	lVal := self lowerExpr: lNode.
	rVal := self lowerExpr: rNode.
	cmpT := self comparisonCommonType: lVal type and: rVal type.
	lVal := self convert: lVal to: cmpT.
	rVal := self convert: rVal to: cmpT.
	(LTCType isFloat: cmpT) ifTrue: [
		condSym := self floatCondFor: op.
		^self emit: #fcmp type: #bool operands: {lVal. rVal} aux: condSym].
	condSym := self intCondFor: op signed: (LTCType isSigned: cmpT).
	^self emit: #icmp type: #bool operands: {lVal. rVal} aux: condSym
!
comparisonCommonType: ta and: tb
	| pa pb sa sb |
	(ta == #f64 or: [tb == #f64]) ifTrue: [^#f64].
	(ta == #f32 or: [tb == #f32]) ifTrue: [^#f32].
	(ta == #ptr or: [tb == #ptr]) ifTrue: [^#ptr].
	(ta == #bool and: [tb == #bool]) ifTrue: [^#bool].
	pa := (LTCType byteSize: ta) < 4 ifTrue: [#i32] ifFalse: [ta].
	pb := (LTCType byteSize: tb) < 4 ifTrue: [#i32] ifFalse: [tb].
	pa == pb ifTrue: [^pa].
	sa := LTCType byteSize: pa.
	sb := LTCType byteSize: pb.
	sa > sb ifTrue: [^pa].
	sb > sa ifTrue: [^pb].
	"Same width, one signed and one unsigned -> unsigned"
	^(LTCType isUnsigned: pa) ifTrue: [pa] ifFalse: [pb]
!
intCondFor: op signed: isSigned
	op = '==' ifTrue: [^#eq].
	op = '!!=' ifTrue: [^#ne].
	isSigned ifTrue: [
		op = '<' ifTrue: [^#slt].
		op = '<=' ifTrue: [^#sle].
		op = '>' ifTrue: [^#sgt].
		^#sge].
	op = '<' ifTrue: [^#ult].
	op = '<=' ifTrue: [^#ule].
	op = '>' ifTrue: [^#ugt].
	^#uge
!
floatCondFor: op
	op = '==' ifTrue: [^#eq].
	op = '!!=' ifTrue: [^#ne].
	op = '<' ifTrue: [^#lt].
	op = '<=' ifTrue: [^#le].
	op = '>' ifTrue: [^#gt].
	^#ge
!
lowerArithmetic: aCBinary
	| op lNode rNode lCT rCT resT lVal rVal |
	op := aCBinary operator.
	lNode := aCBinary left.
	rNode := aCBinary right.
	lCT := lNode type. lCT isConst ifTrue: [lCT := lCT base].
	rCT := rNode type. rCT isConst ifTrue: [rCT := rCT base].
	resT := LTCType fromCType: aCBinary type.
	"Pointer arithmetic"
	(lCT isPointerLike and: [op = '+' or: [op = '-']]) ifTrue: [
		| elemSz lp idx scaled |
		elemSz := abi sizeOfType: lCT target.
		(op = '-' and: [rCT isPointerLike]) ifTrue: [
			| rp diff |
			lp := self lowerExpr: lNode.
			rp := self lowerExpr: rNode.
			diff := self emit: #sub type: #i64 operands: {self convert: lp to: #i64. self convert: rp to: #i64} aux: nil.
			elemSz = 1 ifTrue: [^self convert: diff to: resT].
			(elemSz > 0 and: [(elemSz bitAnd: elemSz - 1) = 0]) ifTrue: [
				^self convert: (self emit: #ashr type: #i64 operands: {diff. self emitConstInt: elemSz highBit - 1 type: #i64} aux: nil) to: resT].
			^self convert: (self emit: #sdiv type: #i64 operands: {diff. self emitConstInt: elemSz type: #i64} aux: nil) to: resT].
		lp := self lowerExpr: lNode.
		idx := self widenIndex: (self lowerExpr: rNode).
		scaled := elemSz = 1
			ifTrue: [idx]
			ifFalse: [self emit: #mul type: #i64 operands: {idx. self emitConstInt: elemSz type: #i64} aux: nil].
		^self emit: (op = '+' ifTrue: [#add] ifFalse: [#sub]) type: #ptr operands: {lp. scaled} aux: nil].
	"Shifts"
	(op = '<<' or: [op = '>>']) ifTrue: [
		lVal := self convert: (self lowerExpr: lNode) to: resT.
		rVal := self convert: (self lowerExpr: rNode) to: resT.
		op = '<<' ifTrue: [^self emit: #shl type: resT operands: {lVal. rVal} aux: nil].
		^(LTCType isSigned: resT)
			ifTrue: [self emit: #ashr type: resT operands: {lVal. rVal} aux: nil]
			ifFalse: [self emit: #lshr type: resT operands: {lVal. rVal} aux: nil]].
	"Regular integer or float binary op"
	lVal := self convert: (self lowerExpr: lNode) to: resT.
	rVal := self convert: (self lowerExpr: rNode) to: resT.
	(LTCType isFloat: resT) ifTrue: [
		op = '+' ifTrue: [^self emit: #fadd type: resT operands: {lVal. rVal} aux: nil].
		op = '-' ifTrue: [^self emit: #fsub type: resT operands: {lVal. rVal} aux: nil].
		op = '*' ifTrue: [^self emit: #fmul type: resT operands: {lVal. rVal} aux: nil].
		op = '/' ifTrue: [^self emit: #fdiv type: resT operands: {lVal. rVal} aux: nil].
		self error: 'unhandled float op: ' , op].
	op = '+' ifTrue: [^self emit: #add type: resT operands: {lVal. rVal} aux: nil].
	op = '-' ifTrue: [^self emit: #sub type: resT operands: {lVal. rVal} aux: nil].
	op = '*' ifTrue: [^self emit: #mul type: resT operands: {lVal. rVal} aux: nil].
	op = '&' ifTrue: [^self emit: #and type: resT operands: {lVal. rVal} aux: nil].
	op = '|' ifTrue: [^self emit: #or type: resT operands: {lVal. rVal} aux: nil].
	op = '^' ifTrue: [^self emit: #xor type: resT operands: {lVal. rVal} aux: nil].
	op = '/' ifTrue: [
		^(LTCType isSigned: resT)
			ifTrue: [self emit: #sdiv type: resT operands: {lVal. rVal} aux: nil]
			ifFalse: [self emit: #udiv type: resT operands: {lVal. rVal} aux: nil]].
	op = '%' ifTrue: [
		^(LTCType isSigned: resT)
			ifTrue: [self emit: #srem type: resT operands: {lVal. rVal} aux: nil]
			ifFalse: [self emit: #urem type: resT operands: {lVal. rVal} aux: nil]].
	self error: 'unhandled binary op: ' , op
!
lowerConditional: aCCond
	| cond thenB elseB mergeB tVal fVal tEnd fEnd resT phi |
	resT := LTCType fromCType: aCCond type.
	cond := self lowerCondition: aCCond condition.
	thenB := function newBlock: 'cond_t'.
	elseB := function newBlock: 'cond_f'.
	mergeB := function newBlock: 'cond_m'.
	self emitCbr: cond true: thenB false: elseB hint: nil.
	currentBlock := thenB.
	tVal := self convert: (self lowerExpr: aCCond ifTrue) to: resT.
	tEnd := currentBlock.
	self emitBr: mergeB.
	currentBlock := elseB.
	fVal := self convert: (self lowerExpr: aCCond ifFalse) to: resT.
	fEnd := currentBlock.
	self emitBr: mergeB.
	currentBlock := mergeB.
	resT == #void ifTrue: [^self emitConstInt: 0 type: #i64].
	phi := function newInst: #phi type: resT operands: {tVal. fVal} aux: {tEnd. fEnd}.
	mergeB addPhi: phi.
	^phi
!
lowerStatementExpr: aCStmtExpr
	self lowerBlock: aCStmtExpr block.
	aCStmtExpr result isNil ifTrue: [^self emitConstInt: 0 type: #i64].
	^self lowerExpr: aCStmtExpr result
! !

!LTCBuilder methodsFor: 'lowering calls and intrinsics'!
lowerCall: aCCall
	| fn args retT |
	fn := aCCall function.
	args := aCCall arguments.
	retT := LTCType fromCType: aCCall type.
	fn isString ifTrue: [
		(self lowerBuiltinCall: fn arguments: args returnType: retT) ifNotNil: [:res | ^res].
		^self lowerDirectCall: fn arguments: args returnType: retT noReturn: aCCall isNoReturn].
	^self lowerIndirectCall: fn arguments: args returnType: retT noReturn: aCCall isNoReturn
!
lowerBuiltinCall: name arguments: args returnType: retT
	"Handle compiler builtins, Lowtalk intrinsics, and C library inline macros."
	name = '__builtin_expect' ifTrue: [^self lowerExpr: args first].
	(#('__builtin_add_overflow' '__builtin_sub_overflow' '__builtin_mul_overflow') includes: name) ifTrue: [
		| a b outVar op ovf res |
		a := self convert: (self lowerExpr: (args at: 1)) to: #i64.
		b := self convert: (self lowerExpr: (args at: 2)) to: #i64.
		outVar := (args at: 3) operand.
		op := name = '__builtin_add_overflow' ifTrue: [#addOverflow] ifFalse: [
			name = '__builtin_sub_overflow' ifTrue: [#subOverflow] ifFalse: [#mulOverflow]].
		res := self emit: op type: #i64 operands: {a. b} aux: nil.
		ovf := self emit: #extractSecond type: #bool operands: {res} aux: nil.
		(outVar isKindOf: CVarRef) ifTrue: [
			(pinnedMap includesKey: outVar name)
				ifTrue: [self emit: #writePinned type: #void operands: {res} aux: (pinnedMap at: outVar name)]
				ifFalse: [
					(allocaMap includesKey: outVar name)
						ifTrue: [
							| addr |
							addr := self emit: #allocaAddr type: #ptr operands: #() aux: (allocaMap at: outVar name).
							self emit: #store type: #void operands: {addr. res} aux: 0]
						ifFalse: [self writeVar: outVar name value: res in: currentBlock]]]
		ifFalse: [
			| addr |
			addr := self lvalueAddress: outVar.
			self emit: #store type: #void operands: {addr. res} aux: 0].
		^ovf].
	name = 'lt_bits_of_double' ifTrue: [
		| d |
		d := self convert: (self lowerExpr: args first) to: #f64.
		^self emit: #bitcast type: #u64 operands: {d} aux: nil].
	name = 'lt_double_from_bits' ifTrue: [
		| b |
		b := self convert: (self lowerExpr: args first) to: #u64.
		^self emit: #bitcast type: #f64 operands: {b} aux: nil].
	name = 'lt_mul64' ifTrue: [
		| a b c d hiPtr lo hi |
		a := self convert: (self lowerExpr: (args at: 1)) to: #u64.
		b := self convert: (self lowerExpr: (args at: 2)) to: #u64.
		c := self convert: (self lowerExpr: (args at: 3)) to: #u64.
		d := self convert: (self lowerExpr: (args at: 4)) to: #u64.
		hiPtr := self lowerExpr: (args at: 5).
		lo := self emit: #mul64 type: #u64 operands: {a. b. c. d} aux: nil.
		hi := self emit: #extractSecond type: #u64 operands: {lo} aux: nil.
		self emit: #store type: #void operands: {hiPtr. hi} aux: 0.
		^lo].
	name = 'lt_div128' ifTrue: [
		| hi lo d remPtr q r |
		hi := self convert: (self lowerExpr: (args at: 1)) to: #u64.
		lo := self convert: (self lowerExpr: (args at: 2)) to: #u64.
		d := self convert: (self lowerExpr: (args at: 3)) to: #u64.
		remPtr := self lowerExpr: (args at: 4).
		q := self emit: #div128 type: #u64 operands: {hi. lo. d} aux: nil.
		r := self emit: #extractSecond type: #u64 operands: {q} aux: nil.
		self emit: #store type: #void operands: {remPtr. r} aux: 0.
		^q].
	name = '__builtin_ctz' ifTrue: [
		| x |
		x := self convert: (self lowerExpr: args first) to: #u32.
		^self emit: #ctz32 type: #i32 operands: {x} aux: nil].
	name = '__builtin_ctzll' ifTrue: [
		| x |
		x := self convert: (self lowerExpr: args first) to: #u64.
		^self emit: #ctz64 type: #i32 operands: {x} aux: nil].
	"SSE2 (Sse2): __m128i values are #v128."
	name = '_mm_set1_epi8' ifTrue: [
		^self emit: #vsplat8 type: #v128 operands: {self convert: (self lowerExpr: args first) to: #i8} aux: nil].
	name = '_mm_loadu_si128' ifTrue: [
		^self emit: #load type: #v128 operands: {self lowerExpr: args first} aux: 0].
	name = '_mm_cmpeq_epi8' ifTrue: [
		^self emit: #vcmpeq8 type: #v128 operands: {self lowerExpr: (args at: 1). self lowerExpr: (args at: 2)} aux: nil].
	name = '_mm_and_si128' ifTrue: [
		^self emit: #vand type: #v128 operands: {self lowerExpr: (args at: 1). self lowerExpr: (args at: 2)} aux: nil].
	name = '_mm_movemask_epi8' ifTrue: [
		^self emit: #vmovemask8 type: #i32 operands: {self lowerExpr: args first} aux: nil].
	name = '__builtin___clear_cache' ifTrue: [
		"x86-64 keeps instruction caches coherent."
		abi isX86_64 ifTrue: [^self emitConstInt: 0 type: #i32]].
	name = 'CPU_COUNT' ifTrue: [
		"glibc: __sched_cpucount(sizeof (cpu_set_t), set)"
		module noteExtern: '__sched_cpucount'.
		^self emit: #call type: #i32 operands: {self emitConstInt: (abi sizeOfType: (translator registry parse: 'cpu_set_t')) type: #u64. self lowerExpr: args first} aux: {'__sched_cpucount'. false. 2. #(#u64 #ptr). true. false}].
	(name beginsWith: 'wl_') ifTrue: [
		(self lowerWaylandRequest: name arguments: args) ifNotNil: [:res | ^res]].
	name = '__sync_synchronize' ifTrue: [
		^self emit: #memBarrier type: #void operands: #() aux: nil].
	name = 'samaltak_cycles' ifTrue: [
		^self emit: #cycleCounter type: #u64 operands: #() aux: nil].
	name = 'atomic_load_explicit' ifTrue: [
		| addr ord |
		addr := self lowerExpr: args first.
		ord := (args size >= 2 and: [(args at: 2) isKindOf: CRaw])
			ifTrue: [(args at: 2) text trimBoth = 'memory_order_relaxed' ifTrue: [#relaxed] ifFalse: [#acquire]]
			ifFalse: [#acquire].
		^self emit: #atomicLoad type: retT operands: {addr} aux: ord].
	name = 'atomic_store_explicit' ifTrue: [
		| addr val valT ord |
		addr := self lowerExpr: (args at: 1).
		valT := LTCType fromCType: (args at: 1) type target.
		val := self convert: (self lowerExpr: (args at: 2)) to: valT.
		ord := (args size >= 3 and: [(args at: 3) isKindOf: CRaw])
			ifTrue: [(args at: 3) text trimBoth = 'memory_order_relaxed' ifTrue: [#relaxed] ifFalse: [#release]]
			ifFalse: [#release].
		^self emit: #atomicStore type: #void operands: {addr. val} aux: ord].
	name = 'atomic_exchange' ifTrue: [
		| addr val |
		addr := self lowerExpr: (args at: 1).
		val := self convert: (self lowerExpr: (args at: 2)) to: retT.
		^self emit: #atomicXchg type: retT operands: {addr. val} aux: 0].
	"Single-instruction math intrinsics on ARM64"
	name = 'fabs' ifTrue: [
		^self emit: #fabs type: #f64 operands: {self convert: (self lowerExpr: args first) to: #f64} aux: nil].
	name = 'sqrt' ifTrue: [
		^self emit: #fsqrt type: #f64 operands: {self convert: (self lowerExpr: args first) to: #f64} aux: nil].
	name = 'trunc' ifTrue: [
		^self emit: #ftrunc type: #f64 operands: {self convert: (self lowerExpr: args first) to: #f64} aux: nil].
	"Inline memset(&local, 0, constSize)"
	(name = 'memset' and: [args size = 3 and: [(args at: 2) isConstant and: [(args at: 2) value = 0]]]) ifTrue: [
		| szNode |
		szNode := args at: 3.
		((szNode isKindOf: CRaw) or: [szNode isConstant]) ifTrue: [
			| dst szInst |
			dst := self lowerExpr: (args at: 1).
			szInst := self lowerExpr: szNode.
			(szInst isConstantInt and: [szInst constantValue <= 256]) ifTrue: [
				self emit: #memsetZero type: #void operands: {dst} aux: szInst constantValue.
				^dst]]].
	"POSIX / OpenSSL inline macros"
	name = 'S_ISDIR' ifTrue: [
		| m masked |
		m := self convert: (self lowerExpr: args first) to: #u32.
		masked := self emit: #and type: #u32 operands: {m. self emitConstInt: 16rF000 type: #u32} aux: nil.
		^self emit: #icmp type: #bool operands: {masked. self emitConstInt: 16r4000 type: #u32} aux: #eq].
	name = 'S_ISREG' ifTrue: [
		| m masked |
		m := self convert: (self lowerExpr: args first) to: #u32.
		masked := self emit: #and type: #u32 operands: {m. self emitConstInt: 16rF000 type: #u32} aux: nil.
		^self emit: #icmp type: #bool operands: {masked. self emitConstInt: 16r8000 type: #u32} aux: #eq].
	name = 'WIFEXITED' ifTrue: [
		| s masked |
		s := self convert: (self lowerExpr: args first) to: #i32.
		masked := self emit: #and type: #i32 operands: {s. self emitConstInt: 16r7F type: #i32} aux: nil.
		^self emit: #icmp type: #bool operands: {masked. self emitConstInt: 0 type: #i32} aux: #eq].
	name = 'WEXITSTATUS' ifTrue: [
		| s shifted |
		s := self convert: (self lowerExpr: args first) to: #i32.
		shifted := self emit: #ashr type: #i32 operands: {s. self emitConstInt: 8 type: #i32} aux: nil.
		^self emit: #and type: #i32 operands: {shifted. self emitConstInt: 16rFF type: #i32} aux: nil].
	name = 'WTERMSIG' ifTrue: [
		| s |
		s := self convert: (self lowerExpr: args first) to: #i32.
		^self emit: #and type: #i32 operands: {s. self emitConstInt: 16r7F type: #i32} aux: nil].
	name = 'sigemptyset' ifTrue: [
		| p |
		p := self lowerExpr: args first.
		self emit: #store type: #void operands: {p. self emitConstInt: 0 type: #u32} aux: 0.
		^self emitConstInt: 0 type: #i32].
	name = 'ntohs' ifTrue: [
		| x |
		x := self convert: (self lowerExpr: args first) to: #u16.
		^self emit: #bswap16 type: #u16 operands: {x} aux: nil].
	name = 'SSL_CTX_set_mode' ifTrue: [
		| ctx op |
		ctx := self lowerExpr: (args at: 1).
		op := self convert: (self lowerExpr: (args at: 2)) to: #i64.
		module noteExtern: 'SSL_CTX_ctrl'.
		^self emit: #call type: #i64 operands: {ctx. self emitConstInt: 33 type: #i32. op. self emitConstInt: 0 type: #ptr} aux: {'SSL_CTX_ctrl'. false. 4. #(#ptr #i32 #i64 #ptr). true. false}].
	name = 'SSL_set_tlsext_host_name' ifTrue: [
		| ssl host |
		ssl := self lowerExpr: (args at: 1).
		host := self lowerExpr: (args at: 2).
		module noteExtern: 'SSL_ctrl'.
		^self emit: #call type: #i64 operands: {ssl. self emitConstInt: 55 type: #i32. self emitConstInt: 0 type: #i64. host} aux: {'SSL_ctrl'. false. 4. #(#ptr #i32 #i64 #ptr). true. false}].
	^nil
!
lowerWaylandRequest: name arguments: args
	"The static inline request wrappers of wayland-client-protocol.h, as their wl_proxy_marshal_flags calls; nil for other names."
	| spec proxy version iface vals types |
	spec := #(
		('wl_surface_commit' 6 nil 0 0)
		('wl_surface_set_input_region' 5 nil 0 1)
		('wl_region_destroy' 0 nil 1 0)
		('wl_compositor_create_region' 1 'wl_region_interface' 0 -1)
		('wl_display_get_registry' 1 'wl_registry_interface' 0 -1)
		('wl_display_sync' 0 'wl_callback_interface' 0 -1))
			detect: [:e | e first = name] ifNone: [nil].
	module noteExtern: 'wl_proxy_marshal_flags'.
	proxy := self lowerExpr: args first.
	name = 'wl_registry_bind' ifTrue: [
		"wl_proxy_marshal_flags(registry, WL_REGISTRY_BIND, interface, version, 0, name, interface->name, version, NULL)"
		| regName ifc ver |
		regName := self convert: (self lowerExpr: (args at: 2)) to: #u32.
		ifc := self lowerExpr: (args at: 3).
		ver := self convert: (self lowerExpr: (args at: 4)) to: #u32.
		^self emit: #call type: #ptr
			operands: {proxy. self emitConstInt: 0 type: #u32. ifc. ver. self emitConstInt: 0 type: #u32. regName. self emit: #load type: #ptr operands: {ifc} aux: 0. ver. self emitConstInt: 0 type: #ptr}
			aux: {'wl_proxy_marshal_flags'. true. 5. #(#ptr #u32 #ptr #u32 #u32 #u32 #ptr #u32 #ptr). true. false}].
	spec isNil ifTrue: [^nil].
	module noteExtern: 'wl_proxy_get_version'.
	version := self emit: #call type: #u32 operands: {proxy} aux: {'wl_proxy_get_version'. false. 1. #(#ptr). true. false}.
	iface := (spec at: 3) isNil
		ifTrue: [self emitConstInt: 0 type: #ptr]
		ifFalse: [
			module noteExtern: (spec at: 3).
			self emit: #globalAddr type: #ptr operands: #() aux: (spec at: 3)].
	vals := OrderedCollection withAll: {proxy. self emitConstInt: (spec at: 2) type: #u32. iface. version. self emitConstInt: (spec at: 4) type: #u32}.
	types := OrderedCollection withAll: #(#ptr #u32 #ptr #u32 #u32).
	(spec at: 5) = 1 ifTrue: [vals add: (self lowerExpr: (args at: 2)). types add: #ptr].
	(spec at: 5) = -1 ifTrue: [vals add: (self emitConstInt: 0 type: #ptr). types add: #ptr].
	^self emit: #call type: #ptr operands: vals asArray aux: {'wl_proxy_marshal_flags'. true. 5. types asArray. true. false}
!
lowerDirectCall: calleeName arguments: argNodes returnType: retT noReturn: isNoRet
	| definedFn ext isVar fixedCount expectedTypes vals argTypes callInst |
	definedFn := module functionNamed: calleeName.
	definedFn notNil
		ifTrue: [
			isVar := false.
			fixedCount := definedFn paramTypes size.
			expectedTypes := definedFn paramTypes]
		ifFalse: [
			ext := translator externNamed: calleeName.
			(ext notNil and: [ext kind == #function])
				ifTrue: [
					isVar := ext type isVariadic.
					fixedCount := ext type parameterTypes size.
					expectedTypes := ext type parameterTypes collect: [:pt | LTCType fromCType: pt]]
				ifFalse: [
					isVar := false.
					fixedCount := argNodes size.
					expectedTypes := nil].
			module noteExtern: calleeName].
	vals := OrderedCollection new: argNodes size.
	argTypes := OrderedCollection new: argNodes size.
	argNodes doWithIndex: [:an :i |
		| v t |
		v := self lowerExpr: an.
		(expectedTypes notNil and: [i <= expectedTypes size])
			ifTrue: [
				t := expectedTypes at: i.
				v := self convert: v to: t]
			ifFalse: [
				"Variadic argument promotion (C rules: float -> double, int < 32 -> int32)"
				t := v type.
				t == #f32 ifTrue: [t := #f64. v := self convert: v to: #f64].
				((LTCType isInteger: t) and: [(LTCType byteSize: t) < 4]) ifTrue: [
					t := (LTCType isSigned: t) ifTrue: [#i32] ifFalse: [#u32].
					v := self convert: v to: t]].
		vals add: v.
		argTypes add: t].
	callInst := self emit: #call type: retT operands: vals asArray aux: {calleeName. isVar. fixedCount. argTypes asArray. definedFn isNil. isNoRet}.
	isNoRet ifTrue: [self emit: #unreachable type: #void operands: #() aux: nil].
	^callInst
!
lowerIndirectCall: fnExpr arguments: argNodes returnType: retT noReturn: isNoRet
	| fnPtr ft expectedTypes vals argTypes callInst |
	fnPtr := self lowerExpr: fnExpr.
	ft := fnExpr type.
	ft isConst ifTrue: [ft := ft base].
	ft isPointer ifTrue: [ft := ft target].
	expectedTypes := ft isFunction
		ifTrue: [ft parameterTypes collect: [:pt | LTCType fromCType: pt]]
		ifFalse: [nil].
	vals := OrderedCollection new: argNodes size + 1.
	vals add: fnPtr.
	argTypes := OrderedCollection new: argNodes size.
	argNodes doWithIndex: [:an :i |
		| v t |
		v := self lowerExpr: an.
		(expectedTypes notNil and: [i <= expectedTypes size])
			ifTrue: [
				t := expectedTypes at: i.
				v := self convert: v to: t]
			ifFalse: [t := v type].
		vals add: v.
		argTypes add: t].
	callInst := self emit: #callIndirect type: retT operands: vals asArray aux: {argTypes asArray. isNoRet}.
	isNoRet ifTrue: [self emit: #unreachable type: #void operands: #() aux: nil].
	^callInst
! !

!LTCBuilder methodsFor: 'approved FFI'!
buildApprovedFFIDispatch: fn tFunction: aTFunction
	"Lower an <approvedFFIDispatch> lookup function and its trace witness functions directly into IR."
	| owner rows entry pName pSig pOut |
	owner := aTFunction module name.
	rows := (translator approvedFFI ifNil: [#()]) select: [:r |
		r owner = owner and: [includeTestExports or: [r testOnly not]]].
	"First build each row's trace witness function."
	rows do: [:row | self buildApprovedFFITraceWitness: row].
	"Now build the lookup function."
	function := fn.
	entry := function newBlock: 'entry'.
	currentBlock := entry.
	pName := self emit: #param type: #ptr operands: #() aux: 1.
	pSig := self emit: #param type: #u64 operands: #() aux: 2.
	pOut := self emit: #param type: #ptr operands: #() aux: 3.
	function params add: pName; add: pSig; add: pOut.
	rows do: [:row |
		| sigMatch nextB nameCheckB hitB nameStr cmpRes nameMatch fnAddr envStr envVal envNonNull checkTraceB setTraceB retB oneStr cmpTrace isOne |
		nextB := function newBlock: 'ffi_next'.
		nameCheckB := function newBlock: 'ffi_name'.
		hitB := function newBlock: 'ffi_hit'.
		sigMatch := self emit: #icmp type: #bool operands: {pSig. self emitConstInt: row signature type: #u64} aux: #eq.
		(row signature bitAnd: 15) = 12 ifTrue: [
			| altMatch |
			altMatch := self emit: #icmp type: #bool operands: {pSig. self emitConstInt: row signature - 9 type: #u64} aux: #eq.
			sigMatch := self emit: #or type: #bool operands: {sigMatch. altMatch} aux: nil].
		self emitCbr: sigMatch true: nameCheckB false: nextB hint: nil.
		currentBlock := nameCheckB.
		nameStr := self emit: #stringAddr type: #ptr operands: #() aux: (module internString: row name).
		module noteExtern: 'strcmp'.
		cmpRes := self emit: #call type: #i32 operands: {pName. nameStr} aux: {'strcmp'. false. 2. #(#ptr #ptr). true. false}.
		nameMatch := self emit: #icmp type: #bool operands: {cmpRes. self emitConstInt: 0 type: #i32} aux: #eq.
		self emitCbr: nameMatch true: hitB false: nextB hint: nil.
		currentBlock := hitB.
		fnAddr := self emit: #funcAddr type: #ptr operands: #() aux: row native cName.
		self emit: #store type: #void operands: {pOut. fnAddr} aux: 0.
		"Check SAMALTAK_FFI_NATIVE_TRACE=1"
		envStr := self emit: #stringAddr type: #ptr operands: #() aux: (module internString: 'SAMALTAK_FFI_NATIVE_TRACE').
		module noteExtern: 'getenv'.
		envVal := self emit: #call type: #ptr operands: {envStr} aux: {'getenv'. false. 1. #(#ptr). true. false}.
		envNonNull := self emit: #icmp type: #bool operands: {envVal. self emitConstInt: 0 type: #ptr} aux: #ne.
		checkTraceB := function newBlock: 'ffi_trace_chk'.
		setTraceB := function newBlock: 'ffi_trace_set'.
		retB := function newBlock: 'ffi_ret'.
		self emitCbr: envNonNull true: checkTraceB false: retB hint: #unlikely.
		currentBlock := checkTraceB.
		oneStr := self emit: #stringAddr type: #ptr operands: #() aux: (module internString: '1').
		cmpTrace := self emit: #call type: #i32 operands: {envVal. oneStr} aux: {'strcmp'. false. 2. #(#ptr #ptr). true. false}.
		isOne := self emit: #icmp type: #bool operands: {cmpTrace. self emitConstInt: 0 type: #i32} aux: #eq.
		self emitCbr: isOne true: setTraceB false: retB hint: nil.
		currentBlock := setTraceB.
		self emit: #store type: #void operands: {pOut. self emit: #funcAddr type: #ptr operands: #() aux: row traceName} aux: 0.
		self emitBr: retB.
		currentBlock := retB.
		self emit: #ret type: #void operands: {self emitConstInt: row id type: #i32} aux: nil.
		currentBlock := nextB].
	self emit: #ret type: #void operands: {self emitConstInt: 0 type: #i32} aux: nil.
	function rebuildCFGEdges
!
buildApprovedFFITraceWitness: row
	| native ft retT pTypes fn entry args stderrAddr stderrVal msgStr res |
	native := row native.
	ft := native functionType.
	retT := LTCType fromCType: ft returnType.
	pTypes := ft parameterTypes collect: [:pt | LTCType fromCType: pt].
	fn := LTCFunction module: module name: row traceName returnType: retT paramTypes: pTypes.
	fn isStatic: true.
	module addFunction: fn.
	function := fn.
	entry := function newBlock: 'entry'.
	currentBlock := entry.
	args := OrderedCollection new: pTypes size.
	pTypes doWithIndex: [:pt :i |
		| p |
		p := self emit: #param type: pt operands: #() aux: i.
		function params add: p.
		args add: p].
	module noteExtern: 'stderr'.
	module noteExtern: 'fprintf'.
	stderrAddr := self emit: #globalAddr type: #ptr operands: #() aux: 'stderr'.
	stderrVal := self emit: #load type: #ptr operands: {stderrAddr} aux: 0.
	msgStr := self emit: #stringAddr type: #ptr operands: #() aux: (module internString: (String with: Character lf) , 'ffi-native-entry ' , row id printString , (String with: Character lf)).
	self emit: #call type: #i32 operands: {stderrVal. msgStr} aux: {'fprintf'. true. 2. #(#ptr #ptr). true. false}.
	res := self emit: #call type: retT operands: args asArray aux: {native cName. false. pTypes size. pTypes asArray. false. false}.
	retT == #void
		ifTrue: [self emit: #ret type: #void operands: #() aux: nil]
		ifFalse: [self emit: #ret type: #void operands: {res} aux: nil].
	function rebuildCFGEdges
! !
