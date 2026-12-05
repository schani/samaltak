Object subclass: #LTCInterval
	instanceVariableNames: 'vreg startPos endPos crossesCall spillCost callCrossCost callCrossCount ranges'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCInterval comment: 'I represent a live interval [startPos, endPos] (with optional disjoint live-range segments for lifetime holes) for a virtual register in linear scan register allocation.'!

Object subclass: #LTCRegAlloc
	instanceVariableNames: 'mFn irFn numVRegs blockStarts blockEnds intervals fixedBusy hasCalls hasProfile entryWeight spillCount callLiveMap coldCallerGPR allocatableCallerGPR allocatableCalleeGPR allocatableCallerFPR allocatableCalleeFPR liveInBits liveOutBits globalVRegMap'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCRegAlloc comment: 'I perform bitset liveness analysis, profile-guided linear-scan register allocation with lifetime holes, cold-call caller-saved allocation, copy-coalescing hints and rematerialization, parallel copy lowering, stack frame layout, spill rewriting, and ARM64 prologue/epilogue insertion.'!

!LTCInterval class methodsFor: 'instance creation'!
vreg: aVReg start: s end: e
	^self basicNew setVReg: aVReg start: s end: e
! !

!LTCInterval methodsFor: 'initialization'!
setVReg: aVReg start: s end: e
	vreg := aVReg.
	startPos := s.
	endPos := e.
	crossesCall := false.
	spillCost := 0.
	callCrossCost := 0.
	callCrossCount := 0.
	ranges := nil
! !

!LTCInterval methodsFor: 'accessing'!
vreg
	^vreg
!
startPos
	^startPos
!
startPos: anInteger
	startPos := anInteger
!
endPos
	^endPos
!
endPos: anInteger
	endPos := anInteger
!
crossesCall
	^crossesCall
!
crossesCall: aBoolean
	crossesCall := aBoolean
!
spillCost
	^spillCost
!
spillCost: aNumber
	spillCost := aNumber
!
addCost: aNumber
	spillCost := spillCost + aNumber
!
callCrossCost
	^callCrossCost
!
callCrossCount
	^callCrossCount
!
addCallCrossCost: aNumber
	callCrossCost := callCrossCost + aNumber.
	callCrossCount := callCrossCount + 1
!
extendTo: pos
	pos < startPos ifTrue: [startPos := pos].
	pos > endPos ifTrue: [endPos := pos]
!
ranges
	^ranges
!
totalLength
	| len |
	ranges isNil ifTrue: [^(endPos - startPos) max: 1].
	len := 0.
	1 to: ranges size by: 2 do: [:i |
		len := len + (((ranges at: i + 1) - (ranges at: i)) max: 1)].
	^len max: 1
!
addRangeFrom: s to: e
	"Record an exact live range [s, e] for a global vreg."
	ranges isNil ifTrue: [ranges := OrderedCollection new: 8].
	ranges add: s; add: e
!
finalizeRanges
	^self finalizeRangesMergingGap: 1
!
finalizeRangesMergingGap: gap
	"Sort and coalesce recorded [s, e] range pairs less than gap + 1 positions apart; update startPos and endPos."
	| n pairs out s e |
	ranges isNil ifTrue: [^self].
	n := ranges size.
	n = 0 ifTrue: [ranges := nil. ^self].
	n = 2 ifTrue: [
		startPos := ranges at: 1.
		endPos := ranges at: 2.
		ranges := nil.
		^self].
	"Collect as pairs and sort by startPos."
	pairs := OrderedCollection new: n // 2.
	1 to: n by: 2 do: [:i |
		pairs add: ((ranges at: i) -> (ranges at: i + 1))].
	pairs sort: [:a :b | a key < b key or: [a key = b key and: [a value < b value]]].
	out := OrderedCollection new: n.
	s := pairs first key.
	e := pairs first value.
	2 to: pairs size do: [:i |
		| p |
		p := pairs at: i.
		p key <= (e + gap)
			ifTrue: [p value > e ifTrue: [e := p value]]
			ifFalse: [
				out add: s; add: e.
				s := p key.
				e := p value]].
	out add: s; add: e.
	startPos := out first.
	endPos := out last.
	out size = 2
		ifTrue: [ranges := nil]
		ifFalse: [ranges := out asArray]
!
rangePairsInto: aCollection
	ranges isNil ifTrue: [^aCollection add: startPos -> endPos].
	1 to: ranges size by: 2 do: [:i | aCollection add: (ranges at: i) -> (ranges at: i + 1)]
!
absorb: other
	"Merge other's live ranges and costs into mine (copy coalescing)."
	| pairs |
	pairs := OrderedCollection new.
	self rangePairsInto: pairs.
	other rangePairsInto: pairs.
	ranges := nil.
	pairs do: [:p | self addRangeFrom: p key to: p value].
	self finalizeRangesMergingGap: 0.
	spillCost := spillCost + other spillCost.
	crossesCall := crossesCall or: [other crossesCall].
	callCrossCost := callCrossCost + other callCrossCost.
	callCrossCount := callCrossCount + other callCrossCount
!
coversPos: pos
	"Return true iff pos lies inside an active live range of this interval (strictly before range end, or matching a zero-length def)."
	ranges isNil ifTrue: [
		^(startPos <= pos and: [pos < endPos]) or: [startPos = endPos and: [startPos = pos]]].
	1 to: ranges size by: 2 do: [:i |
		| s e |
		s := ranges at: i.
		pos < s ifTrue: [^false].
		e := ranges at: i + 1.
		(pos < e or: [s = e and: [s = pos]]) ifTrue: [^true]].
	^false
!
overlapsSingleFrom: s2 to: e2
	"Return true iff any range of self overlaps single range [s2, e2]."
	ranges isNil ifTrue: [
		^(startPos < e2 and: [s2 < endPos]) or: [
			(startPos = endPos and: [startPos >= s2 and: [startPos <= e2]]) or: [
				s2 = e2 and: [s2 >= startPos and: [s2 <= endPos]]]]].
	1 to: ranges size by: 2 do: [:i |
		| s1 e1 |
		s1 := ranges at: i.
		s1 > e2 ifTrue: [^false].
		e1 := ranges at: i + 1.
		((s1 < e2 and: [s2 < e1]) or: [
			(s1 = e1 and: [s1 >= s2 and: [s1 <= e2]]) or: [
				s2 = e2 and: [s2 >= s1 and: [s2 <= e1]]]]) ifTrue: [^true]].
	^false
!
overlaps: other
	"Return true iff self and other have any overlapping live position."
	| r1 r2 i j n1 n2 |
	(endPos < other startPos or: [other endPos < startPos]) ifTrue: [^false].
	r1 := ranges.
	r2 := other ranges.
	r2 isNil ifTrue: [^self overlapsSingleFrom: other startPos to: other endPos].
	r1 isNil ifTrue: [^other overlapsSingleFrom: startPos to: endPos].
	i := 1.
	j := 1.
	n1 := r1 size.
	n2 := r2 size.
	[i <= n1 and: [j <= n2]] whileTrue: [
		| s1 e1 s2 e2 |
		s1 := r1 at: i.
		e1 := r1 at: i + 1.
		s2 := r2 at: j.
		e2 := r2 at: j + 1.
		((s1 < e2 and: [s2 < e1]) or: [
			(s1 = e1 and: [s1 >= s2 and: [s1 <= e2]]) or: [
				s2 = e2 and: [s2 >= s1 and: [s2 <= e1]]]]) ifTrue: [^true].
		e1 <= e2
			ifTrue: [i := i + 2]
			ifFalse: [j := j + 2]].
	^false
