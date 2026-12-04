Object subclass: #LTNativeJoinAllocation
	instanceVariableNames: 'graph target registers tracked reads outgoing exitDead useful'
	classVariableNames: ''
	package: 'VM-Translator'!

LTNativeJoinAllocation comment: 'I solve bounded live-in and dirty sets on the CFG, rename logical locals to typed values, and allocate their block arguments and value intervals. No target code is emitted until every edge and block is assigned.'!

!LTNativeJoinAllocation methodsFor: 'planning'!
prepare: aGraph on: aTarget
	graph := aGraph.
	target := aTarget.
	registers := target registers.
	registers size < 2 ifTrue: [^false].
	tracked := Set new.
	reads := IdentityDictionary new.
	outgoing := IdentityDictionary new.
	useful := false.
	self collectLocalUses.
	tracked isEmpty ifTrue: [^false].
	"An external edge can re-enter at an opaque label and read a
	 canonical home before any modeled successor."
	exitDead := (graph blocks anySatisfy: [:block |
		block legacy notNil and: [target hasNamedEntryIn: block legacy]])
		ifTrue: [Set new]
		ifFalse: [tracked select: [:name |
			(graph local: name) second notNil and: [target isWindowLocal: name]]].
	self solveDirty.
	self solveLive.
	self checkWindowEntries ifTrue: [self solveLive].
	self createParameters ifFalse: [^false].
	graph blocks do: [:block | (self rename: block) ifFalse: [^false]].
	^graph blocks allSatisfy: [:block | self prepareEdges: block]
!
assign
	self assignParameters ifFalse: [^false].
	graph blocks do: [:block |
		(block == graph blocks first or: [block name notNil]) ifTrue: [self canonicalEntry: block]].
	graph blocks do: [:block |
		(self assignValues: block) ifFalse: [^false].
		(self assignEdges: block) ifFalse: [^false]].
	^useful
!
collectLocalUses
	graph blocks do: [:block |
		| exposed |
		exposed := Set new.
		reads at: block put: exposed.
		outgoing at: block put: Set new.
		block steps do: [:step |
			step opcode == #get ifTrue: [
				(block definitions includes: step detail) ifFalse: [exposed add: step detail]].
			step opcode == #put ifTrue: [
				block definitions add: step detail.
				tracked add: step detail]]].
	reads keysAndValuesDo: [:block :set | reads at: block put: (set select: [:name | tracked includes: name])]
!
solveDirty
	| again |
	[
		again := false.
		graph blocks do: [:block |
			block legacy ifNil: [
				| result |
				result := (outgoing at: block) addAll: block dirty; addAll: block definitions; yourself.
				block edges do: [:edge |
					(self canonical: edge target)
						ifFalse: [
							| dirty before |
							dirty := edge target dirty.
							before := dirty size.
							dirty addAll: result.
							dirty size > before ifTrue: [again := true]]]]].
		again
	] whileTrue
