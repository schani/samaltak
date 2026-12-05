Object subclass: #LTCX86Mem
	instanceVariableNames: 'type baseIdx indexIdx scale disp sym alloca rspBased'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCX86Mem comment: 'I am an x86-64 memory operand of a Machine IR instruction: [base + index * scale + disp (+ symbol)], RSP-relative for allocas, spill slots and outgoing arguments. Base and index are positions in the instruction''s uses (0: absent), so register allocation rewrites them with the other uses. type is the IR type of the access (its width).'!

LTCArm64Lower subclass: #LTCAmd64Lower
	instanceVariableNames: 'flagSetters blockEffects emitPoint gbrReg gbrIsBss gbrAnchor gbrAnchorSym skippableTruncs'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCAmd64Lower comment: 'I lower an optimized SSA LTCFunction to x86-64 Machine IR for the System V AMD64 ABI (Linux): addressing-mode folding, compare/test/overflow-flag branch fusion, fixed-register division, shifts and string operations, and dense switch jump tables (absolute, the executable is linked non-PIE). Phi destruction, critical-edge splitting and use counting are LTCArm64Lower''s. Two-address operations stay three-address here: LTCAmd64Encoder emits the copies, and #keep pseudo-instructions extend the operands that must not share a register with the result.'!

!LTCX86Mem class methodsFor: 'instance creation'!
type: irType
	^self new setType: irType
! !

!LTCX86Mem methodsFor: 'initialization'!
setType: irType
	type := irType.
	baseIdx := 0.
	indexIdx := 0.
	scale := 1.
	disp := 0.
	rspBased := false
! !

!LTCX86Mem methodsFor: 'accessing'!
type
	^type
!
type: irType
	type := irType
!
baseIdx
	^baseIdx
!
baseIdx: anInteger
	baseIdx := anInteger
!
indexIdx
	^indexIdx
!
indexIdx: anInteger
	indexIdx := anInteger
!
scale
	^scale
!
scale: anInteger
	scale := anInteger
!
disp
	^disp
!
disp: anInteger
	disp := anInteger
!
sym
	^sym
!
sym: aString
	sym := aString
!
alloca
	^alloca
!
alloca: anLTCAlloca
	alloca := anLTCAlloca
!
rspBased
	^rspBased
!
rspBased: aBoolean
	rspBased := aBoolean
!
isStack
	^rspBased or: [alloca notNil]
!
copy
	^self shallowCopy
! !

!LTCAmd64Lower class methodsFor: 'registers'!
argGPRs
	"rdi rsi rdx rcx r8 r9"
	^#(7 6 2 1 8 9)
! !

!LTCAmd64Lower methodsFor: 'lowering function'!
lowerFunction: anLTCFunction module: anLTCModule
	flagSetters := IdentityDictionary new.
	blockEffects := IdentityDictionary new.
	module := anLTCModule.
	abi := module abi.
	irFn := anLTCFunction.
	self chooseGlobalBase.
	self markSkippableTruncs.
	^super lowerFunction: anLTCFunction module: anLTCModule
