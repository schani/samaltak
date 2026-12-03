Object subclass: #LTNativeOutliner
	instanceVariableNames: 'translator selected reserved variants candidates sites census nameIndex'
	classVariableNames: ''
	package: 'VM-Translator'!

LTNativeOutliner comment: 'I census retained inline expansions before selecting private calls for the final typed lowering. A site is a span of original statement identities, not a wrapper which could change the meaning of an empty or single-expression block.'!

!LTNativeOutliner methodsFor: 'initialization'!
setTranslator: aTranslator selected: classes
	translator := aTranslator.
	selected := classes.
	variants := IdentityDictionary new.
	candidates := OrderedCollection new.
	sites := IdentityDictionary new.
	census := true.
	nameIndex := 0
!
reserve: names
	reserved := names
! !

!LTNativeOutliner methodsFor: 'outlining'!
includesModule: aTModule
	^selected includes: aTModule moduleClass
!
isCensus
	^census
!
candidateFor: source bindings: bindings privateLocals: privateLocals from: caller
	"Inline argument preparation has already materialized everything except
	constants and variables; argument moves cannot re-read memory or reorder
	effects. Never turn a repeated read of one variable into distinct
	parameters: identity can affect early folding and temporary types."
	| key seen inputs signatures candidate |
	(source isInline and: [self includesModule: source module]) ifFalse: [^nil].
	(source ast source size between: 120 and: 4000) ifFalse: [^nil].
	key := OrderedCollection new.
	seen := Set new.
	inputs := OrderedCollection new.
	source arguments do: [:name |
		(bindings lookup: name) ifNotNil: [:binding |
			| value type |
			binding kind == #expr ifFalse: [^nil].
			value := binding expression.
			type := value type.
			(self supportsParameter: type) ifFalse: [^nil].
			value isConstant
				ifTrue: [
					(value value isInteger or: [value value isNil or: [type isBool]]) ifFalse: [^nil].
					key add: {type. value value}]
				ifFalse: [
					((value isKindOf: CVarRef) and: [value isGlobalReference not and: [
						privateLocals includes: value name]]) ifFalse: [^nil].
					(seen includes: value name) ifTrue: [^nil].
					seen add: value name.
					inputs add: name -> value.
					key add: type]]].
	inputs size > 6 ifTrue: [^nil].
	signatures := (variants at: source ifAbsentPut: [IdentityDictionary new])
		at: caller ifAbsentPut: [Dictionary new].
	candidate := signatures at: key asArray ifAbsent: [
		(census and: [signatures size < 96]) ifFalse: [^nil].
		candidate := LTNativeOutlineCandidate new setSource: source caller: caller bindings: bindings inputs: inputs; yourself.
		candidates add: candidate.
		signatures at: key asArray put: candidate].
	^candidate -> (inputs collect: [:each | each value]) asArray
