VMModule subclass: #LowtalkNativeReuseSample
	instanceVariableNames: 'sse'
	classVariableNames: ''
	package: 'Tests-VM'!

!LowtalkNativeReuseSample class methodsFor: 'declaring'!
declarations
	^#((sse Sse2))
! !

!LowtalkNativeReuseSample methodsFor: 'operands'!
ltReuseScalar: n
	<export>
	<var: #n type: 'int64_t'>
	<returns: 'int64_t'>
	| kept answer |
	kept := n * 3.
	answer := kept - (self scratch: n).
	^answer + n
!
ltReuseFloat: n
	<export>
	<var: #n type: 'double'>
	<returns: 'double'>
	| kept answer |
	kept := n * 3.0.
	answer := (self floatScratch: n) - kept.
	^answer + n
!
ltReuseSse: n
	<export>
	<var: #n type: 'int64_t'>
	<returns: 'int'>
	| kept answer |
	kept := n + 18.
	answer := sse movemask: (sse cmpeq: (sse set1: (self scratch: n) asInt8) with: (sse set1: kept asInt8)).
	^answer + n asInt32
!
ltReuseMasks: bytes lane: lane
	<export>
	<var: #bytes type: 'uint8_t *'>
	<var: #lane type: 'int64_t'>
	<returns: 'int64_t'>
	| matching wide narrow |
	matching := sse cmpeq: (sse loadu: (self cCoerce: bytes to: '__m128i *')) with: (sse set1: lane asInt8).
	wide := (sse movemask: matching) asUInt64.
	narrow := (sse movemask: matching) asInt8.
	^wide asInt64 * 256 + narrow asInt64
!
ltReuseStore: n into: data
	<export>
	<var: #n type: 'int64_t'>
	<var: #data type: 'int64_t *'>
	| kept |
	kept := n * 3.
	data at: ((self scratch: n) bitAnd: 3) put: kept.
	data at: 4 put: n
!
scratch: n
	<inline>
	| tmp |
	tmp := n + 7.
	^tmp * 2
!
floatScratch: n
	<inline>
	| tmp |
	tmp := n + 7.0.
	^tmp * 2.0
! !
