Object subclass: #LTNativeFunction
	instanceVariableNames: 'module function stream prefix labelCounter returnLabel breakLabel entryGuard types locations parameters incomingLocations weights addressed staticTables hasCalls savedRegisters localBytes frameBytes temporaryBytes maximumTemporaryBytes callerHomes callerSites callerSlots stackForwarding reachability joinLowering'
	classVariableNames: ''
	package: 'VM-Translator'!

LTNativeFunction comment: 'I emit one typed Lowtalk function for x86-64 SysV. Register locals hold normalized values. Addressable locals and spills have fixed frame slots.'!

!LTNativeFunction class methodsFor: 'instance creation'!
generate: aTCFunction on: aModuleEmitter
	^self new generate: aTCFunction on: aModuleEmitter
! !

!LTNativeFunction methodsFor: 'generating'!
generate: aTCFunction on: aModuleEmitter
	| assembly optimizer translated names bodyEnd bodyReachability body |
	module := aModuleEmitter.
	function := aTCFunction function.
	module validateSymbol: function cName.
	prefix := '.Llt.fn.' , function cName , '.'.
	labelCounter := 0.
	returnLabel := self freshLabel.
	breakLabel := nil.
	temporaryBytes := 0.
	maximumTemporaryBytes := 0.
	self checkABI: function functionType.
	self checkReturnType: self returnType.
	names := self parameterNames.
	translated := LTNativeConstantPropagation new optimize: aTCFunction.
	translated := LTNativeLocalForwarding new optimize: translated
		parameters: (names with: function functionType parameterTypes collect: [:name :type | name -> type]).
	optimizer := LTNativeLoopOptimizer new.
	translated := optimizer optimize: translated parameters: names.
	self allocate: translated coldNames: optimizer captureNames.
	self prepareStackForwarding.
	stream := WriteStream on: String new.
	reachability := LTNativeReachability new.
	body := self extractEntryGuardFrom: translated.
	self prepareJoinPlanning: body.
	self statement: body.
	joinLowering := nil.
	temporaryBytes = 0 ifFalse: [self error: 'unbalanced expression stack'].
	self finalizeFrame.
	self epilogue.
	bodyEnd := stream position.
	bodyReachability := reachability.
	reachability := nil.
	self emitRecursiveLeafVariants.
	self emitStaticTablesKeepingTargetsIn: bodyReachability.
	self emit: '.size ' , function cName , ', .-' , function cName.
	assembly := bodyReachability prune: stream contents through: bodyEnd.
	stackForwarding reset.
	stream := WriteStream on: String new.
	self prologue.
	^stream contents , assembly
!
prologue
	| name |
	name := function cName.
	self emit: '.text'.
	self emit: '.p2align 4'.
	function isStatic ifFalse: [self emit: '.globl ' , name].
	self emit: '.type ' , name , ', @function'.
	self label: name.
	self emitEntryGuard.
	self emitFrame
!
emitFrame
	self needsFramePointer ifTrue: [
		self emit: 'pushq %rbp'.
		self emit: 'movq %rsp, %rbp'].
	savedRegisters do: [:r | self emit: 'pushq ' , r].
	frameBytes > 0 ifTrue: [self emit: 'subq $' , frameBytes printString , ', %rsp'].
	self loadParameters
!
epilogue
	self label: returnLabel.
	self needsFramePointer ifTrue: [
		savedRegisters isEmpty ifTrue: [
			self emit: 'leave'.
			^self emitTerminal: 'ret'].
		frameBytes > 0 ifTrue: [
			self emit: 'leaq -' , (savedRegisters size * 8) printString , '(%rbp), %rsp']].
	savedRegisters reverseDo: [:r | self emit: 'popq ' , r].
	self needsFramePointer ifTrue: [self emit: 'popq %rbp'].
	self emitTerminal: 'ret'
!
needsFramePointer
	^hasCalls or: [frameBytes > 0 or: [incomingLocations anySatisfy: [:loc | loc isInteger]]]
! !

!LTNativeFunction methodsFor: 'allocation'!
allocate: aTCFunction
	^self allocate: aTCFunction coldNames: #()
!
allocate: aTCFunction coldNames: coldNames
	| body declarations names tables |
	body := aTCFunction body.
	declarations := aTCFunction locals.
	tables := declarations select: [:d | d isStatic].
	self prepareStorage: declarations.
	self scan: body weight: 1.
	coldNames do: [:name | weights at: name put: 0].
	names := parameters , ((declarations reject: [:d | d isStatic]) collect: [:d | d name]).
	self allocateRegistersFor: names body: body tables: tables.
	self allocateSpillsFor: names.
	self allocateCallerSlots
