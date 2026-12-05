Object subclass: #LTCVReg
	instanceVariableNames: 'id regClass is64 physReg fixedReg spillSlot rematInfo hint callerSavedAcrossCall'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCVReg comment: 'I represent a virtual (id > 0) or pre-colored physical (id <= 0) register in ARM64 Machine IR.'!

Object subclass: #LTCMInst
	instanceVariableNames: 'op defs uses imm aux clobbersCall'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCMInst comment: 'I represent a single ARM64 Machine IR instruction (or pseudo-instruction such as #parCopy, #ldrStack, #strStack, #leaStack, #ldrArgStack).'!

Object subclass: #LTCMBlock
	instanceVariableNames: 'id name irBlock instructions predecessors successors loopDepth isCold execCount codeOffset'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCMBlock comment: 'I represent a machine basic block in ARM64 Machine IR.'!

Object subclass: #LTCMFunction
	instanceVariableNames: 'irFunction blocks vregs nextVRegId outgoingArgBytes frameSize savedGPRs savedFPRs physRegs'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCMFunction comment: 'I hold the lowered ARM64 Machine IR for an LTCFunction.'!

Object subclass: #LTCArm64Lower
	instanceVariableNames: 'module abi irFn mFn blockMap instVRegMap curMBlock physGPRs physFPRs useCounts nonCbrUsers'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCArm64Lower comment: 'I lower an optimized SSA LTCFunction to ARM64 Machine IR (LTCMFunction) with addressing-mode fusion, branch fusion, Darwin ARM64 calling conventions, dense switch jump tables, and ARM64 intrinsics.'!

!LTCVReg class methodsFor: 'instance creation'!
id: anInteger regClass: classSym is64: aBool
	^self basicNew setId: anInteger regClass: classSym is64: aBool
!
physical: physNum regClass: classSym is64: aBool
	^self basicNew setPhysical: physNum regClass: classSym is64: aBool
! !

!LTCVReg methodsFor: 'initialization'!
setId: anInteger regClass: classSym is64: aBool
	id := anInteger.
	regClass := classSym.
	is64 := aBool.
	callerSavedAcrossCall := false
!
setPhysical: physNum regClass: classSym is64: aBool
	id := 0 - physNum.
	regClass := classSym.
	is64 := aBool.
	physReg := physNum.
	fixedReg := physNum.
	callerSavedAcrossCall := false
! !

!LTCVReg methodsFor: 'accessing'!
id
	^id
!
isVirtual
	^id > 0
!
isPhysical
	^id <= 0
!
regClass
	^regClass
!
isFPR
	^regClass == #fpr
!
isGPR
	^regClass == #gpr
!
is64
	^is64
!
physReg
	^physReg
!
physReg: anInteger
	physReg := anInteger
!
fixedReg
	^fixedReg
!
fixedReg: anInteger
	fixedReg := anInteger
!
spillSlot
	^spillSlot
!
spillSlot: anInteger
	spillSlot := anInteger
!
rematInfo
	^rematInfo
!
rematInfo: anArray
	rematInfo := anArray
!
hint
	^hint
!
hint: aVRegOrInt
	hint := aVRegOrInt
!
callerSavedAcrossCall
	^callerSavedAcrossCall
!
callerSavedAcrossCall: aBoolean
	callerSavedAcrossCall := aBoolean
!
printOn: aStream
	self isPhysical
		ifTrue: [
			regClass == #fpr
				ifTrue: [aStream nextPut: $d; print: physReg - 32]
				ifFalse: [aStream nextPut: $x; print: physReg]]
		ifFalse: [
			aStream nextPut: $v; print: id.
			physReg notNil ifTrue: [
				aStream nextPut: $(.
				regClass == #fpr
					ifTrue: [aStream nextPut: $d; print: physReg - 32]
					ifFalse: [aStream nextPut: $x; print: physReg].
				aStream nextPut: $)]]
! !

!LTCMInst class methodsFor: 'instance creation'!
op: opSym defs: defArr uses: useArr imm: immVal aux: auxVal
	^self basicNew setOp: opSym defs: defArr uses: useArr imm: immVal aux: auxVal
! !

!LTCMInst methodsFor: 'initialization'!
setOp: opSym defs: defArr uses: useArr imm: immVal aux: auxVal
	op := opSym.
	defs := defArr.
	uses := useArr.
	imm := immVal.
	aux := auxVal.
	clobbersCall := false
! !

!LTCMInst methodsFor: 'accessing'!
op
	^op
!
op: aSymbol
	op := aSymbol
!
defs
	^defs
!
defs: anArray
	defs := anArray
!
uses
	^uses
!
uses: anArray
	uses := anArray
!
imm
	^imm
!
imm: anObject
	imm := anObject
!
aux
	^aux
!
aux: anObject
	aux := anObject
!
clobbersCall
	^clobbersCall
!
clobbersCall: aBoolean
	clobbersCall := aBoolean
!
isBranch
	^op == #b or: [op == #bcond or: [op == #cbz or: [op == #cbnz or: [op == #tbz or: [op == #tbnz or: [op == #br or: [op == #ret or: [op == #tailCall]]]]]]]]
!
printOn: aStream
	aStream nextPutAll: op.
	defs notEmpty ifTrue: [aStream nextPutAll: ' d='; print: defs].
	uses notEmpty ifTrue: [aStream nextPutAll: ' u='; print: uses].
	imm notNil ifTrue: [aStream nextPutAll: ' imm='; print: imm].
	aux notNil ifTrue: [aStream nextPutAll: ' aux='; print: aux]
! !

!LTCMBlock class methodsFor: 'instance creation'!
id: anInteger name: aString irBlock: anLTCBlock
	^self basicNew setId: anInteger name: aString irBlock: anLTCBlock
! !

!LTCMBlock methodsFor: 'initialization'!
setId: anInteger name: aString irBlock: anLTCBlock
	id := anInteger.
	name := aString.
	irBlock := anLTCBlock.
	instructions := OrderedCollection new.
	predecessors := OrderedCollection new.
	successors := OrderedCollection new.
	loopDepth := anLTCBlock notNil ifTrue: [anLTCBlock loopDepth] ifFalse: [0].
	isCold := anLTCBlock notNil ifTrue: [anLTCBlock isCold] ifFalse: [false].
	execCount := anLTCBlock notNil ifTrue: [anLTCBlock execCount] ifFalse: [nil].
	codeOffset := 0
! !

!LTCMBlock methodsFor: 'accessing'!
id
	^id
!
name
	^name
!
irBlock
	^irBlock
!
instructions
	^instructions
!
instructions: aCollection
	instructions := aCollection
!
predecessors
	^predecessors
!
successors
	^successors
!
loopDepth
	^loopDepth
!
loopDepth: anInteger
	loopDepth := anInteger
!
isCold
	^isCold
!
isCold: aBoolean
	isCold := aBoolean
!
execCount
	^execCount
!
execCount: anInteger
	execCount := anInteger
!
codeOffset
	^codeOffset
!
codeOffset: anInteger
	codeOffset := anInteger
!
addInst: anLTCMInst
	instructions add: anLTCMInst.
	^anLTCMInst
!
clearEdges
	predecessors := OrderedCollection new.
	successors := OrderedCollection new
!
printOn: aStream
	aStream nextPutAll: 'MB'; print: id; nextPut: $(; nextPutAll: name; nextPut: $)
! !

!LTCMFunction class methodsFor: 'instance creation'!
irFunction: anLTCFunction
	^self new setIRFunction: anLTCFunction
! !

!LTCMFunction methodsFor: 'initialization'!
setIRFunction: anLTCFunction
	irFunction := anLTCFunction.
	blocks := OrderedCollection new.
	vregs := OrderedCollection new.
	nextVRegId := 0.
	outgoingArgBytes := 0.
	frameSize := 0.
	savedGPRs := #().
	savedFPRs := #()
! !

!LTCMFunction methodsFor: 'accessing'!
irFunction
	^irFunction
!
name
	^irFunction name
!
blocks
	^blocks
!
blocks: aCollection
	blocks := aCollection
!
vregs
	^vregs
!
newVReg: regClass is64: aBool
	| vr |
	nextVRegId := nextVRegId + 1.
	vr := LTCVReg id: nextVRegId regClass: regClass is64: aBool.
	vregs add: vr.
	^vr
!
newBlock: aName irBlock: anIRBlock
	| mb |
	mb := LTCMBlock id: blocks size + 1 name: aName irBlock: anIRBlock.
	blocks add: mb.
	^mb
!
outgoingArgBytes
	^outgoingArgBytes
!
outgoingArgBytes: anInteger
	outgoingArgBytes := anInteger max: outgoingArgBytes
!
frameSize
	^frameSize
!
frameSize: anInteger
	frameSize := anInteger
!
savedGPRs
	^savedGPRs
!
savedGPRs: anArray
	savedGPRs := anArray
!
savedFPRs
	^savedFPRs
!
savedFPRs: anArray
	savedFPRs := anArray
!
physRegs
	^physRegs
!
physRegs: anArray
	physRegs := anArray
