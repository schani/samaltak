VMModule subclass: #LowtalkNativeOutlineSample
	instanceVariableNames: 'state published answer relay'
	classVariableNames: ''
	package: 'Tests-VM'!

!LowtalkNativeOutlineSample class methodsFor: 'declaring'!
declarations
	^#((state 'uint64_t') (published 'uint64_t *') (answer 'uint64_t') (relay LowtalkNativeOutlineRelay))
! !

!LowtalkNativeOutlineSample methodsFor: 'testing'!
next: value
	<function>
	<var: #value type: 'uint64_t'>
	<returns: 'uint64_t'>
	state := (state * 3) + value.
	^state
!
mix: value with: other discard: ignored mode: mode
	| a b |
	a := value + 11.
	b := (state bitXor: a) + other.
	mode = 1 ifTrue: [
		b := (b bitXor: (a << 3)) + (other << 2).
		(b bitAnd: 1) = 0 ifTrue: [state := state + a + b]].
	mode = 2 ifTrue: [
		b := (b bitXor: (a << 5)) + other.
		(b bitAnd: 2) = 0 ifTrue: [state := state + a + b]].
	((other bitAnd: 8) ~= 0 and: [(self next: other) > 10]) ifTrue: [state := state + b].
	state := (state * 13) bitXor: (b + value + (mode - 1) asUInt64)
!
ltOutlineEffects: a with: b
	<export>
	<var: #a type: 'uint64_t'>
	<var: #b type: 'uint64_t'>
	<returns: 'uint64_t'>
	state := 0.
	self mix: (self next: a) with: (self next: b) discard: (self next: 1) mode: 1.
	self mix: (self next: a) with: (self next: b) discard: (self next: 1) mode: 1.
	self mix: (self next: a) with: (self next: b) discard: (self next: 1) mode: 1.
	self mix: (self next: a) with: (self next: b) discard: (self next: 1) mode: 1.
	self mix: (self next: a) with: (self next: b) discard: (self next: 1) mode: 1.
	self mix: (self next: b) with: (self next: a) discard: (self next: 2) mode: 2.
	self mix: (self next: b) with: (self next: a) discard: (self next: 2) mode: 2.
	self mix: (self next: b) with: (self next: a) discard: (self next: 2) mode: 2.
	self mix: (self next: b) with: (self next: a) discard: (self next: 2) mode: 2.
	self mix: (self next: b) with: (self next: a) discard: (self next: 2) mode: 2.
	^state
!
ltOutlineTypes: a with: b
	<export>
	<var: #a type: 'uint64_t'>
	<var: #b type: 'uint64_t'>
	<returns: 'uint64_t'>
	state := 0.
	self mix: a with: b discard: 0 mode: 0 asUInt32.
	self mix: a with: b discard: 0 mode: 0 asUInt32.
	self mix: a with: b discard: 0 mode: 0 asUInt32.
	self mix: a with: b discard: 0 mode: 0 asUInt32.
	self mix: b with: a discard: 0 mode: 0 asUInt64.
	self mix: b with: a discard: 0 mode: 0 asUInt64.
	self mix: b with: a discard: 0 mode: 0 asUInt64.
	self mix: b with: a discard: 0 mode: 0 asUInt64.
	^state
!
ltOutlineGlobal: a with: b
	<export>
	<var: #a type: 'uint64_t'>
	<var: #b type: 'uint64_t'>
	<returns: 'uint64_t'>
	state := a.
	self mix: state with: b discard: 1 mode: 1.
	self mix: state with: b discard: 1 mode: 1.
	self mix: state with: b discard: 1 mode: 1.
	self mix: state with: b discard: 1 mode: 1.
	self mix: state with: b discard: 1 mode: 1.
	^state
!
ltOutlineBlock: a
	<export>
	<var: #a type: 'uint64_t'>
	<returns: 'uint64_t'>
	state := a.
	self repeatEffects: [self next: 1].
	self repeatEffects: [self next: 2].
	self repeatEffects: [self next: 3].
	self repeatEffects: [self next: 4].
	self repeatEffects: [self next: 5].
	^state
!
repeatEffects: effect
	effect value.
	(state bitAnd: 1) = 0 ifTrue: [effect value].
	(state bitAnd: 2) = 0 ifTrue: [effect value. effect value].
	(state bitAnd: 4) = 0 ifTrue: [effect value. effect value].
	state := state * 7
!
lt_outline_1
	<export>
	^1
!
grow: pointer with: delta
	| before after |
	before := pointer at: 0.
	pointer at: 0 put: before + delta + 9.
	after := pointer at: 0.
	(after bitAnd: 1) = 0 ifTrue: [state := state + before + delta].
	(after bitAnd: 2) = 0 ifTrue: [pointer at: 0 put: after * 5].
	(after bitAnd: 4) = 0 ifTrue: [state := state * 3].
	pointer at: 0 put: (pointer at: 0) + state