!
prepareStorage: declarations
	types := Dictionary new.
	locations := Dictionary new.
	weights := Dictionary new.
	addressed := Set new.
	hasCalls := false.
	callerHomes := nil.
	callerSites := nil.
	callerSlots := nil.
	staticTables := OrderedCollection new.
	parameters := self parameterNames.
	parameters with: function functionType parameterTypes do: [:n :declared |
		| type |
		type := declared isArray ifTrue: [self valueType: declared] ifFalse: [declared].
		self requireScalarType: type.
		types at: n put: type].
	incomingLocations := self argumentLocationsFor: (parameters collect: [:n | types at: n]).
	declarations do: [:d |
		d isStatic
			ifTrue: [self allocateStatic: d]
			ifFalse: [
				d initializer notNil ifTrue: [self error: 'initialized stack local ' , d name].
				types at: d name put: d type]]
!
allocateRegistersFor: names body: body tables: tables
	| order ranked registers allocation homes spills promotion |
	order := Dictionary new.
	names doWithIndex: [:n :i | order at: n put: i].
	ranked := (names select: [:n |
		(weights includesKey: n) and: [(addressed includes: n) not and: [
			self canAllocateRegisterFor: (types at: n)]]]) asSortedCollection: [:a :b |
		(weights at: a) > (weights at: b) or: [(weights at: a) = (weights at: b) and: [
			(order at: a) < (order at: b)]]].
	registers := OrderedCollection new.
	hasCalls ifFalse: [registers addAll: #('%rdi' '%rsi' '%r8' '%r9')].
	registers addAll: self nonvolatileRegisters.
	allocation := LTNativeAllocation new
		allocate: ranked body: body parameters: parameters incoming: incomingLocations
		registers: registers dispatchTables: tables.
	allocation keysAndValuesDo: [:n :r | locations at: n put: r].
	homes := allocation values asSet.
	savedRegisters := self nonvolatileRegisters select: [:r | homes includes: r].
	hasCalls ifFalse: [^self].
	spills := ranked reject: [:n | (locations includesKey: n) or: [(weights at: n) < 2]].
	spills isEmpty ifTrue: [^self].
	promotion := LTNativeAllocation new
		promote: spills body: body parameters: parameters incoming: incomingLocations
		dispatchTables: tables registers: self volatileHomeRegisters clobber: [:callee | self mayCall: callee].
	promotion first isEmpty ifTrue: [^self].
	callerHomes := promotion first.
	callerSites := promotion second.
	callerHomes keysAndValuesDo: [:n :r | locations at: n put: r]
!
volatileHomeRegisters
	^#('%rdi' '%rsi' '%r8' '%r9')
!
allocateCallerSlots
	callerHomes ifNil: [^self].
	callerSlots := Dictionary new.
	self volatileHomeRegisters do: [:r |
		(callerHomes values includes: r) ifTrue: [
			localBytes := self roundUp: localBytes + 8 to: 8.
			callerSlots at: r put: '-' , localBytes printString , '(%rbp)']]
!
canAllocateRegisterFor: type
	| base |
	(self isScalarType: type) ifFalse: [^false].
	base := type.
	[base isKindOf: CTypedefType] whileTrue: [
		(#('atomic_int' 'atomic_bool') includes: base name) ifTrue: [^false].
		base := base base].
	^(#('atomic_int' 'atomic_bool') includes: base name) not
!
allocateSpillsFor: names
	| parameterIndices |
	parameterIndices := Dictionary new.
	parameters doWithIndex: [:n :i | parameterIndices at: n put: i].
	localBytes := savedRegisters size * 8.
	names do: [:n |
		((weights includesKey: n) and: [(locations includesKey: n) not]) ifTrue: [
			| i incoming t alignment |
			i := parameterIndices at: n ifAbsent: [0].
			incoming := i = 0 ifTrue: [nil] ifFalse: [incomingLocations at: i].
			incoming isInteger
				ifTrue: [locations at: n put: (self incomingStackArgument: incoming)]
				ifFalse: [
					t := types at: n.
					alignment := LTNativeLinuxABI alignmentOf: t.
					alignment > 16 ifTrue: [self error: 'over-aligned stack local ' , n].
					localBytes := self roundUp: localBytes + (LTNativeLinuxABI sizeOf: t) to: alignment.
					locations at: n put: '-' , localBytes printString , '(%rbp)']]]
!
allocateStatic: aDeclaration
	| table symbol |
	table := aDeclaration initializer.
	(table isKindOf: CDispatchTable) ifFalse: [self error: 'unsupported static local ' , aDeclaration name].
	symbol := self freshLabel.
	types at: aDeclaration name put: aDeclaration type.
	locations at: aDeclaration name put: symbol , '(%rip)'.
	staticTables add: symbol -> table
!
emitStaticTablesKeepingTargetsIn: aReachability
	staticTables isEmpty ifTrue: [^self].
	self emit: '.pushsection .data.rel.ro.local,"aw",@progbits'.
	staticTables do: [:entry |
		self emit: '.p2align 3'.
		self label: entry key.
		entry value labels do: [:name |
			| target |
			target := self namedLabel: name.
			aReachability addressTaken: target.
			self emit: '.quad ' , target]].
	self emit: '.popsection'
!
finalizeFrame
	| used |
	used := maximumTemporaryBytes = 0
		ifTrue: [localBytes]
		ifFalse: [(self roundUp: localBytes to: 8) + maximumTemporaryBytes].
	hasCalls ifTrue: [used := self roundUp: used to: 16].
	frameBytes := used - (savedRegisters size * 8)
!
parameterNames
	"Mirror the typed tree's reservation of argument names."
	| names |
	names := OrderedCollection new.
	function arguments do: [:a |
		| base name suffix |
		base := LowtalkNames snake: a.
		name := base.
		suffix := 1.
		[names includes: name] whileTrue: [
			suffix := suffix + 1.
			name := base , '_' , suffix printString].
		names add: name].
	^names asArray
!
scan: aNode weight: weight
	aNode isNil ifTrue: [^self].
	(aNode isKindOf: CVarRef) ifTrue: [
		(aNode isGlobalReference not and: [types includesKey: aNode name]) ifTrue: [
			weights at: aNode name put: (weights at: aNode name ifAbsent: [0]) + weight].
		^self].
	(aNode isKindOf: CUnary) ifTrue: [
		(aNode operator = '&' and: [(aNode operand isKindOf: CVarRef) and: [aNode operand isGlobalReference not]]) ifTrue: [
			addressed add: aNode operand name].
		^self scan: aNode operand weight: weight].
	(aNode isKindOf: CCall) ifTrue: [
		| callee |
		callee := aNode function.
		(self mayCall: callee) ifTrue: [hasCalls := true].
		callee isString ifFalse: [self scan: callee weight: weight].
		^self scanAll: aNode arguments weight: weight].
	(aNode isKindOf: CFor) ifTrue: [
		self scan: aNode init weight: weight.
		^self scanAll: {aNode condition. aNode step. aNode body} weight: (weight * 4 min: 256)].
	(aNode isKindOf: CWhile) ifTrue: [
		^self scanAll: {aNode condition. aNode body} weight: (weight * 4 min: 256)].
	(aNode isKindOf: CBlock) ifTrue: [^self scanAll: aNode statements weight: weight].
	(aNode isKindOf: CBinary) ifTrue: [^self scanAll: {aNode left. aNode right} weight: weight].
	(aNode isKindOf: CIndex) ifTrue: [^self scanAll: {aNode base. aNode index} weight: weight].
	(aNode isKindOf: CMember) ifTrue: [^self scan: aNode base weight: weight].
	(aNode isKindOf: CCast) ifTrue: [^self scan: aNode operand weight: weight].
	(aNode isKindOf: CConditional) ifTrue: [
		^self scanAll: {aNode condition. aNode trueExpression. aNode falseExpression} weight: weight].
	(aNode isKindOf: CStatementExpr) ifTrue: [^self scanAll: {aNode block. aNode result} weight: weight].
	(aNode isKindOf: CIf) ifTrue: [
		^self scanAll: {aNode condition. aNode thenBlock. aNode elseBlock} weight: weight].
	(aNode isKindOf: CSwitch) ifTrue: [
		self scanAll: {aNode expression. aNode defaultBlock} weight: weight.
		^aNode cases do: [:c | self scan: c value weight: weight]].
	((aNode isKindOf: CReturn) or: [aNode isKindOf: CExprStatement]) ifTrue: [
		^self scan: aNode expression weight: weight].
	(aNode isKindOf: CGoto) ifTrue: [^self scan: aNode computed weight: weight]
!
scanAll: aCollection weight: weight
	aCollection do: [:a | self scan: a weight: weight]
!
mayCall: callee
	| library |
	callee isString ifFalse: [^true].
	library := module libraryForFunction: callee.
	(callee = 'CPU_COUNT' and: [library == LinuxJit]) ifTrue: [^true].
	^(module signatureFor: callee) notNil and: [library ~~ Sse2]
!
loadParameters
	| moves scheduled displaced |
	"Spill stack homes before scheduling register moves."
	parameters doWithIndex: [:n :i |
		| loc source t |
		loc := locations at: n ifAbsent: [nil].
		source := incomingLocations at: i.
		(source isString and: [loc notNil and: [(loc beginsWith: '%') not]]) ifTrue: [
			t := types at: n.
			t isFloat
				ifTrue: [self moveFloat: t from: source to: loc]
				ifFalse: [self storeType: t from: source to: loc]]].
	moves := OrderedCollection new.
	parameters doWithIndex: [:n :i |
		| loc source |
		loc := locations at: n ifAbsent: [nil].
		source := incomingLocations at: i.
		(loc notNil and: [loc beginsWith: '%']) ifTrue: [
			moves add: {loc. {source}. types at: n}]].
	scheduled := self orderRegisterMoves: moves.
	scheduled ifNotNil: [
		^scheduled do: [:move | self loadParameterOf: move third from: move second first into: move first]].
	displaced := self saveOverwrittenParameterSources.
	parameters doWithIndex: [:n :i |
		| loc source t |
		loc := locations at: n ifAbsent: [nil].
		(loc notNil and: [loc beginsWith: '%']) ifTrue: [
			t := types at: n.
			source := incomingLocations at: i.
			displaced ifNotNil: [source := displaced at: source ifAbsent: [source]].
			self loadParameterOf: t from: source into: loc]]
!
loadParameterOf: type from: source into: destination
	| operand |
	operand := source isInteger ifTrue: [self incomingStackArgument: source] ifFalse: [source].
	(operand beginsWith: '%xmm') ifTrue: [
		self moveFloat: type from: operand to: '%rax'.
		operand := '%rax'].
	self loadType: type from: operand into: destination
!
orderRegisterMoves: moves
	"Don't overwrite a register that another pending move still reads."
	| pending ordered |
	pending := moves copy.
	ordered := OrderedCollection new.
	[pending isEmpty] whileFalse: [
		| ready |
		ready := pending detect: [:move |
			pending noneSatisfy: [:other | move ~~ other and: [other second includes: move first]]]
			ifNone: [^nil].
		pending remove: ready.
		ordered add: ready].
	^ordered
!
saveOverwrittenParameterSources
	| displaced written |
	callerSlots ifNil: [^nil].
	displaced := Dictionary new.
	written := Set new.
	parameters doWithIndex: [:n :i |
		| loc source |
		loc := locations at: n ifAbsent: [nil].
		source := incomingLocations at: i.
		(loc notNil and: [loc beginsWith: '%']) ifTrue: [
			(written includes: source) ifTrue: [
				| slot |
				slot := callerSlots at: source.
				displaced at: source put: slot.
				self emit: 'movq ' , source , ', ' , slot].
			(callerSlots includesKey: loc) ifTrue: [written add: loc]]].
	^displaced
!

argumentRegisters
	^#('%rdi' '%rsi' '%rdx' '%rcx' '%r8' '%r9')
!
nonvolatileRegisters
	^#('%rbx' '%r12' '%r13' '%r14' '%r15')
!
incomingStackArgument: offset
	^(offset + 16) printString , '(%rbp)'
!
argumentLocationsFor: argumentTypes
	| regs |
	(argumentTypes anySatisfy: [:t | t isFloat]) ifTrue: [^self sysVLocationsFor: argumentTypes].
	regs := self argumentRegisters.
	^((1 to: argumentTypes size) collect: [:i |
		i <= regs size ifTrue: [regs at: i] ifFalse: [(i - regs size - 1) * 8]]) asArray
!
roundUp: bytes to: alignment
	^((bytes + alignment - 1) // alignment) * alignment
! !

!LTNativeFunction methodsFor: 'output'!
prepareStackForwarding
	| private untrusted |
	private := Set new.
	untrusted := Set new.
	locations keysAndValuesDo: [:name :operand |
		(operand beginsWith: '-') ifTrue: [
			((addressed includes: name) not and: [self canAllocateRegisterFor: (types at: name)])
				ifTrue: [private add: operand]
				ifFalse: [untrusted add: operand]]].
	untrusted do: [:slot | private remove: slot ifAbsent: []].
	stackForwarding := LTNativeStackForwarding new privateSlots: private
!
emit: aString
	"Unclassified assembly must not participate in the graph."
	(reachability notNil and: [
		aString first = $. or: [aString first = $j or: [
			aString = 'ret' or: [aString = 'ud2']]]]) ifTrue: [reachability opaque].
	self emitInstruction: aString
!
emitBranch: instruction to: target fallsThrough: fallsThrough
	self emitInstruction: instruction , ' ' , target.
	reachability ifNotNil: [
		reachability endAt: stream position target: target fallsThrough: fallsThrough]
!
emitTerminal: instruction
	self emitInstruction: instruction.
	reachability ifNotNil: [
		reachability endAt: stream position target: nil fallsThrough: false]
!
emitInstruction: aString
	stackForwarding ifNotNil: [stackForwarding reset].
	self emitMove: aString
!
emitMove: aString
	"Known moves update the forwarding state before writing."
	stream tab; nextPutAll: aString; lf
!
label: aString
	reachability ifNotNil: [reachability label: aString at: stream position].
	stackForwarding ifNotNil: [stackForwarding reset].
	stream nextPutAll: aString; nextPut: $:; lf
!
freshLabel
	labelCounter := labelCounter + 1.
	^prefix , labelCounter printString
!
namedLabel: aString
	module validateSymbol: aString.
	^prefix , 'label.' , aString
!
returnLabel
	^returnLabel
!
returnType
	^function functionType returnType
!
module
	^module
!
pushRax
	| slot |
	temporaryBytes := temporaryBytes + 8.
	maximumTemporaryBytes := maximumTemporaryBytes max: temporaryBytes.
	slot := self currentTemporary.
	stackForwarding ifNotNil: [stackForwarding storePrivate: '%rax' at: slot bytes: 8].
	self emitMove: 'movq %rax, ' , slot
!
popInto: aString
	self loadWordFrom: self currentTemporary into: aString.
	temporaryBytes := temporaryBytes - 8
!
currentTemporary
	temporaryBytes <= 0 ifTrue: [self error: 'expression stack underflow'].
	^'-' , ((self roundUp: localBytes to: 8) + temporaryBytes) printString , '(%rbp)'
!
withTemporaryBytes: count alignment: alignment do: aBlock
	| base saved |
	alignment > 16 ifTrue: [self error: 'over-aligned expression temporary'].
	base := self roundUp: localBytes to: 8.
	saved := temporaryBytes.
	temporaryBytes := (self roundUp: base + saved + count to: (alignment max: 8)) - base.
	maximumTemporaryBytes := maximumTemporaryBytes max: temporaryBytes.
	^[aBlock value: self currentTemporary] ensure: [temporaryBytes := saved]
! !

!LTNativeFunction methodsFor: 'variables'!
variableOperand: aCVarRef
	aCVarRef isGlobalReference ifTrue: [^self globalMemoryOperand: aCVarRef].
	^locations at: aCVarRef name ifAbsent: [nil]
!
globalMemoryOperand: aCVarRef
	| type symbol |
	aCVarRef isLvalue ifFalse: [^nil].
	symbol := module directGlobalSymbolFor: aCVarRef.
	symbol isNil ifTrue: [^nil].
	type := aCVarRef type.
	(self isScalarType: type) ifFalse: [^nil].
	((self valueType: type) name beginsWith: 'atomic_') ifTrue: [^nil].
	(LTNativeLinuxABI sizeOf: type) = type size ifFalse: [^nil].
	^symbol , '(%rip)'
!
registerOfVariable: aCVarRef
	| loc |
	loc := self variableOperand: aCVarRef.
	^(loc notNil and: [loc beginsWith: '%']) ifTrue: [loc] ifFalse: [nil]
!
variableType: aCVarRef
	aCVarRef isGlobalReference ifTrue: [^aCVarRef type].
	^types at: aCVarRef name ifAbsent: [aCVarRef type]
!
readVariable: aCVarRef
	| loc type |
	type := self variableType: aCVarRef.
	((aCVarRef isKindOf: CSymbolAddress) or: [type isArray or: [type isFunction]]) ifTrue: [^self addressOfVariable: aCVarRef].
	loc := self variableOperand: aCVarRef.
	loc isNil ifTrue: [
		self addressOfVariable: aCVarRef.
		loc := '(%rax)'].
	(loc beginsWith: '%') ifTrue: [^self loadWordFrom: loc into: '%rax'].
	self loadType: type from: loc
!
addressOfVariable: aCVarRef
	| loc name |
	name := aCVarRef name.
	aCVarRef isGlobalReference
		ifTrue: [
			loc := module directGlobalSymbolFor: aCVarRef.
			loc notNil ifTrue: [^self emit: 'leaq ' , loc , '(%rip), %rax']]
		ifFalse: [
			loc := self variableOperand: aCVarRef.
			loc notNil ifTrue: [
				(loc beginsWith: '%') ifTrue: [self error: 'register local is not addressable: ' , name].
				^self emit: 'leaq ' , loc , ', %rax'].
			(types includesKey: name) ifTrue: [self error: 'local has no storage: ' , name]].
	self symbolAddress: (module symbolForVariable: aCVarRef) into: '%rax'
!
storeVariable: aCVarRef
	self normalize: (self variableType: aCVarRef).
	self storeNormalizedVariable: aCVarRef
!
storeNormalizedVariable: aCVarRef
	| loc |
	loc := self variableOperand: aCVarRef.
	loc isNil ifTrue: [
		(aCVarRef isGlobalReference not and: [types includesKey: aCVarRef name]) ifTrue: [self error: 'local has no storage: ' , aCVarRef name].
		self symbolAddress: (module symbolForVariable: aCVarRef) into: '%r11'.
		loc := '(%r11)'].
	(loc beginsWith: '%') ifTrue: [^self loadWordFrom: '%rax' into: loc].
	self storeType: (self variableType: aCVarRef) to: loc
!
symbolAddress: name into: register
	module validateSymbol: name.
	((module isGlobal: name) or: [(module signatureFor: name) notNil]) ifFalse: [
		^self error: 'undeclared native symbol ' , name].
	self emit: 'movq ' , name , '@GOTPCREL(%rip), ' , register
! !

!LTNativeFunction methodsFor: 'scalar types'!
valueType: type
	| t |
	t := type.
	[t isKindOf: CTypedefType] whileTrue: [t := t base].
	^t isArray ifTrue: [t decayed] ifFalse: [t]
!
isScalarType: type
	^type isScalar and: [#(1 2 4 8) includes: type size]
!
requireScalarType: type
	(self isScalarType: type) ifFalse: [self error: 'unsupported native scalar type ' , type name]
!
checkReturnType: type
	type isVoid ifFalse: [self requireScalarType: type]
!
returnValue: aCExpr
	| t |
	t := self returnType.
	self expression: aCExpr.
	self convertExpressionFrom: aCExpr type to: t.
	t isFloat ifTrue: [self moveFloat: t from: '%rax' to: '%xmm0']
!
normalize: type
	type isVoid ifTrue: [^self].
	type isBool ifTrue: [
		self emit: 'testq %rax, %rax'.
		self emit: 'setne %al'.
		^self emit: 'movzbl %al, %eax'].
	self loadType: type from: '%rax' into: '%rax'
!
loadType: type from: source
	^self loadType: type from: source into: '%rax'
!
loadType: type from: source into: destination
	| bytes signed instruction dest operand |
	self requireScalarType: type.
	bytes := type size.
	bytes = 8 ifTrue: [^self loadWordFrom: source into: destination].
	operand := self forwardLoad: source bytes: bytes into: destination.
	signed := type isInteger and: [type isSigned].
	dest := destination.
	instruction := bytes = 4
		ifTrue: [signed
			ifTrue: ['movslq']
			ifFalse: [dest := self register: destination bytes: 4. 'movl']]
		ifFalse: [bytes = 2
			ifTrue: [signed ifTrue: ['movswq'] ifFalse: ['movzwq']]
			ifFalse: [signed ifTrue: ['movsbq'] ifFalse: ['movzbq']]].
	self emitMove: instruction , ' ' , (self register: operand bytes: bytes) , ', ' , dest
!
loadWordFrom: source into: destination
	| operand |
	source = destination ifTrue: [^self].
	operand := self forwardLoad: source bytes: 8 into: destination.
	operand = destination ifFalse: [self emitMove: 'movq ' , operand , ', ' , destination]
!
forwardLoad: source bytes: bytes into: destination
	^stackForwarding
		ifNil: [source]
		ifNotNil: [stackForwarding load: source bytes: bytes into: destination]
!
storeType: type to: destination
	^self storeType: type from: '%rax' to: destination
!
storeType: type from: source to: destination
	| bytes |
	self requireScalarType: type.
	bytes := type size.
	stackForwarding ifNotNil: [stackForwarding store: source bytes: bytes to: destination].
	self emitMove: 'mov' , (self suffixForBytes: bytes) , ' ' ,
		(self register: source bytes: bytes) , ', ' , (self register: destination bytes: bytes)
!
suffixForBytes: bytes
	bytes = 8 ifTrue: [^'q'].
	bytes = 4 ifTrue: [^'l'].
	bytes = 2 ifTrue: [^'w'].
	bytes = 1 ifTrue: [^'b'].
	^self error: 'invalid x86 operand width'
!
register: operand bytes: bytes
	| row index |
	(bytes = 8 or: [(operand beginsWith: '%') not]) ifTrue: [^operand].
	(operand at: 3) isDigit ifTrue: [
		^operand , (bytes = 4 ifTrue: ['d'] ifFalse: [self suffixForBytes: bytes])].
	row := #(
		#('%rax' '%eax' '%ax' '%al') #('%rbx' '%ebx' '%bx' '%bl')
		#('%rcx' '%ecx' '%cx' '%cl') #('%rdx' '%edx' '%dx' '%dl')
		#('%rsi' '%esi' '%si' '%sil') #('%rdi' '%edi' '%di' '%dil')
		#('%rsp' '%esp' '%sp' '%spl') #('%rbp' '%ebp' '%bp' '%bpl'))
		detect: [:r | r first = operand].
	index := bytes = 4 ifTrue: [2] ifFalse: [bytes = 2 ifTrue: [3] ifFalse: [4]].
	^row at: index
! !

!LTNativeFunction methodsFor: 'calls'!
checkABI: aCFunctionType
	| signature abi |
	signature := aCFunctionType.
	[signature isKindOf: CTypedefType] whileTrue: [signature := signature base].
	abi := signature abi.
	(abi isNil or: [abi = 'sysv_abi']) ifFalse: [self error: 'unsupported native calling convention ' , abi]
!
call: aCCall
	^self call: aCCall preservingAt: aCCall
!
call: aCCall preservingAt: site
	| callee args signature argumentTypes placement stackBytes preserved |
	(self emitIntrinsic: aCCall) ifTrue: [^self].
	(self vectorIntrinsic: aCCall) ifTrue: [^self].
	callee := aCCall function.
	args := aCCall arguments.
	signature := self signatureForCall: callee.
	hasCalls ifFalse: [self error: 'native call not accounted for in frame allocation'].
	self checkABI: signature.
	self checkReturnType: aCCall type.
	argumentTypes := self callArgumentTypes: args signature: signature.
	placement := self argumentLocationsFor: argumentTypes.
	"Stage values before changing any ABI register or moving %rsp."
	callee isString ifFalse: [
		self expression: callee.
		self pushRax].
	preserved := callerSites isNil ifTrue: [#()] ifFalse: [
		| live |
		live := callerSites at: site ifAbsent: [self error: 'untracked caller-save site'].
		self volatileHomeRegisters select: [:r | live includes: r]].
	stackBytes := 0.
	(callee isString and: [self placeDirectArguments: args types: argumentTypes into: placement preserving: preserved])
		ifFalse: [
			self stageArguments: args types: argumentTypes into: placement preserving: preserved.
			stackBytes := self outgoingStackBytes: placement.
			stackBytes > 0 ifTrue: [self emit: 'subq $' , stackBytes printString , ', %rsp'].
			2 to: args size do: [:i | self popArgument: (argumentTypes at: i) into: (placement at: i)]].
	callee isString ifFalse: [self popInto: '%r11'].
	signature isVariadic ifTrue: [self setVectorArgumentCount: argumentTypes locations: placement].
	callee isString
		ifTrue: [self emitDirectCall: aCCall]
		ifFalse: [self emit: 'call *%r11'].
	stackBytes > 0 ifTrue: [self emit: 'addq $' , stackBytes printString , ', %rsp'].
	preserved do: [:r | self emit: 'movq ' , (callerSlots at: r) , ', ' , r].
	self readCallResult: aCCall type
!
signatureForCall: callee
	| signature |
	callee isString ifFalse: [
		^callee type isFunction ifTrue: [callee type] ifFalse: [callee type target]].
	module validateSymbol: callee.
	signature := module signatureFor: callee.
	signature ifNotNil: [^signature].
	^self error: ((module isGlobal: callee)
		ifTrue: ['cannot call native data symbol ' , callee]
		ifFalse: ['undeclared native function ' , callee])
!
placeDirectArguments: args types: argumentTypes into: placement preserving: preserved
	"Single-instruction register arguments need no expression-stack staging."
	| moves scheduled |
	moves := OrderedCollection new.
	args doWithIndex: [:arg :i |
		| dest operand |
		dest := placement at: i.
		(dest isString and: [(dest beginsWith: '%xmm') not]) ifFalse: [^false].
		operand := self directWordArgument: arg as: (argumentTypes at: i).
		operand ifNil: [^false].
		moves add: {dest. ((operand second substrings: '(), ') select: [:part | part beginsWith: '%']).
			operand first. operand second}].
	scheduled := self orderRegisterMoves: moves.
	scheduled ifNil: [^false].
	self saveCallerRegisters: preserved.
	scheduled do: [:move |
		move first = move fourth ifFalse: [
			self emit: move third , ' ' , move fourth , ', ' , move first]].
	^true
!
directWordArgument: node as: abiType
	| type operand base delta |
	node isPure ifFalse: [^nil].
	type := self valueType: node type.
	((type isInteger or: [type isPointer]) and: [type size = 8 and: [
		(abiType isInteger or: [abiType isPointer]) and: [abiType size = 8]]]) ifFalse: [^nil].
	operand := self directIntegerOperand: node type: type shift: false.
	"Keep memory reads on the evaluated-argument path."
	operand ifNotNil: [
		((operand beginsWith: '%') or: [operand beginsWith: '$']) ifFalse: [^nil].
		^{ 'movq'. operand }].
	((node isKindOf: CCast) and: [(node operand type isInteger or: [node operand type isPointer]) and: [
		node operand type size = 8]]) ifTrue: [^self directWordArgument: node operand as: abiType].
	((node isKindOf: CBinary) and: [#('+' '-') includes: node operator]) ifFalse: [^nil].
	type isPointer ifTrue: [
		node left type isPointerLike ifFalse: [^nil].
		(self registerDereferenceOperand: node) ifNotNil: [:address | ^{ 'leaq'. address }].
		node operator = '+' ifFalse: [^nil].
		operand := self indexedAddress: node left index: node right
			scale: (self pointerScale: node left type) materialize: false.
		^operand ifNotNil: [{ 'leaq'. operand }]].
	(node left type isInteger and: [node right type isInteger and: [
		(self commonInteger: node left type with: node right type) size = 8]]) ifFalse: [^nil].
	base := self expressionRegister: node left width: 8.
	base ifNil: [^nil].
	delta := self scalarConstant: node right.
	delta ifNil: [^nil].
	node operator = '-' ifTrue: [delta := delta negated].
	delta := self signedBits: delta width: 64.
	(delta between: -16r80000000 and: 16r7FFFFFFF) ifFalse: [^nil].
	^{ 'leaq'. delta printString , '(' , base , ')' }
!
stageArguments: args types: types into: placement preserving: preserved
	| first |
	args isEmpty ifTrue: [^self saveCallerRegisters: preserved].
	args size to: 2 by: -1 do: [:i |
		self argumentValue: (args at: i) as: (types at: i).
		self pushRax].
	"The first scalar argument always gets a register."
	self argumentValue: args first as: types first.
	self saveCallerRegisters: preserved.
	first := placement first.
	(first beginsWith: '%xmm')
		ifTrue: [self moveFloat: types first from: '%rax' to: first]
		ifFalse: [self emit: 'movq %rax, ' , first]
!
saveCallerRegisters: registers
	registers do: [:r | self emit: 'movq ' , r , ', ' , (callerSlots at: r)]
!
callArgumentTypes: args signature: signature
	| fixed types variadic |
	fixed := signature parameterTypes.
	variadic := signature isVariadic.
	(variadic ifTrue: [args size >= fixed size] ifFalse: [args size = fixed size]) ifFalse: [
		^self error: 'native call expects ' , (variadic ifTrue: ['at least '] ifFalse: ['']) ,
			fixed size printString , ' arguments, got ' , args size printString].
	types := OrderedCollection new.
	args doWithIndex: [:arg :i |
		| actual type |
		actual := self valueType: arg type.
		type := i <= fixed size
			ifTrue: [self valueType: (fixed at: i)]
			ifFalse: [self sysVArgumentType: actual fixedType: nil].
		self requireScalarType: actual.
		self requireScalarType: type.
		types add: type].
	^types asArray
!
argumentValue: anExpression as: abiType
	self expression: anExpression.
	self convertExpressionFrom: (self valueType: anExpression type) to: abiType
!
outgoingStackBytes: placement
	| size |
	size := 0.
	placement do: [:loc | loc isInteger ifTrue: [size := size max: loc + 8]].
	^self roundUp: size to: 16
!
popArgument: type into: location
	location isInteger ifTrue: [
		self popInto: '%r10'.
		^self emit: 'movq %r10, ' , location printString , '(%rsp)'].
	(location beginsWith: '%xmm') ifFalse: [^self popInto: location].
	self moveFloat: type from: self currentTemporary to: location.
	temporaryBytes := temporaryBytes - 8
!
setVectorArgumentCount: argumentTypes locations: placement
	| n |
	n := (argumentTypes anySatisfy: [:t | t isFloat])
		ifTrue: [self sysVFPRegisterCount: placement]
		ifFalse: [0].
	n = 0
		ifTrue: [self emit: 'xorl %eax, %eax']
		ifFalse: [self emit: 'movl $' , n printString , ', %eax']
!
readCallResult: type
	type isVoid ifTrue: [^self].
	type isFloat ifTrue: [^self moveFloat: type from: '%xmm0' to: '%rax'].
	self loadType: type from: '%rax' into: '%rax'
! !
