Object subclass: #LTCEncodedFunction
	instanceVariableNames: 'name isStatic isExport codeBytes relocations jumpTables alignment'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCEncodedFunction comment: 'I hold the encoded ARM64 machine code, relocations, and jump table target offsets for one compiled function.'!

Object subclass: #LTCArm64Encoder
	instanceVariableNames: 'mFn blocks relocs words wordPos'
	classVariableNames: ''
	package: 'VM-LowtalkCompiler'!

LTCArm64Encoder comment: 'I run peephole optimizations (including pre/post-index load/store fusion), branch relaxation, and binary ARM64 machine code encoding on an allocated LTCMFunction.'!

!LTCEncodedFunction class methodsFor: 'instance creation'!
name: aString isStatic: staticBool isExport: exportBool code: aByteArray relocations: relocArray jumpTables: jtArray
	^self basicNew setName: aString isStatic: staticBool isExport: exportBool code: aByteArray relocations: relocArray jumpTables: jtArray
! !

!LTCEncodedFunction methodsFor: 'initialization'!
setName: aString isStatic: staticBool isExport: exportBool code: aByteArray relocations: relocArray jumpTables: jtArray
	name := aString.
	isStatic := staticBool.
	isExport := exportBool.
	codeBytes := aByteArray.
	relocations := relocArray.
	jumpTables := jtArray
! !

!LTCEncodedFunction methodsFor: 'accessing'!
name
	^name
!
isStatic
	^isStatic
!
isExport
	^isExport
!
codeBytes
	^codeBytes
!
relocations
	^relocations
!
jumpTables
	^jumpTables
!
alignment
	"Byte alignment of the function's start (16 unless set)."
	^alignment ifNil: [16]
!
alignment: anInteger
	alignment := anInteger
! !

!LTCArm64Encoder class methodsFor: 'encoding'!
encodeFunction: anLTCMFunction abi: anABI
	^self new encodeFunction: anLTCMFunction abi: anABI
!
emitDiv128Helper
	"Emit __lt_div128(x0=hi, x1=lo, x2=d) -> (x0=q, x1=r) in pure ARM64."
	| insts bytes |
	insts := #(
		16r52800803  "mov  w3, #64"
		16rD37FFC04  "lsr  x4, x0, #63"
		16rD37FF800  "lsl  x0, x0, #1"
		16rAA41FC00  "orr  x0, x0, x1, lsr #63"
		16rD37FF821  "lsl  x1, x1, #1"
		16rB5000064  "cbnz x4, +12 (.sub)"
		16rEB02001F  "cmp  x0, x2"
		16r54000063  "b.lo +12 (.next)"
		16rCB020000  "sub  x0, x0, x2"
		16rB2400021  "orr  x1, x1, #1"
		16r71000463  "subs w3, w3, #1"
		16r54FFFEC1  "b.ne -40 (.loop)"
		16rAA0003E3  "mov  x3, x0"
		16rAA0103E0  "mov  x0, x1"
		16rAA0303E1  "mov  x1, x3"
		16rD65F03C0  "ret"
	).
	bytes := ByteArray new: insts size * 4.
	insts doWithIndex: [:w :i | bytes uint32At: (i - 1) * 4 + 1 put: w].
	^LTCEncodedFunction
		name: '__lt_div128'
		isStatic: true
		isExport: false
		code: bytes
		relocations: #()
		jumpTables: #()
