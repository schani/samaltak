CLibrary subclass: #LowtalkNativeOrdinaryExterns
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!LowtalkNativeOrdinaryExterns methodsFor: 'calls'!
cpuCount: value
	<c: 'int CPU_COUNT(int value)'>
	self primitiveFailed
!
cycles
	<c: 'int samaltak_cycles(void)'>
	self primitiveFailed
! !

VMModule subclass: #LowtalkNativeExternProbe
	instanceVariableNames: 'externs'
	classVariableNames: ''
	package: 'Tests-VM'!

!LowtalkNativeExternProbe class methodsFor: 'declaring'!
declarations
	^#((externs LowtalkNativeOrdinaryExterns))
! !

!LowtalkNativeExternProbe methodsFor: 'testing'!
nativeExternProbe
	<export>
	^(externs cpuCount: 14) + externs cycles
! !

VMModule subclass: #LowtalkNativeForgedIntrinsic
	instanceVariableNames: 'linux'
	classVariableNames: ''
	package: 'Tests-VM'!

!LowtalkNativeForgedIntrinsic class methodsFor: 'declaring'!
declarations
	^#((linux LinuxJit))
!
targetOS
	^#linux
! !

!LowtalkNativeForgedIntrinsic methodsFor: 'testing'!
forgedIntrinsic
	<export>
	^linux cpuCount: self null
! !
