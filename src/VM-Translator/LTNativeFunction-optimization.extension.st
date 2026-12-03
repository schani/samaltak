!LTNativeFunction methodsFor: 'entry guard optimization'!
extractEntryGuardFrom: aBody
	"Suspend frame setup for a leading, pure scalar guard on register arguments."
	| guard comparison test value argument comparisonType immediate codes result |
	entryGuard := nil.
	((aBody isKindOf: CBlock) and: [aBody isEmpty not]) ifFalse: [^aBody].
	guard := aBody statements first.
	((guard isKindOf: CIf) and: [guard elseBlock isNil or: [guard elseBlock isEmpty]]) ifFalse: [^aBody].
	guard thenBlock statements size = 1 ifFalse: [^aBody].
	result := guard thenBlock statements first.
	(result isKindOf: CReturn) ifFalse: [^aBody].
	value := result expression.
	(self canReturnAtEntry: value) ifFalse: [^aBody].
	comparison := guard condition.
	(comparison isKindOf: CBinary) ifFalse: [^aBody].
	codes := #(('==' 'e' 'e') ('!!=' 'ne' 'ne') ('<' 'l' 'b') ('<=' 'le' 'be') ('>' 'g' 'a') ('>=' 'ge' 'ae'))
		detect: [:row | row first = comparison operator] ifNone: [^aBody].
	test := comparison left.
	argument := self incomingGuardOperand: test.
	(argument notNil and: [test type isInteger and: [#(4 8) includes: test type size]]) ifFalse: [^aBody].
	immediate := comparison right.
	((immediate isKindOf: CConst) and: [immediate type isInteger or: [immediate type isBool]]) ifFalse: [^aBody].
	comparisonType := self commonInteger: test type with: immediate type.
	comparisonType size = test type size ifFalse: [^aBody].
	immediate := self expressionImmediate: (self scalarConstant: immediate) for: comparisonType.
	immediate isNil ifTrue: [^aBody].
	entryGuard := {self freshLabel. self register: argument bytes: comparisonType size. self integerSuffix: comparisonType.
		immediate. codes at: (comparisonType isSigned ifTrue: [2] ifFalse: [3]). value}.
	^CBlock new addAll: aBody statements allButFirst; yourself
!
incomingGuardOperand: aNode
	| index incoming |
	((aNode isKindOf: CVarRef) and: [aNode isGlobalReference not]) ifFalse: [^nil].
	index := parameters indexOf: aNode name.
	index = 0 ifTrue: [^nil].
	(aNode type = (types at: aNode name) and: [aNode type isFloat not and: [self isScalarType: aNode type]]) ifFalse: [^nil].
	incoming := incomingLocations at: index.
	^incoming isString ifTrue: [incoming] ifFalse: [nil]
!
canReturnAtEntry: value
	value isNil ifTrue: [^self returnType isVoid].
	(self returnType isFloat or: [(self isScalarType: self returnType) not]) ifTrue: [^false].
	value type = self returnType ifFalse: [^false].
	(value isKindOf: CConst) ifTrue: [^(self scalarConstant: value) notNil].
	^(self incomingGuardOperand: value) notNil
!
compareEntryGuard
	| reg suffix immediate |
	reg := entryGuard at: 2.
	suffix := entryGuard at: 3.
	immediate := entryGuard at: 4.
	immediate = '$0'
		ifTrue: [self emit: 'test' , suffix , ' ' , reg , ', ' , reg]
		ifFalse: [self emit: 'cmp' , suffix , ' ' , immediate , ', ' , reg]
!
emitEntryGuardValue
	| value |
	value := entryGuard last.
	value isNil ifTrue: [^self].
	(value isKindOf: CConst) ifTrue: [^self moveExpressionConstant: (self scalarConstant: value)].
	self loadType: value type from: (self incomingGuardOperand: value)
!
emitEntryGuard
	entryGuard isNil ifTrue: [^self].
	self compareEntryGuard.
	self jumpExpressionCondition: (entryGuard at: 5) ifTrue: false to: entryGuard first.
	self emitEntryGuardValue.
	self emit: 'ret'.
	self label: entryGuard first
!
emitDirectCall: aCCall
	| done |
	"Inline only my own static guard, after the ordinary ABI argument setup."
	(entryGuard notNil and: [aCCall function = function cName and: [
		function isStatic and: [function functionType isVariadic not]]]) ifFalse: [
			^self emit: 'call ' , aCCall function].
	done := self freshLabel.
	self emitEntryGuardValue.
	self compareEntryGuard.
	self jumpExpressionCondition: (entryGuard at: 5) ifTrue: true to: done.
	self emit: 'call ' , entryGuard first.
	self label: done
! !
