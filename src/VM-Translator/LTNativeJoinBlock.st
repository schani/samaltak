Object subclass: #LTNativeJoinBlock
	instanceVariableNames: 'steps terminator edges name legacy live dirty definitions parameters versions entry'
	classVariableNames: ''
	package: 'VM-Translator'!

LTNativeJoinBlock comment: 'A typed block has ordered operations and an explicit terminator. Legacy blocks enter and leave with canonical homes only.'!

!LTNativeJoinBlock methodsFor: 'accessing'!
initialize
	super initialize.
	steps := OrderedCollection new.
	edges := OrderedCollection new.
	live := Set new.
	dirty := Set new.
	definitions := Set new.
	parameters := OrderedCollection new
!
steps
	^steps
!
terminator
	^terminator
!
terminator: term
	terminator := term
!
edges
	^edges
!
name
	^name
!
name: string
	name := string
!
legacy
	^legacy
!
legacy: node
	legacy := node
!
live
	^live
!
dirty
	^dirty
!
definitions
	^definitions
!
parameters
	^parameters
!
versions
	^versions
!
versions: dictionary
	versions := dictionary
!
entry
	^entry
!
entry: edge
	entry := edge
! !

!LTNativeJoinBlock methodsFor: 'uses'!
terminatorInputsDo: aBlock
	| op |
	op := terminator first.
	op == #branch ifTrue: [aBlock value: terminator fourth. aBlock value: terminator fifth].
	op == #maskBranch ifTrue: [aBlock value: terminator fourth].
	(op == #return and: [terminator second notNil]) ifTrue: [aBlock value: terminator second]
!
edgeInputsDo: aBlock
	edges do: [:edge |
		edge writes do: [:write | aBlock value: write second].
		edge arguments do: aBlock]
! !
