Object subclass: #LTNativeReachability
	instanceVariableNames: 'blocks labels roots computedTargets hasComputedJump opaque'
	classVariableNames: ''
	package: 'VM-Translator'!

LTNativeReachability comment: 'I record control flow over offsets in one fully lowered x86-64 text body. Prologues, additional entries and data are emitted separately.'!

!LTNativeReachability methodsFor: 'recording'!
initialize
	super initialize.
	blocks := OrderedCollection new.
	labels := Dictionary new.
	roots := Set new.
	computedTargets := Set new.
	hasComputedJump := false.
	opaque := false
!
opaque
	opaque := true
!
label: name at: offset
	self splitAt: offset.
	(labels includesKey: name) ifTrue: [^self opaque].
	labels at: name put: blocks size + 1
!
splitAt: offset
	(blocks isEmpty ifTrue: [offset > 0] ifFalse: [blocks last first < offset]) ifTrue: [
		self endAt: offset target: nil fallsThrough: true]
!
endAt: offset target: name fallsThrough: fallsThrough
	blocks add: {offset. name. fallsThrough}
!
addressTaken: name
	roots add: name
!
computedTarget: name
	computedTargets add: name
!
computedJump
	hasComputedJump := true
! !

!LTNativeReachability methodsFor: 'pruning'!
prune: assembly through: end
	| reachable |
	opaque ifTrue: [^assembly].
	self splitAt: end.
	hasComputedJump ifTrue: [roots addAll: computedTargets].
	"Leave unresolved and duplicate labels visible to the assembler, even in dead blocks."
	(roots allSatisfy: [:name | labels includesKey: name]) ifFalse: [^assembly].
	(blocks allSatisfy: [:b | b second isNil or: [labels includesKey: b second]]) ifFalse: [^assembly].
	reachable := self reachableBlocks.
	^self copyReachable: reachable from: assembly
!
reachableBlocks
	| seen pending index block |
	seen := ByteArray new: blocks size + 1.
	pending := OrderedCollection new.
	self visit: 1 seen: seen pending: pending.
	roots do: [:name | self visit: (labels at: name) seen: seen pending: pending].
	[pending isEmpty] whileFalse: [
		index := pending removeLast.
		index <= blocks size ifTrue: [
			block := blocks at: index.
			block second ifNotNil: [:name | self visit: (labels at: name) seen: seen pending: pending].
			block third ifTrue: [self visit: index + 1 seen: seen pending: pending]]].
	^seen
!
visit: index seen: seen pending: pending
	(seen at: index) = 0 ifTrue: [
		seen at: index put: 1.
		pending add: index]
!
copyReachable: reachable from: assembly
	| output start previous |
	start := 1.
	previous := 0.
	blocks doWithIndex: [:b :i |
		(reachable at: i) = 0 ifTrue: [
			output ifNil: [output := WriteStream on: String new].
			start <= previous ifTrue: [output nextPutAll: (assembly copyFrom: start to: previous)].
			start := b first + 1].
		previous := b first].
	output ifNil: [^assembly].
	output nextPutAll: (assembly copyFrom: start to: assembly size).
	^output contents
! !
