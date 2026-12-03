Object subclass: #LTNativeRecursiveExpansion
	instanceVariableNames: 'function parameters locals guard limit counter definitions budget fallback calls'
	classVariableNames: ''
	package: 'VM-Translator'!

LTNativeRecursiveExpansion comment: 'I partially evaluate a small, pure recursive function for arguments close to its base case.'!

!LTNativeRecursiveExpansion methodsFor: 'expanding'!
variantsOf: aTCFunction parameters: names guard: aGuard limit: aLimit
	| variants body initial depthType variant |
	function := aTCFunction function.
	parameters := names with: function functionType parameterTypes collect: [:n :t | CVarRef name: n type: t].
	locals := Dictionary new.
	guard := aGuard.
	limit := aLimit.
	body := aTCFunction body.
	(body statements size between: 1 and: 5) ifFalse: [^#()].
	(function functionType returnType isInteger and: [parameters allSatisfy: [:p | p type isInteger]]) ifFalse: [^#()].
	aTCFunction locals do: [:d |
		(d isStatic or: [d initializer notNil or: [d type isInteger not]]) ifTrue: [^#()].
		locals at: d name put: d type].
	initial := Dictionary new.
	parameters do: [:p | initial at: p name put: p].
	depthType := (initial at: guard condition left name) type.
	variants := OrderedCollection new.
	"Bound typed expression visits across all expanded copies."
	budget := 2048.
	fallback := [^variants].
	1 to: 5 do: [:offset |
		| depth value |
		depth := limit + offset.
		(depthType wrap: depth) = depth ifFalse: [^variants].
		definitions := OrderedCollection new.
		counter := 0.
		calls := 0.
		value := self expand: body at: depth bindings: initial copy.
		calls = 0 ifTrue: [^variants].
		variant := self lower: value.
		variants add: depth -> variant].
	^variants
!
expand: aBody at: depth bindings: bindings
	| value |
	bindings at: guard condition left name put: (CConst value: depth type: guard condition left type).
	depth <= limit ifTrue: [
		^self rewrite: guard thenBlock statements first expression bindings: bindings body: aBody].
	aBody statements allButLast do: [:s |
		| node target ref |
		(s isKindOf: CExprStatement) ifFalse: [fallback value].
		node := s expression.
		((node isKindOf: CBinary) and: [node operator = '=']) ifFalse: [fallback value].
		target := node left.
		((target isKindOf: CVarRef) and: [target isGlobalReference not and: [
			(locals includesKey: target name) and: [(bindings includesKey: target name) not]]]) ifFalse: [fallback value].
		ref := self rewrite: node right bindings: bindings body: aBody.
		value := self convert: ref to: (locals at: target name).
		bindings at: target name put: (self bind: value)].
	(aBody statements last isKindOf: CReturn) ifFalse: [fallback value].
	value := self rewrite: aBody statements last expression bindings: bindings body: aBody.
	^self convert: value to: function functionType returnType
!
rewrite: node bindings: bindings body: aBody
	budget := budget - 1.
	(budget < 0 or: [node isNil or: [node type isNil or: [node type isInteger not]]]) ifTrue: [fallback value].
	(node isKindOf: CConst) ifTrue: [
		node value isInteger ifFalse: [fallback value].
		^node].
	(node isKindOf: CVarRef) ifTrue: [
		node isGlobalReference ifTrue: [fallback value].
		^bindings at: node name ifAbsent: [fallback value]].
	(node isKindOf: CBinary) ifTrue: [
		(#('+' '-' '*' '|' '^' '&' '<<' '>>') includes: node operator) ifFalse: [fallback value].
		^CBinary operator: node operator
			left: (self rewrite: node left bindings: bindings body: aBody)
			right: (self rewrite: node right bindings: bindings body: aBody) type: node type].
	(node isKindOf: CCast) ifTrue: [
		^self convert: (self rewrite: node operand bindings: bindings body: aBody) to: node type].
	(node isKindOf: CCall) ifTrue: [^self expandCall: node bindings: bindings body: aBody].
	^fallback value
!
expandCall: aCall bindings: bindings body: aBody
	| args nested depthArg step next depthType |
	args := aCall arguments.
	(aCall function = function cName and: [args size = parameters size]) ifFalse: [fallback value].
	calls := calls + 1.
	nested := Dictionary new.
	parameters with: args do: [:p :a |
		p name = guard condition left name
			ifTrue: [depthArg := a. depthType := p type]
			ifFalse: [nested at: p name put: (self bind: (self convert:
				(self rewrite: a bindings: bindings body: aBody) to: p type))]].
	((depthArg isKindOf: CBinary) and: [depthArg operator = '-' and: [depthArg type = depthType]]) ifFalse: [fallback value].
	((depthArg left isKindOf: CVarRef) and: [depthArg left isGlobalReference not and: [
		depthArg left name = guard condition left name]]) ifFalse: [fallback value].
	step := depthArg right.
	((step isKindOf: CConst) and: [step type isInteger and: [step type size <= depthType size and: [step type isSigned = depthType isSigned and: [step value isInteger]]]]) ifFalse: [fallback value].
	step := step type wrap: step value.
	step > 0 ifFalse: [fallback value].
	next := (bindings at: depthArg left name) value - step.
	(depthType wrap: next) = next ifFalse: [fallback value].
	^self bind: (self expand: aBody at: next bindings: nested)
!
convert: value to: type
	value type = type ifTrue: [^value].
	(value isKindOf: CConst) ifTrue: [^CConst value: (type wrap: (value type wrap: value value)) type: type].
	^CCast to: type operand: value
!
bind: value
	| name ref |
	((value isKindOf: CConst) or: [value isKindOf: CVarRef]) ifTrue: [^value].
	[counter := counter + 1.
	 name := '_lt_expand_' , counter printString.
	 parameters anySatisfy: [:p | p name = name]] whileTrue.
	ref := CVarRef name: name type: value type.
	definitions add: ref -> value.
	^ref
! !

!LTNativeRecursiveExpansion methodsFor: 'lowering'!
lower: result
	| uses live free declarations body count release rhs virtual physical |
	uses := IdentityDictionary new.
	live := IdentityDictionary new.
	free := Dictionary new.
	declarations := OrderedCollection new.
	body := CBlock new.
	count := [:ref | uses at: ref put: (uses at: ref ifAbsent: [0]) + 1. ref].
	"Count only values that contribute to the result."
	self mapRefsIn: result do: count.
	definitions reverseDo: [:d |
		(uses includesKey: d key) ifTrue: [self mapRefsIn: d value do: count]].
	release := [:ref | | current remaining |
		current := live at: ref ifAbsent: [ref].
		remaining := (uses at: ref) - 1.
		uses at: ref put: remaining.
		(remaining = 0 and: [live includesKey: ref]) ifTrue: [
			(free at: current type ifAbsentPut: [OrderedCollection new]) add: current].
		current].
	definitions do: [:d |
		virtual := d key.
		(uses includesKey: virtual) ifTrue: [
			rhs := self mapRefsIn: d value do: release.
			physical := (free at: virtual type ifAbsentPut: [OrderedCollection new])
				ifEmpty: [
					declarations add: (CDeclaration name: virtual name type: virtual type initializer: nil).
					virtual]
				ifNotEmpty: [:available | available removeLast].
			live at: virtual put: physical.
			body add: (CExprStatement expression: (CBinary operator: '=' left: physical right: rhs type: virtual type))]].
	body add: (CReturn expression: (self mapRefsIn: result do: release)).
	^TCFunction new setFunction: function locals: declarations body: body; yourself
!
mapRefsIn: node do: aBlock
	(node isKindOf: CConst) ifTrue: [^node].
	(node isKindOf: CVarRef) ifTrue: [^aBlock value: node].
	(node isKindOf: CCast) ifTrue: [^CCast to: node type operand: (self mapRefsIn: node operand do: aBlock)].
	^CBinary operator: node operator
		left: (self mapRefsIn: node left do: aBlock)
		right: (self mapRefsIn: node right do: aBlock) type: node type
! !
