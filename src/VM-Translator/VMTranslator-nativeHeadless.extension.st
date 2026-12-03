!VMTranslator class methodsFor: 'native VM'!
nativeLinuxX86Translator
	^(self modules: self vmModules header: 'samaltak') setArch: #x86_64; yourself
! !

!VMTranslator methodsFor: 'native VM'!
nativeHeadlessModuleClasses
	"Use the hosted core and headless platform; type with all host OSes for interface signatures."
	^(self translatedModules select: [:m |
		(self isPlatformModule: m) not and: [m moduleClass targetOS isNil or: [m moduleClass targetOS = #linux]]])
		collect: [:m | m moduleClass]
!
nativeHeadlessModule
	^(self nativeModuleForModules: self nativeHeadlessModuleClasses outlining: true) forExecutable
!
nativeHeadlessAssembly
	^self nativeHeadlessModule assemblyWithPrimitiveTable
!
nativeHeadlessDiagnose
	| failures |
	failures := self nativeHeadlessModule assemblyErrors.
	failures do: [:message |
		Smalltalk vm stderrWrite: message, (String with: Character lf)].
	failures isEmpty ifFalse: [
		self error: failures size printString , ' native emission failures'].
! !
