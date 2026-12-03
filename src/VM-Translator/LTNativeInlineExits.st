Object subclass: #LTNativeInlineExits
	instanceVariableNames: 'uses jumps labels locals unknown serial budget hasInline'
	classVariableNames: ''
	package: 'VM-Translator'!

LTNativeInlineExits comment: 'I thread branches and guarded returns through the result joins of inlined code.'!

!LTNativeInlineExits methodsFor: 'optimizing'!
optimize: function
	| body |
	locals := Dictionary new.
	function locals do: [:d |
		d class == CDeclaration ifFalse: [^function].
		(d isStatic not and: [d initializer isNil]) ifTrue: [locals at: d name put: d type]].
	self collect: function body.
	(unknown or: [hasInline not]) ifTrue: [^function].
	serial := 0.
	body := self rewrite: function body returns: true.
	body ~~ function body ifTrue: [self collect: body].
	body := self rewrite: body returns: false.
	body == function body ifTrue: [^function].
	^TCFunction new setFunction: function function locals: function locals body: body; yourself
!
collect: body
	uses := Bag new.
	jumps := Bag new.
	labels := Bag new.
	unknown := false.
	hasInline := false.
	budget := 0.
	self record: body
!
record: node
	"Bound all attempted exit and condition walks by the size of this tree."
	budget := budget + 4.
	(self isLocal: node) ifTrue: [uses add: node name].
	node class == CLabel ifTrue: [labels add: node name].
	node class == CStatementExpr ifTrue: [hasInline := true].
	((node class == CLabelAddress) or: [node class == CRaw]) ifTrue: [unknown := true].
	node class == CGoto ifTrue: [
		node computed ifNotNil: [unknown := true] ifNil: [jumps add: node label]].
	LTNativeTreeTransform map: node using: [:child | self record: child. child]
		ifUnknown: [unknown := true. node]
!
isLocal: node
	^node class == CVarRef and: [node isGlobalReference not and: [locals includesKey: node name]]
!
isPlainLocal: node
	| declared |
	(self isLocal: node) ifFalse: [^false].
	declared := locals at: node name.
	^(self isPlainType: declared) and: [
		(self isPlainType: node type) and: [node type sameAs: declared]]
!
sameLocal: var as: reference
	^(self isLocal: var) and: [var name = reference name and: [var type sameAs: reference type]]
!
rewrite: node returns: returns
	| result statements skip changed |
	returns ifFalse: [
		(self isGuard: node) ifTrue: [
			(self branchThrough: node condition then: node thenBlock) ifNotNil: [:block | ^block]]].
	(node class == CBlock and: [returns]) ifFalse: [
		^LTNativeTreeTransform map: node using: [:child | self rewrite: child returns: returns]].
	result := CBlock new.
	statements := node statements.
	skip := false.
	changed := false.
	statements doWithIndex: [:statement :i |
		skip ifTrue: [skip := false] ifFalse: [
			| replacement child |
			replacement := i < statements size
				ifTrue: [self returnThrough: statement when: (statements at: i + 1)]
				ifFalse: [nil].
			replacement ifNil: [
				child := self rewrite: statement returns: returns.
				changed := changed or: [child ~~ statement].
				result add: child]
			ifNotNil: [
				skip := true.
				changed := true.
				result addAll: replacement statements]]].
	^changed ifTrue: [result] ifFalse: [node]
!
isGuard: node
	^node class == CIf and: [node elseBlock isNil or: [node elseBlock isEmpty]]
! !

!LTNativeInlineExits methodsFor: 'consumers'!
returnThrough: statement when: branch
	| assignment var inline test ret exits |
	(self isGuard: branch) ifFalse: [^nil].
	assignment := self assignmentIn: statement.
	assignment ifNil: [^nil].
	var := assignment left.
	inline := assignment right.
	((self isPlainLocal: var) and: [inline class == CStatementExpr and: [
		(uses occurrencesOf: var name) = 3]]) ifFalse: [^nil].
	test := branch condition.
	(test class == CBinary and: [
		(#('>' '>=' '<' '<=' '==' '!!=') includes: test operator) and: [
		(self sameLocal: test left as: var) and: [test right class == CConst]]]) ifFalse: [^nil].
	ret := branch thenBlock statements.
	(ret size = 1 and: [ret first class == CReturn and: [
		self sameLocal: ret first expression as: var]]) ifFalse: [^nil].
	(var type isInteger and: [var type size = 8 and: [var type isSigned]]) ifFalse: [^nil].
	((self isPlainType: test right type) and: [test right type isInteger and: [
		test right type isSigned and: [test right value isInteger]]]) ifFalse: [^nil].
	((self isPlainLocal: inline result) and: [inline result type sameAs: var type]) ifFalse: [^nil].
	exits := self rewriteInline: inline with: [:value :terminal :join |
		self returnValue: value as: var type when: test].
	exits ifNil: [^nil].
	^exits first add: exits last; yourself
