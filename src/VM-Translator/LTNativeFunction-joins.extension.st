!LTNativeFunction methodsFor: 'typed join planning'!
prepareJoinPlanning: body
	joinLowering := LTNativeJoinLowering new on: self types: types homes: locations escaped: addressed body: body
!
joinStatements: statements
	| start stop plan |
	joinLowering ifNil: [^statements do: [:s | self statement: s]].
	start := 1.
	[start <= statements size] whileTrue: [
		stop := self joinWindowEnd: statements from: start.
		plan := (self couldJoin: statements from: start to: stop)
			ifTrue: [joinLowering plan: statements from: start to: stop]
			ifFalse: [nil].
		plan
			ifNil: [
				self statement: (statements at: start).
				start := start + 1]
			ifNotNil: [
				joinLowering emit: plan.
				start := stop + 1]]
!
joinWindowEnd: statements from: start
	| limit targets lastTarget |
	limit := (start + 13) min: statements size.
	targets := Dictionary new.
	start to: limit do: [:i |
		| node |
		node := statements at: i.
		node class == CLabel ifTrue: [targets at: node name put: i]].
	targets isEmpty ifTrue: [^limit].
	lastTarget := start.
	start to: limit do: [:i |
		| node |
		node := statements at: i.
		(i > lastTarget and: [node class == CLabel and: [
			(statements at: i - 1) endsControlFlow]]) ifTrue: [^i - 1].
		(node class == CGoto and: [node computed isNil]) ifTrue: [
			lastTarget := lastTarget max: (targets at: node label ifAbsent: [0])]].
	^limit
!
couldJoin: statements from: start to: stop
	start to: stop do: [:i |
		| node |
		node := statements at: i.
		(#(CIf CLabel CGoto) includes: node class name) ifTrue: [^true].
		(node class == CExprStatement and: [
			node expression class == CBinary and: [
				node expression operator = '=' and: [
					node expression right class == CConditional]]]) ifTrue: [^true]].
	^false
!
legacyJoinStatement: node
	| saved |
	saved := joinLowering.
	joinLowering := nil.
	^[self statement: node] ensure: [joinLowering := saved]
!
resetJoinForwarding
	stackForwarding reset
! !
