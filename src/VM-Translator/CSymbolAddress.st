CVarRef subclass: #CSymbolAddress
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'VM-Translator'!

CSymbolAddress comment: 'My value is the address of a named array or function, not a load from a pointer variable.'!

!CSymbolAddress methodsFor: 'testing'!
isGlobalReference
	^true
!
isLvalue
	^false
! !
