VMModule subclass: #NativeLowtalkKernels
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!NativeLowtalkKernels methodsFor: 'kernels'!
ltMix: count seed: seed
	<export>
	<var: #count type: 'int64_t'>
	<var: #seed type: 'uint64_t'>
	<returns: 'uint64_t'>
	| state |
	state := seed.
	1 to: count do: [:i |
		state := ((state bitXor: (state >> 27)) * 16r3C79AC492BA7B653) + i asUInt64].
	^state
!
ltPartition: data count: count
	<export>
	<var: #data type: 'uint64_t *'>
	<var: #count type: 'int64_t'>
	<var: #i type: 'int64_t'>
	<returns: 'uint64_t'>
	| i word hi lo |
	i := 0.
	hi := 0 asUInt64.
	lo := 0 asUInt64.
	[i < count] whileTrue: [
		word := data at: i.
		word >= 16r8000000000000000
			ifTrue: [
				hi := (hi bitXor: (word >> 11)) + i asUInt64.
				data at: i put: hi - word]
			ifFalse: [
				lo := (lo bitXor: (word << 3)) + i asUInt64.
				data at: i put: lo + word].
		i := i + 1].
	^hi bitXor: lo
!
ltTree: depth seed: seed
	<export>
	<var: #depth type: 'int32_t'>
	<var: #seed type: 'uint64_t'>
	<returns: 'uint64_t'>
	^self descend: depth seed: seed
!
descend: depth seed: seed
	<function>
	<returns: 'uint64_t'>
	| left right |
	depth <= 0 ifTrue: [^seed].
	left := self descend: depth - 1 seed: seed * 3 + 1.
	right := self descend: depth - 1 seed: ((seed >> 2) bitXor: 16r9E3779B97F4A7C15).
	^(left * 17) bitXor: right
! !
