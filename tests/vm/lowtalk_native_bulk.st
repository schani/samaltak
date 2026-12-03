VMModule subclass: #LTNativeBulkFixture
	instanceVariableNames: 'bulkWords bulkTiny bulkAtomic'
	classVariableNames: ''
	package: 'Tests-VM'!

!LTNativeBulkFixture class methodsFor: 'declarations'!
declarations
	^#((bulkWords 'uint16_t[24]') (bulkTiny 'uint64_t[2]') (bulkAtomic 'atomic_int[24]'))
! !

!LTNativeBulkFixture methodsFor: 'probes'!
bulkGuard: a b: b c: c d: d e: e f: f
	<export>
	<var: #a type: 'uint64_t'>
	<var: #b type: 'uint64_t'>
	<var: #c type: 'uint64_t'>
	<var: #d type: 'uint64_t'>
	<var: #e type: 'uint64_t'>
	<var: #f type: 'uint64_t'>
	<returns: 'uint64_t'>
	22 to: 1 by: -1 do: [:i | bulkWords at: i put: 16r1234].
	^a * b + (a * c) + (a * d) + (a * e) + (a * f)
!
bulkShort
	<export>
	<returns: 'uint64_t'>
	0 to: 1 do: [:i | bulkTiny at: i put: 16rFEDCBA9876543210].
	^bulkTiny at: 1
!
bulkEmpty
	<export>
	<returns: 'int32_t'>
	0 to: -1 do: [:i | bulkWords at: i put: 0].
	^-1
!
bulkOutOfRangeEmpty
	<export>
	<returns: 'int32_t'>
	100 to: 90 do: [:i | bulkWords at: i put: 0].
	^-1
!
bulkUnsigned
	<export>
	<returns: 'uint32_t'>
	0 asUInt32 to: 23 do: [:i | bulkWords at: i put: 65535].
	^0
!
bulkMixedTest
	<export>
	<returns: 'int32_t'>
	-1 to: 22 do: [:i | bulkWords at: i put: 0].
	^0
!
bulkMixedStep
	<export>
	<returns: 'int32_t'>
	23 to: 0 by: -1 do: [:i | bulkWords at: i put: 47].
	^0
!
bulkSignedLimit
	<export>
	0 to: 16r7FFFFFFF do: [:i | bulkWords at: i put: 0]
!
bulkOutOfBounds
	<export>
	0 to: 24 do: [:i | bulkWords at: i put: 0]
!
bulkPointer: ptr
	<export>
	<var: #ptr type: 'uint16_t *'>
	1 to: 22 do: [:i | ptr at: i put: 0]
!
bulkStride
	<export>
	1 to: 22 by: 2 do: [:i | bulkWords at: i put: 0]
!
bulkWrapped
	<export>
	0 asUInt32 to: 16rFFFFFFFF asUInt32 do: [:i | bulkWords at: i put: 0]
!
bulkAlias
	<export>
	<returns: 'int32_t'>
	1 to: 22 do: [:i | bulkWords at: i put: 7].
	^0
!
bulkEffects
	<export>
	1 to: 22 do: [:i |
		bulkWords at: i put: 3.
		bulkWords at: 0 put: 1]
!
bulkAtomic
	<export>
	1 to: 22 do: [:i | bulkAtomic at: i put: 1]
! !

!LTNativeBulkFixture class methodsFor: 'testing'!
emitTo: directory
	| translator functions reference selected module assembly c |
	translator := VMTranslator modules: {self} header: 'bulk'.
	translator setArch: #x86_64; setOS: #linux.
	functions := translator prepareTypedFunctions collect: [:f | self withProbeBody: f].
	module := translator translatedModules first.
	(module globalNamed: 'bulkWords') noteUsedFrom: nil.
	selected := IdentitySet with: self.
	self rejectAtomic: (functions detect: [:f | f function selector = #bulkAtomic])
		module: module selected: selected translator: translator.
	functions := functions reject: [:f | f function selector = #bulkAtomic].
	reference := functions reject: [:f | #(#bulkWrapped #bulkSignedLimit #bulkOutOfBounds) includes: f function selector].
	c := translator cFileFor: module functions: reference.
	File writeText: (translator header: reference) to: directory , '/bulk.h'.
	File writeText: c to: directory , '/ref.c'.
	assembly := (LTNativeModule new
		setFunctions: functions modules: {module} selected: selected translator: translator) assembly.
	File writeText: assembly to: directory , '/native.s'
!
withProbeBody: typed
	"Expose post-loop induction and typed cases not expressible with to:do:."
	| selector loop induction body locals originalReturn result array local unsigned |
	selector := typed function selector.
	(#(#bulkEmpty #bulkOutOfRangeEmpty #bulkGuard:b:c:d:e:f: #bulkAlias #bulkShort
		#bulkUnsigned #bulkMixedTest #bulkMixedStep) includes: selector) ifFalse: [^typed].
	loop := typed body statements first.
	induction := loop init left.
	locals := typed locals.
	unsigned := CIntegerType named: 'uint32_t' size: 4 signed: false.
	selector = #bulkMixedTest ifTrue: [
		loop := CFor init: loop init condition: (self unsignedRight: loop condition type: unsigned)
			step: loop step body: loop body].
	selector = #bulkMixedStep ifTrue: [
		loop := CFor init: loop init condition: loop condition
			step: (self unsignedRight: loop step type: unsigned) body: loop body].
	body := CBlock with: loop.
	selector = #bulkAlias ifTrue: [
		body := CBlock with: (CExprStatement expression:
			(CUnary operator: '&' operand: induction type: induction type pointer)).
		body add: loop].
	(#(#bulkEmpty #bulkOutOfRangeEmpty #bulkUnsigned #bulkMixedTest #bulkMixedStep #bulkAlias) includes: selector)
		ifTrue: [body add: (CReturn expression: induction)].
	selector = #bulkGuard:b:c:d:e:f: ifTrue: [
		originalReturn := typed body statements last expression.
		result := CBinary operator: '+' left: originalReturn right: induction type: originalReturn type.
		body add: (CReturn expression: result)].
	selector = #bulkShort ifTrue: [
		array := loop body statements first expression left base.
		local := CVarRef name: 'fixed' type: array type.
		locals := locals , {CDeclaration name: local name type: local type initializer: nil}.
		body := self moveToLocal: local insteadOf: array in: typed body].
	^TCFunction new setFunction: typed function locals: locals body: body; yourself
!
unsignedRight: binary type: unsigned
	^CBinary operator: binary operator left: binary left
		right: (CConst value: binary right value type: unsigned) type: binary type
!
moveToLocal: local insteadOf: global in: node
	(node class == CVarRef and: [node globalReference == global globalReference]) ifTrue: [^local].
	^LTNativeTreeTransform map: node using: [:child | self moveToLocal: local insteadOf: global in: child]
!
rejectAtomic: typed module: module selected: selected translator: translator
	[(LTNativeModule new
		setFunctions: {typed} modules: {module} selected: selected translator: translator) assembly]
		on: TranslationError do: [:error |
			(error messageText includesSubstring: 'direct atomic assignment') ifTrue: [^self].
			error pass].
	self error: 'expected atomic assignment rejection'
! !
