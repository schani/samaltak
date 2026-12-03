Object subclass: #LTNativeAllocation
	instanceVariableNames: 'indices starts ends uses excluded events predecessors current labels jumps tables dispatches breaks unknown effects clobber callSites liveCalls references loopReads frequency depth'
	classVariableNames: ''
	package: 'VM-Translator'!

LTNativeAllocation comment: 'I assign whole-function homes to scalar locals using conservative CFG live intervals. My caller supplies the eligible locals in priority order and the registers safe for the function.'!

!LTNativeAllocation methodsFor: 'allocation'!
allocate: names body: body parameters: parameters incoming: incoming registers: registers dispatchTables: declarations
	| pins active allocation order |
	names isEmpty ifTrue: [^Dictionary new].
	indices := Dictionary new.
	names doWithIndex: [:n :i | indices at: n put: i].
	starts := Array new: names size.
	ends := Array new: names size.
	uses := Array new: names size.
	excluded := Array new: names size.
	pins := Array new: names size.
	events := OrderedCollection new.
	predecessors := OrderedCollection new.
	current := 0.
	labels := Dictionary new.
	jumps := Dictionary new.
	tables := Dictionary new.
	dispatches := Dictionary new.
	declarations do: [:d | tables at: d name put: d initializer labels].
	unknown := false.
	effects := 0.
	frequency := 16.
	depth := 0.
	self point: 0.
	self statement: body.
	self resolveJumps.
	"Parameter loads are simultaneous definitions at entry. An eligible ABI register
	 stays pinned to its incoming parameter if that parameter gets a register."
	parameters doWithIndex: [:n :p |
		| i r |
		i := indices at: n ifAbsent: [nil].
		i ifNotNil: [
			starts at: i put: 1.
			r := registers indexOf: (incoming at: p).
			r > 0 ifTrue: [pins at: i put: r]]].
	unknown
		ifTrue: [1 to: names size do: [:i | starts at: i put: 1. ends at: i put: events size]]
		ifFalse: [self extendIntervals].
	order := (1 to: names size) select: [:i |
		(excluded at: i) isNil and: [(ends at: i) notNil]].
	order := order asArray sort: [:a :b |
		| x y |
		x := starts at: a.
		y := starts at: b.
		x = y
			ifTrue: [(pins at: a) isNil = (pins at: b) isNil
				ifTrue: [a < b]
				ifFalse: [(pins at: a) notNil]]
			ifFalse: [x < y]].
	active := Array new: registers size.
	allocation := Dictionary new.
	order do: [:i |
		| slot evicted |
		slot := pins at: i.
		slot ifNil: [slot := self slotFor: i in: active].
		slot ifNotNil: [
			evicted := active at: slot.
			(evicted notNil and: [(ends at: evicted) >= (starts at: i)]) ifTrue: [
				allocation removeKey: (names at: evicted)].
			active at: slot put: i.
			allocation at: (names at: i) put: (registers at: slot)]].
	^allocation
!
slotFor: index in: active
	| worst start |
	start := starts at: index.
	worst := nil.
	active doWithIndex: [:other :slot |
		(other isNil or: [(ends at: other) < start]) ifTrue: [^slot].
		(other > index and: [worst isNil or: [other > (active at: worst)]]) ifTrue: [worst := slot]].
	^worst
