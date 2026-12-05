Object subclass: #LTCOptimizer
	instanceVariableNames: 'module nonEscapingGlobals modifiedGlobalsByFunc'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCOptimizer comment: 'I optimize an LTCModule in SSA IR form: whole-program inlining (LTO, profile-guided when profileData is attached), non-escaping global alias analysis, CFG simplification, constant folding, algebraic simplification, strength reduction, offset folding into loads/stores, dominator-tree GVN, local load/store and pinned-register forwarding, LICM, worklist DCE, and profile-guided hot/cold trace block layout.'!

!LTCOptimizer class methodsFor: 'optimizing'!
optimize: anLTCModule
	^self new optimizeModule: anLTCModule
!
optimize: anLTCModule profileMeta: metaPath defaultRaw: rawPath
	^self new optimizeModuleForProfileGen: anLTCModule metaFile: metaPath defaultRawPath: rawPath
! !

!LTCOptimizer methodsFor: 'pipeline'!
optimizeModule: anLTCModule
	module := anLTCModule.
	nonEscapingGlobals := Set new.
	modifiedGlobalsByFunc := nil.
	"Pass 1: quick local simplification + DCE on all functions so size estimates and PGO block indices match."
	module functions do: [:fn |
		self simplifyFunction: fn].
	"Pass 1.5: attach PGO block execution counts when compiling with a profile."
	module profileData notNil ifTrue: [
		module profileData attachToModule: module].
	"Identify non-escaping scalar globals for alias-free load forwarding and LICM."
	nonEscapingGlobals := self computeNonEscapingGlobals.
	"Pass 2: size-aware (and profile-guided when available) whole-program function inlining (LTO)."
	self inlineSmallFunctions.
	"Pass 2.5: drop static functions that became unreachable after inlining."
	self eliminateDeadFunctions.
	"Compute interprocedural modified non-escaping globals for LICM across calls."
	modifiedGlobalsByFunc := self computeModifiedGlobalsByFunc.
	"Pass 3: full optimization pipeline on every remaining function."
	module functions do: [:fn |
		self optimizeFunction: fn].
	"Pass 4: drop any further static functions made dead by constant folding / DCE."
	self eliminateDeadFunctions.
	^module
!
optimizeModuleForProfileGen: anLTCModule metaFile: metaPath defaultRawPath: rawPath
	module := anLTCModule.
	nonEscapingGlobals := Set new.
	modifiedGlobalsByFunc := nil.
	"Pass 1: identical to normal/PGO-use Pass 1 so block indices match 1:1."
	module functions do: [:fn |
		self simplifyFunction: fn].
	"Instrument every post-Pass-1 block and add pure-IR atexit profile dumper."
	LTCProfileData instrumentModule: module metaFile: metaPath defaultRawPath: rawPath.
	"Optimize instrumented functions (without inlining) so training runs quickly."
	module functions do: [:fn |
		self optimizeFunction: fn].
	^module
!
simplifyFunction: fn
	fn blocks isEmpty ifTrue: [^self].
	self resolveAllOperands: fn.
	self removeUnreachableBlocks: fn.
	self simplifyInstructions: fn.
	self localForwarding: fn.
	self deadCodeElimination: fn.
	self cleanupCFG: fn
!
optimizeFunction: fn
	fn blocks isEmpty ifTrue: [^self].
	self resolveAllOperands: fn.
	self removeUnreachableBlocks: fn.
	self promoteScalarAllocas: fn.
	self simplifyInstructions: fn.
	self localForwarding: fn.
	self deadCodeElimination: fn.
	self cleanupCFG: fn.
	self computeDominators: fn.
	self computeLoopDepths: fn.
	self hoistLoopInvariants: fn.
	self dominatorGVN: fn.
	self propagateBranchConditions: fn.
	self simplifyAlgebraAndKnownBits: fn.
	self simplifyInstructions: fn.
	self localForwarding: fn.
	self deadCodeElimination: fn.
	self cleanupCFG: fn.
	(self combineRangeChecks: fn) ifTrue: [
		self cleanupCFG: fn].
	self simplifyAlgebraAndKnownBits: fn.
	self simplifyInstructions: fn.
	self deadCodeElimination: fn.
	self recognizeWordFillLoops: fn.
	self mergeIdenticalColdBlocks: fn.
	(self tailDuplicateComputedGoto: fn) ifTrue: [
		self localForwarding: fn.
		self deadCodeElimination: fn].
	self sinkPinnedWrites: fn.
	self computeDominators: fn.
	self computeLoopDepths: fn.
	self orderBlocksHotCold: fn
! !

