CNode subclass: #CDispatchTable
	instanceVariableNames: 'labels'
	classVariableNames: ''
	package: 'VM-Translator'!

CDispatchTable comment: 'I initialize a static computed-goto table with function-local label addresses.'!

!CDispatchTable class methodsFor: 'instance creation'!
labels: aCollection
	^self new setLabels: aCollection
! !

!CDispatchTable methodsFor: 'accessing'!
setLabels: aCollection
	labels := aCollection asArray
!
labels
	^labels
! !

!CDispatchTable methodsFor: 'printing'!
printCOn: aStream indent: anInteger
	aStream nextPut: ${.
	labels doWithIndex: [:label :i |
		(i - 1) \\ 4 = 0 ifTrue: [aStream lf. self tab: anInteger + 1 on: aStream].
		aStream nextPutAll: '&&'; nextPutAll: label; nextPutAll: ', '].
	aStream lf.
	self tab: anInteger on: aStream.
	aStream nextPut: $}
! !