!
canonical: block
	^block == graph exit or: [block legacy notNil or: [
		block terminator notNil and: [block terminator first == #external]]]
!
writeNames: edge
	(self canonical: edge target) ifFalse: [^#()].
	^(outgoing at: edge origin) select: [:name |
		(graph local: name) second notNil and: [
			edge target legacy notNil or: [(exitDead includes: name) not]]]
!
solveLive
	| again |
	graph blocks do: [:block | block live addAll: (reads at: block)].
	[
		again := false.
		graph blocks reverseDo: [:block |
			block legacy ifNil: [
				| before |
				before := block live size.
				block edges do: [:edge |
					((self canonical: edge target)
						ifTrue: [self writeNames: edge]
						ifFalse: [edge target live]) do: [:name |
							(block definitions includes: name) ifFalse: [block live add: name]]].
				block live size > before ifTrue: [again := true]]].
		again
	] whileTrue
!
checkWindowEntries
	"All references of these names are in the window. A path leaving
	 can observe the old value only by entering at an exposed use."
	| before |
	before := exitDead size.
	graph blocks do: [:block |
		(block == graph blocks first or: [block name notNil]) ifTrue: [
			block live do: [:name | exitDead remove: name ifAbsent: []]]].
	^exitDead size ~= before
!
createParameters
	graph names do: [:name |
		graph blocks do: [:block |
			(block live includes: name) ifTrue: [
				| typeHome |
				typeHome := graph local: name.
				typeHome second ifNil: [^false].
				block parameters add: (LTNativeJoinValue op: #parameter type: typeHome first inputs: #() detail: name)]]].
	^true
!
assignParameters
	graph names do: [:name |
		| forbidden color |
		forbidden := Set new.
		graph blocks do: [:block |
			(block live includes: name) ifTrue: [
				block parameters do: [:parameter |
					parameter binding ifNotNil: [:reg | forbidden add: reg]]]].
		color := registers detect: [:reg | (forbidden includes: reg) not] ifNone: [nil].
		graph blocks do: [:block |
			(block live includes: name) ifTrue: [
				color ifNil: [^false].
				(block parameters detect: [:parameter | parameter detail = name]) binding: color]]].
	^true
! !

!LTNativeJoinAllocation methodsFor: 'renaming'!
rename: block
	| versions value |
	versions := Dictionary new.
	block versions: versions.
	block parameters do: [:parameter | versions at: parameter detail put: parameter].
	block steps do: [:step |
		step opcode == #get ifTrue: [
			value := versions at: step detail ifAbsent: [nil].
			value
				ifNil: [
					value := (graph local: step detail) second.
					value ifNil: [^false].
					step readHome: value]
				ifNotNil: [
					(target exact: step type with: value type) ifFalse: [^false].
					step alias: value]].
		step opcode == #put ifTrue: [versions at: step detail put: step inputs first].
		step opcode == #alias ifTrue: [step alias: step inputs first].
		step opcode == #register ifTrue: [
			value := step inputs first root.
			(value opcode == #constant and: [target immediate: value detail]) ifFalse: [step alias: value]]].
	^true
!
prepareEdges: block
	block edges do: [:edge |
		| arguments |
		arguments := OrderedCollection new.
		edge target parameters do: [:parameter |
			| value name |
			name := parameter detail.
			value := block versions at: name ifAbsent: [
				block legacy ifNil: [^false].
				self canonicalValue: parameter].
			(target exact: value type with: parameter type) ifFalse: [^false].
			arguments add: value].
		edge arguments: arguments.
		graph names do: [:name |
			((self writeNames: edge) includes: name) ifTrue: [
				| value |
				value := block versions at: name ifAbsent: [^false].
				edge writes add: {(graph local: name) second. value}]]].
	^true
!
canonicalEntry: block
	| edge values |
	edge := LTNativeJoinEdge from: nil to: block.
	values := block parameters collect: [:parameter | self canonicalValue: parameter].
	edge arguments: values.
	edge copies: ((1 to: values size) collect: [:i |
		| parameter |
		parameter := block parameters at: i.
		{parameter binding. (values at: i) binding. parameter type}]).
	block entry: edge
!
canonicalValue: parameter
	| value |
	value := LTNativeJoinValue op: #entry type: parameter type inputs: #() detail: parameter detail.
	value binding: (graph local: parameter detail) second.
	^value
! !

!LTNativeJoinAllocation methodsFor: 'value locations'!
assignValues: block
	| active preferences fixed end term |
	active := Dictionary new.
	preferences := IdentityDictionary new.
	block parameters do: [:parameter | active at: parameter binding put: parameter].
	end := block steps size + 1.
	term := block terminator.
	block terminatorInputsDo: [:value | value root useAt: end].
	block edgeInputsDo: [:value | value root useAt: end].
	(term first == #return and: [term second notNil]) ifTrue: [
		preferences at: term second root put: '%rax'].
	block edges do: [:edge |
		edge arguments with: edge target parameters do: [:value :parameter |
			preferences at: value root ifAbsentPut: [parameter binding]]].
	block steps size to: 1 by: -1 do: [:i |
		| step |
		step := block steps at: i.
		(self needed: step) ifTrue: [step inputs do: [:input | input root useAt: i]]].
	fixed := self constrainFixed: block.
	fixed ifNil: [^false].
	block steps doWithIndex: [:step :i |
		(self needed: step) ifTrue: [
			(self assign: step at: i active: active prefer: preferences fixed: fixed) ifFalse: [^false]]].
	term first == #maskBranch ifTrue: [^self admitsMaskTail: term fourth root in: block active: active end: end].
	^true
!
admitsMaskTail: source in: block active: active end: end
	"Selection replaces the last allocating step with a flag use. Keep
	 the original admission: the AND needed one temporary, possibly its
	 own input if that input did not also leave on an edge."
	(registers anySatisfy: [:reg | self canUse: reg at: end - 1 active: active excluding: nil]) ifTrue: [^true].
	(registers includes: source binding) ifFalse: [^false].
	block edgeInputsDo: [:value | value root == source ifTrue: [^false]].
	^true
!
constrainFixed: block
	| reads forced preceding |
	reads := Dictionary new.
	forced := IdentityDictionary new.
	preceding := nil.
	block steps doWithIndex: [:step :index |
		(self needed: step) ifTrue: [
			step opcode == #fixed ifTrue: [
				reads at: step detail put: ((reads at: step detail ifAbsent: [0]) max: step last)].
			step opcode == #writeFixed ifTrue: [
				| source last |
				source := step inputs first root.
				last := reads at: step detail ifAbsent: [0].
				last > index ifTrue: [^nil].
				(source == preceding and: [source last = index and: [
					(#(#load #home #address #convert) includes: source opcode)]]) ifTrue: [
						forced at: source put: step detail]].
			preceding := step]].
	^forced
!
needed: value
	^value root == value and: [
		value opcode ~~ #put and: [value last > 0 or: [#(#load #store #writeFixed) includes: value opcode]]]
!
assign: step at: index active: active prefer: preferences fixed: forced
	| forbidden preferred first register |
	(#(#store #writeFixed) includes: step opcode) ifTrue: [^true].
	(forced at: step ifAbsent: [nil]) ifNotNil: [:location | step binding: location. ^true].
	step opcode == #fixed ifTrue: [step binding: step detail. ^true].
	(step opcode == #constant and: [target immediate: step detail]) ifTrue: [
		step binding: '$' , step detail printString.
		^true].
	(step opcode == #binary and: [#('<<' '>>') includes: step detail]) ifTrue: [
		(step inputs second root binding beginsWith: '$') ifFalse: [^false]].
	forbidden := (step opcode == #binary and: [step inputs first root ~~ step inputs second root])
		ifTrue: [step inputs second root binding]
		ifFalse: [nil].
	preferred := preferences at: step ifAbsent: [nil].
	register := nil.
	(self canUse: preferred at: index active: active excluding: forbidden) ifTrue: [register := preferred].
	(register isNil and: [step inputs notEmpty]) ifTrue: [
		first := step inputs first root binding.
		(self canUse: first at: index active: active excluding: forbidden) ifTrue: [register := first]].
	register ifNil: [
		register := registers detect: [:r | self canUse: r at: index active: active excluding: forbidden]
			ifNone: [^false]].
	step binding: register.
	active at: register put: step.
	^true
!
canUse: register at: index active: active excluding: forbidden
	| value |
	(register isNil or: [register = forbidden or: [(registers includes: register) not]]) ifTrue: [^false].
	value := active at: register ifAbsent: [nil].
	^value isNil or: [value last <= index]
!
assignEdges: block
	block edges do: [:edge |
		| moves |
		moves := OrderedCollection new.
		edge arguments with: edge target parameters do: [:value :parameter |
			| source |
			source := value root binding.
			source = parameter binding
				ifTrue: [
					((#(#load #binary #address #convert #unary #compare) includes: value root opcode)
						and: [block edges size > 1 or: [
							edge target name notNil or: [self join: edge target]]]) ifTrue: [useful := true]]
				ifFalse: [moves add: {parameter binding. source. parameter type}]].
		edge copies: (self parallelCopies: moves)].
	^true
!
join: block
	| count |
	count := 0.
	graph blocks do: [:source |
		source edges do: [:edge |
			edge target == block ifTrue: [count := count + 1. count > 1 ifTrue: [^true]]]].
	^false
! !

!LTNativeJoinAllocation methodsFor: 'parallel copies'!
parallelCopies: moves
	"Each destination is unique. Acyclic tails run first. A register
	 cycle is a sequence of swaps; no scratch or flags are needed."
	| pending result ready move destination source |
	pending := moves asOrderedCollection copy.
	result := OrderedCollection new.
	[pending notEmpty] whileTrue: [
		ready := pending detect: [:candidate |
			pending noneSatisfy: [:other | other second = candidate first]] ifNone: [nil].
		ready
			ifNotNil: [pending remove: ready. result add: ready]
			ifNil: [
				move := pending removeFirst.
				destination := move first.
				source := move second.
				result add: {destination. source. #swap}.
				pending := pending collect: [:other |
					{other first.
						other second = destination
							ifTrue: [source]
							ifFalse: [other second = source ifTrue: [destination] ifFalse: [other second]].
						other third}].
				pending := pending reject: [:entry | entry first = entry second]]].
	^result
! !
