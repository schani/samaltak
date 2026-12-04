Object subclass: #LTNativeJoinValue
	instanceVariableNames: 'opcode type inputs detail alias binding last'
	classVariableNames: ''
	package: 'VM-Translator'!

!LTNativeJoinValue class methodsFor: 'instance creation'!
op: op type: type inputs: inputs detail: detail
	^self new set: op type: type inputs: inputs detail: detail
! !

!LTNativeJoinValue methodsFor: 'accessing'!
set: anOpcode type: aType inputs: values detail: datum
	opcode := anOpcode.
	type := aType.
	inputs := values.
	detail := datum.
	last := 0
!
opcode
	^opcode
!
type
	^type
!
inputs
	^inputs
!
detail
	^detail
!
binding
	^binding
!
binding: location
	binding := location
!
alias: value
	alias := value
!
root
	^alias ifNil: [self] ifNotNil: [alias root]
!
useAt: index
	last := last max: index
!
last
	^last
! !

!LTNativeJoinValue methodsFor: 'rewriting'!
readHome: location
	opcode := #home.
	detail := location
! !