!
emitThreadSelfcountsHelper
	"Emit _thread_selfcounts_checked(type, buf, nbytes): weak GOT check of _thread_selfcounts, tail call or return -1."
	| insts bytes relocs |
	insts := #(
		16r90000010  "adrp x16, _thread_selfcounts@GOTPAGE"
		16rF9400210  "ldr  x16, [x16, _thread_selfcounts@GOTPAGEOFF]"
		16rB4000050  "cbz  x16, +8 (.missing)"
		16rD61F0200  "br   x16"
		16r92800000  "movn x0, #0"
		16rD65F03C0  "ret"
	).
	bytes := ByteArray new: insts size * 4.
	insts doWithIndex: [:w :i | bytes uint32At: (i - 1) * 4 + 1 put: w].
	relocs := {
		{0. '_thread_selfcounts'. #gotPage21}.
		{4. '_thread_selfcounts'. #gotPageoff12}
	}.
	^LTCEncodedFunction
		name: '_thread_selfcounts_checked'
		isStatic: true
		isExport: false
		code: bytes
		relocations: relocs
		jumpTables: #()
! !

!LTCArm64Encoder methodsFor: 'pipeline'!
encodeFunction: anLTCMFunction abi: anABI
	| irFn totalWords codeBytes jtData |
	mFn := anLTCMFunction.
	irFn := mFn irFunction.
	blocks := mFn blocks.
	self peepholePass.
	totalWords := self layoutAndRelaxBranches.
	words := ByteArray new: totalWords * 4.
	wordPos := 0.
	relocs := OrderedCollection new.
	blocks do: [:blk |
		blk instructions do: [:inst |
			self encodeInst: inst]].
	jtData := irFn jumpTables collect: [:jt |
		| symName offsets |
		symName := 'L_.jt.' , irFn name , '.' , jt id printString.
		offsets := jt targetBlocks collect: [:tb | tb codeOffset].
		{symName. offsets}].
	^LTCEncodedFunction
		name: (anABI mangleSymbol: irFn name)
		isStatic: (irFn isStatic and: [irFn isExport not])
		isExport: irFn isExport
		code: words
		relocations: relocs asArray
		jumpTables: jtData asArray
! !

!LTCArm64Encoder methodsFor: 'peephole and relaxation'!
peepholePass
	| nBlocks fwdOps liveOutMasks |
	nBlocks := blocks size.
	fwdOps := IdentitySet withAll: #(
		#mov #movz #movn #addImm #subImm #add #sub #addShift #subShift #addExt #subExt
		#mul #sdiv #udiv #and #orr #orrShift #orn #eor #andImm #orrImm #eorImm
		#lslImm #lsrImm #asrImm #rorImm #ubfx #lslv #lsrv #asrv #madd #msub
		#uxtb #uxth #sxtb #sxth #sxtw #cset #csel
		#ldrImm #ldur #ldrIdx #addLo #ldrGotLo).
	"Stage 1: intra-block copy propagation."
	1 to: nBlocks do: [:bi |
		| blk |
		blk := blocks at: bi.
		blk instructions: (self peepholeCopyProp: blk instructions)].
	"Stage 2: exact 31-bit physical GPR liveOut bitmasks across all blocks."
	liveOutMasks := self computeGPRLiveOutMasks.
	"Stage 3: dead-move elimination, def forwarding, and addressing/pageoff/pair fusions."
	1 to: nBlocks do: [:bi |
		| blk nextBlk insts outMask |
		blk := blocks at: bi.
		nextBlk := bi < nBlocks ifTrue: [blocks at: bi + 1] ifFalse: [nil].
		outMask := liveOutMasks at: bi.
		insts := blk instructions.
		insts := self peepholeDeadMovesAndForward: insts fwdOps: fwdOps liveOut: outMask.
		insts := self peepholeFusePatterns: insts nextBlock: nextBlk liveOut: outMask.
		insts := self peepholeFusePatterns: insts nextBlock: nextBlk liveOut: outMask.
		insts := self peepholePairMemOps: insts.
		blk instructions: insts].
	"Stage 4: thread jump-only trampoline blocks and strip newly exposed fallthrough branches."
	self threadEmptyBranchBlocks
!
computeGPRLiveOutMasks
	"Compute exact 31-bit physical GPR (x0..x30) liveOut bitmask for every block."
	| nBlocks blkIdx useMasks defMasks inMasks outMasks inWork changed |
	nBlocks := blocks size.
	blkIdx := IdentityDictionary new: nBlocks * 2.
	useMasks := Array new: nBlocks withAll: 0.
	defMasks := Array new: nBlocks withAll: 0.
	inMasks := Array new: nBlocks withAll: 0.
	outMasks := Array new: nBlocks withAll: 0.
	1 to: nBlocks do: [:bi |
		| blk uM dM |
		blk := blocks at: bi.
		blkIdx at: blk put: bi.
		uM := 0.
		dM := 0.
		blk instructions do: [:inst |
			| op |
			op := inst op.
			inst uses do: [:u |
				(u isGPR and: [u physReg < 31]) ifTrue: [
					| bit |
					bit := 1 bitShift: u physReg.
					(dM bitAnd: bit) = 0 ifTrue: [uM := uM bitOr: bit]]].
			(op == #blr and: [inst aux isGPR and: [inst aux physReg < 31]]) ifTrue: [
				| bit |
				bit := 1 bitShift: inst aux physReg.
				(dM bitAnd: bit) = 0 ifTrue: [uM := uM bitOr: bit]].
			(op == #bl or: [op == #blr])
				ifTrue: [dM := dM bitOr: 16r7FFFF]
				ifFalse: [
					inst defs do: [:d |
						(d isGPR and: [d physReg < 31]) ifTrue: [
							dM := dM bitOr: (1 bitShift: d physReg)]]]].
		useMasks at: bi put: uM.
		defMasks at: bi put: dM.
		inMasks at: bi put: uM].
	inWork := Array new: nBlocks withAll: true.
	changed := true.
	[changed] whileTrue: [
		changed := false.
		nBlocks to: 1 by: -1 do: [:bi |
			(inWork at: bi) ifTrue: [
				| blk outM newIn |
				inWork at: bi put: false.
				blk := blocks at: bi.
				outM := 0.
				blk successors do: [:succ |
					| si |
					si := blkIdx at: succ ifAbsent: [0].
					si > 0 ifTrue: [outM := outM bitOr: (inMasks at: si)]].
				(blk instructions notEmpty and: [blk instructions last op == #ret]) ifTrue: [
					outM := outM bitOr: 16r7FF80000].
				outMasks at: bi put: outM.
				newIn := (useMasks at: bi) bitOr: (outM - (outM bitAnd: (defMasks at: bi))).
				newIn ~= (inMasks at: bi) ifTrue: [
					inMasks at: bi put: newIn.
					changed := true.
					blk predecessors do: [:pred |
						| pi |
						pi := blkIdx at: pred ifAbsent: [0].
						pi > 0 ifTrue: [inWork at: pi put: true]]]]]].
	^outMasks
!
peepholeCopyProp: insts
	"Local intra-block 64-bit GPR copy propagation."
	| copyOf physRegs out n |
	n := insts size.
	n = 0 ifTrue: [^insts].
	copyOf := Array new: 32.
	physRegs := mFn physRegs.
	out := OrderedCollection new: n.
	1 to: n do: [:i |
		| inst op skip |
		inst := insts at: i.
		op := inst op.
		skip := false.
		(op == #mov and: [inst aux == #x])
			ifTrue: [
				| rd rs rep |
				rd := inst defs first physReg.
				rs := inst uses first physReg.
				(rd < 31 and: [rs < 31]) ifTrue: [
					((copyOf at: rd + 1) notNil and: [(copyOf at: rd + 1) physReg = rs])
						ifTrue: [skip := true]
						ifFalse: [
							rep := copyOf at: rs + 1.
							rep notNil ifTrue: [
								inst uses: {rep}.
								rs := rep physReg].
							rd = rs
								ifTrue: [skip := true]
								ifFalse: [
									copyOf at: rd + 1 put: nil.
									1 to: 31 do: [:k |
										((copyOf at: k) notNil and: [(copyOf at: k) physReg = rd]) ifTrue: [copyOf at: k put: nil]].
									(rd >= 19 and: [rs <= 14 and: [(copyOf at: rs + 1) isNil]])
										ifTrue: [copyOf at: rs + 1 put: (physRegs at: rd + 1)]
										ifFalse: [copyOf at: rd + 1 put: (physRegs at: rs + 1)]]]]]
			ifFalse: [
				"Rewrite GPR uses from copyOf when safe."
				(op ~~ #bl and: [op ~~ #blr and: [op ~~ #ret and: [op ~~ #ldrPost and: [op ~~ #strPre and: [op ~~ #strPost and: [op ~~ #movk and: [op ~~ #atomicXchgLoop and: [op ~~ #fillWords]]]]]]]]) ifTrue: [
					| uses |
					uses := inst uses.
					1 to: uses size do: [:ui |
						| u rep |
						u := uses at: ui.
						(u isGPR and: [u physReg < 31]) ifTrue: [
							rep := copyOf at: u physReg + 1.
							rep notNil ifTrue: [uses at: ui put: rep]]]].
				"Invalidate copyOf entries written or clobbered by inst."
				(op == #bl or: [op == #blr])
					ifTrue: [
						1 to: 19 do: [:k | copyOf at: k put: nil].
						1 to: 31 do: [:k |
							((copyOf at: k) notNil and: [(copyOf at: k) physReg <= 18]) ifTrue: [copyOf at: k put: nil]]]
					ifFalse: [
						op == #fillWords ifTrue: [
							copyOf at: 16 put: nil.
							copyOf at: 17 put: nil.
							copyOf at: 18 put: nil.
							1 to: 31 do: [:k |
								((copyOf at: k) notNil and: [(copyOf at: k) physReg >= 15 and: [(copyOf at: k) physReg <= 17]]) ifTrue: [copyOf at: k put: nil]]].
						inst defs do: [:d |
							(d isGPR and: [d physReg < 31]) ifTrue: [
								| dr |
								dr := d physReg.
								copyOf at: dr + 1 put: nil.
								1 to: 31 do: [:k |
									((copyOf at: k) notNil and: [(copyOf at: k) physReg = dr]) ifTrue: [copyOf at: k put: nil]]]]]].
		skip ifFalse: [out add: inst]].
	^out
!
peepholeDeadMovesAndForward: insts fwdOps: fwdOps liveOut: outMask
	"Remove dead mov instructions, fold dead mov wD, wS before <=32-bit stores, and forward defs across a short window into mov rd, rs."
	| curInsts changed |
	curInsts := insts.
	changed := true.
	[changed] whileTrue: [
		| arr out n i |
		changed := false.
		n := curInsts size.
		n = 0 ifTrue: [^curInsts].
		arr := curInsts asArray.
		i := 1.
		[i <= n] whileTrue: [
			| cur next handled |
			cur := arr at: i.
			cur isNil
				ifTrue: [i := i + 1]
				ifFalse: [
					handled := false.
					"1. Remove dead mov rd, rs (x or w) when rd is dead after cur."
					(cur op == #mov and: [cur aux == #x or: [cur aux == #w]]) ifTrue: [
						| rd |
						rd := cur defs first physReg.
						(rd < 31 and: [self isGPR: rd deadAfterIndex: i in: arr liveOut: outMask]) ifTrue: [
							arr at: i put: nil.
							handled := true.
							changed := true]].
					"1b. Drop mov wD, wS immediately before a <=32-bit store of wD when wD is dead after the store."
					(handled not and: [cur op == #mov and: [cur aux == #w and: [i < n]]]) ifTrue: [
						next := arr at: i + 1.
						(next notNil and: [(#(#strImm #stur #strIdx #strPageoff) includes: next op)]) ifTrue: [
							| stType rd rs |
							stType := next op == #strIdx ifTrue: [next aux at: 1] ifFalse: [next aux].
							rd := cur defs first physReg.
							rs := cur uses first physReg.
							((#(#u32 #i32 #u16 #i16 #u8 #i8 #bool) includes: stType) and: [
								rd < 31 and: [rs < 31 and: [
								next uses first isGPR and: [next uses first physReg = rd and: [
								(rd = rs or: [(next uses at: 2) physReg ~= rd and: [next uses size < 3 or: [(next uses at: 3) physReg ~= rd]]]) and: [
								self isGPR: rd deadAfterIndex: i + 1 in: arr liveOut: outMask]]]]]]) ifTrue: [
								next uses at: 1 put: cur uses first.
								arr at: i put: nil.
								handled := true.
								changed := true]]].
					"2. Forward def of cur into a following mov xD, xS within up to 8 instructions when xS is dead after the mov and no intervening inst touches xD or xS."
					(handled not and: [(fwdOps includes: cur op) and: [cur defs size = 1 and: [cur defs first isGPR]]]) ifTrue: [
						| rs k maxK stopped |
						rs := cur defs first physReg.
						rs < 31 ifTrue: [
							k := i + 1.
							maxK := (i + 8) min: n.
							stopped := false.
							[k <= maxK and: [handled not and: [stopped not]]] whileTrue: [
								| cand cop |
								cand := arr at: k.
								cand notNil ifTrue: [
									cop := cand op.
									(cop == #mov and: [cand aux == #x and: [cand uses first physReg = rs]])
										ifTrue: [
											| rd conflict |
											rd := cand defs first physReg.
											(rd < 31 and: [rd ~= rs and: [self isGPR: rs deadAfterIndex: k in: arr liveOut: outMask]]) ifTrue: [
												conflict := false.
												i + 1 to: k - 1 do: [:m |
													| mi |
													conflict ifFalse: [
														mi := arr at: m.
														mi notNil ifTrue: [
															((mi uses anySatisfy: [:u | u isGPR and: [u physReg = rd]]) or: [
																mi defs anySatisfy: [:d | d isGPR and: [d physReg = rd]]]) ifTrue: [
																conflict := true]]]].
												conflict ifFalse: [
													cur defs: {cand defs first}.
													arr at: k put: nil.
													handled := true.
													changed := true]].
											stopped := true]
										ifFalse: [
											(cop == #bl or: [cop == #blr or: [cop == #ret or: [cop == #atomicXchgLoop or: [cop == #fillWords or: [cand isBranch or: [
												(cand uses anySatisfy: [:u | u isGPR and: [u physReg = rs]]) or: [
													cand defs anySatisfy: [:d | d isGPR and: [d physReg = rs]]]]]]]]])
												ifTrue: [stopped := true]]].
								k := k + 1]]].
					i := i + 1]].
		changed ifTrue: [
			out := OrderedCollection new: n.
			1 to: n do: [:j |
				| elem |
				elem := arr at: j.
				elem notNil ifTrue: [out add: elem]].
			curInsts := out]].
	^curInsts
!
peepholeFusePatterns: insts nextBlock: nextBlk liveOut: outMask
	"Fuse pre/post-index loads/stores, ADRP+ADD+LDR/STR@PAGEOFF, redundant extensions, and fallthrough branches."
	| out i n |
	n := insts size.
	n = 0 ifTrue: [^insts].
	out := OrderedCollection new: n.
	i := 1.
	[i <= n] whileTrue: [
		| cur next third fused |
		cur := insts at: i.
		next := i < n ifTrue: [insts at: i + 1] ifFalse: [nil].
		third := (i + 1) < n ifTrue: [insts at: i + 2] ifFalse: [nil].
		fused := false.
		"1. Remove B to immediately following block."
		(cur op == #b and: [cur aux == nextBlk and: [i = n]]) ifTrue: [
			fused := true.
			i := i + 1].
		"1a. Invert (cond-branch -> nextBlk) + (b -> otherBlk) into (inv-cond-branch -> otherBlk), and fuse with preceding cset if dead."
		(fused not and: [i = (n - 1) and: [next notNil and: [next op == #b and: [cur aux == nextBlk and: [
			#(#bcond #cbz #cbnz #tbz #tbnz) includes: cur op]]]]]) ifTrue: [
			| invOp invImm |
			cur op == #bcond
				ifTrue: [invOp := #bcond. invImm := self invertCondSym: cur imm]
				ifFalse: [
					invImm := cur imm.
					invOp := cur op == #cbz ifTrue: [#cbnz] ifFalse: [
						cur op == #cbnz ifTrue: [#cbz] ifFalse: [
							cur op == #tbz ifTrue: [#tbnz] ifFalse: [#tbz]]]].
			((invOp == #cbz or: [invOp == #cbnz]) and: [out notEmpty and: [out last op == #cset and: [
				| rd |
				rd := out last defs first physReg.
				rd < 31 and: [cur uses first physReg = rd and: [
					self isGPR: rd deadAfterIndex: i + 1 in: insts liveOut: outMask]]]]])
				ifTrue: [
					| csetInst cc |
					csetInst := out removeLast.
					cc := invOp == #cbnz ifTrue: [csetInst imm] ifFalse: [self invertCondSym: csetInst imm].
					out add: (LTCMInst op: #bcond defs: #() uses: #() imm: cc aux: next aux)]
				ifFalse: [
					out add: (LTCMInst op: invOp defs: #() uses: cur uses imm: invImm aux: next aux)].
			fused := true.
			i := i + 2].
		"1b. Drop dead flag-setting instruction immediately overwritten by another flag-setter."
		(fused not and: [next notNil and: [
			(#(#cmp #cmpImm #cmnImm #tstImm #fcmp) includes: cur op) and: [
				#(#cmp #cmpImm #cmnImm #tstImm #fcmp #adds #subs #addsImm #subsImm) includes: next op]]]) ifTrue: [
			fused := true.
			i := i + 1].
		"1c. Fuse preceding cset rd, cc (in out last) + cbz/cbnz rd, target -> b.inv(cc) / b.cc target when rd is dead."
		(fused not and: [(cur op == #cbz or: [cur op == #cbnz]) and: [out notEmpty and: [out last op == #cset]]]) ifTrue: [
			| csetInst rd |
			csetInst := out last.
			rd := csetInst defs first physReg.
			(rd < 31 and: [cur uses first physReg = rd and: [
				self isGPR: rd deadAfterIndex: i in: insts liveOut: outMask]]) ifTrue: [
				| cc |
				out removeLast.
				cc := cur op == #cbnz ifTrue: [csetInst imm] ifFalse: [self invertCondSym: csetInst imm].
				out add: (LTCMInst op: #bcond defs: #() uses: #() imm: cc aux: cur aux).
				fused := true.
				i := i + 1]].
		"1d. Fuse andImm rd, rn, enc + tstImm rn/rd, enc -> andsImm rd, rn, enc."
		(fused not and: [next notNil and: [cur op == #andImm and: [next op == #tstImm and: [
			cur aux == next aux and: [cur imm = next imm]]]]]) ifTrue: [
			| rd rn tr |
			rd := cur defs first physReg.
			rn := cur uses first physReg.
			tr := next uses first physReg.
			(tr = rn or: [tr = rd]) ifTrue: [
				out add: (LTCMInst op: #andsImm defs: cur defs uses: cur uses imm: cur imm aux: cur aux).
				fused := true.
				i := i + 2]].
		"1e. Fuse single-bit tstImm rn, #(1<<bit) (imms=0) + b.eq/b.ne -> tbz/tbnz."
		(fused not and: [next notNil and: [cur op == #tstImm and: [next op == #bcond and: [
			(next imm == #eq or: [next imm == #ne]) and: [(cur imm at: 3) = 0]]]]]) ifTrue: [
			| is64 immr bit |
			is64 := cur aux == #x.
			immr := cur imm at: 2.
			bit := is64 ifTrue: [(64 - immr) bitAnd: 63] ifFalse: [(32 - immr) bitAnd: 31].
			out add: (LTCMInst op: (next imm == #eq ifTrue: [#tbz] ifFalse: [#tbnz]) defs: #() uses: cur uses imm: bit aux: next aux).
			fused := true.
			i := i + 2].
		"2a. 3-inst post-index load fusion: mov rTmp, rBase; add/sub rBase, rBase, #d; ldr rt, [rTmp, #0] -> ldr rt, [rBase], #d"
		(fused not and: [third notNil and: [
			cur op == #mov and: [cur aux == #x and: [
			(next op == #addImm or: [next op == #subImm]) and: [(next aux at: 1) == #x and: [(next aux at: 2) = 0 and: [
			third op == #ldrImm and: [third imm = 0]]]]]]]]) ifTrue: [
			| rTmp rBase delta rtV |
			rTmp := cur defs first physReg.
			rBase := cur uses first physReg.
			delta := next op == #addImm ifTrue: [next imm] ifFalse: [next imm negated].
			rtV := third defs first.
			(rTmp < 31 and: [rBase < 31 and: [rTmp ~= rBase and: [
				next defs first physReg = rBase and: [next uses first physReg = rBase and: [
				third uses first physReg = rTmp and: [
				delta >= -256 and: [delta <= 255 and: [
				(rtV isGPR not or: [rtV physReg ~= rBase]) and: [
				(rtV isGPR and: [rtV physReg = rTmp]) or: [self isGPR: rTmp deadAfterIndex: i + 2 in: insts liveOut: outMask]]]]]]]]]]) ifTrue: [
				out add: (LTCMInst op: #ldrPost defs: {rtV. next defs first} uses: {next defs first} imm: delta aux: third aux).
				fused := true.
				i := i + 3]].
		"2a2. 3-inst base-copy load reorder: mov rTmp, rBase; add/sub rBase, rBase, #d; ldr rt, [rTmp, #off] -> ldr rt, [rBase, #off]; add/sub rBase, rBase, #d"
		(fused not and: [third notNil and: [
			cur op == #mov and: [cur aux == #x and: [
			(next op == #addImm or: [next op == #subImm]) and: [(next aux at: 1) == #x and: [
			third op == #ldrImm or: [third op == #ldur]]]]]]]) ifTrue: [
			| rTmp rBase rtV |
			rTmp := cur defs first physReg.
			rBase := cur uses first physReg.
			rtV := third defs first.
			(rTmp < 31 and: [rBase < 31 and: [rTmp ~= rBase and: [
				next defs first physReg = rBase and: [next uses first physReg = rBase and: [
				third uses first physReg = rTmp and: [
				(rtV isGPR not or: [rtV physReg ~= rBase]) and: [
				(rtV isGPR and: [rtV physReg = rTmp]) or: [self isGPR: rTmp deadAfterIndex: i + 2 in: insts liveOut: outMask]]]]]]]]) ifTrue: [
				out add: (LTCMInst op: third op defs: third defs uses: {cur uses first} imm: third imm aux: third aux).
				out add: next.
				fused := true.
				i := i + 3]].
		"2b. Pre-index store fusion: mov rTmp, rBase; add/sub rBase, rBase, #d; [0..2 non-conflicting insts]; str rt, [rTmp, #d] -> [intervening]; strPre rt, [rBase, #d]"
		(fused not and: [third notNil and: [
			cur op == #mov and: [cur aux == #x and: [
			(next op == #addImm or: [next op == #subImm]) and: [(next aux at: 1) == #x and: [(next aux at: 2) = 0]]]]]]) ifTrue: [
			| rTmp rBase delta |
			rTmp := cur defs first physReg.
			rBase := cur uses first physReg.
			delta := next op == #addImm ifTrue: [next imm] ifFalse: [next imm negated].
			(rTmp < 31 and: [rBase < 31 and: [rTmp ~= rBase and: [
				next defs first physReg = rBase and: [next uses first physReg = rBase and: [
				delta >= -256 and: [delta <= 255]]]]]]) ifTrue: [
				| k maxK stopped |
				k := i + 2.
				maxK := (i + 4) min: n.
				stopped := false.
				[k <= maxK and: [fused not and: [stopped not]]] whileTrue: [
					| cand |
					cand := insts at: k.
					((cand op == #strImm or: [cand op == #stur]) and: [(cand uses at: 2) physReg = rTmp and: [cand imm = delta]]) ifTrue: [
						| rtV |
						rtV := cand uses first.
						((rtV isGPR not or: [rtV physReg ~= rBase and: [rtV physReg ~= rTmp]]) and: [
							self isGPR: rTmp deadAfterIndex: k in: insts liveOut: outMask]) ifTrue: [
							i + 2 to: k - 1 do: [:mi | out add: (insts at: mi)].
							out add: (LTCMInst op: #strPre defs: {next defs first} uses: {rtV. next defs first} imm: delta aux: cand aux).
							fused := true.
							i := k + 1]].
					fused ifFalse: [
						(cand isBranch or: [cand op == #bl or: [cand op == #blr or: [cand op == #atomicXchgLoop or: [cand op == #fillWords or: [
							(cand uses anySatisfy: [:u | u isGPR and: [u physReg = rTmp or: [u physReg = rBase]]]) or: [
								cand defs anySatisfy: [:d | d isGPR and: [d physReg = rTmp or: [d physReg = rBase]]]]]]]]])
							ifTrue: [stopped := true]
							ifFalse: [k := k + 1]]]]].
		"3. ADRP rd, sym + ADD rd, rd, sym@PAGEOFF + [0..2 pure insts not touching rd] + LDR/STR rt, [rd, #0] -> ADRP + [intervening] + LDR/STR @PAGEOFF"
		(fused not and: [third notNil and: [cur op == #adrp and: [next op == #addLo]]]) ifTrue: [
			| rd sym |
			rd := cur defs first physReg.
			sym := cur aux.
			(next defs first physReg = rd and: [next uses first physReg = rd and: [next aux = sym]]) ifTrue: [
				| k maxK stopped |
				k := i + 2.
				maxK := (i + 4) min: n.
				stopped := false.
				[k <= maxK and: [fused not and: [stopped not]]] whileTrue: [
					| cand |
					cand := insts at: k.
					((cand op == #ldrImm or: [cand op == #strImm]) and: [cand imm = 0 and: [
						(sym beginsWith: 'L_.str.') not or: [(LTCType byteSize: cand aux) = 1]]])
						ifTrue: [
							cand op == #ldrImm
								ifTrue: [
									| rtV |
									rtV := cand defs first.
									(cand uses first physReg = rd and: [
										(rtV isGPR and: [rtV physReg = rd]) or: [self isGPR: rd deadAfterIndex: k in: insts liveOut: outMask]])
										ifTrue: [
											out add: cur.
											i + 2 to: k - 1 do: [:mi | out add: (insts at: mi)].
											out add: (LTCMInst op: #ldrPageoff defs: cand defs uses: cand uses imm: sym aux: cand aux).
											fused := true.
											i := k + 1]]
								ifFalse: [
									| rtV |
									rtV := cand uses first.
									((cand uses at: 2) physReg = rd and: [
										(rtV isGPR not or: [rtV physReg ~= rd]) and: [self isGPR: rd deadAfterIndex: k in: insts liveOut: outMask]])
										ifTrue: [
											out add: cur.
											i + 2 to: k - 1 do: [:mi | out add: (insts at: mi)].
											out add: (LTCMInst op: #strPageoff defs: #() uses: cand uses imm: sym aux: cand aux).
											fused := true.
											i := k + 1]]].
					fused ifFalse: [
						(cand isBranch or: [cand op == #bl or: [cand op == #blr or: [
							(cand uses anySatisfy: [:u | u isGPR and: [u physReg = rd]]) or: [
								cand defs anySatisfy: [:d | d isGPR and: [d physReg = rd]]]]]])
							ifTrue: [stopped := true]
							ifFalse: [k := k + 1]]]]].
		"4. 2-inst post-index load fusion: ldrImm rt, [rn, #0] + addImm/subImm rn, rn, #delta -> ldrPost rt, [rn], #delta"
		(fused not and: [next notNil and: [cur op == #ldrImm and: [cur imm = 0 and: [
			(next op == #addImm or: [next op == #subImm]) and: [(next aux at: 1) == #x and: [(next aux at: 2) = 0]]]]]]) ifTrue: [
			| rtV rn delta |
			rtV := cur defs first.
			rn := cur uses first physReg.
			delta := next op == #addImm ifTrue: [next imm] ifFalse: [next imm negated].
			(rn < 31 and: [(rtV isGPR not or: [rtV physReg ~= rn]) and: [next defs first physReg = rn and: [next uses first physReg = rn and: [delta >= -256 and: [delta <= 255]]]]]) ifTrue: [
				out add: (LTCMInst op: #ldrPost defs: {rtV. cur uses first} uses: {cur uses first} imm: delta aux: cur aux).
				fused := true.
				i := i + 2]].
		"5. 2-inst pre-index store fusion: addImm/subImm rn, rn, #delta + strImm rt, [rn, #0] -> strPre rt, [rn, #delta]"
		(fused not and: [next notNil and: [(cur op == #addImm or: [cur op == #subImm]) and: [
			(cur aux at: 1) == #x and: [(cur aux at: 2) = 0 and: [next op == #strImm and: [next imm = 0]]]]]]) ifTrue: [
			| rn rtV delta |
			rn := cur defs first physReg.
			rtV := next uses first.
			delta := cur op == #addImm ifTrue: [cur imm] ifFalse: [cur imm negated].
			(rn < 31 and: [cur uses first physReg = rn and: [next uses second physReg = rn and: [(rtV isGPR not or: [rtV physReg ~= rn]) and: [delta >= -256 and: [delta <= 255]]]]]) ifTrue: [
				out add: (LTCMInst op: #strPre defs: {cur defs first} uses: {rtV. cur defs first} imm: delta aux: next aux).
				fused := true.
				i := i + 2]].
		"5b. 2-inst pre-index store fusion: strImm/stur rt, [rn, #delta] + addImm/subImm rn, rn, #delta -> strPre rt, [rn, #delta]"
		(fused not and: [next notNil and: [(cur op == #strImm or: [cur op == #stur]) and: [
			(next op == #addImm or: [next op == #subImm]) and: [(next aux at: 1) == #x and: [(next aux at: 2) = 0]]]]]) ifTrue: [
			| rn rtV delta |
			rn := (cur uses at: 2) physReg.
			rtV := cur uses first.
			delta := next op == #addImm ifTrue: [next imm] ifFalse: [next imm negated].
			(rn < 31 and: [delta = cur imm and: [delta ~= 0 and: [delta >= -256 and: [delta <= 255 and: [
				next defs first physReg = rn and: [next uses first physReg = rn and: [rtV isGPR not or: [rtV physReg ~= rn]]]]]]]]) ifTrue: [
				out add: (LTCMInst op: #strPre defs: {next defs first} uses: {rtV. next defs first} imm: delta aux: cur aux).
				fused := true.
				i := i + 2]].
		"5c. 2-inst post-index store fusion: strImm rt, [rn, #0] + addImm/subImm rn, rn, #delta -> strPost rt, [rn], #delta"
		(fused not and: [next notNil and: [cur op == #strImm and: [cur imm = 0 and: [
			(next op == #addImm or: [next op == #subImm]) and: [(next aux at: 1) == #x and: [(next aux at: 2) = 0]]]]]]) ifTrue: [
			| rn rtV delta |
			rn := (cur uses at: 2) physReg.
			rtV := cur uses first.
			delta := next op == #addImm ifTrue: [next imm] ifFalse: [next imm negated].
			(rn < 31 and: [delta ~= 0 and: [delta >= -256 and: [delta <= 255 and: [
				next defs first physReg = rn and: [next uses first physReg = rn and: [rtV isGPR not or: [rtV physReg ~= rn]]]]]]]) ifTrue: [
				out add: (LTCMInst op: #strPost defs: {next defs first} uses: {rtV. next defs first} imm: delta aux: cur aux).
				fused := true.
				i := i + 2]].
		"6. Drop redundant uxtb/uxth/mov-w immediately after an op that already zero-extended the same register."
		(fused not and: [out notEmpty]) ifTrue: [
			| prev |
			prev := out last.
			(cur op == #uxtb and: [cur defs first physReg = cur uses first physReg and: [
				(#(#ldrImm #ldur #ldrPost #ldrIdx #ldrPageoff) includes: prev op) and: [
					(prev aux == #u8 or: [prev aux == #bool or: [prev aux isArray and: [prev aux first == #u8 or: [prev aux first == #bool]]]]) and: [
						prev defs first physReg = cur defs first physReg]]]]) ifTrue: [
				fused := true.
				i := i + 1].
			(fused not and: [cur op == #uxth and: [cur defs first physReg = cur uses first physReg and: [
				(#(#ldrImm #ldur #ldrPost #ldrIdx #ldrPageoff) includes: prev op) and: [
					(prev aux == #u16 or: [prev aux isArray and: [prev aux first == #u16]]) and: [
						prev defs first physReg = cur defs first physReg]]]]]) ifTrue: [
				fused := true.
				i := i + 1].
			(fused not and: [cur op == #mov and: [cur aux == #w and: [cur defs first physReg = cur uses first physReg]]]) ifTrue: [
				(self writes32BitGPR: prev) = cur defs first physReg
					ifTrue: [
						fused := true.
						i := i + 1]
					ifFalse: [
						"Narrow 64-bit load followed immediately by mov wD, wD into 32-bit unsigned load."
						((#(#ldrImm #ldur #ldrPageoff) includes: prev op) and: [
							(#(#u64 #i64 #ptr) includes: prev aux) and: [
							prev defs first physReg = cur defs first physReg and: [
							prev op ~~ #ldrImm or: [prev imm >= 0 and: [prev imm \\ 4 = 0 and: [prev imm // 4 <= 4095]]]]]]) ifTrue: [
							prev aux: #u32.
							fused := true.
							i := i + 1]]].
			"Fuse subword/word load + sxtb/sxth/sxtw (#w or #x) into LDRSB/LDRSH/LDRSW."
			(fused not and: [(#(#sxtb #sxth #sxtw) includes: cur op) and: [cur defs first physReg = cur uses first physReg]]) ifTrue: [
				| is64Ext prevType newType matched |
				is64Ext := cur aux == #x.
				((#(#ldrImm #ldur #ldrPost #ldrPageoff #ldrIdx) includes: prev op) and: [
					prev defs first physReg = cur defs first physReg]) ifTrue: [
					prevType := prev op == #ldrIdx ifTrue: [prev aux at: 1] ifFalse: [prev aux].
					matched := false.
					newType := nil.
					(cur op == #sxtb and: [#(#u8 #i8 #bool) includes: prevType]) ifTrue: [
						matched := true.
						newType := is64Ext ifTrue: [#i8s64] ifFalse: [#i8]].
					(cur op == #sxth and: [#(#u16 #i16) includes: prevType]) ifTrue: [
						matched := true.
						newType := is64Ext ifTrue: [#i16s64] ifFalse: [#i16]].
					(cur op == #sxtw and: [is64Ext and: [#(#u32 #i32) includes: prevType]]) ifTrue: [
						matched := true.
						newType := #i32s64].
					matched ifTrue: [
						prev op == #ldrIdx
							ifTrue: [prev aux: {newType. prev aux at: 2}]
							ifFalse: [prev aux: newType].
						fused := true.
						i := i + 1]]]].
		fused ifFalse: [
			out add: cur.
			i := i + 1]].
	^out
!
isMemLoadOp: op
	^#(#ldrImm #ldur #ldrIdx #ldrPost #ldrPageoff #ldpImm #ldrGotLo #ldar) includes: op
!
isMemStoreOp: op
	^#(#strImm #stur #strIdx #strPre #strPost #strPageoff #stpImm #stlr #atomicXchgLoop #fillWords) includes: op
!
isBarrierOrControlOp: inst
	^inst isBranch or: [#(#bl #blr #ret #brk #dmb #atomicXchgLoop #fillWords #mrsCntvct) includes: inst op]
!
peepholePairMemOps: insts
	"Windowed (up to 8 instructions) hazard-checked load/store pair fusion -> ldpImm / stpImm.
	 Loads hoist partner up to cur; stores sink cur down to partner."
	| n arr i out |
	n := insts size.
	n < 2 ifTrue: [^insts].
	arr := insts asArray.
	i := 1.
	[i < n] whileTrue: [
		| cur |
		cur := arr at: i.
		cur notNil ifTrue: [
			cur op == #ldrImm ifTrue: [
				| rn rt1 |
				rn := cur uses first physReg.
				rt1 := cur defs first physReg.
				rt1 ~= rn ifTrue: [
					| k maxK stopped |
					k := i + 1.
					maxK := (i + 8) min: n.
					stopped := false.
					[k <= maxK and: [stopped not]] whileTrue: [
						| cand |
						cand := arr at: k.
						cand notNil ifTrue: [
							cand op == #ldrImm ifTrue: [
								| pair |
								pair := self tryFuseMemPair: cur with: cand.
								pair notNil ifTrue: [
									| rt2 hazard |
									rt2 := cand defs first physReg.
									hazard := k > (i + 1) and: [rt2 = rn].
									hazard ifFalse: [
										i + 1 to: k - 1 do: [:m |
											| mi |
											hazard ifFalse: [
												mi := arr at: m.
												mi notNil ifTrue: [
													((mi uses anySatisfy: [:u | u physReg = rt2]) or: [
														mi defs anySatisfy: [:d | d physReg = rt2]]) ifTrue: [
														hazard := true]]]]].
									hazard ifFalse: [
										arr at: i put: pair.
										arr at: k put: nil.
										stopped := true]]].
							stopped ifFalse: [
								((self isBarrierOrControlOp: cand) or: [
									(self isMemStoreOp: cand op) or: [
									cand defs anySatisfy: [:d | d physReg = rn]]]) ifTrue: [
									stopped := true]]].
						k := k + 1]]].
			cur op == #strImm ifTrue: [
				| rv1 rn o1 sz1 k maxK stopped |
				rv1 := cur uses first physReg.
				rn := (cur uses at: 2) physReg.
				o1 := cur imm.
				sz1 := (#(#u32 #i32) includes: cur aux) ifTrue: [4] ifFalse: [8].
				k := i + 1.
				maxK := (i + 8) min: n.
				stopped := false.
				[k <= maxK and: [stopped not]] whileTrue: [
					| cand |
					cand := arr at: k.
					cand notNil ifTrue: [
						cand op == #strImm ifTrue: [
							| pair |
							pair := self tryFuseMemPair: cur with: cand.
							pair notNil ifTrue: [
								arr at: k put: pair.
								arr at: i put: nil.
								stopped := true]].
						stopped ifFalse: [
							((self isBarrierOrControlOp: cand) or: [
								(self isMemLoadOp: cand op) or: [
								(cand defs anySatisfy: [:d | d physReg = rn or: [rv1 ~= 31 and: [d physReg = rv1]]]) or: [
								(self isMemStoreOp: cand op) and: [
									(cand op == #strImm and: [(cand uses at: 2) physReg = rn and: [
										| o2 sz2 |
										o2 := cand imm.
										sz2 := LTCType byteSize: cand aux.
										(o1 + sz1 <= o2) or: [o2 + sz2 <= o1]]]) not]]]]) ifTrue: [
								stopped := true]]].
					k := k + 1]]].
		i := i + 1].
	out := OrderedCollection new: n.
	1 to: n do: [:j |
		| e |
		e := arr at: j.
		e notNil ifTrue: [out add: e]].
	^out
!
tryFuseMemPair: cur with: next
	"Fuse adjacent-offset 64-bit GPR, 32-bit GPR, or f64 loads/stores (ascending or descending) into ldpImm / stpImm."
	| is64 is32 isF64 step maxOff mask auxSym base1 base2 o1 o2 |
	is64 := (#(#u64 #i64 #ptr) includes: cur aux) and: [#(#u64 #i64 #ptr) includes: next aux].
	is32 := is64 not and: [(#(#u32 #i32) includes: cur aux) and: [#(#u32 #i32) includes: next aux]].
	isF64 := is64 not and: [is32 not and: [cur aux == #f64 and: [next aux == #f64]]].
	(is64 or: [is32 or: [isF64]]) ifFalse: [^nil].
	step := is32 ifTrue: [4] ifFalse: [8].
	maxOff := is32 ifTrue: [252] ifFalse: [504].
	mask := step - 1.
	auxSym := isF64 ifTrue: [#d] ifFalse: [is64 ifTrue: [#x] ifFalse: [#w]].
	o1 := cur imm.
	o2 := next imm.
	cur op == #strImm ifTrue: [
		base1 := cur uses at: 2.
		base2 := next uses at: 2.
		base1 physReg = base2 physReg ifFalse: [^nil].
		(o2 = (o1 + step) and: [o1 >= 0 and: [o1 <= maxOff and: [(o1 bitAnd: mask) = 0]]]) ifTrue: [
			^LTCMInst op: #stpImm defs: #() uses: {cur uses first. next uses first. base1} imm: o1 aux: auxSym].
		(o1 = (o2 + step) and: [o2 >= 0 and: [o2 <= maxOff and: [(o2 bitAnd: mask) = 0]]]) ifTrue: [
			^LTCMInst op: #stpImm defs: #() uses: {next uses first. cur uses first. base1} imm: o2 aux: auxSym].
		^nil].
	"ldrImm"
	base1 := cur uses first.
	base2 := next uses first.
	base1 physReg = base2 physReg ifFalse: [^nil].
	(o2 = (o1 + step) and: [o1 >= 0 and: [o1 <= maxOff and: [(o1 bitAnd: mask) = 0]]]) ifTrue: [
		| rt1 rt2 rn |
		rt1 := cur defs first physReg.
		rt2 := next defs first physReg.
		rn := base1 physReg.
		(rt1 ~= rt2 and: [rt1 ~= rn and: [isF64 or: [rt1 < 31 and: [rt2 < 31]]]]) ifTrue: [
			^LTCMInst op: #ldpImm defs: {cur defs first. next defs first} uses: {base1} imm: o1 aux: auxSym]].
	(o1 = (o2 + step) and: [o2 >= 0 and: [o2 <= maxOff and: [(o2 bitAnd: mask) = 0]]]) ifTrue: [
		| rt1 rt2 rn |
		rt1 := cur defs first physReg.
		rt2 := next defs first physReg.
		rn := base1 physReg.
		(rt1 ~= rt2 and: [rt1 ~= rn and: [isF64 or: [rt1 < 31 and: [rt2 < 31]]]]) ifTrue: [
			^LTCMInst op: #ldpImm defs: {next defs first. cur defs first} uses: {base1} imm: o2 aux: auxSym]].
	^nil
!
threadEmptyBranchBlocks
	"Redirect branches and jump tables past empty unconditional-branch trampoline blocks, then drop unreachable trampolines."
	| trampolines resolve kept n |
	blocks size <= 1 ifTrue: [^self].
	trampolines := IdentityDictionary new.
	blocks do: [:blk |
		(blk instructions size = 1 and: [blk instructions first op == #b and: [blk instructions first aux ~~ blk]]) ifTrue: [
			trampolines at: blk put: blk instructions first aux]].
	trampolines isEmpty ifTrue: [^self].
	resolve := [:startBlk |
		| cur seen steps |
		cur := startBlk.
		seen := IdentitySet new.
		steps := 0.
		[steps < 32 and: [(trampolines includesKey: cur) and: [(seen includes: cur) not]]] whileTrue: [
			seen add: cur.
			cur := trampolines at: cur.
			steps := steps + 1].
		cur].
	"Rewrite all branch targets."
	blocks do: [:blk |
		blk instructions do: [:inst |
			| op |
			op := inst op.
			(#(#b #bcond #cbz #cbnz #tbz #tbnz) includes: op) ifTrue: [
				(trampolines includesKey: inst aux) ifTrue: [
					inst aux: (resolve value: inst aux)]]]].
	"Rewrite jump table targets (stored as IR blocks whose mBlock maps to machine blocks - jumpTables hold machine blocks)."
	mFn irFunction jumpTables do: [:jt |
		| tbs |
		tbs := jt targetBlocks.
		1 to: tbs size do: [:ti |
			| tb |
			tb := tbs at: ti.
			(trampolines includesKey: tb) ifTrue: [
				tbs at: ti put: (resolve value: tb)]]].
	"Drop non-entry trampoline blocks that cannot be fallen through into."
	kept := OrderedCollection new: blocks size.
	kept add: blocks first.
	2 to: blocks size do: [:bi |
		| blk prevInsts prevEndsUncond |
		blk := blocks at: bi.
		(trampolines includesKey: blk)
			ifTrue: [
				prevInsts := kept last instructions.
				prevEndsUncond := prevInsts notEmpty and: [#(#b #ret #br) includes: prevInsts last op].
				prevEndsUncond ifFalse: [kept add: blk]]
			ifFalse: [kept add: blk]].
	blocks := kept.
	mFn blocks: kept.
	"Strip any newly exposed trailing fallthrough B to nextBlk."
	n := blocks size.
	1 to: n - 1 do: [:bi |
		| insts nextBlk |
		insts := (blocks at: bi) instructions.
		nextBlk := blocks at: bi + 1.
		(insts notEmpty and: [insts last op == #b and: [insts last aux == nextBlk]]) ifTrue: [
			insts removeLast]]
!
invertCondSym: cc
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
isGPR: reg deadAfterIndex: idx in: insts liveOut: outMask
	"Return true if physical GPR reg is definitely overwritten/clobbered before any read, or not live out of block."
	| n |
	n := insts size.
	idx + 1 to: n do: [:j |
		| ni nop |
		ni := insts at: j.
		ni notNil ifTrue: [
			nop := ni op.
			(nop == #bl and: [reg <= 7]) ifTrue: [^false].
			(nop == #blr and: [reg <= 7 or: [ni aux physReg = reg]]) ifTrue: [^false].
			(nop == #ret and: [reg = 0]) ifTrue: [^false].
			ni uses do: [:u |
				(u isGPR and: [u physReg = reg]) ifTrue: [^false]].
			ni defs do: [:d |
				(d isGPR and: [d physReg = reg]) ifTrue: [^true]].
			((nop == #bl or: [nop == #blr or: [nop == #ret]]) and: [reg <= 18]) ifTrue: [^true]]].
	^((outMask bitShift: reg negated) bitAnd: 1) = 0
!
writes32BitGPR: inst
	"If inst writes a 32-bit W register (zero-extending upper 32 bits), return its physReg, else nil."
	| op d t |
	inst defs size = 1 ifFalse: [^nil].
	d := inst defs first.
	d isGPR ifFalse: [^nil].
	op := inst op.
	(op == #cset or: [op == #uxtb or: [op == #uxth]]) ifTrue: [^d physReg].
	(#(#ldrImm #ldur #ldrPost #ldrPageoff) includes: op) ifTrue: [
		t := inst aux.
		(t == #u8 or: [t == #bool or: [t == #u16 or: [t == #u32 or: [t == #i32]]]]) ifTrue: [^d physReg].
		^nil].
	op == #ldrIdx ifTrue: [
		t := inst aux at: 1.
		(t == #u8 or: [t == #bool or: [t == #u16 or: [t == #u32 or: [t == #i32]]]]) ifTrue: [^d physReg].
		^nil].
	(#(#movz #movn #addImm #subImm) includes: op) ifTrue: [
		^(inst aux at: 1) == #w ifTrue: [d physReg] ifFalse: [nil]].
	(#(#fcvtzs #fcvtzu) includes: op) ifTrue: [
		^(inst aux at: 1) == #w ifTrue: [d physReg] ifFalse: [nil]].
	(#(#mov #add #sub #addShift #subShift #mul #sdiv #udiv #and #orr #orrShift #orn #eor #andImm #andsImm #orrImm #eorImm #lslImm #lsrImm #asrImm #rorImm #ubfx #lslv #lsrv #asrv #madd #msub #csel #rbit #clz #rev16) includes: op) ifTrue: [
		^inst aux == #w ifTrue: [d physReg] ifFalse: [nil]].
	^nil
!
layoutAndRelaxBranches
	"Iteratively compute block byte offsets and relax out-of-range TBZ/TBNZ/CBZ/CBNZ/B.cond branches."
	| changed totalBytes |
	changed := true.
	[changed] whileTrue: [
		changed := false.
		totalBytes := 0.
		blocks do: [:blk |
			blk codeOffset: totalBytes.
			blk instructions do: [:inst |
				totalBytes := totalBytes + ((self wordCountOf: inst) * 4)]].
		blocks do: [:blk |
			| curOff |
			curOff := blk codeOffset.
			blk instructions do: [:inst |
				| op |
				op := inst op.
				(op == #tbz or: [op == #tbnz]) ifTrue: [
					| dist |
					dist := (inst aux codeOffset - curOff) // 4.
					(dist < -8000 or: [dist > 8000]) ifTrue: [
						inst op: (op == #tbz ifTrue: [#tbzLong] ifFalse: [#tbnzLong]).
						changed := true]].
				(op == #cbz or: [op == #cbnz or: [op == #bcond]]) ifTrue: [
					| dist |
					dist := (inst aux codeOffset - curOff) // 4.
					(dist < -260000 or: [dist > 260000]) ifTrue: [
						inst op: (op == #cbz ifTrue: [#cbzLong] ifFalse: [op == #cbnz ifTrue: [#cbnzLong] ifFalse: [#bcondLong]]).
						changed := true]].
				curOff := curOff + ((self wordCountOf: inst) * 4)]]].
	^totalBytes // 4
!
wordCountOf: inst
	| op |
	op := inst op.
	op == #fillWords ifTrue: [^21].
	(op == #tbzLong or: [op == #tbnzLong or: [op == #cbzLong or: [op == #cbnzLong or: [op == #bcondLong]]]]) ifTrue: [^2].
	^1
! !

!LTCArm64Encoder methodsFor: 'emitting words'!
emitWord: aUint32
	words uint32At: (wordPos * 4) + 1 put: (aUint32 bitAnd: 16rFFFFFFFF).
	wordPos := wordPos + 1
!
curByteOffset
	^wordPos * 4
!
addReloc: relocKind symbol: symName
	relocs add: {wordPos * 4. symName. relocKind}
!
sfOf: wSym
	^wSym == #x ifTrue: [1] ifFalse: [0]
!
gprNum: aVReg
	^aVReg physReg
!
fprNum: aVReg
	^aVReg physReg - 32
!
condCode: condSym
	condSym == #eq ifTrue: [^0].
	condSym == #ne ifTrue: [^1].
	condSym == #hs ifTrue: [^2].
	condSym == #lo ifTrue: [^3].
	condSym == #mi ifTrue: [^4].
	condSym == #pl ifTrue: [^5].
	condSym == #vs ifTrue: [^6].
	condSym == #vc ifTrue: [^7].
	condSym == #hi ifTrue: [^8].
	condSym == #ls ifTrue: [^9].
	condSym == #ge ifTrue: [^10].
	condSym == #lt ifTrue: [^11].
	condSym == #gt ifTrue: [^12].
	condSym == #le ifTrue: [^13].
	self error: 'unknown ARM64 condition code: ' , condSym asString
! !

!LTCArm64Encoder methodsFor: 'encoding instructions'!
encodeInst: inst
	| op |
	op := inst op.
	"Data movement"
	op == #mov ifTrue: [
		| sf rd rm |
		sf := self sfOf: inst aux.
		rd := self gprNum: inst defs first.
		rm := self gprNum: inst uses first.
		^self emitWord: ((sf bitShift: 31) bitOr: (16r2A0003E0 bitOr: ((rm bitShift: 16) bitOr: rd)))].
	op == #movz ifTrue: [
		| sf hw rd |
		sf := self sfOf: (inst aux at: 1).
		hw := (inst aux at: 2) // 16.
		rd := self gprNum: inst defs first.
		^self emitWord: ((sf bitShift: 31) bitOr: (16r52800000 bitOr: ((hw bitShift: 21) bitOr: (((inst imm bitAnd: 16rFFFF) bitShift: 5) bitOr: rd))))].
	op == #movn ifTrue: [
		| sf hw rd |
		sf := self sfOf: (inst aux at: 1).
		hw := (inst aux at: 2) // 16.
		rd := self gprNum: inst defs first.
		^self emitWord: ((sf bitShift: 31) bitOr: (16r12800000 bitOr: ((hw bitShift: 21) bitOr: (((inst imm bitAnd: 16rFFFF) bitShift: 5) bitOr: rd))))].
	op == #movk ifTrue: [
		| sf hw rd |
		sf := self sfOf: (inst aux at: 1).
		hw := (inst aux at: 2) // 16.
		rd := self gprNum: inst defs first.
		^self emitWord: ((sf bitShift: 31) bitOr: (16r72800000 bitOr: ((hw bitShift: 21) bitOr: (((inst imm bitAnd: 16rFFFF) bitShift: 5) bitOr: rd))))].

	"PC-relative & GOT address loading"
	op == #adrp ifTrue: [
		| rd |
		rd := self gprNum: inst defs first.
		self addReloc: #page21 symbol: inst aux.
		^self emitWord: (16r90000000 bitOr: rd)].
	op == #addLo ifTrue: [
		| rd rn |
		rd := self gprNum: inst defs first.
		rn := self gprNum: inst uses first.
		self addReloc: #pageoff12 symbol: inst aux.
		^self emitWord: (16r91000000 bitOr: ((rn bitShift: 5) bitOr: rd))].
	op == #adrpGot ifTrue: [
		| rd |
		rd := self gprNum: inst defs first.
		self addReloc: #gotPage21 symbol: inst aux.
		^self emitWord: (16r90000000 bitOr: rd)].
	op == #ldrGotLo ifTrue: [
		| rd rn |
		rd := self gprNum: inst defs first.
		rn := self gprNum: inst uses first.
		self addReloc: #gotPageoff12 symbol: inst aux.
		^self emitWord: (16rF9400000 bitOr: ((rn bitShift: 5) bitOr: rd))].

	"Immediate arithmetic & compare"
	(#(#addImm #subImm #addsImm #subsImm #cmpImm #cmnImm) includes: op) ifTrue: [
		| sf sh rn rd base |
		sf := self sfOf: (inst aux at: 1).
		sh := (inst aux at: 2) = 12 ifTrue: [1] ifFalse: [0].
		rn := self gprNum: inst uses first.
		rd := (op == #cmpImm or: [op == #cmnImm]) ifTrue: [31] ifFalse: [self gprNum: inst defs first].
		base := op == #addImm ifTrue: [16r11000000] ifFalse: [
			op == #subImm ifTrue: [16r51000000] ifFalse: [
				(op == #addsImm or: [op == #cmnImm]) ifTrue: [16r31000000] ifFalse: [16r71000000]]].
		^self emitWord: ((sf bitShift: 31) bitOr: (base bitOr: ((sh bitShift: 22) bitOr: (((inst imm bitAnd: 16rFFF) bitShift: 10) bitOr: ((rn bitShift: 5) bitOr: rd)))))].
	(op == #addSPReg or: [op == #subSPReg]) ifTrue: [
		| rd rn rm base |
		rd := self gprNum: inst defs first.
		rn := self gprNum: (inst uses at: 1).
		rm := self gprNum: (inst uses at: 2).
		base := op == #addSPReg ifTrue: [16r8B206000] ifFalse: [16rCB206000].
		^self emitWord: (base bitOr: ((rm bitShift: 16) bitOr: ((rn bitShift: 5) bitOr: rd)))].

	"Register arithmetic & logical"
	(#(#add #adds #sub #subs #adc #and #orr #orn #eor) includes: op) ifTrue: [
		| sf rd rn rm base |
		sf := self sfOf: inst aux.
		rd := self gprNum: inst defs first.
		rn := self gprNum: (inst uses at: 1).
		rm := self gprNum: (inst uses at: 2).
		base := op == #add ifTrue: [16r0B000000] ifFalse: [
			op == #adds ifTrue: [16r2B000000] ifFalse: [
				op == #sub ifTrue: [16r4B000000] ifFalse: [
					op == #subs ifTrue: [16r6B000000] ifFalse: [
						op == #adc ifTrue: [16r1A000000] ifFalse: [
							op == #and ifTrue: [16r0A000000] ifFalse: [
								op == #orr ifTrue: [16r2A000000] ifFalse: [
									op == #orn ifTrue: [16r2A200000] ifFalse: [16r4A000000]]]]]]]].
		^self emitWord: ((sf bitShift: 31) bitOr: (base bitOr: ((rm bitShift: 16) bitOr: ((rn bitShift: 5) bitOr: rd))))].
	(op == #addShift or: [op == #subShift or: [op == #orrShift]]) ifTrue: [
		| sf rd rn rm base |
		sf := self sfOf: inst aux.
		rd := self gprNum: inst defs first.
		rn := self gprNum: (inst uses at: 1).
		rm := self gprNum: (inst uses at: 2).
		base := op == #addShift ifTrue: [16r0B000000] ifFalse: [
			op == #subShift ifTrue: [16r4B000000] ifFalse: [16r2A000000]].
		^self emitWord: ((sf bitShift: 31) bitOr: (base bitOr: ((rm bitShift: 16) bitOr: (((inst imm bitAnd: 63) bitShift: 10) bitOr: ((rn bitShift: 5) bitOr: rd)))))].
	(op == #addExt or: [op == #subExt]) ifTrue: [
		| rd rn rm optBits sh base |
		rd := self gprNum: inst defs first.
		rn := self gprNum: (inst uses at: 1).
		rm := self gprNum: (inst uses at: 2).
		optBits := inst aux == #uxtw ifTrue: [2] ifFalse: [6].
		sh := inst imm bitAnd: 7.
		base := op == #addExt ifTrue: [16r8B200000] ifFalse: [16rCB200000].
		^self emitWord: (base bitOr: ((rm bitShift: 16) bitOr: ((optBits bitShift: 13) bitOr: ((sh bitShift: 10) bitOr: ((rn bitShift: 5) bitOr: rd)))))].
	op == #cmp ifTrue: [
		| sf rn rm |
		sf := self sfOf: inst aux.
		rn := self gprNum: (inst uses at: 1).
		rm := self gprNum: (inst uses at: 2).
		^self emitWord: ((sf bitShift: 31) bitOr: (16r6B00001F bitOr: ((rm bitShift: 16) bitOr: (rn bitShift: 5))))].
	op == #cmpAsr63 ifTrue: [
		| rn rm |
		rn := self gprNum: (inst uses at: 1).
		rm := self gprNum: (inst uses at: 2).
		^self emitWord: (16rEB80FC1F bitOr: ((rm bitShift: 16) bitOr: (rn bitShift: 5)))].

	"Logical immediate & TST immediate"
	(#(#andImm #andsImm #orrImm #eorImm #tstImm) includes: op) ifTrue: [
		| sf enc nBit immr imms rn rd base |
		sf := self sfOf: inst aux.
		enc := inst imm.
		nBit := enc at: 1.
		immr := enc at: 2.
		imms := enc at: 3.
		rn := self gprNum: inst uses first.
		rd := op == #tstImm ifTrue: [31] ifFalse: [self gprNum: inst defs first].
		base := op == #andImm ifTrue: [16r12000000] ifFalse: [
			op == #orrImm ifTrue: [16r32000000] ifFalse: [
				op == #eorImm ifTrue: [16r52000000] ifFalse: [16r72000000]]].
		^self emitWord: ((sf bitShift: 31) bitOr: (base bitOr: ((nBit bitShift: 22) bitOr: ((immr bitShift: 16) bitOr: ((imms bitShift: 10) bitOr: ((rn bitShift: 5) bitOr: rd))))))].

	"Immediate shifts & extensions"
	op == #lslImm ifTrue: [
		| is64 s rd rn immr imms base |
		is64 := inst aux == #x.
		s := inst imm.
		rd := self gprNum: inst defs first.
		rn := self gprNum: inst uses first.
		s = 0 ifTrue: [
			^self emitWord: (((is64 ifTrue: [1] ifFalse: [0]) bitShift: 31) bitOr: (16r2A0003E0 bitOr: ((rn bitShift: 16) bitOr: rd)))].
		is64
			ifTrue: [immr := (64 - s) bitAnd: 63. imms := 63 - s. base := 16rD3400000]
			ifFalse: [immr := (32 - s) bitAnd: 31. imms := 31 - s. base := 16r53000000].
		^self emitWord: (base bitOr: ((immr bitShift: 16) bitOr: ((imms bitShift: 10) bitOr: ((rn bitShift: 5) bitOr: rd))))].
	op == #lsrImm ifTrue: [
		| is64 s rd rn base |
		is64 := inst aux == #x.
		s := inst imm.
		rd := self gprNum: inst defs first.
		rn := self gprNum: inst uses first.
		base := is64 ifTrue: [16rD340FC00] ifFalse: [16r53007C00].
		^self emitWord: (base bitOr: ((s bitShift: 16) bitOr: ((rn bitShift: 5) bitOr: rd)))].
	op == #asrImm ifTrue: [
		| is64 s rd rn base |
		is64 := inst aux == #x.
		s := inst imm.
		rd := self gprNum: inst defs first.
		rn := self gprNum: inst uses first.
		base := is64 ifTrue: [16r9340FC00] ifFalse: [16r13007C00].
		^self emitWord: (base bitOr: ((s bitShift: 16) bitOr: ((rn bitShift: 5) bitOr: rd)))].
	op == #rorImm ifTrue: [
		| is64 s rd rn base |
		is64 := inst aux == #x.
		s := inst imm bitAnd: (is64 ifTrue: [63] ifFalse: [31]).
		rd := self gprNum: inst defs first.
		rn := self gprNum: inst uses first.
		base := is64 ifTrue: [16r93C00000] ifFalse: [16r13800000].
		^self emitWord: (base bitOr: ((rn bitShift: 16) bitOr: ((s bitShift: 10) bitOr: ((rn bitShift: 5) bitOr: rd))))].
	op == #ubfx ifTrue: [
		| is64 immr imms rd rn base |
		is64 := inst aux == #x.
		immr := inst imm at: 1.
		imms := inst imm at: 2.
		rd := self gprNum: inst defs first.
		rn := self gprNum: inst uses first.
		base := is64 ifTrue: [16rD3400000] ifFalse: [16r53000000].
		^self emitWord: (base bitOr: ((immr bitShift: 16) bitOr: ((imms bitShift: 10) bitOr: ((rn bitShift: 5) bitOr: rd))))].
	(#(#uxtb #uxth #sxtb #sxth #sxtw) includes: op) ifTrue: [
		| rd rn base |
		rd := self gprNum: inst defs first.
		rn := self gprNum: inst uses first.
		base := op == #uxtb ifTrue: [16r53001C00] ifFalse: [
			op == #uxth ifTrue: [16r53003C00] ifFalse: [
				op == #sxtw ifTrue: [16r93407C00] ifFalse: [
					op == #sxtb
						ifTrue: [inst aux == #x ifTrue: [16r93401C00] ifFalse: [16r13001C00]]
						ifFalse: [inst aux == #x ifTrue: [16r93403C00] ifFalse: [16r13003C00]]]]].
		^self emitWord: (base bitOr: ((rn bitShift: 5) bitOr: rd))].

	"Variable shifts, multiply, divide, bit ops"
	(#(#lslv #lsrv #asrv #mul #udiv #sdiv #smulh #umulh) includes: op) ifTrue: [
		| sf rd rn rm base |
		sf := self sfOf: inst aux.
		rd := self gprNum: inst defs first.
		rn := self gprNum: (inst uses at: 1).
		rm := self gprNum: (inst uses at: 2).
		base := op == #lslv ifTrue: [16r1AC02000] ifFalse: [
			op == #lsrv ifTrue: [16r1AC02400] ifFalse: [
				op == #asrv ifTrue: [16r1AC02800] ifFalse: [
					op == #mul ifTrue: [16r1B007C00] ifFalse: [
						op == #udiv ifTrue: [16r1AC00800] ifFalse: [
							op == #sdiv ifTrue: [16r1AC00C00] ifFalse: [
								op == #smulh ifTrue: [16r9B407C00] ifFalse: [16r9BC07C00]]]]]]].
		(op == #smulh or: [op == #umulh]) ifTrue: [sf := 0].
		^self emitWord: ((sf bitShift: 31) bitOr: (base bitOr: ((rm bitShift: 16) bitOr: ((rn bitShift: 5) bitOr: rd))))].
	(op == #madd or: [op == #msub]) ifTrue: [
		| sf rd rn rm ra base |
		sf := self sfOf: inst aux.
		rd := self gprNum: inst defs first.
		rn := self gprNum: (inst uses at: 1).
		rm := self gprNum: (inst uses at: 2).
		ra := self gprNum: (inst uses at: 3).
		base := op == #madd ifTrue: [16r1B000000] ifFalse: [16r1B008000].
		^self emitWord: ((sf bitShift: 31) bitOr: (base bitOr: ((rm bitShift: 16) bitOr: ((ra bitShift: 10) bitOr: ((rn bitShift: 5) bitOr: rd)))))].
	(#(#rbit #clz #rev16) includes: op) ifTrue: [
		| sf rd rn base |
		sf := self sfOf: inst aux.
		rd := self gprNum: inst defs first.
		rn := self gprNum: inst uses first.
		base := op == #rbit ifTrue: [16r5AC00000] ifFalse: [op == #clz ifTrue: [16r5AC01000] ifFalse: [16r5AC00400]].
		^self emitWord: ((sf bitShift: 31) bitOr: (base bitOr: ((rn bitShift: 5) bitOr: rd)))].

	"Conditional select & set"
	op == #csel ifTrue: [
		| sf rd rn rm cc |
		sf := self sfOf: inst aux.
		rd := self gprNum: inst defs first.
		rn := self gprNum: (inst uses at: 1).
		rm := self gprNum: (inst uses at: 2).
		cc := self condCode: inst imm.
		^self emitWord: ((sf bitShift: 31) bitOr: (16r1A800000 bitOr: ((rm bitShift: 16) bitOr: ((cc bitShift: 12) bitOr: ((rn bitShift: 5) bitOr: rd)))))].
	op == #cset ifTrue: [
		| sf rd cc |
		sf := self sfOf: inst aux.
		rd := self gprNum: inst defs first.
		cc := (self condCode: inst imm) bitXor: 1.
		^self emitWord: ((sf bitShift: 31) bitOr: (16r1A9F07E0 bitOr: ((cc bitShift: 12) bitOr: rd)))].

	"Memory loads & stores"
	(op == #ldrImm or: [op == #strImm or: [op == #ldur or: [op == #stur or: [op == #ldrPost or: [op == #strPre or: [op == #strPost or: [op == #ldrPageoff or: [op == #strPageoff]]]]]]]]) ifTrue: [
		^self encodeMemImm: inst].
	(op == #ldrIdx or: [op == #strIdx]) ifTrue: [
		^self encodeMemIdx: inst].
	(op == #ldpImm or: [op == #stpImm]) ifTrue: [
		^self encodeMemPair: inst].
	(op == #ldar or: [op == #stlr or: [op == #atomicXchgLoop]]) ifTrue: [
		^self encodeAtomic: inst].
	op == #fillWords ifTrue: [^self encodeFillWords: inst].
	op == #dmb ifTrue: [^self emitWord: 16rD5033BBF].
	op == #mrsCntvct ifTrue: [^self emitWord: (16rD53BE040 bitOr: (self gprNum: inst defs first))].

	"Floating point"
	(#(#fadd #fsub #fmul #fdiv #fmov #fabs #fneg #fsqrt #ftrunc #fcmp #fcvt #fmovToGpr #fmovFromGpr #scvtf #ucvtf #fcvtzs #fcvtzu) includes: op) ifTrue: [
		^self encodeFloat: inst].

	"Control flow"
	^self encodeBranch: inst
!
encodeFillWords: inst
	"Emit 21-word 64-bit word fill: GPR pair/scalar fast path for <8 words (zero NEON domain crossing), NEON stp q31, q31 (64B/iter) for >=8 words."
	| rPtr rCnt rVal |
	rPtr := self gprNum: (inst uses at: 1).
	rCnt := self gprNum: (inst uses at: 2).
	rVal := self gprNum: (inst uses at: 3).
	self emitWord: (16rB40002A0 bitOr: rCnt).       "cbz  rCnt, +21 (done)"
	self emitWord: (16rAA0003EF bitOr: (rVal bitShift: 16)). "mov x15, rVal"
	self emitWord: (16rAA0003F1 bitOr: (rCnt bitShift: 16)). "mov x17, rCnt"
	self emitWord: (16rAA0003F0 bitOr: (rPtr bitShift: 16)). "mov x16, rPtr"
	self emitWord: 16rF100223F.                     "cmp  x17, #8"
	self emitWord: 16r54000123.                     "b.lo +9 (tail)"
	self emitWord: 16r4E080DFF.                     "dup.2d v31, x15"
	self emitWord: 16rD1002231.                     "sub  x17, x17, #8"
	self emitWord: 16rAD007E1F.                     "stp  q31, q31, [x16]"
	self emitWord: 16rAD017E1F.                     "stp  q31, q31, [x16, #32]"
	self emitWord: 16r91010210.                     "add  x16, x16, #64"
	self emitWord: 16rF1002231.                     "subs x17, x17, #8"
	self emitWord: 16r54FFFF82.                     "b.hs -4 (vec)"
	self emitWord: 16rB1002231.                     "adds x17, x17, #8"
	self emitWord: 16r36000051.                     "tbz  w17, #0, +2 (pair)"
	self emitWord: 16rF800860F.                     "str  x15, [x16], #8"
	self emitWord: 16rF1000A31.                     "subs x17, x17, #2"
	self emitWord: 16r54000083.                     "b.lo +4 (done)"
	self emitWord: 16rA8813E0F.                     "stp  x15, x15, [x16], #16"
	self emitWord: 16rF1000A31.                     "subs x17, x17, #2"
	self emitWord: 16r54FFFFC2                      "b.hs -2 (pairloop)"
!
memBaseOpForType: t isLoad: isLoad
	t == #u8 ifTrue: [^isLoad ifTrue: [16r39400000] ifFalse: [16r39000000]].
	t == #bool ifTrue: [^isLoad ifTrue: [16r39400000] ifFalse: [16r39000000]].
	t == #i8 ifTrue: [^isLoad ifTrue: [16r39800000] ifFalse: [16r39000000]].
	t == #i8s64 ifTrue: [^16r39800000].
	t == #u16 ifTrue: [^isLoad ifTrue: [16r79400000] ifFalse: [16r79000000]].
	t == #i16 ifTrue: [^isLoad ifTrue: [16r79800000] ifFalse: [16r79000000]].
	t == #i16s64 ifTrue: [^16r79800000].
	(t == #u32 or: [t == #i32]) ifTrue: [^isLoad ifTrue: [16rB9400000] ifFalse: [16rB9000000]].
	t == #i32s64 ifTrue: [^16rB9800000].
	(t == #u64 or: [t == #i64 or: [t == #ptr]]) ifTrue: [^isLoad ifTrue: [16rF9400000] ifFalse: [16rF9000000]].
	t == #f32 ifTrue: [^isLoad ifTrue: [16rBD400000] ifFalse: [16rBD000000]].
	t == #f64 ifTrue: [^isLoad ifTrue: [16rFD400000] ifFalse: [16rFD000000]].
	self error: 'unknown mem type: ' , t asString
!
encodeMemImm: inst
	| op t isLoad isFPR rt rn baseOp sz |
	op := inst op.
	t := inst aux.
	isLoad := op == #ldrImm or: [op == #ldur or: [op == #ldrPost or: [op == #ldrPageoff]]].
	isFPR := LTCType isFloat: t.
	isLoad
		ifTrue: [
			rt := isFPR ifTrue: [self fprNum: inst defs first] ifFalse: [self gprNum: inst defs first].
			rn := self gprNum: inst uses first]
		ifFalse: [
			rt := isFPR ifTrue: [self fprNum: (inst uses at: 1)] ifFalse: [self gprNum: (inst uses at: 1)].
			rn := self gprNum: (inst uses at: 2)].
	baseOp := self memBaseOpForType: t isLoad: isLoad.
	(op == #ldrPageoff or: [op == #strPageoff]) ifTrue: [
		self addReloc: #pageoff12 symbol: inst imm.
		^self emitWord: (baseOp bitOr: ((rn bitShift: 5) bitOr: rt))].
	(op == #ldrImm or: [op == #strImm]) ifTrue: [
		sz := t == #i8s64 ifTrue: [1] ifFalse: [
			t == #i16s64 ifTrue: [2] ifFalse: [
				t == #i32s64 ifTrue: [4] ifFalse: [LTCType byteSize: t]]].
		^self emitWord: (baseOp bitOr: ((((inst imm // sz) bitAnd: 16rFFF) bitShift: 10) bitOr: ((rn bitShift: 5) bitOr: rt)))].
	(op == #ldur or: [op == #stur]) ifTrue: [
		^self emitWord: ((baseOp - 16r01000000) bitOr: (((inst imm bitAnd: 16r1FF) bitShift: 12) bitOr: ((rn bitShift: 5) bitOr: rt)))].
	(op == #ldrPost or: [op == #strPost]) ifTrue: [
		^self emitWord: ((baseOp - 16r01000000) bitOr: (16r400 bitOr: (((inst imm bitAnd: 16r1FF) bitShift: 12) bitOr: ((rn bitShift: 5) bitOr: rt))))].
	"strPre"
	^self emitWord: ((baseOp - 16r01000000) bitOr: (16rC00 bitOr: (((inst imm bitAnd: 16r1FF) bitShift: 12) bitOr: ((rn bitShift: 5) bitOr: rt))))
!
encodeMemIdx: inst
	| isLoad t extSym isFPR rt rn rm baseOp optBits sBit |
	isLoad := inst op == #ldrIdx.
	t := inst aux at: 1.
	extSym := inst aux at: 2.
	isFPR := LTCType isFloat: t.
	isLoad
		ifTrue: [
			rt := isFPR ifTrue: [self fprNum: inst defs first] ifFalse: [self gprNum: inst defs first].
			rn := self gprNum: (inst uses at: 1).
			rm := self gprNum: (inst uses at: 2)]
		ifFalse: [
			rt := isFPR ifTrue: [self fprNum: (inst uses at: 1)] ifFalse: [self gprNum: (inst uses at: 1)].
			rn := self gprNum: (inst uses at: 2).
			rm := self gprNum: (inst uses at: 3)].
	baseOp := (self memBaseOpForType: t isLoad: isLoad) - 16r01000000.
	optBits := extSym == #lsl ifTrue: [3] ifFalse: [extSym == #uxtw ifTrue: [2] ifFalse: [6]].
	sBit := inst imm > 0 ifTrue: [1] ifFalse: [0].
	^self emitWord: (baseOp bitOr: (16r00200800 bitOr: ((rm bitShift: 16) bitOr: ((optBits bitShift: 13) bitOr: ((sBit bitShift: 12) bitOr: ((rn bitShift: 5) bitOr: rt))))))
!
encodeMemPair: inst
	| isLoad isFPR rt1 rt2 rn baseOp imm7 |
	isLoad := inst op == #ldpImm.
	isFPR := inst aux == #d.
	isLoad
		ifTrue: [
			rt1 := isFPR ifTrue: [self fprNum: (inst defs at: 1)] ifFalse: [self gprNum: (inst defs at: 1)].
			rt2 := isFPR ifTrue: [self fprNum: (inst defs at: 2)] ifFalse: [self gprNum: (inst defs at: 2)].
			rn := self gprNum: inst uses first]
		ifFalse: [
			rt1 := isFPR ifTrue: [self fprNum: (inst uses at: 1)] ifFalse: [self gprNum: (inst uses at: 1)].
			rt2 := isFPR ifTrue: [self fprNum: (inst uses at: 2)] ifFalse: [self gprNum: (inst uses at: 2)].
			rn := self gprNum: (inst uses at: 3)].
	baseOp := isFPR
		ifTrue: [isLoad ifTrue: [16r6D400000] ifFalse: [16r6D000000]]
		ifFalse: [
			inst aux == #w
				ifTrue: [isLoad ifTrue: [16r29400000] ifFalse: [16r29000000]]
				ifFalse: [isLoad ifTrue: [16rA9400000] ifFalse: [16rA9000000]]].
	imm7 := (inst imm // (inst aux == #w ifTrue: [4] ifFalse: [8])) bitAnd: 16r7F.
	^self emitWord: (baseOp bitOr: ((imm7 bitShift: 15) bitOr: ((rt2 bitShift: 10) bitOr: ((rn bitShift: 5) bitOr: rt1))))
!
encodeAtomic: inst
	| op t szBits rt rn rval |
	op := inst op.
	t := inst aux.
	szBits := (LTCType byteSize: t) = 8 ifTrue: [3] ifFalse: [
		(LTCType byteSize: t) = 4 ifTrue: [2] ifFalse: [
			(LTCType byteSize: t) = 2 ifTrue: [1] ifFalse: [0]]].
	op == #ldar ifTrue: [
		rt := self gprNum: inst defs first.
		rn := self gprNum: inst uses first.
		^self emitWord: ((szBits bitShift: 30) bitOr: (16r08DFFC00 bitOr: ((rn bitShift: 5) bitOr: rt)))].
	op == #stlr ifTrue: [
		rt := self gprNum: (inst uses at: 1).
		rn := self gprNum: (inst uses at: 2).
		^self emitWord: ((szBits bitShift: 30) bitOr: (16r089FFC00 bitOr: ((rn bitShift: 5) bitOr: rt)))].
	"atomicXchgLoop -> single-instruction ARMv8.1 LSE SWPAL rval, rt, [rn] (supported on all Apple Silicon)."
	rt := self gprNum: inst defs first.
	rn := self gprNum: (inst uses at: 1).
	rval := self gprNum: (inst uses at: 2).
	^self emitWord: ((szBits bitShift: 30) bitOr: (16r38E08000 bitOr: ((rval bitShift: 16) bitOr: ((rn bitShift: 5) bitOr: rt))))
!
encodeFloat: inst
	| op sf ft rd rn rm base |
	op := inst op.
	(#(#fadd #fsub #fmul #fdiv) includes: op) ifTrue: [
		ft := inst aux == #d ifTrue: [1] ifFalse: [0].
		rd := self fprNum: inst defs first.
		rn := self fprNum: (inst uses at: 1).
		rm := self fprNum: (inst uses at: 2).
		base := op == #fadd ifTrue: [16r1E202800] ifFalse: [
			op == #fsub ifTrue: [16r1E203800] ifFalse: [
				op == #fmul ifTrue: [16r1E200800] ifFalse: [16r1E201800]]].
		^self emitWord: (base bitOr: ((ft bitShift: 22) bitOr: ((rm bitShift: 16) bitOr: ((rn bitShift: 5) bitOr: rd))))].
	(#(#fmov #fabs #fneg #fsqrt #ftrunc) includes: op) ifTrue: [
		ft := inst aux == #d ifTrue: [1] ifFalse: [0].
		rd := self fprNum: inst defs first.
		rn := self fprNum: inst uses first.
		base := op == #fmov ifTrue: [16r1E204000] ifFalse: [
			op == #fabs ifTrue: [16r1E20C000] ifFalse: [
				op == #fneg ifTrue: [16r1E214000] ifFalse: [
					op == #fsqrt ifTrue: [16r1E21C000] ifFalse: [16r1E25C000]]]].
		^self emitWord: (base bitOr: ((ft bitShift: 22) bitOr: ((rn bitShift: 5) bitOr: rd)))].
	op == #fcmp ifTrue: [
		ft := inst aux == #d ifTrue: [1] ifFalse: [0].
		rn := self fprNum: (inst uses at: 1).
		rm := self fprNum: (inst uses at: 2).
		^self emitWord: (16r1E202000 bitOr: ((ft bitShift: 22) bitOr: ((rm bitShift: 16) bitOr: (rn bitShift: 5))))].
	op == #fcvt ifTrue: [
		rd := self fprNum: inst defs first.
		rn := self fprNum: inst uses first.
		base := inst aux == #s2d ifTrue: [16r1E22C000] ifFalse: [16r1E624000].
		^self emitWord: (base bitOr: ((rn bitShift: 5) bitOr: rd))].
	op == #fmovToGpr ifTrue: [
		rd := self gprNum: inst defs first.
		rn := self fprNum: inst uses first.
		base := inst aux == #d ifTrue: [16r9E660000] ifFalse: [16r1E260000].
		^self emitWord: (base bitOr: ((rn bitShift: 5) bitOr: rd))].
	op == #fmovFromGpr ifTrue: [
		rd := self fprNum: inst defs first.
		rn := self gprNum: inst uses first.
		base := inst aux == #d ifTrue: [16r9E670000] ifFalse: [16r1E270000].
		^self emitWord: (base bitOr: ((rn bitShift: 5) bitOr: rd))].
	(op == #scvtf or: [op == #ucvtf]) ifTrue: [
		ft := (inst aux at: 1) == #d ifTrue: [1] ifFalse: [0].
		sf := self sfOf: (inst aux at: 2).
		rd := self fprNum: inst defs first.
		rn := self gprNum: inst uses first.
		base := op == #scvtf ifTrue: [16r1E220000] ifFalse: [16r1E230000].
		^self emitWord: ((sf bitShift: 31) bitOr: (base bitOr: ((ft bitShift: 22) bitOr: ((rn bitShift: 5) bitOr: rd))))].
	"fcvtzs / fcvtzu"
	sf := self sfOf: (inst aux at: 1).
	ft := (inst aux at: 2) == #d ifTrue: [1] ifFalse: [0].
	rd := self gprNum: inst defs first.
	rn := self fprNum: inst uses first.
	base := op == #fcvtzs ifTrue: [16r1E380000] ifFalse: [16r1E390000].
	^self emitWord: ((sf bitShift: 31) bitOr: (base bitOr: ((ft bitShift: 22) bitOr: ((rn bitShift: 5) bitOr: rd))))
!
encodeBranch: inst
	| op |
	op := inst op.
	op == #b ifTrue: [
		| rel |
		rel := (inst aux codeOffset - self curByteOffset) // 4.
		^self emitWord: (16r14000000 bitOr: (rel bitAnd: 16r03FFFFFF))].
	op == #bcond ifTrue: [
		| rel cc |
		rel := (inst aux codeOffset - self curByteOffset) // 4.
		cc := self condCode: inst imm.
		^self emitWord: (16r54000000 bitOr: (((rel bitAnd: 16r7FFFF) bitShift: 5) bitOr: cc))].
	op == #bcondLong ifTrue: [
		| invCC rel |
		invCC := (self condCode: inst imm) bitXor: 1.
		self emitWord: (16r54000040 bitOr: invCC).
		rel := (inst aux codeOffset - self curByteOffset) // 4.
		^self emitWord: (16r14000000 bitOr: (rel bitAnd: 16r03FFFFFF))].
	(op == #cbz or: [op == #cbnz]) ifTrue: [
		| sf rt rel base |
		sf := self sfOf: inst imm.
		rt := self gprNum: inst uses first.
		rel := (inst aux codeOffset - self curByteOffset) // 4.
		base := op == #cbz ifTrue: [16r34000000] ifFalse: [16r35000000].
		^self emitWord: ((sf bitShift: 31) bitOr: (base bitOr: (((rel bitAnd: 16r7FFFF) bitShift: 5) bitOr: rt)))].
	(op == #cbzLong or: [op == #cbnzLong]) ifTrue: [
		| sf rt rel invBase |
		sf := self sfOf: inst imm.
		rt := self gprNum: inst uses first.
		invBase := op == #cbzLong ifTrue: [16r35000040] ifFalse: [16r34000040].
		self emitWord: ((sf bitShift: 31) bitOr: (invBase bitOr: rt)).
		rel := (inst aux codeOffset - self curByteOffset) // 4.
		^self emitWord: (16r14000000 bitOr: (rel bitAnd: 16r03FFFFFF))].
	(op == #tbz or: [op == #tbnz]) ifTrue: [
		| bit b5 b40 rt rel base |
		bit := inst imm.
		b5 := (bit bitShift: -5) bitAnd: 1.
		b40 := bit bitAnd: 31.
		rt := self gprNum: inst uses first.
		rel := (inst aux codeOffset - self curByteOffset) // 4.
		base := op == #tbz ifTrue: [16r36000000] ifFalse: [16r37000000].
		^self emitWord: ((b5 bitShift: 31) bitOr: (base bitOr: ((b40 bitShift: 19) bitOr: (((rel bitAnd: 16r3FFF) bitShift: 5) bitOr: rt))))].
	(op == #tbzLong or: [op == #tbnzLong]) ifTrue: [
		| bit b5 b40 rt rel invBase immr cc |
		bit := inst imm.
		rt := self gprNum: inst uses first.
		rel := (inst aux codeOffset - (self curByteOffset + 4)) // 4.
		(rel >= -262144 and: [rel <= 262143]) ifTrue: [
			"Emit tst xRt, #(1 << bit); b.eq/b.ne target (keeps hot fallthrough branch NOT taken)."
			immr := (64 - bit) bitAnd: 63.
			self emitWord: (16rF240001F bitOr: ((immr bitShift: 16) bitOr: (rt bitShift: 5))).
			cc := op == #tbzLong ifTrue: [0] ifFalse: [1]. "0=eq, 1=ne"
			^self emitWord: (16r54000000 bitOr: (((rel bitAnd: 16r7FFFF) bitShift: 5) bitOr: cc))].
		b5 := (bit bitShift: -5) bitAnd: 1.
		b40 := bit bitAnd: 31.
		invBase := op == #tbzLong ifTrue: [16r37000040] ifFalse: [16r36000040].
		self emitWord: ((b5 bitShift: 31) bitOr: (invBase bitOr: ((b40 bitShift: 19) bitOr: rt))).
		rel := (inst aux codeOffset - self curByteOffset) // 4.
		^self emitWord: (16r14000000 bitOr: (rel bitAnd: 16r03FFFFFF))].
	op == #bl ifTrue: [
		self addReloc: #branch26 symbol: inst aux.
		^self emitWord: 16r94000000].
	op == #blr ifTrue: [
		| rn |
		rn := self gprNum: inst aux.
		^self emitWord: (16rD63F0000 bitOr: (rn bitShift: 5))].
	op == #br ifTrue: [
		| rn |
		rn := self gprNum: inst uses first.
		^self emitWord: (16rD61F0000 bitOr: (rn bitShift: 5))].
	op == #ret ifTrue: [^self emitWord: 16rD65F03C0].
	op == #brk ifTrue: [^self emitWord: (16rD4200000 bitOr: ((inst imm bitAnd: 16rFFFF) bitShift: 5))].
	self error: 'unhandled Machine IR op in LTCArm64Encoder: ' , op asString
! !
