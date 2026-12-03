VMModule subclass: #LowtalkNativeABISample
	instanceVariableNames: 'libc probe'
	classVariableNames: ''
	package: 'Tests-VM'!

CLibrary subclass: #LowtalkNativeABIProbe
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

ExternStruct subclass: #LowtalkNativeABIExternalStruct
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

VMModule subclass: #LowtalkNativeABIExternalAccess
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!LowtalkNativeABISample class methodsFor: 'declaring'!
declarations
	^#((libc LibC) (probe LowtalkNativeABIProbe))
! !

!LowtalkNativeABISample methodsFor: 'running'!
main: argc argv: argv
	<function>
	<var: #argc type: 'int'>
	<var: #argv type: 'char **'>
	self report: 'local success' result: (self localChecked: -37 plus: 5).
	self report: 'local overflow' result: (self localChecked: 16r7FFFFFFFFFFFFFFF plus: 1).
	self report: 'sub success' result: (self checkedSub: -94 minus: 33).
	self report: 'sub overflow' result: (self checkedSub: -16r8000000000000000 minus: 1).
	self report: 'mul success' result: (self checkedMul: -94 times: 33).
	self report: 'mul overflow' result: (self checkedMul: 16r4000000000000000 times: 2).
	self report: 'logic negative' result: (self logic: -4).
	self report: 'logic zero' result: (self logic: 0).
	self report: 'logic short or' result: (self logic: 3).
	self report: 'logic positive' result: (self logic: 9).
	self report: 'control inline return' result: (self control: 2).
	self report: 'control nonlocal return' result: (self control: 7).
	self report: 'narrow' result: (self narrow: -127 byte: 200 signedHalf: -32763 half: 60047).
	self report: 'tail' result: (self abiTail: -7 b: 13 c: -19 d: 29 e: -37 f: 47 g: -59 h: 67).
	self report: 'nested' result: probe guardedNested.
	self report: 'callback' result: (self abiIndirect: -37).
	^0
!
report: label result: result
	<function>
	<var: #result type: 'int64_t'>
	libc printf: '%s=%lld
' with: label with: result
! !

!LowtalkNativeABISample methodsFor: 'integers and control'!
localChecked: a plus: b
	<function>
	<var: #a type: 'int64_t'>
	<var: #b type: 'int64_t'>
	| cells initial |
	cells := self local: 'int64_t[3]'.
	initial := (cells at: 0) + (cells at: 1) + (cells at: 2).
	cells at: 0 put: 19.
	cells at: 2 put: -7.
	a ifNoOverflowAdd: b do: [:r | self store: r into: cells + 1].
	^(((cells at: 0) * 23) + ((cells at: 1) * 11) + (cells at: 2)) + initial
!
store: n into: p
	<function>
	<var: #n type: 'int64_t'>
	<var: #p type: 'int64_t *'>
	p value: n
!
checkedSub: a minus: b
	<function>
	<var: #a type: 'int64_t'>
	<var: #b type: 'int64_t'>
	a ifNoOverflowSub: b do: [:r | ^r].
	^-100001
!
checkedMul: a times: b
	<function>
	<var: #a type: 'int64_t'>
	<var: #b type: 'int64_t'>
	a ifNoOverflowMul: b do: [:r | ^r].
	^-100002
!
logic: n
	<function>
	<var: #n type: 'int64_t'>
	| effects cond value |
	effects := 0.
	cond := ((n > 0) and: [effects := effects + 1. n < 5])
		or: [effects := effects + 10. n = 0].
	value := cond ifTrue: [effects := effects + 100. n - 8] ifFalse: [n + 17].
	^effects * 1000 + (cond ifTrue: [value * 2] ifFalse: [value])
!
control: limit
	<function>
	<var: #limit type: 'int64_t'>
	| i sum |
	i := limit.
	sum := 0.
	[i > 0] whileTrue: [
		sum := (sum * 3) + (self select: i with: [
			i = 3 ifTrue: [^sum + 100].
			i * 5]).
		i := i - 1].
	^sum
!
select: n with: aBlock
	<inline>
	n caseOf: {[1] -> [^9]. [7] -> [^n + aBlock value]} otherwise: [].
	^aBlock value - n
