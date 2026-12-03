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
	instanceVariableNames: 'counter peer bytes values labels'
	classVariableNames: ''
	package: 'Tests-VM'!

!LowtalkNativeStorageSample class methodsFor: 'declaring'!
declarations
	^#((counter int64_t 2) (peer LowtalkNativeStoragePeer)
		(bytes 'char[4]' 'é') (values 'int32_t[3]' #(47)) (labels 'const char *[2]' #('Z')))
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
! !
