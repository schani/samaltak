Object subclass: #LTNativeLocalForwarding
	instanceVariableNames: 'storage locals dispatch uses writes escapes'
	classVariableNames: ''
	package: 'VM-Translator'!

LTNativeLocalForwarding comment: 'I sink a single-use local definition into its use within one basic block, before register allocation.'!

!LTNativeLocalForwarding methodsFor: 'optimizing'!
optimize: aTCFunction parameters: parameterTypes
	| body |
	storage := Dictionary new.
	locals := Set new.
	dispatch := Set new.
	uses := Dictionary new.
	writes := Dictionary new.
	escapes := Set new.
	parameterTypes do: [:entry | storage at: entry key put: entry value].
	aTCFunction locals do: [:d |
		d class == CDeclaration ifFalse: [^aTCFunction].
		d isStatic
			ifTrue: [
				d initializer class == CDispatchTable ifFalse: [^aTCFunction].
				dispatch add: d name]
			ifFalse: [
				d initializer ifNotNil: [^aTCFunction].
				storage at: d name put: d type.
				locals add: d name]].
	(self countReferences: aTCFunction body) ifFalse: [^aTCFunction].
	locals := locals select: [:name |
		(uses at: name ifAbsent: [0]) = 1 and: [(writes at: name ifAbsent: [0]) = 1]].
	locals isEmpty ifTrue: [^aTCFunction].
	body := self forwardIn: aTCFunction body.
	body == aTCFunction body ifTrue: [^aTCFunction].
	^TCFunction new setFunction: aTCFunction function locals: aTCFunction locals body: body; yourself
