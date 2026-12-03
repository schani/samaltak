VMModule subclass: #NativeLowtalkRecursionSample
	instanceVariableNames: 'total'
	classVariableNames: ''
	package: 'Tests-VM'!

!NativeLowtalkRecursionSample class methodsFor: 'declaring'!
declarations
	^#((total 'uint64_t'))
! !

!NativeLowtalkRecursionSample methodsFor: 'testing'!
ltFibonacci: n
	<export>
	<var: #n type: 'int32_t'>
	<returns: 'int32_t'>
	^self fibonacci: n
!
fibonacci: n
	<function>
	<returns: 'int32_t'>
	| a b |
	n <= 1 ifTrue: [^n].
	a := self fibonacci: n - 1.
	b := self fibonacci: n - 2.
	^a + b
!
ltRecursiveEffects: n
	<export>
	<var: #n type: 'int32_t'>
	<returns: 'uint64_t'>
	total := 0.
	self recursiveEffects: n.
	^total
!
recursiveEffects: n
	<function>
	<returns: 'int32_t'>
	n <= 0 ifTrue: [^n].
	total := (total * 3) + n asUInt64.
	^self recursiveEffects: n - 1
!
ltRecursiveEdge: n
	<export>
	<var: #n type: 'int32_t'>
	<returns: 'int32_t'>
	^self recursiveEdge: n
!
recursiveEdge: n
	<function>
	<returns: 'int32_t'>
	n <= -2147483648 ifTrue: [^n].
	^self recursiveEdge: n - 2
!
ltPublicFibonacci: n
	<export>
	<var: #n type: 'int32_t'>
	<returns: 'int32_t'>
	n <= 1 ifTrue: [^n].
	^(self ltPublicFibonacci: n - 1) + (self ltPublicFibonacci: n - 2)
! !
