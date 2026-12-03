VMStruct subclass: #LTABIUnion
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!LTABIUnion class methodsFor: 'declaring'!
cName
	^'lt_abi_union'
!
fields
	^#((tag uint8_t) (union (word uint64_t) (bytes 'uint8_t[9]')) (tail uint8_t))
! !

VMStruct subclass: #LTABIRecord
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!LTABIRecord class methodsFor: 'declaring'!
cName
	^'lt_abi_record'
!
fields
	^#((tag uint8_t) (mutexes 'pthread_mutex_t[2]') (clock 'struct timeval')
		(variants 'lt_abi_union[2]') (vector __m128i) (tail uint8_t))
! !

ExternStruct subclass: #LTABIUnknownExtern
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!LTABIUnknownExtern class methodsFor: 'declaring'!
cName
	^'struct lt_abi_unknown'
!
fields
	^#((tag uint8_t))
! !

VMStruct subclass: #LTABIUnknownMember
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!LTABIUnknownMember class methodsFor: 'declaring'!
fields
	^#((foreign 'struct lt_abi_unknown[2]'))
! !

VMModule subclass: #LTABINativeProbe
	instanceVariableNames: 'linux posix'
	classVariableNames: ''
	package: 'Tests-VM'!

!LTABINativeProbe class methodsFor: 'declaring'!
declarations
	^#((linux LinuxJit) (posix Posix))
!
targetOS
	^#linux
! !

!LTABINativeProbe methodsFor: 'probe'!
ltAbiCpuCount: set
	<export>
	<var: #set type: 'const cpu_set_t *'>
	<returns: 'int'>
	^linux cpuCount: set
!
ltAbiCpuSetSize
	<export>
	<returns: 'size_t'>
	^self sizeof: 'cpu_set_t'
!
ltAbiMapFailed
	<export>
	<returns: 'void *'>
	^posix MAP_FAILED
!
ltAbiReadUsec: tv
	<export>
	<var: #tv type: 'struct timeval *'>
	<returns: 'int32_t'>
	^tv tv_usec
!
ltAbiWriteUsec: tv value: n
	<export>
	<var: #tv type: 'struct timeval *'>
	<var: #n type: 'int32_t'>
	<returns: 'void'>
	tv tv_usec: n
! !