!
returnValue: value as: type when: test
	| lhs rhs op outcome block |
	block := CBlock new.
	value class == CConst ifTrue: [
		((self isPlainType: value type) and: [value type isInteger and: [value value isInteger]]) ifFalse: [^nil].
		lhs := type wrap: (value type wrap: value value).
		rhs := test right type wrap: test right value.
		op := test operator.
		outcome := op = '==' ifTrue: [lhs = rhs] ifFalse: [
			op = '!!=' ifTrue: [lhs ~= rhs] ifFalse: [lhs perform: op asSymbol with: rhs]].
		outcome ifTrue: [block add: (CReturn expression: (CConst value: lhs type: type))].
		^block].
	((self isPlainLocal: value) and: [value type sameAs: type]) ifFalse: [^nil].
	^block add: (CIf
		condition: (CBinary operator: test operator left: value right: test right type: test type)
		then: (CBlock new add: (CReturn expression: value); yourself)
		else: nil); yourself
!
branchThrough: condition then: thenBlock
	| body exits yes |
	budget := budget - 1.
	budget < 0 ifTrue: [^nil].
	(condition class == CBinary and: [condition operator = '&&']) ifTrue: [
		body := self branchThrough: condition right then: thenBlock.
		^body ifNotNil: [CBlock new add: (CIf condition: condition left then: body else: nil); yourself]].
	(condition class == CStatementExpr and: [condition result notNil and: [
		(self isPlainType: condition type) and: [condition type isBool and: [
		condition type sameAs: condition result type]]]]) ifFalse: [^nil].
	condition result class == CStatementExpr ifTrue: [
		body := self branchThrough: condition result then: thenBlock.
		^body ifNotNil: [CBlock new addAll: condition block statements; addAll: body statements; yourself]].
	((self isPlainLocal: condition result) and: [condition result type isBool]) ifFalse: [^nil].
	yes := self newLabel.
	exits := self rewriteInline: condition with: [:value :terminal :join |
		((self isPlainType: value type) and: [value type sameAs: condition type]) ifTrue: [
			self branch: value when: terminal not to: (terminal ifTrue: [join] ifFalse: [yes])]].
	exits ifNil: [^nil].
	^exits first add: (CLabel name: yes); addAll: thenBlock statements; add: exits last; yourself
!
branch: condition when: polarity to: label
	| target value test |
	target := CBlock new add: (CGoto label: label); yourself.
	condition class == CConst ifTrue: [
		value := condition value.
		(value == true or: [value == false]) ifTrue: [^value = polarity ifTrue: [target] ifFalse: [CBlock new]]].
	test := polarity
		ifTrue: [condition]
		ifFalse: [CUnary operator: '!!' operand: condition type: condition type].
	^CBlock new add: (CIf condition: test then: target else: nil); yourself
!
isPlainType: type
	| base |
	base := type.
	base ifNil: [^false].
	[base class == CTypedefType] whileTrue: [
		(base name beginsWith: 'atomic_') ifTrue: [^false].
		base := base base].
	^((base class == CIntegerType) or: [base class == CBoolType]) and: [
		(base name beginsWith: 'atomic_') not and: [#(1 2 4 8) includes: base size]]
!
newLabel
	| name |
	[serial := serial + 1.
	name := '__lt_inline_then_' , serial printString.
	(labels includes: name) or: [jumps includes: name]] whileTrue.
	^name
! !

!LTNativeInlineExits methodsFor: 'exits'!
assignmentIn: statement
	| expression |
	statement class == CExprStatement ifFalse: [^nil].
	expression := statement expression.
	^(expression class == CBinary and: [expression operator = '=']) ifTrue: [expression]
!
rewriteInline: inline with: consumer
	| body join count exits |
	((self isPlainLocal: inline result) and: [
		(self isPlainType: inline type) and: [inline result type sameAs: inline type]]) ifFalse: [^nil].
	body := inline block statements.
	(body size >= 2 and: [body last class == CLabel]) ifFalse: [^nil].
	join := body last.
	(labels occurrencesOf: join name) = 1 ifFalse: [^nil].
	count := 0.
	exits := self rewriteExitsIn: (CBlock new addAll: body allButLast; yourself)
		to: join name with: [:statement :final |
			| assignment |
			assignment := self assignmentIn: statement.
			(assignment notNil and: [(self isPlainLocal: assignment left) and: [self sameLocal: assignment left as: inline result]]) ifTrue: [
				count := count + 1.
				consumer value: assignment right value: final value: join name]] final: true.
	(exits notNil and: [count = ((uses occurrencesOf: inline result name) - 1) and: [
		count = ((jumps occurrencesOf: join name) + 1)]]) ifFalse: [^nil].
	^{exits. join}
!
rewriteExitsIn: block to: label with: consumer final: final
	| list output index |
	list := block statements.
	(final and: [list isEmpty]) ifTrue: [^nil].
	output := CBlock new.
	index := 1.
	[index <= list size] whileTrue: [
		| statement following jump terminal tail converted |
		budget := budget - 1.
		budget < 0 ifTrue: [^nil].
		statement := list at: index.
		following := list at: index + 1 ifAbsent: [nil].
		jump := following class == CGoto and: [following computed isNil and: [following label = label]].
		terminal := final and: [index = list size].
		(jump or: [terminal]) ifTrue: [
			tail := consumer value: statement value: terminal.
			tail ifNil: [^nil].
			output addAll: tail statements.
			jump ifTrue: [
				tail endsControlFlow ifFalse: [output add: following].
				index := index + 1]]
		ifFalse: [
			converted := LTNativeTreeTransform map: statement using: [:child |
				child class == CBlock
					ifTrue: [(self rewriteExitsIn: child to: label with: consumer final: false) ifNil: [^nil]]
					ifFalse: [child]].
			output add: converted].
		index := index + 1].
	^output
! !
