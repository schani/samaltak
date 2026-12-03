CLibrary subclass: #RejectCycleLibrary
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!RejectCycleLibrary methodsFor: 'functions'!
clobber: needle index: p
	<c: 'int lt_reject_clobber(uint8_t *needle, int64_t p)'>
! !

VMModule subclass: #RejectCycleHoldout
	instanceVariableNames: 'probe'
	classVariableNames: ''
	package: 'Tests-VM'!

!RejectCycleHoldout class methodsFor: 'declaring'!
declarations
	^#((probe RejectCycleLibrary))
! !

!RejectCycleHoldout methodsFor: 'search'!
ltReject: hay needle: needle last: last
	<export>
	<var: #hay type: 'uint8_t *'>
	<var: #needle type: 'uint8_t *'>
	<var: #last type: 'int64_t'>
	<returns: 'int64_t'>
	0 to: last do: [:p |
		(hay at: p) = (needle at: 0) ifTrue: [
			(probe clobber: needle index: p) ~= 0 ifTrue: [^p]]].
	^-1
! !

VMModule subclass: #RejectCollisionFixture
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!RejectCollisionFixture methodsFor: 'probe'!
ltCollision: hay needle: needle last: last
	<export>
	<var: #hay type: 'uint8_t *'>
	<var: #needle type: 'uint8_t *'>
	<var: #last type: 'int64_t'>
	<returns: 'int64_t'>
	0 to: last do: [:i |
		(hay at: i) = (needle at: 0) ifTrue: [^i]].
	^-1
! !

!RejectCollisionFixture class methodsFor: 'probe'!
writeProbesTo: directory
	File writeText: (self assemblyWithRaw: false) to: directory , '/shadow.s'.
	File writeText: (self assemblyWithRaw: true) to: directory , '/raw.s'
!
assemblyWithRaw: raw
	| translator original type expression body typed emitter |
	translator := VMTranslator modules: {self} header: 'fixture'.
	translator setArch: #x86_64; setOS: #linux.
	original := translator prepareTypedFunctions first.
	type := translator registry at: 'uint8_t'.
	expression := raw
		ifTrue: [CRaw pureText: 'PROT_EXEC' type: type]
		ifFalse: [CVarRef name: '__lt_invariant_1' type: type].
	body := CBlock new addAll: original body statements allButLast;
		add: (CReturn expression: expression); yourself.
	typed := TCFunction new setFunction: original function locals: original locals body: body; yourself.
	emitter := LTNativeModule new
		setFunctions: {typed} modules: translator translatedModules
		selected: (IdentitySet with: self) translator: translator.
	raw ifFalse: [emitter addGlobal: '__lt_invariant_1' type: type external: true].
	^emitter assembly
! !
