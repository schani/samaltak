Object subclass: #LTNativeTreeTransform
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'VM-Translator'!

!LTNativeTreeTransform class methodsFor: 'tree traversal'!
visit: node do: action
	node ifNil: [^self].
	action value: node.
	self map: node using: [:child | self visit: child do: action. child]
!
map: node using: transform
	^self map: node using: transform ifUnknown: [node]
!
map: node using: transform ifUnknown: unknown
	| kind |
	kind := node class.
	(kind == CBlock) ifTrue: [
		^self mapChildren: node statements of: node using: transform build: [:children |
			CBlock new addAll: children; yourself]].
	(kind == CExprStatement) ifTrue: [
		^self mapChildren: {node expression} of: node using: transform build: [:c |
			CExprStatement expression: c first]].
	(kind == CBinary) ifTrue: [
		^self mapChildren: {node left. node right} of: node using: transform build: [:c |
			CBinary operator: node operator left: c first right: c last type: node type]].
	(kind == CUnary) ifTrue: [
		^self mapChildren: {node operand} of: node using: transform build: [:c |
			CUnary operator: node operator operand: c first type: node type]].
	(kind == CCast) ifTrue: [
		^self mapChildren: {node operand} of: node using: transform build: [:c |
			CCast to: node type operand: c first]].
	(kind == CCall) ifTrue: [
		| callee args |
		callee := node function.
		args := callee isString ifTrue: [node arguments] ifFalse: [{callee} , node arguments].
		^self mapChildren: args of: node using: transform build: [:c |
			(CCall function: (callee isString ifTrue: [callee] ifFalse: [c first])
				arguments: (callee isString ifTrue: [c] ifFalse: [c allButFirst]) type: node type)
					noReturn: node isNoReturn; yourself]].
	(kind == CIndex) ifTrue: [
		^self mapChildren: {node base. node index} of: node using: transform build: [:c |
			CIndex base: c first index: c last type: node type]].
	(kind == CMember) ifTrue: [
		^self mapChildren: {node base} of: node using: transform build: [:c |
			CMember base: c first field: node field arrow: node isArrow type: node type]].
	(kind == CConditional) ifTrue: [
		^self mapChildren: {node condition. node trueExpression. node falseExpression} of: node using: transform build: [:c |
			CConditional condition: c first ifTrue: c second ifFalse: c last type: node type]].
	(kind == CStatementExpr) ifTrue: [
		^self mapChildren: {node block. node result} of: node using: transform build: [:c |
			CStatementExpr block: c first result: c last type: node type]].
	(kind == CWhile) ifTrue: [
		^self mapChildren: {node condition. node body} of: node using: transform build: [:c |
			CWhile condition: c first body: c last]].
	(kind == CFor) ifTrue: [
		^self mapChildren: {node init. node condition. node step. node body} of: node using: transform build: [:c |
			CFor init: c first condition: c second step: (c at: 3) body: c last]].
	(kind == CIf) ifTrue: [
		^self mapChildren: {node condition. node thenBlock. node elseBlock} of: node using: transform build: [:c |
			CIf condition: c first then: c second else: c last]].
	(kind == CSwitch) ifTrue: [
		^self mapChildren: {node expression. node defaultBlock} , (node cases collect: [:case | case value])
			of: node using: transform build: [:c |
				CSwitch expression: c first cases: (node cases collectWithIndex: [:case :i | case key -> (c at: i + 2)])
					default: c second]].
	(kind == CReturn) ifTrue: [
		^self mapChildren: {node expression} of: node using: transform build: [:c |
			CReturn expression: c first]].
	(kind == CGoto) ifTrue: [
		^self mapChildren: {node computed} of: node using: transform build: [:c |
			CGoto computed: c first]].
	"These leaves have no evaluated children. CRaw's text is opaque to callers."
	(#(CConst CVarRef CSymbolAddress CSizeOf CLabelAddress CRaw CLabel CBreak CComment CDispatchTable)
		includes: kind name) ifTrue: [^node].
	^unknown value
!
mapChildren: children of: node using: transform build: construct
	| mapped |
	mapped := nil.
	children doWithIndex: [:child :i |
		| replacement |
		replacement := child ifNotNil: [transform value: child].
		replacement ~~ child ifTrue: [
			mapped ifNil: [mapped := children asArray copy].
			mapped at: i put: replacement]].
	^mapped ifNil: [node] ifNotNil: [construct value: mapped]
! !
