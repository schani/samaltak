!LTNativeFunction methodsFor: 'entry guard optimization'!
extractEntryGuardFrom: aTCFunction
	"Suspend frame setup for a leading, pure scalar guard on register arguments."
	| aBody guard comparison test value argument comparisonType immediate codes result variants limit rest sameSign |
	aBody := aTCFunction body.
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
	sameSign := immediate type isInteger and: [test type isSigned = immediate type isSigned].
	limit := self scalarConstant: immediate.
	limit isNil ifTrue: [^aBody].
	immediate := self expressionImmediate: limit for: comparisonType.
	immediate isNil ifTrue: [^aBody].
	rest := CBlock new addAll: aBody statements allButFirst; yourself.
	variants := #().
	(self canInlineOwnGuard and: [sameSign and: [
		comparison operator = '<=' and: [test type isSigned = comparisonType isSigned and: [
			(test type wrap: limit) = limit and: [(self expressionImmediate: limit + 5 for: comparisonType) notNil]]]]]) ifTrue: [
		variants := LTNativeRecursiveExpansion new
			variantsOf: (TCFunction new setFunction: function locals: aTCFunction locals body: rest; yourself)
			parameters: parameters guard: guard limit: limit.
		variants := variants collect: [:v | {self freshLabel , '.recur'. self expressionImmediate: v key for: comparisonType. v value}]].
	entryGuard := Dictionary new
		at: #framedLabel put: self freshLabel;
		at: #register put: (self register: argument bytes: comparisonType size);
		at: #suffix put: (self integerSuffix: comparisonType);
		at: #immediate put: immediate;
		at: #condition put: (codes at: (comparisonType isSigned ifTrue: [2] ifFalse: [3]));
		at: #value put: value;
		at: #variants put: variants;
		yourself.
	^rest
!
canInlineOwnGuard
	^function isStatic and: [(function hasPragma: #export) not and: [function functionType isVariadic not]]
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
	reg := entryGuard at: #register.
	suffix := entryGuard at: #suffix.
	immediate := entryGuard at: #immediate.
	immediate = '$0'
		ifTrue: [self emit: 'test' , suffix , ' ' , reg , ', ' , reg]
		ifFalse: [self emit: 'cmp' , suffix , ' ' , immediate , ', ' , reg]
!
emitEntryGuardValue
	| value |
	value := entryGuard at: #value.
	value isNil ifTrue: [^self].
	(value isKindOf: CConst) ifTrue: [^self moveExpressionConstant: (self scalarConstant: value)].
	self loadType: value type from: (self incomingGuardOperand: value)
!
emitEntryGuard
	| variants base |
	entryGuard isNil ifTrue: [^self].
	self compareEntryGuard.
	variants := entryGuard at: #variants.
	variants isEmpty
		ifTrue: [self jumpExpressionCondition: (entryGuard at: #condition) ifTrue: false to: (entryGuard at: #framedLabel)]
		ifFalse: [
			base := self freshLabel.
			self jumpExpressionCondition: (entryGuard at: #condition) ifTrue: true to: base.
			variants reverseDo: [:v |
				self emit: 'cmp' , (entryGuard at: #suffix) , ' ' , v second , ', ' , (entryGuard at: #register).
				self emit: 'je ' , v first.
				v == variants last ifTrue: [
					self jumpExpressionCondition: (entryGuard at: #condition) ifTrue: false to: (entryGuard at: #framedLabel)]].
			self jump: (entryGuard at: #framedLabel).
			self label: base].
	self emitEntryGuardValue.
	self emit: 'ret'.
	self label: (entryGuard at: #framedLabel)
!
emitDirectCall: aCCall
	| done |
	"Inline only my own static guard, after the ordinary ABI argument setup."
	(entryGuard notNil and: [aCCall function = function cName and: [
		(entryGuard at: #variants) isEmpty and: [self canInlineOwnGuard]]]) ifFalse: [
			^self emit: 'call ' , aCCall function].
	done := self freshLabel.
	self emitEntryGuardValue.
	self compareEntryGuard.
	self jumpExpressionCondition: (entryGuard at: #condition) ifTrue: true to: done.
	self emit: 'call ' , (entryGuard at: #framedLabel).
	self label: done
! !

!LTNativeFunction methodsFor: 'recursive expansion'!
emitRecursiveLeafVariants
	entryGuard ifNil: [^self].
	(entryGuard at: #variants) do: [:v |
		stream nextPutAll: (self class new generateRecursiveLeaf: v third on: module label: v first)]
!
generateRecursiveLeaf: aTCFunction on: aModuleEmitter label: aLabel
	| body |
	module := aModuleEmitter.
	function := aTCFunction function.
	prefix := aLabel , '.'.
	labelCounter := 0.
	returnLabel := self freshLabel.
	temporaryBytes := 0.
	maximumTemporaryBytes := 0.
	self allocate: aTCFunction.
	stream := WriteStream on: String new.
	self statement: aTCFunction body.
	self finalizeFrame.
	self epilogue.
	body := stream contents.
	stream := WriteStream on: String new.
	self emit: '.p2align 4'.
	self label: aLabel.
	self emitFrame.
	^stream contents , body
! !
