LTCRegAlloc subclass: #LTCAmd64RegAlloc
	instanceVariableNames: 'pushBytes'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCAmd64RegAlloc comment: 'I allocate registers for x86-64 Machine IR (LTCAmd64Lower) with LTCRegAlloc''s linear scan: System V pools (rbx rbp r12-r15 callee-saved, no callee-saved XMM), r10/r11 and xmm14/xmm15 as spill scratch, fixed registers busy from their def through every use, and push/pop frames with RSP-relative spill slots.'!

!LTCAmd64RegAlloc methodsFor: 'pipeline'!
allocateFunction: anLTCMFunction
	mFn := anLTCMFunction.
	irFn := mFn irFunction.
	mFn blocks isEmpty ifTrue: [^mFn].
	numVRegs := mFn vregs size.
	self initRegisterPools.
	hasCalls := false.
	spillCount := 0.
	callLiveMap := IdentityDictionary new.
	self computeLivenessAndIntervals.
	self coalesceCopies.
	self runLinearScan.
	self layoutStackFrame.
	self rewriteAllBlocks.
	self insertPrologueAndEpilogue.
	^mFn
! !

!LTCAmd64RegAlloc methodsFor: 'coalescing'!
coalesceCopies
	"Merge the vregs of copies, phi copies and two-address operations whose live ranges do not overlap, hottest first, so they share a register and the copy disappears."
	| weights cands order parent find byId pos defPos usePos ends exact |
	weights := self computeBlockWeights: mFn blocks.
	cands := OrderedCollection new.
	defPos := Array new: numVRegs.
	usePos := Array new: numVRegs.
	ends := Set new.
	pos := 0.
	mFn blocks doWithIndex: [:blk :bi |
		| w |
		w := weights at: bi.
		blk instructions do: [:inst |
			| op |
			pos := pos + 1.
			op := inst op.
			inst defs do: [:d | d isVirtual ifTrue: [((defPos at: d id) ifNil: [defPos at: d id put: Set new]) add: pos]].
			inst uses do: [:u | u isVirtual ifTrue: [((usePos at: u id) ifNil: [usePos at: u id put: Set new]) add: pos]].
			((op == #mov and: [inst aux == #x]) or: [op == #fmov]) ifTrue: [
				cands add: {w * 4. inst defs first. inst uses first}].
			op == #parCopy ifTrue: [
				1 to: inst defs size do: [:i | cands add: {w * 4. inst defs at: i. inst uses at: i}]].
			((self isTwoAddress: op) and: [inst defs notEmpty and: [inst uses notEmpty]]) ifTrue: [
				| tw |
				tw := (op == #add or: [op == #addImm]) ifTrue: [w] ifFalse: [w * 2].
				cands add: {tw. inst defs first. inst uses first}.
				((self isCommutativeTwoAddress: op) and: [inst uses size >= 2]) ifTrue: [
					cands add: {tw. inst defs first. inst uses at: 2}]]].
		ends add: pos].
	byId := Array new: numVRegs.
	mFn vregs do: [:vr | byId at: vr id put: vr].
	exact := self exactRangesWithDefs: defPos uses: usePos ends: ends.
	self coalescePinnedCopies: cands exact: exact defs: defPos uses: usePos.
	cands := cands select: [:c |
		(c at: 2) isVirtual and: [(c at: 3) isVirtual and: [(c at: 2) regClass == (c at: 3) regClass and: [
			(intervals at: (c at: 2) id) notNil and: [(intervals at: (c at: 3) id) notNil]]]]].
	cands isEmpty ifTrue: [^self].
	cands := cands asArray.
	order := (1 to: cands size) asSortedCollection: [:a :b |
		(cands at: a) first > (cands at: b) first or: [(cands at: a) first = (cands at: b) first and: [a <= b]]].
	parent := (0 to: numVRegs) asArray.
	find := [:id |
		| r |
		r := id.
		[(parent at: r + 1) ~= r] whileTrue: [r := parent at: r + 1].
		r].
	order do: [:ci |
		| c rd rs |
		c := cands at: ci.
		rd := find value: (c at: 2) id.
		rs := find value: (c at: 3) id.
		(rd ~= rs and: [(exact at: rd) notNil and: [(exact at: rs) notNil and: [
			(self ranges: (exact at: rd) overlap: (exact at: rs)) not and: [
				(defPos at: rd) isNil or: [(defPos at: rs) isNil or: [((defPos at: rd) includesAny: (defPos at: rs)) not]]]]]]) ifTrue: [
			| vd vs keepRemat |
			vd := byId at: rd.
			vs := byId at: rs.
			keepRemat := vd rematInfo = vs rematInfo
				or: [(vd rematInfo isNil or: [(usePos at: rd) isNil or: [(usePos at: rd) size <= 1]])
					and: [vs rematInfo isNil or: [(usePos at: rs) isNil or: [(usePos at: rs) size <= 1]]]].
			keepRemat ifTrue: [
				(intervals at: rd) absorb: (intervals at: rs).
				intervals at: rs put: nil.
				exact at: rd put: ((exact at: rd) , (exact at: rs) asSortedCollection: [:a :b | a key <= b key]) asArray.
				exact at: rs put: nil.
				(defPos at: rs) notNil ifTrue: [
					defPos at: rd put: (((defPos at: rd) ifNil: [Set new]) addAll: (defPos at: rs); yourself)].
				(usePos at: rs) notNil ifTrue: [
					usePos at: rd put: (((usePos at: rd) ifNil: [Set new]) addAll: (usePos at: rs); yourself)].
				parent at: rs + 1 put: rd.
				vd rematInfo ~= vs rematInfo ifTrue: [vd rematInfo: nil].
				vd hint isNil ifTrue: [vd hint: vs hint]]]].
	"Rewrite operands, hints and call-crossing lists to the representatives."
	mFn blocks do: [:blk |
		blk instructions do: [:inst |
			inst defs: (inst defs collect: [:d | d isVirtual ifTrue: [byId at: (find value: d id)] ifFalse: [d]]).
			inst uses: (inst uses collect: [:u | u isVirtual ifTrue: [byId at: (find value: u id)] ifFalse: [u]])]].
	mFn vregs do: [:vr |
		((vr hint isKindOf: LTCVReg) and: [vr hint isVirtual]) ifTrue: [
			vr hint: (byId at: (find value: vr hint id))]].
	callLiveMap keys do: [:call |
		| seen |
		seen := IdentitySet new.
		callLiveMap at: call put: (((callLiveMap at: call) collect: [:v | byId at: (find value: v id)]) select: [:v |
			(seen includes: v) ifTrue: [false] ifFalse: [seen add: v. true]])]
!
isVReg: id liveInBlock: bi
	| gid |
	liveInBits isNil ifTrue: [^false].
	gid := globalVRegMap at: id.
	gid = 0 ifTrue: [^false].
	^(((liveInBits at: bi) at: ((gid - 1) // 30) + 1) bitAnd: (1 bitShift: (gid - 1) \\ 30)) ~= 0
!
isVReg: id liveOutBlock: bi
	| gid |
	liveOutBits isNil ifTrue: [^false].
	gid := globalVRegMap at: id.
	gid = 0 ifTrue: [^false].
	^(((liveOutBits at: bi) at: ((gid - 1) // 30) + 1) bitAnd: (1 bitShift: (gid - 1) \\ 30)) ~= 0
!
exactRangesWithDefs: defPos uses: usePos ends: ends
	"Live ranges in half steps: a use at p reads at 2p, a def at p writes at 2p + 1, a value live into a block at p starts at 2p - 1, one live out of it at p ends at 2p + 1."
	| exact startToBlk endToBlk |
	startToBlk := Dictionary new: blockStarts size * 2.
	endToBlk := Dictionary new: blockEnds size * 2.
	1 to: blockStarts size do: [:bi |
		| s e |
		s := blockStarts at: bi.
		e := blockEnds at: bi.
		s <= e ifTrue: [
			startToBlk at: s put: bi.
			endToBlk at: e put: bi]].
	exact := Array new: numVRegs.
	1 to: numVRegs do: [:id |
		| iv pairs defs uses |
		iv := intervals at: id.
		iv notNil ifTrue: [
			pairs := OrderedCollection new.
			iv rangePairsInto: pairs.
			defs := defPos at: id.
			uses := usePos at: id.
			exact at: id put: (pairs collect: [:p |
				| s e liveInAtS liveOutAtE startH endH |
				s := p key.
				e := p value.
				liveInAtS := (startToBlk at: s ifAbsent: [nil])
					ifNil: [false]
					ifNotNil: [:bi | self isVReg: id liveInBlock: bi].
				liveOutAtE := (endToBlk at: e ifAbsent: [nil])
					ifNil: [false]
					ifNotNil: [:bi | self isVReg: id liveOutBlock: bi].
				startH := (defs notNil and: [(defs includes: s) and: [liveInAtS not]])
					ifTrue: [2 * s + 1]
					ifFalse: [2 * s - 1].
				endH := (liveOutAtE or: [(defs notNil and: [defs includes: e]) or: [uses isNil or: [(uses includes: e) not]]])
					ifTrue: [2 * e + 1]
					ifFalse: [2 * e].
				startH -> endH]) asArray]].
	^exact
!
coalescePinnedCopies: cands exact: exact defs: defPos uses: usePos
	"A vreg copied from a pinned register (or into one) becomes that register when nothing writes it while the vreg lives (or reads or writes it before the copy), which removes the interpreter's copies of its pinned state."
	| pinned regDefs regUses byId pos subst |
	pinned := irFn pinnedRegs.
	pinned isEmpty ifTrue: [^self].
	regDefs := Dictionary new.
	regUses := Dictionary new.
	pos := 0.
	mFn blocks do: [:blk |
		blk instructions do: [:inst |
			pos := pos + 1.
			inst defs do: [:d | (d isPhysical and: [pinned includes: d physReg]) ifTrue: [(regDefs at: d physReg ifAbsentPut: [OrderedCollection new]) add: 2 * pos + 1]].
			inst uses do: [:u | (u isPhysical and: [pinned includes: u physReg]) ifTrue: [(regUses at: u physReg ifAbsentPut: [OrderedCollection new]) add: 2 * pos]]]].
	byId := Array new: numVRegs.
	mFn vregs do: [:vr | byId at: vr id put: vr].
	subst := IdentityDictionary new.
	cands do: [:c |
		| d s ranges |
		d := c at: 2.
		s := c at: 3.
		(s isPhysical and: [d isVirtual and: [(pinned includes: s physReg) and: [(subst includesKey: d) not and: [(defPos at: d id) size = 1]]]]) ifTrue: [
			"v := R: no write of R inside v's life."
			ranges := exact at: d id.
			(ranges notNil and: [((regDefs at: s physReg ifAbsent: [#()]) anySatisfy: [:x | ranges anySatisfy: [:rg | x > rg key and: [x < rg value]]]) not]) ifTrue: [
				subst at: d put: s.
				self noteSubstituted: d by: s defs: defPos uses: usePos into: regDefs and: regUses]].
		(d isPhysical and: [s isVirtual and: [(pinned includes: d physReg) and: [(subst includesKey: s) not and: [(defPos at: s id) size = 1]]]]) ifTrue: [
			"R := v: no read or other write of R from v's def to the copy, and v dies there."
			ranges := exact at: s id.
			(ranges notNil and: [ranges size = 1 and: [(usePos at: s id) size = 1]]) ifTrue: [
				| lo hi |
				lo := ranges first key.
				hi := ranges first value.
				(((regUses at: d physReg ifAbsent: [#()]) anySatisfy: [:x | x > lo and: [x < hi]]) not and: [
					((regDefs at: d physReg ifAbsent: [#()]) anySatisfy: [:x | x > lo and: [x <= hi]]) not]) ifTrue: [
					subst at: s put: d.
					self noteSubstituted: s by: d defs: defPos uses: usePos into: regDefs and: regUses]]]].
	subst isEmpty ifTrue: [^self].
	mFn blocks do: [:blk |
		blk instructions do: [:inst |
			inst defs: (inst defs collect: [:x | subst at: x ifAbsent: [x]]).
			inst uses: (inst uses collect: [:x | subst at: x ifAbsent: [x]])]].
	subst keysAndValuesDo: [:v :r | intervals at: v id put: nil].
	callLiveMap keys do: [:call |
		callLiveMap at: call put: ((callLiveMap at: call) reject: [:v | subst includesKey: v])]
!
noteSubstituted: v by: r defs: defPos uses: usePos into: regDefs and: regUses
	(defPos at: v id) ifNotNil: [:ps | ps do: [:x | (regDefs at: r physReg ifAbsentPut: [OrderedCollection new]) add: 2 * x + 1]].
	(usePos at: v id) ifNotNil: [:ps | ps do: [:x | (regUses at: r physReg ifAbsentPut: [OrderedCollection new]) add: 2 * x]]
!
ranges: ra overlap: rb
	"Sorted half-step range pairs: any strict overlap."
	| i j |
	i := 1.
	j := 1.
	[i <= ra size and: [j <= rb size]] whileTrue: [
		| p q |
		p := ra at: i.
		q := rb at: j.
		(p key < q value and: [q key < p value]) ifTrue: [^true].
		p value <= q value
			ifTrue: [i := i + 1]
			ifFalse: [j := j + 1]].
	^false
! !

!LTCAmd64RegAlloc methodsFor: 'target registers'!
initRegisterPools
	coldCallerGPR := #(9 8 7 6 1 2 0).
	allocatableCallerGPR := #(0 2 1 6 7 8 9).
	allocatableCalleeGPR := (#(3 5 14 15 12 13) reject: [:r | irFn pinnedRegs includes: r]) asArray.
	allocatableCallerFPR := #(32 33 34 35 36 37 38 39 40 41 42 43 44 45).
	allocatableCalleeFPR := #()
!
isCalleeSavedGPR: r
	^#(3 5 12 13 14 15) includes: r
!
isCalleeSavedFPR: r
	^false
!
isAllocatableGPR: r
	^#(0 1 2 3 5 6 7 8 9 12 13 14 15) includes: r
!
isAllocatableFPR: r
	^r >= 32 and: [r <= 45]
!
isColdCallerGPR: r
	^#(0 1 2 6 7 8 9) includes: r
!
scratchGPR
	^11
!
scratchGPR2
	^10
!
scratchFPR
	^47
!
scratchFPR2
	^46
!
keepsFixedDefsAcrossUses
	^true
!
rangeMergeGap
	"A value last used at p and redefined at p + 1 (a loop phi and its update) leaves its register free in between."
	^0
! !

!LTCAmd64RegAlloc methodsFor: 'stack frame layout'!
layoutStackFrame
	"RSP-relative frame below the pushed callee-saved registers:
	 [0 .. outgoingArgBytes) outgoing stack arguments, then 8-byte spill slots, then allocas.
	 RSP stays 16-byte aligned in the body whenever the function calls or has a frame."
	| off |
	off := (mFn outgoingArgBytes + 7) bitAnd: -8.
	mFn vregs do: [:vr |
		vr spillSlot notNil ifTrue: [vr spillSlot: vr spillSlot + off]].
	off := off + (spillCount * 8).
	irFn allocas do: [:al |
		| align |
		align := al alignment max: 1.
		off := (off + align - 1) bitAnd: (align - 1) bitInvert.
		al stackOffset: off.
		off := off + al byteSize].
	pushBytes := mFn savedGPRs size * 8.
	(hasCalls or: [off > 0]) ifTrue: [
		off := off + ((16 - ((off + pushBytes + 8) \\ 16)) \\ 16)].
	mFn frameSize: off
! !

!LTCAmd64RegAlloc methodsFor: 'rewriting spills and pseudos'!
stackMem: off type: t
	^(LTCX86Mem type: t) rspBased: true; disp: off; yourself
!
rewriteInst: inst into: out
	| op |
	op := inst op.
	op == #keep ifTrue: [^self].
	(inst defs size = 1 and: [inst defs first isVirtual and: [inst defs first physReg isNil and: [inst defs first rematInfo notNil]]]) ifTrue: [
		(#(#movImm #leaSym #leaStack) includes: op) ifTrue: [^self]].
	op == #parCopy ifTrue: [
		| keepIdx |
		"Coalescing can leave pairs that copy a vreg to itself."
		keepIdx := (1 to: inst defs size) reject: [:i | (inst defs at: i) == (inst uses at: i)].
		inst defs: (keepIdx collect: [:i | inst defs at: i]) asArray.
		inst uses: (keepIdx collect: [:i | inst uses at: i]) asArray.
		self expandParCopy: inst into: out.
		^self].
	op == #leaStack ifTrue: [
		inst op: #lea; aux: (self stackMem: inst aux stackOffset + inst imm type: #i64); imm: nil.
		^self rewriteGeneralInst: inst into: out].
	op == #ldrArgStack ifTrue: [
		inst op: #load; aux: (self stackMem: mFn frameSize + pushBytes + 8 + inst imm type: inst aux); imm: nil.
		^self rewriteGeneralInst: inst into: out].
	self rewriteGeneralInst: inst into: out
!
isTwoAddress: op
	^#(#add #sub #and #or #xor #imul #addImm #subImm #andImm #orImm #xorImm #neg #not
		#shlImm #shrImm #sarImm #rorImm #shlCL #shrCL #sarCL #cmov #rol16
		#adds #subs #addsImm #subsImm #adcImm #xchg
		#fadd #fsub #fmul #fdiv #fandM #fxorM #vcmpeq8 #vand #pshufd0 #aluM #faluM) includes: op
!
isCommutativeTwoAddress: op
	^#(#add #and #or #xor #imul #adds #fadd #fmul #vand #vcmpeq8 #cmov) includes: op
!
rewriteGeneralInst: inst into: out
	| gprFree fprFree useMap useScratch newUses newDefs spillStores mem spilledGPRs |
	gprFree := OrderedCollection withAll: #(10 11).
	fprFree := OrderedCollection withAll: #(46 47).
	useMap := IdentityDictionary new.
	useScratch := Array new: inst uses size.
	newUses := Array new: inst uses size.
	mem := (inst aux isKindOf: LTCX86Mem) ifTrue: [inst aux] ifFalse: [nil].
	"Three spilled GPRs (value, base, index): fold the address into one scratch first."
	spilledGPRs := IdentitySet new.
	inst uses do: [:u | (u isVirtual and: [u physReg isNil and: [u isGPR]]) ifTrue: [spilledGPRs add: u]].
	(spilledGPRs size > 2 and: [mem notNil and: [mem baseIdx > 0 and: [mem indexIdx > 0]]]) ifTrue: [
		| base index sr lea |
		base := inst uses at: mem baseIdx.
		index := inst uses at: mem indexIdx.
		newUses at: mem indexIdx put: (mFn physRegs at: 12).
		sr := mFn physRegs at: 11.
		self emitReloadOrRemat: base intoPhys: sr into: out.
		self emitReloadOrRemat: index intoPhys: (mFn physRegs at: 12) into: out.
		lea := mem copy.
		lea type: #i64; baseIdx: 1; indexIdx: 2.
		out add: (LTCMInst op: #lea defs: {sr} uses: {sr. mFn physRegs at: 12} imm: nil aux: lea).
		mem := mem copy.
		mem indexIdx: 0; scale: 1; disp: 0; sym: nil; alloca: nil; rspBased: false.
		inst aux: mem.
		newUses at: mem baseIdx put: sr.
		useScratch at: mem baseIdx put: 10.
		gprFree remove: 10].
	1 to: inst uses size do: [:i |
		| u |
		u := inst uses at: i.
		(newUses at: i) isNil ifTrue: [
			u isPhysical
				ifTrue: [newUses at: i put: u]
				ifFalse: [
					u physReg notNil
						ifTrue: [newUses at: i put: (mFn physRegs at: u physReg + 1)]
						ifFalse: [
							| sr |
							sr := useMap at: u ifAbsentPut: [
								| r |
								r := u isFPR ifTrue: [fprFree removeFirst] ifFalse: [gprFree removeFirst].
								self emitReloadOrRemat: u intoPhys: (mFn physRegs at: r + 1) into: out.
								mFn physRegs at: r + 1].
							useScratch at: i put: sr physReg.
							newUses at: i put: sr]]]].
	spillStores := OrderedCollection new.
	newDefs := Array new: inst defs size.
	1 to: inst defs size do: [:i |
		| d |
		d := inst defs at: i.
		d isPhysical
			ifTrue: [newDefs at: i put: d]
			ifFalse: [
				d physReg notNil
					ifTrue: [newDefs at: i put: (mFn physRegs at: d physReg + 1)]
					ifFalse: [
						| r |
						r := (i = 1 and: [useScratch size > 0 and: [(useScratch at: 1) notNil and: [(inst uses at: 1) isFPR = d isFPR]]])
							ifTrue: [useScratch at: 1]
							ifFalse: [
								| free |
								free := d isFPR ifTrue: [fprFree] ifFalse: [gprFree].
								free notEmpty
									ifTrue: [free first]
									ifFalse: [
										(self isTwoAddress: inst op) ifTrue: [self error: 'no scratch register for a spilled two-address def'].
										useScratch detect: [:s | s notNil and: [(s >= 32) = d isFPR]]]].
						newDefs at: i put: (mFn physRegs at: r + 1).
						d spillSlot notNil ifTrue: [spillStores add: {mFn physRegs at: r + 1. d}]]]].
	((inst op == #mov and: [inst aux == #x and: [newDefs first physReg = newUses first physReg]]) or: [
		inst op == #fmov and: [newDefs first physReg = newUses first physReg]]) ifTrue: [
		spillStores do: [:ss | self emitSpillStorePhys: (ss at: 1) vreg: (ss at: 2) into: out].
		^self].
	inst uses: newUses.
	inst defs: newDefs.
	inst clobbersCall ifTrue: [
		| callSaves |
		callSaves := callLiveMap at: inst ifAbsent: [nil].
		callSaves notNil ifTrue: [
			callSaves do: [:vr |
				(vr callerSavedAcrossCall and: [vr physReg notNil and: [vr rematInfo isNil]]) ifTrue: [
					self emitSpillStorePhys: (mFn physRegs at: vr physReg + 1) vreg: vr into: out]].
			out add: inst.
			callSaves do: [:vr |
				(vr callerSavedAcrossCall and: [vr physReg notNil]) ifTrue: [
					self emitReloadOrRemat: vr intoPhys: (mFn physRegs at: vr physReg + 1) into: out]].
			spillStores do: [:ss |
				self emitSpillStorePhys: (ss at: 1) vreg: (ss at: 2) into: out].
			^self]].
	out add: inst.
	spillStores do: [:ss |
		self emitSpillStorePhys: (ss at: 1) vreg: (ss at: 2) into: out]
!
emitReloadOrRemat: vr intoPhys: physReg into: out
	| info |
	info := vr rematInfo.
	info notNil ifTrue: [
		| kind |
		kind := info at: 1.
		kind == #constInt ifTrue: [
			self emitLoadIntConstPhys: (info at: 2) into: physReg is64: (info at: 3) into: out.
			^self].
		kind == #globalAddr ifTrue: [
			out add: (LTCMInst op: #leaSym defs: {physReg} uses: #() imm: (info at: 3) aux: (info at: 2)).
			^self].
		kind == #allocaAddr ifTrue: [
			out add: (LTCMInst op: #lea defs: {physReg} uses: #() imm: nil aux: (self stackMem: (info at: 2) stackOffset type: #i64)).
			^self]].
	self emitSpillLoadPhys: physReg slot: vr spillSlot isFPR: vr isFPR into: out
!
assignSpillSlotIfNeeded: vr
	"XMM spill slots hold all 16 bytes (SSE vectors), stored and reloaded with MOVUPS."
	vr rematInfo notNil ifTrue: [^self].
	vr spillSlot isNil ifTrue: [
		vr spillSlot: spillCount * 8.
		spillCount := spillCount + (vr isFPR ifTrue: [2] ifFalse: [1])]
!
emitSpillLoadPhys: physReg slot: slotOff isFPR: isFPR into: out
	out add: (LTCMInst op: (isFPR ifTrue: [#loadX] ifFalse: [#load]) defs: {physReg} uses: #() imm: nil aux: (self stackMem: slotOff type: #u64))
!
emitSpillStorePhys: physReg vreg: vr into: out
	out add: (LTCMInst op: (vr isFPR ifTrue: [#storeX] ifFalse: [#store]) defs: #() uses: {physReg} imm: nil aux: (self stackMem: vr spillSlot type: #u64))
!
emitSPLoadPhys: physReg offset: off type: t into: out
	out add: (LTCMInst op: #load defs: {physReg} uses: #() imm: nil aux: (self stackMem: off type: t))
!
emitSPStorePhys: physReg offset: off type: t into: out
	out add: (LTCMInst op: #store defs: #() uses: {physReg} imm: nil aux: (self stackMem: off type: t))
!
emitLoadIntConstPhys: u into: dst is64: is64 into: out
	out add: (LTCMInst op: #movImm defs: {dst} uses: #() imm: u aux: (is64 ifTrue: [#x] ifFalse: [#w]))
! !

!LTCAmd64RegAlloc methodsFor: 'prologue and epilogue'!
insertPrologueAndEpilogue
	| fsz saved pro entry |
	fsz := mFn frameSize.
	saved := mFn savedGPRs.
	(fsz = 0 and: [saved isEmpty]) ifTrue: [^self].
	pro := OrderedCollection new.
	saved do: [:r |
		pro add: (LTCMInst op: #push defs: #() uses: {self physGPR: r} imm: nil aux: nil)].
	fsz > 0 ifTrue: [pro add: (LTCMInst op: #adjSP defs: #() uses: #() imm: fsz negated aux: nil)].
	entry := mFn blocks first.
	pro addAll: entry instructions.
	entry instructions: pro.
	mFn blocks do: [:blk |
		(blk instructions anySatisfy: [:i | i op == #ret or: [i op == #tailCall]]) ifTrue: [
			| out |
			out := OrderedCollection new: blk instructions size + 8.
			blk instructions do: [:inst |
				(inst op == #ret or: [inst op == #tailCall]) ifTrue: [
					fsz > 0 ifTrue: [out add: (LTCMInst op: #adjSP defs: #() uses: #() imm: fsz aux: nil)].
					saved reverseDo: [:r |
						out add: (LTCMInst op: #pop defs: {self physGPR: r} uses: #() imm: nil aux: nil)]].
				out add: inst].
			blk instructions: out]]
! !
