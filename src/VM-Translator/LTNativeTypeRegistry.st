CTypeRegistry subclass: #LTNativeTypeRegistry
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'VM-Translator'!

!LTNativeTypeRegistry methodsFor: 'private'!
tokenize: aString
	super tokenize: aString.
	(tokens anySatisfy: [:t | #('volatile' '__volatile' '__volatile__') includes: t]) ifTrue: [
		TranslationError signal: 'native: unsupported volatile qualifier in ' , aString]
! !
