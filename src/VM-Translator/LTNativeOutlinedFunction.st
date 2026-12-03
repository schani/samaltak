Object subclass: #LTNativeOutlinedFunction
	instanceVariableNames: 'source module cName arguments functionType'
	classVariableNames: ''
	package: 'VM-Translator'!

!LTNativeOutlinedFunction methodsFor: 'initialization'!
setSource: aTFunction module: caller name: symbol inputs: associations void: voidType
	source := aTFunction.
	module := caller.
	cName := symbol.
	arguments := (associations collect: [:input | input key]) asArray.
	functionType := CFunctionType returning: voidType
		parameters: (associations collect: [:input | input value type]) asArray
		names: (arguments collect: [:arg | LowtalkNames snake: arg]) variadic: false
! !

!LTNativeOutlinedFunction methodsFor: 'accessing'!
arguments
	^arguments
!
cName
	^cName
!
functionType
	^functionType
!
module
	^module
!
parameterTypeAt: index
	^functionType parameterTypes at: index
!
returnType
	^functionType returnType
!
hasPragma: aSymbol
	^false
!
isStatic
	^true
!
printOn: aStream
	aStream print: source
! !
