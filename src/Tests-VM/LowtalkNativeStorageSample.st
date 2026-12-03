VMModule subclass: #LowtalkNativeStoragePeer
	instanceVariableNames: 'counter peerValue'
	classVariableNames: ''
	package: 'Tests-VM'!

!LowtalkNativeStoragePeer class methodsFor: 'declaring'!
declarations
	^#((counter int64_t 7) (peerValue int64_t 11))
! !

!LowtalkNativeStoragePeer methodsFor: 'testing'!
peerBump
	<function>
	counter := counter + 1.
	^counter
!
peerValue
	^peerValue
! !

VMModule subclass: #LowtalkNativeStorageSample
	instanceVariableNames: 'counter peer bytes values labels small libc'
	classVariableNames: ''
	package: 'Tests-VM'!

!LowtalkNativeStorageSample class methodsFor: 'declaring'!
declarations
	^#((counter int64_t 2) (peer LowtalkNativeStoragePeer)
		(bytes 'char[8]' 'é') (values 'int32_t[3]' #(47)) (labels 'const char *[2]' #('Z'))
		(small int8_t -7) (libc LibC))
! !

!LowtalkNativeStorageSample methodsFor: 'testing'!
nativeStorageProbe
	<export>
	| result |
	counter := counter + 1.
	result := counter * 100 + (peer peerBump * 10) + peer peerValue.
	((bytes at: 0) asUInt8 = 195 and: [(bytes at: 1) asUInt8 = 169 and: [(bytes at: 2) = 0]]) ifFalse: [^-1].
	((values at: 0) = 47 and: [(values at: 2) = 0]) ifFalse: [^-2].
	(((labels at: 0) at: 0) = 90 and: [(labels at: 1) isNull]) ifFalse: [^-3].
	^result
!
nativeStorageAdd: n
	<export>
	<var: #n type: 'int64_t'>
	^n + counter
!
nativeStorageIsNew
	<export>
	^counter = 2
!
nativeStorageBytes
	<export>
	<returns: 'char *'>
	^bytes
!
nativeStorageIsBytes: p
	<export>
	<var: #p type: 'char *'>
	^p = bytes
!
nativeStorageSmall: n
	<export>
	<var: #n type: 'int8_t'>
	<returns: 'int8_t'>
	| old |
	old := small.
	small := n.
	^old
!
nativeStorageStderr
	<export>
	^libc stderr
! !