!
promote: names body: body parameters: parameters incoming: incoming dispatchTables: tables registers: registers clobber: predicate
	"Keep established loop promotions ahead of spills that need no call saves."
	| candidates assignment occupants preserves cost hot |
	clobber := predicate.
	callSites := IdentityDictionary new.
	liveCalls := Array new: names size.
	references := Array new: names size withAll: 0.
	loopReads := Array new: names size withAll: 0.
	self allocate: names body: body parameters: parameters incoming: incoming registers: #() dispatchTables: tables.
	assignment := Dictionary new.
	preserves := IdentityDictionary new.
	unknown ifTrue: [^{assignment. preserves}].
	cost := Array new: names size.
	names doWithIndex: [:n :i |
		| calls score |
		calls := liveCalls at: i.
		score := references at: i.
		calls ifNotNil: [
			calls do: [:site | score := score - ((callSites at: site) * 2)]].
		cost at: i put: score].
	hot := (1 to: names size) collect: [:i | (loopReads at: i) >= 2 and: [(cost at: i) >= 32]].
	candidates := ((1 to: names size) select: [:i |
		(excluded at: i) isNil and: [(uses at: i) notNil and: [
			(hot at: i) or: [(liveCalls at: i) isNil]]]]) asArray.
	candidates sort: [:a :b |
		(hot at: a) = (hot at: b)
			ifTrue: [(cost at: a) = (cost at: b) ifTrue: [a < b] ifFalse: [(cost at: a) > (cost at: b)]]
			ifFalse: [hot at: a]].
	candidates isEmpty ifTrue: [^{assignment. preserves}].
	occupants := registers collect: [:r | Array new: events size withAll: 0].
	candidates do: [:i |
		| preferred slot name |
		name := names at: i.
		preferred := parameters indexOf: name.
		preferred := preferred > 0 ifTrue: [registers indexOf: (incoming at: preferred)] ifFalse: [0].
		slot := (preferred > 0 and: [self canFit: i in: (occupants at: preferred)])
			ifTrue: [preferred]
			ifFalse: [(1 to: registers size) detect: [:r | self canFit: i in: (occupants at: r)] ifNone: [0]].
		slot > 0 ifTrue: [
			| register |
			register := registers at: slot.
			self reserve: i in: (occupants at: slot).
			assignment at: name put: register.
			(liveCalls at: i) ifNotNil: [:calls |
				calls do: [:site | (preserves at: site ifAbsentPut: [Set new]) add: register]]]].
	callSites keysDo: [:site | preserves at: site ifAbsentPut: [#()]].
	^{assignment. preserves}
!
canFit: index in: occupants
	| point start |
	"Fenwick tree: an interval conflicts iff the maximum end among starts
	 no later than this interval''s end reaches its start. Both queries and insertions are logarithmic."
	start := starts at: index.
	point := ends at: index.
	[point > 0] whileTrue: [
		(occupants at: point) >= start ifTrue: [^false].
		point := point - (point bitAnd: point negated)].
	^true
!
reserve: index in: occupants
	| point end |
	point := starts at: index.
	end := ends at: index.
	[point <= occupants size] whileTrue: [
		occupants at: point put: (end max: (occupants at: point)).
		point := point + (point bitAnd: point negated)]
!
extendIntervals
	| seen pending |
	seen := Array new: events size.
	pending := OrderedCollection new.
	uses doWithIndex: [:reads :index |
		reads ifNotNil: [
			self extendInterval: index from: reads seen: seen pending: pending.
			[pending isEmpty] whileFalse: [pending removeLast]]]
!
extendInterval: index from: reads seen: seen pending: pending
	| first last budget point pred event calls |
	first := starts at: index.
	last := ends at: index.
	"Propagate each use backward to its reaching definitions. Bound work by the
	 number of uses, widening this interval if a large live region is expensive."
	budget := 256 + (reads size * 8).
	pending addAll: reads.
	[pending isEmpty] whileFalse: [
		point := pending removeLast.
		(seen at: point) = index ifFalse: [
			seen at: point put: index.
			first := first min: point.
			last := last max: point.
			event := events at: point.
			(clobber notNil and: [event isKindOf: CCall]) ifTrue: [
				calls ifNil: [calls := IdentitySet new. liveCalls at: index put: calls].
				calls add: event].
			event = index negated ifFalse: [
				pred := predecessors at: point.
				pred isInteger
					ifTrue: [
						pred > 0
							ifTrue: [
								budget := budget - 1.
								pending add: pred]
							ifFalse: [
								(clobber notNil and: [(starts at: index) ~= 1]) ifTrue: [
									excluded at: index put: true]]]
					ifFalse: [
						budget := budget - pred size.
						budget >= 0 ifTrue: [pending addAll: pred]].
				budget < 0 ifTrue: [
					"The interval can widen, but there is no proven save set."
					clobber ifNotNil: [excluded at: index put: true].
					first := 1.
					last := events size.
					starts at: index put: first.
					ends at: index put: last.
					^self]]]].
	starts at: index put: first.
	ends at: index put: last
! !

!LTNativeAllocation methodsFor: 'graph'!
point: event
	events add: event.
	predecessors add: current.
	^current := events size
!
addPredecessor: from to: to
	| existing |
	from = 0 ifTrue: [^self].
	existing := predecessors at: to.
	existing isInteger
		ifTrue: [
			from = existing ifTrue: [^self].
			existing = 0
				ifTrue: [predecessors at: to put: from]
				ifFalse: [predecessors at: to put: (OrderedCollection with: existing with: from)]]
		ifFalse: [existing add: from]
!
merge: from
	from = current ifTrue: [^self].
	current = 0 ifTrue: [current := from. ^self].
	from > 0 ifTrue: [self addPredecessor: from to: (self point: 0)]
!
mergeAll: incoming
	incoming isEmpty ifTrue: [^self].
	self point: 0.
	incoming do: [:from | self addPredecessor: from to: current]
!
jumpTo: name
	(jumps at: name ifAbsentPut: [OrderedCollection new]) add: current.
	current := 0
!
resolveJumps
	dispatches keysAndValuesDo: [:name :origins |
		| hub |
		"One join per immutable dispatch table, not an edge for every pair
		 of dispatch instruction and handler."
		current := 0.
		self mergeAll: origins.
		hub := current.
		((tables at: name) asSet) do: [:target |
			(jumps at: target ifAbsentPut: [OrderedCollection new]) add: hub]].
	jumps keysAndValuesDo: [:name :incoming |
		| target |
		target := labels at: name ifAbsent: [unknown := true. nil].
		target ifNotNil: [incoming do: [:from | self addPredecessor: from to: target]]]
!
indexOf: aVar
	aVar isGlobalReference ifTrue: [^nil].
	^indices at: aVar name ifAbsent: [nil]
!
variable: aVar definition: isDefinition
	| i type readPoints |
	i := self indexOf: aVar.
	i ifNil: [^self].
	type := aVar type.
	[type isKindOf: CTypedefType] whileTrue: [type := type base].
	(#('atomic_int' 'atomic_bool') includes: type name) ifTrue: [
		excluded at: i put: true.
		^self].
	self point: (isDefinition ifTrue: [i negated] ifFalse: [i]).
	(starts at: i) ifNil: [starts at: i put: current].
	ends at: i put: current.
	clobber ifNotNil: [
		references at: i put: (references at: i) + frequency.
		(depth > 0 and: [isDefinition not]) ifTrue: [loopReads at: i put: (loopReads at: i) + 1]].
	isDefinition
		ifTrue: [effects := effects + 1]
		ifFalse: [
			readPoints := uses at: i.
			readPoints ifNil: [uses at: i put: (readPoints := OrderedCollection new)].
			readPoints add: current]
! !

!LTNativeAllocation methodsFor: 'statements'!
alternative: block
	| old |
	old := frequency.
	frequency := (frequency // 2) max: 1.
	block value.
	frequency := old
!
statement: node
	node ifNil: [^self].
	(node isKindOf: CBlock) ifTrue: [^node statements do: [:s | self statement: s]].
	(node isKindOf: CExprStatement) ifTrue: [^self expression: node expression].
	(node isKindOf: CIf) ifTrue: [
		self expression: node condition.
		^self alternative: [self branchThen: node thenBlock else: node elseBlock]].
	(node isKindOf: CFor) ifTrue: [
		self expression: node init.
		^self loop: node body condition: node condition step: node step].
	(node isKindOf: CWhile) ifTrue: [^self loop: node body condition: node condition step: nil].
	(node isKindOf: CSwitch) ifTrue: [^self switch: node].
	(node isKindOf: CReturn) ifTrue: [
		self expression: node expression.
		effects := effects + 1.
		^current := 0].
	(node isKindOf: CGoto) ifTrue: [^self goto: node].
	(node isKindOf: CLabel) ifTrue: [
		effects := effects + 1.
		^labels at: node name put: (self point: 0)].
	(node isKindOf: CBreak) ifTrue: [
		effects := effects + 1.
		breaks ifNil: [unknown := true] ifNotNil: [breaks add: current].
		^current := 0].
	(node isKindOf: CComment) ifFalse: [unknown := true]
!
branchThen: thenBlock else: elseBlock
	| fork first firstBlock secondBlock |
	fork := current.
	(elseBlock isNil or: [elseBlock isEmpty]) ifTrue: [
		self statement: thenBlock.
		^self merge: fork].
	thenBlock isEmpty ifTrue: [
		self statement: elseBlock.
		^self merge: fork].
	firstBlock := thenBlock.
	secondBlock := elseBlock.
	(thenBlock endsControlFlow not and: [elseBlock endsControlFlow]) ifTrue: [
		firstBlock := elseBlock.
		secondBlock := thenBlock].
	self statement: firstBlock.
	first := current.
	current := fork.
	"An arm with no emitted jump can fall into the next arm."
	firstBlock endsControlFlow ifTrue: [self merge: first].
	self statement: secondBlock.
	self merge: first
!
loop: body condition: condition step: step
	| top test oldBreaks loopBreaks oldFrequency |
	oldFrequency := frequency.
	frequency := frequency * 4 min: 4096.
	depth := depth + 1.
	effects := effects + 1.
	top := self point: 0.
	self expression: condition.
	test := current.
	oldBreaks := breaks.
	loopBreaks := OrderedCollection new.
	breaks := loopBreaks.
	self statement: body.
	breaks := oldBreaks.
	self expression: step.
	self addPredecessor: current to: top.
	current := condition isNil
		ifTrue: [body endsControlFlow ifTrue: [current] ifFalse: [0]]
		ifFalse: [test].
	self mergeAll: loopBreaks.
	depth := depth - 1.
	frequency := oldFrequency
!
switch: node
	| fork oldBreaks |
	self expression: node expression.
	fork := current.
	oldBreaks := breaks.
	breaks := OrderedCollection new.
	self statement: node defaultBlock.
	(node defaultBlock isNil or: [node defaultBlock endsControlFlow not]) ifTrue: [
		breaks add: current.
		current := 0].
	node cases do: [:case |
		self merge: fork.
		self statement: case value.
		case value endsControlFlow ifFalse: [
			breaks add: current.
			current := 0]].
	self mergeAll: breaks.
	breaks := oldBreaks
!
goto: node
	| target base |
	effects := effects + 1.
	target := node computed.
	target ifNil: [^self jumpTo: node label].
	(target isKindOf: CLabelAddress) ifTrue: [^self jumpTo: target targetLabel].
	self expression: target.
	(target isKindOf: CIndex)
		ifTrue: [
			base := target base.
			((base isKindOf: CVarRef) and: [base isGlobalReference not and: [tables includesKey: base name]])
				ifTrue: [(dispatches at: base name ifAbsentPut: [OrderedCollection new]) add: current]
				ifFalse: [unknown := true]]
		ifFalse: [unknown := true].
	current := 0
! !

!LTNativeAllocation methodsFor: 'expressions'!
expression: node
	| fork other op |
	node ifNil: [^self].
	(node isKindOf: CVarRef) ifTrue: [
		(node type isArray or: [node type isFunction]) ifTrue: [^self address: node].
		^self variable: node definition: false].
	(node isKindOf: CBinary) ifTrue: [^self binary: node].
	(node isKindOf: CUnary) ifTrue: [
		op := node operator.
		op = '&' ifTrue: [^self address: node operand].
		^self expression: node operand].
	(node isKindOf: CCast) ifTrue: [^self expression: node operand].
	(node isKindOf: CCall) ifTrue: [^self call: node].
	(node isKindOf: CConditional) ifTrue: [
		self expression: node condition.
		fork := current.
		self alternative: [self expression: node trueExpression].
		other := current.
		current := fork.
		self alternative: [self expression: node falseExpression].
		^self merge: other].
	(node isKindOf: CStatementExpr) ifTrue: [
		self statement: node block.
		^self expression: node result].
	((node isKindOf: CIndex) or: [node isKindOf: CMember]) ifTrue: [^self address: node].
	((node isKindOf: CConst) or: [(node isKindOf: CRaw) or: [
		(node isKindOf: CLabelAddress) or: [node isKindOf: CSizeOf]]]) ifFalse: [unknown := true]
!
binary: node
	| left right op short |
	left := node left.
	right := node right.
	op := node operator.
	(#('=' '+=' '-=') includes: op) ifTrue: [^self assignment: node].
	(#('&&' '||') includes: op) ifTrue: [
		self expression: left.
		short := current.
		self alternative: [self expression: right].
		^self merge: short].
	^self operands: left and: right
!
operands: left and: right
	((self isLeaf: left) and: [self isLeaf: right]) ifTrue: [
		self expression: left.
		^self expression: right].
	self unordered: [self expression: left] and: [self expression: right]
!
isLeaf: node
	^(node isKindOf: CVarRef) or: [(node isKindOf: CConst) or: [node isKindOf: CRaw]]
!
unordered: first and: second
	| before fork exitFirst enterSecond exitSecond |
	before := effects.
	fork := self point: 0.
	first value.
	exitFirst := current.
	enterSecond := self point: 0.
	second value.
	exitSecond := current.
	effects = before ifTrue: [^self].
	"Back to the fork after either operand: all orders, including skipping
	 operands an intrinsic may not evaluate. Most expressions only read locals."
	self addPredecessor: fork to: enterSecond.
	self addPredecessor: exitFirst to: fork.
	self addPredecessor: exitSecond to: fork.
	self merge: fork
!
assignment: node
	| left right |
	left := node left.
	right := node right.
	(left isVariable and: [left type isScalar]) ifTrue: [
		node operator = '='
			ifTrue: [self expression: right]
			ifFalse: [self unordered: [self variable: left definition: false] and: [self expression: right]].
		^self variable: left definition: true].
	self unordered: [self address: left] and: [self expression: right]
!
address: node
	| i |
	(node isKindOf: CVarRef) ifTrue: [
		i := self indexOf: node.
		i ifNotNil: [excluded at: i put: true].
		^self].
	(node isKindOf: CUnary) ifTrue: [^self expression: node operand].
	(node isKindOf: CIndex) ifTrue: [^self operands: node base and: node index].
	(node isKindOf: CMember) ifTrue: [
		node isArrow ifTrue: [^self expression: node base].
		^self address: node base]
!
call: node
	| function args before fork regions entry actual |
	function := node function.
	args := node arguments.
	actual := clobber notNil and: [clobber value: function].
	(actual not and: [function isString and: [args size <= 1]]) ifTrue: [
		args isEmpty ifTrue: [^self].
		"Single-operand intrinsics may skip evaluation as well."
		^self unordered: [self expression: args first] and: []].
	before := effects.
	fork := self point: 0.
	regions := OrderedCollection new.
	function isString ifFalse: [
		self expression: function.
		regions add: fork -> current].
	args do: [:arg |
		entry := self point: 0.
		self expression: arg.
		regions add: entry -> current].
	effects = before ifFalse: [
		regions do: [:region |
			region key = fork ifFalse: [self addPredecessor: fork to: region key].
			self addPredecessor: region value to: fork].
		self merge: fork].
	actual ifTrue: [
		callSites at: node put: (callSites at: node ifAbsent: [0]) + frequency.
		self point: node.
		effects := effects + 1]
! !
