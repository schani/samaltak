!VMTranslator methodsFor: 'native assembly'!
nativeAssembly
	"Answer one GNU assembly file targeting x86-64 Linux."
	^(self nativeModuleForModules: moduleClasses) assemblyWithPrimitiveTable
!
nativeAssemblyForModules: aCollection
	"Emit only these module classes; type the whole translation so the other modules can link from C."
	^(self nativeModuleForModules: aCollection) assembly
!
nativeModuleForModules: aCollection
	^self nativeModuleForModules: aCollection outlining: false
!
nativeModuleForModules: aCollection outlining: closed
	| native selected cFunctions outliner |
	((arch notNil and: [arch ~= #x86_64]) or: [os notNil and: [os ~= #linux]]) ifTrue: [
		^self error: 'native assembly targets x86-64 Linux only'].
	selected := IdentitySet withAll: aCollection.
	(selected isEmpty or: [selected size ~= aCollection size]) ifTrue: [
		^self error: 'native assembly requires distinct module classes'].
	selected do: [:c |
		(moduleClasses identityIncludes: c) ifFalse: [self error: 'not a module in this translation: ' , c printString].
		((c targetOS notNil and: [c targetOS ~= #linux]) or: [c targetArch notNil and: [c targetArch ~= #x86_64]]) ifTrue: [
			self error: c name , ': native assembly targets x86-64 Linux only']].
	native := self class new
		setModules: moduleClasses header: headerName registryFrom: [LTNativeTypeRegistry new initializeFromImage];
		reserveExternNamesFrom: (externNameSource ifNil: [self]);
		yourself.
	os notNil ifTrue: [native setOS: os].
	native setArch: #x86_64.
	outliner := closed ifTrue: [LTNativeOutliner new setTranslator: native selected: selected; yourself] ifFalse: [nil].
	cFunctions := native prepareTypedFunctionsWith: outliner.
	^LTNativeModule new
		setFunctions: cFunctions modules: native translatedModules selected: selected translator: native
!
reserveExternNamesFrom: aTranslator
	"Reserve unused extern names too, without using their types in native code."
	externNameSource := aTranslator
! !