!
rebuildCFGEdges
	| bCount |
	blocks do: [:b | b clearEdges].
	bCount := blocks size.
	1 to: bCount do: [:i |
		| b fallthrough hasUncond |
		b := blocks at: i.
		fallthrough := i < bCount ifTrue: [blocks at: i + 1] ifFalse: [nil].
		hasUncond := false.
		b instructions do: [:inst |
			| op |
			op := inst op.
			(op == #b or: [op == #bcond or: [op == #cbz or: [op == #cbnz or: [op == #tbz or: [op == #tbnz]]]]]) ifTrue: [
				| t |
				t := inst aux.
				(t isKindOf: LTCMBlock) ifTrue: [
					(b successors identityIncludes: t) ifFalse: [b successors add: t].
					(t predecessors identityIncludes: b) ifFalse: [t predecessors add: b]].
				op == #b ifTrue: [hasUncond := true]].
			op == #br ifTrue: [
				| jt |
				jt := inst aux.
				(jt isKindOf: LTCJumpTable) ifTrue: [
					jt targetBlocks do: [:t |
						(b successors identityIncludes: t) ifFalse: [b successors add: t].
						(t predecessors identityIncludes: b) ifFalse: [t predecessors add: b]]].
				hasUncond := true].
			(op == #ret or: [op == #tailCall or: [op == #brk]]) ifTrue: [hasUncond := true]].
		(hasUncond not and: [fallthrough notNil]) ifTrue: [
			(b successors identityIncludes: fallthrough) ifFalse: [b successors add: fallthrough].
			(fallthrough predecessors identityIncludes: b) ifFalse: [fallthrough predecessors add: b]]]
! !

!LTCArm64Lower class methodsFor: 'lowering'!
lowerFunction: anLTCFunction module: anLTCModule
	^self new lowerFunction: anLTCFunction module: anLTCModule
!
encodeLogicalImm: aValue is64: is64
	"Encode an ARM64 bitmask immediate as {N. immr. imms}, or return nil if not encodable."
	| size mask val rot ones elemSize immr imms nBit |
	size := is64 ifTrue: [64] ifFalse: [32].
	mask := (1 bitShift: size) - 1.
	val := aValue bitAnd: mask.
	(val = 0 or: [val = mask]) ifTrue: [^nil].
	"Find smallest repeating element size e in 2, 4, 8, 16, 32, 64."
	elemSize := size.
	[elemSize > 2] whileTrue: [
		| half halfMask lo hi |
		half := elemSize // 2.
		halfMask := (1 bitShift: half) - 1.
		lo := val bitAnd: halfMask.
		hi := (val bitShift: half negated) bitAnd: halfMask.
		lo = hi
			ifTrue: [
				elemSize := half.
				val := lo]
			ifFalse: [elemSize := 0 - elemSize]].
	elemSize < 0 ifTrue: [elemSize := 0 - elemSize].
	"Now val is an elemSize-bit pattern. Check if it is a single rotated run of 1s."
	mask := (1 bitShift: elemSize) - 1.
	"Find a rotation that puts all 1s at the LSB (bit 0 = 1, bit elemSize-1 = 0)."
	rot := 0.
	[rot < elemSize and: [((val bitAnd: 1) = 1 and: [(val bitShift: 1 - elemSize) = 0]) not]] whileTrue: [
		"Rotate right by 1 within elemSize bits."
		val := (val bitShift: -1) bitOr: ((val bitAnd: 1) bitShift: elemSize - 1).
		rot := rot + 1].
	rot = elemSize ifTrue: [^nil].
	"Count contiguous 1s from LSB."
	ones := 0.
	[((val bitShift: ones negated) bitAnd: 1) = 1] whileTrue: [ones := ones + 1].
	"Verify remaining bits are all 0."
	(val bitShift: ones negated) ~= 0 ifTrue: [^nil].
	"Compute N, immr, imms: we rotated right by rot to normalize, so to reconstruct val we rotate left by rot = rotate right by (elemSize - rot) mod elemSize."
	immr := (elemSize - rot) \\ elemSize.
	nBit := elemSize = 64 ifTrue: [1] ifFalse: [0].
	imms := (((elemSize * 2) negated bitAnd: 63) bitOr: (ones - 1)) bitAnd: 63.
	^{nBit. immr. imms}
! !

!LTCArm64Lower methodsFor: 'initialization'!
initPhysRegs
	physGPRs := (0 to: 31) collect: [:r | LTCVReg physical: r regClass: #gpr is64: true].
	physFPRs := (0 to: 31) collect: [:r | LTCVReg physical: r + 32 regClass: #fpr is64: true]
!
gpr: r
	^physGPRs at: r + 1
!
fpr: r
	^physFPRs at: r + 1
! !

!LTCArm64Lower methodsFor: 'lowering function'!
lowerFunction: anLTCFunction module: anLTCModule
	| allPhys |
	module := anLTCModule.
	abi := module abi.
	irFn := anLTCFunction.
	self initPhysRegs.
	mFn := LTCMFunction irFunction: irFn.
	allPhys := Array new: 64.
	0 to: 31 do: [:r | allPhys at: r + 1 put: (physGPRs at: r + 1)].
	0 to: 31 do: [:r | allPhys at: r + 33 put: (physFPRs at: r + 1)].
	mFn physRegs: allPhys.
	irFn blocks isEmpty ifTrue: [^mFn].
	"Compute single-use counts for instruction fusion (e.g. cmp+cbr, mul+add, shift+load)."
	self computeUseCounts.
	"Create one LTCMBlock per LTCBlock in the exact layout order."
	blockMap := IdentityDictionary new: irFn blocks size * 2.
	irFn blocks do: [:ib |
		blockMap at: ib put: (mFn newBlock: ib name irBlock: ib)].
	"Update jumpTables to also map to LTCMBlocks."
	irFn jumpTables do: [:jt |
		jt targetBlocks: (jt targetBlocks collect: [:ib | blockMap at: ib])].
	"Pre-allocate VRegs for all phis so forward references resolve immediately."
	instVRegMap := IdentityDictionary new: irFn instructionCount + 32.
	irFn blocks do: [:ib |
		ib phis do: [:phi |
			self vregFor: phi]].
	"Lower incoming parameters in entry block."
	curMBlock := blockMap at: irFn entryBlock.
	self lowerParams.
	"Lower every block."
	1 to: irFn blocks size do: [:bi |
		| ib nextIB |
		ib := irFn blocks at: bi.
		nextIB := bi < irFn blocks size ifTrue: [irFn blocks at: bi + 1] ifFalse: [nil].
		curMBlock := blockMap at: ib.
		self lowerBlock: ib fallthrough: nextIB].
	"Lower SSA phis onto predecessor edges (splitting critical edges when needed)."
	self lowerPhis.
	"Remove dead Machine IR instructions left behind by addressing-mode, MADD, and branch fusion."
	self eliminateDeadMachineInsts.
	mFn rebuildCFGEdges.
	irFn machineBlocks: mFn.
	^mFn
!
computeUseCounts
	useCounts := IdentityDictionary new.
	nonCbrUsers := IdentitySet new.
	irFn blocks do: [:b |
		b phis do: [:phi |
			phi operands do: [:o |
				| r |
				r := o resolve.
				useCounts at: r put: (useCounts at: r ifAbsent: [0]) + 1.
				nonCbrUsers add: r]].
		b instructions do: [:inst |
			| isCbr |
			isCbr := inst op == #cbr.
			inst operands do: [:o |
				| r |
				r := o resolve.
				useCounts at: r put: (useCounts at: r ifAbsent: [0]) + 1.
				isCbr ifFalse: [nonCbrUsers add: r]]]]
!
useCountOf: anIRInst
	^useCounts at: anIRInst resolve ifAbsent: [0]
!
vregFor: anIRInst
	| r |
	r := anIRInst resolve.
	^instVRegMap at: r ifAbsentPut: [
		| t cls |
		t := r type.
		cls := (LTCType isFloat: t) ifTrue: [#fpr] ifFalse: [#gpr].
		mFn newVReg: cls is64: (LTCType is64Bit: t)]
!
emit: opSym defs: defs uses: uses imm: immVal aux: auxVal
	^curMBlock addInst: (LTCMInst op: opSym defs: defs uses: uses imm: immVal aux: auxVal)
!
emitCall: opSym defs: defs uses: uses imm: immVal aux: auxVal
	| inst |
	inst := LTCMInst op: opSym defs: defs uses: uses imm: immVal aux: auxVal.
	inst clobbersCall: true.
	^curMBlock addInst: inst
!
lowerParams
	| ngrn nsrn stackOff |
	ngrn := 0.
	nsrn := 0.
	stackOff := 0.
	irFn params do: [:p |
		| pt vr |
		pt := p type.
		vr := self vregFor: p.
		(LTCType isFloat: pt)
			ifTrue: [
				nsrn < 8
					ifTrue: [
						| preg |
						preg := self fpr: nsrn.
						vr hint: nsrn + 32.
						self emit: #fmov defs: {vr} uses: {preg} imm: nil aux: (pt == #f64 ifTrue: [#d] ifFalse: [#s]).
						nsrn := nsrn + 1]
					ifFalse: [
						| sz |
						sz := LTCType byteSize: pt.
						stackOff := (stackOff + sz - 1) bitAnd: (sz - 1) bitInvert.
						self emit: #ldrArgStack defs: {vr} uses: #() imm: stackOff aux: pt.
						stackOff := stackOff + sz]]
			ifFalse: [
				ngrn < 8
					ifTrue: [
						| preg |
						preg := self gpr: ngrn.
						vr hint: ngrn.
						self emit: #mov defs: {vr} uses: {preg} imm: nil aux: #x.
						ngrn := ngrn + 1]
					ifFalse: [
						| sz |
						sz := LTCType byteSize: pt.
						stackOff := (stackOff + sz - 1) bitAnd: (sz - 1) bitInvert.
						self emit: #ldrArgStack defs: {vr} uses: #() imm: stackOff aux: pt.
						stackOff := stackOff + sz]]]
! !

!LTCArm64Lower methodsFor: 'lowering blocks and instructions'!
lowerBlock: irBlock fallthrough: nextIRBlock
	| insts n |
	insts := irBlock instructions.
	n := insts size.
	1 to: n do: [:i |
		| inst |
		inst := insts at: i.
		inst op == #param ifFalse: [
			"Skip instructions that were fused into their sole user in this block."
			(self shouldSkipFused: inst atIndex: i in: insts) ifFalse: [
				self lowerInst: inst fallthrough: nextIRBlock]]]
!
shouldSkipFused: inst atIndex: idx in: insts
	"Skip materializing icmp/fcmp when all its users are cbr instructions (lowerCbr: always fuses them directly)."
	| op |
	op := inst op.
	(op == #icmp or: [op == #fcmp]) ifTrue: [
		^(nonCbrUsers includes: inst) not].
	"If inst is #constInt, materialize lazily via ensureValue: when needed."
	op == #constInt ifTrue: [^true].
	^false
!
ensureValue: anIRInst
	"Return an LTCVReg holding anIRInst's value, materializing #constInt on demand."
	| r |
	r := anIRInst resolve.
	r op == #constInt ifTrue: [
		^self materializeIntConst: r constantValue type: r type].
	^self vregFor: r
!
materializeIntConst: aVal type: irType
	| is64 vr mask u |
	is64 := LTCType is64Bit: irType.
	vr := mFn newVReg: #gpr is64: is64.
	mask := is64 ifTrue: [16rFFFFFFFFFFFFFFFF] ifFalse: [16rFFFFFFFF].
	u := aVal bitAnd: mask.
	vr rematInfo: {#constInt. u. is64}.
	self emitLoadIntConst: u into: vr is64: is64.
	^vr
!
emitLoadIntConst: u into: dst is64: is64
	| wSym mask inv first |
	wSym := is64 ifTrue: [#x] ifFalse: [#w].
	"1. Single MOVZ (fits in one 16-bit shifted chunk)."
	(u >= 0 and: [u <= 16rFFFF]) ifTrue: [
		self emit: #movz defs: {dst} uses: #() imm: u aux: {wSym. 0}.
		^self].
	((u bitAnd: 16rFFFF) = 0 and: [u <= 16rFFFFFFFF]) ifTrue: [
		self emit: #movz defs: {dst} uses: #() imm: (u bitShift: -16) aux: {wSym. 16}.
		^self].
	"2. Single MOVN (~u fits in 16-bit)."
	mask := is64 ifTrue: [16rFFFFFFFFFFFFFFFF] ifFalse: [16rFFFFFFFF].
	inv := u bitXor: mask.
	(inv <= 16rFFFF) ifTrue: [
		self emit: #movn defs: {dst} uses: #() imm: inv aux: {wSym. 0}.
		^self].
	"3. Single ORR with XZR/WZR if bitmask immediate."
	(self class encodeLogicalImm: u is64: is64) ifNotNil: [:enc |
		self emit: #orrImm defs: {dst} uses: {self gpr: 31} imm: enc aux: wSym.
		^self].
	"4. General MOVZ + MOVK sequence (2-4 instructions)."
	first := true.
	0 to: (is64 ifTrue: [48] ifFalse: [16]) by: 16 do: [:sh |
		| chunk |
		chunk := (u bitShift: sh negated) bitAnd: 16rFFFF.
		chunk ~= 0 ifTrue: [
			first
				ifTrue: [
					self emit: #movz defs: {dst} uses: #() imm: chunk aux: {wSym. sh}.
					first := false]
				ifFalse: [
					self emit: #movk defs: {dst} uses: {dst} imm: chunk aux: {wSym. sh}]]].
	first ifTrue: [
		self emit: #movz defs: {dst} uses: #() imm: 0 aux: {wSym. 0}]
!
lowerInst: inst fallthrough: nextIRBlock
	| op |
	op := inst op.
	op == #constInt ifTrue: [^self].
	op == #constFloat ifTrue: [^self lowerConstFloat: inst].
	op == #globalAddr ifTrue: [^self lowerGlobalAddr: inst].
	op == #stringAddr ifTrue: [^self lowerStringAddr: inst].
	op == #allocaAddr ifTrue: [^self lowerAllocaAddr: inst].
	op == #funcAddr ifTrue: [^self lowerFuncAddr: inst].
	op == #jumpTableAddr ifTrue: [^self lowerJumpTableAddr: inst].
	op == #readPinned ifTrue: [^self lowerReadPinned: inst].
	op == #writePinned ifTrue: [^self lowerWritePinned: inst].
	op == #load ifTrue: [^self lowerLoad: inst].
	op == #store ifTrue: [^self lowerStore: inst].
	op == #atomicLoad ifTrue: [^self lowerAtomicLoad: inst].
	op == #atomicStore ifTrue: [^self lowerAtomicStore: inst].
	op == #atomicXchg ifTrue: [^self lowerAtomicXchg: inst].
	op == #memBarrier ifTrue: [self emit: #dmb defs: #() uses: #() imm: 11 aux: nil. ^self].
	op == #cycleCounter ifTrue: [self emit: #mrsCntvct defs: {self vregFor: inst} uses: #() imm: nil aux: nil. ^self].
	op == #memsetZero ifTrue: [^self lowerMemsetZero: inst].
	op == #memcpy ifTrue: [^self lowerMemcpy: inst].
	op == #fillWords ifTrue: [^self lowerFillWords: inst].
	(#(#add #sub #mul #sdiv #udiv #srem #urem #and #or #xor #shl #lshr #ashr) includes: op) ifTrue: [^self lowerIntBinary: inst].
	(#(#neg #not) includes: op) ifTrue: [^self lowerIntUnary: inst].
	(#(#fadd #fsub #fmul #fdiv) includes: op) ifTrue: [^self lowerFloatBinary: inst].
	(#(#fneg #fabs #fsqrt #ftrunc) includes: op) ifTrue: [^self lowerFloatUnary: inst].
	(#(#zext #sext #trunc #bitcast #sitofp #uitofp #fptosi #fptoui #fpext #fptrunc) includes: op) ifTrue: [^self lowerCast: inst].
	op == #icmp ifTrue: [^self lowerICmpValue: inst].
	op == #fcmp ifTrue: [^self lowerFCmpValue: inst].
	op == #ctz32 ifTrue: [^self lowerCtz: inst is64: false].
	op == #ctz64 ifTrue: [^self lowerCtz: inst is64: true].
	op == #bswap16 ifTrue: [^self lowerBswap16: inst].
	(#(#addOverflow #subOverflow #mulOverflow) includes: op) ifTrue: [^self lowerOverflowOp: inst].
	op == #mul64 ifTrue: [^self lowerMul64: inst].
	op == #div128 ifTrue: [^self lowerDiv128: inst].
	op == #extractSecond ifTrue: [^self lowerExtractSecond: inst].
	op == #call ifTrue: [^self lowerDirectCall: inst].
	op == #callIndirect ifTrue: [^self lowerIndirectCall: inst].
	op == #br ifTrue: [^self lowerBr: inst fallthrough: nextIRBlock].
	op == #cbr ifTrue: [^self lowerCbr: inst fallthrough: nextIRBlock].
	op == #switch ifTrue: [^self lowerSwitch: inst fallthrough: nextIRBlock].
	op == #computedGoto ifTrue: [^self lowerComputedGoto: inst].
	op == #ret ifTrue: [^self lowerRet: inst].
	op == #unreachable ifTrue: [self emit: #brk defs: #() uses: #() imm: 1 aux: nil. ^self].
	op == #copy ifTrue: [
		| src dst |
		src := self ensureValue: inst operands first.
		dst := self vregFor: inst.
		self emitCopyFrom: src to: dst type: inst type.
		^self].
	self error: 'unhandled IR op in LTCArm64Lower: ' , op asString
! !

!LTCArm64Lower methodsFor: 'lowering addresses and constants'!
emitCopyFrom: src to: dst type: irType
	(LTCType isFloat: irType)
		ifTrue: [self emit: #fmov defs: {dst} uses: {src} imm: nil aux: (irType == #f64 ifTrue: [#d] ifFalse: [#s])]
		ifFalse: [self emit: #mov defs: {dst} uses: {src} imm: nil aux: ((LTCType is64Bit: irType) ifTrue: [#x] ifFalse: [#w])]
!
lowerConstFloat: inst
	| dst val bits tmp |
	dst := self vregFor: inst.
	val := inst aux asFloat.
	inst type == #f64
		ifTrue: [
			| ba |
			ba := ByteArray new: 8.
			ba float64At: 1 put: val.
			bits := (ba uint32At: 1) + ((ba uint32At: 5) bitShift: 32).
			bits = 0
				ifTrue: [self emit: #fmovFromGpr defs: {dst} uses: {self gpr: 31} imm: nil aux: #d]
				ifFalse: [
					tmp := mFn newVReg: #gpr is64: true.
					self emitLoadIntConst: bits into: tmp is64: true.
					self emit: #fmovFromGpr defs: {dst} uses: {tmp} imm: nil aux: #d]]
		ifFalse: [
			| ba |
			ba := ByteArray new: 4.
			ba float32At: 1 put: val.
			bits := ba uint32At: 1.
			bits = 0
				ifTrue: [self emit: #fmovFromGpr defs: {dst} uses: {self gpr: 31} imm: nil aux: #s]
				ifFalse: [
					tmp := mFn newVReg: #gpr is64: false.
					self emitLoadIntConst: bits into: tmp is64: false.
					self emit: #fmovFromGpr defs: {dst} uses: {tmp} imm: nil aux: #s]]
!
lowerGlobalAddr: inst
	| dst aux isExt symName |
	dst := self vregFor: inst.
	aux := inst aux.
	(aux isKindOf: LTCGlobal)
		ifTrue: [
			symName := abi mangleSymbol: aux name.
			isExt := false]
		ifFalse: [
			symName := abi mangleSymbol: aux.
			isExt := (module isDefinedGlobal: aux) not].
	dst rematInfo: {#globalAddr. symName. isExt}.
	self emitSymbolAddr: symName isExtern: isExt into: dst
!
lowerStringAddr: inst
	| dst symName |
	dst := self vregFor: inst.
	symName := 'L_.str.' , inst aux printString.
	dst rematInfo: {#globalAddr. symName. false}.
	self emitSymbolAddr: symName isExtern: false into: dst
!
lowerFuncAddr: inst
	| dst rawName symName isExt |
	dst := self vregFor: inst.
	rawName := inst aux.
	symName := abi mangleSymbol: rawName.
	isExt := (module isDefinedFunction: rawName) not.
	dst rematInfo: {#globalAddr. symName. isExt}.
	self emitSymbolAddr: symName isExtern: isExt into: dst
!
lowerJumpTableAddr: inst
	| dst jt symName |
	dst := self vregFor: inst.
	jt := inst aux.
	symName := 'L_.jt.' , irFn name , '.' , jt id printString.
	dst rematInfo: {#globalAddr. symName. false}.
	self emitSymbolAddr: symName isExtern: false into: dst
!
lowerAllocaAddr: inst
	| dst |
	dst := self vregFor: inst.
	dst rematInfo: {#allocaAddr. inst aux}.
	self emit: #leaStack defs: {dst} uses: #() imm: 0 aux: inst aux
!
emitSymbolAddr: symName isExtern: isExt into: dst
	isExt
		ifTrue: [
			self emit: #adrpGot defs: {dst} uses: #() imm: 0 aux: symName.
			self emit: #ldrGotLo defs: {dst} uses: {dst} imm: 0 aux: symName]
		ifFalse: [
			self emit: #adrp defs: {dst} uses: #() imm: 0 aux: symName.
			self emit: #addLo defs: {dst} uses: {dst} imm: 0 aux: symName]
!
lowerReadPinned: inst
	| dst preg |
	dst := self vregFor: inst.
	preg := self gpr: inst aux.
	dst hint: inst aux.
	self emit: #mov defs: {dst} uses: {preg} imm: nil aux: #x
!
lowerWritePinned: inst
	| val preg |
	val := self ensureValue: inst operands first.
	preg := self gpr: inst aux.
	val hint: inst aux.
	self emit: #mov defs: {preg} uses: {val} imm: nil aux: #x
! !

!LTCArm64Lower methodsFor: 'lowering memory'!
lowerLoad: inst
	| base off dst t sz |
	base := inst operands first resolve.
	off := inst aux isInteger ifTrue: [inst aux] ifFalse: [0].
	dst := self vregFor: inst.
	t := inst type.
	sz := LTCType byteSize: t.
	"1. Stack alloca load: #ldrStack"
	base op == #allocaAddr ifTrue: [
		self emit: #ldrStack defs: {dst} uses: #() imm: off aux: {base aux. t}.
		^self].
	"2. Register-indexed addressing: load(add(p, idx), 0) or load(add(p, shl(idx, log2(sz))), 0)"
	(off = 0 and: [base op == #add and: [(self useCountOf: base) = 1]]) ifTrue: [
		(self tryLowerIndexedLoad: base dst: dst type: t size: sz) ifTrue: [^self]].
	"3. General [base, #off]"
	self emitMemLoad: dst base: (self ensureValue: base) offset: off type: t size: sz
!
tryLowerIndexedLoad: addInst dst: dst type: t size: sz
	| lhs rhs shift baseNode shlNode |
	lhs := (addInst operands at: 1) resolve.
	rhs := (addInst operands at: 2) resolve.
	"Check for shl(idx, log2(sz)) on either side."
	shift := sz = 8 ifTrue: [3] ifFalse: [sz = 4 ifTrue: [2] ifFalse: [sz = 2 ifTrue: [1] ifFalse: [0]]].
	shlNode := nil.
	(rhs op == #shl and: [(rhs operands at: 2) resolve isConstantInt and: [(rhs operands at: 2) resolve constantValue = shift]])
		ifTrue: [shlNode := rhs. baseNode := lhs]
		ifFalse: [
			(lhs op == #shl and: [(lhs operands at: 2) resolve isConstantInt and: [(lhs operands at: 2) resolve constantValue = shift]])
				ifTrue: [shlNode := lhs. baseNode := rhs]].
	shlNode notNil ifTrue: [
		| idx |
		idx := (shlNode operands at: 1) resolve.
		"Also check sext/zext from 32-bit index."
		(idx op == #sext and: [(LTCType byteSize: idx operands first resolve type) = 4]) ifTrue: [
			self emit: #ldrIdx defs: {dst} uses: {self ensureValue: baseNode. self ensureValue: idx operands first} imm: shift aux: {t. #sxtw}.
			^true].
		(idx op == #zext and: [(LTCType byteSize: idx operands first resolve type) = 4]) ifTrue: [
			self emit: #ldrIdx defs: {dst} uses: {self ensureValue: baseNode. self ensureValue: idx operands first} imm: shift aux: {t. #uxtw}.
			^true].
		self emit: #ldrIdx defs: {dst} uses: {self ensureValue: baseNode. self ensureValue: idx} imm: shift aux: {t. #lsl}.
		^true].
	"Unscaled register offset (or provably non-overflowing 32-bit scaled shift under sext/zext)"
	rhs isConstantInt ifFalse: [
		(rhs op == #sext and: [(LTCType byteSize: rhs operands first resolve type) = 4]) ifTrue: [
			| inner |
			inner := rhs operands first resolve.
			(shift > 0 and: [inner op == #shl and: [(inner operands at: 2) resolve isConstantInt and: [(inner operands at: 2) resolve constantValue = shift and: [self isSafeShl32Index: (inner operands at: 1) resolve shift: shift]]]]) ifTrue: [
				self emit: #ldrIdx defs: {dst} uses: {self ensureValue: lhs. self ensureValue: (inner operands at: 1)} imm: shift aux: {t. #sxtw}.
				^true].
			self emit: #ldrIdx defs: {dst} uses: {self ensureValue: lhs. self ensureValue: inner} imm: 0 aux: {t. #sxtw}.
			^true].
		(rhs op == #zext and: [(LTCType byteSize: rhs operands first resolve type) = 4]) ifTrue: [
			| inner |
			inner := rhs operands first resolve.
			(shift > 0 and: [inner op == #shl and: [(inner operands at: 2) resolve isConstantInt and: [(inner operands at: 2) resolve constantValue = shift and: [self isSafeShl32Index: (inner operands at: 1) resolve shift: shift]]]]) ifTrue: [
				self emit: #ldrIdx defs: {dst} uses: {self ensureValue: lhs. self ensureValue: (inner operands at: 1)} imm: shift aux: {t. #uxtw}.
				^true].
			self emit: #ldrIdx defs: {dst} uses: {self ensureValue: lhs. self ensureValue: inner} imm: 0 aux: {t. #uxtw}.
			^true].
		self emit: #ldrIdx defs: {dst} uses: {self ensureValue: lhs. self ensureValue: rhs} imm: 0 aux: {t. #lsl}.
		^true].
	^false
!
isSafeShl32Index: idx shift: shift
	"Return true iff shifting 32-bit idx left by shift (1..4) is mathematically guaranteed not to overflow 32-bit signed/unsigned range."
	idx op == #zext ifTrue: [
		^#(#u8 #u16 #bool) includes: idx operands first resolve type].
	idx op == #sext ifTrue: [
		^#(#i8 #i16) includes: idx operands first resolve type].
	idx op == #and ifTrue: [
		| m |
		m := (idx operands at: 2) resolve.
		^(m isConstantInt and: [m constantValue >= 0 and: [m constantValue <= (16r7FFFFFFF bitShift: shift negated)]])].
	^false
!
emitMemLoad: dst base: baseVR offset: off type: t size: sz
	| addrTmp |
	"Check unsigned scaled offset (0..4095*sz, aligned) or signed unscaled (-256..255)."
	(off >= 0 and: [off \\ sz = 0 and: [off // sz <= 4095]]) ifTrue: [
		self emit: #ldrImm defs: {dst} uses: {baseVR} imm: off aux: t.
		^self].
	(off >= -256 and: [off <= 255]) ifTrue: [
		self emit: #ldur defs: {dst} uses: {baseVR} imm: off aux: t.
		^self].
	"Materialize base + off in a temp."
	addrTmp := self emitAddConst: off to: baseVR is64: true.
	self emit: #ldrImm defs: {dst} uses: {addrTmp} imm: 0 aux: t
!
ensureStoreValue: val
	((LTCType isInteger: val type) and: [val isConstantInt and: [val constantValue = 0]]) ifTrue: [
		^self gpr: 31].
	^self ensureValue: val
!
lowerStore: inst
	| base val off t sz |
	base := inst operands first resolve.
	val := (inst operands at: 2) resolve.
	off := inst aux isInteger ifTrue: [inst aux] ifFalse: [0].
	t := val type.
	sz := LTCType byteSize: t.
	base op == #allocaAddr ifTrue: [
		self emit: #strStack defs: #() uses: {self ensureStoreValue: val} imm: off aux: {base aux. t}.
		^self].
	(off = 0 and: [base op == #add and: [(self useCountOf: base) = 1]]) ifTrue: [
		(self tryLowerIndexedStore: base val: val type: t size: sz) ifTrue: [^self]].
	self emitMemStore: (self ensureStoreValue: val) base: (self ensureValue: base) offset: off type: t size: sz
!
tryLowerIndexedStore: addInst val: val type: t size: sz
	| lhs rhs shift valVR baseNode shlNode |
	lhs := (addInst operands at: 1) resolve.
	rhs := (addInst operands at: 2) resolve.
	shift := sz = 8 ifTrue: [3] ifFalse: [sz = 4 ifTrue: [2] ifFalse: [sz = 2 ifTrue: [1] ifFalse: [0]]].
	shlNode := nil.
	(rhs op == #shl and: [(rhs operands at: 2) resolve isConstantInt and: [(rhs operands at: 2) resolve constantValue = shift]])
		ifTrue: [shlNode := rhs. baseNode := lhs]
		ifFalse: [
			(lhs op == #shl and: [(lhs operands at: 2) resolve isConstantInt and: [(lhs operands at: 2) resolve constantValue = shift]])
				ifTrue: [shlNode := lhs. baseNode := rhs]].
	shlNode notNil ifTrue: [
		| idx |
		idx := (shlNode operands at: 1) resolve.
		valVR := self ensureStoreValue: val.
		(idx op == #sext and: [(LTCType byteSize: idx operands first resolve type) = 4]) ifTrue: [
			self emit: #strIdx defs: #() uses: {valVR. self ensureValue: baseNode. self ensureValue: idx operands first} imm: shift aux: {t. #sxtw}.
			^true].
		(idx op == #zext and: [(LTCType byteSize: idx operands first resolve type) = 4]) ifTrue: [
			self emit: #strIdx defs: #() uses: {valVR. self ensureValue: baseNode. self ensureValue: idx operands first} imm: shift aux: {t. #uxtw}.
			^true].
		self emit: #strIdx defs: #() uses: {valVR. self ensureValue: baseNode. self ensureValue: idx} imm: shift aux: {t. #lsl}.
		^true].
	rhs isConstantInt ifFalse: [
		valVR := self ensureStoreValue: val.
		(rhs op == #sext and: [(LTCType byteSize: rhs operands first resolve type) = 4]) ifTrue: [
			| inner |
			inner := rhs operands first resolve.
			(shift > 0 and: [inner op == #shl and: [(inner operands at: 2) resolve isConstantInt and: [(inner operands at: 2) resolve constantValue = shift and: [self isSafeShl32Index: (inner operands at: 1) resolve shift: shift]]]]) ifTrue: [
				self emit: #strIdx defs: #() uses: {valVR. self ensureValue: lhs. self ensureValue: (inner operands at: 1)} imm: shift aux: {t. #sxtw}.
				^true].
			self emit: #strIdx defs: #() uses: {valVR. self ensureValue: lhs. self ensureValue: inner} imm: 0 aux: {t. #sxtw}.
			^true].
		(rhs op == #zext and: [(LTCType byteSize: rhs operands first resolve type) = 4]) ifTrue: [
			| inner |
			inner := rhs operands first resolve.
			(shift > 0 and: [inner op == #shl and: [(inner operands at: 2) resolve isConstantInt and: [(inner operands at: 2) resolve constantValue = shift and: [self isSafeShl32Index: (inner operands at: 1) resolve shift: shift]]]]) ifTrue: [
				self emit: #strIdx defs: #() uses: {valVR. self ensureValue: lhs. self ensureValue: (inner operands at: 1)} imm: shift aux: {t. #uxtw}.
				^true].
			self emit: #strIdx defs: #() uses: {valVR. self ensureValue: lhs. self ensureValue: inner} imm: 0 aux: {t. #uxtw}.
			^true].
		self emit: #strIdx defs: #() uses: {valVR. self ensureValue: lhs. self ensureValue: rhs} imm: 0 aux: {t. #lsl}.
		^true].
	^false
!
emitMemStore: valVR base: baseVR offset: off type: t size: sz
	| addrTmp |
	(off >= 0 and: [off \\ sz = 0 and: [off // sz <= 4095]]) ifTrue: [
		self emit: #strImm defs: #() uses: {valVR. baseVR} imm: off aux: t.
		^self].
	(off >= -256 and: [off <= 255]) ifTrue: [
		self emit: #stur defs: #() uses: {valVR. baseVR} imm: off aux: t.
		^self].
	addrTmp := self emitAddConst: off to: baseVR is64: true.
	self emit: #strImm defs: #() uses: {valVR. addrTmp} imm: 0 aux: t
!
lowerAtomicLoad: inst
	| base dst t |
	inst aux == #relaxed ifTrue: [^self lowerLoad: inst].
	base := self ensureValue: inst operands first.
	dst := self vregFor: inst.
	t := inst type.
	self emit: #ldar defs: {dst} uses: {base} imm: nil aux: t.
	"Sign-extend if signed sub-word (64-bit to match ldrsb/ldrsh Xt)."
	t == #i8 ifTrue: [self emit: #sxtb defs: {dst} uses: {dst} imm: nil aux: #x].
	t == #i16 ifTrue: [self emit: #sxth defs: {dst} uses: {dst} imm: nil aux: #x]
!
lowerAtomicStore: inst
	| base val t |
	inst aux == #relaxed ifTrue: [^self lowerStore: inst].
	base := self ensureValue: inst operands first.
	val := self ensureValue: (inst operands at: 2).
	t := (inst operands at: 2) resolve type.
	self emit: #stlr defs: #() uses: {val. base} imm: nil aux: t
!
lowerAtomicXchg: inst
	| base val dst t |
	base := self ensureValue: inst operands first.
	val := self ensureValue: (inst operands at: 2).
	dst := self vregFor: inst.
	t := inst type.
	"Single pseudo-instruction encoded as atomic LDAXR/STLXR/CBNZ loop in encoder (using x16 for status)."
	self emit: #atomicXchgLoop defs: {dst} uses: {base. val} imm: nil aux: t
!
lowerMemsetZero: inst
	| dstVR sz off xzr |
	dstVR := self ensureValue: inst operands first.
	sz := inst aux.
	xzr := self gpr: 31.
	off := 0.
	[off + 16 <= sz] whileTrue: [
		self emit: #stpImm defs: #() uses: {xzr. xzr. dstVR} imm: off aux: #x.
		off := off + 16].
	off + 8 <= sz ifTrue: [
		self emit: #strImm defs: #() uses: {xzr. dstVR} imm: off aux: #u64.
		off := off + 8].
	off + 4 <= sz ifTrue: [
		self emit: #strImm defs: #() uses: {xzr. dstVR} imm: off aux: #u32.
		off := off + 4].
	off + 2 <= sz ifTrue: [
		self emit: #strImm defs: #() uses: {xzr. dstVR} imm: off aux: #u16.
		off := off + 2].
	off + 1 <= sz ifTrue: [
		self emit: #strImm defs: #() uses: {xzr. dstVR} imm: off aux: #u8]
!
lowerFillWords: inst
	"Emit vectorized 64-bit word-fill (NEON stp q31, q31 for 8+ words, post-index str for tail).
	 Uses order {ptrVR. cntVR. valVR} guarantees spill-scratch assignment is conflict-free."
	| ptrVR cntVR valVR |
	ptrVR := self ensureValue: (inst operands at: 1).
	cntVR := self ensureValue: (inst operands at: 2).
	valVR := self ensureValue: (inst operands at: 3).
	self emit: #fillWords defs: #() uses: {ptrVR. cntVR. valVR} imm: nil aux: nil
!
lowerMemcpy: inst
	| dstVR srcVR sz off |
	dstVR := self ensureValue: inst operands first.
	srcVR := self ensureValue: (inst operands at: 2).
	sz := inst aux.
	sz > 128 ifTrue: [
		| szVR |
		szVR := self materializeIntConst: sz type: #u64.
		self emit: #mov defs: {self gpr: 0} uses: {dstVR} imm: nil aux: #x.
		self emit: #mov defs: {self gpr: 1} uses: {srcVR} imm: nil aux: #x.
		self emit: #mov defs: {self gpr: 2} uses: {szVR} imm: nil aux: #x.
		module noteExtern: 'memcpy'.
		self emitCall: #bl defs: #() uses: {self gpr: 0. self gpr: 1. self gpr: 2} imm: nil aux: (abi mangleSymbol: 'memcpy').
		^self].
	off := 0.
	[off + 16 <= sz] whileTrue: [
		| t1 t2 |
		t1 := mFn newVReg: #gpr is64: true.
		t2 := mFn newVReg: #gpr is64: true.
		self emit: #ldpImm defs: {t1. t2} uses: {srcVR} imm: off aux: #x.
		self emit: #stpImm defs: #() uses: {t1. t2. dstVR} imm: off aux: #x.
		off := off + 16].
	off + 8 <= sz ifTrue: [
		| t1 |
		t1 := mFn newVReg: #gpr is64: true.
		self emit: #ldrImm defs: {t1} uses: {srcVR} imm: off aux: #u64.
		self emit: #strImm defs: #() uses: {t1. dstVR} imm: off aux: #u64.
		off := off + 8].
	off + 4 <= sz ifTrue: [
		| t1 |
		t1 := mFn newVReg: #gpr is64: false.
		self emit: #ldrImm defs: {t1} uses: {srcVR} imm: off aux: #u32.
		self emit: #strImm defs: #() uses: {t1. dstVR} imm: off aux: #u32.
		off := off + 4].
	off + 2 <= sz ifTrue: [
		| t1 |
		t1 := mFn newVReg: #gpr is64: false.
		self emit: #ldrImm defs: {t1} uses: {srcVR} imm: off aux: #u16.
		self emit: #strImm defs: #() uses: {t1. dstVR} imm: off aux: #u16.
		off := off + 2].
	off + 1 <= sz ifTrue: [
		| t1 |
		t1 := mFn newVReg: #gpr is64: false.
		self emit: #ldrImm defs: {t1} uses: {srcVR} imm: off aux: #u8.
		self emit: #strImm defs: #() uses: {t1. dstVR} imm: off aux: #u8]
! !

!LTCArm64Lower methodsFor: 'lowering arithmetic and casts'!
emitAddConst: delta to: baseVR is64: is64
	| dst wSym absD cVR |
	dst := mFn newVReg: #gpr is64: is64.
	wSym := is64 ifTrue: [#x] ifFalse: [#w].
	delta >= 0 ifTrue: [
		delta <= 4095 ifTrue: [
			self emit: #addImm defs: {dst} uses: {baseVR} imm: delta aux: {wSym. 0}.
			^dst].
		((delta bitAnd: 4095) = 0 and: [(delta bitShift: -12) <= 4095]) ifTrue: [
			self emit: #addImm defs: {dst} uses: {baseVR} imm: (delta bitShift: -12) aux: {wSym. 12}.
			^dst]].
	delta < 0 ifTrue: [
		absD := delta negated.
		absD <= 4095 ifTrue: [
			self emit: #subImm defs: {dst} uses: {baseVR} imm: absD aux: {wSym. 0}.
			^dst].
		((absD bitAnd: 4095) = 0 and: [(absD bitShift: -12) <= 4095]) ifTrue: [
			self emit: #subImm defs: {dst} uses: {baseVR} imm: (absD bitShift: -12) aux: {wSym. 12}.
			^dst]].
	cVR := self materializeIntConst: delta type: (is64 ifTrue: [#i64] ifFalse: [#i32]).
	self emit: #add defs: {dst} uses: {baseVR. cVR} imm: nil aux: wSym.
	^dst
!
lowerIntBinary: inst
	| op t is64 wSym dst a b aVR bVR |
	op := inst op.
	t := inst type.
	is64 := LTCType is64Bit: t.
	wSym := is64 ifTrue: [#x] ifFalse: [#w].
	dst := self vregFor: inst.
	a := (inst operands at: 1) resolve.
	b := (inst operands at: 2) resolve.
	"Immediate forms for add/sub."
	(op == #add or: [op == #sub]) ifTrue: [
		b isConstantInt ifTrue: [
			| delta |
			delta := op == #add ifTrue: [b constantValue] ifFalse: [b constantValue negated].
			(delta >= 0 and: [delta <= 4095]) ifTrue: [
				self emit: #addImm defs: {dst} uses: {self ensureValue: a} imm: delta aux: {wSym. 0}.
				^self].
			(delta >= 0 and: [(delta bitAnd: 4095) = 0 and: [(delta bitShift: -12) <= 4095]]) ifTrue: [
				self emit: #addImm defs: {dst} uses: {self ensureValue: a} imm: (delta bitShift: -12) aux: {wSym. 12}.
				^self].
			(delta < 0 and: [delta negated <= 4095]) ifTrue: [
				self emit: #subImm defs: {dst} uses: {self ensureValue: a} imm: delta negated aux: {wSym. 0}.
				^self].
			(delta < 0 and: [(delta negated bitAnd: 4095) = 0 and: [(delta negated bitShift: -12) <= 4095]]) ifTrue: [
				self emit: #subImm defs: {dst} uses: {self ensureValue: a} imm: (delta negated bitShift: -12) aux: {wSym. 12}.
				^self]].
		"MADD / MSUB fusion."
		(op == #add and: [a op == #mul]) ifTrue: [
			self emit: #madd defs: {dst} uses: {self ensureValue: (a operands at: 1). self ensureValue: (a operands at: 2). self ensureValue: b} imm: nil aux: wSym.
			^self].
		(op == #add and: [b op == #mul]) ifTrue: [
			self emit: #madd defs: {dst} uses: {self ensureValue: (b operands at: 1). self ensureValue: (b operands at: 2). self ensureValue: a} imm: nil aux: wSym.
			^self].
		(op == #sub and: [b op == #mul]) ifTrue: [
			self emit: #msub defs: {dst} uses: {self ensureValue: (b operands at: 1). self ensureValue: (b operands at: 2). self ensureValue: a} imm: nil aux: wSym.
			^self].
		"Extended-register 64-bit ADD / SUB: add/sub(a, [shl(]sext32/zext32(x)[, 0..4]) -> ADD/SUB Xd, Xa, Wx, SXTW/UXTW #sh."
		is64 ifTrue: [
			(self tryLowerAddSubExt: dst lhs: a rhs: b isSub: op == #sub) ifTrue: [^self].
			(op == #add and: [self tryLowerAddSubExt: dst lhs: b rhs: a isSub: false]) ifTrue: [^self]].
		"Shifted-operand ADD / SUB: add(a, shl(x, k)) -> ADD dst, a, x, LSL #k."
		(b op == #shl and: [(b operands at: 2) resolve isConstantInt]) ifTrue: [
			| sh maxS |
			maxS := is64 ifTrue: [63] ifFalse: [31].
			sh := (b operands at: 2) resolve constantValue.
			(sh >= 0 and: [sh <= maxS]) ifTrue: [
				self emit: (op == #add ifTrue: [#addShift] ifFalse: [#subShift]) defs: {dst} uses: {self ensureValue: a. self ensureValue: (b operands at: 1)} imm: sh aux: wSym.
				^self]].
		(op == #add and: [a op == #shl and: [(a operands at: 2) resolve isConstantInt]]) ifTrue: [
			| sh maxS |
			maxS := is64 ifTrue: [63] ifFalse: [31].
			sh := (a operands at: 2) resolve constantValue.
			(sh >= 0 and: [sh <= maxS]) ifTrue: [
				self emit: #addShift defs: {dst} uses: {self ensureValue: b. self ensureValue: (a operands at: 1)} imm: sh aux: wSym.
				^self]]].
	"UBFX: and(lshr/ashr(x, k), 2^w - 1) where k > 0 and k + w <= bits -> UBFX dst, x, #k, #w."
	(op == #and and: [b isConstantInt and: [(LTCType byteSize: t) >= 4 and: [(a op == #lshr or: [a op == #ashr]) and: [(a operands at: 2) resolve isConstantInt]]]]) ifTrue: [
		| bits fullMask mask |
		bits := is64 ifTrue: [64] ifFalse: [32].
		fullMask := (1 bitShift: bits) - 1.
		mask := b constantValue bitAnd: fullMask.
		(mask > 0 and: [mask < fullMask and: [((mask + 1) bitAnd: mask) = 0]]) ifTrue: [
			| w k |
			w := mask highBit.
			k := (a operands at: 2) resolve constantValue bitAnd: bits - 1.
			(k > 0 and: [k + w <= bits]) ifTrue: [
				self emit: #ubfx defs: {dst} uses: {self ensureValue: (a operands at: 1)} imm: {k. k + w - 1} aux: wSym.
				^self]]].
	"Immediate forms for and/or/xor."
	((op == #and or: [op == #or or: [op == #xor]]) and: [b isConstantInt]) ifTrue: [
		(self class encodeLogicalImm: b constantValue is64: is64) ifNotNil: [:enc |
			| immOp |
			immOp := op == #and ifTrue: [#andImm] ifFalse: [op == #or ifTrue: [#orrImm] ifFalse: [#eorImm]].
			self emit: immOp defs: {dst} uses: {self ensureValue: a} imm: enc aux: wSym.
			^self]].
	"Immediate forms for shifts."
	((op == #shl or: [op == #lshr or: [op == #ashr]]) and: [b isConstantInt]) ifTrue: [
		| sh bits immOp srcNode |
		bits := is64 ifTrue: [64] ifFalse: [32].
		sh := b constantValue bitAnd: bits - 1.
		srcNode := a.
		"64-bit left shift by >= 32 discards bits [32..63], so 32->64 sext/zext is redundant."
		(op == #shl and: [is64 and: [sh >= 32 and: [(a op == #sext or: [a op == #zext]) and: [(LTCType byteSize: a operands first resolve type) = 4]]]]) ifTrue: [
			srcNode := a operands first].
		immOp := op == #shl ifTrue: [#lslImm] ifFalse: [op == #lshr ifTrue: [#lsrImm] ifFalse: [#asrImm]].
		self emit: immOp defs: {dst} uses: {self ensureValue: srcNode} imm: sh aux: wSym.
		^self].
	"Power-of-2 signed division: sdiv(x, 2^k)."
	(op == #sdiv and: [b isConstantInt and: [b constantValue > 1 and: [(b constantValue bitAnd: b constantValue - 1) = 0]]]) ifTrue: [
		| k biased |
		k := b constantValue highBit - 1.
		aVR := self ensureValue: a.
		biased := self emitAddConst: (b constantValue - 1) to: aVR is64: is64.
		self emit: #cmpImm defs: #() uses: {aVR} imm: 0 aux: {wSym. 0}.
		self emit: #csel defs: {biased} uses: {biased. aVR} imm: #lt aux: wSym.
		self emit: #asrImm defs: {dst} uses: {biased} imm: k aux: wSym.
		^self].
	"Bitwise rotate idiom: or(lshr(x, k), shl(x, W-k)) or or(shl(x, W-k), lshr(x, k)) -> ROR (EXTR)."
	(op == #or and: [(LTCType byteSize: inst type) >= 4]) ifTrue: [
		| bits lsh rsh |
		bits := is64 ifTrue: [64] ifFalse: [32].
		lsh := nil.
		rsh := nil.
		(a op == #lshr and: [b op == #shl]) ifTrue: [rsh := a. lsh := b].
		(a op == #shl and: [b op == #lshr]) ifTrue: [lsh := a. rsh := b].
		(rsh notNil and: [lsh notNil]) ifTrue: [
			| rx lx rAmt lAmt |
			rx := (rsh operands at: 1) resolve.
			lx := (lsh operands at: 1) resolve.
			rAmt := (rsh operands at: 2) resolve.
			lAmt := (lsh operands at: 2) resolve.
			(rx == lx and: [rAmt isConstantInt and: [lAmt isConstantInt]]) ifTrue: [
				| rk lk |
				rk := rAmt constantValue bitAnd: bits - 1.
				lk := lAmt constantValue bitAnd: bits - 1.
				(rk > 0 and: [rk + lk = bits]) ifTrue: [
					self emit: #rorImm defs: {dst} uses: {self ensureValue: rx} imm: rk aux: wSym.
					^self]]]].
	"Shifted-operand ORR: or(a, shl(x, k)) -> ORR dst, a, x, LSL #k."
	op == #or ifTrue: [
		| maxS |
		maxS := is64 ifTrue: [63] ifFalse: [31].
		(b op == #shl and: [(b operands at: 2) resolve isConstantInt]) ifTrue: [
			| sh |
			sh := (b operands at: 2) resolve constantValue.
			(sh >= 0 and: [sh <= maxS]) ifTrue: [
				self emit: #orrShift defs: {dst} uses: {self ensureValue: a. self ensureValue: (b operands at: 1)} imm: sh aux: wSym.
				^self]].
		(a op == #shl and: [(a operands at: 2) resolve isConstantInt]) ifTrue: [
			| sh |
			sh := (a operands at: 2) resolve constantValue.
			(sh >= 0 and: [sh <= maxS]) ifTrue: [
				self emit: #orrShift defs: {dst} uses: {self ensureValue: b. self ensureValue: (a operands at: 1)} imm: sh aux: wSym.
				^self]]].
	"General register-register binary ops."
	aVR := self ensureValue: a.
	bVR := self ensureValue: b.
	op == #add ifTrue: [self emit: #add defs: {dst} uses: {aVR. bVR} imm: nil aux: wSym. ^self].
	op == #sub ifTrue: [self emit: #sub defs: {dst} uses: {aVR. bVR} imm: nil aux: wSym. ^self].
	op == #mul ifTrue: [self emit: #mul defs: {dst} uses: {aVR. bVR} imm: nil aux: wSym. ^self].
	op == #and ifTrue: [self emit: #and defs: {dst} uses: {aVR. bVR} imm: nil aux: wSym. ^self].
	op == #or ifTrue: [self emit: #orr defs: {dst} uses: {aVR. bVR} imm: nil aux: wSym. ^self].
	op == #xor ifTrue: [self emit: #eor defs: {dst} uses: {aVR. bVR} imm: nil aux: wSym. ^self].
	op == #shl ifTrue: [self emit: #lslv defs: {dst} uses: {aVR. bVR} imm: nil aux: wSym. ^self].
	op == #lshr ifTrue: [self emit: #lsrv defs: {dst} uses: {aVR. bVR} imm: nil aux: wSym. ^self].
	op == #ashr ifTrue: [self emit: #asrv defs: {dst} uses: {aVR. bVR} imm: nil aux: wSym. ^self].
	op == #sdiv ifTrue: [self emit: #sdiv defs: {dst} uses: {aVR. bVR} imm: nil aux: wSym. ^self].
	op == #udiv ifTrue: [self emit: #udiv defs: {dst} uses: {aVR. bVR} imm: nil aux: wSym. ^self].
	(op == #srem or: [op == #urem]) ifTrue: [
		| qTmp |
		qTmp := mFn newVReg: #gpr is64: is64.
		self emit: (op == #srem ifTrue: [#sdiv] ifFalse: [#udiv]) defs: {qTmp} uses: {aVR. bVR} imm: nil aux: wSym.
		self emit: #msub defs: {dst} uses: {qTmp. bVR. aVR} imm: nil aux: wSym.
		^self]
!
tryLowerAddSubExt: dst lhs: a rhs: b isSub: isSub
	"Lower 64-bit add/sub(a, [shl(]sext32/zext32(x)[, 0..4]) into extended-register ADD/SUB Xd, Xa, Wx, SXTW/UXTW #sh."
	| opSym |
	opSym := isSub ifTrue: [#subExt] ifFalse: [#addExt].
	(b op == #shl and: [(b operands at: 2) resolve isConstantInt]) ifTrue: [
		| sh idx |
		sh := (b operands at: 2) resolve constantValue.
		(sh >= 0 and: [sh <= 4]) ifTrue: [
			idx := (b operands at: 1) resolve.
			((idx op == #sext or: [idx op == #zext]) and: [(LTCType byteSize: idx operands first resolve type) = 4]) ifTrue: [
				self emit: opSym defs: {dst} uses: {self ensureValue: a. self ensureValue: idx operands first} imm: sh aux: (idx op == #sext ifTrue: [#sxtw] ifFalse: [#uxtw]).
				^true]]].
	((b op == #sext or: [b op == #zext]) and: [(LTCType byteSize: b operands first resolve type) = 4]) ifTrue: [
		| inner extSym |
		inner := b operands first resolve.
		extSym := b op == #sext ifTrue: [#sxtw] ifFalse: [#uxtw].
		(inner op == #shl and: [(inner operands at: 2) resolve isConstantInt]) ifTrue: [
			| sh |
			sh := (inner operands at: 2) resolve constantValue.
			(sh >= 1 and: [sh <= 4 and: [self isSafeShl32Index: (inner operands at: 1) resolve shift: sh]]) ifTrue: [
				self emit: opSym defs: {dst} uses: {self ensureValue: a. self ensureValue: (inner operands at: 1)} imm: sh aux: extSym.
				^true]].
		self emit: opSym defs: {dst} uses: {self ensureValue: a. self ensureValue: inner} imm: 0 aux: extSym.
		^true].
	^false
!
lowerIntUnary: inst
	| op is64 wSym dst src |
	op := inst op.
	is64 := LTCType is64Bit: inst type.
	wSym := is64 ifTrue: [#x] ifFalse: [#w].
	dst := self vregFor: inst.
	src := self ensureValue: inst operands first.
	op == #neg ifTrue: [
		self emit: #sub defs: {dst} uses: {self gpr: 31. src} imm: nil aux: wSym.
		^self].
	op == #not ifTrue: [
		self emit: #orn defs: {dst} uses: {self gpr: 31. src} imm: nil aux: wSym.
		^self]
!
lowerFloatBinary: inst
	| op fSym dst a b |
	op := inst op.
	fSym := inst type == #f64 ifTrue: [#d] ifFalse: [#s].
	dst := self vregFor: inst.
	a := self ensureValue: (inst operands at: 1).
	b := self ensureValue: (inst operands at: 2).
	self emit: op defs: {dst} uses: {a. b} imm: nil aux: fSym
!
lowerFloatUnary: inst
	| op fSym dst src |
	op := inst op.
	fSym := inst type == #f64 ifTrue: [#d] ifFalse: [#s].
	dst := self vregFor: inst.
	src := self ensureValue: inst operands first.
	self emit: op defs: {dst} uses: {src} imm: nil aux: fSym
!
isNaturallyZeroExtended: anIRInst
	"Return true if ARM64 Machine IR for anIRInst is guaranteed to have all upper bits zero up to bit 63."
	| op t |
	op := anIRInst op.
	t := anIRInst type.
	(op == #load or: [op == #atomicLoad]) ifTrue: [
		^t == #u8 or: [t == #bool or: [t == #u16 or: [t == #u32 or: [t == #i32]]]]].
	(op == #icmp or: [op == #fcmp or: [op == #zext or: [op == #trunc or: [op == #bswap16 or: [op == #ctz32]]]]]) ifTrue: [^true].
	(t == #u32 or: [t == #i32]) ifTrue: [
		^(#(#add #sub #mul #sdiv #udiv #srem #urem #and #or #xor #shl #lshr #ashr #neg #not #fptosi #fptoui) includes: op)].
	^false
!
isNaturallySignExtended32: anIRInst
	"Return true if ARM64 Machine IR for anIRInst is guaranteed sign-extended to 32 bits."
	| op t |
	op := anIRInst op.
	t := anIRInst type.
	(op == #load or: [op == #atomicLoad]) ifTrue: [^t == #i8 or: [t == #i16]].
	op == #sext ifTrue: [^true].
	^false
!
isNaturallySignExtended64: anIRInst
	"Return true if ARM64 Machine IR for anIRInst is guaranteed sign-extended across all 64 bits."
	| op t |
	op := anIRInst op.
	t := anIRInst type.
	(op == #load or: [op == #atomicLoad]) ifTrue: [^t == #i8 or: [t == #i16]].
	^false
!
lowerCast: inst
	| op srcIR srcT dstT dst src |
	op := inst op.
	srcIR := inst operands first resolve.
	srcT := srcIR type.
	dstT := inst type.
	dst := self vregFor: inst.
	src := self ensureValue: srcIR.
	op == #zext ifTrue: [
		| sBytes |
		"If ARM64 already zero-extended srcIR across all 64 bits, emit a coalescable 64-bit move."
		(self isNaturallyZeroExtended: srcIR) ifTrue: [
			dst hint: src.
			self emit: #mov defs: {dst} uses: {src} imm: nil aux: #x.
			^self].
		sBytes := LTCType byteSize: srcT.
		srcT == #bool ifTrue: [
			self emit: #andImm defs: {dst} uses: {src} imm: (self class encodeLogicalImm: 1 is64: (LTCType is64Bit: dstT)) aux: ((LTCType is64Bit: dstT) ifTrue: [#x] ifFalse: [#w]).
			^self].
		sBytes = 1 ifTrue: [self emit: #uxtb defs: {dst} uses: {src} imm: nil aux: #w. ^self].
		sBytes = 2 ifTrue: [self emit: #uxth defs: {dst} uses: {src} imm: nil aux: #w. ^self].
		"32-bit -> 64-bit zero extension is MOV Wd, Wn (writes 32-bit register which zero-extends upper 32 bits)."
		self emit: #mov defs: {dst} uses: {src} imm: nil aux: #w.
		^self].
	op == #sext ifTrue: [
		| sBytes dSym |
		((LTCType is64Bit: dstT)
			ifTrue: [self isNaturallySignExtended64: srcIR]
			ifFalse: [self isNaturallySignExtended32: srcIR]) ifTrue: [
			dst hint: src.
			self emit: #mov defs: {dst} uses: {src} imm: nil aux: #x.
			^self].
		sBytes := LTCType byteSize: srcT.
		dSym := (LTCType is64Bit: dstT) ifTrue: [#x] ifFalse: [#w].
		sBytes = 1 ifTrue: [self emit: #sxtb defs: {dst} uses: {src} imm: nil aux: dSym. ^self].
		sBytes = 2 ifTrue: [self emit: #sxth defs: {dst} uses: {src} imm: nil aux: dSym. ^self].
		self emit: #sxtw defs: {dst} uses: {src} imm: nil aux: #x.
		^self].
	op == #trunc ifTrue: [
		| dBytes |
		dBytes := LTCType byteSize: dstT.
		dstT == #bool ifTrue: [
			self emit: #andImm defs: {dst} uses: {src} imm: (self class encodeLogicalImm: 1 is64: false) aux: #w.
			^self].
		dBytes = 1 ifTrue: [self emit: #uxtb defs: {dst} uses: {src} imm: nil aux: #w. ^self].
		dBytes = 2 ifTrue: [self emit: #uxth defs: {dst} uses: {src} imm: nil aux: #w. ^self].
		"If srcIR already has upper 32 bits guaranteed zero (e.g. and(x, <=0xFFFFFFFF) or lshr(x, >=32)), emit a coalescable 64-bit mov."
		((srcIR op == #and and: [(srcIR operands at: 2) resolve isConstantInt and: [
			(srcIR operands at: 2) resolve constantValue >= 0 and: [(srcIR operands at: 2) resolve constantValue <= 16rFFFFFFFF]]]) or: [
			srcIR op == #lshr and: [(srcIR operands at: 2) resolve isConstantInt and: [(srcIR operands at: 2) resolve constantValue >= 32]]]) ifTrue: [
			dst hint: src.
			self emit: #mov defs: {dst} uses: {src} imm: nil aux: #x.
			^self].
		self emit: #mov defs: {dst} uses: {src} imm: nil aux: #w.
		^self].
	op == #bitcast ifTrue: [
		((LTCType isFloat: srcT) and: [(LTCType isFloat: dstT) not]) ifTrue: [
			self emit: #fmovToGpr defs: {dst} uses: {src} imm: nil aux: (srcT == #f64 ifTrue: [#d] ifFalse: [#s]).
			^self].
		((LTCType isFloat: srcT) not and: [LTCType isFloat: dstT]) ifTrue: [
			self emit: #fmovFromGpr defs: {dst} uses: {src} imm: nil aux: (dstT == #f64 ifTrue: [#d] ifFalse: [#s]).
			^self].
		dst hint: src.
		self emitCopyFrom: src to: dst type: dstT.
		^self].
	op == #sitofp ifTrue: [
		| gSym fSym |
		gSym := (LTCType is64Bit: srcT) ifTrue: [#x] ifFalse: [#w].
		fSym := dstT == #f64 ifTrue: [#d] ifFalse: [#s].
		((LTCType byteSize: srcT) < 4 and: [(self isNaturallySignExtended32: srcIR) not]) ifTrue: [
			| tmp |
			tmp := mFn newVReg: #gpr is64: false.
			self emit: ((LTCType byteSize: srcT) = 1 ifTrue: [#sxtb] ifFalse: [#sxth]) defs: {tmp} uses: {src} imm: nil aux: #w.
			src := tmp].
		self emit: #scvtf defs: {dst} uses: {src} imm: nil aux: {fSym. gSym}.
		^self].
	op == #uitofp ifTrue: [
		| gSym fSym |
		gSym := (LTCType is64Bit: srcT) ifTrue: [#x] ifFalse: [#w].
		fSym := dstT == #f64 ifTrue: [#d] ifFalse: [#s].
		((LTCType byteSize: srcT) < 4 and: [(self isNaturallyZeroExtended: srcIR) not]) ifTrue: [
			| tmp |
			tmp := mFn newVReg: #gpr is64: false.
			self emit: ((LTCType byteSize: srcT) = 1 ifTrue: [#uxtb] ifFalse: [#uxth]) defs: {tmp} uses: {src} imm: nil aux: #w.
			src := tmp].
		self emit: #ucvtf defs: {dst} uses: {src} imm: nil aux: {fSym. gSym}.
		^self].
	op == #fptosi ifTrue: [
		| gSym fSym |
		gSym := (LTCType is64Bit: dstT) ifTrue: [#x] ifFalse: [#w].
		fSym := srcT == #f64 ifTrue: [#d] ifFalse: [#s].
		self emit: #fcvtzs defs: {dst} uses: {src} imm: nil aux: {gSym. fSym}.
		^self].
	op == #fptoui ifTrue: [
		| gSym fSym |
		gSym := (LTCType is64Bit: dstT) ifTrue: [#x] ifFalse: [#w].
		fSym := srcT == #f64 ifTrue: [#d] ifFalse: [#s].
		self emit: #fcvtzu defs: {dst} uses: {src} imm: nil aux: {gSym. fSym}.
		^self].
	op == #fpext ifTrue: [
		self emit: #fcvt defs: {dst} uses: {src} imm: nil aux: #s2d.
		^self].
	op == #fptrunc ifTrue: [
		self emit: #fcvt defs: {dst} uses: {src} imm: nil aux: #d2s.
		^self]
! !

!LTCArm64Lower methodsFor: 'lowering comparisons and intrinsics'!
emitIntCompare: aIR and: bIR
	| is64 wSym aVR bVR |
	is64 := LTCType is64Bit: aIR type.
	wSym := is64 ifTrue: [#x] ifFalse: [#w].
	aVR := self ensureValue: aIR.
	"Narrow sub-word values before comparing only if not already extended."
	(LTCType byteSize: aIR type) < 4 ifTrue: [
		| needExt |
		needExt := (LTCType isSigned: aIR type)
			ifTrue: [(self isNaturallySignExtended32: aIR) not]
			ifFalse: [(self isNaturallyZeroExtended: aIR) not].
		needExt ifTrue: [
			| tmp extOp |
			tmp := mFn newVReg: #gpr is64: false.
			extOp := (LTCType isSigned: aIR type)
				ifTrue: [(LTCType byteSize: aIR type) = 1 ifTrue: [#sxtb] ifFalse: [#sxth]]
				ifFalse: [(LTCType byteSize: aIR type) = 1 ifTrue: [#uxtb] ifFalse: [#uxth]].
			self emit: extOp defs: {tmp} uses: {aVR} imm: nil aux: #w.
			aVR := tmp]].
	bIR isConstantInt ifTrue: [
		| c |
		c := bIR constantValue.
		(c >= 0 and: [c <= 4095]) ifTrue: [
			self emit: #cmpImm defs: #() uses: {aVR} imm: c aux: {wSym. 0}.
			^self].
		(c >= 0 and: [(c bitAnd: 4095) = 0 and: [(c bitShift: -12) <= 4095]]) ifTrue: [
			self emit: #cmpImm defs: #() uses: {aVR} imm: (c bitShift: -12) aux: {wSym. 12}.
			^self].
		(c < 0 and: [c negated <= 4095]) ifTrue: [
			self emit: #cmnImm defs: #() uses: {aVR} imm: c negated aux: {wSym. 0}.
			^self]].
	bVR := self ensureValue: bIR.
	(LTCType byteSize: bIR type) < 4 ifTrue: [
		| needExt |
		needExt := (LTCType isSigned: bIR type)
			ifTrue: [(self isNaturallySignExtended32: bIR) not]
			ifFalse: [(self isNaturallyZeroExtended: bIR) not].
		needExt ifTrue: [
			| tmp extOp |
			tmp := mFn newVReg: #gpr is64: false.
			extOp := (LTCType isSigned: bIR type)
				ifTrue: [(LTCType byteSize: bIR type) = 1 ifTrue: [#sxtb] ifFalse: [#sxth]]
				ifFalse: [(LTCType byteSize: bIR type) = 1 ifTrue: [#uxtb] ifFalse: [#uxth]].
			self emit: extOp defs: {tmp} uses: {bVR} imm: nil aux: #w.
			bVR := tmp]].
	self emit: #cmp defs: #() uses: {aVR. bVR} imm: nil aux: wSym
!
arm64IntCond: cond
	cond == #eq ifTrue: [^#eq].
	cond == #ne ifTrue: [^#ne].
	cond == #slt ifTrue: [^#lt].
	cond == #sle ifTrue: [^#le].
	cond == #sgt ifTrue: [^#gt].
	cond == #sge ifTrue: [^#ge].
	cond == #ult ifTrue: [^#lo].
	cond == #ule ifTrue: [^#ls].
	cond == #ugt ifTrue: [^#hi].
	cond == #uge ifTrue: [^#hs].
	self error: 'unknown int cond: ' , cond asString
!
arm64FloatCond: cond
	"IEEE-754 ARM64 FCMP condition codes (NaN compares false for eq, lt, le, gt, ge, and true for ne)."
	cond == #eq ifTrue: [^#eq].
	cond == #ne ifTrue: [^#ne].
	cond == #lt ifTrue: [^#mi].
	cond == #le ifTrue: [^#ls].
	cond == #gt ifTrue: [^#gt].
	cond == #ge ifTrue: [^#ge].
	self error: 'unknown float cond: ' , cond asString
!
invertArm64Cond: cc
	cc == #eq ifTrue: [^#ne].
	cc == #ne ifTrue: [^#eq].
	cc == #lt ifTrue: [^#ge].
	cc == #ge ifTrue: [^#lt].
	cc == #le ifTrue: [^#gt].
	cc == #gt ifTrue: [^#le].
	cc == #lo ifTrue: [^#hs].
	cc == #hs ifTrue: [^#lo].
	cc == #ls ifTrue: [^#hi].
	cc == #hi ifTrue: [^#ls].
	cc == #mi ifTrue: [^#pl].
	cc == #pl ifTrue: [^#mi].
	cc == #vs ifTrue: [^#vc].
	cc == #vc ifTrue: [^#vs].
	self error: 'unknown arm64 cond: ' , cc asString
!
lowerICmpValue: inst
	| dst |
	self emitIntCompare: (inst operands at: 1) resolve and: (inst operands at: 2) resolve.
	dst := self vregFor: inst.
	self emit: #cset defs: {dst} uses: #() imm: (self arm64IntCond: inst aux) aux: #w
!
lowerFCmpValue: inst
	| a b fSym dst |
	a := (inst operands at: 1) resolve.
	b := (inst operands at: 2) resolve.
	fSym := a type == #f64 ifTrue: [#d] ifFalse: [#s].
	self emit: #fcmp defs: #() uses: {self ensureValue: a. self ensureValue: b} imm: nil aux: fSym.
	dst := self vregFor: inst.
	self emit: #cset defs: {dst} uses: #() imm: (self arm64FloatCond: inst aux) aux: #w
!
lowerCtz: inst is64: is64
	| wSym src dst |
	wSym := is64 ifTrue: [#x] ifFalse: [#w].
	src := self ensureValue: inst operands first.
	dst := self vregFor: inst.
	self emit: #rbit defs: {dst} uses: {src} imm: nil aux: wSym.
	self emit: #clz defs: {dst} uses: {dst} imm: nil aux: wSym
!
lowerBswap16: inst
	| src dst |
	src := self ensureValue: inst operands first.
	dst := self vregFor: inst.
	self emit: #rev16 defs: {dst} uses: {src} imm: nil aux: #w.
	self emit: #uxth defs: {dst} uses: {dst} imm: nil aux: #w
!
lowerOverflowOp: inst
	| op aIR bIR a b dst ovf hi |
	op := inst op.
	aIR := (inst operands at: 1) resolve.
	bIR := (inst operands at: 2) resolve.
	a := self ensureValue: aIR.
	dst := self vregFor: inst.
	ovf := mFn newVReg: #gpr is64: false.
	inst aux: ovf.
	op == #addOverflow ifTrue: [
		bIR isConstantInt ifTrue: [
			| c |
			c := bIR constantValue.
			(c >= 0 and: [c <= 4095]) ifTrue: [
				self emit: #addsImm defs: {dst} uses: {a} imm: c aux: #(#x 0).
				self emit: #cset defs: {ovf} uses: #() imm: #vs aux: #w.
				^self].
			(c < 0 and: [c >= -4095]) ifTrue: [
				self emit: #subsImm defs: {dst} uses: {a} imm: c negated aux: #(#x 0).
				self emit: #cset defs: {ovf} uses: #() imm: #vs aux: #w.
				^self]].
		b := self ensureValue: bIR.
		self emit: #adds defs: {dst} uses: {a. b} imm: nil aux: #x.
		self emit: #cset defs: {ovf} uses: #() imm: #vs aux: #w.
		^self].
	op == #subOverflow ifTrue: [
		bIR isConstantInt ifTrue: [
			| c |
			c := bIR constantValue.
			(c >= 0 and: [c <= 4095]) ifTrue: [
				self emit: #subsImm defs: {dst} uses: {a} imm: c aux: #(#x 0).
				self emit: #cset defs: {ovf} uses: #() imm: #vs aux: #w.
				^self].
			(c < 0 and: [c >= -4095]) ifTrue: [
				self emit: #addsImm defs: {dst} uses: {a} imm: c negated aux: #(#x 0).
				self emit: #cset defs: {ovf} uses: #() imm: #vs aux: #w.
				^self]].
		b := self ensureValue: bIR.
		self emit: #subs defs: {dst} uses: {a. b} imm: nil aux: #x.
		self emit: #cset defs: {ovf} uses: #() imm: #vs aux: #w.
		^self].
	b := self ensureValue: bIR.
	"mulOverflow: MUL res, a, b; SMULH hi, a, b; CMP hi, res, ASR #63; CSET ovf, NE"
	hi := mFn newVReg: #gpr is64: true.
	self emit: #mul defs: {dst} uses: {a. b} imm: nil aux: #x.
	self emit: #smulh defs: {hi} uses: {a. b} imm: nil aux: #x.
	self emit: #cmpAsr63 defs: #() uses: {hi. dst} imm: 63 aux: #x.
	self emit: #cset defs: {ovf} uses: #() imm: #ne aux: #w
!
lowerMul64: inst
	| a b cIR dIR lo hi xzr |
	a := self ensureValue: (inst operands at: 1).
	b := self ensureValue: (inst operands at: 2).
	cIR := (inst operands at: 3) resolve.
	dIR := (inst operands at: 4) resolve.
	lo := self vregFor: inst.
	hi := mFn newVReg: #gpr is64: true.
	inst aux: hi.
	xzr := self gpr: 31.
	self emit: #mul defs: {lo} uses: {a. b} imm: nil aux: #x.
	self emit: #umulh defs: {hi} uses: {a. b} imm: nil aux: #x.
	(cIR isConstantInt and: [cIR constantValue = 0]) ifFalse: [
		self emit: #adds defs: {lo} uses: {lo. self ensureValue: cIR} imm: nil aux: #x.
		self emit: #adc defs: {hi} uses: {hi. xzr} imm: nil aux: #x].
	(dIR isConstantInt and: [dIR constantValue = 0]) ifFalse: [
		self emit: #adds defs: {lo} uses: {lo. self ensureValue: dIR} imm: nil aux: #x.
		self emit: #adc defs: {hi} uses: {hi. xzr} imm: nil aux: #x]
!
lowerDiv128: inst
	"Call our built-in ARM64 helper __lt_div128(x0=hi, x1=lo, x2=d) -> (x0=q, x1=r)."
	| hi lo d q r |
	hi := self ensureValue: (inst operands at: 1).
	lo := self ensureValue: (inst operands at: 2).
	d := self ensureValue: (inst operands at: 3).
	q := self vregFor: inst.
	r := mFn newVReg: #gpr is64: true.
	inst aux: r.
	self emit: #mov defs: {self gpr: 0} uses: {hi} imm: nil aux: #x.
	self emit: #mov defs: {self gpr: 1} uses: {lo} imm: nil aux: #x.
	self emit: #mov defs: {self gpr: 2} uses: {d} imm: nil aux: #x.
	self emitCall: #bl defs: {self gpr: 0. self gpr: 1} uses: {self gpr: 0. self gpr: 1. self gpr: 2} imm: nil aux: '__lt_div128'.
	self emit: #mov defs: {q} uses: {self gpr: 0} imm: nil aux: #x.
	self emit: #mov defs: {r} uses: {self gpr: 1} imm: nil aux: #x
!
lowerExtractSecond: inst
	| primary secVR dst |
	primary := inst operands first resolve.
	secVR := primary aux.
	dst := self vregFor: inst.
	dst hint: secVR.
	self emit: #mov defs: {dst} uses: {secVR} imm: nil aux: #x
! !

!LTCArm64Lower methodsFor: 'lowering calls'!
lowerDirectCall: inst
	| aux calleeName isVar fixedCount argTypes symName |
	aux := inst aux.
	calleeName := aux at: 1.
	isVar := aux at: 2.
	fixedCount := aux at: 3.
	argTypes := aux at: 4.
	symName := abi mangleSymbol: calleeName.
	self lowerCallCommon: inst argStart: 1 argTypes: argTypes isVariadic: isVar fixedCount: fixedCount target: symName isIndirect: false
!
lowerIndirectCall: inst
	| fnPtrVR argTypes |
	fnPtrVR := self ensureValue: inst operands first.
	argTypes := inst aux at: 1.
	self lowerCallCommon: inst argStart: 2 argTypes: argTypes isVariadic: false fixedCount: argTypes size target: fnPtrVR isIndirect: true
!
lowerCallCommon: inst argStart: startIdx argTypes: argTypes isVariadic: isVar fixedCount: fixedCount target: target isIndirect: isIndirect
	| argVRs ngrn nsrn stackOff regMoves stackStores callUses callDefs retT |
	"1. Evaluate all argument VRegs FIRST (before clobbering x0..x7 / d0..d7)."
	argVRs := OrderedCollection new: argTypes size.
	startIdx to: inst operands size do: [:i |
		argVRs add: (self ensureValue: (inst operands at: i))].
	"2. Assign registers and stack slots per Darwin ARM64 ABI."
	ngrn := 0.
	nsrn := 0.
	stackOff := 0.
	regMoves := OrderedCollection new.
	stackStores := OrderedCollection new.
	callUses := OrderedCollection new.
	argVRs doWithIndex: [:avr :i |
		| at isVarArg |
		at := argTypes at: i.
		isVarArg := isVar and: [i > fixedCount].
		isVarArg
			ifTrue: [
				"Darwin ARM64: all variadic args go on the stack, 8-byte aligned."
				stackOff := (stackOff + 7) bitAnd: -8.
				stackStores add: {avr. stackOff. (LTCType isFloat: at) ifTrue: [#f64] ifFalse: [#u64]}.
				stackOff := stackOff + 8]
			ifFalse: [
				(LTCType isFloat: at)
					ifTrue: [
						nsrn < 8
							ifTrue: [
								| preg |
								preg := self fpr: nsrn.
								regMoves add: {#fmov. preg. avr. at == #f64 ifTrue: [#d] ifFalse: [#s]}.
								callUses add: preg.
								nsrn := nsrn + 1]
							ifFalse: [
								| sz |
								sz := LTCType byteSize: at.
								stackOff := (stackOff + sz - 1) bitAnd: (sz - 1) bitInvert.
								stackStores add: {avr. stackOff. at}.
								stackOff := stackOff + sz]]
					ifFalse: [
						ngrn < 8
							ifTrue: [
								| preg |
								preg := self gpr: ngrn.
								regMoves add: {#mov. preg. avr. #x}.
								callUses add: preg.
								ngrn := ngrn + 1]
							ifFalse: [
								| sz |
								sz := LTCType byteSize: at.
								stackOff := (stackOff + sz - 1) bitAnd: (sz - 1) bitInvert.
								stackStores add: {avr. stackOff. at}.
								stackOff := stackOff + sz]]]].
	stackOff > 0 ifTrue: [mFn outgoingArgBytes: ((stackOff + 15) bitAnd: -16)].
	"3. Emit stack stores first (using SP as base)."
	stackStores do: [:st |
		self emitMemStore: (st at: 1) base: (self gpr: 31) offset: (st at: 2) type: (st at: 3) size: (LTCType byteSize: (st at: 3))].
	"4. For indirect calls, keep target in callUses so regalloc keeps it alive across regMoves."
	isIndirect ifTrue: [callUses add: target].
	"5. Emit register argument moves."
	regMoves do: [:mv |
		self emit: (mv at: 1) defs: {mv at: 2} uses: {mv at: 3} imm: nil aux: (mv at: 4)].
	"6. Emit the call instruction."
	retT := inst type.
	callDefs := retT == #void
		ifTrue: [#()]
		ifFalse: [(LTCType isFloat: retT) ifTrue: [{self fpr: 0}] ifFalse: [{self gpr: 0}]].
	isIndirect
		ifTrue: [self emitCall: #blr defs: callDefs uses: callUses asArray imm: nil aux: target]
		ifFalse: [self emitCall: #bl defs: callDefs uses: callUses asArray imm: nil aux: target].
	"7. Copy return value into result VReg."
	retT ~~ #void ifTrue: [
		| dst |
		dst := self vregFor: inst.
		(LTCType isFloat: retT)
			ifTrue: [
				dst hint: 32.
				self emit: #fmov defs: {dst} uses: {self fpr: 0} imm: nil aux: (retT == #f64 ifTrue: [#d] ifFalse: [#s])]
			ifFalse: [
				dst hint: 0.
				self emit: #mov defs: {dst} uses: {self gpr: 0} imm: nil aux: #x]]
! !

!LTCArm64Lower methodsFor: 'lowering control flow'!
lowerBr: inst fallthrough: nextIRBlock
	| targetIR targetMB |
	targetIR := inst aux.
	targetIR == nextIRBlock ifTrue: [^self].
	targetMB := blockMap at: targetIR.
	self emit: #b defs: #() uses: #() imm: nil aux: targetMB
!
lowerCbr: inst fallthrough: nextIRBlock
	| cond tIR fIR tMB fMB invertBranch branchTarget condVR |
	cond := inst operands first resolve.
	tIR := inst aux at: 1.
	fIR := inst aux at: 2.
	tMB := blockMap at: tIR.
	fMB := blockMap at: fIR.
	"Choose branch polarity so the fallthrough block needs NO unconditional jump."
	tIR == nextIRBlock
		ifTrue: [
			invertBranch := true.
			branchTarget := fMB]
		ifFalse: [
			invertBranch := false.
			branchTarget := tMB].
	"Pattern 1: fused icmp"
	cond op == #icmp ifTrue: [
		| a b cmpCond |
		a := (cond operands at: 1) resolve.
		b := (cond operands at: 2) resolve.
		cmpCond := cond aux.
		invertBranch ifTrue: [cmpCond := self invertIRCond: cmpCond].
		"1a. TBZ / TBNZ on (x & 2^k) == 0 or ~= 0"
		((cmpCond == #eq or: [cmpCond == #ne]) and: [b isConstantInt and: [b constantValue = 0 and: [a op == #and]]]) ifTrue: [
			| maskOp |
			maskOp := (a operands at: 2) resolve.
			(maskOp isConstantInt and: [maskOp constantValue > 0 and: [(maskOp constantValue bitAnd: maskOp constantValue - 1) = 0]]) ifTrue: [
				| bitNum |
				bitNum := maskOp constantValue highBit - 1.
				bitNum < 64 ifTrue: [
					self emit: (cmpCond == #eq ifTrue: [#tbz] ifFalse: [#tbnz]) defs: #() uses: {self ensureValue: (a operands at: 1)} imm: bitNum aux: branchTarget.
					(invertBranch not and: [fIR ~~ nextIRBlock]) ifTrue: [self emit: #b defs: #() uses: #() imm: nil aux: fMB].
					^self]].
			"1b. TST x, #bitmask + B.EQ/B.NE"
			(maskOp isConstantInt) ifTrue: [
				| is64 |
				is64 := LTCType is64Bit: a type.
				(self class encodeLogicalImm: maskOp constantValue is64: is64) ifNotNil: [:enc |
					self emit: #tstImm defs: #() uses: {self ensureValue: (a operands at: 1)} imm: enc aux: (is64 ifTrue: [#x] ifFalse: [#w]).
					self emit: #bcond defs: #() uses: #() imm: (cmpCond == #eq ifTrue: [#eq] ifFalse: [#ne]) aux: branchTarget.
					(invertBranch not and: [fIR ~~ nextIRBlock]) ifTrue: [self emit: #b defs: #() uses: #() imm: nil aux: fMB].
					^self]]].
		"1c. CBZ / CBNZ when comparing against 0"
		((cmpCond == #eq or: [cmpCond == #ne]) and: [b isConstantInt and: [b constantValue = 0 and: [
			(LTCType byteSize: a type) >= 4 or: [
				(LTCType isSigned: a type)
					ifTrue: [self isNaturallySignExtended32: a]
					ifFalse: [self isNaturallyZeroExtended: a]]]]]) ifTrue: [
			| wSym |
			wSym := (LTCType is64Bit: a type) ifTrue: [#x] ifFalse: [#w].
			self emit: (cmpCond == #eq ifTrue: [#cbz] ifFalse: [#cbnz]) defs: #() uses: {self ensureValue: a} imm: wSym aux: branchTarget.
			(invertBranch not and: [fIR ~~ nextIRBlock]) ifTrue: [self emit: #b defs: #() uses: #() imm: nil aux: fMB].
			^self].
		"1c1. TBZ / TBNZ on sign bit for signed < 0 or >= 0 (8/16/32/64-bit)."
		((cmpCond == #slt or: [cmpCond == #sge]) and: [b isConstantInt and: [b constantValue = 0 and: [(LTCType byteSize: a type) >= 1]]]) ifTrue: [
			| signBit |
			signBit := (LTCType bitWidth: a type) - 1.
			self emit: (cmpCond == #slt ifTrue: [#tbnz] ifFalse: [#tbz]) defs: #() uses: {self ensureValue: a} imm: signBit aux: branchTarget.
			(invertBranch not and: [fIR ~~ nextIRBlock]) ifTrue: [self emit: #b defs: #() uses: #() imm: nil aux: fMB].
			^self].
		"1c2. Unsigned power-of-2 range test against large constant: x ugt/ule (2^k - 1) or x uge/ult 2^k -> TST + B.NE/B.EQ"
		((#(#ugt #ule #uge #ult) includes: cmpCond) and: [b isConstantInt and: [(LTCType byteSize: a type) >= 4]]) ifTrue: [
			| is64 bits fullMask c hiMask |
			is64 := LTCType is64Bit: a type.
			bits := is64 ifTrue: [64] ifFalse: [32].
			fullMask := (1 bitShift: bits) - 1.
			c := b constantValue bitAnd: fullMask.
			hiMask := nil.
			((cmpCond == #ugt or: [cmpCond == #ule]) and: [c > 4095 and: [c < fullMask and: [((c + 1) bitAnd: c) = 0]]]) ifTrue: [
				hiMask := fullMask - c].
			((cmpCond == #uge or: [cmpCond == #ult]) and: [c > 4095 and: [c < fullMask and: [(c bitAnd: c - 1) = 0]]]) ifTrue: [
				hiMask := fullMask - (c - 1)].
			hiMask notNil ifTrue: [
				(self class encodeLogicalImm: hiMask is64: is64) ifNotNil: [:enc |
					| cc |
					cc := (cmpCond == #ugt or: [cmpCond == #uge]) ifTrue: [#ne] ifFalse: [#eq].
					self emit: #tstImm defs: #() uses: {self ensureValue: a} imm: enc aux: (is64 ifTrue: [#x] ifFalse: [#w]).
					self emit: #bcond defs: #() uses: #() imm: cc aux: branchTarget.
					(invertBranch not and: [fIR ~~ nextIRBlock]) ifTrue: [self emit: #b defs: #() uses: #() imm: nil aux: fMB].
					^self]]].
		"1d. General CMP + B.cond"
		self emitIntCompare: a and: b.
		self emit: #bcond defs: #() uses: #() imm: (self arm64IntCond: cmpCond) aux: branchTarget.
		(invertBranch not and: [fIR ~~ nextIRBlock]) ifTrue: [self emit: #b defs: #() uses: #() imm: nil aux: fMB].
		^self].
	"Pattern 2: fused fcmp"
	cond op == #fcmp ifTrue: [
		| a b fSym cc |
		a := (cond operands at: 1) resolve.
		b := (cond operands at: 2) resolve.
		fSym := a type == #f64 ifTrue: [#d] ifFalse: [#s].
		self emit: #fcmp defs: #() uses: {self ensureValue: a. self ensureValue: b} imm: nil aux: fSym.
		cc := self arm64FloatCond: cond aux.
		invertBranch ifTrue: [cc := self invertArm64Cond: cc].
		self emit: #bcond defs: #() uses: #() imm: cc aux: branchTarget.
		(invertBranch not and: [fIR ~~ nextIRBlock]) ifTrue: [self emit: #b defs: #() uses: #() imm: nil aux: fMB].
		^self].
	"Pattern 3: boolean VReg -> CBZ/CBNZ"
	condVR := self ensureValue: cond.
	self emit: (invertBranch ifTrue: [#cbz] ifFalse: [#cbnz]) defs: #() uses: {condVR} imm: #w aux: branchTarget.
	(invertBranch not and: [fIR ~~ nextIRBlock]) ifTrue: [self emit: #b defs: #() uses: #() imm: nil aux: fMB]
!
invertIRCond: cond
	cond == #eq ifTrue: [^#ne].
	cond == #ne ifTrue: [^#eq].
	cond == #slt ifTrue: [^#sge].
	cond == #sle ifTrue: [^#sgt].
	cond == #sgt ifTrue: [^#sle].
	cond == #sge ifTrue: [^#slt].
	cond == #ult ifTrue: [^#uge].
	cond == #ule ifTrue: [^#ugt].
	cond == #ugt ifTrue: [^#ule].
	cond == #uge ifTrue: [^#ult].
	^cond
!
lowerSwitch: inst fallthrough: nextIRBlock
	| valIR cases defIR defMB valVR is64 wSym minV maxV span |
	valIR := inst operands first resolve.
	cases := inst aux at: 1.
	defIR := inst aux at: 2.
	defMB := blockMap at: defIR.
	cases isEmpty ifTrue: [
		defIR == nextIRBlock ifFalse: [self emit: #b defs: #() uses: #() imm: nil aux: defMB].
		^self].
	valVR := self ensureValue: valIR.
	is64 := LTCType is64Bit: valIR type.
	wSym := is64 ifTrue: [#x] ifFalse: [#w].
	"Check for dense jump table opportunity."
	minV := cases first key.
	maxV := cases first key.
	cases do: [:c |
		c key < minV ifTrue: [minV := c key].
		c key > maxV ifTrue: [maxV := c key]].
	span := maxV - minV + 1.
	(cases size >= 5 and: [span <= (cases size * 2) and: [span <= 512]]) ifTrue: [
		| targets jt idxVR tblVR dstVR symName |
		targets := Array new: span withAll: defMB.
		cases do: [:c | targets at: (c key - minV + 1) put: (blockMap at: c value)].
		jt := irFn newJumpTable: targets.
		idxVR := minV = 0
			ifTrue: [
				| z |
				z := mFn newVReg: #gpr is64: true.
				self emit: #mov defs: {z} uses: {valVR} imm: nil aux: wSym.
				z]
			ifFalse: [
				| subV |
				subV := self emitAddConst: minV negated to: valVR is64: is64.
				is64
					ifTrue: [subV]
					ifFalse: [
						| z |
						z := mFn newVReg: #gpr is64: true.
						self emit: #mov defs: {z} uses: {subV} imm: nil aux: #w.
						z]].
		"Unsigned bounds check: CMP idx, #span; B.HS default"
		self emit: #cmpImm defs: #() uses: {idxVR} imm: span aux: {#x. 0}.
		self emit: #bcond defs: #() uses: #() imm: #hs aux: defMB.
		tblVR := mFn newVReg: #gpr is64: true.
		symName := 'L_.jt.' , irFn name , '.' , jt id printString.
		self emitSymbolAddr: symName isExtern: false into: tblVR.
		dstVR := mFn newVReg: #gpr is64: true.
		self emit: #ldrIdx defs: {dstVR} uses: {tblVR. idxVR} imm: 3 aux: {#ptr. #lsl}.
		self emit: #br defs: #() uses: {dstVR} imm: nil aux: jt.
		^self].
	"Sparse switch: linear compare chain (or binary split for large switches)."
	cases do: [:c |
		| k targetMB |
		k := c key.
		targetMB := blockMap at: c value.
		(k >= 0 and: [k <= 4095])
			ifTrue: [self emit: #cmpImm defs: #() uses: {valVR} imm: k aux: {wSym. 0}]
			ifFalse: [
				| kVR |
				kVR := self materializeIntConst: k type: valIR type.
				self emit: #cmp defs: #() uses: {valVR. kVR} imm: nil aux: wSym].
		self emit: #bcond defs: #() uses: #() imm: #eq aux: targetMB].
	defIR == nextIRBlock ifFalse: [self emit: #b defs: #() uses: #() imm: nil aux: defMB]
!
lowerComputedGoto: inst
	| tblVR idxIR idxVR jt dstVR |
	idxIR := inst operands first resolve.
	idxVR := self ensureValue: idxIR.
	jt := inst aux.
	jt pinnedReg notNil
		ifTrue: [tblVR := self gpr: jt pinnedReg]
		ifFalse: [
			tblVR := mFn newVReg: #gpr is64: true.
			self emitSymbolAddr: 'L_.jt.' , irFn name , '.' , jt id printString isExtern: false into: tblVR].
	dstVR := mFn newVReg: #gpr is64: true.
	(LTCType is64Bit: idxIR type)
		ifTrue: [self emit: #ldrIdx defs: {dstVR} uses: {tblVR. idxVR} imm: 3 aux: {#ptr. #lsl}]
		ifFalse: [self emit: #ldrIdx defs: {dstVR} uses: {tblVR. idxVR} imm: 3 aux: {#ptr. #uxtw}].
	self emit: #br defs: #() uses: {dstVR} imm: nil aux: jt
!
lowerRet: inst
	inst operands isEmpty
		ifTrue: [self emit: #ret defs: #() uses: #() imm: nil aux: nil]
		ifFalse: [
			| rv retT |
			rv := self ensureValue: inst operands first.
			retT := inst operands first resolve type.
			(LTCType isFloat: retT)
				ifTrue: [
					rv hint: 32.
					self emit: #fmov defs: {self fpr: 0} uses: {rv} imm: nil aux: (retT == #f64 ifTrue: [#d] ifFalse: [#s]).
					self emit: #ret defs: #() uses: {self fpr: 0} imm: nil aux: nil]
				ifFalse: [
					rv hint: 0.
					self emit: #mov defs: {self gpr: 0} uses: {rv} imm: nil aux: #x.
					self emit: #ret defs: #() uses: {self gpr: 0} imm: nil aux: nil]]
! !

!LTCArm64Lower methodsFor: 'phi destruction'!
lowerPhis
	"Convert all SSA phis into #parCopy instructions on predecessor edges, splitting critical edges when needed."
	| edgeMap edgeOrder dstBestWeight deferredEdges |
	"Group phi copies by (predMB -> succMB) edge."
	edgeMap := IdentityDictionary new.
	edgeOrder := OrderedCollection new.
	dstBestWeight := IdentityDictionary new.
	irFn blocks do: [:irB |
		irB phis notEmpty ifTrue: [
			| succMB |
			succMB := blockMap at: irB.
			irB phis do: [:phi |
				| dstVR |
				dstVR := self vregFor: phi.
				1 to: phi aux size do: [:i |
					| predIR predMB srcIR succDict pairs |
					predIR := phi aux at: i.
					predMB := blockMap at: predIR.
					srcIR := (phi operands at: i) resolve.
					succDict := edgeMap at: predMB ifAbsentPut: [IdentityDictionary new].
					pairs := succDict at: succMB ifAbsentPut: [
						| oc |
						oc := OrderedCollection new.
						edgeOrder add: {predMB. succMB. oc}.
						oc].
					pairs add: {dstVR. srcIR}]]]].
	edgeOrder isEmpty ifTrue: [^self].
	deferredEdges := OrderedCollection new.
	mFn rebuildCFGEdges.
	edgeOrder do: [:entry |
		| predMB succMB pairs targetMB defs uses savedTerm edgeW |
		predMB := entry at: 1.
		succMB := entry at: 2.
		pairs := entry at: 3.
		targetMB := predMB successors size > 1
			ifTrue: [self splitEdgeFrom: predMB to: succMB deferred: deferredEdges]
			ifFalse: [predMB].
		curMBlock := targetMB.
		edgeW := targetMB execCount ifNil: [predMB execCount ifNil: [1]].
		"Materialize any constant phi inputs right before the terminator of targetMB."
		defs := OrderedCollection new: pairs size.
		uses := OrderedCollection new: pairs size.
		"Temporarily detach trailing branch(es) from targetMB while inserting const loads & parCopy."
		savedTerm := self detachTerminatorFrom: targetMB.
		pairs do: [:pair |
			| dstVR srcIR srcVR |
			dstVR := pair at: 1.
			srcIR := pair at: 2.
			srcVR := self ensureValue: srcIR.
			srcVR hint isNil ifTrue: [srcVR hint: dstVR].
			(srcIR isConstantInt not and: [srcVR ~~ dstVR and: [edgeW > (dstBestWeight at: dstVR ifAbsent: [-1])]]) ifTrue: [
				dstBestWeight at: dstVR put: edgeW.
				dstVR hint: srcVR].
			defs add: dstVR.
			uses add: srcVR].
		self emit: #parCopy defs: defs asArray uses: uses asArray imm: nil aux: nil.
		savedTerm do: [:ti | targetMB addInst: ti]].
	deferredEdges notEmpty ifTrue: [
		self placeSplitEdgeBlocks: deferredEdges]
!
blockEndsUnconditionally: mb
	| last |
	mb instructions isEmpty ifTrue: [^false].
	last := mb instructions last op.
	^last == #b or: [last == #br or: [last == #ret or: [last == #tailCall or: [last == #brk]]]]
!
placeSplitEdgeBlocks: deferredEdges
	"Relocate hot critical-edge split blocks from the cold function tail next to their target block (zero extra branch when the predecessor before succMB ends unconditionally)."
	| blks |
	blks := mFn blocks.
	deferredEdges sort: [:a :b |
		| ca cb |
		ca := (a at: 1) execCount ifNil: [(a at: 1) isCold ifTrue: [0] ifFalse: [1]].
		cb := (b at: 1) execCount ifNil: [(b at: 1) isCold ifTrue: [0] ifFalse: [1]].
		ca > cb].
	deferredEdges do: [:entry |
		| edgeMB succMB weight |
		edgeMB := entry at: 1.
		succMB := entry at: 2.
		weight := edgeMB execCount ifNil: [edgeMB isCold ifTrue: [0] ifFalse: [1]].
		weight > 0 ifTrue: [
			| succIdx insertIdx |
			blks remove: edgeMB ifAbsent: [].
			succIdx := 0.
			1 to: blks size do: [:bi |
				(blks at: bi) == succMB ifTrue: [succIdx := bi]].
			insertIdx := 0.
			(succIdx > 1 and: [self blockEndsUnconditionally: (blks at: succIdx - 1)])
				ifTrue: [insertIdx := succIdx]
				ifFalse: [
					succIdx > 0 ifTrue: [
						| d |
						d := 1.
						[d <= 16 and: [insertIdx = 0]] whileTrue: [
							| fwd bwd |
							fwd := succIdx + d.
							(fwd <= blks size and: [self blockEndsUnconditionally: (blks at: fwd - 1)])
								ifTrue: [insertIdx := fwd]
								ifFalse: [
									bwd := succIdx - d.
									(bwd > 1 and: [self blockEndsUnconditionally: (blks at: bwd - 1)])
										ifTrue: [insertIdx := bwd]].
							d := d + 1]]].
			insertIdx > 0
				ifTrue: [blks add: edgeMB beforeIndex: insertIdx]
				ifFalse: [blks add: edgeMB]]]
!
splitEdgeFrom: predMB to: succMB deferred: deferredEdges
	"Create a new edge block between predMB and succMB, rewriting predMB's branch/fallthrough to target it."
	| edgeMB redirected |
	edgeMB := mFn newBlock: 'edge_' , predMB id printString , '_' , succMB id printString irBlock: nil.
	edgeMB loopDepth: (predMB loopDepth min: succMB loopDepth).
	edgeMB isCold: (predMB isCold or: [succMB isCold]).
	(predMB execCount notNil and: [succMB execCount notNil])
		ifTrue: [edgeMB execCount: (predMB execCount min: succMB execCount)]
		ifFalse: [edgeMB execCount: (predMB execCount ifNil: [succMB execCount])].
	edgeMB addInst: (LTCMInst op: #b defs: #() uses: #() imm: nil aux: succMB).
	"Redirect explicit branch targets and jump table entries in predMB pointing to succMB."
	redirected := false.
	predMB instructions do: [:inst |
		((#(#b #bcond #cbz #cbnz #tbz #tbnz) includes: inst op) and: [inst aux == succMB]) ifTrue: [
			inst aux: edgeMB.
			redirected := true].
		(inst op == #br and: [inst aux isKindOf: LTCJumpTable]) ifTrue: [
			| tbs |
			tbs := inst aux targetBlocks.
			1 to: tbs size do: [:ti |
				(tbs at: ti) == succMB ifTrue: [
					tbs at: ti put: edgeMB.
					redirected := true]]]].
	"If predMB fell through to succMB, insert edgeMB inline immediately between predMB and succMB for zero-branch fallthrough."
	redirected
		ifTrue: [deferredEdges add: {edgeMB. succMB}]
		ifFalse: [
			| blks pIdx |
			blks := mFn blocks.
			pIdx := 0.
			1 to: blks size do: [:bi |
				(blks at: bi) == predMB ifTrue: [pIdx := bi]].
			(pIdx > 0 and: [pIdx < blks size and: [(blks at: pIdx + 1) == succMB]])
				ifTrue: [
					blks removeLast.
					blks add: edgeMB beforeIndex: pIdx + 1]
				ifFalse: [
					predMB addInst: (LTCMInst op: #b defs: #() uses: #() imm: nil aux: edgeMB)]].
	^edgeMB
!
detachTerminatorFrom: mb
	"Remove and return trailing branch instructions from mb so copies can be placed right before them."
	| saved |
	saved := OrderedCollection new.
	[mb instructions notEmpty and: [mb instructions last isBranch]] whileTrue: [
		saved addFirst: mb instructions removeLast].
	^saved
!
pureMachineOps
	"Machine IR ops without side effects: removable when their sole virtual def is unused."
	^#(
		#mov #movz #movn #movk #adrp #addLo #adrpGot #ldrGotLo #leaStack
		#addImm #subImm #add #sub #addShift #subShift #addExt #subExt #mul
		#and #orr #orrShift #orn #eor #andImm #orrImm #eorImm
		#lslImm #lsrImm #asrImm #rorImm #ubfx #lslv #lsrv #asrv #madd #msub
		#uxtb #uxth #sxtb #sxth #sxtw #rbit #clz #rev16 #cset #csel
		#fmov #fmovFromGpr #fmovToGpr #fadd #fsub #fmul #fdiv
		#fabs #fneg #fsqrt #ftrunc #fcvt #scvtf #ucvtf #fcvtzs #fcvtzu)
!
eliminateDeadMachineInsts
	"Remove pure Machine IR instructions whose sole virtual def has zero external uses."
	| nVRegs pureOps vUses changed |
	nVRegs := mFn vregs size.
	nVRegs = 0 ifTrue: [^self].
	pureOps := IdentitySet withAll: self pureMachineOps.
	vUses := Array new: nVRegs withAll: 0.
	mFn blocks do: [:blk |
		blk instructions do: [:inst |
			| soleDef |
			soleDef := ((pureOps includes: inst op) and: [inst defs size = 1 and: [inst defs first isVirtual]])
				ifTrue: [inst defs first]
				ifFalse: [nil].
			inst uses do: [:u |
				(u isVirtual and: [u ~~ soleDef]) ifTrue: [
					vUses at: u id put: (vUses at: u id) + 1]]]].
	changed := true.
	[changed] whileTrue: [
		changed := false.
		mFn blocks do: [:blk |
			| insts n kept |
			insts := blk instructions.
			n := insts size.
			kept := nil.
			n to: 1 by: -1 do: [:i |
				| inst d |
				inst := insts at: i.
				((pureOps includes: inst op) and: [
					inst defs size = 1 and: [
						(d := inst defs first) isVirtual and: [(vUses at: d id) = 0]]])
					ifTrue: [
						kept isNil ifTrue: [kept := Array new: n withAll: true].
						kept at: i put: false.
						inst uses do: [:u |
							(u isVirtual and: [u ~~ d]) ifTrue: [
								vUses at: u id put: (vUses at: u id) - 1]].
						changed := true]].
			kept notNil ifTrue: [
				| newInsts |
				newInsts := OrderedCollection new: n.
				1 to: n do: [:i |
					(kept at: i) ifTrue: [newInsts add: (insts at: i)]].
				blk instructions: newInsts]]]
! !
