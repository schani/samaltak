TestCase subclass: #BecomeTest
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-Kernel'!

BecomeTest comment: 'Tests becomeForward: (the target takes over the identity hash). Most objects become forwarders (lazily): references to them reach the target through sends, ==, class, primitives that retry, blocks and the collector; classes, methods, Contexts and the other kinds the VM reads directly are replaced by a heap scan at once.'!

Object subclass: #BecomeTestSubject
	instanceVariableNames: 'value'
	classVariableNames: ''
	package: 'Tests-Kernel'!

BecomeTestSubject comment: 'I am what BecomeTest forwards: a value, and a block that answers it.'!

!BecomeTestSubject class methodsFor: 'instance creation'!
value: anObject
	^self new setValue: anObject
! !

!BecomeTestSubject methodsFor: 'accessing'!
setValue: anObject
	value := anObject
!
value
	^value
!
valueBlock
	^[value]
! !

!BecomeTest methodsFor: 'tests'!
testHeapReferences
	| a b holder |
	a := Array with: 1.
	b := Array with: 2.
	holder := Array with: a with: a.
	a becomeForward: b.
	self assert: (holder at: 1) first = 2.
	self assert: (holder at: 2) == b.
	self assert: a == b
!
testIdentity
	| x y holder |
	x := Object new.
	y := Object new.
	holder := Array with: x.
	x becomeForward: y.
	self assert: holder first == y.
	self deny: holder first ~~ y.
	self assert: y == holder first.
	self assert: (holder first == holder first).
	self assert: (holder includes: y)
!
testIdentityHash
	| x y hash set |
	x := Object new.
	y := Object new.
	hash := x identityHash.
	set := IdentitySet with: x.
	x becomeForward: y.
	self assert: y identityHash = hash.
	self assert: (set includes: y).
	self assert: (set includes: x)
!
testIdentityHashEager
	| a b hash dict |
	a := #a -> 1.
	b := #b -> 2.
	hash := a identityHash.
	dict := IdentityDictionary new.
	dict at: a put: #found.
	a becomeForward: b.
	self assert: b identityHash = hash.
	self assert: (dict at: b ifAbsent: [nil]) = #found