!LTCOptimizer methodsFor: 'whole-program inlining'!
computeAddrTakenFunctions
	| taken |
	taken := Set new.
	module globals do: [:g |
		g relocations do: [:rel |
			(rel at: 3) ~~ #string ifTrue: [taken add: (rel at: 2)]]].
	module functions do: [:fn |
		fn blocks do: [:b |
			b instructions do: [:inst |
				inst op == #funcAddr ifTrue: [taken add: inst aux]]]].
	^taken
!
functionHasLoop: fn
	"Return true iff fn's CFG contains a real cycle (DFS back-edge to an active gray block)."
	| state stack |
	fn blocks size <= 1 ifTrue: [
		fn blocks isEmpty ifTrue: [^false].
		^fn blocks first terminatorTargets identityIncludes: fn blocks first].
	"state: 1 = gray (on DFS stack), 2 = black (finished)"
	state := IdentityDictionary new: fn blocks size * 2.
	stack := OrderedCollection new.
	stack add: {fn entryBlock. 1}.
	state at: fn entryBlock put: 1.
	[stack isEmpty] whileFalse: [
		| top b idx targets |
		top := stack last.
		b := top at: 1.
		idx := top at: 2.
		targets := b terminatorTargets.
		idx <= targets size
			ifTrue: [
				| t st |
				top at: 2 put: idx + 1.
				t := targets at: idx.
				st := state at: t ifAbsent: [0].
				st = 1 ifTrue: [^true].
				st = 0 ifTrue: [
					state at: t put: 1.
					stack add: {t. 1}]]
			ifFalse: [
				state at: b put: 2.
				stack removeLast]].
	^false
!
functionHasNoReturnCall: fn
	fn blocks do: [:b |
		b instructions do: [:inst |
			((inst op == #call and: [(inst aux at: 6) == true]) or: [
				inst op == #callIndirect and: [(inst aux at: 2) == true]]) ifTrue: [^true]]].
	^false
!
functionHasCall: fn
	fn blocks do: [:b |
		b instructions do: [:inst |
			(inst op == #call or: [inst op == #callIndirect]) ifTrue: [^true]]].
	^false
!
inlineSmallFunctions
	| callCounts callerFuncs addrTaken smallSet singleSet singleCallerFuncSet hotMediumSet |
	callCounts := Dictionary new.
	callerFuncs := Dictionary new.
	module functions do: [:fn |
		fn blocks do: [:b |
			b instructions do: [:inst |
				inst op == #call ifTrue: [
					| target |
					target := inst aux at: 1.
					callCounts at: target put: (callCounts at: target ifAbsent: [0]) + 1.
					(callerFuncs at: target ifAbsentPut: [Set new]) add: fn name]]]].
	addrTaken := self computeAddrTakenFunctions.
	smallSet := IdentitySet new.
	singleSet := IdentitySet new.
	singleCallerFuncSet := IdentitySet new.
	hotMediumSet := IdentitySet new.
	module functions do: [:fn |
		| c isSingle isSingleCallerFunc hasLoop hasNR sz |
		c := callCounts at: fn name ifAbsent: [0].
		isSingle := c = 1 and: [fn isStatic and: [fn isExport not and: [(addrTaken includes: fn name) not]]].
		isSingleCallerFunc := c > 0 and: [c <= 4 and: [fn isStatic and: [fn isExport not and: [(addrTaken includes: fn name) not and: [(callerFuncs at: fn name) size = 1]]]]].
		hasLoop := self functionHasLoop: fn.
		hasNR := self functionHasNoReturnCall: fn.
		(self canBeInlined: fn callCount: c isSingleStatic: isSingle isSingleCallerFunc: isSingleCallerFunc hasLoop: hasLoop hasNoReturn: hasNR) ifTrue: [
			sz := fn instructionCount.
			(isSingleCallerFunc and: [isSingle not and: [sz <= 180]]) ifTrue: [
				singleCallerFuncSet add: fn].
			isSingle
				ifTrue: [singleSet add: fn]
				ifFalse: [
					(sz <= 35 and: [hasLoop not])
						ifTrue: [smallSet add: fn]
						ifFalse: [hotMediumSet add: fn]]]].
	"Round 1: inline tiny & size-budgeted small helpers (<= 35 insts, no loops) first."
	smallSet notEmpty ifTrue: [
		module functions do: [:caller |
			self inlineInto: caller candidates: smallSet singleStatic: singleSet singleCallerFunc: singleCallerFuncSet maxCalleeSize: 38]].
	"Round 2a/2b: inline single-caller static + hot helpers into outer callers first while medium callees remain compact (up to 3 levels in PGO mode)."
	hotMediumSet addAll: singleSet.
	hotMediumSet addAll: smallSet.
	hotMediumSet notEmpty ifTrue: [
		| maxPasses pass anyChanged |
		maxPasses := module profileData notNil ifTrue: [3] ifFalse: [1].
		pass := 0.
		anyChanged := true.
		[anyChanged and: [pass < maxPasses]] whileTrue: [
			anyChanged := false.
			pass := pass + 1.
			module functions do: [:caller |
				(hotMediumSet includes: caller) ifFalse: [
					(self inlineInto: caller candidates: hotMediumSet singleStatic: singleSet singleCallerFunc: singleCallerFuncSet maxCalleeSize: 450)
						ifTrue: [anyChanged := true]]]].
		"Round 2c/2d: inline helpers into hotMediumSet functions themselves (up to 3 levels in PGO mode)."
		pass := 0.
		anyChanged := true.
		[anyChanged and: [pass < maxPasses]] whileTrue: [
			anyChanged := false.
			pass := pass + 1.
			module functions do: [:caller |
				(hotMediumSet includes: caller) ifTrue: [
					(self inlineInto: caller candidates: hotMediumSet singleStatic: singleSet singleCallerFunc: singleCallerFuncSet maxCalleeSize: 450)
						ifTrue: [anyChanged := true]]]]]
!
canBeInlined: fn callCount: count isSingleStatic: isSingle isSingleCallerFunc: isSingleCallerFunc hasLoop: hasLoop hasNoReturn: hasNR
	| sz name prof |
	fn blocks isEmpty ifTrue: [^false].
	fn hasComputedGoto ifTrue: [^false].
	fn isNoReturn ifTrue: [^false].
	fn jumpTables notEmpty ifTrue: [^false].
	count = 0 ifTrue: [^false].
	name := fn name.
	name = 'main' ifTrue: [^false].
	"Avoid inlining recursive functions (direct self-recursion)."
	fn blocks do: [:b |
		b instructions do: [:inst |
			(inst op == #call and: [(inst aux at: 1) = name]) ifTrue: [^false]]].
	sz := fn instructionCount.
	"Single-caller static non-address-taken functions shrink code size when their dead copy is eliminated."
	(isSingle and: [sz <= 450]) ifTrue: [^true].
	"Profile-guided mode: allow hot callees to be selectively inlined at hot sites."
	prof := module profileData.
	prof notNil ifTrue: [
		| entryCnt |
		entryCnt := prof entryCountFor: name.
		(isSingleCallerFunc and: [entryCnt >= prof hotThreshold and: [sz <= 400]]) ifTrue: [^true].
		(entryCnt >= prof hotThreshold and: [sz <= 280 and: [hasNR not or: [count <= 4]]]) ifTrue: [^true].
		hasNR ifTrue: [^false].
		entryCnt = 0 ifTrue: [^sz <= 16 and: [hasLoop not]].
		(sz <= 24 and: [hasLoop not]) ifTrue: [^true].
		(sz <= 65 and: [count <= 3 and: [hasLoop not]]) ifTrue: [^true].
		^false].
	"Never duplicate functions containing noreturn calls across multiple callers without PGO."
	hasNR ifTrue: [^false].
	"Static heuristic fallback (no PGO profile)."
	hasLoop ifTrue: [^sz <= 24 and: [count <= 3]].
	sz <= 18 ifTrue: [^true].
	(sz <= 35 and: [(sz - 8) * count <= 360]) ifTrue: [^true].
	(sz <= 90 and: [count <= 3]) ifTrue: [^true].
	^false
!
inlineInto: caller candidates: inlineable singleStatic: singleSet singleCallerFunc: singleCallerFuncSet maxCalleeSize: calleeLimit
	| callerSize callerEntryCnt maxSize hasJT isHugeCaller prof hotThresh changed |
	caller blocks isEmpty ifTrue: [^false].
	callerSize := caller instructionCount.
	callerEntryCnt := caller entryBlock execCount ifNil: [0].
	hasJT := caller hasComputedGoto or: [caller jumpTables notEmpty].
	isHugeCaller := callerSize > 2500 and: [hasJT not].
	prof := module profileData.
	hotThresh := prof notNil ifTrue: [prof hotThreshold] ifFalse: [0].
	maxSize := hasJT
		ifTrue: [callerSize + 2500]
		ifFalse: [isHugeCaller ifTrue: [callerSize + 800] ifFalse: [4500]].
	callerSize >= maxSize ifTrue: [^false].
	changed := false.
	1 to: caller blocks size do: [:bi |
		| blk idx |
		bi <= caller blocks size ifTrue: [
			blk := caller blocks at: bi.
			idx := 1.
			[idx <= blk instructions size and: [callerSize < maxSize]] whileTrue: [
				| inst |
				inst := blk instructions at: idx.
				(inst op == #call and: [inst replacement isNil])
					ifTrue: [
						| callee cSz isSingle isSingleCallerFunc allow |
						callee := module functionNamed: (inst aux at: 1).
						(callee notNil and: [callee ~~ caller and: [(inlineable includes: callee) and: [
							callee paramTypes size = inst operands size]]])
							ifTrue: [
								cSz := callee instructionCount.
								isSingle := singleSet includes: callee.
								isSingleCallerFunc := singleCallerFuncSet includes: callee.
								allow := cSz <= calleeLimit.
								allow ifTrue: [
									isSingle
										ifTrue: [
											"Avoid bloating giant functions with large single-callers that hurt register allocation."
											(isHugeCaller and: [cSz > 80]) ifTrue: [allow := false]]
										ifFalse: [
											prof notNil
												ifTrue: [
													| siteCount isRelCold |
													siteCount := blk execCount ifNil: [0].
													isRelCold := callerEntryCnt > 0 and: [(siteCount * 50) < callerEntryCnt].
													siteCount = 0
														ifTrue: [allow := cSz <= 10]
														ifFalse: [
															isRelCold
																ifTrue: [allow := cSz <= 16]
																ifFalse: [
																	siteCount < hotThresh
																		ifTrue: [
																			allow := blk isCold not and: [isHugeCaller not and: [
																				cSz <= 24 or: [isSingleCallerFunc and: [hasJT not and: [cSz <= 240]]]]]]
																		ifFalse: [
																			"Hot call site in PGO profile."
																			hasJT
																				ifTrue: [
																					allow := cSz <= 65 or: [
																						cSz <= 140 and: [(self functionHasCall: callee) not and: [(self functionHasLoop: callee) not]]]]
																				ifFalse: [
																					isHugeCaller
																						ifTrue: [allow := cSz <= 24]
																						ifFalse: [
																							allow := siteCount >= (hotThresh * 10)
																								ifTrue: [cSz <= 380]
																								ifFalse: [cSz <= 240]]]]]]]
												ifFalse: [
													"Static heuristic fallback."
													blk isCold ifTrue: [allow := cSz <= 12].
													hasJT ifTrue: [allow := cSz <= 45].
													isHugeCaller ifTrue: [allow := cSz <= 16]]]].
								allow
									ifTrue: [
										self inlineCall: inst atIndex: idx inBlock: blk of: caller callee: callee.
										callerSize := callerSize + cSz.
										changed := true.
										"blk was split at idx; stop scanning this block (continuation block will be scanned later)."
										idx := blk instructions size + 1]
									ifFalse: [idx := idx + 1]]
							ifFalse: [idx := idx + 1]]
					ifFalse: [idx := idx + 1]]]].
	changed ifTrue: [
		caller rebuildCFGEdges.
		self simplifyFunction: caller].
	^changed
!
eliminateDeadFunctions
	| reachable work |
	reachable := IdentitySet new.
	work := OrderedCollection new.
	"Seed roots: non-static, exported, main, and any function referenced by global data relocations."
	module functions do: [:fn |
		(fn isStatic not or: [fn isExport or: [fn name = 'main']]) ifTrue: [
			(reachable includes: fn) ifFalse: [
				reachable add: fn.
				work add: fn]]].
	module globals do: [:g |
		g relocations do: [:rel |
			(rel at: 3) ~~ #string ifTrue: [
				| target |
				target := module functionNamed: (rel at: 2).
				(target notNil and: [(reachable includes: target) not]) ifTrue: [
					reachable add: target.
					work add: target]]]].
	"BFS across direct calls and funcAddr references."
	[work isEmpty] whileFalse: [
		| fn |
		fn := work removeLast.
		fn blocks do: [:b |
			b instructions do: [:inst |
				| op targetName target |
				op := inst op.
				targetName := op == #call
					ifTrue: [inst aux at: 1]
					ifFalse: [op == #funcAddr ifTrue: [inst aux] ifFalse: [nil]].
				targetName notNil ifTrue: [
					target := module functionNamed: targetName.
					(target notNil and: [(reachable includes: target) not]) ifTrue: [
						reachable add: target.
						work add: target]]]]].
	reachable size < module functions size ifTrue: [
		module pruneFunctions: reachable]
!
coldBlockSignature: aBlock
	"Return a canonical key string if aBlock is a self-contained cold noreturn/unreachable block, or nil otherwise."
	| instIndex s |
	aBlock phis isEmpty ifFalse: [^nil].
	aBlock terminatorTargets isEmpty ifFalse: [^nil].
	aBlock instructions isEmpty ifTrue: [^nil].
	instIndex := IdentityDictionary new: aBlock instructions size * 2.
	aBlock instructions doWithIndex: [:inst :i | instIndex at: inst put: i].
	s := WriteStream on: String new.
	aBlock instructions do: [:inst |
		| op aux |
		op := inst op.
		(#(#allocaAddr #phi #callIndirect #jumpTableAddr #param) includes: op) ifTrue: [^nil].
		s nextPutAll: op asString; nextPut: $:; nextPutAll: inst type asString; nextPut: $(.
		inst operands do: [:o |
			| r idx |
			r := o resolve.
			idx := instIndex at: r ifAbsent: [0].
			idx = 0 ifTrue: [^nil].
			s nextPutAll: idx printString; nextPut: $,].
		s nextPut: $).
		aux := inst aux.
		op == #call
			ifTrue: [s nextPutAll: (aux at: 1); nextPut: $;]
			ifFalse: [
				op == #globalAddr
					ifTrue: [s nextPutAll: (aux isString ifTrue: [aux] ifFalse: [aux name]); nextPut: $;]
					ifFalse: [
						(op == #constInt or: [op == #constFloat or: [op == #stringAddr or: [op == #load or: [op == #store or: [op == #funcAddr]]]]])
							ifTrue: [s nextPutAll: aux printString; nextPut: $;]
							ifFalse: [
								aux notNil ifTrue: [s nextPutAll: aux printString; nextPut: $;]]]]].
	^s contents
!
mergeIdenticalColdBlocks: fn
	| seen remap changed |
	fn blocks size <= 3 ifTrue: [^self].
	seen := Dictionary new.
	remap := IdentityDictionary new.
	fn blocks do: [:b |
		| term hasNR |
		b ~~ fn entryBlock ifTrue: [
			term := b terminator.
			hasNR := (term notNil and: [term op == #unreachable]) or: [
				b instructions anySatisfy: [:inst | inst op == #call and: [(inst aux at: 6) == true]]].
			hasNR ifTrue: [
				| sig |
				sig := self coldBlockSignature: b.
				sig notNil ifTrue: [
					| canon |
					canon := seen at: sig ifAbsent: [nil].
					canon isNil
						ifTrue: [seen at: sig put: b]
						ifFalse: [remap at: b put: canon]]]]].
	remap isEmpty ifTrue: [^self].
	changed := false.
	fn blocks do: [:b |
		(remap includesKey: b) ifFalse: [
			| term |
			term := b terminator.
			term notNil ifTrue: [
				term op == #br ifTrue: [
					| r |
					r := remap at: term aux ifAbsent: [nil].
					r notNil ifTrue: [term aux: r. changed := true]].
				term op == #cbr ifTrue: [
					| r1 r2 |
					r1 := remap at: (term aux at: 1) ifAbsent: [nil].
					r2 := remap at: (term aux at: 2) ifAbsent: [nil].
					r1 notNil ifTrue: [term aux at: 1 put: r1. changed := true].
					r2 notNil ifTrue: [term aux at: 2 put: r2. changed := true]].
				term op == #switch ifTrue: [
					| cases defR |
					cases := term aux at: 1.
					cases do: [:pair |
						| r |
						r := remap at: pair value ifAbsent: [nil].
						r notNil ifTrue: [pair value: r. changed := true]].
					defR := remap at: (term aux at: 2) ifAbsent: [nil].
					defR notNil ifTrue: [term aux at: 2 put: defR. changed := true]]]]].
	fn jumpTables do: [:jt |
		1 to: jt targetBlocks size do: [:i |
			| r |
			r := remap at: (jt targetBlocks at: i) ifAbsent: [nil].
			r notNil ifTrue: [jt targetBlocks at: i put: r. changed := true]]].
	changed ifTrue: [
		fn rebuildCFGEdges.
		self removeUnreachableBlocks: fn]
!
tailDuplicateComputedGoto: fn
	"Tail-duplicate tiny no-phi #computedGoto dispatch blocks into hot unconditional #br predecessors to eliminate extra branches and improve indirect-branch prediction."
	| dispBlocks minCount changed count |
	fn hasComputedGoto ifFalse: [^false].
	dispBlocks := IdentitySet new.
	fn blocks do: [:t |
		| term |
		term := t terminator.
		(t phis isEmpty and: [t predecessors size >= 2 and: [
			term notNil and: [term op == #computedGoto and: [
				t instructions size <= 10 and: [
					t instructions allSatisfy: [:ci |
						(#(#call #callIndirect #allocaAddr #store #atomicLoad #atomicStore #atomicXchg #memBarrier #memcpy #memsetZero #fillWords) includes: ci op) not]]]]]]) ifTrue: [
			dispBlocks add: t]].
	dispBlocks isEmpty ifTrue: [^false].
	minCount := module profileData notNil ifTrue: [module profileData hotThreshold] ifFalse: [1].
	changed := false.
	count := 0.
	fn blocks do: [:b |
		| term |
		term := b terminator.
		(count < 64 and: [term notNil and: [term op == #br and: [
			| t |
			t := term aux.
			t ~~ b and: [(dispBlocks includes: t) and: [
				b instructions size >= 2 and: [
					b isCold not and: [(b execCount ifNil: [minCount]) >= minCount]]]]]]]) ifTrue: [
			| t valMap |
			t := term aux.
			b instructions removeLast.
			valMap := IdentityDictionary new.
			t instructions do: [:ci |
				| newOps ninst |
				newOps := ci operands collect: [:o |
					| r |
					r := o resolve.
					valMap at: r ifAbsent: [r]].
				ninst := fn newInst: ci op type: ci type operands: newOps asArray aux: ci aux.
				b addInst: ninst.
				valMap at: ci put: ninst].
			changed := true.
			count := count + 1]].
	changed ifTrue: [
		fn rebuildCFGEdges.
		self removeUnreachableBlocks: fn].
	^changed
!
promoteScalarAllocas: fn
	"Promote non-escaping scalar allocas (<= 8 bytes, accessed solely via offset-0 #load/#store of a single scalar type and optional full-size #memsetZero) into SSA values/phis using dominance frontiers."
	| promotable scalarTypes defBlocks jtTargets df phiMap curVal defaultVals stack entry |
	fn allocas isEmpty ifTrue: [^self].
	promotable := IdentitySet new.
	scalarTypes := IdentityDictionary new.
	defBlocks := IdentityDictionary new.
	fn allocas do: [:al |
		al byteSize <= 8 ifTrue: [
			promotable add: al.
			defBlocks at: al put: IdentitySet new]].
	promotable isEmpty ifTrue: [^self].
	"Check every use of every #allocaAddr across the function."
	fn blocks do: [:b |
		b phis do: [:phi |
			phi operands do: [:o |
				| r |
				r := o resolve.
				(r notNil and: [r op == #allocaAddr]) ifTrue: [
					promotable remove: r aux ifAbsent: []]]].
		b instructions do: [:inst |
			inst replacement isNil ifTrue: [
				| op off |
				op := inst op.
				off := inst aux isInteger ifTrue: [inst aux] ifFalse: [0].
				1 to: inst operands size do: [:i |
					| r |
					r := (inst operands at: i) resolve.
					(r notNil and: [r op == #allocaAddr and: [promotable includes: r aux]]) ifTrue: [
						| al |
						al := r aux.
						(i = 1 and: [op == #memsetZero and: [off = al byteSize]])
							ifTrue: [(defBlocks at: al) add: b]
							ifFalse: [
								(i = 1 and: [off = 0 and: [op == #load or: [op == #store]]])
									ifTrue: [
										| t prevT |
										t := op == #load ifTrue: [inst type] ifFalse: [(inst operands at: 2) resolve type].
										((t == #void or: [t == #v128 or: [(LTCType byteSize: t) > al byteSize]]) or: [
											prevT := scalarTypes at: al ifAbsent: [nil].
											prevT notNil and: [prevT ~~ t]])
											ifTrue: [promotable remove: al ifAbsent: []]
											ifFalse: [
												scalarTypes at: al put: t.
												op == #store ifTrue: [(defBlocks at: al) add: b]]]
									ifFalse: [promotable remove: al ifAbsent: []]]]]]]].
	"Drop allocas that were never accessed by any load or store."
	promotable copy do: [:al |
		(scalarTypes includesKey: al) ifFalse: [promotable remove: al]].
	promotable isEmpty ifTrue: [^self].
	"Compute dominators and dominance frontiers."
	self computeDominators: fn.
	jtTargets := IdentitySet new.
	fn jumpTables do: [:jt | jt targetBlocks do: [:tb | jtTargets add: tb]].
	df := IdentityDictionary new: fn blocks size * 2.
	fn blocks do: [:b |
		b predecessors size >= 2 ifTrue: [
			b predecessors do: [:p |
				| runner |
				runner := p.
				[runner notNil and: [runner ~~ b idom]] whileTrue: [
					(df at: runner ifAbsentPut: [IdentitySet new]) add: b.
					runner := runner idom == runner ifTrue: [nil] ifFalse: [runner idom]]]]].
	"Insert minimal phis for each promotable alloca; skip any alloca needing a phi at an indirect/switch target."
	phiMap := IdentityDictionary new.
	promotable copy do: [:al |
		| t defs phiBlocks work inWork safe |
		t := scalarTypes at: al.
		defs := defBlocks at: al.
		phiBlocks := IdentitySet new.
		work := OrderedCollection withAll: defs.
		inWork := IdentitySet withAll: defs.
		safe := true.
		[work isEmpty or: [safe not]] whileFalse: [
			| b |
			b := work removeLast.
			(df at: b ifAbsent: [#()]) do: [:y |
				(safe and: [(phiBlocks includes: y) not]) ifTrue: [
					((jtTargets includes: y) or: [
						y predecessors anySatisfy: [:p |
							p terminator notNil and: [p terminator op == #switch or: [p terminator op == #computedGoto]]]])
						ifTrue: [safe := false]
						ifFalse: [
							phiBlocks add: y.
							(inWork includes: y) ifFalse: [
								inWork add: y.
								work add: y]]]]].
		safe
			ifTrue: [
				| bPhis |
				bPhis := IdentityDictionary new.
				phiBlocks do: [:y |
					| phi |
					phi := fn newInst: #phi type: t operands: (Array new: y predecessors size) aux: y predecessors asArray.
					y addPhi: phi.
					bPhis at: y put: phi].
				phiMap at: al put: bPhis]
			ifFalse: [promotable remove: al]].
	promotable isEmpty ifTrue: [^self].
	"Rename loads, stores, and phi operands via iterative dominator-tree DFS."
	curVal := IdentityDictionary new.
	promotable do: [:al | curVal at: al put: OrderedCollection new].
	defaultVals := IdentityDictionary new.
	entry := fn entryBlock.
	stack := OrderedCollection new.
	stack add: {entry. nil}.
	[stack isEmpty] whileFalse: [
		| frame b pushed |
		frame := stack last.
		b := frame at: 1.
		pushed := frame at: 2.
		pushed isNil
			ifTrue: [
				pushed := OrderedCollection new.
				frame at: 2 put: pushed.
				promotable do: [:al |
					((phiMap at: al) at: b ifAbsent: [nil]) ifNotNil: [:phi |
						(curVal at: al) add: phi.
						pushed add: al]].
				b instructions do: [:inst |
					inst replacement isNil ifTrue: [
						| op |
						op := inst op.
						(op == #load or: [op == #store or: [op == #memsetZero]]) ifTrue: [
							| base |
							base := inst operands first resolve.
							(base op == #allocaAddr and: [promotable includes: base aux]) ifTrue: [
								| al |
								al := base aux.
								op == #load
									ifTrue: [
										| st val |
										st := curVal at: al.
										val := st isEmpty
											ifTrue: [
												defaultVals at: al ifAbsentPut: [
													| t dv |
													t := scalarTypes at: al.
													dv := (LTCType isFloat: t)
														ifTrue: [fn newInst: #constFloat type: t operands: #() aux: 0.0]
														ifFalse: [fn newInst: #constInt type: t operands: #() aux: 0].
													dv block: entry.
													dv]]
											ifFalse: [st last].
										inst replaceWith: val]
									ifFalse: [
										| val |
										val := op == #memsetZero
											ifTrue: [
												defaultVals at: al ifAbsentPut: [
													| t dv |
													t := scalarTypes at: al.
													dv := (LTCType isFloat: t)
														ifTrue: [fn newInst: #constFloat type: t operands: #() aux: 0.0]
														ifFalse: [fn newInst: #constInt type: t operands: #() aux: 0].
													dv block: entry.
													dv]]
											ifFalse: [(inst operands at: 2) resolve].
										(curVal at: al) add: val.
										pushed add: al.
										inst op: #copy; operands: {val}; aux: nil; replaceWith: val]]]]].
				b successors do: [:succ |
					promotable do: [:al |
						((phiMap at: al) at: succ ifAbsent: [nil]) ifNotNil: [:phi |
							| st val |
							st := curVal at: al.
							val := st isEmpty
								ifTrue: [
									defaultVals at: al ifAbsentPut: [
										| t dv |
										t := scalarTypes at: al.
										dv := (LTCType isFloat: t)
											ifTrue: [fn newInst: #constFloat type: t operands: #() aux: 0.0]
											ifFalse: [fn newInst: #constInt type: t operands: #() aux: 0].
										dv block: entry.
										dv]]
								ifFalse: [st last].
							1 to: phi aux size do: [:k |
								(phi aux at: k) == b ifTrue: [phi operands at: k put: val]]]]].
				b domChildren do: [:child |
					stack add: {child. nil}]]
			ifFalse: [
				pushed do: [:al | (curVal at: al) removeLast].
				stack removeLast]].
	defaultVals valuesDo: [:dv | entry instructions addFirst: dv].
	promotable do: [:al | fn allocas remove: al ifAbsent: []].
	self resolveAllOperands: fn
!
inlineCall: callInst atIndex: callIdx inBlock: callBlock of: caller callee: callee
	| contBlock tailInsts allocaMap blockMap valMap retVals retBlocks siteCnt calleeEntryCnt |
	contBlock := caller newBlock: 'inl_cont'.
	contBlock isCold: callBlock isCold.
	contBlock execCount: callBlock execCount.
	siteCnt := callBlock execCount.
	calleeEntryCnt := (callee entryBlock execCount ifNil: [0]) max: 1.
	"Move instructions after callIdx into contBlock."
	tailInsts := OrderedCollection new.
	callIdx + 1 to: callBlock instructions size do: [:i |
		| ti |
		ti := callBlock instructions at: i.
		ti block: contBlock.
		tailInsts add: ti].
	callBlock instructions: (callBlock instructions copyFrom: 1 to: callIdx - 1).
	contBlock instructions: tailInsts.
	"Update any phis in old successors of callBlock to reference contBlock instead of callBlock."
	contBlock terminatorTargets do: [:succ |
		succ phis do: [:phi |
			1 to: phi aux size do: [:pi |
				(phi aux at: pi) == callBlock ifTrue: [phi aux at: pi put: contBlock]]]].
	"Clone callee allocas into caller."
	allocaMap := IdentityDictionary new.
	callee allocas do: [:al |
		allocaMap at: al put: (caller newAlloca: 'inl_' , al name size: al byteSize alignment: al alignment)].
	"Clone callee blocks."
	blockMap := IdentityDictionary new.
	callee blocks do: [:cb |
		| nb |
		nb := caller newBlock: 'inl_' , cb name.
		nb isCold: (callBlock isCold or: [cb isCold]).
		(siteCnt notNil and: [cb execCount notNil]) ifTrue: [
			nb execCount: (siteCnt * cb execCount // calleeEntryCnt)].
		blockMap at: cb put: nb].
	"Map callee params to call operands."
	valMap := IdentityDictionary new.
	callee params doWithIndex: [:p :i |
		valMap at: p put: (callInst operands at: i) resolve].
	"First pass: create cloned phis and instructions."
	retVals := OrderedCollection new.
	retBlocks := OrderedCollection new.
	callee blocks do: [:cb |
		| nb |
		nb := blockMap at: cb.
		cb phis do: [:phi |
			| nphi |
			nphi := caller newInst: #phi type: phi type operands: (Array new: phi operands size) aux: (Array new: phi aux size).
			nb addPhi: nphi.
			valMap at: phi put: nphi].
		cb instructions do: [:ci |
			ci op == #param
				ifFalse: [
					ci op == #ret
						ifTrue: [
							ci operands notEmpty ifTrue: [
								retVals add: ci operands first.
								retBlocks add: nb].
							nb addInst: (caller newInst: #br type: #void operands: #() aux: contBlock)]
						ifFalse: [
							| newAux ninst |
							newAux := self cloneAux: ci aux op: ci op allocaMap: allocaMap blockMap: blockMap.
							ninst := caller newInst: ci op type: ci type operands: (Array new: ci operands size) aux: newAux.
							nb addInst: ninst.
							valMap at: ci put: ninst]]]].
	"Second pass: fill in mapped operands and phi predecessor blocks."
	callee blocks do: [:cb |
		cb phis do: [:phi |
			| nphi |
			nphi := valMap at: phi.
			1 to: phi operands size do: [:i |
				nphi operands at: i put: (valMap at: (phi operands at: i) resolve ifAbsent: [(phi operands at: i) resolve])].
			1 to: phi aux size do: [:i |
				nphi aux at: i put: (blockMap at: (phi aux at: i))]].
		cb instructions do: [:ci |
			(ci op ~~ #param and: [ci op ~~ #ret]) ifTrue: [
				| ninst |
				ninst := valMap at: ci.
				1 to: ci operands size do: [:i |
					| orig |
					orig := (ci operands at: i) resolve.
					ninst operands at: i put: (valMap at: orig ifAbsent: [orig])]]]].
	"Branch callBlock to cloned callee entry."
	callBlock addInst: (caller newInst: #br type: #void operands: #() aux: (blockMap at: callee entryBlock)).
	"Resolve return value of callInst."
	callInst type ~~ #void ifTrue: [
		retVals size = 1
			ifTrue: [
				| rv |
				rv := valMap at: retVals first resolve ifAbsent: [retVals first resolve].
				callInst replaceWith: rv]
			ifFalse: [
				retVals size > 1 ifTrue: [
					| mappedVals rphi |
					mappedVals := retVals collect: [:rv | valMap at: rv resolve ifAbsent: [rv resolve]].
					rphi := caller newInst: #phi type: callInst type operands: mappedVals asArray aux: retBlocks asArray.
					contBlock addPhi: rphi.
					callInst replaceWith: rphi]]]
!
cloneAux: aux op: op allocaMap: allocaMap blockMap: blockMap
	op == #allocaAddr ifTrue: [^allocaMap at: aux].
	op == #br ifTrue: [^blockMap at: aux].
	op == #cbr ifTrue: [^{blockMap at: (aux at: 1). blockMap at: (aux at: 2). aux at: 3}].
	op == #switch ifTrue: [
		| newCases |
		newCases := (aux at: 1) collect: [:assoc | assoc key -> (blockMap at: assoc value)].
		^{newCases. blockMap at: (aux at: 2)}].
	^aux
! !

!LTCOptimizer methodsFor: 'cfg cleanup'!
resolveAllOperands: fn
	fn blocks do: [:b |
		b phis do: [:p | p resolveOperands].
		b instructions do: [:inst | inst resolveOperands]]
!
removeUnreachableBlocks: fn
	| visited stack order |
	fn blocks isEmpty ifTrue: [^self].
	fn rebuildCFGEdges.
	visited := IdentitySet new.
	stack := OrderedCollection with: fn entryBlock.
	visited add: fn entryBlock.
	[stack isEmpty] whileFalse: [
		| b |
		b := stack removeLast.
		b successors do: [:s |
			(visited includes: s) ifFalse: [
				visited add: s.
				stack add: s]]].
	visited size < fn blocks size ifTrue: [
		order := fn blocks select: [:b | visited includes: b].
		fn blocks: order.
		fn rebuildCFGEdges].
	"Always prune dead predecessor entries from phis (a folded branch can drop an edge without making any block unreachable)."
	fn blocks do: [:b |
		self pruneDeadPhiInputs: b liveBlocks: visited]
!
pruneDeadPhiInputs: block liveBlocks: liveSet
	| newPhis |
	block phis isEmpty ifTrue: [^self].
	newPhis := OrderedCollection new.
	block phis do: [:phi |
		| keptVals keptBlks |
		keptVals := OrderedCollection new.
		keptBlks := OrderedCollection new.
		1 to: phi aux size do: [:i |
			| pred |
			pred := phi aux at: i.
			((liveSet includes: pred) and: [block predecessors identityIncludes: pred]) ifTrue: [
				keptVals add: (phi operands at: i) resolve.
				keptBlks add: pred]].
		keptVals size = 1
			ifTrue: [phi replaceWith: keptVals first]
			ifFalse: [
				keptVals size > 1 ifTrue: [
					| trivial |
					trivial := self checkTrivialPhi: phi values: keptVals.
					trivial notNil
						ifTrue: [phi replaceWith: trivial]
						ifFalse: [
							phi operands: keptVals asArray.
							phi aux: keptBlks asArray.
							newPhis add: phi]]]].
	block phis removeAll; addAll: newPhis
!
checkTrivialPhi: phi values: vals
	| same |
	same := nil.
	vals do: [:v |
		| rv |
		rv := v resolve.
		(rv == phi or: [rv == same]) ifFalse: [
			same notNil ifTrue: [^nil].
			same := rv]].
	^same
!
cleanupCFG: fn
	| changed iter |
	fn blocks isEmpty ifTrue: [^self].
	iter := 0.
	changed := true.
	[changed and: [iter < 8]] whileTrue: [
		changed := false.
		iter := iter + 1.
		self resolveAllOperands: fn.
		"1. Fold constant cbr / switch, peel zext(bool), fold xor(bool, 1), and same-target cbr."
		fn blocks do: [:b |
			| term |
			term := b terminator.
			term notNil ifTrue: [
				term op == #cbr ifTrue: [
					| cond tB fB |
					cond := term operands first resolve.
					tB := term aux at: 1.
					fB := term aux at: 2.
					(cond op == #zext and: [cond operands first resolve type == #bool]) ifTrue: [
						cond := cond operands first resolve.
						term operands at: 1 put: cond.
						changed := true].
					tB == fB
						ifTrue: [
							term op: #br; operands: #(); aux: tB.
							changed := true]
						ifFalse: [
							cond isConstantInt
								ifTrue: [
									| target |
									target := cond constantValue ~= 0 ifTrue: [tB] ifFalse: [fB].
									term op: #br; operands: #(); aux: target.
									changed := true]
								ifFalse: [
									(cond op == #xor and: [(cond operands at: 2) resolve isConstantInt and: [(cond operands at: 2) resolve constantValue = 1 and: [(cond operands at: 1) resolve type == #bool]]]) ifTrue: [
										| oldHint invHint |
										oldHint := term aux at: 3.
										invHint := oldHint == #likely ifTrue: [#unlikely] ifFalse: [oldHint == #unlikely ifTrue: [#likely] ifFalse: [oldHint]].
										term operands at: 1 put: (cond operands at: 1) resolve.
										term aux: {fB. tB. invHint}.
										changed := true]]]].
				term op == #switch ifTrue: [
					| val |
					val := term operands first resolve.
					val isConstantInt ifTrue: [
						| v target |
						v := val constantValue.
						target := term aux at: 2.
						(term aux at: 1) do: [:assoc |
							assoc key = v ifTrue: [target := assoc value]].
						term op: #br; operands: #(); aux: target.
						changed := true]]]].
		"2. Remove unreachable blocks and simplify trivial phis."
		self removeUnreachableBlocks: fn.
		"3. Jump-thread cbr(phi) blocks where predecessor supplies a constant (folds short-circuit && / ||)."
		changed := (self threadBooleanPhis: fn) or: [changed].
		"4. Bypass empty unconditional-br trampoline blocks."
		changed := (self bypassEmptyBlocks: fn) or: [changed].
		"5. Merge linear blocks A -> B where A has sole succ B and B has sole pred A (and B is not entry, and no jumpTable points to B)."
		changed := (self mergeLinearBlocks: fn) or: [changed]].
	self resolveAllOperands: fn
!
threadBooleanPhis: fn
	"Redirect constant incoming edges of a block whose sole instruction is cbr(phi) directly to tB or fB."
	| jtTargets useCounts threaded |
	fn blocks size <= 2 ifTrue: [^false].
	jtTargets := IdentitySet new.
	fn jumpTables do: [:jt | jt targetBlocks do: [:tb | jtTargets add: tb]].
	useCounts := IdentityDictionary new.
	fn blocks do: [:b |
		b phis do: [:phi |
			phi operands do: [:o |
				| r |
				r := o resolve.
				useCounts at: r put: (useCounts at: r ifAbsent: [0]) + 1]].
		b instructions do: [:inst |
			inst operands do: [:o |
				| r |
				r := o resolve.
				useCounts at: r put: (useCounts at: r ifAbsent: [0]) + 1]]].
	threaded := false.
	fn blocks do: [:m |
		(m ~~ fn entryBlock and: [(jtTargets includes: m) not and: [m phis size = 1]]) ifTrue: [
			| term |
			term := m terminator.
			(term notNil and: [term op == #cbr]) ifTrue: [
				| p cond tB fB invert ok |
				p := m phis first.
				cond := term operands first resolve.
				tB := term aux at: 1.
				fB := term aux at: 2.
				invert := false.
				ok := false.
				(m instructions size = 1 and: [cond == p and: [(useCounts at: p ifAbsent: [0]) = 1]])
					ifTrue: [ok := true]
					ifFalse: [
						(cond op == #icmp and: [cond block == m and: [(useCounts at: cond ifAbsent: [0]) = 1 and: [
							(cond operands at: 1) resolve == p and: [(useCounts at: p ifAbsent: [0]) = 1 and: [
								(cond operands at: 2) resolve isConstantInt and: [(cond operands at: 2) resolve constantValue = 0 and: [
									cond aux == #ne or: [cond aux == #eq]]]]]]]]) ifTrue: [
							(m instructions allSatisfy: [:mi |
								mi == term or: [mi == cond or: [mi isConstantInt and: [(useCounts at: mi ifAbsent: [0]) <= 1]]]]) ifTrue: [
								invert := cond aux == #eq.
								ok := true]]].
				(ok and: [tB ~~ m and: [fB ~~ m]]) ifTrue: [
					1 to: p aux size do: [:pi |
						| pred val |
						pred := p aux at: pi.
						val := (p operands at: pi) resolve.
						val isConstantInt ifTrue: [
							| isTrue target predTerm canThread |
							isTrue := val constantValue ~= 0.
							invert ifTrue: [isTrue := isTrue not].
							target := isTrue ifTrue: [tB] ifFalse: [fB].
							predTerm := pred terminator.
							canThread := pred ~~ m and: [predTerm notNil and: [(predTerm op == #br or: [predTerm op == #cbr]) and: [
								target phis isEmpty or: [
									(target predecessors identityIncludes: pred) not and: [
										target phis allSatisfy: [:tp | tp aux identityIncludes: m]]]]]].
							canThread ifTrue: [
								| redirected |
								redirected := false.
								predTerm op == #br ifTrue: [
									predTerm aux == m ifTrue: [
										predTerm aux: target.
										redirected := true]].
								predTerm op == #cbr ifTrue: [
									(predTerm aux at: 1) == m ifTrue: [
										predTerm aux at: 1 put: target.
										redirected := true].
									(predTerm aux at: 2) == m ifTrue: [
										predTerm aux at: 2 put: target.
										redirected := true]].
								redirected ifTrue: [
									target phis notEmpty ifTrue: [
										target phis do: [:tp |
											| mVal newOps newAux |
											mVal := nil.
											1 to: tp aux size do: [:ki |
												(tp aux at: ki) == m ifTrue: [mVal := (tp operands at: ki) resolve]].
											newOps := tp operands copyWith: mVal.
											newAux := tp aux copyWith: pred.
											tp operands: newOps.
											tp aux: newAux].
										target predecessors add: pred].
									threaded := true]]]]]]]].
	threaded ifTrue: [self removeUnreachableBlocks: fn].
	^threaded
!
bypassEmptyBlocks: fn
	"Bypass empty blocks containing only an unconditional br target."
	| jtTargets emptyMap bypassed |
	fn blocks size <= 2 ifTrue: [^false].
	jtTargets := IdentitySet new.
	fn jumpTables do: [:jt | jt targetBlocks do: [:tb | jtTargets add: tb]].
	emptyMap := IdentityDictionary new.
	fn blocks do: [:b |
		(b ~~ fn entryBlock and: [(jtTargets includes: b) not and: [
			b phis isEmpty and: [b instructions size = 1 and: [b instructions first op == #br]]]]) ifTrue: [
			| t |
			t := b instructions first aux.
			t ~~ b ifTrue: [emptyMap at: b put: t]]].
	emptyMap isEmpty ifTrue: [^false].
	bypassed := false.
	fn blocks do: [:p |
		| pTerm |
		pTerm := p terminator.
		(pTerm notNil and: [pTerm op == #br or: [pTerm op == #cbr]]) ifTrue: [
			pTerm op == #br
				ifTrue: [
					| e target |
					e := pTerm aux.
					target := emptyMap at: e ifAbsent: [nil].
					(target notNil and: [target ~~ p and: [
						target phis isEmpty or: [
							(target predecessors identityIncludes: p) not and: [
								target phis allSatisfy: [:tp | tp aux identityIncludes: e]]]]]) ifTrue: [
						pTerm aux: target.
						target phis notEmpty ifTrue: [
							target phis do: [:tp |
								| eVal |
								eVal := nil.
								1 to: tp aux size do: [:ki |
									(tp aux at: ki) == e ifTrue: [eVal := (tp operands at: ki) resolve]].
								tp operands: (tp operands copyWith: eVal).
								tp aux: (tp aux copyWith: p)].
							target predecessors add: p].
						bypassed := true]]
				ifFalse: [
					1 to: 2 do: [:slot |
						| e target |
						e := pTerm aux at: slot.
						target := emptyMap at: e ifAbsent: [nil].
						(target notNil and: [target ~~ p and: [
							target phis isEmpty or: [
								(target predecessors identityIncludes: p) not and: [
									target phis allSatisfy: [:tp | tp aux identityIncludes: e]]]]]) ifTrue: [
							pTerm aux at: slot put: target.
							target phis notEmpty ifTrue: [
								target phis do: [:tp |
									| eVal |
									eVal := nil.
									1 to: tp aux size do: [:ki |
										(tp aux at: ki) == e ifTrue: [eVal := (tp operands at: ki) resolve]].
									tp operands: (tp operands copyWith: eVal).
									tp aux: (tp aux copyWith: p)].
								target predecessors add: p].
							bypassed := true]]]]].
	bypassed ifTrue: [self removeUnreachableBlocks: fn].
	^bypassed
!
mergeLinearBlocks: fn
	| jtTargets merged |
	jtTargets := IdentitySet new.
	fn jumpTables do: [:jt | jt targetBlocks do: [:tb | jtTargets add: tb]].
	merged := false.
	fn blocks do: [:a |
		| term |
		term := a terminator.
		(term notNil and: [term op == #br]) ifTrue: [
			| b |
			b := term aux.
			(b ~~ a and: [b ~~ fn entryBlock and: [(jtTargets includes: b) not and: [
				b predecessors size = 1 and: [b predecessors first == a and: [a successors size = 1]]]]]) ifTrue: [
				"Replace any phis in b (all have 1 pred = a)."
				b phis do: [:phi |
					| val |
					val := nil.
					1 to: phi aux size do: [:i |
						(phi aux at: i) == a ifTrue: [val := (phi operands at: i) resolve]].
					val isNil ifTrue: [phi operands notEmpty ifTrue: [val := phi operands first resolve]].
					val notNil ifTrue: [phi replaceWith: val]].
				b phis removeAll.
				"Remove A's br terminator and append B's instructions."
				a instructions removeLast.
				b instructions do: [:inst |
					inst block: a.
					a instructions add: inst].
				b instructions removeAll.
				"Preserve PGO execution count when merging b into a."
				b execCount notNil ifTrue: [
					a execCount isNil
						ifTrue: [a execCount: b execCount]
						ifFalse: [a execCount: (a execCount max: b execCount)]].
				"Update phis in B's successors to reference A instead of B."
				a terminatorTargets do: [:succ |
					succ phis do: [:phi |
						1 to: phi aux size do: [:i |
							(phi aux at: i) == b ifTrue: [phi aux at: i put: a]]]].
				merged := true]]].
	merged ifTrue: [self removeUnreachableBlocks: fn].
	^merged
! !

!LTCOptimizer methodsFor: 'dominators and loops'!
computeDominators: fn
	"Cooper-Harvey-Kennedy iterative dominator algorithm in O(B) using RPO-indexed arrays."
	| rpo n idoms changed entry |
	fn blocks isEmpty ifTrue: [^self].
	fn rebuildCFGEdges.
	fn blocks do: [:b | b clearDominators].
	rpo := self computeRPO: fn.
	n := rpo size.
	1 to: n do: [:i | (rpo at: i) rpoIndex: i].
	idoms := Array new: n.
	idoms at: 1 put: 1.
	changed := true.
	[changed] whileTrue: [
		changed := false.
		2 to: n do: [:i |
			| b newIdom |
			b := rpo at: i.
			newIdom := nil.
			b predecessors do: [:p |
				| pi |
				pi := p rpoIndex.
				(pi > 0 and: [(idoms at: pi) notNil]) ifTrue: [
					newIdom isNil
						ifTrue: [newIdom := pi]
						ifFalse: [newIdom := self intersect: pi and: newIdom idoms: idoms]]].
			(newIdom notNil and: [(idoms at: i) ~= newIdom]) ifTrue: [
				idoms at: i put: newIdom.
				changed := true]]].
	entry := rpo at: 1.
	entry idom: entry.
	2 to: n do: [:i |
		| b idIdx idB |
		b := rpo at: i.
		idIdx := idoms at: i.
		idIdx notNil ifTrue: [
			idB := rpo at: idIdx.
			b idom: idB.
			idB domChildren add: b]].
	fn blocks: rpo
!
intersect: b1 and: b2 idoms: idoms
	| f1 f2 |
	f1 := b1.
	f2 := b2.
	[f1 ~= f2] whileTrue: [
		[f1 > f2] whileTrue: [f1 := idoms at: f1].
		[f2 > f1] whileTrue: [f2 := idoms at: f2]].
	^f1
!
computeRPO: fn
	"Iterative DFS post-order reversed -> RPO (no recursion limit issues on 23k-block functions)."
	| visited stack idxStack postOrder n rpo |
	n := fn blocks size.
	visited := IdentitySet new: n * 2.
	postOrder := OrderedCollection new: n.
	stack := OrderedCollection new.
	idxStack := OrderedCollection new.
	visited add: fn entryBlock.
	stack add: fn entryBlock.
	idxStack add: 1.
	[stack isEmpty] whileFalse: [
		| b idx succs |
		b := stack last.
		idx := idxStack last.
		succs := b successors.
		idx <= succs size
			ifTrue: [
				| s |
				idxStack at: idxStack size put: idx + 1.
				s := succs at: idx.
				(visited includes: s) ifFalse: [
					visited add: s.
					stack add: s.
					idxStack add: 1]]
			ifFalse: [
				stack removeLast.
				idxStack removeLast.
				postOrder add: b]].
	rpo := OrderedCollection new: postOrder size.
	postOrder size to: 1 by: -1 do: [:i | rpo add: (postOrder at: i)].
	^rpo
!
computeLoopDepths: fn
	"Detect natural loops from backedges (tail -> header where header dominates tail) and increment loopDepth."
	| loopBodies |
	fn blocks do: [:b | b loopDepth: 0].
	"Backedge check is O(E)."
	loopBodies := IdentityDictionary new.
	fn blocks do: [:tail |
		tail successors do: [:hdr |
			(hdr rpoIndex <= tail rpoIndex and: [hdr dominates: tail]) ifTrue: [
				| body work |
				body := loopBodies at: hdr ifAbsentPut: [IdentitySet with: hdr].
				(body includes: tail) ifFalse: [
					body add: tail.
					work := OrderedCollection with: tail.
					[work isEmpty] whileFalse: [
						| cur |
						cur := work removeLast.
						cur predecessors do: [:p |
							(body includes: p) ifFalse: [
								body add: p.
								work add: p]]]]]]].
	loopBodies valuesDo: [:body |
		body do: [:b | b loopDepth: b loopDepth + 1]]
! !

!LTCOptimizer methodsFor: 'instruction simplification'!
simplifyInstructions: fn
	fn blocks do: [:b |
		b phis do: [:phi |
			| trivial |
			phi resolveOperands.
			trivial := self checkTrivialPhi: phi values: phi operands.
			trivial notNil ifTrue: [phi replaceWith: trivial]].
		b instructions do: [:inst |
			inst replacement isNil ifTrue: [
				inst resolveOperands.
				self simplifyInst: inst in: b]]]
!
simplifyInst: inst in: block
	| op |
	op := inst op.
	op == #copy ifTrue: [
		inst replaceWith: inst operands first resolve.
		^self].
	"Fold constant offsets into #load and #store."
	(op == #load or: [op == #store]) ifTrue: [
		self foldAddressOffset: inst.
		^self].
	"Unary constant folding / cast simplification."
	(#(#neg #not #zext #sext #trunc #bitcast) includes: op) ifTrue: [
		self simplifyUnary: inst in: block.
		^self].
	"Integer binary simplification & constant folding."
	(#(#add #sub #mul #sdiv #udiv #srem #urem #and #or #xor #shl #lshr #ashr) includes: op) ifTrue: [
		self simplifyIntBinary: inst in: block.
		^self].
	"Integer comparison simplification & constant folding."
	op == #icmp ifTrue: [
		self simplifyICmp: inst in: block.
		^self]
!
foldAddressOffset: inst
	| base curOff |
	base := inst operands first resolve.
	curOff := inst aux ifNil: [0].
	"Repeatedly peel add/sub with constant int off base address."
	[base op == #add or: [base op == #sub]] whileTrue: [
		| rhs delta newOff |
		rhs := (base operands at: 2) resolve.
		rhs isConstantInt ifFalse: [^self].
		delta := base op == #add ifTrue: [rhs constantValue] ifFalse: [rhs constantValue negated].
		newOff := curOff + delta.
		"Keep folded offset within signed 32-bit range."
		(newOff < -2147483648 or: [newOff > 2147483647]) ifTrue: [^self].
		base := (base operands at: 1) resolve.
		curOff := newOff.
		inst operands at: 1 put: base.
		inst aux: curOff]
!
simplifyUnary: inst in: block
	| op a t |
	op := inst op.
	a := inst operands first resolve.
	t := inst type.
	(op == #zext or: [op == #sext or: [op == #trunc or: [op == #bitcast]]]) ifTrue: [
		a type == t ifTrue: [
			inst replaceWith: a.
			^self]].
	"trunc(zext(x)) or trunc(sext(x)) back to original width"
	(op == #trunc and: [(a op == #zext or: [a op == #sext]) and: [
		(LTCType byteSize: a operands first resolve type) = (LTCType byteSize: t)]]) ifTrue: [
		a operands first resolve type == t ifTrue: [
			inst replaceWith: a operands first resolve.
			^self]].
	"Constant fold integer unary ops"
	a isConstantInt ifTrue: [
		| v |
		v := a constantValue.
		op == #neg ifTrue: [
			self turnIntoConstInt: inst value: (self maskValue: v negated type: t).
			^self].
		op == #not ifTrue: [
			self turnIntoConstInt: inst value: (self maskValue: v bitInvert type: t).
			^self].
		op == #zext ifTrue: [
			self turnIntoConstInt: inst value: (self zeroExtend: v from: a type).
			^self].
		op == #sext ifTrue: [
			self turnIntoConstInt: inst value: (self signExtend: v from: a type).
			^self].
		op == #trunc ifTrue: [
			self turnIntoConstInt: inst value: (self maskValue: v type: t).
			^self]]
!
simplifyIntBinary: inst in: block
	| op a b t |
	op := inst op.
	a := (inst operands at: 1) resolve.
	b := (inst operands at: 2) resolve.
	t := inst type.
	"Canonicalize commutative ops: constant on the right."
	((#(#add #mul #and #or #xor) includes: op) and: [a isConstantInt and: [b isConstantInt not]]) ifTrue: [
		inst operands at: 1 put: b.
		inst operands at: 2 put: a.
		a := inst operands at: 1.
		b := inst operands at: 2].
	"Both constants -> constant fold."
	(a isConstantInt and: [b isConstantInt]) ifTrue: [
		| folded |
		folded := self evalConstBinOp: op a: a constantValue b: b constantValue type: t.
		folded notNil ifTrue: [
			self turnIntoConstInt: inst value: folded.
			^self]].
	"Same operand identities."
	a == b ifTrue: [
		(op == #sub or: [op == #xor]) ifTrue: [
			self turnIntoConstInt: inst value: 0.
			^self].
		(op == #and or: [op == #or]) ifTrue: [
			inst replaceWith: a.
			^self]].
	"Right-hand constant algebraic simplifications & strength reduction."
	b isConstantInt ifTrue: [
		| c |
		c := b constantValue.
		(op == #add or: [op == #sub]) ifTrue: [
			c = 0 ifTrue: [inst replaceWith: a. ^self].
			"Reassociate add/sub(add/sub(x, c1), c2) -> add(x, combined)."
			(a op == #add or: [a op == #sub]) ifTrue: [
				| ar |
				ar := (a operands at: 2) resolve.
				ar isConstantInt ifTrue: [
					| c1 c2 combined cInst |
					c1 := a op == #add ifTrue: [ar constantValue] ifFalse: [ar constantValue negated].
					c2 := op == #add ifTrue: [c] ifFalse: [c negated].
					combined := self maskValue: c1 + c2 type: t.
					combined = 0 ifTrue: [inst replaceWith: (a operands at: 1) resolve. ^self].
					cInst := block function newInst: #constInt type: (t == #ptr ifTrue: [#i64] ifFalse: [t]) operands: #() aux: combined.
					"Note: emit cInst into entry or reuse b's const if safe - we mutate inst to add(a.op1, cInst)."
					"To stay strictly valid in-place without mutating block's list during iteration, only update if combined fits in new const in entry."
					cInst block: block function entryBlock.
					block function entryBlock addInstBeforeTerminator: cInst.
					inst op: #add.
					inst operands at: 1 put: (a operands at: 1) resolve.
					inst operands at: 2 put: cInst.
					^self]]].
		op == #mul ifTrue: [
			c = 0 ifTrue: [self turnIntoConstInt: inst value: 0. ^self].
			c = 1 ifTrue: [inst replaceWith: a. ^self].
			(c > 1 and: [(c bitAnd: c - 1) = 0]) ifTrue: [
				| shift shInst |
				shift := c highBit - 1.
				shInst := block function newInst: #constInt type: t operands: #() aux: shift.
				block function entryBlock addInstBeforeTerminator: shInst.
				inst op: #shl.
				inst operands at: 2 put: shInst.
				^self]].
		op == #udiv ifTrue: [
			c = 1 ifTrue: [inst replaceWith: a. ^self].
			(c > 1 and: [(c bitAnd: c - 1) = 0]) ifTrue: [
				| shift shInst |
				shift := c highBit - 1.
				shInst := block function newInst: #constInt type: t operands: #() aux: shift.
				block function entryBlock addInstBeforeTerminator: shInst.
				inst op: #lshr.
				inst operands at: 2 put: shInst.
				^self]].
		op == #urem ifTrue: [
			c = 1 ifTrue: [self turnIntoConstInt: inst value: 0. ^self].
			(c > 1 and: [(c bitAnd: c - 1) = 0]) ifTrue: [
				| maskInst |
				maskInst := block function newInst: #constInt type: t operands: #() aux: c - 1.
				block function entryBlock addInstBeforeTerminator: maskInst.
				inst op: #and.
				inst operands at: 2 put: maskInst.
				^self]].
		op == #and ifTrue: [
			c = 0 ifTrue: [self turnIntoConstInt: inst value: 0. ^self].
			(c = -1 or: [c = ((1 bitShift: (LTCType bitWidth: t)) - 1)]) ifTrue: [inst replaceWith: a. ^self]].
		op == #or ifTrue: [
			c = 0 ifTrue: [inst replaceWith: a. ^self]].
		op == #xor ifTrue: [
			c = 0 ifTrue: [inst replaceWith: a. ^self].
			(c = 1 and: [t == #bool and: [a op == #icmp]]) ifTrue: [
				inst op: #icmp.
				inst operands: {a operands first resolve. (a operands at: 2) resolve}.
				inst aux: (self invertCond: a aux).
				^self]].
		(#(#shl #lshr #ashr) includes: op) ifTrue: [
			c = 0 ifTrue: [inst replaceWith: a. ^self]]]
!
simplifyICmp: inst in: block
	| a b cond |
	a := (inst operands at: 1) resolve.
	b := (inst operands at: 2) resolve.
	cond := inst aux.
	"Canonicalize constant to the right."
	(a isConstantInt and: [b isConstantInt not]) ifTrue: [
		inst operands at: 1 put: b.
		inst operands at: 2 put: a.
		inst aux: (self swapCond: cond).
		a := inst operands at: 1.
		b := inst operands at: 2.
		cond := inst aux].
	"Constant fold."
	(a isConstantInt and: [b isConstantInt]) ifTrue: [
		| res |
		res := self evalICmp: cond a: a constantValue b: b constantValue type: a type.
		self turnIntoConstInt: inst value: (res ifTrue: [1] ifFalse: [0]).
		^self].
	"Same operand."
	a == b ifTrue: [
		(#(#eq #sle #sge #ule #uge) includes: cond)
			ifTrue: [self turnIntoConstInt: inst value: 1]
			ifFalse: [self turnIntoConstInt: inst value: 0].
		^self].
	"Boolean condition simplification & nonzero bitwise-or folding."
	(b isConstantInt and: [b constantValue = 0]) ifTrue: [
		"or(x, nonzeroConst) is provably nonzero."
		((cond == #eq or: [cond == #ne]) and: [a op == #or]) ifTrue: [
			| orRhs |
			orRhs := (a operands at: 2) resolve.
			(orRhs isConstantInt and: [(self zeroExtend: orRhs constantValue from: a type) ~= 0]) ifTrue: [
				self turnIntoConstInt: inst value: (cond == #ne ifTrue: [1] ifFalse: [0]).
				^self]].
		"Peel zext of bool"
		(a op == #zext and: [a operands first resolve type == #bool]) ifTrue: [
			a := a operands first resolve.
			inst operands at: 1 put: a].
		a type == #bool ifTrue: [
			cond == #ne ifTrue: [inst replaceWith: a. ^self].
			(cond == #eq and: [a op == #icmp]) ifTrue: [
				inst operands: {a operands first resolve. (a operands at: 2) resolve}.
				inst aux: (self invertCond: a aux).
				^self]]]
!
turnIntoConstInt: inst value: anInteger
	inst op: #constInt; operands: #(); aux: anInteger
!
maskValue: val type: t
	| bits mask |
	bits := LTCType bitWidth: t.
	bits = 0 ifTrue: [^val].
	mask := (1 bitShift: bits) - 1.
	(LTCType isSigned: t) ifTrue: [
		| u signBit |
		u := val bitAnd: mask.
		signBit := 1 bitShift: bits - 1.
		^u >= signBit ifTrue: [u - (1 bitShift: bits)] ifFalse: [u]].
	^val bitAnd: mask
!
zeroExtend: val from: t
	| bits |
	bits := LTCType bitWidth: t.
	bits = 0 ifTrue: [^val].
	^val bitAnd: ((1 bitShift: bits) - 1)
!
signExtend: val from: t
	| bits u signBit |
	bits := LTCType bitWidth: t.
	bits = 0 ifTrue: [^val].
	u := val bitAnd: ((1 bitShift: bits) - 1).
	signBit := 1 bitShift: bits - 1.
	^u >= signBit ifTrue: [u - (1 bitShift: bits)] ifFalse: [u]
!
evalConstBinOp: op a: va b: vb type: t
	| ua ub sa sb bits mask |
	bits := LTCType bitWidth: t.
	mask := (1 bitShift: bits) - 1.
	ua := va bitAnd: mask.
	ub := vb bitAnd: mask.
	sa := self signExtend: va from: t.
	sb := self signExtend: vb from: t.
	op == #add ifTrue: [^self maskValue: ua + ub type: t].
	op == #sub ifTrue: [^self maskValue: ua - ub type: t].
	op == #mul ifTrue: [^self maskValue: ua * ub type: t].
	op == #and ifTrue: [^self maskValue: (ua bitAnd: ub) type: t].
	op == #or ifTrue: [^self maskValue: (ua bitOr: ub) type: t].
	op == #xor ifTrue: [^self maskValue: (ua bitXor: ub) type: t].
	op == #shl ifTrue: [^self maskValue: (ua bitShift: (ub bitAnd: bits - 1)) type: t].
	op == #lshr ifTrue: [^self maskValue: (ua bitShift: (ub bitAnd: bits - 1) negated) type: t].
	op == #ashr ifTrue: [^self maskValue: (sa bitShift: (ub bitAnd: bits - 1) negated) type: t].
	op == #udiv ifTrue: [ub = 0 ifTrue: [^nil]. ^self maskValue: ua // ub type: t].
	op == #urem ifTrue: [ub = 0 ifTrue: [^nil]. ^self maskValue: ua \\ ub type: t].
	op == #sdiv ifTrue: [sb = 0 ifTrue: [^nil]. ^self maskValue: (sa quo: sb) type: t].
	op == #srem ifTrue: [sb = 0 ifTrue: [^nil]. ^self maskValue: (sa rem: sb) type: t].
	^nil
!
evalICmp: cond a: va b: vb type: t
	| ua ub sa sb |
	ua := self zeroExtend: va from: t.
	ub := self zeroExtend: vb from: t.
	sa := self signExtend: va from: t.
	sb := self signExtend: vb from: t.
	cond == #eq ifTrue: [^ua = ub].
	cond == #ne ifTrue: [^ua ~= ub].
	cond == #slt ifTrue: [^sa < sb].
	cond == #sle ifTrue: [^sa <= sb].
	cond == #sgt ifTrue: [^sa > sb].
	cond == #sge ifTrue: [^sa >= sb].
	cond == #ult ifTrue: [^ua < ub].
	cond == #ule ifTrue: [^ua <= ub].
	cond == #ugt ifTrue: [^ua > ub].
	cond == #uge ifTrue: [^ua >= ub].
	^false
!
swapCond: cond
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
invertCond: cond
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
! !

!LTCOptimizer methodsFor: 'local forwarding and GVN'!
computeNonEscapingGlobals
	"Identify defined scalar globals (<= 8 bytes) whose address never escapes (only ever used as direct base of #load/#store at offset 0)."
	| candidates |
	candidates := Set new.
	module globals do: [:g |
		g byteSize <= 8 ifTrue: [candidates add: g]].
	candidates isEmpty ifTrue: [^candidates].
	module globals do: [:g |
		g relocations do: [:rel |
			(rel at: 3) ~~ #string ifTrue: [
				candidates remove: (module globalNamed: (rel at: 2)) ifAbsent: []]]].
	module functions do: [:fn |
		fn blocks do: [:b |
			b phis do: [:phi |
				phi operands do: [:o |
					| r |
					r := o resolve.
					(r notNil and: [r op == #globalAddr]) ifTrue: [
						candidates remove: r aux ifAbsent: []]]].
			b instructions do: [:inst |
				inst replacement isNil ifTrue: [
					| op off |
					op := inst op.
					off := inst aux ifNil: [0].
					1 to: inst operands size do: [:i |
						| r |
						r := (inst operands at: i) resolve.
						(r notNil and: [r op == #globalAddr]) ifTrue: [
							(i = 1 and: [off = 0 and: [op == #load or: [op == #store]]]) ifFalse: [
								candidates remove: r aux ifAbsent: []]]]]]]].
	^candidates
!
localForwarding: fn
	"Within each basic block (and across call-free single-predecessor chains and non-loop diamond merges in RPO):
	 1) Forward writePinned(reg, v) -> readPinned(reg) and CSE readPinned(reg).
	 2) Forward store(base, off, val) -> load(base, off) and CSE load(base, off) when no aliasing store/call intervenes."
	| blockOutMem blockOutPinned blockDepth entry rpo |
	fn blocks isEmpty ifTrue: [^self].
	blockOutMem := IdentityDictionary new: fn blocks size * 2.
	blockOutPinned := IdentityDictionary new: fn blocks size * 2.
	blockDepth := IdentityDictionary new: fn blocks size * 2.
	entry := fn entryBlock.
	rpo := self computeRPO: fn.
	rpo do: [:b |
		| pinnedVals memVals lastPinnedWrite depth nPreds |
		lastPinnedWrite := Dictionary new.
		nPreds := b predecessors size.
		(b ~~ entry and: [nPreds = 1 and: [
			| p |
			p := b predecessors first.
			(blockOutMem includesKey: p) and: [(blockDepth at: p) < 20]]])
			ifTrue: [
				| p |
				p := b predecessors first.
				memVals := (blockOutMem at: p) copy.
				p successors size = 1
					ifTrue: [pinnedVals := (blockOutPinned at: p) copy]
					ifFalse: [
						pinnedVals := Dictionary new.
						(blockOutPinned at: p) keysAndValuesDo: [:pk :pv |
							pv isConstantInt ifTrue: [pinnedVals at: pk put: pv]]].
				depth := (blockDepth at: p) + 1]
			ifFalse: [
				pinnedVals := Dictionary new.
				memVals := Dictionary new.
				depth := 0.
				(b ~~ entry and: [nPreds >= 2 and: [nPreds <= 8 and: [
					b predecessors allSatisfy: [:p | (blockOutMem includesKey: p) and: [(blockDepth at: p) < 20]]]]]) ifTrue: [
					| firstMap maxD |
					firstMap := blockOutMem at: b predecessors first.
					firstMap isEmpty ifFalse: [
						firstMap keysAndValuesDo: [:k :v |
							| rv allSame |
							rv := v resolve.
							allSame := true.
							2 to: nPreds do: [:pi |
								allSame ifTrue: [
									| pv |
									pv := (blockOutMem at: (b predecessors at: pi)) at: k ifAbsent: [nil].
									(pv notNil and: [pv resolve == rv]) ifFalse: [allSame := false]]].
							allSame ifTrue: [memVals at: k put: rv]]].
					maxD := 0.
					b predecessors do: [:p | maxD := maxD max: (blockDepth at: p)].
					depth := maxD + 1]].
		b instructions do: [:inst |
			inst replacement isNil ifTrue: [
				| op |
				inst resolveOperands.
				op := inst op.
				op == #readPinned ifTrue: [
					| reg known |
					reg := inst aux.
					known := pinnedVals at: reg ifAbsent: [nil].
					(known notNil and: [known type == inst type])
						ifTrue: [inst replaceWith: known]
						ifFalse: [pinnedVals at: reg put: inst].
					lastPinnedWrite removeKey: reg ifAbsent: []].
				op == #writePinned ifTrue: [
					| reg val prevWrite |
					reg := inst aux.
					val := inst operands first resolve.
					prevWrite := lastPinnedWrite at: reg ifAbsent: [nil].
					"If writing the exact same SSA value already known in this pinned reg, eliminate redundant writePinned."
					(pinnedVals at: reg ifAbsent: [nil]) == val
						ifTrue: [inst op: #copy; operands: {val}; aux: nil; replaceWith: val]
						ifFalse: [
							"If previous writePinned to same reg had no intervening readPinned, kill the earlier dead write."
							prevWrite notNil ifTrue: [
								prevWrite op: #copy; operands: {prevWrite operands first resolve}; aux: nil; replaceWith: prevWrite operands first resolve].
							pinnedVals at: reg put: val.
							lastPinnedWrite at: reg put: inst]].
				op == #load ifTrue: [
					| base off key known |
					base := inst operands first resolve.
					off := inst aux ifNil: [0].
					key := (base op == #globalAddr and: [off = 0 and: [nonEscapingGlobals includes: base aux]])
						ifTrue: [{#nonEscGlobal. base aux. inst type}]
						ifFalse: [{base id. off. inst type}].
					known := memVals at: key ifAbsent: [nil].
					known notNil
						ifTrue: [inst replaceWith: known]
						ifFalse: [memVals at: key put: inst]].
				op == #store ifTrue: [
					| base off val key |
					base := inst operands first resolve.
					off := inst aux ifNil: [0].
					val := (inst operands at: 2) resolve.
					"Invalidate potentially aliasing cached memory entries."
					self invalidateMemVals: memVals forStoreBase: base offset: off size: (LTCType byteSize: val type).
					key := (base op == #globalAddr and: [off = 0 and: [nonEscapingGlobals includes: base aux]])
						ifTrue: [{#nonEscGlobal. base aux. val type}]
						ifFalse: [{base id. off. val type}].
					memVals at: key put: val].
				(#(#call #callIndirect #memcpy #memsetZero #fillWords #atomicLoad #atomicStore #atomicXchg #memBarrier) includes: op) ifTrue: [
					modifiedGlobalsByFunc isNil
						ifTrue: [
							memVals removeAll.
							pinnedVals removeAll.
							depth := 0]
						ifFalse: [
							op == #atomicLoad
								ifTrue: [
									inst aux == #relaxed ifFalse: [memVals removeAll]]
								ifFalse: [
									(#(#memcpy #memsetZero #fillWords) includes: op)
										ifTrue: [
											| toRemove |
											toRemove := OrderedCollection new.
											memVals keysDo: [:k | (k at: 1) == #nonEscGlobal ifFalse: [toRemove add: k]].
											toRemove do: [:k | memVals removeKey: k]]
										ifFalse: [
											op == #call
												ifTrue: [
													| target cm |
													target := inst aux at: 1.
													cm := modifiedGlobalsByFunc at: target ifAbsent: [
														(self isNonCallbackExtern: target) ifTrue: [#()] ifFalse: [#all]].
													cm == #all
														ifTrue: [memVals removeAll]
														ifFalse: [
															| toRemove |
															toRemove := OrderedCollection new.
															memVals keysDo: [:k |
																((k at: 1) == #nonEscGlobal and: [(cm includes: (k at: 2)) not]) ifFalse: [toRemove add: k]].
															toRemove do: [:k | memVals removeKey: k]].
													pinnedVals removeAll.
													lastPinnedWrite removeAll.
													depth := 0]
												ifFalse: [
													memVals removeAll.
													pinnedVals removeAll.
													lastPinnedWrite removeAll.
													depth := 0]]]]]]].
		blockOutMem at: b put: memVals.
		blockOutPinned at: b put: pinnedVals.
		blockDepth at: b put: depth]
!
invalidateMemVals: memVals forStoreBase: base offset: off size: sz
	"Keep entries provably non-aliasing (same base with non-overlapping offset range, or non-escaping scalar globals), drop everything else."
	| toRemove storeIsNonEsc storeGlobalName |
	memVals isEmpty ifTrue: [^self].
	storeIsNonEsc := base op == #globalAddr and: [off = 0 and: [nonEscapingGlobals includes: base aux]].
	storeGlobalName := storeIsNonEsc ifTrue: [base aux] ifFalse: [nil].
	toRemove := OrderedCollection new.
	memVals keysAndValuesDo: [:key :val |
		(key at: 1) == #nonEscGlobal
			ifTrue: [
				"Non-escaping scalar global can only be aliased by a store to the exact same global."
				(storeIsNonEsc and: [storeGlobalName = (key at: 2)]) ifTrue: [toRemove add: key]]
			ifFalse: [
				storeIsNonEsc ifFalse: [
					| kBaseId kOff kSz |
					kBaseId := key at: 1.
					kOff := key at: 2.
					kSz := LTCType byteSize: (key at: 3).
					(kBaseId = base id)
						ifTrue: [
							"Same base pointer: only aliases if [off, off+sz) overlaps [kOff, kOff+kSz)."
							(off + sz > kOff and: [kOff + kSz > off]) ifTrue: [toRemove add: key]]
						ifFalse: [toRemove add: key]]]].
	toRemove do: [:k | memVals removeKey: k]
!
dominatorGVN: fn
	"Iterative dominator-tree Global Value Numbering over pure instructions."
	| table stack |
	fn blocks isEmpty ifTrue: [^self].
	"Use an explicit stack of {block. addedKeysOrNil} so we never overflow call stack on deep dom trees."
	table := Dictionary new.
	stack := OrderedCollection new.
	stack add: {fn entryBlock. nil}.
	[stack isEmpty] whileFalse: [
		| frame b added |
		frame := stack last.
		b := frame at: 1.
		added := frame at: 2.
		added isNil
			ifTrue: [
				"Pre-order visit: process block b and push its domChildren."
				added := OrderedCollection new.
				frame at: 2 put: added.
				b instructions do: [:inst |
					inst replacement isNil ifTrue: [
						inst resolveOperands.
						(self isGVNCandidate: inst) ifTrue: [
							| key existing |
							key := self gvnKeyFor: inst.
							existing := table at: key ifAbsent: [nil].
							existing notNil
								ifTrue: [inst replaceWith: existing]
								ifFalse: [
									table at: key put: inst.
									added add: key]]]].
				b domChildren do: [:child |
					stack add: {child. nil}]]
			ifFalse: [
				"Post-order exit: pop scope entries."
				added do: [:k | table removeKey: k ifAbsent: []].
				stack removeLast]]
!
isGVNCandidate: inst
	| op |
	op := inst op.
	"Skip trivial constants/addresses that we prefer to keep cheap, or actually GVNing them is great except constInt which may bloat live ranges if hoisted far; still GVN globalAddr/stringAddr/allocaAddr/pure ALU."
	^#(#globalAddr #stringAddr #allocaAddr #funcAddr #jumpTableAddr
	   #add #sub #mul #and #or #xor #shl #lshr #ashr #neg #not
	   #fadd #fsub #fmul #fdiv #fneg #fabs #fsqrt #ftrunc
	   #zext #sext #trunc #bitcast #sitofp #uitofp #fptosi #fptoui #fpext #fptrunc
	   #icmp #fcmp #ctz32 #ctz64 #bswap16) includes: op
!
gvnOperandKey: operand
	| r |
	r := operand resolve.
	r isConstantInt ifTrue: [^{#const. r type. r constantValue}].
	^r id
!
gvnKeyFor: inst
	| op n |
	op := inst op.
	n := inst operands size.
	n = 0 ifTrue: [^{op. inst type. inst aux}].
	n = 1 ifTrue: [^{op. inst type. self gvnOperandKey: (inst operands at: 1). inst aux}].
	n = 2 ifTrue: [^{op. inst type. self gvnOperandKey: (inst operands at: 1). self gvnOperandKey: (inst operands at: 2). inst aux}].
	^{op. inst type. (inst operands collect: [:o | self gvnOperandKey: o]). inst aux}
!
propagateBranchConditions: fn
	"Dominator-tree branch predicate, equality-constant, and bitmask propagation."
	| knownConds knownBools knownConsts knownMasks stack |
	fn blocks size <= 1 ifTrue: [^self].
	knownConds := Dictionary new.
	knownBools := IdentityDictionary new.
	knownConsts := IdentityDictionary new.
	knownMasks := IdentityDictionary new.
	stack := OrderedCollection new.
	stack add: {fn entryBlock. nil}.
	[stack isEmpty] whileFalse: [
		| frame b undo |
		frame := stack last.
		b := frame at: 1.
		undo := frame at: 2.
		undo isNil
			ifTrue: [
				undo := self recordEdgeFactsFor: b in: fn knownConds: knownConds knownBools: knownBools knownConsts: knownConsts knownMasks: knownMasks.
				frame at: 2 put: undo.
				self applyKnownFactsIn: b knownConds: knownConds knownBools: knownBools knownConsts: knownConsts knownMasks: knownMasks.
				b domChildren do: [:child |
					stack add: {child. nil}]]
			ifFalse: [
				(undo at: 1) do: [:u |
					(u at: 2) isNil
						ifTrue: [knownConds removeKey: (u at: 1) ifAbsent: []]
						ifFalse: [knownConds at: (u at: 1) put: (u at: 2)]].
				(undo at: 2) do: [:u |
					(u at: 2) isNil
						ifTrue: [knownBools removeKey: (u at: 1) ifAbsent: []]
						ifFalse: [knownBools at: (u at: 1) put: (u at: 2)]].
				(undo at: 3) do: [:u |
					(u at: 2) isNil
						ifTrue: [knownConsts removeKey: (u at: 1) ifAbsent: []]
						ifFalse: [knownConsts at: (u at: 1) put: (u at: 2)]].
				(undo at: 4) do: [:u |
					| lst |
					lst := knownMasks at: (u at: 1) ifAbsent: [nil].
					lst notNil ifTrue: [
						lst removeLast.
						lst isEmpty ifTrue: [knownMasks removeKey: (u at: 1) ifAbsent: []]]].
				stack removeLast]]
!
recordEdgeFactsFor: b in: fn knownConds: knownConds knownBools: knownBools knownConsts: knownConsts knownMasks: knownMasks
	| condUndos boolUndos constUndos maskUndos p pTerm tB fB isTrue condVal cond |
	condUndos := OrderedCollection new.
	boolUndos := OrderedCollection new.
	constUndos := OrderedCollection new.
	maskUndos := OrderedCollection new.
	(b ~~ fn entryBlock and: [b predecessors size = 1]) ifTrue: [
		p := b predecessors first.
		pTerm := p terminator.
		(pTerm notNil and: [pTerm op == #cbr]) ifTrue: [
			tB := pTerm aux at: 1.
			fB := pTerm aux at: 2.
			tB ~~ fB ifTrue: [
				isTrue := b == tB.
				condVal := isTrue ifTrue: [1] ifFalse: [0].
				cond := pTerm operands first resolve.
				boolUndos add: {cond. knownBools at: cond ifAbsent: [nil]}.
				knownBools at: cond put: condVal.
				cond op == #icmp ifTrue: [
					| k1 k2 a rhs pred |
					k1 := self gvnKeyFor: cond.
					condUndos add: {k1. knownConds at: k1 ifAbsent: [nil]}.
					knownConds at: k1 put: condVal.
					k2 := {#icmp. cond type. self gvnOperandKey: (cond operands at: 1). self gvnOperandKey: (cond operands at: 2). self invertCond: cond aux}.
					condUndos add: {k2. knownConds at: k2 ifAbsent: [nil]}.
					knownConds at: k2 put: 1 - condVal.
					a := (cond operands at: 1) resolve.
					rhs := (cond operands at: 2) resolve.
					pred := cond aux.
					((isTrue and: [pred == #eq]) or: [isTrue not and: [pred == #ne]]) ifTrue: [
						(rhs isConstantInt and: [a isConstantInt not]) ifTrue: [
							| cv |
							cv := rhs constantValue.
							(cv >= -65536 and: [cv <= 65535]) ifTrue: [
								constUndos add: {a. knownConsts at: a ifAbsent: [nil]}.
								knownConsts at: a put: rhs].
							(a op == #and and: [a operands size = 2 and: [(a operands at: 2) resolve isConstantInt]]) ifTrue: [
								| x m k |
								x := (a operands at: 1) resolve.
								m := self zeroExtend: (a operands at: 2) resolve constantValue from: a type.
								k := self zeroExtend: cv from: a type.
								(knownMasks at: x ifAbsentPut: [OrderedCollection new]) add: {a type. m. k}.
								maskUndos add: {x}]].
						(a isConstantInt and: [rhs isConstantInt not]) ifTrue: [
							| cv |
							cv := a constantValue.
							(cv >= -65536 and: [cv <= 65535]) ifTrue: [
								constUndos add: {rhs. knownConsts at: rhs ifAbsent: [nil]}.
								knownConsts at: rhs put: a]]]]]]].
	^{condUndos. boolUndos. constUndos. maskUndos}
!
applyKnownFactsIn: b knownConds: knownConds knownBools: knownBools knownConsts: knownConsts knownMasks: knownMasks
	b instructions do: [:inst |
		inst replacement isNil ifTrue: [
			| op |
			inst resolveOperands.
			op := inst op.
			"1. Substitute dominating equality-proven small integer constants."
			knownConsts notEmpty ifTrue: [
				1 to: inst operands size do: [:oi |
					| opnd kc |
					opnd := (inst operands at: oi) resolve.
					kc := knownConsts at: opnd ifAbsent: [nil].
					(kc notNil and: [kc type == opnd type]) ifTrue: [
						inst operands at: oi put: kc]]].
			"2. Fold bitwise AND against dominating known bitmask equality."
			(op == #and and: [knownMasks notEmpty and: [inst operands size = 2 and: [(inst operands at: 2) resolve isConstantInt]]]) ifTrue: [
				| x lst m2 matched |
				x := (inst operands at: 1) resolve.
				lst := knownMasks at: x ifAbsent: [nil].
				lst notNil ifTrue: [
					m2 := self zeroExtend: (inst operands at: 2) resolve constantValue from: inst type.
					matched := nil.
					lst do: [:entry |
						(matched isNil and: [(entry at: 1) == inst type and: [((entry at: 2) bitAnd: m2) = m2]]) ifTrue: [
							matched := (entry at: 3) bitAnd: m2]].
					matched notNil ifTrue: [
						self turnIntoConstInt: inst value: (self maskValue: matched type: inst type).
						op := #constInt]]].
			"3. Fold icmp if exact predicate is already proven on dominating edge."
			op == #icmp ifTrue: [
				| known |
				known := knownConds at: (self gvnKeyFor: inst) ifAbsent: [nil].
				known notNil ifTrue: [
					self turnIntoConstInt: inst value: known.
					op := #constInt]].
			"4. Fold cbr if condition is already proven on dominating edge."
			op == #cbr ifTrue: [
				| c known |
				c := inst operands first resolve.
				known := knownBools at: c ifAbsent: [
					c op == #icmp ifTrue: [knownConds at: (self gvnKeyFor: c) ifAbsent: [nil]] ifFalse: [nil]].
				known notNil ifTrue: [
					inst op: #br; operands: #(); aux: (known = 1 ifTrue: [inst aux at: 1] ifFalse: [inst aux at: 2])]]]]
! !

!LTCOptimizer methodsFor: 'LICM'!
isNonCallbackExtern: name
	"Standard C/POSIX functions that never invoke user callbacks and therefore cannot observe or mutate non-escaping module globals."
	^#('memcpy' 'memmove' 'memset' 'memcmp' 'bzero' 'strlen' 'strcmp' 'strncmp' 'strchr' 'strrchr'
	   'malloc' 'calloc' 'realloc' 'free' 'mmap' 'munmap' 'mprotect'
	   'fprintf' 'printf' 'snprintf' 'fputs' 'fwrite' 'fflush' 'puts' 'perror'
	   'abort' 'exit' '_exit' 'clock_gettime' 'gettimeofday' 'nanosleep' 'usleep'
	   'read' 'write' 'open' 'close' 'fstat' 'stat' 'lseek'
	   'floor' 'ceil' 'round' 'trunc' 'truncf' 'sqrt' 'sin' 'cos' 'tan'
	   'asin' 'acos' 'atan' 'atan2' 'exp' 'log' 'log10' 'pow' 'fmod' 'ldexp' 'frexp') includes: name
!
computeModifiedGlobalsByFunc
	"Compute a fixed-point map from function name to either #all (may write any non-escaping global) or a Set of non-escaping global names it may directly or transitively store."
	| modMap callees defined changed |
	nonEscapingGlobals isEmpty ifTrue: [^Dictionary new].
	modMap := Dictionary new: module functions size * 2.
	callees := Dictionary new: module functions size * 2.
	defined := Set new: module functions size * 2.
	module functions do: [:fn | defined add: fn name].
	module functions do: [:fn |
		| writes calls unknown |
		writes := Set new.
		calls := Set new.
		unknown := false.
		fn blocks do: [:b |
			(b terminator notNil and: [b terminator op == #unreachable]) ifFalse: [
				b instructions do: [:inst |
					inst replacement isNil ifTrue: [
						| op |
						op := inst op.
						op == #store ifTrue: [
							| base |
							base := inst operands first resolve.
							(base op == #globalAddr and: [nonEscapingGlobals includes: base aux]) ifTrue: [
								writes add: base aux]].
						(op == #call and: [(inst aux at: 6) ~~ true]) ifTrue: [
							| target |
							target := inst aux at: 1.
							(defined includes: target)
								ifTrue: [calls add: target]
								ifFalse: [(self isNonCallbackExtern: target) ifFalse: [unknown := true]]].
						((op == #callIndirect and: [(inst aux at: 2) ~~ true]) or: [
							#(#atomicStore #atomicXchg #memBarrier) includes: op]) ifTrue: [
							unknown := true]]]]].
		modMap at: fn name put: (unknown ifTrue: [#all] ifFalse: [writes]).
		callees at: fn name put: calls].
	changed := true.
	[changed] whileTrue: [
		changed := false.
		module functions do: [:fn |
			| cur |
			cur := modMap at: fn name.
			cur ~~ #all ifTrue: [
				(callees at: fn name) do: [:calleeName |
					cur ~~ #all ifTrue: [
						| cm |
						cm := modMap at: calleeName ifAbsent: [#all].
						cm == #all
							ifTrue: [
								modMap at: fn name put: #all.
								cur := #all.
								changed := true]
							ifFalse: [
								cm do: [:g |
									(cur includes: g) ifFalse: [
										cur add: g.
										changed := true]]]]]]]].
	^modMap
!
computeDomDerefsFor: preheader
	"Return IdentityDictionary mapping base pointer IR inst -> {minOff. maxEnd} for loads/stores dominating preheader."
	| derefs cur |
	derefs := IdentityDictionary new.
	cur := preheader.
	[cur notNil] whileTrue: [
		cur instructions do: [:inst |
			inst replacement isNil ifTrue: [
				| op |
				op := inst op.
				(op == #load or: [op == #store]) ifTrue: [
					| base off sz entry |
					base := inst operands first resolve.
					off := inst aux ifNil: [0].
					off >= 0 ifTrue: [
						sz := op == #load
							ifTrue: [LTCType byteSize: inst type]
							ifFalse: [LTCType byteSize: (inst operands at: 2) resolve type].
						entry := derefs at: base ifAbsentPut: [{off. off + sz}].
						off < (entry at: 1) ifTrue: [entry at: 1 put: off].
						(off + sz) > (entry at: 2) ifTrue: [entry at: 2 put: off + sz]]]]].
		cur := cur idom == cur ifTrue: [nil] ifFalse: [cur idom]].
	^derefs
!
hoistLoopInvariants: fn
	"Hoist safe loop-invariant pure instructions out of natural loops into a single dedicated preheader."
	| loopBodies loopOrder |
	fn blocks size > 8000 ifTrue: [^self].
	loopBodies := IdentityDictionary new.
	loopOrder := OrderedCollection new.
	fn blocks do: [:tail |
		tail successors do: [:hdr |
			(hdr rpoIndex <= tail rpoIndex and: [hdr dominates: tail]) ifTrue: [
				| body work |
				body := loopBodies at: hdr ifAbsentPut: [loopOrder add: hdr. IdentitySet with: hdr].
				(body includes: tail) ifFalse: [
					body add: tail.
					work := OrderedCollection with: tail.
					[work isEmpty] whileFalse: [
						| cur |
						cur := work removeLast.
						cur predecessors do: [:p |
							(body includes: p) ifFalse: [
								body add: p.
								work add: p]]]]]]].
	loopOrder do: [:hdr |
		| body orderedBody outsidePreds preheader loopHasAnyCall loopHasUnknownCall loopHasStore hdrHasCall writtenGlobals domDerefs changed |
		body := loopBodies at: hdr.
		outsidePreds := hdr predecessors reject: [:p | body includes: p].
		(outsidePreds size = 1 and: [outsidePreds first successors size = 1]) ifTrue: [
			preheader := outsidePreds first.
			orderedBody := fn blocks select: [:b | body includes: b].
			loopHasAnyCall := false.
			loopHasUnknownCall := false.
			loopHasStore := false.
			hdrHasCall := self blockHasCall: hdr.
			writtenGlobals := Set new.
			orderedBody do: [:b |
				b instructions do: [:inst |
					inst replacement isNil ifTrue: [
						| op |
						op := inst op.
						op == #call ifTrue: [
							| target cm |
							loopHasAnyCall := true.
							loopHasStore := true.
							target := inst aux at: 1.
							cm := modifiedGlobalsByFunc notNil
								ifTrue: [
									modifiedGlobalsByFunc at: target ifAbsent: [
										(self isNonCallbackExtern: target) ifTrue: [#()] ifFalse: [#all]]]
								ifFalse: [#all].
							cm == #all
								ifTrue: [loopHasUnknownCall := true]
								ifFalse: [writtenGlobals addAll: cm]].
						(#(#callIndirect #atomicStore #atomicXchg #memBarrier) includes: op) ifTrue: [
							loopHasAnyCall := true.
							loopHasUnknownCall := true.
							loopHasStore := true].
						(#(#memcpy #memsetZero #fillWords) includes: op) ifTrue: [
							loopHasStore := true].
						op == #store ifTrue: [
							| base |
							loopHasStore := true.
							base := inst operands first resolve.
							(base op == #globalAddr and: [nonEscapingGlobals includes: base aux]) ifTrue: [
								writtenGlobals add: base aux]]]]].
			domDerefs := (loopHasStore not and: [loopHasAnyCall not and: [body size <= 24]])
				ifTrue: [self computeDomDerefsFor: preheader]
				ifFalse: [nil].
			changed := true.
			[changed] whileTrue: [
				changed := false.
				orderedBody do: [:b |
					| kept |
					kept := OrderedCollection new: b instructions size.
					b instructions do: [:inst |
						(inst replacement isNil and: [(self isLICMSafe: inst loopSize: body size hasAnyCall: loopHasAnyCall hasUnknownCall: loopHasUnknownCall hasStore: loopHasStore hdrHasCall: hdrHasCall writtenGlobals: writtenGlobals domDerefs: domDerefs) and: [
							inst operands allSatisfy: [:o |
								| r ob |
								r := o resolve.
								r isConstantInt or: [
									ob := r block.
									ob isNil or: [(body includes: ob) not]]]]])
							ifTrue: [
								preheader addInstBeforeTerminator: inst.
								changed := true]
							ifFalse: [kept add: inst]].
					b instructions: kept]]]]
!
isLICMSafe: inst loopSize: bodySize hasAnyCall: loopHasAnyCall hasUnknownCall: loopHasUnknownCall hasStore: loopHasStore hdrHasCall: hdrHasCall writtenGlobals: writtenGlobals domDerefs: domDerefs
	"Hoist non-trapping pure instructions, unmodified non-escaping global loads (even across non-modifying conditional calls), and trap-safe invariant loads in store-free call-free loops."
	| op |
	op := inst op.
	op == #load ifTrue: [
		| base off |
		off := inst aux ifNil: [0].
		base := inst operands first resolve.
		(off = 0 and: [base op == #globalAddr and: [(nonEscapingGlobals includes: base aux) and: [(writtenGlobals includes: base aux) not]]]) ifTrue: [
			^loopHasUnknownCall not and: [bodySize <= 96 and: [loopHasAnyCall not or: [hdrHasCall not]]]].
		(loopHasStore not and: [loopHasAnyCall not and: [bodySize <= 24 and: [off >= 0]]]) ifTrue: [
			base op == #allocaAddr ifTrue: [^true].
			domDerefs notNil ifTrue: [
				(domDerefs at: base ifAbsent: [nil]) ifNotNil: [:entry |
					| sz |
					sz := LTCType byteSize: inst type.
					^(off >= (entry at: 1) and: [(off + sz) <= (entry at: 2) and: [((entry at: 2) - (entry at: 1)) <= 4096]])]]].
		^false].
	op == #globalAddr ifTrue: [
		(nonEscapingGlobals includes: inst aux) ifTrue: [
			^loopHasUnknownCall not and: [bodySize <= 96 and: [loopHasAnyCall not or: [hdrHasCall not]]]].
		^loopHasAnyCall not and: [bodySize <= 16]].
	(#(#stringAddr #allocaAddr #funcAddr #jumpTableAddr) includes: op) ifTrue: [
		^loopHasAnyCall not and: [bodySize <= 16]].
	^#(#add #sub #mul #and #or #xor #shl #lshr #ashr #neg #not
	   #zext #sext #trunc #bitcast #sitofp #uitofp #fpext #fptrunc
	   #fadd #fsub #fmul #fneg #fabs #icmp #fcmp) includes: op
! !

!LTCOptimizer methodsFor: 'dead code elimination'!
deadCodeElimination: fn
	| live work |
	live := IdentitySet new.
	work := OrderedCollection new.
	fn blocks do: [:b |
		b instructions do: [:inst |
			(inst replacement isNil and: [inst hasSideEffects]) ifTrue: [
				live add: inst.
				work add: inst]]].
	[work isEmpty] whileFalse: [
		| inst |
		inst := work removeLast.
		inst resolveOperands.
		inst operands do: [:o |
			| r |
			r := o resolve.
			(r notNil and: [(live includes: r) not]) ifTrue: [
				live add: r.
				work add: r]]].
	fn blocks do: [:b |
		| keptPhis keptInsts |
		b phis notEmpty ifTrue: [
			keptPhis := b phis select: [:p | p replacement isNil and: [live includes: p]].
			b phis removeAll; addAll: keptPhis].
		keptInsts := b instructions select: [:inst |
			inst replacement isNil and: [inst op == #param or: [live includes: inst]]].
		b instructions: keptInsts]
! !

!LTCOptimizer methodsFor: 'block layout'!
blockHasCall: aBlock
	aBlock instructions do: [:inst |
		(inst op == #call or: [inst op == #callIndirect]) ifTrue: [^true]].
	^false
!
edgeWeightFrom: aBlock to: target other: other
	| bCnt tCnt oCnt |
	bCnt := aBlock execCount ifNil: [1].
	tCnt := target execCount ifNil: [0].
	oCnt := other execCount ifNil: [0].
	target predecessors size = 1 ifTrue: [^tCnt].
	other predecessors size = 1 ifTrue: [^(bCnt - oCnt) max: 0].
	^(tCnt // (target predecessors size max: 1)) min: bCnt
!
bestHotSuccessorOf: aBlock placed: placed
	| term |
	term := aBlock terminator.
	term isNil ifTrue: [^nil].
	term op == #br ifTrue: [
		| t |
		t := term aux.
		((placed includes: t) not and: [t isCold not and: [(t execCount ifNil: [1]) > 0]]) ifTrue: [^t].
		^nil].
	term op == #cbr ifTrue: [
		| tB fB tOk fOk bCnt wT wF |
		tB := term aux at: 1.
		fB := term aux at: 2.
		tOk := (placed includes: tB) not and: [tB isCold not and: [(tB execCount ifNil: [1]) > 0]].
		fOk := (placed includes: fB) not and: [fB isCold not and: [(fB execCount ifNil: [1]) > 0]].
		(tOk not and: [fOk not]) ifTrue: [^nil].
		bCnt := aBlock execCount ifNil: [1].
		wT := self edgeWeightFrom: aBlock to: tB other: fB.
		wF := self edgeWeightFrom: aBlock to: fB other: tB.
		(tOk and: [fOk]) ifTrue: [
			wT > wF ifTrue: [^tB].
			wF > wT ifTrue: [^fB].
			(term aux at: 3) == #likely ifTrue: [^tB].
			(term aux at: 3) == #unlikely ifTrue: [^fB].
			tB loopDepth ~= fB loopDepth ifTrue: [^tB loopDepth > fB loopDepth ifTrue: [tB] ifFalse: [fB]].
			^((self blockHasCall: fB) and: [(self blockHasCall: tB) not]) ifTrue: [tB] ifFalse: [fB]].
		tOk ifTrue: [^wT * 8 >= bCnt ifTrue: [tB] ifFalse: [nil]].
		^wF * 8 >= bCnt ifTrue: [fB] ifFalse: [nil]].
	^nil
!
orderBlocksProfileGuided: fn
	"Greedy Pettis-Hansen hot-trace chaining by PGO execution counts; zero-count and cold blocks go at tail."
	| placed hotOrder hotSeeds coldBlocks entry cur next |
	placed := IdentitySet new: fn blocks size * 2.
	hotOrder := OrderedCollection new: fn blocks size.
	hotSeeds := OrderedCollection new.
	coldBlocks := OrderedCollection new.
	entry := fn entryBlock.
	fn blocks do: [:b |
		b ~~ entry ifTrue: [
			(b isCold or: [(b execCount ifNil: [1]) = 0])
				ifTrue: [
					b isCold: true.
					coldBlocks add: b]
				ifFalse: [hotSeeds add: b]]].
	"Trace 1 starts at entryBlock."
	cur := entry.
	[cur notNil and: [(placed includes: cur) not]] whileTrue: [
		placed add: cur.
		hotOrder add: cur.
		cur := self bestHotSuccessorOf: cur placed: placed].
	"Sort remaining hot blocks by descending execCount (tie-break ascending RPO index)."
	hotSeeds sort: [:a :b |
		| ca cb |
		ca := a execCount ifNil: [1].
		cb := b execCount ifNil: [1].
		ca = cb ifTrue: [a rpoIndex < b rpoIndex] ifFalse: [ca > cb]].
	hotSeeds do: [:seed |
		(placed includes: seed) ifFalse: [
			| head steps seenWalk |
			"Walk backward along best hot predecessors to start at trace head."
			head := seed.
			steps := 0.
			seenWalk := IdentitySet with: head.
			[steps < 8] whileTrue: [
				| bestP bestPCnt hCnt |
				hCnt := head execCount ifNil: [1].
				bestP := nil.
				bestPCnt := 0.
				head predecessors do: [:p |
					((placed includes: p) not and: [(seenWalk includes: p) not and: [
						p isCold not and: [(p execCount ifNil: [0]) * 4 >= (hCnt * 3) and: [
							(self bestHotSuccessorOf: p placed: placed) == head]]]]) ifTrue: [
						| pc |
						pc := p execCount ifNil: [0].
						pc > bestPCnt ifTrue: [
							bestPCnt := pc.
							bestP := p]]].
				bestP notNil
					ifTrue: [
						head := bestP.
						seenWalk add: head.
						steps := steps + 1]
					ifFalse: [steps := 8]].
			"Extend trace forward from head."
			cur := head.
			[cur notNil and: [(placed includes: cur) not]] whileTrue: [
				placed add: cur.
				hotOrder add: cur.
				next := self bestHotSuccessorOf: cur placed: placed.
				cur := next]]].
	"Append cold and zero-count blocks in original RPO order."
	coldBlocks do: [:b |
		(placed includes: b) ifFalse: [
			placed add: b.
			hotOrder add: b]].
	"Safety catch for any remaining blocks."
	fn blocks do: [:b |
		(placed includes: b) ifFalse: [
			placed add: b.
			hotOrder add: b]].
	fn blocks: hotOrder
!
orderBlocksHotCold: fn
	"Order blocks so hot paths and fallthroughs are contiguous, and cold/unreachable/noreturn blocks sit at the end."
	| coldBlocks hotOrder visited stack hasProfile |
	fn blocks size <= 2 ifTrue: [^self].
	"Mark blocks containing noreturn calls or ending in unreachable as cold."
	hasProfile := false.
	fn blocks do: [:b |
		| term |
		(b execCount notNil and: [b execCount > 0]) ifTrue: [hasProfile := true].
		term := b terminator.
		(term notNil and: [term op == #unreachable]) ifTrue: [b isCold: true].
		b instructions do: [:inst |
			((inst op == #call and: [(inst aux at: 6) == true]) or: [
				inst op == #callIndirect and: [(inst aux at: 2) == true]]) ifTrue: [
				b isCold: true]]].
	hasProfile ifTrue: [
		^self orderBlocksProfileGuided: fn].
	"Iterative DFS prioritizing hot fallthroughs: push cold/unlikely successors first so hot successors pop first."
	visited := IdentitySet new: fn blocks size * 2.
	hotOrder := OrderedCollection new: fn blocks size.
	coldBlocks := OrderedCollection new.
	stack := OrderedCollection with: fn entryBlock.
	[stack isEmpty] whileFalse: [
		| b term |
		b := stack removeLast.
		(visited includes: b) ifFalse: [
			visited add: b.
			(b isCold and: [b ~~ fn entryBlock])
				ifTrue: [coldBlocks add: b]
				ifFalse: [hotOrder add: b].
			term := b terminator.
			term notNil ifTrue: [
				term op == #cbr
					ifTrue: [
						| tB fB hint preferTrue |
						tB := term aux at: 1.
						fB := term aux at: 2.
						hint := term aux at: 3.
						"We want the LIKELY successor to be placed IMMEDIATELY after b (so push unlikely first, likely second)."
						hint == #likely
							ifTrue: [preferTrue := true]
							ifFalse: [
								hint == #unlikely
									ifTrue: [preferTrue := false]
									ifFalse: [
										tB loopDepth ~= fB loopDepth
											ifTrue: [preferTrue := tB loopDepth > fB loopDepth]
											ifFalse: [
												tB isCold ~= fB isCold
													ifTrue: [preferTrue := fB isCold]
													ifFalse: [
														preferTrue := (self blockHasCall: fB) and: [(self blockHasCall: tB) not]]]]].
						preferTrue
							ifTrue: [
								(visited includes: fB) ifFalse: [stack add: fB].
								(visited includes: tB) ifFalse: [stack add: tB]]
							ifFalse: [
								(visited includes: tB) ifFalse: [stack add: tB].
								(visited includes: fB) ifFalse: [stack add: fB]]]
					ifFalse: [
						| targets |
						targets := b terminatorTargets.
						targets size to: 1 by: -1 do: [:i |
							| t |
							t := targets at: i.
							(visited includes: t) ifFalse: [stack add: t]]]]]].
	hotOrder addAll: coldBlocks.
	fn blocks: hotOrder
! !

!LTCOptimizer methodsFor: 'loop vectorization'!
swapCmpCond: cond
	cond == #slt ifTrue: [^#sgt].
	cond == #sgt ifTrue: [^#slt].
	cond == #sle ifTrue: [^#sge].
	cond == #sge ifTrue: [^#sle].
	cond == #ult ifTrue: [^#ugt].
	cond == #ugt ifTrue: [^#ult].
	cond == #ule ifTrue: [^#uge].
	cond == #uge ifTrue: [^#ule].
	^cond
!
areValues: valSet unusedOutside: blkSet in: fn
	fn blocks do: [:b |
		(blkSet includes: b) ifFalse: [
			b phis do: [:phi |
				phi operands do: [:o |
					(valSet includes: o resolve) ifTrue: [^false]]].
			b instructions do: [:inst |
				inst replacement isNil ifTrue: [
					inst operands do: [:o |
						(valSet includes: o resolve) ifTrue: [^false]]]]]].
	^true
!
recognizeWordFillLoops: fn
	| changed |
	changed := false.
	fn blocks copy do: [:b |
		(self tryRewriteWordFillLoop: b in: fn) ifTrue: [changed := true]].
	changed ifTrue: [
		fn rebuildCFGEdges.
		self simplifyInstructions: fn.
		self deadCodeElimination: fn.
		self cleanupCFG: fn]
!
matchWordFillStoreAndStepIn: body iv: iv loopBlocks: loopBlks ignoredInsts: ignoredSet
	"Match a single 64-bit store to base + iv * 8 (with optional byte offset) and ivNext = iv + 1.
	 Returns {base. val. storeOff. ivNext. internalInsts} or nil."
	| stInst ivNext scaled addr base val storeOff |
	stInst := nil.
	ivNext := nil.
	body instructions do: [:inst |
		inst replacement isNil ifTrue: [
			| op |
			op := inst op.
			op == #store ifTrue: [
				stInst notNil ifTrue: [^nil].
				stInst := inst].
			(op == #add and: [inst operands size = 2]) ifTrue: [
				| a b |
				a := (inst operands at: 1) resolve.
				b := (inst operands at: 2) resolve.
				((a == iv and: [b op == #constInt and: [b constantValue = 1]]) or: [
					b == iv and: [a op == #constInt and: [a constantValue = 1]]]) ifTrue: [
					ivNext := inst]]]].
	(stInst isNil or: [ivNext isNil]) ifTrue: [^nil].
	val := (stInst operands at: 2) resolve.
	((LTCType byteSize: val type) = 8 and: [(LTCType isFloat: val type) not]) ifFalse: [^nil].
	((loopBlks includes: val block) and: [val op ~~ #constInt]) ifTrue: [^nil].
	storeOff := stInst aux ifNil: [0].
	addr := (stInst operands at: 1) resolve.
	(addr block == body and: [addr op == #add and: [addr operands size = 2]]) ifFalse: [^nil].
	base := nil.
	scaled := nil.
	1 to: 2 do: [:side |
		| opnd other |
		opnd := (addr operands at: side) resolve.
		other := (addr operands at: 3 - side) resolve.
		(opnd block == body and: [(loopBlks includes: other block) not]) ifTrue: [
			(opnd op == #shl and: [
				(opnd operands at: 1) resolve == iv and: [
				(opnd operands at: 2) resolve op == #constInt and: [
				(opnd operands at: 2) resolve constantValue = 3]]])
				ifTrue: [scaled := opnd. base := other].
			(scaled isNil and: [opnd op == #mul]) ifTrue: [
				| m1 m2 |
				m1 := (opnd operands at: 1) resolve.
				m2 := (opnd operands at: 2) resolve.
				((m1 == iv and: [m2 op == #constInt and: [m2 constantValue = 8]]) or: [
					m2 == iv and: [m1 op == #constInt and: [m1 constantValue = 8]]]) ifTrue: [
					scaled := opnd. base := other]]]].
	(scaled isNil or: [base isNil]) ifTrue: [^nil].
	"Verify no other side-effecting or unaccounted instructions live in body."
	body instructions do: [:inst |
		inst replacement isNil ifTrue: [
			(inst == stInst or: [inst == ivNext or: [inst == addr or: [inst == scaled or: [
				inst op == #constInt or: [ignoredSet includes: inst]]]]])
				ifFalse: [^nil]]].
	^{base. val. storeOff. ivNext. (IdentitySet with: scaled with: addr with: ivNext)}
!
tryRewriteWordFillLoop: hdr in: fn
	"Recognize 2-block counted 64-bit word-fill loops (hdr -> body -> hdr, hdr -> exit) and replace with #fillWords."
	| iv pre body exit term cond tB fB pred lhs rhs init ivNextBound bound loopBlks match base val storeOff ivNext internal newBody startPtr cnt |
	(hdr phis size = 1 and: [hdr predecessors size = 2]) ifFalse: [^false].
	iv := hdr phis first.
	(iv type == #i64 or: [iv type == #u64]) ifFalse: [^false].
	(iv aux size = 2) ifFalse: [^false].
	term := hdr terminator.
	(term notNil and: [term op == #cbr]) ifFalse: [^false].
	cond := term operands first resolve.
	(cond block == hdr and: [cond op == #icmp]) ifFalse: [^false].
	"Header must only contain cond, term, and optional constInts."
	hdr instructions do: [:inst |
		inst replacement isNil ifTrue: [
			(inst == cond or: [inst == term or: [inst op == #constInt]]) ifFalse: [^false]]].
	tB := term aux at: 1.
	fB := term aux at: 2.
	pred := cond aux.
	(hdr predecessors identityIncludes: tB)
		ifTrue: [body := tB. exit := fB]
		ifFalse: [
			(hdr predecessors identityIncludes: fB)
				ifTrue: [body := fB. exit := tB. pred := self invertCond: pred]
				ifFalse: [^false]].
	(body ~~ hdr and: [exit ~~ hdr and: [exit ~~ body]]) ifFalse: [^false].
	(body phis isEmpty and: [body predecessors size = 1 and: [body predecessors first == hdr]]) ifFalse: [^false].
	(body terminator notNil and: [body terminator op == #br and: [body terminator aux == hdr]]) ifFalse: [^false].
	"Identify init (from pre) and ivNext (from body) in iv phi."
	(iv aux at: 1) == body
		ifTrue: [ivNextBound := (iv operands at: 1) resolve. init := (iv operands at: 2) resolve. pre := iv aux at: 2]
		ifFalse: [
			(iv aux at: 2) == body
				ifTrue: [ivNextBound := (iv operands at: 2) resolve. init := (iv operands at: 1) resolve. pre := iv aux at: 1]
				ifFalse: [^false]].
	(pre ~~ hdr and: [pre ~~ body]) ifFalse: [^false].
	"Normalize icmp so lhs == iv and rhs == bound."
	lhs := (cond operands at: 1) resolve.
	rhs := (cond operands at: 2) resolve.
	lhs == iv
		ifTrue: [bound := rhs]
		ifFalse: [
			rhs == iv
				ifTrue: [bound := lhs. pred := self swapCmpCond: pred]
				ifFalse: [^false]].
	(#(#sle #slt #ule #ult) includes: pred) ifFalse: [^false].
	loopBlks := IdentitySet with: hdr with: body.
	(loopBlks includes: init block) ifTrue: [^false].
	((loopBlks includes: bound block) and: [bound op ~~ #constInt]) ifTrue: [^false].
	match := self matchWordFillStoreAndStepIn: body iv: iv loopBlocks: loopBlks ignoredInsts: (IdentitySet with: body terminator).
	match isNil ifTrue: [^false].
	base := match at: 1.
	val := match at: 2.
	storeOff := match at: 3.
	ivNext := match at: 4.
	ivNext == ivNextBound ifFalse: [^false].
	internal := match at: 5.
	internal add: iv.
	internal add: cond.
	(self areValues: internal unusedOutside: loopBlks in: fn) ifFalse: [^false].
	"Rewrite hdr: drop iv phi, compare init against bound, jump to body or exit."
	hdr phis removeAll.
	cond operands: {init. bound}.
	cond aux: pred.
	term aux: {body. exit. #likely}.
	"Rewrite body: compute startPtr and count, emit #fillWords, jump directly to exit."
	newBody := OrderedCollection new.
	(init op == #constInt and: [init constantValue = 0 and: [storeOff = 0]])
		ifTrue: [startPtr := base]
		ifFalse: [
			init op == #constInt
				ifTrue: [
					| offC |
					offC := fn newInst: #constInt type: #i64 operands: #() aux: (init constantValue * 8) + storeOff.
					offC block: body.
					newBody add: offC.
					startPtr := fn newInst: #add type: #ptr operands: {base. offC} aux: nil.
					startPtr block: body.
					newBody add: startPtr]
				ifFalse: [
					| c3 sh p1 |
					c3 := fn newInst: #constInt type: iv type operands: #() aux: 3.
					c3 block: body.
					newBody add: c3.
					sh := fn newInst: #shl type: #u64 operands: {init. c3} aux: nil.
					sh block: body.
					newBody add: sh.
					p1 := fn newInst: #add type: #ptr operands: {base. sh} aux: nil.
					p1 block: body.
					newBody add: p1.
					storeOff = 0
						ifTrue: [startPtr := p1]
						ifFalse: [
							| offC |
							offC := fn newInst: #constInt type: #i64 operands: #() aux: storeOff.
							offC block: body.
							newBody add: offC.
							startPtr := fn newInst: #add type: #ptr operands: {p1. offC} aux: nil.
							startPtr block: body.
							newBody add: startPtr]]].
	(pred == #sle or: [pred == #ule])
		ifTrue: [
			(pred == #sle and: [init op == #constInt and: [init constantValue = 0 and: [
				bound op == #sub and: [(bound operands at: 2) resolve op == #constInt and: [
				(bound operands at: 2) resolve constantValue = 1]]]]])
				ifTrue: [cnt := (bound operands at: 1) resolve]
				ifFalse: [
					| diff c1 |
					(init op == #constInt and: [init constantValue = 0])
						ifTrue: [diff := bound]
						ifFalse: [
							diff := fn newInst: #sub type: #u64 operands: {bound. init} aux: nil.
							diff block: body.
							newBody add: diff].
					c1 := fn newInst: #constInt type: #u64 operands: #() aux: 1.
					c1 block: body.
					newBody add: c1.
					cnt := fn newInst: #add type: #u64 operands: {diff. c1} aux: nil.
					cnt block: body.
					newBody add: cnt]]
		ifFalse: [
			(init op == #constInt and: [init constantValue = 0])
				ifTrue: [cnt := bound]
				ifFalse: [
					cnt := fn newInst: #sub type: #u64 operands: {bound. init} aux: nil.
					cnt block: body.
					newBody add: cnt]].
	val block == body ifTrue: [newBody add: val].
	newBody add: ((fn newInst: #fillWords type: #void operands: {startPtr. cnt. val} aux: nil) block: body; yourself).
	newBody add: ((fn newInst: #br type: #void operands: #() aux: exit) block: body; yourself).
	body instructions: newBody.
	"Update any phis in exit to also accept the same incoming value from body."
	exit phis do: [:ephi |
		| foundIdx |
		foundIdx := nil.
		1 to: ephi aux size do: [:k |
			(ephi aux at: k) == hdr ifTrue: [foundIdx := k]].
		foundIdx notNil ifTrue: [
			ephi operands: (ephi operands copyWith: (ephi operands at: foundIdx)).
			ephi aux: (ephi aux copyWith: body)]].
	^true
! !

!LTCOptimizer methodsFor: 'pinned register scheduling'!
isPinnedWriteSinkBarrier: inst forReg: reg
	| op |
	inst isTerminator ifTrue: [^true].
	op := inst op.
	(#(#call #callIndirect #fillWords #memcpy #memmove #memset #fence #trap #atomicRmw #atomicCas) includes: op) ifTrue: [^true].
	^(op == #readPinned or: [op == #writePinned]) and: [inst aux = reg]
!
sinkPinnedWrites: fn
	"Sink writePinned(reg, newVal) (and pure newVal computations when safe) past later same-block uses of readPinned(reg) so the old and new values do not overlap and coalesce into the pinned register."
	| pureOps |
	fn pinnedRegs isEmpty ifTrue: [^self].
	pureOps := #(#add #sub #and #or #xor #shl #lshr #ashr #mul #constInt #copy #sext #zext #trunc).
	fn blocks do: [:blk |
		| insts wpIdx |
		insts := blk instructions.
		wpIdx := insts size - 1.
		[wpIdx >= 1] whileTrue: [
			| wp |
			wp := insts at: wpIdx.
			wp op == #writePinned ifTrue: [
				| reg newVal k lastOldUse |
				reg := wp aux.
				newVal := wp operands first resolve.
				lastOldUse := nil.
				k := wpIdx + 1.
				[k < insts size and: [(self isPinnedWriteSinkBarrier: (insts at: k) forReg: reg) not]] whileTrue: [
					| cur |
					cur := insts at: k.
					(cur operands anySatisfy: [:o |
						| r |
						r := o resolve.
						r op == #readPinned and: [r aux = reg]]) ifTrue: [
						lastOldUse := k].
					k := k + 1].
				lastOldUse notNil ifTrue: [
					| valIdx moveVal |
					moveVal := false.
					valIdx := nil.
					(newVal block == blk and: [pureOps includes: newVal op]) ifTrue: [
						1 to: wpIdx - 1 do: [:j | (insts at: j) == newVal ifTrue: [valIdx := j]].
						valIdx notNil ifTrue: [
							| ok |
							ok := true.
							valIdx + 1 to: lastOldUse do: [:j |
								| mid |
								mid := insts at: j.
								mid ~~ wp ifTrue: [
									(mid operands anySatisfy: [:o | o resolve == newVal]) ifTrue: [ok := false]].
								(mid op == #writePinned and: [mid aux ~= reg]) ifTrue: [
									(newVal operands anySatisfy: [:o |
										| r |
										r := o resolve.
										r op == #readPinned and: [r aux = mid aux]]) ifTrue: [ok := false]]].
							moveVal := ok]].
					moveVal
						ifTrue: [
							insts removeAt: wpIdx.
							insts removeAt: valIdx.
							insts add: newVal afterIndex: lastOldUse - 2.
							insts add: wp afterIndex: lastOldUse - 1.
							wpIdx := wpIdx - 1]
						ifFalse: [
							insts removeAt: wpIdx.
							insts add: wp afterIndex: lastOldUse - 1]]].
			wpIdx := wpIdx - 1]]
! !

!LTCOptimizer methodsFor: 'known-bits and algebra'!
knownOnesOf: val depth: d
	| op |
	d > 3 ifTrue: [^0].
	op := val op.
	val isConstantInt ifTrue: [^self maskValue: val constantValue type: val type].
	op == #or ifTrue: [
		^(self knownOnesOf: (val operands at: 1) resolve depth: d + 1)
			bitOr: (self knownOnesOf: (val operands at: 2) resolve depth: d + 1)].
	op == #and ifTrue: [
		^(self knownOnesOf: (val operands at: 1) resolve depth: d + 1)
			bitAnd: (self knownOnesOf: (val operands at: 2) resolve depth: d + 1)].
	^0
!
knownZerosOf: val depth: d
	| op wMask |
	d > 3 ifTrue: [^0].
	op := val op.
	wMask := self maskValue: -1 type: val type.
	val isConstantInt ifTrue: [^(self maskValue: val constantValue type: val type) bitXor: wMask].
	op == #and ifTrue: [
		^(self knownZerosOf: (val operands at: 1) resolve depth: d + 1)
			bitOr: (self knownZerosOf: (val operands at: 2) resolve depth: d + 1)].
	op == #or ifTrue: [
		^(self knownZerosOf: (val operands at: 1) resolve depth: d + 1)
			bitAnd: (self knownZerosOf: (val operands at: 2) resolve depth: d + 1)].
	op == #shl ifTrue: [
		| sh |
		sh := (val operands at: 2) resolve.
		(sh isConstantInt and: [sh constantValue >= 0 and: [sh constantValue < 64]]) ifTrue: [
			| k |
			k := sh constantValue.
			^(((1 bitShift: k) - 1) bitOr: ((self knownZerosOf: (val operands at: 1) resolve depth: d + 1) bitShift: k)) bitAnd: wMask]].
	op == #lshr ifTrue: [
		| sh bits |
		sh := (val operands at: 2) resolve.
		bits := (LTCType byteSize: val type) * 8.
		(sh isConstantInt and: [sh constantValue > 0 and: [sh constantValue < bits]]) ifTrue: [
			| k topZeros |
			k := sh constantValue.
			topZeros := ((1 bitShift: k) - 1) bitShift: (bits - k).
			^(topZeros bitOr: ((self knownZerosOf: (val operands at: 1) resolve depth: d + 1) bitShift: k negated)) bitAnd: wMask]].
	op == #zext ifTrue: [
		| src srcMask |
		src := val operands first resolve.
		srcMask := self maskValue: -1 type: src type.
		^((self knownZerosOf: src depth: d + 1) bitOr: (wMask bitXor: srcMask)) bitAnd: wMask].
	^0
!
simplifyAlgebraAndKnownBits: fn
	fn blocks do: [:blk |
		| extraConsts |
		extraConsts := nil.
		blk instructions do: [:inst |
			inst replacement isNil ifTrue: [
				| op |
				inst resolveOperands.
				op := inst op.
				op == #add ifTrue: [
					| a b t |
					a := (inst operands at: 1) resolve.
					b := (inst operands at: 2) resolve.
					t := inst type.
					b op == #neg
						ifTrue: [inst op: #sub; operands: {a. b operands first resolve}]
						ifFalse: [
							a op == #neg
								ifTrue: [inst op: #sub; operands: {b. a operands first resolve}]
								ifFalse: [
									(b isConstantInt and: [a op == #or and: [(a operands at: 2) resolve isConstantInt]]) ifTrue: [
										| oc negB x |
										oc := self maskValue: (a operands at: 2) resolve constantValue type: t.
										negB := self maskValue: b constantValue negated type: t.
										x := (a operands at: 1) resolve.
										(oc = negB and: [(oc bitAnd: (self knownZerosOf: x depth: 0)) = oc]) ifTrue: [
											inst replaceWith: x]]]]].
				op == #sub ifTrue: [
					| a b t |
					a := (inst operands at: 1) resolve.
					b := (inst operands at: 2) resolve.
					t := inst type.
					(b isConstantInt and: [a op == #or and: [(a operands at: 2) resolve isConstantInt]]) ifTrue: [
						| oc bc x |
						oc := self maskValue: (a operands at: 2) resolve constantValue type: t.
						bc := self maskValue: b constantValue type: t.
						x := (a operands at: 1) resolve.
						(oc = bc and: [(oc bitAnd: (self knownZerosOf: x depth: 0)) = oc]) ifTrue: [
							inst replaceWith: x]]].
				((op == #sdiv or: [op == #srem]) and: [(inst operands at: 2) resolve isConstantInt]) ifTrue: [
					| a bVal bits signBit |
					a := (inst operands at: 1) resolve.
					bVal := self signExtend: (inst operands at: 2) resolve constantValue from: inst type.
					bits := (LTCType byteSize: inst type) * 8.
					signBit := 1 bitShift: bits - 1.
					(bVal > 1 and: [(bVal bitAnd: bVal - 1) = 0 and: [((self knownZerosOf: a depth: 0) bitAnd: signBit) ~= 0]]) ifTrue: [
						| cInst |
						cInst := fn newInst: #constInt type: inst type operands: #() aux: (op == #sdiv ifTrue: [bVal highBit - 1] ifFalse: [bVal - 1]).
						cInst block: blk.
						(extraConsts ifNil: [extraConsts := OrderedCollection new]) add: cInst.
						inst op: (op == #sdiv ifTrue: [#lshr] ifFalse: [#and]); operands: {a. cInst}]].
				(op == #and and: [(inst operands at: 2) resolve isConstantInt]) ifTrue: [
					| a c |
					a := (inst operands at: 1) resolve.
					c := self maskValue: (inst operands at: 2) resolve constantValue type: inst type.
					(c bitAnd: (self knownOnesOf: a depth: 0)) = c
						ifTrue: [self turnIntoConstInt: inst value: c]
						ifFalse: [
							(c bitAnd: (self knownZerosOf: a depth: 0)) = c
								ifTrue: [self turnIntoConstInt: inst value: 0]
								ifFalse: [
									a op == #and ifTrue: [
										| a1 a2 |
										a1 := (a operands at: 1) resolve.
										a2 := (a operands at: 2) resolve.
										(c bitAnd: (self knownOnesOf: a2 depth: 0)) = c
											ifTrue: [inst operands at: 1 put: a1]
											ifFalse: [
												(c bitAnd: (self knownOnesOf: a1 depth: 0)) = c ifTrue: [
													inst operands at: 1 put: a2]]]]]].
				(op == #or and: [(inst operands at: 2) resolve isConstantInt]) ifTrue: [
					| a c |
					a := (inst operands at: 1) resolve.
					c := self maskValue: (inst operands at: 2) resolve constantValue type: inst type.
					(c bitAnd: (self knownOnesOf: a depth: 0)) = c ifTrue: [
						inst replaceWith: a]]]].
		extraConsts notNil ifTrue: [
			extraConsts do: [:ci | blk instructions addFirst: ci]]]
!
extractRangeBoundFrom: cbrInst target: targetBlock
	"If cbrInst branches to targetBlock iff x >= c (or <= c), answer {x. signedness. #lo|#hi. inclusiveBound}, else nil."
	| cond tB fB isTrue a b pred x cVal t bits minV maxV |
	tB := cbrInst aux at: 1.
	fB := cbrInst aux at: 2.
	tB == fB ifTrue: [^nil].
	isTrue := targetBlock == tB.
	(isTrue or: [targetBlock == fB]) ifFalse: [^nil].
	cond := cbrInst operands first resolve.
	cond op == #icmp ifFalse: [^nil].
	a := (cond operands at: 1) resolve.
	b := (cond operands at: 2) resolve.
	pred := isTrue ifTrue: [cond aux] ifFalse: [self invertCond: cond aux].
	(a isConstantInt and: [b isConstantInt not]) ifTrue: [
		| tmp |
		tmp := a. a := b. b := tmp.
		pred := pred == #slt ifTrue: [#sgt] ifFalse: [
			pred == #sle ifTrue: [#sge] ifFalse: [
				pred == #sgt ifTrue: [#slt] ifFalse: [
					pred == #sge ifTrue: [#sle] ifFalse: [
						pred == #ult ifTrue: [#ugt] ifFalse: [
							pred == #ule ifTrue: [#uge] ifFalse: [
								pred == #ugt ifTrue: [#ult] ifFalse: [
									pred == #uge ifTrue: [#ule] ifFalse: [pred]]]]]]]]].
	(b isConstantInt and: [a isConstantInt not]) ifFalse: [^nil].
	x := a.
	t := x type.
	(#(#i32 #u32 #i64 #u64) includes: t) ifFalse: [^nil].
	bits := (LTCType byteSize: t) * 8.
	(#(#slt #sle #sgt #sge) includes: pred) ifTrue: [
		cVal := self signExtend: b constantValue from: t.
		minV := (1 bitShift: bits - 1) negated.
		maxV := (1 bitShift: bits - 1) - 1.
		pred == #sge ifTrue: [^{x. #signed. #lo. cVal}].
		pred == #sgt ifTrue: [^cVal < maxV ifTrue: [{x. #signed. #lo. cVal + 1}] ifFalse: [nil]].
		pred == #sle ifTrue: [^{x. #signed. #hi. cVal}].
		pred == #slt ifTrue: [^cVal > minV ifTrue: [{x. #signed. #hi. cVal - 1}] ifFalse: [nil]]].
	(#(#ult #ule #ugt #uge) includes: pred) ifTrue: [
		cVal := self zeroExtend: b constantValue from: t.
		maxV := (1 bitShift: bits) - 1.
		pred == #uge ifTrue: [^{x. #unsigned. #lo. cVal}].
		pred == #ugt ifTrue: [^cVal < maxV ifTrue: [{x. #unsigned. #lo. cVal + 1}] ifFalse: [nil]].
		pred == #ule ifTrue: [^{x. #unsigned. #hi. cVal}].
		pred == #ult ifTrue: [^cVal > 0 ifTrue: [{x. #unsigned. #hi. cVal - 1}] ifFalse: [nil]]].
	^nil
!
extractEqConstFrom: cbrInst target: targetBlock
	"If cbrInst branches to targetBlock iff x == c, answer {x. c}, else nil."
	| cond tB fB isTrue a b pred |
	tB := cbrInst aux at: 1.
	fB := cbrInst aux at: 2.
	tB == fB ifTrue: [^nil].
	isTrue := targetBlock == tB.
	(isTrue or: [targetBlock == fB]) ifFalse: [^nil].
	cond := cbrInst operands first resolve.
	cond op == #icmp ifFalse: [^nil].
	pred := isTrue ifTrue: [cond aux] ifFalse: [self invertCond: cond aux].
	pred == #eq ifFalse: [^nil].
	a := (cond operands at: 1) resolve.
	b := (cond operands at: 2) resolve.
	(a isConstantInt and: [b isConstantInt not]) ifTrue: [
		| tmp |
		tmp := a. a := b. b := tmp].
	(b isConstantInt and: [a isConstantInt not]) ifFalse: [^nil].
	(#(#u8 #u16 #i32 #u32 #i64 #u64) includes: a type) ifFalse: [^nil].
	^{a. b constantValue}
!
combineRangeChecks: fn
	"Fold two-block range checks (x >= lo && x <= hi) and adjacent equalities (x == c || x == c+1) into a single unsigned compare (uint)(x - lo) <= span."
	| jtTargets useCounts bypassed changed |
	fn blocks size <= 2 ifTrue: [^false].
	jtTargets := IdentitySet new.
	fn jumpTables do: [:jt | jt targetBlocks do: [:tb | jtTargets add: tb]].
	useCounts := IdentityDictionary new.
	fn blocks do: [:b |
		b phis do: [:phi |
			phi operands do: [:o |
				| r |
				r := o resolve.
				useCounts at: r put: (useCounts at: r ifAbsent: [0]) + 1]].
		b instructions do: [:inst |
			inst operands do: [:o |
				| r |
				r := o resolve.
				useCounts at: r put: (useCounts at: r ifAbsent: [0]) + 1]]].
	bypassed := IdentitySet new.
	changed := false.
	fn blocks do: [:blkA |
		((bypassed includes: blkA) not and: [blkA terminator notNil and: [blkA terminator op == #cbr]]) ifTrue: [
			| tA targets merged |
			tA := blkA terminator.
			targets := {{tA aux at: 1. tA aux at: 2}. {tA aux at: 2. tA aux at: 1}}.
			merged := false.
			targets do: [:pair |
				merged ifFalse: [
					| blkB failB tB okB b1 b2 |
					blkB := pair at: 1.
					failB := pair at: 2.
					(blkB ~~ blkA and: [blkB ~~ failB and: [blkB ~~ fn entryBlock and: [
						(bypassed includes: blkB) not and: [(jtTargets includes: blkB) not and: [
						blkB predecessors size = 1 and: [blkB predecessors first == blkA and: [blkB phis isEmpty]]]]]]]) ifTrue: [
						tB := blkB terminator.
						(tB notNil and: [tB op == #cbr and: [
							(tB aux at: 1) ~~ (tB aux at: 2) and: [
							(tB aux at: 1) == failB or: [(tB aux at: 2) == failB]]]]) ifTrue: [
							okB := (tB aux at: 1) == failB ifTrue: [tB aux at: 2] ifFalse: [tB aux at: 1].
							(okB ~~ blkB and: [okB ~~ failB and: [
								okB phis isEmpty or: [(okB predecessors identityIncludes: blkA) not]]]) ifTrue: [
								| cB bSafe failPhisOk |
								cB := tB operands first resolve.
								bSafe := cB op == #icmp and: [cB block == blkB and: [(useCounts at: cB ifAbsent: [0]) = 1 and: [
									blkB instructions allSatisfy: [:mi |
										mi == tB or: [mi == cB or: [mi isConstantInt and: [(useCounts at: mi ifAbsent: [0]) <= 1]]]]]]].
								failPhisOk := bSafe and: [
									failB phis allSatisfy: [:fp |
										| idxA idxB |
										idxA := fp aux identityIndexOf: blkA.
										idxB := fp aux identityIndexOf: blkB.
										idxB = 0 or: [idxA > 0 and: [(fp operands at: idxA) resolve == (fp operands at: idxB) resolve]]]].
								failPhisOk ifTrue: [
									b1 := self extractRangeBoundFrom: tA target: blkB.
									b2 := self extractRangeBoundFrom: tB target: okB.
									(b1 notNil and: [b2 notNil and: [
										(b1 at: 1) == (b2 at: 1) and: [(b1 at: 2) == (b2 at: 2) and: [(b1 at: 3) ~~ (b2 at: 3)]]]]) ifTrue: [
										| x t bits loVal hiVal span |
										x := b1 at: 1.
										t := x type.
										bits := (LTCType byteSize: t) * 8.
										loVal := (b1 at: 3) == #lo ifTrue: [b1 at: 4] ifFalse: [b2 at: 4].
										hiVal := (b1 at: 3) == #hi ifTrue: [b1 at: 4] ifFalse: [b2 at: 4].
										span := hiVal - loVal.
										(span >= 0 and: [span < ((1 bitShift: bits) - 1)]) ifTrue: [
											| cmpInst |
											cmpInst := nil.
											(bits = 64 and: [loVal = -2147483648 and: [hiVal = 2147483647]])
												ifTrue: [
													| tr sx |
													tr := fn newInst: #trunc type: #i32 operands: {x} aux: nil.
													blkA addInstBeforeTerminator: tr.
													sx := fn newInst: #sext type: t operands: {tr} aux: nil.
													blkA addInstBeforeTerminator: sx.
													cmpInst := fn newInst: #icmp type: #bool operands: {sx. x} aux: #eq.
													blkA addInstBeforeTerminator: cmpInst]
												ifFalse: [
													(bits = 64 and: [loVal = 0 and: [hiVal = 16rFFFFFFFF]])
														ifTrue: [
															| tr zx |
															tr := fn newInst: #trunc type: #u32 operands: {x} aux: nil.
															blkA addInstBeforeTerminator: tr.
															zx := fn newInst: #zext type: t operands: {tr} aux: nil.
															blkA addInstBeforeTerminator: zx.
															cmpInst := fn newInst: #icmp type: #bool operands: {zx. x} aux: #eq.
															blkA addInstBeforeTerminator: cmpInst]
														ifFalse: [
															(bits = 32 or: [span <= 16r7FFFFFFF and: [loVal = 0 or: [loVal negated between: -16r80000000 and: 16r7FFFFFFF]]]) ifTrue: [
																| shifted spanC |
																loVal = 0
																	ifTrue: [shifted := x]
																	ifFalse: [
																		| loC |
																		loC := fn newInst: #constInt type: t operands: #() aux: (self maskValue: loVal type: t).
																		blkA addInstBeforeTerminator: loC.
																		shifted := fn newInst: #sub type: t operands: {x. loC} aux: nil.
																		blkA addInstBeforeTerminator: shifted].
																spanC := fn newInst: #constInt type: t operands: #() aux: (self maskValue: span type: t).
																blkA addInstBeforeTerminator: spanC.
																cmpInst := fn newInst: #icmp type: #bool operands: {shifted. spanC} aux: #ule.
																blkA addInstBeforeTerminator: cmpInst]]].
											cmpInst notNil ifTrue: [
												tA operands: {cmpInst}.
												tA aux: {okB. failB. tA aux at: 3}.
												okB phis do: [:op |
													1 to: op aux size do: [:pi |
														(op aux at: pi) == blkB ifTrue: [op aux at: pi put: blkA]]].
												bypassed add: blkB.
												merged := true.
												changed := true]]].
									"Also fold adjacent two-value equality: (x == c1 || x == c2) -> failB, else okB."
									merged ifFalse: [
										| e1 e2 |
										e1 := self extractEqConstFrom: tA target: failB.
										e2 := self extractEqConstFrom: tB target: failB.
										(e1 notNil and: [e2 notNil and: [(e1 at: 1) == (e2 at: 1)]]) ifTrue: [
											| x t bits mask u1 u2 loVal okWidth |
											x := e1 at: 1.
											t := x type.
											bits := (LTCType byteSize: t) * 8.
											mask := (1 bitShift: bits) - 1.
											u1 := self zeroExtend: (e1 at: 2) from: t.
											u2 := self zeroExtend: (e2 at: 2) from: t.
											loVal := nil.
											((u2 - u1) bitAnd: mask) = 1 ifTrue: [loVal := u1].
											((u1 - u2) bitAnd: mask) = 1 ifTrue: [loVal := u2].
											okWidth := loVal notNil and: [
												bits < 32
													ifTrue: [loVal < mask]
													ifFalse: [bits = 32 or: [(self signExtend: loVal from: t) between: -4095 and: 4095]]].
											okWidth ifTrue: [
												| calcT calcX shifted spanC cmpInst hint newHint |
												bits < 32
													ifTrue: [
														calcT := #u32.
														calcX := fn newInst: #zext type: #u32 operands: {x} aux: nil.
														blkA addInstBeforeTerminator: calcX]
													ifFalse: [
														calcT := t.
														calcX := x].
												loVal = 0
													ifTrue: [shifted := calcX]
													ifFalse: [
														| loC |
														loC := fn newInst: #constInt type: calcT operands: #() aux: (self maskValue: loVal type: calcT).
														blkA addInstBeforeTerminator: loC.
														shifted := fn newInst: #sub type: calcT operands: {calcX. loC} aux: nil.
														blkA addInstBeforeTerminator: shifted].
												spanC := fn newInst: #constInt type: calcT operands: #() aux: 1.
												blkA addInstBeforeTerminator: spanC.
												cmpInst := fn newInst: #icmp type: #bool operands: {shifted. spanC} aux: #ule.
												blkA addInstBeforeTerminator: cmpInst.
												hint := tA aux at: 3.
												newHint := (tA aux at: 1) == failB
													ifTrue: [hint]
													ifFalse: [hint == #likely ifTrue: [#unlikely] ifFalse: [hint == #unlikely ifTrue: [#likely] ifFalse: [hint]]].
												tA operands: {cmpInst}.
												tA aux: {failB. okB. newHint}.
												okB phis do: [:op |
													1 to: op aux size do: [:pi |
														(op aux at: pi) == blkB ifTrue: [op aux at: pi put: blkA]]].
												bypassed add: blkB.
												merged := true.
												changed := true]]]]]]]]]]].
	^changed
! !