!
overlapsFixedFrom: sF to: eF
	"Return true iff self has strict interior overlap with fixed physical register range (sF, eF)."
	(eF <= startPos or: [sF >= endPos]) ifTrue: [^false].
	ranges isNil ifTrue: [^sF < endPos and: [eF > startPos]].
	1 to: ranges size by: 2 do: [:i |
		| s e |
		s := ranges at: i.
		s >= eF ifTrue: [^false].
		e := ranges at: i + 1.
		(sF < e and: [eF > s]) ifTrue: [^true]].
	^false
! !

!LTCRegAlloc class methodsFor: 'allocating'!
allocate: anLTCMFunction
	^self new allocateFunction: anLTCMFunction
! !

!LTCRegAlloc methodsFor: 'pipeline'!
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
	self runLinearScan.
	self layoutStackFrame.
	self rewriteAllBlocks.
	self insertPrologueAndEpilogue.
	^mFn
! !

!LTCRegAlloc methodsFor: 'target registers'!
initRegisterPools
	"Register pools: x15, x16, x17 are scratch; x18 is Darwin reserved; exclude any function-pinned callee-saved regs."
	coldCallerGPR := #(14 13 12 11 10 9 8 7 6 5 4 3 2 1).
	allocatableCallerGPR := #(0 1 2 3 4 5 6 7 8 9 10 11 12 13 14).
	allocatableCalleeGPR := irFn pinnedRegs isEmpty
		ifTrue: [#(19 20 21 22 23 24 25 26 27 28)]
		ifFalse: [(#(19 20 21 22 23 24 25 26 27 28) reject: [:r | irFn pinnedRegs includes: r]) asArray].
	allocatableCallerFPR := #(48 49 50 51 52 53 54 55 56 57 58 59 60 61 32 33 34 35 36 37 38 39).
	allocatableCalleeFPR := #(40 41 42 43 44 45 46 47)
!
isCalleeSavedGPR: r
	^r >= 19 and: [r <= 28]
!
isCalleeSavedFPR: r
	^r >= 40 and: [r <= 47]
!
isAllocatableGPR: r
	^r >= 0 and: [r <= 28 and: [r < 15 or: [r > 18]]]
!
isAllocatableFPR: r
	^r >= 32 and: [r < 62]
!
isColdCallerGPR: r
	^r >= 1 and: [r <= 14]
!
scratchGPR
	^16
!
scratchGPR2
	^17
!
scratchFPR
	^62
!
scratchFPR2
	^63
!
rangeMergeGap
	"Live ranges this close are merged: 1 also merges a use at p with a redefinition at p + 1."
	^1
!
keepsFixedDefsAcrossUses
	"Whether a fixed physical register stays busy from its def through every later use (not only the first)."
	^false
! !

!LTCRegAlloc methodsFor: 'liveness and intervals'!
computeBlockWeights: blocks
	| nBlocks weights maxCnt scale |
	nBlocks := blocks size.
	weights := Array new: nBlocks.
	maxCnt := 0.
	1 to: nBlocks do: [:bi |
		| c |
		c := (blocks at: bi) execCount.
		(c notNil and: [c > maxCnt]) ifTrue: [maxCnt := c]].
	hasProfile := maxCnt > 0.
	maxCnt > 0
		ifTrue: [
			scale := (maxCnt // 100000) max: 1.
			1 to: nBlocks do: [:bi |
				| c |
				c := (blocks at: bi) execCount ifNil: [0].
				weights at: bi put: (c // scale) + 1]]
		ifFalse: [
			1 to: nBlocks do: [:bi |
				| blk |
				blk := blocks at: bi.
				weights at: bi put: (blk isCold
					ifTrue: [1]
					ifFalse: [#(1 10 100 1000 10000) at: ((blk loopDepth min: 4) + 1)])]].
	entryWeight := nBlocks > 0 ifTrue: [weights at: 1] ifFalse: [1].
	^weights
!
computeLivenessAndIntervals
	| blocks nBlocks blockWeights pos callPositions callInsts callWeights vregBlock globalMap globalVRegs numGlobal numWords useBits defBits liveIn liveOut blockIdToIdx changed inWork curEnd touched |
	blocks := mFn blocks.
	nBlocks := blocks size.
	blockStarts := Array new: nBlocks.
	blockEnds := Array new: nBlocks.
	blockWeights := self computeBlockWeights: blocks.
	intervals := Array new: numVRegs.
	fixedBusy := Array new: 64.
	1 to: 64 do: [:r | fixedBusy at: r put: OrderedCollection new].
	callPositions := OrderedCollection new.
	callInsts := OrderedCollection new.
	callWeights := OrderedCollection new.
	vregBlock := Array new: numVRegs withAll: 0.
	blockIdToIdx := IdentityDictionary new: nBlocks * 2.
	1 to: nBlocks do: [:bi | blockIdToIdx at: (blocks at: bi) put: bi].

	"Pass 1: number all instructions, find call sites, fixed physical reg ranges, local intervals, and cross-block vregs."
	pos := 0.
	1 to: nBlocks do: [:bi |
		| blk weight activePhysDef |
		blk := blocks at: bi.
		blockStarts at: bi put: pos + 1.
		weight := blockWeights at: bi.
		activePhysDef := Array new: 64.
		"At entry block, incoming ABI param registers are busy from pos 1 until copied."
		blk instructions do: [:inst |
			pos := pos + 1.
			inst clobbersCall ifTrue: [
				hasCalls := true.
				callPositions add: pos.
				callInsts add: inst.
				callWeights add: weight].
			"Process uses."
			inst uses do: [:u |
				u isVirtual
					ifTrue: [
						| vid iv prevB |
						vid := u id.
						iv := intervals at: vid.
						iv isNil
							ifTrue: [
								iv := LTCInterval vreg: u start: pos end: pos.
								intervals at: vid put: iv]
							ifFalse: [iv extendTo: pos].
						iv addCost: weight.
						prevB := vregBlock at: vid.
						prevB = 0
							ifTrue: [vregBlock at: vid put: bi]
							ifFalse: [prevB ~= bi ifTrue: [vregBlock at: vid put: -1]]]
					ifFalse: [
						| pr |
						pr := u physReg.
						(pr < 16 or: [pr >= 32 and: [pr < 62]]) ifTrue: [
							| defP |
							defP := activePhysDef at: pr + 1.
							defP notNil
								ifTrue: [
									(fixedBusy at: pr + 1) add: (defP -> pos).
									self keepsFixedDefsAcrossUses ifFalse: [activePhysDef at: pr + 1 put: nil]]
								ifFalse: [
									bi = 1 ifTrue: [
										(fixedBusy at: pr + 1) add: (1 -> pos)]]]]].
			"Process defs."
			inst defs do: [:d |
				d isVirtual
					ifTrue: [
						| vid iv prevB |
						vid := d id.
						iv := intervals at: vid.
						iv isNil
							ifTrue: [
								iv := LTCInterval vreg: d start: pos end: pos.
								intervals at: vid put: iv]
							ifFalse: [iv extendTo: pos].
						iv addCost: weight.
						prevB := vregBlock at: vid.
						prevB = 0
							ifTrue: [vregBlock at: vid put: bi]
							ifFalse: [prevB ~= bi ifTrue: [vregBlock at: vid put: -1]]]
					ifFalse: [
						| pr |
						pr := d physReg.
						(pr < 16 or: [pr >= 32 and: [pr < 62]]) ifTrue: [
							activePhysDef at: pr + 1 put: pos]]]].
		blockEnds at: bi put: pos].

	"Pass 2: identify cross-block vregs and run bitset backward dataflow liveness."
	globalMap := Array new: numVRegs withAll: 0.
	globalVRegs := OrderedCollection new.
	1 to: numVRegs do: [:vid |
		(vregBlock at: vid) = -1 ifTrue: [
			globalVRegs add: vid.
			globalMap at: vid put: globalVRegs size]].
	numGlobal := globalVRegs size.
	numGlobal > 0 ifTrue: [
		numWords := (numGlobal + 29) // 30.
		useBits := Array new: nBlocks.
		defBits := Array new: nBlocks.
		liveIn := Array new: nBlocks.
		liveOut := Array new: nBlocks.
		1 to: nBlocks do: [:bi |
			| uArr dArr |
			uArr := Array new: numWords withAll: 0.
			dArr := Array new: numWords withAll: 0.
			useBits at: bi put: uArr.
			defBits at: bi put: dArr.
			liveIn at: bi put: (Array new: numWords withAll: 0).
			liveOut at: bi put: (Array new: numWords withAll: 0).
			(blocks at: bi) instructions do: [:inst |
				inst uses do: [:u |
					u isVirtual ifTrue: [
						| gid |
						gid := globalMap at: u id.
						gid > 0 ifTrue: [
							| w bit |
							w := ((gid - 1) // 30) + 1.
							bit := 1 bitShift: (gid - 1) \\ 30.
							((dArr at: w) bitAnd: bit) = 0 ifTrue: [
								uArr at: w put: ((uArr at: w) bitOr: bit)]]]].
				inst defs do: [:d |
					d isVirtual ifTrue: [
						| gid |
						gid := globalMap at: d id.
						gid > 0 ifTrue: [
							| w bit |
							w := ((gid - 1) // 30) + 1.
							bit := 1 bitShift: (gid - 1) \\ 30.
							dArr at: w put: ((dArr at: w) bitOr: bit)]]]]].
		"Exact dirty-flag reverse-order backward dataflow (converges in 2-4 passes on reducible CFGs, zero starvation)."
		inWork := Array new: nBlocks withAll: true.
		changed := true.
		[changed] whileTrue: [
			changed := false.
			nBlocks to: 1 by: -1 do: [:bi |
				(inWork at: bi) ifTrue: [
					| blk outArr inArr uArr dArr inChanged |
					inWork at: bi put: false.
					blk := blocks at: bi.
					outArr := liveOut at: bi.
					inArr := liveIn at: bi.
					uArr := useBits at: bi.
					dArr := defBits at: bi.
					"out = union of succ liveIn"
					blk successors do: [:succ |
						| sIdx sIn |
						sIdx := blockIdToIdx at: succ ifAbsent: [0].
						sIdx > 0 ifTrue: [
							sIn := liveIn at: sIdx.
							1 to: numWords do: [:w |
								outArr at: w put: ((outArr at: w) bitOr: (sIn at: w))]]].
					"in = use | (out & ~def)"
					inChanged := false.
					1 to: numWords do: [:w |
						| newVal |
						newVal := (uArr at: w) bitOr: ((outArr at: w) bitAnd: (dArr at: w) bitInvert).
						newVal ~= (inArr at: w) ifTrue: [
							inArr at: w put: newVal.
							inChanged := true]].
					inChanged ifTrue: [
						changed := true.
						blk predecessors do: [:pred |
							| pIdx |
							pIdx := blockIdToIdx at: pred ifAbsent: [0].
							pIdx > 0 ifTrue: [inWork at: pIdx put: true]]]]]].
		"Build exact per-block live ranges and exact call-crossing flags/costs for all global vregs."
		curEnd := Array new: numGlobal withAll: 0.
		touched := OrderedCollection new: 32.
		1 to: nBlocks do: [:bi |
			| bStart bEnd outArr insts nInsts blkWeight |
			bStart := blockStarts at: bi.
			bEnd := blockEnds at: bi.
			blkWeight := blockWeights at: bi.
			bStart <= bEnd ifTrue: [
				outArr := liveOut at: bi.
				1 to: numWords do: [:w |
					| ow base |
					ow := outArr at: w.
					ow ~= 0 ifTrue: [
						base := (w - 1) * 30.
						0 to: 29 do: [:b |
							(ow bitAnd: (1 bitShift: b)) ~= 0 ifTrue: [
								| gid |
								gid := base + b + 1.
								curEnd at: gid put: bEnd.
								touched add: gid]]]].
				insts := (blocks at: bi) instructions.
				nInsts := insts size.
				nInsts to: 1 by: -1 do: [:idx |
					| inst instPos |
					inst := insts at: idx.
					instPos := bStart + idx - 1.
					inst defs do: [:d |
						d isVirtual ifTrue: [
							| gid |
							gid := globalMap at: d id.
							gid > 0 ifTrue: [
								| e iv |
								iv := intervals at: d id.
								e := curEnd at: gid.
								e > 0
									ifTrue: [
										iv addRangeFrom: instPos to: e.
										curEnd at: gid put: 0]
									ifFalse: [iv addRangeFrom: instPos to: instPos]]]].
					inst clobbersCall ifTrue: [
						| liveList |
						liveList := callLiveMap at: inst ifAbsentPut: [OrderedCollection new].
						touched do: [:gid |
							(curEnd at: gid) > 0 ifTrue: [
								| iv vr |
								iv := intervals at: (globalVRegs at: gid).
								vr := iv vreg.
								(liveList identityIncludes: vr) ifFalse: [
									liveList add: vr.
									iv crossesCall: true.
									iv addCallCrossCost: blkWeight * 2]]]].
					inst uses do: [:u |
						u isVirtual ifTrue: [
							| gid |
							gid := globalMap at: u id.
							gid > 0 ifTrue: [
								(curEnd at: gid) = 0 ifTrue: [
									curEnd at: gid put: instPos.
									touched add: gid]]]]].
				touched do: [:gid |
					| e |
					e := curEnd at: gid.
					e > 0 ifTrue: [
						(intervals at: (globalVRegs at: gid)) addRangeFrom: bStart to: e.
						curEnd at: gid put: 0]].
				touched removeAll]].
		globalVRegs do: [:vid |
			(intervals at: vid) finalizeRangesMergingGap: self rangeMergeGap].
		liveInBits := liveIn.
		liveOutBits := liveOut.
		globalVRegMap := globalMap]
		ifFalse: [
			liveInBits := nil.
			liveOutBits := nil.
			globalVRegMap := nil].

	"Pass 3: mark local intervals that cross call sites, record callLiveMap/callCrossCost, and adjust remat spill cost."
	callPositions := callPositions asArray.
	callInsts := callInsts asArray.
	callWeights := callWeights asArray.
	1 to: numVRegs do: [:vid |
		| iv |
		iv := intervals at: vid.
		iv notNil ifTrue: [
			(globalMap at: vid) = 0 ifTrue: [
				self recordLocalCallCrossings: iv positions: callPositions insts: callInsts weights: callWeights].
			iv vreg rematInfo notNil ifTrue: [
				iv spillCost: (iv spillCost // 4 max: 1)]]]
!
recordLocalCallCrossings: iv positions: sortedCalls insts: callInsts weights: callWeights
	"Binary search for all call positions strictly inside (iv startPos, iv endPos)."
	| s e n lo hi mid idx |
	sortedCalls isEmpty ifTrue: [^self].
	s := iv startPos.
	e := iv endPos.
	s + 1 >= e ifTrue: [^self].
	n := sortedCalls size.
	lo := 1.
	hi := n.
	idx := n + 1.
	[lo <= hi] whileTrue: [
		mid := (lo + hi) bitShift: -1.
		(sortedCalls at: mid) > s
			ifTrue: [
				idx := mid.
				hi := mid - 1]
			ifFalse: [lo := mid + 1]].
	[idx <= n and: [(sortedCalls at: idx) < e]] whileTrue: [
		| liveList |
		iv crossesCall: true.
		iv addCallCrossCost: (callWeights at: idx) * 2.
		liveList := callLiveMap at: (callInsts at: idx) ifAbsentPut: [OrderedCollection new].
		liveList add: iv vreg.
		idx := idx + 1]
! !

!LTCRegAlloc methodsFor: 'linear scan'!
runLinearScan
	| sorted activeGPR inactiveGPR activeFPR inactiveFPR usedCalleeGPR usedCalleeFPR |
	sorted := OrderedCollection new: numVRegs.
	1 to: numVRegs do: [:vid |
		| iv |
		iv := intervals at: vid.
		iv notNil ifTrue: [sorted add: iv]].
	sorted sort: [:a :b |
		a startPos = b startPos
			ifTrue: [a endPos < b endPos]
			ifFalse: [a startPos < b startPos]].
	activeGPR := OrderedCollection new.
	inactiveGPR := OrderedCollection new.
	activeFPR := OrderedCollection new.
	inactiveFPR := OrderedCollection new.
	usedCalleeGPR := Set new.
	usedCalleeFPR := Set new.

	sorted do: [:iv |
		| vr isFPR active inactive freeReg |
		vr := iv vreg.
		isFPR := vr isFPR.
		active := isFPR ifTrue: [activeFPR] ifFalse: [activeGPR].
		inactive := isFPR ifTrue: [inactiveFPR] ifFalse: [inactiveGPR].
		"Expire finished intervals and transition intervals entering/leaving lifetime holes."
		self advanceActive: active inactive: inactive toPos: iv startPos.
		"Cheap rematerializable GPRs (e.g. globalAddr, constInt) crossing calls should rematerialize rather than consume scarce callee-saved GPRs."
		(iv crossesCall and: [isFPR not and: [allocatableCalleeGPR size <= 6 and: [vr rematInfo notNil and: [iv spillCost <= iv callCrossCost]]]])
			ifTrue: [vr physReg: nil]
			ifFalse: [
				"Try to pick a register (respecting hints, call-crossing, inactive overlaps, and fixed physical conflicts)."
				freeReg := self pickFreeRegFor: iv active: active inactive: inactive isFPR: isFPR usedCalleeGPR: usedCalleeGPR.
				freeReg notNil
					ifTrue: [
						vr physReg: freeReg.
						self insertActive: iv into: active.
						(isFPR not and: [self isCalleeSavedGPR: freeReg]) ifTrue: [usedCalleeGPR add: freeReg].
						(isFPR and: [self isCalleeSavedFPR: freeReg]) ifTrue: [usedCalleeFPR add: freeReg]]
					ifFalse: [
						self spillOrEvict: iv active: active inactive: inactive isFPR: isFPR usedCalleeGPR: usedCalleeGPR usedCalleeFPR: usedCalleeFPR]]].

	irFn pinnedRegs do: [:r |
		(self isCalleeSavedGPR: r) ifTrue: [usedCalleeGPR add: r]].
	mFn savedGPRs: (usedCalleeGPR asSortedCollection asArray).
	mFn savedFPRs: (usedCalleeFPR asSortedCollection asArray)
!
advanceActive: active inactive: inactive toPos: curStart
	| i |
	"1. Check active: expire finished intervals, move intervals in a hole to inactive."
	i := 1.
	[i <= active size] whileTrue: [
		| a |
		a := active at: i.
		(a endPos < curStart or: [a endPos = curStart and: [a startPos < curStart]])
			ifTrue: [active removeAt: i]
			ifFalse: [
				(a coversPos: curStart)
					ifTrue: [i := i + 1]
					ifFalse: [
						active removeAt: i.
						inactive add: a]]].
	"2. Check inactive: expire finished intervals, move re-entering intervals back to active."
	i := 1.
	[i <= inactive size] whileTrue: [
		| a |
		a := inactive at: i.
		(a endPos < curStart or: [a endPos = curStart and: [a startPos < curStart]])
			ifTrue: [inactive removeAt: i]
			ifFalse: [
				(a coversPos: curStart)
					ifTrue: [
						inactive removeAt: i.
						self insertActive: a into: active]
					ifFalse: [i := i + 1]]]
!
insertActive: iv into: active
	"Keep active sorted by ascending endPos."
	| i |
	i := 1.
	[i <= active size and: [(active at: i) endPos <= iv endPos]] whileTrue: [i := i + 1].
	active add: iv beforeIndex: i
!
pickFreeRegFor: iv active: active inactive: inactive isFPR: isFPR usedCalleeGPR: usedCalleeGPR
	| inUse pool hintReg isColdOnly preferColdCaller |
	inUse := Array new: 64 withAll: false.
	active do: [:a | inUse at: a vreg physReg + 1 put: true].
	inactive do: [:a |
		(inUse at: a vreg physReg + 1) ifFalse: [
			(a overlaps: iv) ifTrue: [inUse at: a vreg physReg + 1 put: true]]].
	hintReg := self resolveHintReg: iv vreg isFPR: isFPR.
	isColdOnly := isFPR not and: [hasProfile and: [entryWeight >= 16 and: [(iv spillCost * 4) < entryWeight]]].
	preferColdCaller := iv crossesCall and: [isFPR not and: [hasProfile and: [iv callCrossCount > 0 and: [iv callCrossCount <= 6 and: [
		(entryWeight >= 16 and: [(iv callCrossCost * 4) < entryWeight])
			or: [allocatableCalleeGPR size <= 6 and: [(iv callCrossCost * 64) < iv spillCost]]]]]]].
	"Check copy-coalescing hint first (unless cold-call allocation prefers a caller-saved reg or hint would dirty a brand-new callee-saved reg for a cold-only value)."
	(preferColdCaller not and: [hintReg notNil and: [(inUse at: hintReg + 1) not and: [
		(self isRegAllowed: hintReg forInterval: iv isFPR: isFPR) and: [
			isColdOnly not or: [(self isCalleeSavedGPR: hintReg) not or: [usedCalleeGPR includes: hintReg]]]]]]) ifTrue: [
		^hintReg].
	"Build preferred search order: callee-saved first if crossesCall (unless PGO shows crossed calls are much colder than entry/uses), else caller-saved then callee-saved."
	iv crossesCall
		ifTrue: [
			"PGO shrink-wrapping / cold-call caller-saved allocation: if all crossed calls are very cold relative to function entry (avoids prologue/epilogue saves) or relative to uses under a constrained callee-saved pool, prefer caller-saved regs first (supporting both spill-around-call and zero-spill remat)."
			preferColdCaller ifTrue: [
				(hintReg notNil and: [(self isColdCallerGPR: hintReg) and: [(inUse at: hintReg + 1) not and: [(self conflictsWithFixed: hintReg interval: iv) not]]]) ifTrue: [
					iv vreg callerSavedAcrossCall: true.
					self assignSpillSlotIfNeeded: iv vreg.
					^hintReg].
				coldCallerGPR do: [:r |
					((inUse at: r + 1) not and: [(self conflictsWithFixed: r interval: iv) not]) ifTrue: [
						iv vreg callerSavedAcrossCall: true.
						self assignSpillSlotIfNeeded: iv vreg.
						^r]]].
			pool := isFPR ifTrue: [allocatableCalleeFPR] ifFalse: [allocatableCalleeGPR].
			pool do: [:r |
				((inUse at: r + 1) not and: [(self conflictsWithFixed: r interval: iv) not and: [
					isColdOnly not or: [usedCalleeGPR includes: r]]]) ifTrue: [^r]].
			"Fallback cold-call caller-saved allocation when all allowed callee-saved GPRs are busy."
			(isFPR not and: [iv callCrossCount > 0 and: [iv callCrossCount <= 12 and: [(iv callCrossCost * 2) < iv spillCost or: [isColdOnly and: [(iv callCrossCost * 4) < entryWeight]]]]]) ifTrue: [
				(hintReg notNil and: [(self isColdCallerGPR: hintReg) and: [(inUse at: hintReg + 1) not and: [(self conflictsWithFixed: hintReg interval: iv) not]]]) ifTrue: [
					iv vreg callerSavedAcrossCall: true.
					self assignSpillSlotIfNeeded: iv vreg.
					^hintReg].
				coldCallerGPR do: [:r |
					((inUse at: r + 1) not and: [(self conflictsWithFixed: r interval: iv) not]) ifTrue: [
						iv vreg callerSavedAcrossCall: true.
						self assignSpillSlotIfNeeded: iv vreg.
						^r]]].
			^nil]
		ifFalse: [
			pool := isFPR ifTrue: [allocatableCallerFPR] ifFalse: [allocatableCallerGPR].
			pool do: [:r |
				((inUse at: r + 1) not and: [(self conflictsWithFixed: r interval: iv) not]) ifTrue: [^r]].
			pool := isFPR ifTrue: [allocatableCalleeFPR] ifFalse: [allocatableCalleeGPR].
			pool do: [:r |
				((inUse at: r + 1) not and: [(self conflictsWithFixed: r interval: iv) not and: [
					isColdOnly not or: [usedCalleeGPR includes: r]]]) ifTrue: [^r]].
			^nil]
!
resolveHintReg: vr isFPR: isFPR
	| h |
	h := vr hint.
	h isNil ifTrue: [^nil].
	h isInteger ifTrue: [^h].
	(h isKindOf: LTCVReg) ifTrue: [^h physReg].
	^nil
!
isRegAllowed: reg forInterval: iv isFPR: isFPR
	isFPR
		ifTrue: [
			(self isAllocatableFPR: reg) ifFalse: [^false].
			(iv crossesCall and: [(self isCalleeSavedFPR: reg) not]) ifTrue: [^false]]
		ifFalse: [
			(self isAllocatableGPR: reg) ifFalse: [^false].
			(irFn pinnedRegs includes: reg) ifTrue: [^false].
			(iv crossesCall and: [(self isCalleeSavedGPR: reg) not]) ifTrue: [^false]].
	^(self conflictsWithFixed: reg interval: iv) not
!
conflictsWithFixed: reg interval: iv
	| busy |
	busy := fixedBusy at: reg + 1.
	busy isEmpty ifTrue: [^false].
	busy do: [:rng |
		(iv overlapsFixedFrom: rng key to: rng value) ifTrue: [^true]].
	^false
!
spillOrEvict: iv active: active inactive: inactive isFPR: isFPR usedCalleeGPR: usedCalleeGPR usedCalleeFPR: usedCalleeFPR
	| bestVictim bestCost |
	bestVictim := nil.
	bestCost := iv spillCost.
	active do: [:cand |
		| reg |
		reg := cand vreg physReg.
		((self isRegAllowed: reg forInterval: iv isFPR: isFPR) and: [
			(inactive anySatisfy: [:ia | ia vreg physReg = reg and: [ia overlaps: iv]]) not]) ifTrue: [
			| cost |
			cost := cand spillCost.
			(cost < bestCost or: [cost = bestCost and: [cand endPos > iv endPos]]) ifTrue: [
				bestCost := cost.
				bestVictim := cand]]].
	bestVictim notNil
		ifTrue: [
			| reg |
			reg := bestVictim vreg physReg.
			bestVictim vreg physReg: nil.
			bestVictim vreg callerSavedAcrossCall: false.
			self assignSpillSlotIfNeeded: bestVictim vreg.
			active remove: bestVictim.
			iv vreg physReg: reg.
			self insertActive: iv into: active]
		ifFalse: [
			iv vreg physReg: nil.
			self assignSpillSlotIfNeeded: iv vreg]
!
assignSpillSlotIfNeeded: vr
	vr rematInfo notNil ifTrue: [^self].
	vr spillSlot isNil ifTrue: [
		spillCount := spillCount + 1.
		vr spillSlot: (spillCount - 1) * 8]
! !

!LTCRegAlloc methodsFor: 'stack frame layout'!
layoutStackFrame
	| off savedGPRBytes savedFPRBytes needsFP |
	"Stack frame layout (SP-relative upward):
	 [0 .. outgoingArgBytes)          : outgoing stack args
	 [outgoingArgBytes .. spillEnd)   : spill slots (8B each)
	 [spillEnd .. allocaEnd)          : local allocas (aligned)
	 [fpOff .. fpOff + 16)            : saved x29, x30 (if needed)
	 [gprOff .. gprEnd)               : saved callee-saved GPRs
	 [fprOff .. fprEnd)               : saved callee-saved FPRs
	 Total frameSize rounded up to 16 bytes."
	off := (mFn outgoingArgBytes + 15) bitAnd: -16.
	"Shift all spill slots by outgoingArgBytes."
	mFn vregs do: [:vr |
		vr spillSlot notNil ifTrue: [vr spillSlot: vr spillSlot + off]].
	off := off + (spillCount * 8).
	"Lay out allocas."
	irFn allocas do: [:al |
		| align |
		align := al alignment max: 1.
		off := (off + align - 1) bitAnd: (align - 1) bitInvert.
		al stackOffset: off.
		off := off + al byteSize].
	off := (off + 15) bitAnd: -16.
	savedGPRBytes := ((mFn savedGPRs size + 1) // 2) * 16.
	savedFPRBytes := ((mFn savedFPRs size + 1) // 2) * 16.
	needsFP := hasCalls or: [off > 0 or: [savedGPRBytes > 0 or: [savedFPRBytes > 0]]].
	needsFP ifTrue: [
		off := off + 16 + savedGPRBytes + savedFPRBytes.
		off := (off + 15) bitAnd: -16].
	mFn frameSize: off
! !

!LTCRegAlloc methodsFor: 'rewriting spills and pseudos'!
physGPR: r
	^mFn physRegs at: r + 1
!
physFPR: r
	^mFn physRegs at: r + 33
!
rewriteAllBlocks
	mFn blocks do: [:blk |
		| out |
		out := OrderedCollection new: blk instructions size + 4.
		blk instructions do: [:inst |
			self rewriteInst: inst into: out].
		blk instructions: out]
!
rewriteInst: inst into: out
	| op |
	op := inst op.
	"1. Skip dead defs of rematerializable spilled vregs."
	(inst defs size = 1 and: [inst defs first isVirtual and: [inst defs first physReg isNil and: [inst defs first rematInfo notNil]]]) ifTrue: [
		(#(#movz #movn #movk #orrImm #adrp #addLo #adrpGot #ldrGotLo #leaStack) includes: op) ifTrue: [^self]].
	"2. Expand #parCopy into concrete moves/loads/stores."
	op == #parCopy ifTrue: [
		self expandParCopy: inst into: out.
		^self].
	"3. Lower stack pseudo-instructions (#ldrStack, #strStack, #leaStack, #ldrArgStack)."
	op == #ldrStack ifTrue: [
		| al t off dst |
		al := inst aux at: 1.
		t := inst aux at: 2.
		off := al stackOffset + inst imm.
		dst := inst defs first.
		self emitStackLoadIntoVReg: dst offset: off type: t into: out.
		^self].
	op == #strStack ifTrue: [
		| al t off val |
		al := inst aux at: 1.
		t := inst aux at: 2.
		off := al stackOffset + inst imm.
		val := inst uses first.
		self emitStackStoreFromVReg: val offset: off type: t into: out.
		^self].
	op == #leaStack ifTrue: [
		| al off dst |
		al := inst aux.
		off := al stackOffset + inst imm.
		dst := inst defs first.
		self emitLeaSPIntoVReg: dst offset: off into: out.
		^self].
	op == #ldrArgStack ifTrue: [
		| off t dst |
		off := mFn frameSize + inst imm.
		t := inst aux.
		dst := inst defs first.
		self emitStackLoadIntoVReg: dst offset: off type: t into: out.
		^self].
	"4. General instruction: reload spilled uses into scratch regs, rewrite defs/uses to physical regs, store spilled defs."
	self rewriteGeneralInst: inst into: out
!
rewriteGeneralInst: inst into: out
	| gprScratches fprScratches nextG nextF newUses newDefs spillStores useMap |
	gprScratches := #(16 17 15).
	fprScratches := #(62 63).
	nextG := 1.
	nextF := 1.
	useMap := IdentityDictionary new.
	newUses := Array new: inst uses size.
	1 to: inst uses size do: [:i |
		| u |
		u := inst uses at: i.
		u isPhysical
			ifTrue: [newUses at: i put: u]
			ifFalse: [
				u physReg notNil
					ifTrue: [newUses at: i put: (mFn physRegs at: u physReg + 1)]
					ifFalse: [
						| sr |
						sr := useMap at: u ifAbsentPut: [
							| sReg |
							u isFPR
								ifTrue: [
									sReg := mFn physRegs at: (fprScratches at: nextF) + 1.
									nextF := nextF + 1]
								ifFalse: [
									sReg := mFn physRegs at: (gprScratches at: nextG) + 1.
									nextG := nextG + 1].
							self emitReloadOrRemat: u intoPhys: sReg into: out.
							sReg].
						newUses at: i put: sr]]].
	"Rewrite defs."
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
						| sReg |
						sReg := d isFPR
							ifTrue: [mFn physRegs at: (fprScratches at: i) + 1]
							ifFalse: [mFn physRegs at: (gprScratches at: i) + 1].
						newDefs at: i put: sReg.
						d spillSlot notNil ifTrue: [spillStores add: {sReg. d}]]]].
	"Skip trivial self-moves (MOV r, r / FMOV d, d) for 64-bit moves (keep 32-bit MOV w, w because it zero-extends upper 32 bits)."
	((inst op == #mov and: [inst aux == #x and: [newDefs first physReg = newUses first physReg]]) or: [
		inst op == #fmov and: [newDefs first physReg = newUses first physReg]]) ifTrue: [
		spillStores do: [:ss | self emitSpillStorePhys: (ss at: 1) vreg: (ss at: 2) into: out].
		^self].
	"For BLR, keep target physical reg in inst aux as well."
	(inst op == #blr and: [(inst aux isKindOf: LTCVReg)]) ifTrue: [
		| t |
		t := inst aux.
		inst aux: (t isPhysical
			ifTrue: [t]
			ifFalse: [t physReg notNil ifTrue: [mFn physRegs at: t physReg + 1] ifFalse: [useMap at: t]])].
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
			(info at: 3)
				ifTrue: [
					out add: (LTCMInst op: #adrpGot defs: {physReg} uses: #() imm: 0 aux: (info at: 2)).
					out add: (LTCMInst op: #ldrGotLo defs: {physReg} uses: {physReg} imm: 0 aux: (info at: 2))]
				ifFalse: [
					out add: (LTCMInst op: #adrp defs: {physReg} uses: #() imm: 0 aux: (info at: 2)).
					out add: (LTCMInst op: #addLo defs: {physReg} uses: {physReg} imm: 0 aux: (info at: 2))].
			^self].
		kind == #allocaAddr ifTrue: [
			self emitAddSPImm: (info at: 2) stackOffset intoPhys: physReg into: out.
			^self]].
	self emitSpillLoadPhys: physReg slot: vr spillSlot isFPR: vr isFPR into: out
!
emitSpillLoadPhys: physReg slot: slotOff isFPR: isFPR into: out
	| t |
	t := isFPR ifTrue: [#f64] ifFalse: [#u64].
	self emitSPLoadPhys: physReg offset: slotOff type: t into: out
!
emitSpillStorePhys: physReg vreg: vr into: out
	| t |
	t := vr isFPR ifTrue: [#f64] ifFalse: [#u64].
	self emitSPStorePhys: physReg offset: vr spillSlot type: t into: out
!
emitStackLoadIntoVReg: dst offset: off type: t into: out
	dst isPhysical ifTrue: [
		self emitSPLoadPhys: dst offset: off type: t into: out.
		^self].
	dst physReg notNil
		ifTrue: [self emitSPLoadPhys: (mFn physRegs at: dst physReg + 1) offset: off type: t into: out]
		ifFalse: [
			| sr |
			sr := dst isFPR ifTrue: [self physFPR: 30] ifFalse: [self physGPR: 16].
			self emitSPLoadPhys: sr offset: off type: t into: out.
			dst spillSlot notNil ifTrue: [self emitSpillStorePhys: sr vreg: dst into: out]]
!
emitStackStoreFromVReg: val offset: off type: t into: out
	| srcPhys |
	val isPhysical
		ifTrue: [srcPhys := val]
		ifFalse: [
			val physReg notNil
				ifTrue: [srcPhys := mFn physRegs at: val physReg + 1]
				ifFalse: [
					srcPhys := val isFPR ifTrue: [self physFPR: 30] ifFalse: [self physGPR: 16].
					self emitReloadOrRemat: val intoPhys: srcPhys into: out]].
	self emitSPStorePhys: srcPhys offset: off type: t into: out
!
emitLeaSPIntoVReg: dst offset: off into: out
	dst physReg notNil
		ifTrue: [self emitAddSPImm: off intoPhys: (mFn physRegs at: dst physReg + 1) into: out]
		ifFalse: [
			| sr |
			sr := self physGPR: 16.
			self emitAddSPImm: off intoPhys: sr into: out.
			dst spillSlot notNil ifTrue: [self emitSpillStorePhys: sr vreg: dst into: out]]
!
emitSPLoadPhys: physReg offset: off type: t into: out
	| sp sz |
	sp := self physGPR: 31.
	sz := LTCType byteSize: t.
	(off >= 0 and: [off \\ sz = 0 and: [off // sz <= 4095]]) ifTrue: [
		out add: (LTCMInst op: #ldrImm defs: {physReg} uses: {sp} imm: off aux: t).
		^self].
	self emitAddSPImm: off intoPhys: (self physGPR: 15) into: out.
	out add: (LTCMInst op: #ldrImm defs: {physReg} uses: {self physGPR: 15} imm: 0 aux: t)
!
emitSPStorePhys: physReg offset: off type: t into: out
	| sp sz |
	sp := self physGPR: 31.
	sz := LTCType byteSize: t.
	(off >= 0 and: [off \\ sz = 0 and: [off // sz <= 4095]]) ifTrue: [
		out add: (LTCMInst op: #strImm defs: #() uses: {physReg. sp} imm: off aux: t).
		^self].
	self emitAddSPImm: off intoPhys: (self physGPR: 15) into: out.
	out add: (LTCMInst op: #strImm defs: #() uses: {physReg. self physGPR: 15} imm: 0 aux: t)
!
emitAddSPImm: off intoPhys: dstPhys into: out
	| sp |
	sp := self physGPR: 31.
	off = 0 ifTrue: [
		out add: (LTCMInst op: #addImm defs: {dstPhys} uses: {sp} imm: 0 aux: {#x. 0}).
		^self].
	(off > 0 and: [off <= 4095]) ifTrue: [
		out add: (LTCMInst op: #addImm defs: {dstPhys} uses: {sp} imm: off aux: {#x. 0}).
		^self].
	(off > 0 and: [(off bitAnd: 4095) = 0 and: [(off bitShift: -12) <= 4095]]) ifTrue: [
		out add: (LTCMInst op: #addImm defs: {dstPhys} uses: {sp} imm: (off bitShift: -12) aux: {#x. 12}).
		^self].
	(off > 0 and: [off <= 16rFFFFFF]) ifTrue: [
		out add: (LTCMInst op: #addImm defs: {dstPhys} uses: {sp} imm: (off bitShift: -12) aux: {#x. 12}).
		out add: (LTCMInst op: #addImm defs: {dstPhys} uses: {dstPhys} imm: (off bitAnd: 4095) aux: {#x. 0}).
		^self].
	self emitLoadIntConstPhys: off into: dstPhys is64: true into: out.
	out add: (LTCMInst op: #addSPReg defs: {dstPhys} uses: {sp. dstPhys} imm: nil aux: #x)
!
emitLoadIntConstPhys: u into: dst is64: is64 into: out
	| wSym first |
	wSym := is64 ifTrue: [#x] ifFalse: [#w].
	(u >= 0 and: [u <= 16rFFFF]) ifTrue: [
		out add: (LTCMInst op: #movz defs: {dst} uses: #() imm: u aux: {wSym. 0}).
		^self].
	first := true.
	0 to: (is64 ifTrue: [48] ifFalse: [16]) by: 16 do: [:sh |
		| chunk |
		chunk := (u bitShift: sh negated) bitAnd: 16rFFFF.
		chunk ~= 0 ifTrue: [
			first
				ifTrue: [
					out add: (LTCMInst op: #movz defs: {dst} uses: #() imm: chunk aux: {wSym. sh}).
					first := false]
				ifFalse: [
					out add: (LTCMInst op: #movk defs: {dst} uses: {dst} imm: chunk aux: {wSym. sh})]]].
	first ifTrue: [out add: (LTCMInst op: #movz defs: {dst} uses: #() imm: 0 aux: {wSym. 0})]
! !

!LTCRegAlloc methodsFor: 'parallel copy expansion'!
expandParCopy: inst into: out
	"Expand parallel copy defs[i] := uses[i] handling register and spill-slot chains and cycles via two scratch regs."
	| copies |
	copies := OrderedCollection new: inst defs size.
	1 to: inst defs size do: [:i |
		| d s dLoc sLoc |
		d := inst defs at: i.
		s := inst uses at: i.
		"Skip dead remat-only or unused spilled destinations."
		(d isVirtual and: [d physReg isNil and: [d spillSlot isNil]]) ifFalse: [
			dLoc := d physReg ifNotNil: [:r | r] ifNil: [-1 - d spillSlot].
			sLoc := s physReg
				ifNotNil: [:r | r]
				ifNil: [s rematInfo isNil ifTrue: [-1 - s spillSlot] ifFalse: [nil]].
			"Skip self-copies (same physical register or same spill slot)."
			dLoc = sLoc ifFalse: [
				copies add: {dLoc. sLoc. d isFPR. d. s}]]].
	[copies isEmpty] whileFalse: [
		| readyIdx |
		readyIdx := 0.
		1 to: copies size do: [:i |
			readyIdx = 0 ifTrue: [
				| dstLoc |
				dstLoc := (copies at: i) at: 1.
				(copies anySatisfy: [:other | (other at: 2) = dstLoc]) ifFalse: [readyIdx := i]]].
		readyIdx > 0
			ifTrue: [
				| c |
				c := copies removeAt: readyIdx.
				self emitParCopyEntry: c into: out]
			ifFalse: [
				"Pure cycle over registers and/or spill slots: save first copy's src into secondary scratch (r10/xmm14 or x17/d31)."
				| c srcLoc isFPR tmpR |
				c := copies first.
				srcLoc := c at: 2.
				isFPR := c at: 3.
				tmpR := isFPR ifTrue: [self scratchFPR2] ifFalse: [self scratchGPR2].
				srcLoc >= 0
					ifTrue: [self emitPhysMoveFrom: srcLoc to: tmpR isFPR: isFPR into: out]
					ifFalse: [self emitSpillLoadPhys: (mFn physRegs at: tmpR + 1) slot: (-1 - srcLoc) isFPR: isFPR into: out].
				copies do: [:other |
					(other at: 2) = srcLoc ifTrue: [other at: 2 put: tmpR]]]]
!
emitParCopyEntry: c into: out
	| dstLoc srcLoc isFPR d s |
	dstLoc := c at: 1.
	srcLoc := c at: 2.
	isFPR := c at: 3.
	d := c at: 4.
	s := c at: 5.
	dstLoc >= 0
		ifTrue: [
			| dPhys |
			(srcLoc notNil and: [srcLoc >= 0]) ifTrue: [
				self emitPhysMoveFrom: srcLoc to: dstLoc isFPR: isFPR into: out.
				^self].
			dPhys := mFn physRegs at: dstLoc + 1.
			srcLoc isNil
				ifTrue: [self emitReloadOrRemat: s intoPhys: dPhys into: out]
				ifFalse: [self emitSpillLoadPhys: dPhys slot: (-1 - srcLoc) isFPR: isFPR into: out]]
		ifFalse: [
			| sr |
			(srcLoc notNil and: [srcLoc >= 0]) ifTrue: [
				self emitSpillStorePhys: (mFn physRegs at: srcLoc + 1) vreg: d into: out.
				^self].
			sr := mFn physRegs at: (isFPR ifTrue: [self scratchFPR] ifFalse: [self scratchGPR]) + 1.
			srcLoc isNil
				ifTrue: [self emitReloadOrRemat: s intoPhys: sr into: out]
				ifFalse: [self emitSpillLoadPhys: sr slot: (-1 - srcLoc) isFPR: isFPR into: out].
			self emitSpillStorePhys: sr vreg: d into: out]
!
emitPhysMoveFrom: srcR to: dstR isFPR: isFPR into: out
	srcR = dstR ifTrue: [^self].
	isFPR
		ifTrue: [out add: (LTCMInst op: #fmov defs: {mFn physRegs at: dstR + 1} uses: {mFn physRegs at: srcR + 1} imm: nil aux: #d)]
		ifFalse: [out add: (LTCMInst op: #mov defs: {mFn physRegs at: dstR + 1} uses: {mFn physRegs at: srcR + 1} imm: nil aux: #x)]
! !

!LTCRegAlloc methodsFor: 'prologue and epilogue'!
insertPrologueAndEpilogue
	| fsz entry pro savedGPRs savedFPRs saveOff sp fp lr |
	fsz := mFn frameSize.
	fsz = 0 ifTrue: [^self].
	sp := self physGPR: 31.
	fp := self physGPR: 29.
	lr := self physGPR: 30.
	savedGPRs := mFn savedGPRs.
	savedFPRs := mFn savedFPRs.
	"Compute offset of saved FP/LR pair right below saved GPRs and FPRs."
	saveOff := fsz - ((((savedGPRs size + 1) // 2) + ((savedFPRs size + 1) // 2) + 1) * 16).
	"Build prologue."
	pro := OrderedCollection new.
	self emitAdjustSP: fsz negated into: pro.
	self emitSavePair: fp and: lr atOffset: saveOff isFPR: false into: pro.
	self emitAddSPImm: saveOff intoPhys: fp into: pro.
	self emitSaveRegList: savedGPRs startingAt: saveOff + 16 isFPR: false into: pro.
	self emitSaveRegList: savedFPRs startingAt: saveOff + 16 + (((savedGPRs size + 1) // 2) * 16) isFPR: true into: pro.
	entry := mFn blocks first.
	pro addAll: entry instructions.
	entry instructions: pro.
	"Insert epilogue before every #ret instruction."
	mFn blocks do: [:blk |
		| hasRet |
		hasRet := blk instructions anySatisfy: [:i | i op == #ret].
		hasRet ifTrue: [
			| out |
			out := OrderedCollection new: blk instructions size + 8.
			blk instructions do: [:inst |
				inst op == #ret
					ifTrue: [
						self emitRestoreRegList: savedFPRs startingAt: saveOff + 16 + (((savedGPRs size + 1) // 2) * 16) isFPR: true into: out.
						self emitRestoreRegList: savedGPRs startingAt: saveOff + 16 isFPR: false into: out.
						self emitRestorePair: fp and: lr atOffset: saveOff isFPR: false into: out.
						self emitAdjustSP: fsz into: out.
						out add: inst]
					ifFalse: [out add: inst]].
			blk instructions: out]]
!
emitAdjustSP: delta into: out
	| sp absD |
	sp := self physGPR: 31.
	absD := delta abs.
	absD = 0 ifTrue: [^self].
	absD <= 4095 ifTrue: [
		out add: (LTCMInst op: (delta < 0 ifTrue: [#subImm] ifFalse: [#addImm]) defs: {sp} uses: {sp} imm: absD aux: {#x. 0}).
		^self].
	((absD bitAnd: 4095) = 0 and: [(absD bitShift: -12) <= 4095]) ifTrue: [
		out add: (LTCMInst op: (delta < 0 ifTrue: [#subImm] ifFalse: [#addImm]) defs: {sp} uses: {sp} imm: (absD bitShift: -12) aux: {#x. 12}).
		^self].
	absD <= 16rFFFFFF ifTrue: [
		out add: (LTCMInst op: (delta < 0 ifTrue: [#subImm] ifFalse: [#addImm]) defs: {sp} uses: {sp} imm: (absD bitShift: -12) aux: {#x. 12}).
		(absD bitAnd: 4095) ~= 0 ifTrue: [
			out add: (LTCMInst op: (delta < 0 ifTrue: [#subImm] ifFalse: [#addImm]) defs: {sp} uses: {sp} imm: (absD bitAnd: 4095) aux: {#x. 0})].
		^self].
	self emitLoadIntConstPhys: absD into: (self physGPR: 16) is64: true into: out.
	out add: (LTCMInst op: (delta < 0 ifTrue: [#subSPReg] ifFalse: [#addSPReg]) defs: {sp} uses: {sp. self physGPR: 16} imm: nil aux: #x)
!
emitSavePair: r1 and: r2 atOffset: off isFPR: isFPR into: out
	| sp wSym |
	sp := self physGPR: 31.
	wSym := isFPR ifTrue: [#d] ifFalse: [#x].
	(off >= 0 and: [off <= 504]) ifTrue: [
		out add: (LTCMInst op: #stpImm defs: #() uses: {r1. r2. sp} imm: off aux: wSym).
		^self].
	self emitAddSPImm: off intoPhys: (self physGPR: 16) into: out.
	out add: (LTCMInst op: #stpImm defs: #() uses: {r1. r2. self physGPR: 16} imm: 0 aux: wSym)
!
emitRestorePair: r1 and: r2 atOffset: off isFPR: isFPR into: out
	| sp wSym |
	sp := self physGPR: 31.
	wSym := isFPR ifTrue: [#d] ifFalse: [#x].
	(off >= 0 and: [off <= 504]) ifTrue: [
		out add: (LTCMInst op: #ldpImm defs: {r1. r2} uses: {sp} imm: off aux: wSym).
		^self].
	self emitAddSPImm: off intoPhys: (self physGPR: 16) into: out.
	out add: (LTCMInst op: #ldpImm defs: {r1. r2} uses: {self physGPR: 16} imm: 0 aux: wSym)
!
emitSaveRegList: regNums startingAt: startOff isFPR: isFPR into: out
	| i off |
	i := 1.
	off := startOff.
	[i <= regNums size] whileTrue: [
		i + 1 <= regNums size
			ifTrue: [
				self emitSavePair: (mFn physRegs at: (regNums at: i) + 1) and: (mFn physRegs at: (regNums at: i + 1) + 1) atOffset: off isFPR: isFPR into: out.
				i := i + 2.
				off := off + 16]
			ifFalse: [
				self emitSPStorePhys: (mFn physRegs at: (regNums at: i) + 1) offset: off type: (isFPR ifTrue: [#f64] ifFalse: [#u64]) into: out.
				i := i + 1.
				off := off + 16]]
!
emitRestoreRegList: regNums startingAt: startOff isFPR: isFPR into: out
	| i off |
	i := 1.
	off := startOff.
	[i <= regNums size] whileTrue: [
		i + 1 <= regNums size
			ifTrue: [
				self emitRestorePair: (mFn physRegs at: (regNums at: i) + 1) and: (mFn physRegs at: (regNums at: i + 1) + 1) atOffset: off isFPR: isFPR into: out.
				i := i + 2.
				off := off + 16]
			ifFalse: [
				self emitSPLoadPhys: (mFn physRegs at: (regNums at: i) + 1) offset: off type: (isFPR ifTrue: [#f64] ifFalse: [#u64]) into: out.
				i := i + 1.
				off := off + 16]]
! !
