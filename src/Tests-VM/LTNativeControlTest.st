VMModule subclass: #LTNativeDispatchFixture
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!LTNativeDispatchFixture methodsFor: 'probe'!
ltDispatchProbe: key targets: targets
	<export>
	<var: #key type: 'int32_t'>
	<var: #targets type: 'void **'>
	<returns: 'int32_t'>
	^key
! !

TestCase subclass: #LTNativeControlTest
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-VM'!

!LTNativeControlTest methodsFor: 'tests'!
testComputedGoto
	| translator original word pointer targets key table update assembly |
	translator := VMTranslator modules: {LTNativeDispatchFixture} header: 'dispatch'.
	translator setArch: #x86_64.
	original := translator prepareTypedFunctions first.
	word := original function returnType.
	targets := CVarRef name: 'targets' type: (original function parameterTypeAt: 2).
	pointer := targets type target.
	key := CVarRef name: 'key' type: word.
	table := CArrayType of: pointer count: 2.
	update := self assignmentTo: key value: (CBinary operator: '-' left: key right: (CConst value: 37 type: word) type: word).
	#('int8_t' 'uint8_t') with: #('movsbq' 'movzbq') do: [:typeName :extend |
		| index transfer |
		index := CCast to: (translator registry at: typeName) operand: key.
		index := CStatementExpr block: (CBlock with: update) result: index type: index type.
		transfer := CGoto computed: (CIndex base: (CVarRef name: 'ops' type: table) index: index type: pointer).
		assembly := self emit: transfer
			locals: {(CDeclaration name: 'ops' type: table initializer: (CDispatchTable labels: #('first' 'second'))) beStatic; yourself}
			function: original function translator: translator.
		self assert: (assembly includesSubstring: (extend , ' %al, %rax')).
		self assert: (assembly includesSubstring: 'jmp *(%rcx,%rax,8)').
		self assert: (assembly includesSubstring: '.quad .Llt.fn.lt_dispatch_probe.label.first').
		self assert: (assembly includesSubstring: '.quad .Llt.fn.lt_dispatch_probe.label.second').
		self assert: (assembly includesSubstring: '$37').
		self assert: (assembly indexOfSubCollection: '$37') < (assembly indexOfSubCollection: extend)].
	update := self assignmentTo: targets value: (CBinary operator: '+' left: targets
		right: (CConst value: 37 type: word) type: targets type).
	targets := CStatementExpr block: (CBlock with: update) result: targets type: targets type.
	assembly := self emit: (CGoto computed: (CIndex base: targets index: key type: pointer))
		locals: #() function: original function translator: translator.
	self assert: (assembly includesSubstring: '296').
	self assert: (assembly includesSubstring: 'jmp *%rax').
	self deny: (assembly includesSubstring: 'jmp *(%rcx,%rax,8)')
! !

!LTNativeControlTest methodsFor: 'building'!
assignmentTo: variable value: expression
	^CExprStatement expression: (CBinary operator: '=' left: variable right: expression type: variable type)
!
emit: transfer locals: locals function: function translator: translator
	| body typed |
	body := CBlock new add: transfer; yourself.
	#('first' 'second') doWithIndex: [:name :i |
		body add: (CLabel name: name); add: (CReturn expression: (CConst value: i type: function returnType))].
	typed := TCFunction new setFunction: function locals: locals body: body; yourself.
	^(LTNativeModule new
		setFunctions: {typed} modules: translator translatedModules
		selected: (IdentitySet with: LTNativeDispatchFixture) translator: translator) assembly
! !