!
ltOutlinePointer: a
	<export>
	<var: #a type: 'uint64_t'>
	<returns: 'uint64_t'>
	| slot |
	slot := self local: 'uint64_t'.
	slot at: 0 put: a.
	state := 0.
	self grow: slot with: (slot at: 0).
	self grow: slot with: (slot at: 0).
	self grow: slot with: (slot at: 0).
	self grow: slot with: (slot at: 0).
	self grow: slot with: (slot at: 0).
	^slot at: 0
!
publish: a
	| slot |
	slot := self local: 'uint64_t'.
	slot at: 0 put: a.
	self grow: slot with: a.
	self grow: slot with: a.
	self grow: slot with: a.
	self grow: slot with: a.
	published := slot
!
ltOutlineLifetime: a
	<export>
	<var: #a type: 'uint64_t'>
	<returns: 'uint64_t'>
	| first |
	state := 0.
	self publish: a.
	first := published.
	self publish: a + 1.
	self publish: a + 2.
	self publish: a + 3.
	self publish: a + 4.
	first = published ifTrue: [^0].
	^(first at: 0) bitXor: (published at: 0)
!
aliased: a with: b
	| t |
	a = b ifFalse: [t := 0.0].
	t := 9007199254740993.
	t = 9007199254740992 ifTrue: [
		state := (state * 19) + a.
		state := (state bitXor: b) + 1.
		(state bitAnd: 8) = 0 ifTrue: [state := state * 3]].
	state := state + (a bitAnd: 7)
!
ltOutlineAliased: a
	<export>
	<var: #a type: 'uint64_t'>
	<returns: 'uint64_t'>
	state := 0.
	self aliased: a with: a.
	self aliased: a with: a.
	self aliased: a with: a.
	self aliased: a with: a.
	^state
!
ltOutlineDead: a with: b
	<export>
	<var: #a type: 'uint64_t'>
	<var: #b type: 'uint64_t'>
	<returns: 'uint64_t'>
	state := 0.
	0 caseOf: {
		[1] -> [
			self mix: a with: b discard: 0 mode: 77.
			self mix: a with: b discard: 0 mode: 77.
			self mix: a with: b discard: 0 mode: 77.
			self mix: a with: b discard: 0 mode: 77].
		[0] -> [self mix: a with: b discard: 0 mode: 77]}.
	^state
!
ltOutlineMachineDead: a with: b
	<export>
	<var: #a type: 'uint64_t'>
	<var: #b type: 'uint64_t'>
	<returns: 'uint64_t'>
	| flag |
	state := 0.
	flag := 1.
	flag := 0.
	flag = 1 ifTrue: [
		self mix: a with: b discard: 0 mode: 88.
		self mix: a with: b discard: 0 mode: 88.
		self mix: a with: b discard: 0 mode: 88.
		self mix: a with: b discard: 0 mode: 88].
	^state
!
nop
	"An inline method whose source is long enough to be seen by the outliner
	but which emits no statements. It must not capture the following read."
	0
!
read: aBlock
	^aBlock value
!
consume: value
	state := 2.
	answer := value
!
ltOutlineEmpty
	<export>
	<returns: 'uint64_t'>
	state := 1.
	self consume: (self read: [self nop. state]).
	^answer
!
addToState: a
	state := (state * 7) bitXor: a.
	(state bitAnd: 2) = 0 ifTrue: [state := state + a + 4].
	(state bitAnd: 4) = 0 ifTrue: [state := (state * 19) + a].
	state := (state bitXor: (a << 5)) + 11
!
keep: aPointer
	published := aPointer
!
ltOutlineProvenance: a
	<export>
	<var: #a type: 'uint64_t'>
	<returns: 'uint64_t'>
	state := 0.
	relay adjust: a.
	relay adjust: a.
	relay adjust: a.
	relay adjust: a.
	relay keep: a.
	relay keep: a.
	relay keep: a.
	relay keep: a.
	^state + (published at: 0)
!
atomicMix: atom value: value
	| a |
	a := atom asUInt64.
	state := (state * 3) bitXor: a.
	(state bitAnd: 2) = 0 ifTrue: [state := state + a + value].
	(state bitAnd: 4) = 0 ifTrue: [state := (state * 19) + value].
	state := (state bitXor: (value << 5)) + a
!
ltOutlineAtomic: atom value: value
	<export>
	<var: #atom type: 'atomic_int'>
	<var: #value type: 'uint64_t'>
	<returns: 'uint64_t'>
	state := 0.
	self atomicMix: atom value: value.
	self atomicMix: atom value: value.
	self atomicMix: atom value: value.
	self atomicMix: atom value: value.
	^state
! !

VMModule subclass: #LowtalkNativeOutlineRelay
	instanceVariableNames: 'sample'
	classVariableNames: ''
	package: 'Tests-VM'!

!LowtalkNativeOutlineRelay class methodsFor: 'declaring'!
declarations
	^#((sample LowtalkNativeOutlineSample))
! !

!LowtalkNativeOutlineRelay methodsFor: 'testing'!
adjust: a
	sample addToState: a.
	sample addToState: a.
	sample addToState: a
!
keep: a
	| slot |
	sample addToState: a.
	slot := self local: 'uint64_t'.
	slot at: 0 put: a.
	sample keep: slot
! !
