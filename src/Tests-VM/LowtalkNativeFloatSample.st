VMModule subclass: #LowtalkNativeFloatSample
	instanceVariableNames: 'probe savedFloat wideConstant'
	classVariableNames: ''
	package: 'Tests-VM'!

CLibrary subclass: #LowtalkNativeFloatProbe
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!LowtalkNativeFloatSample class methodsFor: 'declaring'!
declarations
	^#((probe LowtalkNativeFloatProbe) (savedFloat float) (wideConstant float 16r8000008000000001))
! !

!LowtalkNativeFloatSample methodsFor: 'arithmetic'!
fpArithmetic: x with: y slot: cells
	<export>
	<var: #x type: 'float'>
	<var: #y type: 'double'>
	<var: #cells type: 'float *'>
	<returns: 'double'>
	<var: #temp type: 'float'>
	| temp |
	temp := x + y.
	savedFloat := temp negated.
	cells value: savedFloat.
	cells at: 1 put: cells value * temp.
	^(cells at: 1) + ((temp / 2) - y)
!
fpConstant
	<export>
	<returns: 'float'>
	^self cCoerce: 16777217.0 to: 'float'
!
fpWideCast
	<export>
	<returns: 'float'>
	^self cCoerce: 16r8000008000000001 to: 'float'
!
fpWideImplicit
	<export>
	<returns: 'float'>
	^16r8000008000000001
!
fpWideGlobal
	<export>
	^wideConstant
!
fpNegate: x
	<export>
	<var: #x type: 'double'>
	^x negated
!
fpFloatNegate: x
	<export>
	<var: #x type: 'float'>
	^x negated
!
fpCompare: x with: y
	<export>
	<var: #x type: 'float'>
	<var: #y type: 'double'>
	<returns: 'int64_t'>
	| flags equal |
	equal := x = y.
	flags := equal ifTrue: [1] ifFalse: [0].
	x ~= y ifTrue: [flags := flags bitOr: 2].
	x < y ifTrue: [flags := flags bitOr: 4].
	x <= y ifTrue: [flags := flags bitOr: 8].
	x > y ifTrue: [flags := flags bitOr: 16].
	x >= y ifTrue: [flags := flags bitOr: 32].
	x = x ifTrue: [flags := flags bitOr: 64].
	x ~= x ifTrue: [flags := flags bitOr: 128].
	(self cCoerce: y to: 'bool') ifTrue: [flags := flags bitOr: 256].
	^flags
! !

!LowtalkNativeFloatSample methodsFor: 'conversions'!
fpUintToDouble: n
	<export>
	<var: #n type: 'uint64_t'>
	^n asFloat
!
fpUintToFloat: n
	<export>
	<var: #n type: 'uint64_t'>
	^self cCoerce: n to: 'float'
!
fpDoubleToUint: x
	<export>
	<var: #x type: 'double'>
	^self cCoerce: x to: 'uint64_t'
!
fpFloatToUint: x
	<export>
	<var: #x type: 'float'>
	^self cCoerce: x to: 'uint64_t'
!
fpSigned: n offset: x
	<export>
	<var: #n type: 'int32_t'>
	<var: #x type: 'double'>
	^(n + x) truncated
! !

!LowtalkNativeFloatSample methodsFor: 'calls'!
fpMixed: a i: i b: b j: j c: c k: k d: d l: l e: e m: m f: f n: n g: g h: h o: o s: s t: t p: p
	<export>
	<var: #a type: 'double'>
	<var: #b type: 'float'>
	<var: #c type: 'double'>
	<var: #d type: 'float'>
	<var: #e type: 'double'>
	<var: #f type: 'float'>
	<var: #g type: 'double'>
	<var: #h type: 'float'>
	<var: #s type: 'float'>
	<var: #t type: 'double'>
	<var: #i type: 'int64_t'>
	<var: #j type: 'int64_t'>
	<var: #k type: 'int64_t'>
	<var: #l type: 'int64_t'>
	<var: #m type: 'int64_t'>
	<var: #n type: 'int64_t'>
	<var: #o type: 'int64_t'>
	<var: #p type: 'int64_t'>
	| fixed |
	fixed := probe fixed: a i: i b: b j: j c: c k: k d: d l: l e: e m: m f: f n: n g: g h: h o: o s: s t: t p: p.
	^fixed + (probe variable: h marker: 19 a: (self fpNegate: a) i: i b: b j: j c: c k: k d: d l: l e: e m: m f: f n: n g: g o: o s: s t: t p: p)
!
fpIndirect: f x: x y: y
	<export>
	<var: #f type: 'float (*)(double, int, float)'>
	<var: #x type: 'float'>
	<var: #y type: 'double'>
	^f call: x with: -9 with: y
! !

!LowtalkNativeFloatProbe methodsFor: 'functions'!
fixed: a i: i b: b j: j c: c k: k d: d l: l e: e m: m f: f n: n g: g h: h o: o s: s t: t p: p
	<c: 'float lowtalk_float_probe_fixed(double a, int64_t i, float b, int64_t j, double c, int64_t k, float d, int64_t l, double e, int64_t m, float f, int64_t n, double g, float h, int64_t o, float s, double t, int64_t p)'>
	self shouldNotImplement
!
variable: h marker: marker a: a i: i b: b j: j c: c k: k d: d l: l e: e m: m f: f n: n g: g o: o s: s t: t p: p
	<c: 'double lowtalk_float_probe_variable(float h, int marker, ...)'>
	self shouldNotImplement
! !