!
countReferences: node
	| left name op |
	node isNil ifTrue: [^true].
	(self isVariableReference: node) ifTrue: [
		name := node name.
		uses at: name put: (uses at: name ifAbsent: [0]) + 1.
		^true].
	node class == CSwitch ifTrue: [
		"Case keys are metadata, not evaluated operands."
		(node cases allSatisfy: [:case | case key allSatisfy: [:key | key class == CConst]]) ifFalse: [^false]].
	node class == CBinary ifTrue: [
		op := node operator.
		(#('=' '+=' '-=') includes: op)
			ifTrue: [
				left := node left.
				(self isKnownLvalue: left) ifFalse: [^false].
				(self isVariableReference: left) ifTrue: [
					name := left name.
					writes at: name put: (writes at: name ifAbsent: [0]) + 1.
					op = '=' ifFalse: [self countReferences: left].
					^self countReferences: node right]]
			ifFalse: [((self plainBinaryOperators includes: op) or: [
				#('/' '%' '&&' '||') includes: op]) ifFalse: [^false]]].
	node class == CUnary ifTrue: [
		op := node operator.
		(#('+' '-' '*' '&' '~' '!!') includes: op) ifFalse: [^false].
		op = '&' ifTrue: [
			left := node operand.
			((self isKnownLvalue: left) or: [left class == CConst or: [left class == CSymbolAddress]])
				ifFalse: [^false].
			[left class == CMember and: [left isArrow not]] whileTrue: [left := left base].
			(self isVariableReference: left) ifTrue: [escapes add: left name]]].
	"Native emission treats only these raw nodes as literal constants or a trap."
	node class == CRaw ifTrue: [
		^node text = '__builtin_unreachable()' or: [
			(LTNativeLinuxABI macro: node text ifAbsent: [nil]) notNil]].
	LTNativeTreeTransform map: node using: [:child |
		(self countReferences: child) ifFalse: [^false].
		child] ifUnknown: [^false].
	^true
!
forwardIn: node
	| pair tail |
	node class == CBlock ifTrue: [^(self forwardBlock: node endingWith: nil) first].
	node class == CStatementExpr ifTrue: [
		"Treat the result as an extra use in its own block, not in its parent's block."
		tail := node result ifNotNil: [:value | CReturn expression: value].
		pair := self forwardBlock: node block endingWith: tail.
		(pair first == node block and: [pair second == tail]) ifTrue: [^node].
		^CStatementExpr block: pair first result: (pair second ifNotNil: [:s | s expression]) type: node type].
	^LTNativeTreeTransform map: node using: [:child | self forwardIn: child]
!
forwardBlock: block endingWith: tail
	| old statements result |
	old := block statements.
	statements := (old collect: [:statement | self forwardIn: statement]) asArray.
	tail ifNotNil: [statements := statements copyWith: (self forwardIn: tail)].
	self forwardStatements: statements.
	result := tail ifNotNil: [statements last].
	1 to: old size do: [:i |
		(old at: i) == (statements at: i) ifFalse: [
			tail ifNotNil: [statements := statements allButLast].
			^{CBlock new addAll: (statements reject: [:s | s isNil]); yourself. result}]].
	^{block. result}
!
forwardStatements: statements
	1 to: statements size - 1 do: [:i |
		| assignment var value deps cost |
		assignment := self assignmentOf: (statements at: i).
		assignment ifNotNil: [
			var := assignment left.
			value := assignment right.
			((self isPlainVariable: var) and: [locals includes: var name]) ifTrue: [
				cost := self valueCost: value budget: self motionBudget.
				cost ifNotNil: [
					deps := Set new.
					LTNativeTreeTransform visit: value do: [:child |
						(self isVariableReference: child) ifTrue: [deps add: child name]].
					(deps includes: var name) ifFalse: [
						"Preserve the assignment's narrowing or sign/boolean conversion."
						value type = var type ifFalse: [
							value := CCast to: var type operand: value.
							cost := cost + 1].
						self forward: var value: value cost: cost dependencies: deps from: i in: statements]]]]]
!
forward: var value: value cost: cost dependencies: deps from: i in: statements
	"Cross at most two independent, unobservable and nontrapping assignments."
	i + 1 to: (i + 3 min: statements size) do: [:j |
		| statement replacement assignment |
		statement := statements at: j.
		replacement := self replaceUseIn: statement of: var with: value budget: self motionBudget - cost + 1.
		replacement ~~ statement ifTrue: [
			statements at: i put: nil; at: j put: replacement.
			^self].
		assignment := self assignmentOf: statement.
		(assignment notNil and: [(self isPlainVariable: assignment left) and: [
			(deps includes: assignment left name) not and: [
				(self plainCost: assignment right budget: self motionBudget) notNil]]]) ifFalse: [^self]]
!
replaceUseIn: statement of: var with: value budget: budget
	| target assignment replaced |
	statement class == CExprStatement ifTrue: [
		assignment := self assignmentOf: statement.
		assignment ifNil: [^statement].
		((self isPlainVariable: assignment left) or: [
			(self addressCost: assignment left budget: self motionBudget) notNil]) ifFalse: [^statement].
		target := assignment right].
	"Only the eagerly evaluated operand, never a conditional arm or a loop test."
	statement class == CReturn ifTrue: [target := statement expression].
	statement class == CGoto ifTrue: [target := statement computed].
	statement class == CIf ifTrue: [target := statement condition].
	statement class == CSwitch ifTrue: [target := statement expression].
	(self valueCost: target budget: budget) ifNil: [^statement].
	replaced := self replace: var with: value inTree: target.
	replaced == target ifTrue: [^statement].
	assignment ifNotNil: [
		^CExprStatement expression: (CBinary operator: '=' left: assignment left right: replaced type: assignment type)].
	^LTNativeTreeTransform map: statement using: [:child | child == target ifTrue: [replaced] ifFalse: [child]]
!
replace: var with: value inTree: node
	(self isVariableReference: node) ifTrue: [
		^(node name = var name and: [node type = var type]) ifTrue: [value] ifFalse: [node]].
	^LTNativeTreeTransform map: node using: [:child | self replace: var with: value inTree: child]
! !

!LTNativeLocalForwarding methodsFor: 'classifying'!
assignmentOf: statement
	| expr |
	statement class == CExprStatement ifFalse: [^nil].
	expr := statement expression.
	^(expr class == CBinary and: [expr operator = '=']) ifTrue: [expr] ifFalse: [nil]
!
isKnownLvalue: node
	^node class == CVarRef or: [node class == CIndex or: [node class == CMember or: [
		node class == CUnary and: [node operator = '*']]]]
!
isVariableReference: node
	^node class == CVarRef and: [node isGlobalReference not and: [storage includesKey: node name]]
!
isPlainVariable: node
	^(self isVariableReference: node) and: [(escapes includes: node name) not and: [
		node type = (storage at: node name) and: [self isPlainType: node type]]]
!
isPlainType: type
	| base |
	(type notNil and: [type isInteger or: [type isBool or: [type isPointer]]]) ifFalse: [^false].
	base := type.
	[
		((base name beginsWith: 'atomic_') or: [base name includesSubstring: 'volatile']) ifTrue: [^false].
		base isKindOf: CTypedefType] whileTrue: [base := base base].
	^#(1 2 4 8) includes: type size
!
motionBudget
	"Bound expression growth and each scan, including chains of eligible assignments."
	^24
!
plainCost: node budget: budget
	| left right |
	(budget < 1 or: [node isNil or: [(self isPlainType: node type) not]]) ifTrue: [^nil].
	node class == CVarRef ifTrue: [^(self isPlainVariable: node) ifTrue: [1] ifFalse: [nil]].
	node class == CConst ifTrue: [^node value isString ifTrue: [nil] ifFalse: [1]].
	node class == CSizeOf ifTrue: [^1].
	(node class == CCast or: [node class == CUnary and: [#('+' '-' '~' '!!') includes: node operator]])
		ifTrue: [^(self plainCost: node operand budget: budget - 1) ifNotNil: [:cost | cost + 1]].
	(node class == CBinary and: [self isPlainBinary: node]) ifFalse: [^nil].
	left := (self plainCost: node left budget: budget - 1) ifNil: [^nil].
	right := (self plainCost: node right budget: budget - 1 - left) ifNil: [^nil].
	^1 + left + right
!
isPlainBinary: node
	| op |
	op := node operator.
	"Pointer difference can lower to a division."
	op = '-' ifTrue: [^node right type isPointer not].
	^self plainBinaryOperators includes: op
!
plainBinaryOperators
	^#('+' '-' '*' '&' '|' '^' '<<' '>>' '<' '<=' '==' '!!=' '>' '>=')
!
valueCost: node budget: budget
	"At most one outer memory access with a plain address. A forwarded load
	must precede any consumer load/store regardless of address evaluation order."
	^(self plainCost: node budget: budget) ifNil: [self addressCost: node budget: budget]
!
addressCost: node budget: budget
	| base baseCost |
	(budget < 2 or: [node isNil or: [(self isPlainType: node type) not]]) ifTrue: [^nil].
	(node class == CUnary and: [node operator = '*']) ifTrue: [
		^(self plainCost: node operand budget: budget - 1) ifNotNil: [:cost | cost + 1]].
	node class == CIndex ifFalse: [^nil].
	base := node base.
	baseCost := (base class == CVarRef and: [base isGlobalReference not and: [dispatch includes: base name]])
		ifTrue: [1]
		ifFalse: [(self plainCost: base budget: budget - 1) ifNil: [^nil]].
	^(self plainCost: node index budget: budget - baseCost - 1) ifNotNil: [:cost | 1 + baseCost + cost]
! !