!
supportsParameter: type
	| base |
	base := type.
	[
		(#('atomic_int' 'atomic_bool') includes: base name) ifTrue: [^false].
		(base isKindOf: CTypedefType) or: [base isConst]
	] whileTrue: [base := base base].
	^type isInteger or: [type isBool or: [type isPointer and: [type target isFunction not]]]
!
record: candidate statements: statements from: start
	"Block flattening can move these statements, but does not wrap or copy
	them. Only whole, surviving spans count. Empty expansions have no site."
	| length |
	length := statements size - start + 1.
	length = 0 ifTrue: [^self].
	(sites at: (statements at: start) ifAbsentPut: [OrderedCollection new])
		addFirst: {candidate. length. statements last}
!
call: tree arguments: args
	^CExprStatement expression: (CCall function: tree function cName arguments: args type: tree function returnType)
! !

!LTNativeOutliner methodsFor: 'selection'!
selectFrom: functions
	| counts |
	counts := self countsIn: functions collapsing: false.
	candidates do: [:each |
		| copies alias tree |
		copies := counts at: each ifAbsent: [0].
		copies >= 4 ifTrue: [
			alias := LTNativeOutlinedFunction new setSource: each source module: each caller
				name: self freshName inputs: each inputs void: (translator registry at: 'void'); yourself.
			tree := [(TCodeGenerator translator: translator inferring: false)
				generateOutline: alias source: each source bindings: each bindings]
				on: TranslationError do: [:e | e return: nil].
			(tree notNil and: [tree body endsControlFlow not]) ifTrue: [
				each consider: tree estimate: (self estimate: tree body) copies: copies]]].
	"An outlined ancestor removes its inlined descendants. Reject candidates
	that become too sparse; rejecting an ancestor can only uncover more uses."
	counts := self countsIn: functions collapsing: true.
	candidates do: [:each | each keepFor: (counts at: each ifAbsent: [0])].
	census := false.
	sites := nil.
	^self definitions
!
definitions
	^candidates select: [:each | each definition notNil] thenCollect: [:each | each definition]
!
pruneFrom: functions
	"Check actual retained calls again after final typed lowering."
	| counts changed |
	counts := Dictionary new.
	self definitions do: [:tree | counts at: tree function cName put: 0].
	functions do: [:f |
		(self includesModule: f function module) ifTrue: [
			LTNativeTreeTransform visit: f body do: [:node |
				(node isKindOf: CCall) ifTrue: [
					(counts at: node function ifAbsent: [nil]) ifNotNil: [:count |
						counts at: node function put: count + 1]]]]].
	changed := false.
	candidates do: [:each |
		each definition ifNotNil: [:tree |
			each keepFor: (counts at: tree function cName).
			each definition isNil ifTrue: [changed := true]]].
	^changed
!
countsIn: functions collapsing: collapsing
	| counts |
	counts := IdentityDictionary new.
	functions do: [:f |
		(self includesModule: f function module) ifTrue: [
			self countIn: f body collapsing: collapsing into: counts]].
	^counts
!
countIn: node collapsing: collapsing into: counts
	node isNil ifTrue: [^self].
	node class == CBlock ifTrue: [
		| statements i |
		statements := node statements.
		i := 1.
		[i <= statements size] whileTrue: [
			| stmt advance |
			stmt := statements at: i.
			advance := 0.
			(sites at: stmt ifAbsent: [#()]) do: [:site |
				| candidate limit |
				candidate := site first.
				limit := i + site second - 1.
				(advance = 0 and: [limit <= statements size and: [(statements at: limit) == site last]]) ifTrue: [
					collapsing
						ifTrue: [candidate definition notNil ifTrue: [
							counts at: candidate put: (counts at: candidate ifAbsent: [0]) + 1.
							advance := site second]]
						ifFalse: [counts at: candidate put: (counts at: candidate ifAbsent: [0]) + 1]]].
			advance = 0
				ifTrue: [self countIn: stmt collapsing: collapsing into: counts. i := i + 1]
				ifFalse: [i := i + advance]].
		^self].
	LTNativeTreeTransform map: node using: [:child | self countIn: child collapsing: collapsing into: counts. child]
!
freshName
	| name |
	[
		nameIndex := nameIndex + 1.
		name := 'lt_outline_' , nameIndex printString.
		reserved includes: name] whileTrue.
	reserved add: name.
	^name
!
estimate: body
	| estimate |
	estimate := 0.
	LTNativeTreeTransform visit: body do: [:node |
		(node isKindOf: CCall) ifTrue: [estimate := estimate + 5].
		((node isKindOf: CBinary) or: [(node isKindOf: CUnary) or: [node isKindOf: CIndex]]) ifTrue: [
			estimate := estimate + 3].
		((node isKindOf: CIf) or: [(node isKindOf: CVarRef) and: [node isGlobalReference]]) ifTrue: [
			estimate := estimate + 5]].
	^estimate
! !
