Object subclass: #LTNativeJoinEdge
	instanceVariableNames: 'origin target arguments writes copies'
	classVariableNames: ''
	package: 'VM-Translator'!

LTNativeJoinEdge comment: 'The arguments match the target block parameters by position and CType. Writes synchronize private canonical homes on a fallback edge; copies are a scheduled parallel assignment.'!

!LTNativeJoinEdge class methodsFor: 'instance creation'!
from: aBlock to: successor
	^self new from: aBlock to: successor
! !

!LTNativeJoinEdge methodsFor: 'accessing'!
from: aBlock to: successor
	origin := aBlock.
	target := successor.
	writes := OrderedCollection new
!
origin
	^origin
!
target
	^target
!
arguments
	^arguments
!
arguments: values
	arguments := values
!
writes
	^writes
!
copies
	^copies
!
copies: schedule
	copies := schedule
! !
