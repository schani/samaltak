Object subclass: #LTNativeJoinGraph
	instanceVariableNames: 'target blocks labels current exit locals names reject effects forcePure'
	classVariableNames: ''
	package: 'VM-Translator'!

LTNativeJoinGraph comment: 'I construct bounded typed CFGs from ordered CNode windows. Direct labels inside the window are separate from their public canonical entries. Opaque nodes are real canonical cuts, not guessed control edges.'!

!LTNativeJoinGraph methodsFor: 'building'!
build: statements from: start to: stop on: aTarget
	target := aTarget.
	blocks := OrderedCollection new.
	labels := Dictionary new.
	locals := Dictionary new.
	names := OrderedCollection new.
	effects := 0.
	forcePure := false.
	reject := [^nil].
	current := self open: LTNativeJoinBlock new.
	exit := LTNativeJoinBlock new.
	start to: stop do: [:i |
		| node |
		node := statements at: i.
		node class == CLabel ifTrue: [
			(labels includesKey: node name) ifTrue: [^nil].
			target validateLabel: node name.
			labels at: node name put: (LTNativeJoinBlock new name: node name; yourself)]].
	start to: stop do: [:i | self statement: (statements at: i) named: true].
	self finishTo: exit.
	^self
!
blocks
	^blocks
!
exit
	^exit
!
names
	^names
!
local: name
	"Type and canonical home; synthesized names have no home."
	^locals at: name
!
open: block
	blocks size >= 28 ifTrue: [reject value].
	blocks add: block.
	^current := block
!
finishTo: block
	current terminator ifNil: [self jumpTo: block]
!
edgeTo: block
	current edges add: (LTNativeJoinEdge from: current to: block)
!
jumpTo: block
	self edgeTo: block.
	current terminator: #(#jump)
!
external: label
	^LTNativeJoinBlock new
		name: label;
		terminator: #(#external);
		yourself
!
statement: node named: allowNames
	| next |
	(node class == CBlock and: [allowNames not]) ifTrue: [
		^node statements do: [:s | self statement: s named: false]].
	node class == CComment ifTrue: [^self].
	(node class == CLabel and: [allowNames]) ifTrue: [
		next := labels at: node name.
		self finishTo: next.
		^self open: next].
	current terminator ifNotNil: [self open: LTNativeJoinBlock new].
	(node class == CGoto and: [node computed isNil]) ifTrue: [
		target validateLabel: node label.
		^self jumpTo: (labels at: node label ifAbsent: [self external: node label])].
	(self try: [
		node class == CExprStatement
			ifTrue: [self assignment: node expression]
			ifFalse: [
				node class == CIf
					ifTrue: [self conditional: node]
					ifFalse: [
						node class == CReturn ifFalse: [reject value].
						self return: node expression]]]) ifTrue: [^self].
	self opaque: node
!
try: action
	| previous saved count size oldEffects oldNames success |
	previous := reject.
	saved := current.
	count := blocks size.
	size := saved steps size.
	oldEffects := effects.
	oldNames := names size.
	success := self attempt: action.
	reject := previous.
	success ifTrue: [^true].
	[current == saved] whileFalse: [
		blocks removeLast.
		current := blocks last].
	blocks size = count ifFalse: [self error: 'invalid graph rollback'].
	[saved steps size > size] whileTrue: [saved steps removeLast].
	saved edges removeAll.
	saved terminator: nil.
	[names size > oldNames] whileTrue: [locals removeKey: names removeLast].
	effects := oldEffects.
	^false
!
attempt: action
	reject := [^false].
	action value.
	^true
!
opaque: node
	| boundary next |
	boundary := LTNativeJoinBlock new legacy: node; yourself.
	self jumpTo: boundary.
	self open: boundary.
	next := LTNativeJoinBlock new.
	self jumpTo: next.
	self open: next