!
testClassAndSends
	| x y holder |
	x := OrderedCollection with: 1.
	y := Set with: 7 with: 8.
	holder := Array with: x.
	x becomeForward: y.
	self assert: holder first class == Set.
	self assert: holder first size = 2.
	self assert: (holder first includes: 8).
	self assert: (holder first perform: #size) = 2.
	self assert: (holder first respondsTo: #remove:)
!
testPrimitiveArguments
	| s t holder target |
	s := 'abc' copy.
	t := 'xyz' copy.
	holder := Array with: s.
	s becomeForward: t.
	self assert: 'xyz' = holder first.
	self assert: holder first = 'xyz'.
	target := String new: 3.
	target replaceFrom: 1 to: 3 with: holder first startingAt: 1.
	self assert: target = 'xyz'
!
testBlockReceiver
	| a b blk |
	a := BecomeTestSubject value: 1.
	b := BecomeTestSubject value: 2.
	blk := a valueBlock.
	a becomeForward: b.
	self assert: blk value = 2
!
testChain
	| a b c holder |
	a := Array with: 1.
	b := Array with: 2.
	c := Array with: 3.
	holder := Array with: a with: b.
	a becomeForward: b.
	b becomeForward: c.
	self assert: (holder at: 1) first = 3.
	self assert: (holder at: 1) == (holder at: 2).
	self assert: (holder at: 1) == c
!
testOldObjects
	| a b holder |
	a := Array with: 1.
	holder := Array with: a.
	Smalltalk vm garbageCollect.
	b := Array with: 2.
	a becomeForward: b.
	self assert: holder first first = 2.
	Smalltalk vm scavenge.
	self assert: holder first first = 2.
	self assert: holder first == b.
	Smalltalk vm garbageCollect.
	self assert: holder first first = 2.
	self assert: holder first == b
!
testAcrossCollections
	| a b holder |
	a := Array with: 1.
	b := Array with: 2.
	holder := Array with: a.
	a becomeForward: b.
	Smalltalk vm scavenge.
	self assert: holder first == b.
	Smalltalk vm garbageCollect.
	self assert: holder first == b.
	self assert: holder first first = 2
!
testWeakReferences
	| a b weak |
	a := Array with: 1.
	b := Array with: 2.
	weak := WeakArray with: a.
	a becomeForward: b.
	Smalltalk vm scavenge.
	self assert: weak first == b.
	Smalltalk vm garbageCollect.
	self assert: weak first == b
!
testManyInALoop
	| holders sum |
	holders := (1 to: 200) collect: [:i | Array with: i].
	holders do: [:h | h becomeForward: (Array with: h first * 2)].
	sum := 0.
	holders do: [:h | sum := sum + h first].
	self assert: sum = (((1 to: 200) inject: 0 into: [:s :i | s + i]) * 2)
!
testReceiverInItsMethod
	| s holder |
	s := 'abc' copy.
	holder := Array with: s.
	s at: 2 put: (Character value: 955).
	self assert: holder first class == WideString.
	self assert: holder first = (String with: $a with: (Character value: 955) with: $c)
!
testOptimizedFrameHoldingIt
	"Optimized code knows the class of what it allocated: after the become it must not read the Array's fields."
	1 to: 3000 do: [:i | self assert: self allocateForwardAndRead = 11]
!
allocateForwardAndRead
	| a |
	a := Array with: 1 with: 2.
	a becomeForward: (OrderedCollection with: 10).
	^a first + a size
!
testFoldedConstant
	"Optimized code that folded a literal's class sees the class of what the literal was forwarded to."
	| subject literal |
	BecomeTestSubject compile: 'literalsClass ^#(1 2) class' classified: 'tests'.
	[subject := BecomeTestSubject new.
	1 to: 3000 do: [:i | subject literalsClass].
	literal := (BecomeTestSubject >> #literalsClass) literals detect: [:each | each class == Array].
	literal becomeForward: (OrderedCollection with: 1).
	self assert: subject literalsClass == OrderedCollection]
		ensure: [BecomeTestSubject removeSelector: #literalsClass]
!
testPolymorphicSendToIt
	"Optimized code that switches on the receiver's class must not take a forwarder for an instance of its target's class."
	| holder |
	1 to: 3000 do: [:i | self sizeOf: (i odd ifTrue: ['abc' copy] ifFalse: ['abc' asWideString])].
	holder := Array with: 'ab' copy.
	holder first becomeForward: 'abcde' asWideString.
	self assert: (self sizeOf: holder first) = 5
!
sizeOf: x
	"x lives longest: optimized code keeps it in its slot, from where each switch on its class reads it."
	| a b c |
	a := self identityHash.
	b := a + 1.
	c := a + 2.
	^x size + a + b + c - (a + b + c) + (x size * 0)
!
testEqualityWithIt
	"Optimized code follows a forwarder to compare it with ==, but what it holds afterwards is still the forwarder: String>>= checks == first, then sends size to its argument."
	| wide holder |
	wide := 'abcdef' asWideString.
	1 to: 5000 do: [:i |
		self is: (i \\ 3 = 0 ifTrue: ['abcdef' copy] ifFalse: [wide])
			equalTo: (i odd ifTrue: ['abcdef' asWideString] ifFalse: [i \\ 4 = 0 ifTrue: ['abcdef' copy] ifFalse: [#abcdef]])].
	holder := Array with: 'abcdef' asWideString.
	holder first becomeForward: 'abcdef' asWideString.
	self assert: (self is: wide equalTo: holder first)
!
is: a equalTo: b
	^a = b
!
testForwardedLiteralArray
	"A method's literal Array forwarded: warm cached/JITted quick, ordinary, and inlined activations answer the new literals in every tier."
	| subject literals |
	BecomeTestSubject compile: 'quickLiteral ^#old' classified: 'tests'.
	BecomeTestSubject compile: 'literal ^#(#old) first' classified: 'tests'.
	BecomeTestSubject compile: 'quickInteger ^40000' classified: 'tests'.
	BecomeTestSubject compile: 'inlinedLeaf ^#oldLeaf' classified: 'tests'.
	BecomeTestSubject compile: 'inlinedCaller ^self inlinedLeaf' classified: 'tests'.
	[subject := BecomeTestSubject new.
	3000 timesRepeat: [
		subject quickLiteral.
		subject literal.
		subject quickInteger.
		subject inlinedCaller].
	#(#quickLiteral #literal #quickInteger #inlinedLeaf) do: [:sel |
		literals := (BecomeTestSubject >> sel) literals.
		literals becomeForward: (literals collect: [:each |
			each == #old ifTrue: [#new] ifFalse: [
				each == #oldLeaf ifTrue: [#newLeaf] ifFalse: [
					each = #(#old) ifTrue: [#(#new)] ifFalse: [
						each = 40000 ifTrue: [40001] ifFalse: [each]]]]])].
	self assert: subject quickLiteral == #new.
	self assert: subject literal == #new.
	self assert: subject quickInteger = 40001.
	self assert: subject inlinedCaller == #newLeaf]
		ensure: [
			BecomeTestSubject
				removeSelector: #quickLiteral;
				removeSelector: #literal;
				removeSelector: #quickInteger;
				removeSelector: #inlinedLeaf;
				removeSelector: #inlinedCaller]
!
testForwardedBytecodes
	"A method's bytecodes forwarded (both warm and cold, with identical or different bytes): every tier executes the new bytecodes."
	| subject bytecodes cold |
	BecomeTestSubject compile: 'collectTwice | a | a := 3. Smalltalk vm scavenge. a := a + 4. Smalltalk vm garbageCollect. ^a + 5' classified: 'tests'.
	BecomeTestSubject compile: 'bcWarm ^1' classified: 'tests'.
	BecomeTestSubject compile: 'bcDonor ^2' classified: 'tests'.
	BecomeTestSubject compile: 'bcCold ^1' classified: 'tests'.
	[subject := BecomeTestSubject new.
	3 timesRepeat: [subject collectTwice].
	3000 timesRepeat: [self assert: subject bcWarm = 1].
	bytecodes := (BecomeTestSubject >> #collectTwice) bytecodes.
	bytecodes becomeForward: bytecodes copy.
	BecomeTestSubject class compile: 'collectTwice ^0' classified: 'tests'.
	3 timesRepeat: [self assert: subject collectTwice = 12].
	"Warm method whose bytecodes are replaced by different bytecodes"
	(BecomeTestSubject >> #bcWarm) bytecodes becomeForward: (BecomeTestSubject >> #bcDonor) bytecodes copy.
	self assert: subject bcWarm = 2.
	"Cold method (never run yet) whose bytecodes are replaced before first activation"
	cold := (BecomeTestSubject >> #bcCold) bytecodes.
	cold becomeForward: (BecomeTestSubject >> #bcDonor) bytecodes copy.
	self assert: subject bcCold = 2]
		ensure: [
			BecomeTestSubject
				removeSelector: #collectTwice;
				removeSelector: #bcWarm;
				removeSelector: #bcDonor;
				removeSelector: #bcCold.
			BecomeTestSubject class removeSelector: #collectTwice]
!
testGvnIdentityAndClassAcrossSafepoint
	"GVN must not reuse a == b or a class across a safepoint where a's forwarding chain can be extended."
	| a b c h1 h2 r |
	1 to: 3000 do: [:i |
		a := Array with: i.
		b := Array with: i.
		r := self gvnCheck: a with: b do: [:x :y | nil].
		self deny: r first.
		self deny: (r at: 2).
		self assert: (r at: 3) == Array.
		self assert: (r at: 4) == Array].
	a := Array with: 1.
	b := OrderedCollection with: 2.
	c := Array with: 3.
	h1 := Array with: a.
	h2 := Array with: b.
	a becomeForward: c.
	r := self gvnCheck: h1 first with: h2 first do: [:x :y | c becomeForward: b].
	self deny: r first.
	self assert: (r at: 2).
	self assert: (r at: 3) == Array.
	self assert: (r at: 4) == OrderedCollection
!
gvnCheck: a with: b do: aBlock
	| eq1 cls1 eq2 cls2 |
	eq1 := a == b.
	cls1 := a class.
	aBlock value: a value: b.
	eq2 := a == b.
	cls2 := a class.
	^{eq1. eq2. cls1. cls2}
!
testReadOnlyForwardedObject
	"Primitives follow their receiver and arguments upfront, so non-failing primitives like isReadOnlyObject see the target."
	| a b holder |
	a := Array with: 1.
	b := Array with: 2.
	b beReadOnlyObject.
	holder := Array with: a.
	a becomeForward: b.
	self assert: holder first isReadOnlyObject.
	self should: [holder first at: 1 put: 9] raise: ModificationForbidden
!
testSuperPrimitivesOnForwarded
	"Direct primitive sends (super ==, super class, super identityHash, super perform:) follow a forwarded receiver and argument."
	| a b h1 h2 expectedHash |
	BecomeTestSubject compile: 'superIdenticalTo: other ^super == other' classified: 'tests'.
	BecomeTestSubject compile: 'superClass ^super class' classified: 'tests'.
	BecomeTestSubject compile: 'superHash ^super identityHash' classified: 'tests'.
	BecomeTestSubject compile: 'superPerformValue ^super perform: #value' classified: 'tests'.
	[a := BecomeTestSubject value: 1.
	b := BecomeTestSubject value: 2.
	expectedHash := a identityHash.
	1 to: 3000 do: [:i |
		self deny: (a superIdenticalTo: b).
		self assert: a superClass == BecomeTestSubject.
		self assert: a superHash = expectedHash.
		self assert: a superPerformValue = 1].
	h1 := Array with: a.
	h2 := Array with: b.
	a becomeForward: b.
	self assert: (h1 first superIdenticalTo: h2 first).
	self assert: (h2 first superIdenticalTo: h1 first).
	self assert: h1 first superClass == BecomeTestSubject.
	self assert: h1 first superHash = expectedHash.
	self assert: h1 first superPerformValue = 2]
		ensure: [
			BecomeTestSubject
				removeSelector: #superIdenticalTo:;
				removeSelector: #superClass;
				removeSelector: #superHash;
				removeSelector: #superPerformValue]
!
testUnassignedHashPreservesTargetHash
	"When the forwarded object has no assigned identity hash yet (0), the target keeps its existing identity hash."
	| a b targetHash |
	a := Object new.
	b := Object new.
	targetHash := b identityHash.
	a becomeForward: b.
	self assert: b identityHash = targetHash
!
testEagerKinds
	| assoc holder |
	assoc := #a -> 1.
	holder := Array with: assoc.
	assoc becomeForward: #b -> 2.
	self assert: holder first key == #b.
	self assert: holder first value = 2
!
testEscapedBlockBytecodesBecomeForward
	"An escaped BlockClosure whose home method is cold still sees new bytecodes when its home method's CM_BYTECODES is lazily forwarded."
	| maker repl b |
	BecomeTestSubject compile: 'escapedBlockMaker ^[1]' classified: 'tests'.
	BecomeTestSubject compile: 'escapedBlockRepl ^[2]' classified: 'tests'.
	[b := BecomeTestSubject new escapedBlockMaker.
	maker := BecomeTestSubject >> #escapedBlockMaker.
	repl := BecomeTestSubject >> #escapedBlockRepl.
	Smalltalk vm scavenge.
	maker bytecodes becomeForward: repl bytecodes copy.
	self assert: b value = 2]
		ensure: [
			BecomeTestSubject
				removeSelector: #escapedBlockMaker;
				removeSelector: #escapedBlockRepl]
!
testForeignClosureBytecodesBecomeForward
	"A hot loop inlining a foreign closure sees new bytecodes when the closure's cold home method has its CM_BYTECODES lazily forwarded."
	| maker repl b sum |
	BecomeTestSubject compile: 'foreignBlockMaker ^[1]' classified: 'tests'.
	BecomeTestSubject compile: 'foreignBlockRepl ^[2]' classified: 'tests'.
	BecomeTestSubject compile: 'runForeignBlock: blk | s | s := 0. 1 to: 3000 do: [:i | s := s + blk value]. ^s' classified: 'tests'.
	[b := BecomeTestSubject new foreignBlockMaker.
	maker := BecomeTestSubject >> #foreignBlockMaker.
	repl := BecomeTestSubject >> #foreignBlockRepl.
	Smalltalk vm scavenge.
	maker bytecodes becomeForward: repl bytecodes copy.
	sum := BecomeTestSubject new runForeignBlock: b.
	self assert: sum = 6000]
		ensure: [
			BecomeTestSubject
				removeSelector: #foreignBlockMaker;
				removeSelector: #foreignBlockRepl;
				removeSelector: #runForeignBlock:]
!
testBoxedFloatConstantIdentical
	"A BoxedFloat64 literal constant is a heap object and can be a becomeForward: target, so == must still follow forwarders."
	| lit a holder subj |
	BecomeTestSubject compile: 'isBoxedFloatConst: x ^x == 1.0e300' classified: 'tests'.
	[subj := BecomeTestSubject new.
	lit := (BecomeTestSubject >> #isBoxedFloatConst:) literals detect: [:e | e class = BoxedFloat64].
	1 to: 3000 do: [:i |
		self assert: (subj isBoxedFloatConst: lit).
		self deny: (subj isBoxedFloatConst: 2.0e300)].
	a := Object new.
	holder := Array with: a.
	a becomeForward: lit.
	self assert: (subj isBoxedFloatConst: holder first)]
		ensure: [BecomeTestSubject removeSelector: #isBoxedFloatConst:]
!
testMethodDictionaryValuesBecomeForward
	"Forwarding a MethodDictionary's MD_VALUES array invalidates cached sends across all tiers immediately."
	| subj md vals copy idx donor |
	BecomeTestSubject compile: 'mdProbe ^1' classified: 'tests'.
	BecomeTestSubject compile: 'mdDonor ^2' classified: 'tests'.
	[subj := BecomeTestSubject new.
	1 to: 2000 do: [:i | self assert: subj mdProbe = 1].
	md := BecomeTestSubject methodDict.
	vals := md instVarNamed: 'values'.
	donor := BecomeTestSubject >> #mdDonor.
	idx := vals identityIndexOf: (BecomeTestSubject >> #mdProbe).
	copy := vals copy.
	copy at: idx put: donor.
	vals becomeForward: copy.
	self assert: subj mdProbe = 2]
		ensure: [
			BecomeTestSubject
				removeSelector: #mdProbe;
				removeSelector: #mdDonor]
!
testMutatedMethodBytecodesBecomeForward
	"Mutating a warm method's bytecodes slot and then forwarding that ByteArray invalidates caches and compiled code."
	| subj m old new send |
	BecomeTestSubject compile: 'mutAsset ^1' classified: 'tests'.
	BecomeTestSubject compile: 'mutDonor ^2' classified: 'tests'.
	[subj := BecomeTestSubject new.
	m := BecomeTestSubject >> #mutAsset.
	new := (BecomeTestSubject >> #mutDonor) bytecodes copy.
	send := [subj mutAsset].
	1 to: 2000 do: [:i | self assert: send value = 1].
	old := m bytecodes copy.
	m bytecodes: old.
	old becomeForward: new.
	self assert: send value = 2]
		ensure: [
			BecomeTestSubject
				removeSelector: #mutAsset;
				removeSelector: #mutDonor]
!
testIsNilBytecodesBecomeForward
	"Forwarding UndefinedObject>>#isNil bytecodes invalidates inlined nil-test comparisons across baseline and opt."
	| subj bc orig repl warm inline dyn oldPrio |
	BecomeTestSubject compile: 'checkNil: x ^x isNil' classified: 'tests'.
	[subj := BecomeTestSubject new.
	1 to: 2000 do: [:i | warm := subj checkNil: nil].
	bc := (UndefinedObject >> #isNil) bytecodes.
	orig := bc copy.
	repl := (UndefinedObject >> #notNil) bytecodes copy.
	oldPrio := Processor activeProcess priority.
	Processor activeProcess priority: Processor highestPriority.
	bc becomeForward: repl.
	inline := subj checkNil: nil.
	dyn := nil perform: #isNil.
	repl becomeForward: orig.
	Processor activeProcess priority: oldPrio.
	self assert: warm.
	self deny: inline.
	self deny: dyn.
	self assert: (subj checkNil: nil)]
		ensure: [BecomeTestSubject removeSelector: #checkNil:]
!
testSpecialObjectsTemporaryLiteralBecomeForward
	"A literal Array temporarily placed in a mutable specialObjectsArray slot during opt compilation must still record a dependency so later becomeForward: invalidates its folded class."
	| subj lit table k old target |
	BecomeTestSubject compile: 'specialTempLit ^#(31415 27182) class' classified: 'tests'.
	table := Smalltalk vm specialObjectsArray.
	k := VMConstants soExternalObjects.
	old := table at: k.
	[subj := BecomeTestSubject new.
	lit := (BecomeTestSubject >> #specialTempLit) literals detect: [:v | v class == Array].
	table at: k put: lit.
	[1 to: 3000 do: [:i | self assert: (subj perform: #specialTempLit) == Array].
	self assert: subj specialTempLit == Array]
		ensure: [table at: k put: old].
	target := OrderedCollection new.
	lit becomeForward: target.
	self assert: subj specialTempLit == OrderedCollection]
		ensure: [BecomeTestSubject removeSelector: #specialTempLit]
! !
