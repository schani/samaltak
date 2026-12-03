Object subclass: #LTNativeOutlineCandidate
	instanceVariableNames: 'source caller bindings inputs definition saving estimate'
	classVariableNames: ''
	package: 'VM-Translator'!

!LTNativeOutlineCandidate methodsFor: 'initialization'!
setSource: aTFunction caller: aTModule bindings: environment inputs: arguments
	source := aTFunction.
	caller := aTModule.
	bindings := environment.
	inputs := arguments
! !

!LTNativeOutlineCandidate methodsFor: 'selecting'!
consider: aTCFunction estimate: bytes copies: count
	"Budget the rel32 call, register shuffles, and the helper frame."
	estimate := bytes + 32.
	saving := bytes - (5 + (8 * inputs size)).
	definition := aTCFunction.
	self keepFor: count
!
keepFor: count
	definition notNil ifTrue: [
		(count >= 4 and: [(saving * count) - estimate >= 48]) ifFalse: [definition := nil]]
! !

!LTNativeOutlineCandidate methodsFor: 'accessing'!
source
	^source
!
caller
	^caller
!
bindings
	^bindings
!
inputs
	^inputs
!
definition
	^definition
! !
