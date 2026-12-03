CExpr subclass: #CSizeOf
	instanceVariableNames: 'operandType operand'
	classVariableNames: ''
	package: 'VM-Translator'!

!CSizeOf class methodsFor: 'instance creation'!
operandType: aCType type: aSizeType
	^self new setOperandType: aCType operand: nil; type: aSizeType
!
operand: aCExpr type: aSizeType
	^self new setOperandType: aCExpr type operand: aCExpr; type: aSizeType
! !

!CSizeOf methodsFor: 'accessing'!
setOperandType: aCType operand: aCExprOrNil
	operandType := aCType.
	operand := aCExprOrNil
!
operandType
	^operandType
!
precedence
	^15
! !

!CSizeOf methodsFor: 'testing'!
isPure
	^true
! !

!CSizeOf methodsFor: 'printing'!
printExprOn: aStream
	operand isNil
		ifTrue: [aStream nextPutAll: 'sizeof('; nextPutAll: (operandType declarator: ''); nextPut: $)]
		ifFalse: [aStream nextPutAll: 'sizeof '. operand printOn: aStream precedence: 15]
! !