!
markSkippableTruncs
	"Identify 32-bit trunc instructions whose uses all ignore the upper 32 bits, so mov r32, r32 can be omitted."
	| cands safeOps |
	cands := IdentitySet new.
	irFn blocks do: [:b |
		b instructions do: [:i |
			(i op == #trunc and: [i type == #i32 or: [i type == #u32]]) ifTrue: [cands add: i]]].
	cands isEmpty ifTrue: [skippableTruncs := cands. ^self].
	safeOps := #(#add #sub #mul #and #or #xor #neg #not #shl #lshr #ashr).
	irFn blocks do: [:b |
		b phis do: [:phi |
			phi operands do: [:o |
				| r |
				r := o resolve.
				(cands includes: r) ifTrue: [cands remove: r]]].
		b instructions do: [:inst |
			inst operands do: [:o |
				| r |
				r := o resolve.
				(cands includes: r) ifTrue: [
					| op ok |
					op := inst op.
					ok := (op == #store and: [inst operands size >= 2 and: [(inst operands at: 2) resolve == r and: [(inst operands at: 1) resolve ~~ r]]])
						or: [(op == #icmp and: [(LTCType byteSize: r type) = 4])
						or: [((safeOps includes: op) and: [(LTCType byteSize: inst type) = 4])
						or: [op == #trunc
						or: [op == #sext and: [r type == #i32]]]]].
					ok ifFalse: [cands remove: r]]]]].
	skippableTruncs := cands
!
isNaturallyZeroExtended: anIRInst
	(anIRInst op == #trunc and: [skippableTruncs notNil and: [skippableTruncs includes: anIRInst]]) ifTrue: [^false].
	^super isNaturallyZeroExtended: anIRInst
!
isNaturallySignExtended64: anIRInst
	| op t |
	op := anIRInst op.
	t := anIRInst type.
	(op == #load or: [op == #atomicLoad]) ifTrue: [^t == #i8 or: [t == #i16]].
	^op == #sext and: [LTCType is64Bit: t]
!
chooseGlobalBase
	"A function that accesses many module globals lying close together in one section keeps an address among them in a callee-saved register and reaches them as [reg + disp8] (3 bytes shorter than RIP-relative), the way C compilers keep a GOT pointer."
	| layout accesses best |
	gbrReg := nil.
	gbrAnchorSym := nil.
	irFn blocks isEmpty ifTrue: [^self].
	layout := module globalLayout.
	accesses := OrderedCollection new.
	irFn blocks do: [:b |
		b instructions do: [:i |
			i operands do: [:o |
				| r |
				r := o resolve.
				(r op == #globalAddr and: [r aux isKindOf: LTCGlobal]) ifTrue: [
					(layout at: r aux ifAbsent: [nil]) ifNotNil: [:pos | accesses add: pos]]]]].
	accesses size < 8 ifTrue: [^self].
	best := nil.
	{true. false} do: [:isBss |
		| offs lo |
		offs := ((accesses select: [:a | a first == isBss]) collect: [:a | a last]) asSortedCollection asArray.
		lo := 1.
		1 to: offs size do: [:hi |
			[(offs at: hi) - (offs at: lo) > 255] whileTrue: [lo := lo + 1].
			(best isNil or: [hi - lo + 1 > (best at: 1)]) ifTrue: [
				best := {hi - lo + 1. isBss. offs at: lo}]]].
	(best isNil or: [(best at: 1) < 8]) ifTrue: [^self].
	gbrReg := #(3 15 14 13 12 5) detect: [:r | (irFn pinnedRegs includes: r) not] ifNone: [^self].
	gbrIsBss := best at: 2.
	gbrAnchor := (best at: 3) + 128.
	"The anchor as a symbol plus addend: the first global of the window."
	layout keysAndValuesDo: [:g :pos |
		((pos first == gbrIsBss) and: [pos last = (best at: 3)]) ifTrue: [
			(gbrAnchorSym isNil or: [g name < gbrAnchorSym first]) ifTrue: [
				gbrAnchorSym := {abi mangleSymbol: g name. 128}]]].
	irFn pinnedRegs add: gbrReg
!
globalBaseDeltaOf: aGlobal
	"The displacement of aGlobal from the base register, or nil if it is not reached that way."
	| pos |
	gbrReg isNil ifTrue: [^nil].
	(aGlobal isKindOf: LTCGlobal) ifFalse: [^nil].
	pos := module globalLayout at: aGlobal ifAbsent: [^nil].
	pos first == gbrIsBss ifFalse: [^nil].
	^pos last - gbrAnchor
!
lowerParams
	self lowerParamRegisters.
	gbrReg notNil ifTrue: [
		self emit: #leaSym defs: {self gpr: gbrReg} uses: #() imm: false aux: gbrAnchorSym]
!
lowerParamRegisters
	| ngrn nsrn stackOff argRegs |
	argRegs := self class argGPRs.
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
						vr hint: nsrn + 32.
						self emit: #fmov defs: {vr} uses: {self fpr: nsrn} imm: nil aux: (self fSym: pt).
						nsrn := nsrn + 1]
					ifFalse: [
						self emit: #ldrArgStack defs: {vr} uses: #() imm: stackOff aux: pt.
						stackOff := stackOff + 8]]
			ifFalse: [
				ngrn < 6
					ifTrue: [
						| r |
						r := argRegs at: ngrn + 1.
						vr hint: r.
						self emit: #mov defs: {vr} uses: {self gpr: r} imm: nil aux: #x.
						ngrn := ngrn + 1]
					ifFalse: [
						self emit: #ldrArgStack defs: {vr} uses: #() imm: stackOff aux: pt.
						stackOff := stackOff + 8]]]
!
pureMachineOps
	^#(#mov #movImm #leaSym #leaStack #lea #load #loadX #loadS32 #aluM #faluM
		#add #sub #and #or #xor #imul #addImm #subImm #andImm #orImm #xorImm #imulImm
		#neg #not #shlImm #shrImm #sarImm #rorImm #shlCL #shrCL #sarCL
		#setcc #cmov #zext8 #zext16 #sext8 #sext16 #sext32 #tzcnt #rol16
		#fmov #fzero #fadd #fsub #fmul #fdiv #fsqrt #fandM #fxorM
		#movqToX #movqFromX #cvtsi2f #cvttf2si #cvtf2f #cvtu64f #cvttf2u64
		#vcmpeq8 #vand #vmovemask8 #pshufd0)
!
vregFor: anIRInst
	"128-bit SSE values live in XMM registers."
	| r |
	r := anIRInst resolve.
	r type == #v128 ifTrue: [
		^instVRegMap at: r ifAbsentPut: [mFn newVReg: #fpr is64: true]].
	^super vregFor: anIRInst
! !

!LTCAmd64Lower methodsFor: 'helpers'!
widthOf: irType
	^(LTCType is64Bit: irType) ifTrue: [#x] ifFalse: [#w]
!
cmpWidthOf: irType
	| sz |
	sz := LTCType byteSize: irType.
	sz = 1 ifTrue: [^#b].
	sz = 2 ifTrue: [^#h].
	sz = 8 ifTrue: [^#x].
	^#w
!
fSym: irType
	^irType == #f64 ifTrue: [#d] ifFalse: [#s]
!
fitsS32: v
	^v >= -2147483648 and: [v <= 2147483647]
!
immFor: v width: w
	"Answer v as the signed immediate of an operation of width w (#b #h #w #x), or nil when a 64-bit operation cannot take it as a sign-extended imm32."
	| bits u |
	bits := w == #x ifTrue: [64] ifFalse: [w == #w ifTrue: [32] ifFalse: [w == #h ifTrue: [16] ifFalse: [8]]].
	u := v bitAnd: (1 bitShift: bits) - 1.
	u >= (1 bitShift: bits - 1) ifTrue: [u := u - (1 bitShift: bits)].
	^(self fitsS32: u) ifTrue: [u] ifFalse: [nil]
!
fusibleLoad: irVal
	"Answer irVal if it is a load whose only use is the instruction being lowered (emitPoint), in the same block with nothing writing memory in between, so it can be that instruction's memory operand."
	| ld blk info idx |
	ld := irVal resolve.
	(ld op == #load and: [(self useCountOf: ld) = 1 and: [(blk := ld block) == emitPoint block and: [ld type ~~ #v128]]]) ifFalse: [^nil].
	info := blockEffects at: blk ifAbsentPut: [
		| map prefix count |
		map := IdentityDictionary new.
		prefix := Array new: blk instructions size.
		count := 0.
		blk instructions doWithIndex: [:i :k |
			map at: i put: k.
			i hasSideEffects ifTrue: [count := count + 1].
			prefix at: k put: count].
		{map. prefix}].
	idx := (info at: 1) at: ld ifAbsent: [^nil].
	^(((info at: 1) at: emitPoint ifAbsent: [0]) > idx and: [
		((info at: 2) at: ((info at: 1) at: emitPoint) - 1) = ((info at: 2) at: idx)])
			ifTrue: [ld]
			ifFalse: [nil]
!
memOfLoad: ld uses: usesOC
	^self memFor: ld operands first offset: (ld aux ifNil: [0]) type: ld type uses: usesOC
!
keep: vregs
	"Keep vregs live one position past the instruction just emitted, so its result gets a different register."
	self emit: #keep defs: #() uses: vregs asArray imm: nil aux: nil
!
emitLoadIntConst: u into: dst is64: is64
	self emit: #movImm defs: {dst} uses: #() imm: u aux: (is64 ifTrue: [#x] ifFalse: [#w])
!
emitSymbolAddr: symName isExtern: isExt into: dst
	self emit: #leaSym defs: {dst} uses: #() imm: isExt aux: symName
!
isFlagNeutral: mInst
	^#(#mov #movImm #leaSym #leaStack #lea #load #store #storeImm #storeX #loadX #fmov #fzero
		#setcc #zext8 #zext16 #sext8 #sext16 #sext32 #movqToX #movqFromX #keep #cmov) includes: mInst op
!
extendNarrow: irVal signed: isSigned
	"Answer a vreg holding irVal extended to 32 bits (irVal is a sub-word integer)."
	| vr tmp sz |
	vr := self ensureValue: irVal.
	sz := LTCType byteSize: irVal type.
	sz >= 4 ifTrue: [^vr].
	isSigned
		ifTrue: [(self isNaturallySignExtended32: irVal) ifTrue: [^vr]]
		ifFalse: [(self isNaturallyZeroExtended: irVal) ifTrue: [^vr]].
	tmp := mFn newVReg: #gpr is64: false.
	irVal type == #bool
		ifTrue: [self emit: #zext8 defs: {tmp} uses: {vr} imm: nil aux: #w]
		ifFalse: [
			isSigned
				ifTrue: [self emit: (sz = 1 ifTrue: [#sext8] ifFalse: [#sext16]) defs: {tmp} uses: {vr} imm: nil aux: #w]
				ifFalse: [self emit: (sz = 1 ifTrue: [#zext8] ifFalse: [#zext16]) defs: {tmp} uses: {vr} imm: nil aux: #w]].
	^tmp
! !

!LTCAmd64Lower methodsFor: 'lowering blocks and instructions'!
materializeIntConst: aVal type: irType
	| is64 vr u |
	is64 := LTCType is64Bit: irType.
	vr := mFn newVReg: #gpr is64: is64.
	u := aVal bitAnd: (is64 ifTrue: [16rFFFFFFFFFFFFFFFF] ifFalse: [16rFFFFFFFF]).
	vr rematInfo: {#constInt. u. is64}.
	self emitLoadIntConst: u into: vr is64: is64.
	^vr
!
lowerBlock: irBlock fallthrough: nextIRBlock
	| insts n i |
	insts := irBlock instructions.
	n := insts size.
	i := 1.
	[i <= n] whileTrue: [
		| inst |
		inst := insts at: i.
		inst op == #param ifFalse: [
			(i + 1 = n and: [inst op == #call and: [(insts at: n) op == #ret and: [self canTailCall: inst ret: (insts at: n)]]])
				ifTrue: [
					emitPoint := inst.
					self lowerTailCall: inst.
					i := n]
				ifFalse: [
					(self shouldSkipFused: inst atIndex: i in: insts) ifFalse: [
						self lowerInst: inst fallthrough: nextIRBlock]]].
		i := i + 1]
!
lowerInst: inst fallthrough: nextIRBlock
	| op |
	op := inst op.
	emitPoint := inst.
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
	op == #atomicLoad ifTrue: [^self lowerLoad: inst].
	op == #atomicStore ifTrue: [^self lowerAtomicStore: inst].
	op == #atomicXchg ifTrue: [^self lowerAtomicXchg: inst].
	op == #memBarrier ifTrue: [self emit: #mfence defs: #() uses: #() imm: nil aux: nil. ^self].
	op == #cycleCounter ifTrue: [^self lowerCycleCounter: inst].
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
	op == #unreachable ifTrue: [self emit: #brk defs: #() uses: #() imm: nil aux: nil. ^self].
	op == #vsplat8 ifTrue: [^self lowerSplat8: inst].
	(op == #vcmpeq8 or: [op == #vand]) ifTrue: [
		| a dst |
		a := self ensureValue: (inst operands at: 1).
		dst := self vregFor: inst.
		dst hint isNil ifTrue: [dst hint: a].
		self emit: op defs: {dst} uses: {a. self ensureValue: (inst operands at: 2)} imm: nil aux: nil.
		^self].
	op == #vmovemask8 ifTrue: [
		self emit: #vmovemask8 defs: {self vregFor: inst} uses: {self ensureValue: inst operands first} imm: nil aux: nil.
		^self].
	op == #copy ifTrue: [^self alias: inst to: (self ensureValue: inst operands first) from: inst operands first resolve].
	self error: 'unhandled IR op in LTCAmd64Lower: ' , op asString
! !

!LTCAmd64Lower methodsFor: 'lowering addresses and constants'!
emitSymbolAddressOf: irInst into: dst
	"The address of a global, string or function straight into dst."
	| aux symName isExt |
	aux := irInst aux.
	irInst op == #stringAddr
		ifTrue: [symName := 'L_.str.' , aux printString. isExt := false]
		ifFalse: [
			(aux isKindOf: LTCGlobal)
				ifTrue: [symName := abi mangleSymbol: aux name. isExt := false]
				ifFalse: [
					symName := abi mangleSymbol: aux.
					isExt := irInst op == #funcAddr
						ifTrue: [(module isDefinedFunction: aux) not]
						ifFalse: [(module isDefinedGlobal: aux) not]]].
	self emitSymbolAddr: symName isExtern: isExt into: dst
!
lowerConstFloat: inst
	| dst val bytes sym |
	dst := self vregFor: inst.
	val := inst aux asFloat.
	inst type == #f64
		ifTrue: [
			bytes := ByteArray new: 8.
			bytes float64At: 1 put: val]
		ifFalse: [
			bytes := ByteArray new: 4.
			bytes float32At: 1 put: val].
	(bytes allSatisfy: [:b | b = 0]) ifTrue: [
		self emit: #fzero defs: {dst} uses: #() imm: nil aux: nil.
		^self].
	sym := module internLiteral: bytes alignment: bytes size.
	self emit: #load defs: {dst} uses: #() imm: nil aux: ((LTCX86Mem type: inst type) sym: sym; yourself)
! !

!LTCAmd64Lower methodsFor: 'lowering memory'!
foldAddress: ptrIR offset: off
	"Answer {baseIR. indexIR. scale. disp. symbol. alloca} for the memory operand at ptrIR + off (absent parts nil), folding adds, scaled indices, constants, stack and global addresses."
	| st |
	st := Array new: 6.
	st at: 3 put: 1; at: 4 put: off.
	(self fold: ptrIR into: st depth: 0) ifFalse: [
		st := Array new: 6.
		st at: 1 put: ptrIR resolve; at: 3 put: 1; at: 4 put: off].
	(self fitsS32: (st at: 4)) ifFalse: [
		^{ptrIR resolve. nil. 1. 0. nil. nil}].
	^st
!
fold: node into: st depth: depth
	| n op |
	n := node resolve.
	op := n op.
	n isConstantInt ifTrue: [
		st at: 4 put: (st at: 4) + n constantValue.
		^true].
	(op == #allocaAddr and: [(st at: 6) isNil and: [(st at: 5) isNil and: [(st at: 1) isNil]]]) ifTrue: [
		st at: 6 put: n aux.
		^true].
	(op == #globalAddr and: [(st at: 1) isNil and: [(st at: 5) isNil and: [(st at: 6) isNil]]]) ifTrue: [
		(self globalBaseDeltaOf: n aux) ifNotNil: [:delta |
			st at: 1 put: #gbr; at: 4 put: (st at: 4) + delta.
			^true]].
	((op == #globalAddr or: [op == #stringAddr or: [op == #jumpTableAddr]]) and: [(st at: 5) isNil and: [(st at: 6) isNil]]) ifTrue: [
		(self localSymbolOf: n) ifNotNil: [:symName |
			st at: 5 put: symName.
			^true]].
	(depth < 4 and: [op == #add and: [self canFoldAdd: n]]) ifTrue: [
		| saved |
		saved := st copy.
		((self fold: (n operands at: 1) into: st depth: depth + 1) and: [
			self fold: (n operands at: 2) into: st depth: depth + 1]) ifTrue: [^true].
		st replaceFrom: 1 to: 6 with: saved startingAt: 1].
	((op == #shl or: [op == #mul]) and: [(st at: 2) isNil and: [self canFoldAdd: n]]) ifTrue: [
		| c sc |
		c := (n operands at: 2) resolve.
		c isConstantInt ifTrue: [
			sc := op == #shl
				ifTrue: [(c constantValue between: 0 and: 3) ifTrue: [1 bitShift: c constantValue] ifFalse: [nil]]
				ifFalse: [(#(1 2 4 8) includes: c constantValue) ifTrue: [c constantValue] ifFalse: [nil]].
			sc notNil ifTrue: [
				st at: 2 put: (n operands at: 1) resolve; at: 3 put: sc.
				^true]]].
	(st at: 1) isNil ifTrue: [
		(st at: 6) notNil
			ifTrue: [
				(st at: 2) isNil ifTrue: [st at: 2 put: n; at: 3 put: 1. ^true].
				^false].
		st at: 1 put: n.
		^true].
	(st at: 2) isNil ifTrue: [
		st at: 2 put: n; at: 3 put: 1.
		^true].
	^false
!
canFoldAdd: n
	"Fold address arithmetic into the memory operand when it is used once in this block, or when it only adds a constant."
	| b |
	(n block == curMBlock irBlock and: [(self useCountOf: n) = 1]) ifTrue: [^true].
	b := (n operands at: 2) resolve.
	^n op == #add and: [b isConstantInt or: [(n operands at: 1) resolve isConstantInt]]
!
localSymbolOf: irInst
	| op aux |
	op := irInst op.
	aux := irInst aux.
	op == #stringAddr ifTrue: [^'L_.str.' , aux printString].
	op == #jumpTableAddr ifTrue: [^'L_.jt.' , irFn name , '.' , aux id printString].
	(aux isKindOf: LTCGlobal) ifTrue: [^abi mangleSymbol: aux name].
	(module isDefinedGlobal: aux) ifTrue: [^abi mangleSymbol: aux].
	^nil
!
localSymAndOffsetOf: irInst
	"If irInst is a non-PIE local symbol address (or symbol + non-negative 32-bit offset), answer {sym. disp}, else nil."
	| op |
	op := irInst op.
	(op == #globalAddr or: [op == #stringAddr or: [op == #jumpTableAddr]]) ifTrue: [
		(self localSymbolOf: irInst) ifNotNil: [:sym | ^{sym. 0}].
		^nil].
	op == #add ifTrue: [
		| a b |
		a := (irInst operands at: 1) resolve.
		b := (irInst operands at: 2) resolve.
		(a isConstantInt and: [b isConstantInt not]) ifTrue: [| t | t := a. a := b. b := t].
		(b isConstantInt and: [(a op == #globalAddr or: [a op == #stringAddr]) and: [
			b constantValue >= 0 and: [b constantValue < 16r20000000]]]) ifTrue: [
			(self localSymbolOf: a) ifNotNil: [:sym | ^{sym. b constantValue}]]].
	^nil
!
memFor: ptrIR offset: off type: t uses: usesOC
	"Answer an LTCX86Mem for ptrIR + off, appending its base and index vregs to usesOC."
	| st mem |
	st := self foldAddress: ptrIR offset: off.
	mem := LTCX86Mem type: t.
	mem scale: (st at: 3); disp: (st at: 4); sym: (st at: 5); alloca: (st at: 6).
	(st at: 1) notNil ifTrue: [
		usesOC add: ((st at: 1) == #gbr ifTrue: [self gpr: gbrReg] ifFalse: [self ensureValue: (st at: 1)]).
		mem baseIdx: usesOC size].
	(st at: 2) notNil ifTrue: [
		usesOC add: (self ensureValue: (st at: 2)).
		mem indexIdx: usesOC size].
	^mem
!
addressRegsOf: mem in: usesArray
	| regs |
	regs := OrderedCollection new: 2.
	mem baseIdx > 0 ifTrue: [regs add: (usesArray at: mem baseIdx)].
	mem indexIdx > 0 ifTrue: [regs add: (usesArray at: mem indexIdx)].
	^regs
!
lowerLoad: inst
	| uses mem dst off |
	dst := self vregFor: inst.
	off := inst aux isInteger ifTrue: [inst aux] ifFalse: [0].
	uses := OrderedCollection new: 2.
	mem := self memFor: inst operands first offset: off type: inst type uses: uses.
	self emit: (inst type == #v128 ifTrue: [#loadX] ifFalse: [#load]) defs: {dst} uses: uses asArray imm: nil aux: mem
!
lowerSplat8: inst
	"Broadcast a byte: (b & 0xFF) * 0x01010101 into lane 0, then PSHUFD 0."
	| t dst |
	t := mFn newVReg: #gpr is64: false.
	self emit: #zext8 defs: {t} uses: {self ensureValue: inst operands first} imm: nil aux: #w.
	self emit: #imulImm defs: {t} uses: {t} imm: 16r01010101 aux: #w.
	dst := self vregFor: inst.
	self emit: #movqToX defs: {dst} uses: {t} imm: nil aux: #s.
	self emit: #pshufd0 defs: {dst} uses: {dst} imm: nil aux: nil
!
lowerStore: inst
	| val t uses mem |
	val := (inst operands at: 2) resolve.
	t := val type.
	(self tryLowerReadModifyWrite: inst value: val) ifTrue: [^self].
	uses := OrderedCollection new: 3.
	(val isConstantInt and: [(LTCType byteSize: t) < 8 or: [(self immFor: val constantValue width: #x) notNil]])
		ifTrue: [
			| imm |
			imm := self immFor: val constantValue width: (self cmpWidthOf: t).
			mem := self memFor: inst operands first offset: (inst aux ifNil: [0]) type: t uses: uses.
			self emit: #storeImm defs: #() uses: uses asArray imm: imm aux: mem]
		ifFalse: [
			uses add: (self ensureValue: val).
			mem := self memFor: inst operands first offset: (inst aux ifNil: [0]) type: t uses: uses.
			self emit: #store defs: #() uses: uses asArray imm: nil aux: mem]
!
tryLowerReadModifyWrite: inst value: val
	"store(p, op(load(p), x)) -> op [p], x (load and op used once, nothing writing memory in between)."
	| op ld x ptr off w uses mem |
	op := val op.
	((#(#add #sub #and #or #xor) includes: op) and: [(self useCountOf: val) = 1 and: [val block == inst block and: [
		(LTCType byteSize: val type) >= 4]]]) ifFalse: [^false].
	ptr := inst operands first resolve.
	off := inst aux ifNil: [0].
	ld := nil.
	{1. 2} do: [:i |
		| cand |
		cand := (val operands at: i) resolve.
		(ld isNil and: [(i = 1 or: [op ~~ #sub]) and: [cand op == #load and: [cand operands first resolve == ptr and: [
			(cand aux ifNil: [0]) = off and: [cand type == val type and: [(self fusibleLoad: cand) notNil]]]]]]) ifTrue: [
			ld := cand.
			x := (val operands at: 3 - i) resolve]].
	ld isNil ifTrue: [^false].
	w := self widthOf: val type.
	uses := OrderedCollection new: 3.
	(x isConstantInt and: [(self immFor: x constantValue width: w) notNil])
		ifTrue: [
			mem := self memFor: ptr offset: off type: val type uses: uses.
			self emit: #rmwImm defs: #() uses: uses asArray imm: {op. self immFor: x constantValue width: w} aux: mem]
		ifFalse: [
			uses add: (self ensureValue: x).
			mem := self memFor: ptr offset: off type: val type uses: uses.
			self emit: #rmw defs: #() uses: uses asArray imm: op aux: mem].
	^true
!
lowerAtomicStore: inst
	"Relaxed store is a plain aligned mov on x86-64 TSO; seq_cst/release uses XCHG."
	| val t uses mem tmp |
	inst aux == #relaxed ifTrue: [
		val := (inst operands at: 2) resolve.
		t := val type.
		uses := OrderedCollection new: 3.
		uses add: (self ensureValue: val).
		mem := self memFor: inst operands first offset: 0 type: t uses: uses.
		self emit: #store defs: #() uses: uses asArray imm: nil aux: mem.
		self keep: (self addressRegsOf: mem in: uses asArray).
		^self].
	val := (inst operands at: 2) resolve.
	t := val type.
	uses := OrderedCollection new: 3.
	uses add: (self ensureValue: val).
	mem := self memFor: inst operands first offset: 0 type: t uses: uses.
	tmp := mFn newVReg: #gpr is64: (LTCType is64Bit: t).
	self emit: #xchg defs: {tmp} uses: uses asArray imm: nil aux: mem.
	self keep: (self addressRegsOf: mem in: uses asArray)
!
lowerAtomicXchg: inst
	| uses mem dst |
	dst := self vregFor: inst.
	uses := OrderedCollection new: 3.
	uses add: (self ensureValue: (inst operands at: 2)).
	mem := self memFor: inst operands first offset: 0 type: inst type uses: uses.
	self emit: #xchg defs: {dst} uses: uses asArray imm: nil aux: mem.
	self keep: (self addressRegsOf: mem in: uses asArray)
!
lowerCycleCounter: inst
	| lo hi dst |
	self emit: #rdtsc defs: {self gpr: 0. self gpr: 2} uses: #() imm: nil aux: nil.
	lo := mFn newVReg: #gpr is64: true.
	hi := mFn newVReg: #gpr is64: true.
	lo hint: 0.
	self emit: #mov defs: {lo} uses: {self gpr: 0} imm: nil aux: #w.
	self emit: #mov defs: {hi} uses: {self gpr: 2} imm: nil aux: #w.
	self emit: #shlImm defs: {hi} uses: {hi} imm: 32 aux: #x.
	dst := self vregFor: inst.
	dst hint: lo.
	self emit: #or defs: {dst} uses: {lo. hi} imm: nil aux: #x
!
lowerMemsetZero: inst
	| sz off ptr fz gz |
	sz := inst aux.
	off := 0.
	ptr := inst operands first.
	sz >= 16 ifTrue: [
		fz := mFn newVReg: #fpr is64: true.
		self emit: #fzero defs: {fz} uses: #() imm: nil aux: nil.
		[off + 16 <= sz] whileTrue: [
			| uses mem |
			uses := OrderedCollection with: fz.
			mem := self memFor: ptr offset: off type: #f64 uses: uses.
			self emit: #storeX defs: #() uses: uses asArray imm: nil aux: mem.
			off := off + 16]].
	sz - off >= 8 ifTrue: [
		gz := self materializeIntConst: 0 type: #u64].
	#(8 4 2 1) do: [:chunk |
		[off + chunk <= sz] whileTrue: [
			| uses mem t |
			t := LTCType unsignedOfSize: chunk.
			uses := OrderedCollection new.
			gz notNil
				ifTrue: [
					uses add: gz.
					mem := self memFor: ptr offset: off type: t uses: uses.
					self emit: #store defs: #() uses: uses asArray imm: nil aux: mem]
				ifFalse: [
					mem := self memFor: ptr offset: off type: t uses: uses.
					self emit: #storeImm defs: #() uses: uses asArray imm: 0 aux: mem].
			off := off + chunk]]
!
lowerFillWords: inst
	"rep stosq (short counts: a store loop): rdi = start, rcx = count, rax = value; rdi and rcx are clobbered."
	| ptrVR cntVR valVR rdi rcx rax |
	ptrVR := self ensureValue: (inst operands at: 1).
	cntVR := self ensureValue: (inst operands at: 2).
	valVR := self ensureValue: (inst operands at: 3).
	rdi := self gpr: 7.
	rcx := self gpr: 1.
	rax := self gpr: 0.
	self emit: #parCopy defs: {rdi. rcx. rax} uses: {ptrVR. cntVR. valVR} imm: nil aux: nil.
	self emit: #fillWords defs: {rdi. rcx} uses: {rdi. rcx. rax} imm: nil aux: nil.
	self keep: {rdi. rcx}
!
lowerMemcpy: inst
	| sz off dst src |
	sz := inst aux.
	dst := inst operands first.
	src := inst operands at: 2.
	sz > 128 ifTrue: [
		| dVR sVR nVR |
		dVR := self ensureValue: dst.
		sVR := self ensureValue: src.
		nVR := self materializeIntConst: sz type: #u64.
		self emit: #mov defs: {self gpr: 7} uses: {dVR} imm: nil aux: #x.
		self emit: #mov defs: {self gpr: 6} uses: {sVR} imm: nil aux: #x.
		self emit: #mov defs: {self gpr: 2} uses: {nVR} imm: nil aux: #x.
		module noteExtern: 'memcpy'.
		self emitCall: #call defs: #() uses: {self gpr: 7. self gpr: 6. self gpr: 2} imm: true aux: (abi mangleSymbol: 'memcpy').
		^self].
	off := 0.
	[off + 16 <= sz] whileTrue: [
		| t uses mem |
		t := mFn newVReg: #fpr is64: true.
		uses := OrderedCollection new.
		mem := self memFor: src offset: off type: #f64 uses: uses.
		self emit: #loadX defs: {t} uses: uses asArray imm: nil aux: mem.
		uses := OrderedCollection with: t.
		mem := self memFor: dst offset: off type: #f64 uses: uses.
		self emit: #storeX defs: #() uses: uses asArray imm: nil aux: mem.
		off := off + 16].
	#(8 4 2 1) do: [:chunk |
		[off + chunk <= sz] whileTrue: [
			| t ty uses mem |
			ty := LTCType unsignedOfSize: chunk.
			t := mFn newVReg: #gpr is64: chunk = 8.
			uses := OrderedCollection new.
			mem := self memFor: src offset: off type: ty uses: uses.
			self emit: #load defs: {t} uses: uses asArray imm: nil aux: mem.
			uses := OrderedCollection with: t.
			mem := self memFor: dst offset: off type: ty uses: uses.
			self emit: #store defs: #() uses: uses asArray imm: nil aux: mem.
			off := off + chunk]]
! !

!LTCAmd64Lower methodsFor: 'lowering arithmetic and casts'!
lowerIntBinary: inst
	| op w dst a b |
	op := inst op.
	w := self widthOf: inst type.
	dst := self vregFor: inst.
	a := (inst operands at: 1) resolve.
	b := (inst operands at: 2) resolve.
	((#(#add #mul #and #or #xor) includes: op) and: [a isConstantInt and: [b isConstantInt not]]) ifTrue: [
		| tmp |
		tmp := a.
		a := b.
		b := tmp].
	op == #add ifTrue: [^self lowerAdd: dst a: a b: b width: w].
	op == #sub ifTrue: [^self lowerSub: dst a: a b: b width: w].
	op == #mul ifTrue: [^self lowerMul: dst a: a b: b width: w].
	(op == #and or: [op == #or or: [op == #xor]]) ifTrue: [^self lowerLogic: op dst: dst a: a b: b width: w type: inst type].
	(op == #shl or: [op == #lshr or: [op == #ashr]]) ifTrue: [^self lowerShift: op dst: dst a: a b: b width: w].
	^self lowerDivRem: op dst: dst a: a b: b width: w
!
lowerAdd: dst a: a b: b width: w
	| aVR |
	b isConstantInt ifTrue: [
		(self immFor: b constantValue width: w) ifNotNil: [:imm |
			"add(localGlobalAddr, const) -> rematerializable mov r32, sym+const"
			(w == #x and: [(a op == #globalAddr or: [a op == #stringAddr]) and: [(self fitsS32: b constantValue)]]) ifTrue: [
				(self localSymbolOf: a) ifNotNil: [:sym |
					dst rematInfo: {#globalAddr. {sym. b constantValue}. false}.
					self emit: #leaSym defs: {dst} uses: #() imm: false aux: {sym. b constantValue}.
					^self]].
			"add(add(base, idx[*scale]), imm) or add(shl(x, 1), imm) -> single LEA"
			((self useCountOf: a) = 1 and: [a block == curMBlock irBlock]) ifTrue: [
				(a op == #shl and: [(a operands at: 2) resolve isConstantInt and: [(a operands at: 2) resolve constantValue = 1]]) ifTrue: [
					| xVR mem |
					xVR := self ensureValue: (a operands at: 1).
					mem := LTCX86Mem type: (w == #x ifTrue: [#i64] ifFalse: [#i32]).
					mem baseIdx: 1; indexIdx: 2; scale: 1; disp: imm.
					self emit: #lea defs: {dst} uses: {xVR. xVR} imm: nil aux: mem.
					^self].
				a op == #add ifTrue: [
					| a1 a2 |
					a1 := (a operands at: 1) resolve.
					a2 := (a operands at: 2) resolve.
					(a1 isConstantInt not and: [a2 isConstantInt not]) ifTrue: [
						| baseVR idxVR sc mem |
						sc := nil.
						((self scaleOfIndexTerm: a2) notNil and: [(self useCountOf: a2) = 1])
							ifTrue: [sc := self scaleOfIndexTerm: a2. baseVR := self ensureValue: a1. idxVR := self ensureValue: (a2 operands at: 1)]
							ifFalse: [
								((self scaleOfIndexTerm: a1) notNil and: [(self useCountOf: a1) = 1])
									ifTrue: [sc := self scaleOfIndexTerm: a1. baseVR := self ensureValue: a2. idxVR := self ensureValue: (a1 operands at: 1)]
									ifFalse: [sc := 1. baseVR := self ensureValue: a1. idxVR := self ensureValue: a2]].
						mem := LTCX86Mem type: (w == #x ifTrue: [#i64] ifFalse: [#i32]).
						mem baseIdx: 1; indexIdx: 2; scale: sc; disp: imm.
						self emit: #lea defs: {dst} uses: {baseVR. idxVR} imm: nil aux: mem.
						^self]]].
			aVR := self ensureValue: a.
			dst hint isNil ifTrue: [dst hint: aVR].
			self emit: #addImm defs: {dst} uses: {aVR} imm: imm aux: w.
			^self]].
	"add(x, localSym+disp) -> single LEA [x + sym + disp] or [idx*scale + sym + disp]"
	w == #x ifTrue: [
		{{a. b}. {b. a}} do: [:pair |
			(self localSymAndOffsetOf: pair first) ifNotNil: [:symOff |
				| valSide sc mem |
				valSide := pair last.
				valSide isConstantInt ifFalse: [
					sc := self scaleOfIndexTerm: valSide.
					(sc notNil and: [(self useCountOf: valSide) = 1 and: [valSide block == curMBlock irBlock]]) ifTrue: [
						mem := LTCX86Mem type: #i64.
						mem indexIdx: 1; scale: sc; sym: symOff first; disp: symOff last.
						self emit: #lea defs: {dst} uses: {self ensureValue: (valSide operands at: 1)} imm: nil aux: mem.
						^self].
					mem := LTCX86Mem type: #i64.
					mem baseIdx: 1; sym: symOff first; disp: symOff last.
					self emit: #lea defs: {dst} uses: {self ensureValue: valSide} imm: nil aux: mem.
					^self]]]].
	"add(a, shl(x, 1..3)) / add(a, mul(x, 2|4|8)) -> LEA [a + x*scale]"
	{{a. b}. {b. a}} do: [:pair |
		| base scaled sc |
		base := pair first.
		scaled := pair last.
		sc := self scaleOfIndexTerm: scaled.
		(sc notNil and: [(self useCountOf: scaled) = 1]) ifTrue: [
			| mem |
			mem := LTCX86Mem type: (w == #x ifTrue: [#i64] ifFalse: [#i32]).
			mem baseIdx: 1; indexIdx: 2; scale: sc.
			self emit: #lea defs: {dst} uses: {self ensureValue: base. self ensureValue: (scaled operands at: 1)} imm: nil aux: mem.
			^self]].
	(self tryLowerLoadOp: #add dst: dst a: a b: b width: w commutative: true) ifTrue: [^self].
	aVR := self ensureValue: a.
	dst hint isNil ifTrue: [dst hint: aVR].
	self emit: #add defs: {dst} uses: {aVR. self ensureValue: b} imm: nil aux: w
!
tryLowerLoadOp: op dst: dst a: a b: b width: w commutative: isComm
	"dst = a op load(m) -> dst = a; op dst, [m] (dst kept apart from m's registers)."
	| ld x uses mem xVR |
	ld := self fusibleLoad: b.
	x := a.
	(ld isNil and: [isComm]) ifTrue: [
		ld := self fusibleLoad: a.
		x := b].
	(ld isNil or: [(self widthOf: ld type) ~~ w or: [(LTCType byteSize: ld type) < 4]]) ifTrue: [^false].
	xVR := self ensureValue: x.
	uses := OrderedCollection with: xVR.
	mem := self memOfLoad: ld uses: uses.
	dst hint isNil ifTrue: [dst hint: xVR].
	self emit: #aluM defs: {dst} uses: uses asArray imm: op aux: mem.
	self keep: (self addressRegsOf: mem in: uses asArray).
	^true
!
scaleOfIndexTerm: irInst
	| c |
	(irInst op == #shl or: [irInst op == #mul]) ifFalse: [^nil].
	c := (irInst operands at: 2) resolve.
	c isConstantInt ifFalse: [^nil].
	irInst op == #shl ifTrue: [
		^(c constantValue between: 1 and: 3) ifTrue: [1 bitShift: c constantValue] ifFalse: [nil]].
	^(#(2 4 8) includes: c constantValue) ifTrue: [c constantValue] ifFalse: [nil]
!
lowerSub: dst a: a b: b width: w
	| aVR |
	b isConstantInt ifTrue: [
		(self immFor: b constantValue negated width: w) ifNotNil: [:imm |
			aVR := self ensureValue: a.
			dst hint isNil ifTrue: [dst hint: aVR].
			self emit: #addImm defs: {dst} uses: {aVR} imm: imm aux: w.
			^self].
		(self immFor: b constantValue width: w) ifNotNil: [:imm |
			aVR := self ensureValue: a.
			dst hint isNil ifTrue: [dst hint: aVR].
			self emit: #subImm defs: {dst} uses: {aVR} imm: imm aux: w.
			^self]].
	(w == #x and: [a isConstantInt not]) ifTrue: [
		(self localSymAndOffsetOf: b) ifNotNil: [:symOff |
			aVR := self ensureValue: a.
			dst hint isNil ifTrue: [dst hint: aVR].
			self emit: #subImm defs: {dst} uses: {aVR} imm: symOff aux: #x.
			^self]].
	(a isConstantInt and: [a constantValue = 0]) ifTrue: [
		| bVR |
		bVR := self ensureValue: b.
		dst hint isNil ifTrue: [dst hint: bVR].
		self emit: #neg defs: {dst} uses: {bVR} imm: nil aux: w.
		^self].
	(self tryLowerLoadOp: #sub dst: dst a: a b: b width: w commutative: false) ifTrue: [^self].
	aVR := self ensureValue: a.
	dst hint isNil ifTrue: [dst hint: aVR].
	self emit: #sub defs: {dst} uses: {aVR. self ensureValue: b} imm: nil aux: w
!
lowerMul: dst a: a b: b width: w
	| aVR |
	b isConstantInt ifTrue: [
		| c |
		c := b constantValue.
		(c > 0 and: [(c bitAnd: c - 1) = 0]) ifTrue: [
			aVR := self ensureValue: a.
			c = 1
				ifTrue: [
					dst hint: aVR.
					self emit: #mov defs: {dst} uses: {aVR} imm: nil aux: w]
				ifFalse: [
					dst hint isNil ifTrue: [dst hint: aVR].
					self emit: #shlImm defs: {dst} uses: {aVR} imm: c highBit - 1 aux: w].
			^self].
		(#(3 5 9) includes: c) ifTrue: [
			| mem |
			aVR := self ensureValue: a.
			mem := LTCX86Mem type: (w == #x ifTrue: [#i64] ifFalse: [#i32]).
			mem baseIdx: 1; indexIdx: 2; scale: c - 1.
			self emit: #lea defs: {dst} uses: {aVR. aVR} imm: nil aux: mem.
			^self].
		(self immFor: c width: w) ifNotNil: [:imm |
			self emit: #imulImm defs: {dst} uses: {self ensureValue: a} imm: imm aux: w.
			^self]].
	(self tryLowerLoadOp: #imul dst: dst a: a b: b width: w commutative: true) ifTrue: [^self].
	aVR := self ensureValue: a.
	dst hint isNil ifTrue: [dst hint: aVR].
	self emit: #imul defs: {dst} uses: {aVR. self ensureValue: b} imm: nil aux: w
!
lowerLogic: op dst: dst a: a b: b width: w type: t
	| aVR |
	b isConstantInt ifTrue: [
		| c |
		c := b constantValue bitAnd: (w == #x ifTrue: [16rFFFFFFFFFFFFFFFF] ifFalse: [16rFFFFFFFF]).
		(op == #or and: [c = 1 and: [a op == #shl and: [(self useCountOf: a) = 1 and: [a block == curMBlock irBlock and: [
			(a operands at: 2) resolve isConstantInt and: [(a operands at: 2) resolve constantValue = 1]]]]]]) ifTrue: [
			| xVR mem |
			xVR := self ensureValue: (a operands at: 1).
			mem := LTCX86Mem type: (w == #x ifTrue: [#i64] ifFalse: [#i32]).
			mem baseIdx: 1; indexIdx: 2; scale: 1; disp: 1.
			self emit: #lea defs: {dst} uses: {xVR. xVR} imm: nil aux: mem.
			^self].
		op == #and ifTrue: [
			c = 16rFF ifTrue: [self emit: #zext8 defs: {dst} uses: {self ensureValue: a} imm: nil aux: #w. ^self].
			c = 16rFFFF ifTrue: [self emit: #zext16 defs: {dst} uses: {self ensureValue: a} imm: nil aux: #w. ^self].
			(c = 16rFFFFFFFF and: [w == #x]) ifTrue: [self emit: #mov defs: {dst} uses: {self ensureValue: a} imm: nil aux: #w. ^self].
			"A mask below 2^32 clears the upper half: a 32-bit AND zero-extends and needs no REX.W."
			(w == #x and: [c <= 16rFFFFFFFF]) ifTrue: [
				aVR := self ensureValue: a.
				dst hint isNil ifTrue: [dst hint: aVR].
				self emit: #andImm defs: {dst} uses: {aVR} imm: (self immFor: c width: #w) aux: #w.
				^self]].
		(self immFor: c width: w) ifNotNil: [:imm |
			aVR := self ensureValue: a.
			dst hint isNil ifTrue: [dst hint: aVR].
			self emit: (op == #and ifTrue: [#andImm] ifFalse: [op == #or ifTrue: [#orImm] ifFalse: [#xorImm]]) defs: {dst} uses: {aVR} imm: imm aux: w.
			^self]].
	"Rotate idiom: or(lshr(x, k), shl(x, W-k)) -> ROR."
	(op == #or and: [(LTCType byteSize: t) >= 4]) ifTrue: [
		| bits lsh rsh |
		bits := w == #x ifTrue: [64] ifFalse: [32].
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
					aVR := self ensureValue: rx.
					dst hint isNil ifTrue: [dst hint: aVR].
					self emit: #rorImm defs: {dst} uses: {aVR} imm: rk aux: w.
					^self]]]].
	(self tryLowerLoadOp: op dst: dst a: a b: b width: w commutative: true) ifTrue: [^self].
	aVR := self ensureValue: a.
	dst hint isNil ifTrue: [dst hint: aVR].
	self emit: op defs: {dst} uses: {aVR. self ensureValue: b} imm: nil aux: w
!
lowerShift: op dst: dst a: a b: b width: w
	| aVR rcx |
	aVR := self ensureValue: a.
	b isConstantInt ifTrue: [
		| sh |
		sh := b constantValue bitAnd: (w == #x ifTrue: [63] ifFalse: [31]).
		sh = 0 ifTrue: [
			dst hint: aVR.
			self emit: #mov defs: {dst} uses: {aVR} imm: nil aux: w.
			^self].
		dst hint isNil ifTrue: [dst hint: aVR].
		self emit: (op == #shl ifTrue: [#shlImm] ifFalse: [op == #lshr ifTrue: [#shrImm] ifFalse: [#sarImm]]) defs: {dst} uses: {aVR} imm: sh aux: w.
		^self].
	rcx := self gpr: 1.
	self emit: #mov defs: {rcx} uses: {self ensureValue: b} imm: nil aux: #x.
	dst hint isNil ifTrue: [dst hint: aVR].
	self emit: (op == #shl ifTrue: [#shlCL] ifFalse: [op == #lshr ifTrue: [#shrCL] ifFalse: [#sarCL]]) defs: {dst} uses: {aVR. rcx} imm: nil aux: w.
	self keep: {rcx}
!
lowerDivRem: op dst: dst a: a b: b width: w
	| rax rdx aVR bVR isSigned wantRem |
	"Powers of two."
	(b isConstantInt and: [b constantValue > 1 and: [(b constantValue bitAnd: b constantValue - 1) = 0]]) ifTrue: [
		| c k |
		c := b constantValue.
		k := c highBit - 1.
		op == #udiv ifTrue: [
			aVR := self ensureValue: a.
			dst hint isNil ifTrue: [dst hint: aVR].
			self emit: #shrImm defs: {dst} uses: {aVR} imm: k aux: w.
			^self].
		(op == #urem and: [(self immFor: c - 1 width: w) notNil]) ifTrue: [
			aVR := self ensureValue: a.
			dst hint isNil ifTrue: [dst hint: aVR].
			self emit: #andImm defs: {dst} uses: {aVR} imm: c - 1 aux: w.
			^self].
		(op == #sdiv and: [(self fitsS32: c - 1)]) ifTrue: [
			"t = a + (c - 1); t = a >= 0 ? a : t; dst = t >> k"
			| t mem |
			aVR := self ensureValue: a.
			t := mFn newVReg: #gpr is64: w == #x.
			mem := LTCX86Mem type: (w == #x ifTrue: [#i64] ifFalse: [#i32]).
			mem baseIdx: 1; disp: c - 1.
			self emit: #lea defs: {t} uses: {aVR} imm: nil aux: mem.
			self emit: #test defs: #() uses: {aVR. aVR} imm: nil aux: w.
			self emit: #cmov defs: {t} uses: {t. aVR} imm: #ns aux: w.
			dst hint isNil ifTrue: [dst hint: t].
			self emit: #sarImm defs: {dst} uses: {t} imm: k aux: w.
			^self]].
	isSigned := op == #sdiv or: [op == #srem].
	wantRem := op == #srem or: [op == #urem].
	rax := self gpr: 0.
	rdx := self gpr: 2.
	aVR := self ensureValue: a.
	bVR := self ensureValue: b.
	self emit: #mov defs: {rax} uses: {aVR} imm: nil aux: #x.
	isSigned
		ifTrue: [self emit: #cqo defs: {rdx} uses: {rax} imm: nil aux: w]
		ifFalse: [self emit: #zeroRdx defs: {rdx} uses: #() imm: nil aux: nil].
	self emit: (isSigned ifTrue: [#idiv] ifFalse: [#div]) defs: {rax. rdx} uses: {rax. rdx. bVR} imm: nil aux: w.
	wantRem
		ifTrue: [
			dst hint: 2.
			self emit: #mov defs: {dst} uses: {rdx} imm: nil aux: #x.
			self keep: {rax}]
		ifFalse: [
			dst hint: 0.
			self emit: #mov defs: {dst} uses: {rax} imm: nil aux: #x.
			self keep: {rdx}]
!
lowerIntUnary: inst
	| w dst src |
	w := self widthOf: inst type.
	dst := self vregFor: inst.
	src := self ensureValue: inst operands first.
	dst hint isNil ifTrue: [dst hint: src].
	self emit: inst op defs: {dst} uses: {src} imm: nil aux: w
!
lowerFloatBinary: inst
	| op dst a b ld x |
	op := inst op.
	dst := self vregFor: inst.
	ld := self fusibleLoad: (inst operands at: 2).
	x := inst operands at: 1.
	(ld isNil and: [op == #fadd or: [op == #fmul]]) ifTrue: [
		ld := self fusibleLoad: (inst operands at: 1).
		x := inst operands at: 2].
	(ld notNil and: [ld type == inst type]) ifTrue: [
		| uses mem xVR |
		xVR := self ensureValue: x.
		uses := OrderedCollection with: xVR.
		mem := self memOfLoad: ld uses: uses.
		dst hint isNil ifTrue: [dst hint: xVR].
		self emit: #faluM defs: {dst} uses: uses asArray imm: op aux: mem.
		^self].
	a := self ensureValue: (inst operands at: 1).
	b := self ensureValue: (inst operands at: 2).
	dst hint isNil ifTrue: [dst hint: a].
	self emit: op defs: {dst} uses: {a. b} imm: nil aux: (self fSym: inst type)
!
lowerFloatUnary: inst
	| op t dst src |
	op := inst op.
	t := inst type.
	dst := self vregFor: inst.
	src := self ensureValue: inst operands first.
	op == #fsqrt ifTrue: [
		self emit: #fsqrt defs: {dst} uses: {src} imm: nil aux: (self fSym: t).
		^self].
	op == #ftrunc ifTrue: [
		module noteExtern: (t == #f64 ifTrue: ['trunc'] ifFalse: ['truncf']).
		self emit: #fmov defs: {self fpr: 0} uses: {src} imm: nil aux: (self fSym: t).
		self emitCall: #call defs: {self fpr: 0} uses: {self fpr: 0} imm: true aux: (abi mangleSymbol: (t == #f64 ifTrue: ['trunc'] ifFalse: ['truncf'])).
		dst hint: 32.
		self emit: #fmov defs: {dst} uses: {self fpr: 0} imm: nil aux: (self fSym: t).
		^self].
	"fneg: XOR with the sign bit; fabs: AND with its complement (16-byte literals for the packed ops)."
	dst hint isNil ifTrue: [dst hint: src].
	self emit: (op == #fneg ifTrue: [#fxorM] ifFalse: [#fandM]) defs: {dst} uses: {src} imm: nil aux: ((LTCX86Mem type: t) sym: (self signMaskSymbol: t abs: op == #fabs); yourself)
!
signMaskSymbol: t abs: isAbs
	| bytes lane |
	bytes := ByteArray new: 16.
	t == #f64
		ifTrue: [
			lane := isAbs ifTrue: [16r7FFFFFFFFFFFFFFF] ifFalse: [16r8000000000000000].
			bytes uint64At: 1 put: lane; uint64At: 9 put: lane]
		ifFalse: [
			lane := isAbs ifTrue: [16r7FFFFFFF] ifFalse: [16r80000000].
			1 to: 13 by: 4 do: [:i | bytes uint32At: i put: lane]].
	^module internLiteral: bytes alignment: 16
!
isKnownNonNegative32: irInst
	"Whether the 32-bit value irInst has bit 31 clear (so sign- and zero-extension agree)."
	| op c |
	op := irInst op.
	irInst isConstantInt ifTrue: [^(irInst constantValue bitAnd: 16rFFFFFFFF) < 16r80000000].
	(op == #and or: [op == #lshr]) ifTrue: [
		c := (irInst operands at: 2) resolve.
		c isConstantInt ifFalse: [^false].
		op == #and ifTrue: [^(c constantValue bitAnd: 16rFFFFFFFF) < 16r80000000].
		^(c constantValue bitAnd: 31) > 0].
	op == #zext ifTrue: [^(LTCType byteSize: irInst operands first resolve type) < 4].
	(op == #load or: [op == #atomicLoad]) ifTrue: [^#(#u8 #u16 #bool) includes: irInst type].
	^#(#icmp #fcmp #ctz32 #bswap16) includes: op
!
alias: inst to: srcVR from: srcIR
	"inst's value is srcVR's: share its vreg instead of copying (unless inst already has one, or srcVR is a phi's, which parallel copies redefine)."
	| dst |
	((instVRegMap includesKey: inst) or: [srcIR op == #phi or: [srcVR isPhysical]]) ifFalse: [
		instVRegMap at: inst put: srcVR.
		^self].
	dst := self vregFor: inst.
	dst hint isNil ifTrue: [dst hint: srcVR].
	self emitCopyFrom: srcVR to: dst type: inst type
!
castIsCopy: inst from: srcIR
	"Whether the cast inst leaves srcIR's register as it is."
	| op srcT dstT |
	op := inst op.
	srcT := srcIR type.
	dstT := inst type.
	op == #zext ifTrue: [^self isNaturallyZeroExtended: srcIR].
	op == #sext ifTrue: [
		^((LTCType is64Bit: dstT) not and: [self isNaturallySignExtended32: srcIR]) or: [
			((LTCType is64Bit: dstT) and: [self isNaturallySignExtended64: srcIR]) or: [
				(LTCType byteSize: srcT) = 4 and: [(self isNaturallyZeroExtended: srcIR) and: [self isKnownNonNegative32: srcIR]]]]].
	op == #trunc ifTrue: [
		(skippableTruncs notNil and: [skippableTruncs includes: inst]) ifTrue: [^true].
		^dstT ~~ #bool and: [(LTCType byteSize: dstT) >= 4 and: [
			(srcIR op == #and and: [(srcIR operands at: 2) resolve isConstantInt and: [
				(srcIR operands at: 2) resolve constantValue >= 0 and: [(srcIR operands at: 2) resolve constantValue <= 16rFFFFFFFF]]]) or: [
			srcIR op == #lshr and: [(srcIR operands at: 2) resolve isConstantInt and: [(srcIR operands at: 2) resolve constantValue >= 32]]]]]].
	op == #bitcast ifTrue: [^(LTCType isFloat: srcT) = (LTCType isFloat: dstT)].
	^false
!
lowerCast: inst
	| op srcIR srcT dstT dst src |
	op := inst op.
	srcIR := inst operands first resolve.
	srcT := srcIR type.
	dstT := inst type.
	"Fuse sext(load u8/i8/u16/i16/u32/i32) (including through a single-use same-width bitcast/trunc) into a single sign-extending load."
	(op == #sext and: [(LTCType byteSize: srcT) <= 4]) ifTrue: [
		| cand ld sz |
		sz := LTCType byteSize: srcT.
		cand := srcIR.
		((cand op == #bitcast or: [cand op == #trunc]) and: [
			(self useCountOf: cand) = 1 and: [(LTCType byteSize: cand operands first resolve type) = sz]]) ifTrue: [
			cand := cand operands first resolve].
		((ld := self fusibleLoad: cand) notNil and: [(LTCType byteSize: ld type) = sz]) ifTrue: [
			| uses mem |
			dst := self vregFor: inst.
			uses := OrderedCollection new.
			mem := self memOfLoad: ld uses: uses.
			sz = 4
				ifTrue: [
					mem type: #i32.
					self emit: #loadS32 defs: {dst} uses: uses asArray imm: nil aux: mem]
				ifFalse: [
					mem type: (sz = 1 ifTrue: [#i8] ifFalse: [#i16]).
					self emit: #load defs: {dst} uses: uses asArray imm: nil aux: mem].
			^self]].
	src := self ensureValue: srcIR.
	(self castIsCopy: inst from: srcIR) ifTrue: [^self alias: inst to: src from: srcIR].
	dst := self vregFor: inst.
	op == #zext ifTrue: [
		| sBytes |
		sBytes := LTCType byteSize: srcT.
		srcT == #bool ifTrue: [
			self emit: #zext8 defs: {dst} uses: {src} imm: nil aux: #w.
			^self].
		sBytes = 1 ifTrue: [self emit: #zext8 defs: {dst} uses: {src} imm: nil aux: #w. ^self].
		sBytes = 2 ifTrue: [self emit: #zext16 defs: {dst} uses: {src} imm: nil aux: #w. ^self].
		dst hint: src.
		self emit: #mov defs: {dst} uses: {src} imm: nil aux: #w.
		^self].
	op == #sext ifTrue: [
		| sBytes dw |
		sBytes := LTCType byteSize: srcT.
		dw := self widthOf: dstT.
		sBytes = 1 ifTrue: [self emit: #sext8 defs: {dst} uses: {src} imm: nil aux: dw. ^self].
		sBytes = 2 ifTrue: [self emit: #sext16 defs: {dst} uses: {src} imm: nil aux: dw. ^self].
		self emit: #sext32 defs: {dst} uses: {src} imm: nil aux: #x.
		^self].
	op == #trunc ifTrue: [
		| dBytes |
		dBytes := LTCType byteSize: dstT.
		dstT == #bool ifTrue: [
			dst hint isNil ifTrue: [dst hint: src].
			self emit: #andImm defs: {dst} uses: {src} imm: 1 aux: #w.
			^self].
		dBytes = 1 ifTrue: [self emit: #zext8 defs: {dst} uses: {src} imm: nil aux: #w. ^self].
		dBytes = 2 ifTrue: [self emit: #zext16 defs: {dst} uses: {src} imm: nil aux: #w. ^self].
		dst hint: src.
		self emit: #mov defs: {dst} uses: {src} imm: nil aux: #w.
		^self].
	op == #bitcast ifTrue: [
		((LTCType isFloat: srcT) and: [(LTCType isFloat: dstT) not]) ifTrue: [
			self emit: #movqFromX defs: {dst} uses: {src} imm: nil aux: (self fSym: srcT).
			^self].
		((LTCType isFloat: srcT) not and: [LTCType isFloat: dstT]) ifTrue: [
			self emit: #movqToX defs: {dst} uses: {src} imm: nil aux: (self fSym: dstT).
			^self]].
	op == #sitofp ifTrue: [
		| s |
		s := self extendNarrow: srcIR signed: true.
		self emit: #cvtsi2f defs: {dst} uses: {s} imm: nil aux: {self fSym: dstT. self widthOf: srcT}.
		^self].
	op == #uitofp ifTrue: [
		| s |
		(LTCType is64Bit: srcT) ifTrue: [
			self emit: #cvtu64f defs: {dst} uses: {src} imm: nil aux: (self fSym: dstT).
			^self].
		"Zero-extend to 64 bits, then convert as signed."
		s := mFn newVReg: #gpr is64: true.
		(LTCType byteSize: srcT) = 4
			ifTrue: [
				(self isNaturallyZeroExtended: srcIR)
					ifTrue: [s := src]
					ifFalse: [self emit: #mov defs: {s} uses: {src} imm: nil aux: #w]]
			ifFalse: [s := self extendNarrow: srcIR signed: false].
		self emit: #cvtsi2f defs: {dst} uses: {s} imm: nil aux: {self fSym: dstT. #x}.
		^self].
	op == #fptosi ifTrue: [
		self emit: #cvttf2si defs: {dst} uses: {src} imm: nil aux: {self widthOf: dstT. self fSym: srcT}.
		^self].
	op == #fptoui ifTrue: [
		(LTCType is64Bit: dstT)
			ifTrue: [
				| b |
				b := ByteArray new: 8.
				srcT == #f64
					ifTrue: [b float64At: 1 put: 9223372036854775808.0]
					ifFalse: [b := ByteArray new: 4. b float32At: 1 put: 9223372036854775808.0].
				self emit: #cvttf2u64 defs: {dst} uses: {src} imm: (module internLiteral: b alignment: b size) aux: (self fSym: srcT)]
			ifFalse: [
				| t64 |
				t64 := mFn newVReg: #gpr is64: true.
				self emit: #cvttf2si defs: {t64} uses: {src} imm: nil aux: {#x. self fSym: srcT}.
				self emit: #mov defs: {dst} uses: {t64} imm: nil aux: #w].
		^self].
	op == #fpext ifTrue: [
		self emit: #cvtf2f defs: {dst} uses: {src} imm: nil aux: #s2d.
		^self].
	op == #fptrunc ifTrue: [
		self emit: #cvtf2f defs: {dst} uses: {src} imm: nil aux: #d2s.
		^self]
! !

!LTCAmd64Lower methodsFor: 'lowering comparisons and intrinsics'!
x86IntCond: cond
	cond == #eq ifTrue: [^#e].
	cond == #ne ifTrue: [^#ne].
	cond == #slt ifTrue: [^#l].
	cond == #sle ifTrue: [^#le].
	cond == #sgt ifTrue: [^#g].
	cond == #sge ifTrue: [^#ge].
	cond == #ult ifTrue: [^#b].
	cond == #ule ifTrue: [^#be].
	cond == #ugt ifTrue: [^#a].
	cond == #uge ifTrue: [^#ae].
	self error: 'unknown int cond: ' , cond asString
!
invertX86Cond: cc
	| pairs |
	pairs := #(#e #ne #l #ge #le #g #b #ae #be #a #o #no #s #ns #p #np #feq #fne).
	1 to: pairs size by: 2 do: [:i |
		(pairs at: i) == cc ifTrue: [^pairs at: i + 1].
		(pairs at: i + 1) == cc ifTrue: [^pairs at: i]].
	self error: 'unknown x86 cond: ' , cc asString
!
emitIntCompare: aIR and: bIR
	"Emit CMP/TEST for aIR ? bIR (sub-word operands compare at their own width, loads used only here as memory operands); answer nothing."
	| w aVR ld symOff |
	w := self cmpWidthOf: aIR type.
	symOff := w == #x ifTrue: [self localSymAndOffsetOf: bIR] ifFalse: [nil].
	(ld := self fusibleLoad: aIR) notNil ifTrue: [
		| uses mem |
		uses := OrderedCollection new.
		(bIR isConstantInt and: [(self immFor: bIR constantValue width: w) notNil])
			ifTrue: [
				mem := self memOfLoad: ld uses: uses.
				self emit: #cmpMI defs: #() uses: uses asArray imm: (self immFor: bIR constantValue width: w) aux: mem]
			ifFalse: [
				symOff notNil
					ifTrue: [
						mem := self memOfLoad: ld uses: uses.
						self emit: #cmpMI defs: #() uses: uses asArray imm: symOff aux: mem]
					ifFalse: [
						uses add: (self ensureValue: bIR).
						mem := self memOfLoad: ld uses: uses.
						self emit: #cmpMR defs: #() uses: uses asArray imm: nil aux: mem]].
		^self].
	(bIR isConstantInt not and: [symOff isNil and: [(ld := self fusibleLoad: bIR) notNil]]) ifTrue: [
		| uses mem |
		uses := OrderedCollection with: (self ensureValue: aIR).
		mem := self memOfLoad: ld uses: uses.
		self emit: #cmpRM defs: #() uses: uses asArray imm: nil aux: mem.
		^self].
	aVR := self ensureValue: aIR.
	bIR isConstantInt ifTrue: [
		(self immFor: bIR constantValue width: w) ifNotNil: [:imm |
			self emit: #cmpImm defs: #() uses: {aVR} imm: imm aux: w.
			^self]].
	symOff notNil ifTrue: [
		self emit: #cmpImm defs: #() uses: {aVR} imm: symOff aux: #x.
		^self].
	self emit: #cmp defs: #() uses: {aVR. self ensureValue: bIR} imm: nil aux: w
!
emitFloatCompare: cond a: aIR b: bIR
	"Emit UCOMISS/UCOMISD and answer the x86 condition (lt/le swap operands so that NaN is false)."
	| f swap |
	f := self fSym: aIR type.
	swap := cond == #lt or: [cond == #le].
	swap
		ifTrue: [self emit: #ucomis defs: #() uses: {self ensureValue: bIR. self ensureValue: aIR} imm: nil aux: f]
		ifFalse: [self emit: #ucomis defs: #() uses: {self ensureValue: aIR. self ensureValue: bIR} imm: nil aux: f].
	cond == #eq ifTrue: [^#feq].
	cond == #ne ifTrue: [^#fne].
	(cond == #gt or: [cond == #lt]) ifTrue: [^#a].
	(cond == #ge or: [cond == #le]) ifTrue: [^#ae].
	self error: 'unknown float cond: ' , cond asString
!
lowerICmpValue: inst
	| dst cc |
	cc := self emitCompareFor: inst.
	dst := self vregFor: inst.
	self emit: #setcc defs: {dst} uses: #() imm: cc aux: nil
!
lowerFCmpValue: inst
	| dst cc |
	cc := self emitFloatCompare: inst aux a: (inst operands at: 1) resolve b: (inst operands at: 2) resolve.
	dst := self vregFor: inst.
	self emit: #setcc defs: {dst} uses: #() imm: cc aux: nil
!
emitCompareFor: icmpInst
	"Emit the flag-setting instruction(s) for an icmp and answer the x86 condition that is true when it holds."
	| a b cond w |
	a := (icmpInst operands at: 1) resolve.
	b := (icmpInst operands at: 2) resolve.
	cond := icmpInst aux.
	w := self cmpWidthOf: a type.
	(cond == #eq or: [cond == #ne]) ifTrue: [
		(a isConstantInt and: [b isConstantInt not]) ifTrue: [
			| t |
			t := a.
			a := b.
			b := t].
		(b isConstantInt and: [b constantValue = 0]) ifTrue: [
			"(x & m) == 0 -> TEST x, m; (x & y) == 0 -> TEST x, y; x == 0 -> TEST x, x"
			(a op == #and and: [(self useCountOf: a) = 1]) ifTrue: [
				| x m |
				x := (a operands at: 1) resolve.
				m := (a operands at: 2) resolve.
				(x isConstantInt and: [m isConstantInt not]) ifTrue: [| t | t := x. x := m. m := t].
				m isConstantInt
					ifTrue: [
						| mv |
						mv := m constantValue bitAnd: (w == #x ifTrue: [16rFFFFFFFFFFFFFFFF] ifFalse: [16rFFFFFFFF]).
						(mv = 1 and: [(x op == #lshr or: [x op == #ashr]) and: [(self useCountOf: x) = 1 and: [(x operands at: 2) resolve isConstantInt]]]) ifTrue: [
							| sh srcX bits |
							sh := (x operands at: 2) resolve constantValue.
							srcX := (x operands at: 1) resolve.
							bits := (LTCType byteSize: srcX type) * 8.
							(sh >= 0 and: [sh < bits]) ifTrue: [
								sh < 31 ifTrue: [
									self emit: #testImm defs: #() uses: {self ensureValue: srcX} imm: (1 bitShift: sh) aux: #w.
									^cond == #eq ifTrue: [#e] ifFalse: [#ne]].
								(bits = 64 and: [sh < 64]) ifTrue: [
									self emit: #bt defs: #() uses: {self ensureValue: srcX} imm: sh aux: #x.
									^cond == #eq ifTrue: [#ae] ifFalse: [#b]]]].
						(w == #x and: [mv > 16r7FFFFFFF and: [(mv bitAnd: mv - 1) = 0]]) ifTrue: [
							self emit: #bt defs: #() uses: {self ensureValue: x} imm: mv highBit - 1 aux: #x.
							^cond == #eq ifTrue: [#ae] ifFalse: [#b]].
						(w == #x and: [mv <= 16r7FFFFFFF]) ifTrue: [w := #w].
						(self immFor: mv width: w) ifNotNil: [:imm |
							| ld |
							(ld := self fusibleLoad: x) notNil
								ifTrue: [
									| uses mem lw |
									uses := OrderedCollection new.
									mem := self memOfLoad: ld uses: uses.
									"Test the lowest bytes that hold the mask (little-endian)."
									lw := (mv <= 16rFF or: [(LTCType byteSize: ld type) = 1]) ifTrue: [#u8] ifFalse: [
										(mv <= 16rFFFF or: [(LTCType byteSize: ld type) = 2]) ifTrue: [#u16] ifFalse: [
											(mv <= 16rFFFFFFFF or: [(LTCType byteSize: ld type) = 4]) ifTrue: [#u32] ifFalse: [#u64]]].
									mem type: lw.
									self emit: #testMI defs: #() uses: uses asArray imm: (self immFor: mv width: (self cmpWidthOf: lw)) aux: mem]
								ifFalse: [self emit: #testImm defs: #() uses: {self ensureValue: x} imm: imm aux: w].
							^cond == #eq ifTrue: [#e] ifFalse: [#ne]]]
					ifFalse: [
						self emit: #test defs: #() uses: {self ensureValue: x. self ensureValue: m} imm: nil aux: w.
						^cond == #eq ifTrue: [#e] ifFalse: [#ne]]].
			^self emitTestZero: a width: w cond: cond]].
	((a isConstantInt and: [b isConstantInt not]) or: [
		w == #x and: [b isConstantInt not and: [(self localSymAndOffsetOf: b) isNil and: [(self localSymAndOffsetOf: a) notNil]]]]) ifTrue: [
		self emitIntCompare: b and: a.
		^self x86IntCond: (self swapIRCond: cond)].
	self emitIntCompare: a and: b.
	^self x86IntCond: cond
!
emitTestZero: a width: w cond: cond
	| aVR ld |
	(ld := self fusibleLoad: a) notNil ifTrue: [
		| uses mem |
		uses := OrderedCollection new.
		mem := self memOfLoad: ld uses: uses.
		self emit: #cmpMI defs: #() uses: uses asArray imm: 0 aux: mem.
		^cond == #eq ifTrue: [#e] ifFalse: [#ne]].
	aVR := self ensureValue: a.
	self emit: #test defs: #() uses: {aVR. aVR} imm: nil aux: w.
	^cond == #eq ifTrue: [#e] ifFalse: [#ne]
!
swapIRCond: cond
	cond == #slt ifTrue: [^#sgt].
	cond == #sle ifTrue: [^#sge].
	cond == #sgt ifTrue: [^#slt].
	cond == #sge ifTrue: [^#sle].
	cond == #ult ifTrue: [^#ugt].
	cond == #ule ifTrue: [^#uge].
	cond == #ugt ifTrue: [^#ult].
	cond == #uge ifTrue: [^#ule].
	^cond
!
lowerCtz: inst is64: is64
	self emit: #tzcnt defs: {self vregFor: inst} uses: {self ensureValue: inst operands first} imm: nil aux: (is64 ifTrue: [#x] ifFalse: [#w])
!
lowerBswap16: inst
	| src dst |
	src := self ensureValue: inst operands first.
	dst := self vregFor: inst.
	self emit: #zext16 defs: {dst} uses: {src} imm: nil aux: #w.
	self emit: #rol16 defs: {dst} uses: {dst} imm: 8 aux: #w
!
lowerOverflowOp: inst
	"64-bit add/sub/mul whose overflow flag is the second result (SETO, or JO when a branch tests it directly)."
	| op aIR bIR a dst ovf setter |
	op := inst op.
	aIR := (inst operands at: 1) resolve.
	bIR := (inst operands at: 2) resolve.
	a := self ensureValue: aIR.
	dst := self vregFor: inst.
	dst hint isNil ifTrue: [dst hint: a].
	ovf := mFn newVReg: #gpr is64: false.
	inst aux: ovf.
	(op ~~ #mulOverflow and: [bIR isConstantInt and: [(self immFor: bIR constantValue width: #x) notNil]])
		ifTrue: [
			setter := self emit: (op == #addOverflow ifTrue: [#addsImm] ifFalse: [#subsImm]) defs: {dst} uses: {a} imm: (self immFor: bIR constantValue width: #x) aux: #x]
		ifFalse: [
			setter := self emit: (op == #addOverflow ifTrue: [#adds] ifFalse: [op == #subOverflow ifTrue: [#subs] ifFalse: [#imul]]) defs: {dst} uses: {a. self ensureValue: bIR} imm: nil aux: #x].
	flagSetters at: inst put: {curMBlock. setter}.
	self emit: #setcc defs: {ovf} uses: #() imm: #o aux: nil
!
lowerMul64: inst
	"lo:hi = a * b + c + d (unsigned 128-bit)."
	| a b c d lo hi rax rdx |
	a := self ensureValue: (inst operands at: 1).
	b := self ensureValue: (inst operands at: 2).
	c := self ensureValue: (inst operands at: 3).
	d := self ensureValue: (inst operands at: 4).
	lo := self vregFor: inst.
	hi := mFn newVReg: #gpr is64: true.
	inst aux: hi.
	rax := self gpr: 0.
	rdx := self gpr: 2.
	self emit: #mov defs: {rax} uses: {a} imm: nil aux: #x.
	self emit: #mulq defs: {rax. rdx} uses: {rax. b} imm: nil aux: #x.
	lo hint: 0.
	hi hint: 2.
	self emit: #mov defs: {lo} uses: {rax} imm: nil aux: #x.
	self emit: #mov defs: {hi} uses: {rdx} imm: nil aux: #x.
	self emit: #adds defs: {lo} uses: {lo. c} imm: nil aux: #x.
	self emit: #adcImm defs: {hi} uses: {hi} imm: 0 aux: #x.
	self emit: #adds defs: {lo} uses: {lo. d} imm: nil aux: #x.
	self emit: #adcImm defs: {hi} uses: {hi} imm: 0 aux: #x
!
lowerDiv128: inst
	"q, r = (hi:lo) / d with hi < d (DIV cannot trap)."
	| hi lo d q r rax rdx |
	hi := self ensureValue: (inst operands at: 1).
	lo := self ensureValue: (inst operands at: 2).
	d := self ensureValue: (inst operands at: 3).
	q := self vregFor: inst.
	r := mFn newVReg: #gpr is64: true.
	inst aux: r.
	rax := self gpr: 0.
	rdx := self gpr: 2.
	self emit: #parCopy defs: {rax. rdx} uses: {lo. hi} imm: nil aux: nil.
	self emit: #div defs: {rax. rdx} uses: {rax. rdx. d} imm: nil aux: #x.
	q hint: 0.
	r hint: 2.
	self emit: #mov defs: {q} uses: {rax} imm: nil aux: #x.
	self emit: #mov defs: {r} uses: {rdx} imm: nil aux: #x
! !

!LTCAmd64Lower methodsFor: 'lowering calls'!
canTailCall: callInst ret: retInst
	| aux isVar argTypes ngrn nsrn |
	irFn allocas isEmpty ifFalse: [^false].
	irFn pinnedRegs isEmpty ifFalse: [^false].
	aux := callInst aux.
	isVar := aux at: 2.
	isVar ifTrue: [^false].
	retInst operands isEmpty
		ifFalse: [
			(retInst operands size = 1 and: [retInst operands first resolve == callInst]) ifFalse: [^false]].
	argTypes := aux at: 4.
	ngrn := 0.
	nsrn := 0.
	argTypes do: [:at |
		(LTCType isFloat: at)
			ifTrue: [nsrn := nsrn + 1]
			ifFalse: [ngrn := ngrn + 1]].
	^ngrn <= 6 and: [nsrn <= 8]
!
lowerTailCall: inst
	| aux calleeName |
	aux := inst aux.
	calleeName := aux at: 1.
	self lowerCallCommon: inst argStart: 1 argTypes: (aux at: 4) isVariadic: false fixedCount: (aux at: 3) target: (abi mangleSymbol: calleeName) isIndirect: false isTail: true
!
lowerDirectCall: inst
	| aux calleeName |
	aux := inst aux.
	calleeName := aux at: 1.
	self lowerCallCommon: inst argStart: 1 argTypes: (aux at: 4) isVariadic: (aux at: 2) fixedCount: (aux at: 3) target: (abi mangleSymbol: calleeName) isIndirect: false isTail: false
!
lowerCallCommon: inst argStart: startIdx argTypes: argTypes isVariadic: isVar fixedCount: fixedCount target: target isIndirect: isIndirect
	^self lowerCallCommon: inst argStart: startIdx argTypes: argTypes isVariadic: isVar fixedCount: fixedCount target: target isIndirect: isIndirect isTail: false
!
lowerCallCommon: inst argStart: startIdx argTypes: argTypes isVariadic: isVar fixedCount: fixedCount target: target isIndirect: isIndirect isTail: isTail
	| argVRs ngrn nsrn stackOff regMoves stackStores callUses callDefs retT argRegs callInst |
	argRegs := self class argGPRs.
	"1. Evaluate all arguments first (sub-word integers extended to 32 bits, as C callers do)."
	argVRs := OrderedCollection new: argTypes size.
	startIdx to: inst operands size do: [:i |
		| o at |
		o := (inst operands at: i) resolve.
		at := argTypes at: i - startIdx + 1.
		((LTCType isInteger: at) and: [(LTCType byteSize: at) < 4 and: [(LTCType byteSize: o type) < 4]])
			ifTrue: [argVRs add: {self extendNarrow: o signed: (LTCType isSigned: o type). o}]
			ifFalse: [argVRs add: {nil. o}]].
	"2. Assign registers and stack slots (System V AMD64)."
	ngrn := 0.
	nsrn := 0.
	stackOff := 0.
	regMoves := OrderedCollection new.
	stackStores := OrderedCollection new.
	callUses := OrderedCollection new.
	argVRs doWithIndex: [:pair :i |
		| at |
		at := argTypes at: i.
		(LTCType isFloat: at)
			ifTrue: [
				nsrn < 8
					ifTrue: [
						regMoves add: {#fmov. self fpr: nsrn. pair. self fSym: at}.
						callUses add: (self fpr: nsrn).
						nsrn := nsrn + 1]
					ifFalse: [
						stackStores add: {pair. stackOff. at}.
						stackOff := stackOff + 8]]
			ifFalse: [
				ngrn < 6
					ifTrue: [
						regMoves add: {#mov. self gpr: (argRegs at: ngrn + 1). pair. #x}.
						callUses add: (self gpr: (argRegs at: ngrn + 1)).
						ngrn := ngrn + 1]
					ifFalse: [
						stackStores add: {pair. stackOff. at}.
						stackOff := stackOff + 8]]].
	stackOff > 0 ifTrue: [mFn outgoingArgBytes: ((stackOff + 15) bitAnd: -16)].
	"3. Stack arguments: [rsp + off]."
	stackStores do: [:st |
		| pair o mem t |
		pair := st at: 1.
		o := pair at: 2.
		t := st at: 3.
		mem := LTCX86Mem type: ((LTCType isFloat: t) ifTrue: [t] ifFalse: [#u64]).
		mem rspBased: true; disp: (st at: 2).
		(pair first isNil and: [o isConstantInt and: [(self immFor: o constantValue width: #x) notNil]])
			ifTrue: [self emit: #storeImm defs: #() uses: #() imm: (self immFor: o constantValue width: #x) aux: mem]
			ifFalse: [self emit: #store defs: #() uses: {pair first ifNil: [self ensureValue: o]} imm: nil aux: mem]].
	isIndirect ifTrue: [callUses add: target].
	"4. Register arguments."
	regMoves do: [:mv |
		| pair src o |
		pair := mv at: 3.
		o := pair at: 2.
		(pair first isNil and: [o isConstantInt and: [(mv at: 1) == #mov]])
			ifTrue: [self emitLoadIntConst: (o constantValue bitAnd: 16rFFFFFFFFFFFFFFFF) into: (mv at: 2) is64: true]
			ifFalse: [
				(pair first isNil and: [(mv at: 1) == #mov and: [(#(#globalAddr #stringAddr #funcAddr) includes: o op) and: [(instVRegMap includesKey: o) not]]])
					ifTrue: [self emitSymbolAddressOf: o into: (mv at: 2)]
					ifFalse: [
						src := pair first ifNil: [self ensureValue: o].
						src hint isNil ifTrue: [src hint: (mv at: 2) physReg].
						self emit: (mv at: 1) defs: {mv at: 2} uses: {src} imm: nil aux: (mv at: 4)]]].
	"Variadic: AL = number of vector registers used."
	isVar ifTrue: [
		self emit: #movImm defs: {self gpr: 0} uses: #() imm: nsrn aux: #w.
		callUses add: (self gpr: 0)].
	isTail ifTrue: [
		self emit: #tailCall defs: #() uses: callUses asArray imm: (module isDefinedFunction: (inst aux at: 1)) not aux: target.
		^self].
	"5. The call."
	retT := inst type.
	callDefs := retT == #void
		ifTrue: [#()]
		ifFalse: [(LTCType isFloat: retT) ifTrue: [{self fpr: 0}] ifFalse: [{self gpr: 0}]].
	callInst := isIndirect
		ifTrue: [self emitCall: #callInd defs: callDefs uses: callUses asArray imm: nil aux: nil]
		ifFalse: [self emitCall: #call defs: callDefs uses: callUses asArray imm: (module isDefinedFunction: (inst aux at: 1)) not aux: target].
	"6. Result."
	retT ~~ #void ifTrue: [
		| dst |
		dst := self vregFor: inst.
		(LTCType isFloat: retT)
			ifTrue: [
				dst hint: 32.
				self emit: #fmov defs: {dst} uses: {self fpr: 0} imm: nil aux: (self fSym: retT)]
			ifFalse: [
				dst hint: 0.
				self emit: #mov defs: {dst} uses: {self gpr: 0} imm: nil aux: #x]]
! !

!LTCAmd64Lower methodsFor: 'lowering control flow'!
emitBranchOn: cc taken: takenMB fallthrough: invertBranch falseMB: fMB fIR: fIR next: nextIRBlock
	self emit: #bcond defs: #() uses: #() imm: cc aux: takenMB.
	(invertBranch not and: [fIR ~~ nextIRBlock]) ifTrue: [
		self emit: #b defs: #() uses: #() imm: nil aux: fMB]
!
lowerCbr: inst fallthrough: nextIRBlock
	| cond tIR fIR tMB fMB invertBranch branchTarget cc |
	cond := inst operands first resolve.
	tIR := inst aux at: 1.
	fIR := inst aux at: 2.
	tMB := blockMap at: tIR.
	fMB := blockMap at: fIR.
	tIR == nextIRBlock
		ifTrue: [
			invertBranch := true.
			branchTarget := fMB]
		ifFalse: [
			invertBranch := false.
			branchTarget := tMB].
	cc := nil.
	cond op == #icmp ifTrue: [cc := self emitCompareFor: cond].
	cond op == #fcmp ifTrue: [cc := self emitFloatCompare: cond aux a: (cond operands at: 1) resolve b: (cond operands at: 2) resolve].
	(cc isNil and: [cond op == #extractSecond]) ifTrue: [
		(self overflowFlagsIntactFor: cond operands first resolve) ifTrue: [cc := #o]].
	cc isNil ifTrue: [
		| c |
		c := self ensureValue: cond.
		self emit: #test defs: #() uses: {c. c} imm: nil aux: (self cmpWidthOf: cond type).
		cc := #ne].
	invertBranch ifTrue: [cc := self invertX86Cond: cc].
	self emitBranchOn: cc taken: branchTarget fallthrough: invertBranch falseMB: fMB fIR: fIR next: nextIRBlock
!
overflowFlagsIntactFor: ovfInst
	"Whether the flags of ovfInst's add/sub/imul are still those the current block ends with."
	| entry insts idx |
	entry := flagSetters at: ovfInst ifAbsent: [^false].
	entry first == curMBlock ifFalse: [^false].
	insts := curMBlock instructions.
	idx := insts identityIndexOf: entry last.
	idx = 0 ifTrue: [^false].
	idx + 1 to: insts size do: [:i |
		(self isFlagNeutral: (insts at: i)) ifFalse: [^false]].
	^true
!
lowerSwitch: inst fallthrough: nextIRBlock
	| valIR cases defIR defMB valVR w minV maxV span |
	valIR := inst operands first resolve.
	cases := inst aux at: 1.
	defIR := inst aux at: 2.
	defMB := blockMap at: defIR.
	cases isEmpty ifTrue: [
		defIR == nextIRBlock ifFalse: [self emit: #b defs: #() uses: #() imm: nil aux: defMB].
		^self].
	w := self cmpWidthOf: valIR type.
	minV := cases first key.
	maxV := cases first key.
	cases do: [:c |
		c key < minV ifTrue: [minV := c key].
		c key > maxV ifTrue: [maxV := c key]].
	span := maxV - minV + 1.
	(cases size >= 5 and: [span <= (cases size * 2) and: [span <= 512]]) ifTrue: [
		| targets jt idxVR v32 |
		targets := Array new: span withAll: defMB.
		cases do: [:c | targets at: (c key - minV + 1) put: (blockMap at: c value)].
		jt := irFn newJumpTable: targets.
		v32 := (LTCType byteSize: valIR type) < 4
			ifTrue: [self extendNarrow: valIR signed: (LTCType isSigned: valIR type)]
			ifFalse: [self ensureValue: valIR].
		w := w == #x ifTrue: [#x] ifFalse: [#w].
		idxVR := mFn newVReg: #gpr is64: true.
		minV = 0
			ifTrue: [self emit: #mov defs: {idxVR} uses: {v32} imm: nil aux: w]
			ifFalse: [self emit: #addImm defs: {idxVR} uses: {v32} imm: (self immFor: minV negated width: w) aux: w].
		self emit: #cmpImm defs: #() uses: {idxVR} imm: span aux: w.
		self emit: #bcond defs: #() uses: #() imm: #ae aux: defMB.
		self emit: #br defs: #() uses: {idxVR} imm: nil aux: jt.
		^self].
	valVR := self ensureValue: valIR.
	cases do: [:c |
		(self immFor: c key width: w)
			ifNotNil: [:imm | self emit: #cmpImm defs: #() uses: {valVR} imm: imm aux: w]
			ifNil: [self emit: #cmp defs: #() uses: {valVR. self materializeIntConst: c key type: valIR type} imm: nil aux: w].
		self emit: #bcond defs: #() uses: #() imm: #e aux: (blockMap at: c value)].
	defIR == nextIRBlock ifFalse: [self emit: #b defs: #() uses: #() imm: nil aux: defMB]
!
lowerComputedGoto: inst
	| idxIR idxVR |
	idxIR := inst operands first resolve.
	idxVR := self ensureValue: idxIR.
	((LTCType is64Bit: idxIR type) or: [self isNaturallyZeroExtended: idxIR]) ifFalse: [
		| z |
		z := mFn newVReg: #gpr is64: true.
		self emit: #mov defs: {z} uses: {idxVR} imm: nil aux: #w.
		idxVR := z].
	self emit: #br defs: #() uses: {idxVR} imm: nil aux: inst aux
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
					rv hint isNil ifTrue: [rv hint: 32].
					self emit: #fmov defs: {self fpr: 0} uses: {rv} imm: nil aux: (self fSym: retT).
					self emit: #ret defs: #() uses: {self fpr: 0} imm: nil aux: nil]
				ifFalse: [
					rv hint isNil ifTrue: [rv hint: 0].
					self emit: #mov defs: {self gpr: 0} uses: {rv} imm: nil aux: #x.
					self emit: #ret defs: #() uses: {self gpr: 0} imm: nil aux: nil]]
! !
