VMModule subclass: #NativeByteSearchTestDriver
	instanceVariableNames: 'search'
	classVariableNames: ''
	package: 'Tests-VM'!

!NativeByteSearchTestDriver class methodsFor: 'declaring'!
declarations
	^#((search ByteSearch))
! !

!NativeByteSearchTestDriver methodsFor: 'searching'!
runByteSearch: b size: m in: a size: n from: start
	"Supply the standalone translation with ByteSearch's normal caller types."
	<function>
	<var: #b type: 'uint8_t *'>
	<var: #m type: 'int64_t'>
	<var: #a type: 'uint8_t *'>
	<var: #n type: 'int64_t'>
	<var: #start type: 'int64_t'>
	^search indexOfBytes: b size: m in: a size: n from: start
! !