!
narrow: s8 byte: u8 signedHalf: s16 half: u16
	<function>
	<var: #s8 type: 'int8_t'>
	<var: #u8 type: 'uint8_t'>
	<var: #s16 type: 'int16_t'>
	<var: #u16 type: 'uint16_t'>
	| byte half quotient remainder |
	byte := (self narrowResult: u16 asInt32) + s8 + u8.
	half := (u16 + u16) + s16.
	quotient := s16 quo: u8.
	remainder := s16 rem: u8.
	^((byte asInt64 * 1000000) + (half * 7)) + (quotient * 31) + remainder
!
narrowResult: n
	<function>
	<var: #n type: 'int32_t'>
	<returns: 'int8_t'>
	^n asInt8
! !

!LowtalkNativeABISample methodsFor: 'calls'!
abiIndirect: n
	<function>
	<var: #n type: 'int64_t'>
	<var: #f type: 'int64_t (*)(int64_t)'>
	| f |
	f := self functionPointer: #abiCallback:.
	^(f call: n) + (probe invoke: (self functionPointer: #abiCallback:) value: n - 1)
!
abiCallback: n
	<function>
	<var: #n type: 'int64_t'>
	^n * 17 - 3
!
abiTail: a b: b c: c d: d e: e f: f g: g h: h
	<function>
	<var: #a type: 'int64_t'>
	<var: #b type: 'int64_t'>
	<var: #c type: 'int64_t'>
	<var: #d type: 'int64_t'>
	<var: #e type: 'int64_t'>
	<var: #f type: 'int64_t'>
	<var: #g type: 'int64_t'>
	<var: #h type: 'int64_t'>
	^self weighted: h b: g c: f d: e e: d f: c g: b h: a
!
abiNested: a b: b c: c d: d e: e f: f g: g h: h
	<export>
	<var: #a type: 'int64_t'>
	<var: #b type: 'int64_t'>
	<var: #c type: 'int64_t'>
	<var: #d type: 'int64_t'>
	<var: #e type: 'int64_t'>
	<var: #f type: 'int64_t'>
	<var: #g type: 'int64_t'>
	<var: #h type: 'int64_t'>
	| saved local |
	local := self local: 'int64_t'.
	self store: h into: local.
	saved := self weighted: a b: b c: c d: d e: e f: f g: g h: h.
	^(self weighted: (self abiTail: h b: g c: f d: e e: d f: c g: b h: a)
		b: a c: (probe aligned: b) d: c e: d f: e g: f h: (probe aligned: g)) + saved + local value
!
weighted: a b: b c: c d: d e: e f: f g: g h: h
	<function>
	<var: #a type: 'int64_t'>
	<var: #b type: 'int64_t'>
	<var: #c type: 'int64_t'>
	<var: #d type: 'int64_t'>
	<var: #e type: 'int64_t'>
	<var: #f type: 'int64_t'>
	<var: #g type: 'int64_t'>
	<var: #h type: 'int64_t'>
	^a + (b * 3) + (c * 5) + (d * 7) + (e * 11) + (f * 13) + (g * 17) + (h * 19)
! !

!LowtalkNativeABIProbe methodsFor: 'functions'!
guardedNested
	<c: 'int64_t lowtalk_abi_guarded_nested(void)'>
	^(sim module: LowtalkNativeABISample) abiNested: 19 b: -23 c: 31 d: -43 e: 53 f: -61 g: 71 h: -83
!
aligned: n
	<c: 'int64_t lowtalk_abi_aligned(int64_t n, ...)'>
	^n
!
invoke: f value: n
	<c: 'int64_t lowtalk_abi_invoke(int64_t (*fn)(int64_t), int64_t n)'>
	^f call: n
! !

!LowtalkNativeABIExternalStruct class methodsFor: 'declaring'!
cName
	^'struct lowtalk_abi_external'
!
fields
	^#((tag uint8_t) (payload int64_t))
! !

!LowtalkNativeABIExternalAccess methodsFor: 'functions'!
abiExternalPayload: p
	<export>
	<var: #p type: 'LowtalkNativeABIExternalStruct *'>
	^p payload
! !