!
return: node
	| type |
	type := target returnType.
	(node isNil ~= type isVoid) ifTrue: [reject value].
	current terminator: {#return. node ifNotNil: [self convert: (self value: node) to: type]}
!
conditional: node
	| yes no done hint |
	yes := LTNativeJoinBlock new.
	no := LTNativeJoinBlock new.
	done := LTNativeJoinBlock new.
	hint := target expected: node condition.
	self test: node condition yes: yes no: no.
	self open: yes.
	self arm: node thenBlock opaque: hint = 0.
	self finishTo: done.
	self open: no.
	self arm: node elseBlock opaque: hint = 1.
	self finishTo: done.
	self open: done
!
arm: block opaque: cold
	(block isNil or: [block isEmpty]) ifTrue: [^self].
	cold ifTrue: [^self opaque: block].
	self statement: block named: false
! !

!LTNativeJoinGraph methodsFor: 'conditions'!
test: node yes: yes no: no
	| condition next relation value |
	condition := node.
	(condition class == CCall and: [condition function = '__builtin_expect']) ifTrue: [
		(target validExpect: condition) ifFalse: [reject value].
		condition := condition arguments first].
	condition class == CUnary ifTrue: [
		(condition operator = '!!' and: [condition type isBool]) ifTrue: [
			^self test: condition operand yes: no no: yes]].
	condition class == CBinary ifTrue: [
		(condition operator = '&&' or: [condition operator = '||']) ifTrue: [
			condition type isBool ifFalse: [reject value].
			next := LTNativeJoinBlock new.
			condition operator = '&&'
				ifTrue: [self test: condition left yes: next no: no]
				ifFalse: [self test: condition left yes: yes no: next].
			self open: next.
			^self test: condition right yes: yes no: no]].
	relation := self comparison: condition.
	relation ifNil: [
		value := self inRegister: (self value: condition).
		relation := {#branch. 'ne'. value type. value. (self literal: 0 type: value type)}].
	current terminator: relation.
	self edgeTo: yes.
	self edgeTo: no
!
comparison: node
	| left right type pair |
	(node class == CBinary and: [target isComparison: node operator]) ifFalse: [^nil].
	node type isBool ifFalse: [reject value].
	left := node left type.
	right := node right type.
	((target supports: left) and: [target supports: right]) ifFalse: [reject value].
	type := (left isPointer or: [right isPointer])
		ifTrue: [target wordType]
		ifFalse: [target commonInteger: left with: right].
	pair := self operands: node left and: node right.
	^{#branch. target condition: node operator signed: type isSigned. type.
		self inRegister: pair first. pair second}
!
select: node into: name type: type
	| yes no done |
	yes := LTNativeJoinBlock new.
	no := LTNativeJoinBlock new.
	done := LTNativeJoinBlock new.
	self test: node condition yes: yes no: no.
	self open: yes.
	self put: name type: type value: (self convert: (self convert: (self value: node trueExpression) to: node type) to: type).
	self jumpTo: done.
	self open: no.
	self put: name type: type value: (self convert: (self convert: (self value: node falseExpression) to: node type) to: type).
	self jumpTo: done.
	self open: done
! !

!LTNativeJoinGraph methodsFor: 'values'!
op: op type: type inputs: inputs detail: detail
	| value |
	current steps size >= 40 ifTrue: [reject value].
	value := LTNativeJoinValue op: op type: type inputs: inputs detail: detail.
	current steps add: value.
	^value
!
literal: number type: type
	^self op: #constant type: type inputs: #() detail: number
!
inRegister: value
	^self op: #register type: value type inputs: {value} detail: nil
!
remember: name type: type home: home
	(locals includesKey: name) ifFalse: [
		names size >= 36 ifTrue: [reject value].
		names add: name.
		locals at: name put: {type. home}].
	^name
!
get: name type: type
	^self op: #get type: type inputs: #() detail: name
!
put: name type: type value: value
	^self op: #put type: type inputs: {value} detail: name
!
convert: value to: type
	| source |
	(target supports: type) ifFalse: [reject value].
	source := value type.
	(target sameRepresentation: source as: type) ifTrue: [
		source = type ifTrue: [^value].
		^self op: #alias type: type inputs: {value} detail: nil].
	^self op: #convert type: type inputs: {self inRegister: value} detail: nil
!
value: node
	| type number home tmp |
	type := node type.
	(target supports: type) ifFalse: [reject value].
	(#(CConst CRaw CSizeOf) includes: node class name) ifTrue: [
		number := target constant: node.
		number ifNil: [reject value].
		^self literal: number type: type].
	node class == CVarRef ifTrue: [
		node isGlobalReference ifTrue: [
			home := target global: node.
			home ifNil: [reject value].
			^self effect: #load type: type inputs: #() detail: {home. 0. 0}].
		(forcePure and: [locals includesKey: node name]) ifTrue: [
			((self local: node name) second isNil) ifTrue: [^self get: node name type: type]].
		home := target home: node.
		home ifNil: [reject value].
		(home beginsWith: '%') ifTrue: [^self op: #fixed type: type inputs: #() detail: home].
		^self get: (self remember: node name type: type home: home) type: type].
	node class == CCast ifTrue: [
		^self convert: (node operand type isArray
			ifTrue: [self base: node operand] ifFalse: [self value: node operand]) to: type].
	node class == CStatementExpr ifTrue: [^self yield: node].
	node class == CBinary ifTrue: [^self binary: node].
	node class == CUnary ifTrue: [
		((#('-' '+' '~') includes: node operator) and: [
			(node operand type isInteger or: [node operand type isBool]) and: [
				type isInteger]]) ifTrue: [
			tmp := target promotedInteger: node operand type.
			^self convert: (self op: #unary type: tmp
				inputs: {self inRegister: (self value: node operand)} detail: node operator) to: type]].
	^self read: node
!
yield: node
	| previous result |
	"Only local scalar binds and a non-faulting yield. The binds' names
	 must be private to this expression (checked by the function scan)."
	previous := forcePure.
	forcePure := true.
	^[
		node result ifNil: [reject value].
		node block statements do: [:stmt |
			(stmt class == CExprStatement and: [
				target isolatedBinding: stmt expression in: node]) ifFalse: [reject value].
			self assignment: stmt expression].
		result := self value: node result.
		self convert: result to: node type
	] ensure: [forcePure := previous]
!
operands: lhs and: rhs
	| before left mark right |
	before := effects.
	left := self value: lhs.
	mark := effects.
	right := self value: rhs.
	(before ~= mark and: [mark ~= effects]) ifTrue: [reject value].
	^{left. right}
!
binary: node
	| op type pair relation shift |
	op := node operator.
	relation := self comparison: node.
	relation ifNotNil: [
		^self op: #compare type: node type inputs: {relation fourth. relation fifth}
			detail: {relation second. relation third}].
	(node type isPointer and: [node left type isPointerLike and: [node right type isInteger]]) ifTrue: [
		((#('+' '-') includes: op) and: [node type target = node left type target]) ifFalse: [reject value].
		pair := self indexed: node left by: node right subtract: op = '-'.
		^self op: #address type: node type inputs: pair value detail: pair key].
	((node type isInteger or: [node type isBool]) and: [
		(node left type isInteger or: [node left type isBool]) and: [
			node right type isInteger or: [node right type isBool]]]) ifFalse: [reject value].
	(#('+' '-' '*' '&' '|' '^' '<<' '>>') includes: op) ifFalse: [reject value].
	type := (#('<<' '>>') includes: op)
		ifTrue: [
			shift := target constant: node right.
			type := target promotedInteger: node left type.
			(shift notNil and: [shift between: 0 and: type size * 8 - 1]) ifFalse: [reject value].
			type]
		ifFalse: [target commonInteger: node left type with: node right type].
	pair := self operands: node left and: node right.
	^self convert: (self op: #binary type: type
		inputs: {self inRegister: pair first. pair second} detail: op) to: node type
!
assignment: node
	| left right type home name address |
	(node class == CBinary and: [node operator = '=']) ifFalse: [reject value].
	left := node left.
	right := node right.
	type := left type.
	((target supports: type) and: [target exact: node type with: type]) ifFalse: [reject value].
	(left class == CVarRef and: [left isGlobalReference not]) ifTrue: [
		home := target home: left.
		home isNil ifTrue: [reject value].
		(forcePure not and: [home beginsWith: '%']) ifTrue: [
			^self effect: #writeFixed type: type
				inputs: {self convert: (self value: right) to: type} detail: home].
		name := self remember: left name type: type home: (forcePure ifTrue: [nil] ifFalse: [home]).
		(forcePure and: [(self local: name) second notNil]) ifTrue: [reject value].
		right class == CConditional ifTrue: [
			(forcePure or: [(target supports: right type) not]) ifTrue: [reject value].
			^self select: right into: name type: type].
		^self put: name type: type value: (self convert: (self value: right) to: type)].
	"Legacy indirect assignment computes the address first; its direct
	 addressing shortcut computes no address-side effects."
	address := self address: left.
	right := self inRegister: (self convert: (self value: right) to: type).
	(target exact: type with: (target storageOf: left)) ifFalse: [reject value].
	self effect: #store type: type inputs: (address value copyWith: right) detail: address key
! !

!LTNativeJoinGraph methodsFor: 'memory'!
effect: op type: type inputs: inputs detail: detail
	forcePure ifTrue: [reject value].
	effects := effects + 1.
	^self op: op type: type inputs: inputs detail: detail
!
base: node
	| home |
	node type isArray ifTrue: [
		home := target fixedArray: node.
		home ifNil: [reject value].
		^self op: #address type: node type decayed inputs: #() detail: {home. 0. 0}].
	node type isPointer ifFalse: [reject value].
	^self inRegister: (self value: node)
!
indexed: base by: index subtract: subtract
	| scale pointer offset number before mark |
	(base type isPointerLike and: [index type isInteger]) ifFalse: [reject value].
	scale := target scale: base type.
	(scale between: 1 and: 16r7FFFFFFF) ifFalse: [reject value].
	before := effects.
	pointer := self base: base.
	mark := effects.
	offset := self value: index.
	(before ~= mark and: [mark ~= effects]) ifTrue: [reject value].
	subtract ifTrue: [scale := scale negated].
	offset opcode == #constant ifTrue: [
		number := target displacement: offset detail * scale.
		number ifNotNil: [^{nil. number. 0} -> {pointer}]].
	(#(1 2 4 8) includes: scale) ifFalse: [
		offset := self op: #binary type: target wordType inputs: {
			self inRegister: offset. self literal: scale type: target wordType} detail: '*'.
		scale := 1].
	^{nil. 0. scale} -> {pointer. self inRegister: offset}
!
address: node
	| home |
	(node class == CVarRef and: [node isGlobalReference]) ifTrue: [
		home := target global: node.
		home ifNil: [reject value].
		^{home. 0. 0} -> #()].
	node class == CIndex ifTrue: [
		(node base type isPointerLike and: [
			target exact: node type with: node base type target]) ifFalse: [reject value].
		^self indexed: node base by: node index subtract: false].
	(node class == CUnary and: [node operator = '*']) ifTrue: [
		(node operand type isPointer and: [
			target exact: node type with: node operand type target]) ifFalse: [reject value].
		^{nil. 0. 0} -> {self base: node operand}].
	(node class == CMember and: [node isArrow and: [node base type isPointer and: [
		node base type target isStruct]]]) ifTrue: [
		home := target fieldOffset: node.
		(home between: 0 and: 16r7FFFFFFF) ifFalse: [reject value].
		^{nil. home. 0} -> {self base: node base}].
	^reject value
!
read: node
	| address storage |
	address := self address: node.
	storage := target storageOf: node.
	(target supports: storage) ifFalse: [reject value].
	^self convert: (self effect: #load type: storage inputs: address value detail: address key) to: node type
! !
