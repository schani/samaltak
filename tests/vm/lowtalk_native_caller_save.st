VMModule subclass: #LowtalkNativeCallerSaveProbe
	instanceVariableNames: 'foreign linux'
	classVariableNames: ''
	package: 'Tests-VM'!

CLibrary subclass: #CallLiveForeign
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!LowtalkNativeCallerSaveProbe class methodsFor: 'declaring'!
declarations
	^#((foreign CallLiveForeign) (linux LinuxJit))
!
targetOS
	^#linux
! !

!CallLiveForeign methodsFor: 'calls'!
four: a b: b c: c d: d
	<c: 'int64_t cv_four(int64_t a, int64_t b, int64_t c, int64_t d)'>
	self shouldNotImplement
!
smash: n
	<c: 'int64_t cv_smash(int64_t n)'>
	self shouldNotImplement
!
mixed: a b: b c: c d: d e: e f: f g: g float: x
	<c: 'double cv_mixed(int64_t a, ...)'>
	self shouldNotImplement
! !

!LowtalkNativeCallerSaveProbe methodsFor: 'calls under pressure'!
cvHotAbi: cb seed: seed steps: steps set: set bias: bias stride: stride extra: extra
	<export>
	<var: #cb type: 'int64_t (*)(int64_t, int64_t, int64_t)'>
	<var: #seed type: 'uint64_t'>
	<var: #steps type: 'int64_t'>
	<var: #set type: 'const cpu_set_t *'>
	<var: #bias type: 'uint64_t'>
	<var: #stride type: 'uint64_t'>
	<var: #extra type: 'uint64_t'>
	<returns: 'uint64_t'>
	| x y z u v w i f |
	x := seed.
	y := x + 13.
	z := x + 27.
	u := x + 38.
	v := x + 51.
	w := x + 89.
	i := 0.
	[i < steps] whileTrue: [
		(i bitAnd: 3) = 1 ifTrue: [(i bitAnd: 12) = 8 ifTrue: [(i bitAnd: 16) = 0 ifTrue: [
			f := i - 5.
			x := x bitXor: ((foreign four: (cb call: i with: (foreign smash: i - 4) with: i - 2)
				b: i + 1 c: i - 1 d: i - 2) asUInt64).
			(foreign mixed: i b: i - 1 c: i - 1 d: i - 3
				e: (foreign smash: f + 1) f: f g: f + 14 float: (f asFloat + 0.25)) > (steps asFloat * 2.0) ifTrue: [y := y bitXor: 987].
			z := z bitXor: ((linux cpuCount: set) asUInt64)]]].
		x := (x + y + bias) bitXor: w.
		y := (y + z + stride) bitXor: x.
		z := (z + u + extra) bitXor: y.
		u := (u + v + bias) bitXor: z.
		v := (v + w + stride) bitXor: u.
		w := (w + x + extra) bitXor: v.
		i := i + 1].
	^((((x bitXor: y) bitXor: z) bitXor: u) bitXor: v) bitXor: w
! !
