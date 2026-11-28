VMPrimitiveModule subclass: #FFIPrimitives
	instanceVariableNames: 'ffiStubs runtimeNative bigint mathNames mathSignatures platformNames platformSignatures bindingSession bindingCount bindingOwners bindingEntries bindingUntryable bindingArities bindingResultTags bindingSerial bindingSerials boundSites boundSiteCount boundSiteTrace boundTraceCounts ownedRows ownedReserved ownedSession ownedSerial'
	classVariableNames: 'FFI_MEMCMP FFI_PLATFORM_BASE FFI_PLATFORM_EXEC FFI_DYNAMIC FFI_BINDING_LIMIT FFI_BOUND_REJECTED FFI_BOUND_SITE_LIMIT FFI_OWNED_LIMIT FFI_OWNED_BYTE_LIMIT'
	package: 'VM-Jit'!

FFIPrimitives comment: 'Prepare resolves an approved symbol and exact signature to a process-local wrapper. A bound send uses a session-tagged index checked against a VM-managed weak receiver reference. Saved images rebind from the symbolic descriptor. Native code must not reenter the VM or retain borrowed memory.'!

!FFIPrimitives class methodsFor: 'declaring'!
declarations
	"Name/signature rows are in stable ID order; never repurpose an ID. Signature nibbles are the argument tags, then the result tag."
	^#((ffiStubs FFIStubCompiler) (runtimeNative RuntimeNativeLoader) (bigint LargeIntegerPrimitives)
		(bindingSession uint64_t) (bindingCount int32_t)
		(bindingOwners 'oop[FFI_BINDING_LIMIT]') (bindingEntries 'uint64_t[FFI_BINDING_LIMIT]')
		(bindingUntryable 'bool[FFI_BINDING_LIMIT]')
		(bindingArities 'uint8_t[FFI_BINDING_LIMIT]') (bindingResultTags 'uint8_t[FFI_BINDING_LIMIT]')
		(bindingSerial uint64_t) (bindingSerials 'uint64_t[FFI_BINDING_LIMIT]')
		(boundSites 'FFIBoundSite[FFI_BOUND_SITE_LIMIT]') (boundSiteCount int32_t)
		(boundSiteTrace bool) (boundTraceCounts 'uint64_t[3]')
		(ownedRows 'FFIOwnedRow[FFI_OWNED_LIMIT]') (ownedReserved uint32_t)
		(ownedSession uint64_t) (ownedSerial uint64_t)
		(mathNames 'const char *[10]' #('sin' 'cos' 'log' 'exp' 'atan' 'sqrt' 'fabs' 'trunc' 'ldexp' 'ilogb'))
		(mathSignatures 'uint32_t[10]' #(16r66 16r66 16r66 16r66 16r66 16r66 16r66 16r66 16r616 16r61))
		(platformNames 'const char *[9]' #('platform_windows_close' 'platform_windows_display_scale' 'platform_windows_refresh_rate'
			'platform_windows_show' 'platform_windows_set_cursor' 'platform_windows_set_text_input_area'
			'pty_resize' 'pty_close' 'pty_foreground'))
		(platformSignatures 'uint32_t[9]' #(16r31 16r36 16r36 16r311 16r31 16r3333331 16r3331 16r31 16r31)))
!
initialize
	FFI_MEMCMP := 11.
	FFI_PLATFORM_BASE := 32.
	FFI_PLATFORM_EXEC := 1542. "Approved platform ID: 1024 + 518."
	FFI_DYNAMIC := 65536.
	FFI_BINDING_LIMIT := 4096.
	FFI_BOUND_SITE_LIMIT := 4096.
	FFI_BOUND_REJECTED := 1.
	FFI_OWNED_LIMIT := 16.
	FFI_OWNED_BYTE_LIMIT := 67108864
! !

!FFIPrimitives methodsFor: 'bound primitives'!
primFFIPrepare
	<vmPrimitive: 263 name: 'ffiPrepare'>
	| owner arity entry slot result untryable stateless |
	self argCount = 0 ifFalse: [^self fail].
	owner := self receiver.
	arity := self local: 'int32_t'.
	entry := self boundEntry: owner into: arity.
	entry = FFI_BOUND_REJECTED ifTrue: [^self fail].
	entry ~= 0 ifTrue: [^self answerBool: true].
	stateless := ffiStubs canPublishCode not.
	result := self local: 'int32_t'.
	untryable := self local: 'bool'.
	entry := self prepareEntry: (self element: owner at: 0) into: arity result: result untryable: untryable staticOnly: stateless.
	entry = 0 ifTrue: [^self fail].
	stateless ifTrue: [^self answerBool: true].
	self ensureBindingSession ifFalse: [^self fail].
	slot := self bindingSlotFor: owner.
	slot < 0 ifTrue: [
		"Make dead owners reusable if the table is full."
		gc fullGC.
		owner := self receiver.
		slot := self bindingSlotFor: owner.
		slot < 0 ifTrue: [^self fail]].
	bindingOwners at: slot put: owner.
	bindingEntries at: slot put: entry.
	bindingArities at: slot put: arity value asUInt8.
	bindingResultTags at: slot put: result value asUInt8.
	bindingUntryable at: slot put: untryable value.
	untryable value ifTrue: [
		primitives installTryGuard: (self functionPointer: #canTryBoundOwner:) for: 264.
		primitives installTryGuard: (self functionPointer: #canTryBoundOwner:) for: 265].
	"The image token may recur when a weak slot is reused. Machine code checks a separate, never-reused serial. On exhaustion, keep serving the ordinary primitive."
	bindingSerial < 16rFFFFFFFFFFFFFFFF ifTrue: [bindingSerial := bindingSerial + 1].
	bindingSerials at: slot put: (bindingSerial = 16rFFFFFFFFFFFFFFFF ifTrue: [0] ifFalse: [bindingSerial]).
	self storeRef: owner at: 1 put: (self intOop: ((bindingSession bitOr: slot asUInt64) asInt64)).
	self answerBool: true
!
primFFIBoundInvoke
	<vmPrimitive: 264 name: 'ffiBoundInvoke'>
	| arity entry |
	arity := self local: 'int32_t'.
	entry := self invocationEntry: self receiver into: arity.
	entry = 0 ifTrue: [^self fail].
	entry = FFI_BOUND_REJECTED ifTrue: [^self answerBool: false].
	self argCount = arity value ifFalse: [^self answerBool: false].
	"the launcher rejects a forwarder (becomeForward:): its target instead"
	interpreter followArgs: arity value at: interpreter primStackBase.
	self callBound: entry args: interpreter primStackBase + 1
!
primFFIBoundInvokeArray
	<vmPrimitive: 265 name: 'ffiBoundInvokeArray'>
	self argCount = 1 ifFalse: [^self fail].
	self invokeBoundArray: self arg0
!
invokeBoundArray: args
	<function>
	<var: #args type: 'oop'>
	| arity entry |
	arity := self local: 'int32_t'.
	entry := self invocationEntry: self receiver into: arity.
	entry = 0 ifTrue: [^self fail].
	entry = FFI_BOUND_REJECTED ifTrue: [^self answerBool: false].
	(self isArray: args count: arity value asUInt32) ifFalse: [^self answerBool: false].
	"the launcher rejects a forwarder (becomeForward:): its target instead"
	(self unlikely: gc forwardersExist) ifTrue: [self followElements: args count: arity value].
	self callBound: entry args: (self slotsOf: args)
!
followElements: args count: n
	"While forwarders exist (becomeForward:): args's first n elements their targets, in place."
	<function>
	<var: #args type: 'oop'>
	0 to: n - 1 do: [:i | self storeRef: args at: i put: (self element: args at: i)]
!
callBound: entry args: args
	"The launcher consumes args before entering native code. Result boxing may GC; args is never read again."
	<function>
	<var: #entry type: 'uint64_t'>
	<var: #args type: 'const oop *'>
	| answer |
	answer := (self cCoerce: entry to: 'oop (*)(const oop *)') call: args.
	self answer: (answer = 0 ifTrue: [memory falseOop] ifFalse: [answer])
! !

!FFIPrimitives methodsFor: 'bound send site tracing'!
configureBoundSiteTrace
	"Instrument at VM startup and code generation only; untraced primitives and compiled sends pay no per-call cost."
	<function>
	boundSiteTrace := (libc getenv: 'SAMALTAK_FFI_SITE_TRACE') notNull.
	boundSiteTrace ifTrue: [
		primitives installTraceFunction: (self functionPointer: #traceBoundPrimitive) for: 264]
!
traceBoundPrimitive
	<function>
	boundTraceCounts at: 2 put: (boundTraceCounts at: 2) + 1.
	self primFFIBoundInvoke
!
boundSiteHitAddress
	^boundSiteTrace ifTrue: [self cCoerce: boundTraceCounts to: 'uint64_t'] ifFalse: [0 asUInt64]
!
boundSiteMissAddress
	^boundSiteTrace ifTrue: [self cCoerce: boundTraceCounts + 1 to: 'uint64_t'] ifFalse: [0 asUInt64]
!
printBoundSiteTrace
	<function>
	boundSiteTrace ifTrue: [
		libc fprintf: libc stderr format: 'ffi-site trace hits=%llu misses=%llu primitive=%llu
' with: (boundTraceCounts at: 0) with: (boundTraceCounts at: 1) with: (boundTraceCounts at: 2)]
! !

!FFIPrimitives methodsFor: 'bound send sites'!
newBoundSite
	"Native writable data, independent of executable-page write protection. A failed compile can consume a row until the next cache flush."
	<function>
	<returns: 'FFIBoundSite *'>
	| site |
	boundSiteCount = FFI_BOUND_SITE_LIMIT ifTrue: [^self null].
	site := boundSites + boundSiteCount.
	boundSiteCount := boundSiteCount + 1.
	site ownerAddr: 0.
	^site
!
resetBoundSites
	"Only after all code referencing the rows has been dropped."
	<function>
	boundSiteCount := 0
!
fillBoundSiteFunction
	^self cCoerce: (self functionPointer: #fillBoundSite:owner:method:selector:arity:) to: 'uint64_t'
!
fillBoundSite: site owner: owner method: expected selector: selector arity: n
	"Cold pre-send learning. The ordinary send still runs, whether or not this fills the monomorphic row."
	<function>
	<var: #site type: 'FFIBoundSite *'>
	<var: #owner type: 'oop'>
	<var: #expected type: 'oop'>
	<var: #selector type: 'oop'>
	<var: #n type: 'int32_t'>
	| ownerAddr |
	ownerAddr := site ownerAddr.
	ownerAddr ~= 0 ifTrue: [
		"A live site is monomorphic. A dead/revoked binding can be replaced after normal rebinding."
		((self uint64At: ownerAddr) ~= 0 and: [(self uint64At: site serialAddr) = site serial]) ifTrue: [^self].
		site ownerAddr: 0].
	(expected = 0 or: [selector = 0]) ifTrue: [^self].
	(self isBindingShape: owner) ifFalse: [^self].
	(interpreter lookupMethod: (interpreter receiverClass: owner) selector: selector) = expected ifFalse: [^self].
	((interpreter methodPrim: expected) bitAnd: CM_PRIM_MASK) = 264 ifFalse: [^self].
	(self loadRef: expected at: CM_NUMARGS) = (self intOop: n) ifFalse: [^self].
	self describeBoundOwner: owner arity: n into: site
! !

!FFIPrimitives methodsFor: 'binding slots'!
invocationEntry: owner into: arity
	"On a platform with only static wrappers, reauthorize every call. No token,
	 entropy, or JIT bound-site entry is needed; never retry after entry."
	<function>
	<var: #owner type: 'oop'>
	<var: #arity type: 'int32_t *'>
	<returns: 'uint64_t'>
	| entry result |
	entry := self boundEntry: owner into: arity.
	(entry ~= 0 or: [ffiStubs canPublishCode]) ifTrue: [^entry].
	result := self local: 'int32_t'.
	^self prepareEntry: (self element: owner at: 0) into: arity result: result untryable: self null staticOnly: true
!
canTryBoundOwner: owner
	"Probe only: a prepared exec can replace the VM. Check the live owner before
	 reading its slot; stale tokens cannot enter hosted native code."
	<function>
	<var: #owner type: 'oop'>
	<returns: 'bool'>
	| arity entry |
	arity := self local: 'int32_t'.
	entry := self boundEntry: owner into: arity.
	(entry = 0 or: [entry = FFI_BOUND_REJECTED]) ifTrue: [^true].
	^(bindingUntryable at: (self slotFromToken: (self loadRef: owner at: 1))) not
!
slotFromToken: token
	<var: #token type: 'oop'>
	^((self intVal: token) asUInt64 bitAnd: (FFI_BINDING_LIMIT - 1) asUInt64) asInt32
!
isBindingShape: owner
	<var: #owner type: 'oop'>
	^(owner ~= 0 and: [self isPtr: owner]) and: [
		(self formatOf: owner) = F_FIXED and: [(self numSlots: owner) = 2 and: [self isImmutable: owner]]]
!
boundEntry: owner into: arity
	"Zero permits cold preparation for a missing or stale token. A malformed token or wrong owner in this session is a nonretryable rejection."
	<function>
	<var: #owner type: 'oop'>
	<var: #arity type: 'int32_t *'>
	<returns: 'uint64_t'>
	| token value session slot |
	(self isBindingShape: owner) ifFalse: [^FFI_BOUND_REJECTED].
	token := self loadRef: owner at: 1.
	(self isInt: token) ifFalse: [
		^token = memory nilOop ifTrue: [0] ifFalse: [FFI_BOUND_REJECTED]].
	(self intVal: token) < FFI_BINDING_LIMIT ifTrue: [^FFI_BOUND_REJECTED].
	value := (self intVal: token) asUInt64.
	session := value bitClear: (FFI_BINDING_LIMIT - 1) asUInt64.
	session = bindingSession ifFalse: [^0].
	slot := self slotFromToken: token.
	(slot >= bindingCount or: [(bindingOwners at: slot) ~= owner]) ifTrue: [^FFI_BOUND_REJECTED].
	arity value: (bindingArities at: slot) asInt32.
	^bindingEntries at: slot
!
describeBoundOwner: owner arity: n into: desc
	"Compiler/miss path only. Never prepares a binding or allocates. The owner address points at the existing weak GC slot, not a copy of the oop."
	<function>
	<var: #owner type: 'oop'>
	<var: #n type: 'int32_t'>
	<var: #desc type: 'FFIBoundSite *'>
	<returns: 'bool'>
	| arity entry token slot serial resultTag |
	arity := self local: 'int32_t'.
	entry := self boundEntry: owner into: arity.
	(entry = 0 or: [entry = FFI_BOUND_REJECTED or: [arity value ~= n]]) ifTrue: [^false].
	token := self loadRef: owner at: 1.
	slot := self slotFromToken: token.
	serial := bindingSerials at: slot.
	serial = 0 ifTrue: [^false].
	desc serialAddr: (self cCoerce: bindingSerials + slot to: 'uint64_t').
	desc serial: serial.
	desc entry: entry.
	resultTag := (bindingResultTags at: slot) asUInt64.
	"Opt's descriptor uses the scalar collecting category for any boxer that can GC."
	desc resultTag: (resultTag >= 11 ifTrue: [6 asUInt64] ifFalse: [resultTag]).
	desc token: token.
	desc ownerAddr: (self cCoerce: bindingOwners + slot to: 'uint64_t').
	^true
!
ensureBindingSession
	<function>
	| nonce |
	bindingSession ~= 0 ifTrue: [^true].
	nonce := self local: 'uint64_t'.
	(posix getEntropy: nonce size: 8) ~= 0 ifTrue: [^false].
	bindingSession := (nonce value bitAnd: VM_INT_MAX asUInt64) bitClear: (FFI_BINDING_LIMIT - 1) asUInt64.
	bindingSession = 0 ifTrue: [^false].
	gc registerWeakOwners: (self functionPointer: #updateBindingOwners:) invalidate: (self functionPointer: #invalidateBindings).
	^true
!
bindingSlotFor: owner
	<function>
	<var: #owner type: 'oop'>
	<returns: 'int32_t'>
	<var: #free type: 'int32_t'>
	| free other |
	free := -1.
	0 to: bindingCount - 1 do: [:i |
		other := bindingOwners at: i.
		other = owner ifTrue: [^i asInt32].
		(free < 0 and: [other = 0]) ifTrue: [free := i asInt32]].
	free >= 0 ifTrue: [^free].
	bindingCount = FFI_BINDING_LIMIT ifTrue: [^ -1].
	free := bindingCount.
	bindingCount := bindingCount + 1.
	^free
!
updateBindingOwners: isDead
	"Called after strong tracing, before from-space is reclaimed. These weak oops never keep bindings alive."
	<function>
	<var: #isDead type: 'bool (*)(oop *)'>
	0 to: bindingCount - 1 do: [:i |
		((bindingOwners at: i) ~= 0 and: [isDead call: bindingOwners + i]) ifTrue: [
			bindingOwners at: i put: 0]]
!
invalidateBindings
	"Require a fresh symbolic bind after forwarding or reopening an immutable object."
	<function>
	0 to: bindingCount - 1 do: [:i | bindingOwners at: i put: 0].
	bindingCount := 0.
	bindingSession := 0
!
prepareEntry: descriptor into: arity result: resultOut untryable: untryable staticOnly: staticOnly
	<function>
	<var: #descriptor type: 'oop'>
	<var: #arity type: 'int32_t *'>
	<var: #resultOut type: 'int32_t *'>
	<var: #untryable type: 'bool *'>
	<var: #staticOnly type: 'bool'>
	<var: #n type: 'int32_t'>
	<var: #result type: 'int32_t'>
	<var: #slots type: 'int32_t'>
	<returns: 'uint64_t'>
	| library symbol libraryOop symbolOop libLen symLen tags tagOop count n slots resultOop result target id operation signature tag |
	((self isArray: descriptor count: 4) and: [self isImmutable: descriptor]) ifFalse: [^0].
	libraryOop := self element: descriptor at: 0.
	symbolOop := self element: descriptor at: 1.
	tagOop := self element: descriptor at: 2.
	resultOop := self element: descriptor at: 3.
	((self isPtr: libraryOop) and: [(self isPtr: symbolOop) and: [
		(self isByteArray: tagOop) and: [self isInt: resultOop]]]) ifFalse: [^0].
	((self isImmutable: libraryOop) and: [(self isImmutable: symbolOop) and: [
		self isImmutable: tagOop]]) ifFalse: [^0].
	count := self byteCount: tagOop.
	count > 6 ifTrue: [^0].
	n := count asInt32.
	((self intVal: resultOop) < 1 or: [(self intVal: resultOop) > 15]) ifTrue: [^0].
	result := (self intVal: resultOop) asInt32.
	(result = 5 or: [(result >= 8 and: [result <= 10]) or: [result = 13 or: [result = 14]]]) ifTrue: [^0].
	library := self local: 'uint8_t[128]'.
	symbol := self local: 'uint8_t[128]'.
	libLen := self copyName: libraryOop into: library.
	symLen := self copyName: symbolOop into: symbol.
	(libLen = 0 or: [symLen = 0]) ifTrue: [^0].
	tags := self local: 'uint8_t[6]'.
	libc memcpy: tags from: (self bytesOf: tagOop) size: count.
	slots := n.
	0 to: n - 1 do: [:i |
		((tags at: i) >= 8) ifTrue: [slots := slots + 1]].
	slots > 6 ifTrue: [^0].
	staticOnly ifTrue: [
		"The static table contains only core wrappers, never a platform exec."
		(libc strcmp: (self cCoerce: library to: 'const char *') with: 'vm:core') ~= 0 ifTrue: [^0].
		signature := 0 asUInt32.
		0 to: n - 1 do: [:i |
			tag := tags at: i.
			(tag < 1 or: [tag > 15]) ifTrue: [^0].
			signature := ((signature asUInt64 << 4) bitOr: tag asUInt64) asUInt32].
		arity value: n.
		resultOut value: result.
		^ffiStubs staticCoreEntry: (self cCoerce: symbol to: 'const char *')
			signature: ((signature asUInt64 << 4) bitOr: result asUInt64) asUInt32].
	target := self local: 'uint64_t'.
	id := self resolve: library length: libLen symbol: symbol length: symLen types: tags count: n result: result prepared: true into: target.
	id = 0 ifTrue: [^0].
	untryable value: id = FFI_PLATFORM_EXEC.
	operation := id = FFI_MEMCMP ifTrue: [1] ifFalse: [0].
	arity value: n.
	resultOut value: result.
	^ffiStubs entryFor: target value argumentTags: tags count: n returnTag: result operation: operation
! !

!FFIPrimitives methodsFor: 'primitives'!
primFFIBind
	<vmPrimitive: 250 name: 'ffiBind'>
	self bindOrInvoke: false
!
primFFIInvoke
	<vmPrimitive: 251 name: 'ffiInvoke'>
	self bindOrInvoke: true
!
bindOrInvoke: invoke
	<function>
	<var: #invoke type: 'bool'>
	<var: #first type: 'int32_t'>
	<var: #n type: 'int32_t'>
	<var: #result type: 'int32_t'>
	<var: #slots type: 'int32_t'>
	<var: #slot type: 'int32_t'>
	<var: #tag type: 'uint8_t'>
	| first library symbol libLen symLen tagObject tagBytes tags n resultOop result id target argArray abiTags words entry bits slots slot tag |
	first := invoke ifTrue: [1] ifFalse: [0].
	self argCount = (invoke ifTrue: [6] ifFalse: [4]) ifFalse: [^self fail].
	ffiStubs canPublishCode ifFalse: [^self fail].
	library := self local: 'uint8_t[128]'.
	symbol := self local: 'uint8_t[128]'.
	libLen := self copyName: (self arg: first) into: library.
	symLen := self copyName: (self arg: first + 1) into: symbol.
	(libLen = 0 or: [symLen = 0]) ifTrue: [^self fail].
	tagObject := self arg: first + 2.
	(self isByteArray: tagObject) ifFalse: [^self fail].
	tagBytes := self byteCount: tagObject.
	tagBytes > 6 ifTrue: [^self fail].
	n := tagBytes asInt32.
	tags := self local: 'uint8_t[6]'.
	libc memcpy: tags from: (self bytesOf: tagObject) size: tagBytes.
	"Writable slices and integer magnitudes require a vetted prepared wrapper."
	slots := n.
	0 to: n - 1 do: [:i |
		tag := tags at: i.
		(tag = 9 or: [tag = 10]) ifTrue: [^self fail].
		tag = 8 ifTrue: [slots := slots + 1]].
	slots > 6 ifTrue: [^self fail].
	resultOop := self arg: first + 3.
	(self isInt: resultOop) ifFalse: [^self fail].
	((self intVal: resultOop) < 1 or: [(self intVal: resultOop) > 7 or: [(self intVal: resultOop) = 5]]) ifTrue: [^self fail].
	result := (self intVal: resultOop) asInt32.
	target := self local: 'uint64_t'.
	id := self resolve: library length: libLen symbol: symbol length: symLen types: tags count: n result: result prepared: false into: target.
	id = 0 ifTrue: [^self fail].
	invoke ifFalse: [^self answerInt: id].
	(self arg: 0) = (self intOop: id) ifFalse: [^self fail].
	argArray := self arg: 5.
	(self isArray: argArray count: n asUInt32) ifFalse: [^self fail].
	words := self local: 'uint64_t[6]'.
	abiTags := self local: 'uint8_t[6]'.
	id = FFI_MEMCMP
		ifTrue: [
			(self marshalCompare: argArray into: words) ifFalse: [^self fail].
			libc memcpy: abiTags from: tags size: tagBytes]
		ifFalse: [
			slot := 0.
			0 to: n - 1 do: [:i |
				tag := tags at: i.
				tag = 8 ifTrue: [
					(self borrow: (self element: argArray at: i) into: words + slot length: words + (slot + 1)) ifFalse: [^self fail].
					abiTags at: slot put: 5.
					slot := slot + 1.
					tag := 4]
				ifFalse: [
					(self marshal: (self element: argArray at: i) tag: tag into: words + slot) ifFalse: [^self fail]].
				abiTags at: slot put: tag.
				slot := slot + 1]].
	"From the first borrow to the return of the call: no VM allocation, GC or reentry. Stubs contain only native targets and are cached by the compiler, never by the image."
	entry := ffiStubs downcall: target value types: abiTags count: slots result: result.
	entry = 0 ifTrue: [^self fail].
	bits := (self cCoerce: entry to: 'uint64_t (*)(uint64_t *)') call: words.
	self answer: (self box: bits tag: result)
! !

!FFIPrimitives methodsFor: 'resolution'!
copyName: name into: buf
	"Counted ASCII name on success (also NUL-terminated for the fixed table); zero on rejection."
	<function>
	<var: #name type: 'oop'>
	<var: #buf type: 'uint8_t *'>
	<returns: 'size_t'>
	| f n c |
	(memory isKindOfString: name) ifFalse: [^0].
	f := self formatOf: name.
	n := f >= F_BYTES
		ifTrue: [self byteCount: name]
		ifFalse: [
			(f = F_W32 or: [f = (F_W32 + 1)]) ifFalse: [^0].
			2 * (self numSlots: name) asUInt64 - (f - F_W32) asUInt64].
	(n = 0 or: [n > 127]) ifTrue: [^0].
	0 to: n asInt64 - 1 do: [:i |
		c := memory stringCharAt: name index: i asUInt64.
		(c = 0 or: [c > 127]) ifTrue: [^0].
		buf at: i put: c asUInt8].
	buf at: n put: 0.
	^n
!
resolve: library length: libLen symbol: symbol length: symLen types: tags count: n result: result prepared: prepared into: target
	<function>
	<var: #library type: 'const uint8_t *'>
	<var: #libLen type: 'size_t'>
	<var: #symbol type: 'const uint8_t *'>
	<var: #symLen type: 'size_t'>
	<var: #tags type: 'const uint8_t *'>
	<var: #n type: 'int32_t'>
	<var: #result type: 'int32_t'>
	<var: #target type: 'uint64_t *'>
	<var: #prepared type: 'bool'>
	<returns: 'int32_t'>
	| name lib sig hasPointer hasVettedArgument t id |
	name := self cCoerce: symbol to: 'const char *'.
	lib := self cCoerce: library to: 'const char *'.
	sig := 0 asUInt32.
	hasPointer := false.
	result = 15 ifTrue: [(n = 1 and: [(tags at: 0) = 14]) ifFalse: [^0]].
	hasVettedArgument := result = 11.
	hasVettedArgument ifTrue: [
		(prepared and: [(libc strcmp: lib with: 'vm:core') = 0 and: [
			n = 2 and: [(tags at: 0) = 10 and: [(tags at: 1) = 10]]]]) ifFalse: [^0]].
	0 to: n - 1 do: [:i |
		t := tags at: i.
		(t = 13 or: [t = 14])
			ifTrue: [
				(prepared and: [(libc strcmp: lib with: 'vm:core') = 0 and: [n = 1 and: [
					(t = 13 and: [result = 7]) or: [t = 14 and: [result = 15]]]]]) ifFalse: [^0]]
			ifFalse: [(t < 1 or: [t > 6 and: [t < 8 or: [t > 10]]]) ifTrue: [^0]].
		(t = 9 or: [t = 10]) ifTrue: [
			prepared ifFalse: [^0].
			hasVettedArgument := true].
		t = 5 ifTrue: [hasPointer := true].
		sig := ((sig asUInt64 << 4) bitOr: t asUInt64) asUInt32].
	sig := ((sig asUInt64 << 4) bitOr: result asUInt64) asUInt32.
	(libc strcmp: lib with: 'libm') = 0 ifTrue: [
		0 to: 9 do: [:i |
			(sig = (mathSignatures at: i) and: [(libc strcmp: name with: (mathNames at: i)) = 0]) ifTrue: [
				id := (i + 1) asInt32.
				target value: (self mathTarget: id).
				^id]].
		^0].
	(libc strcmp: lib with: 'libc') = 0 ifTrue: [
		(sig = 16r5541 and: [(libc strcmp: name with: 'memcmp') = 0]) ifFalse: [^0].
		target value: (self cCoerce: (self functionPointer: #nativeCompare:with:count:) to: 'uint64_t').
		^FFI_MEMCMP].
	hasPointer ifTrue: [^0].
	(libc strcmp: lib with: 'vm:core') = 0 ifTrue: [
		prepared ifFalse: [^0].
		^self ffiApprovedCore: name signature: sig asUInt32 into: target].
	(libc strcmp: lib with: 'platform') = 0 ifTrue: [
		0 to: 8 do: [:i |
			(sig = (platformSignatures at: i) and: [(libc strcmp: name with: (platformNames at: i)) = 0]) ifTrue: [
				id := (FFI_PLATFORM_BASE + i) asInt32.
				target value: (platform ffiTarget: id).
				^target value = 0 ifTrue: [0] ifFalse: [id]]].
		prepared ifFalse: [^0].
		^platform ffiApprovedPlatform: name signature: sig asUInt32 into: target].
	(hasVettedArgument or: [result = 12]) ifTrue: [^0].
	target value: (self cCoerce: (runtimeNative lookupLibrary: library length: libLen symbol: symbol length: symLen types: tags count: n result: result) to: 'uint64_t').
	^target value = 0 ifTrue: [0] ifFalse: [FFI_DYNAMIC]
!
ffiApprovedCore: approvedName signature: packedSignature into: targetOut
	"Generated from the core approvedFFI declarations. Simulated native stubs are unavailable."
	<function>
	<approvedFFIDispatch>
	<var: #approvedName type: 'const char *'>
	<var: #packedSignature type: 'uint32_t'>
	<var: #targetOut type: 'uint64_t *'>
	<returns: 'int32_t'>
	^0
! !

!FFIPrimitives methodsFor: 'marshalling'!
isArray: o count: n
	<var: #o type: 'oop'>
	<var: #n type: 'uint32_t'>
	^(o ~= 0 and: [self isPtr: o]) and: [(self rawClass: o) = memory clsArray and: [(self formatOf: o) = F_VAR and: [(self numSlots: o) = n]]]
!
isByteArray: o
	<var: #o type: 'oop'>
	^(self isPtr: o) and: [(self rawClass: o) = memory clsBytearray and: [(self formatOf: o) >= F_BYTES]]
!
byteCount: o
	<var: #o type: 'oop'>
	<returns: 'size_t'>
	^(8 * (self numSlots: o) asUInt64) - ((self formatOf: o) - F_BYTES) asUInt64
!
marshalCompare: array into: words
	<function>
	<var: #array type: 'oop'>
	<var: #words type: 'uint64_t *'>
	<returns: 'bool'>
	| count length |
	(self marshal: (self element: array at: 2) tag: 4 into: words + 2) ifFalse: [^false].
	count := words at: 2.
	length := self local: 'uint64_t'.
	0 to: 1 do: [:i |
		(self borrow: (self element: array at: i) into: words + i length: length) ifFalse: [^false].
		count > length value ifTrue: [^false]].
	^true
!
borrow: slice into: out length: length
	<function>
	<var: #slice type: 'oop'>
	<var: #out type: 'uint64_t *'>
	<var: #length type: 'uint64_t *'>
	<returns: 'bool'>
	| bytes offsetOop lengthOop start len size |
	(self isArray: slice count: 3) ifFalse: [^false].
	bytes := self element: slice at: 0.
	(self isByteArray: bytes) ifFalse: [^false].
	offsetOop := self element: slice at: 1.
	lengthOop := self element: slice at: 2.
	((self isInt: offsetOop) and: [self isInt: lengthOop]) ifFalse: [^false].
	start := self intVal: offsetOop.
	len := self intVal: lengthOop.
	(start < 1 or: [len < 0]) ifTrue: [^false].
	start := start - 1.
	size := self byteCount: bytes.
	(start asUInt64 > size or: [len asUInt64 > (size - start asUInt64)]) ifTrue: [^false].
	out value: (self cCoerce: (self bytesOf: bytes) + start to: 'uint64_t').
	length value: len asUInt64.
	^true
!
marshal: o tag: tag into: out
	<function>
	<var: #o type: 'oop'>
	<var: #tag type: 'int32_t'>
	<var: #out type: 'uint64_t *'>
	<returns: 'bool'>
	| s |
	tag = 6 ifTrue: [
		(memory isFloat: o) ifFalse: [^false].
		out value: (self bitsOfDouble: (memory floatVal: o)).
		^true].
	(tag = 1 or: [tag = 3]) ifTrue: [
		s := self local: 'int64_t'.
		(memory int64Of: o into: s) ifFalse: [^false].
		(tag = 1 and: [s value < -16r80000000 or: [s value > 16r7FFFFFFF]]) ifTrue: [^false].
		out value: s value asUInt64.
		^true].
	(tag = 2 or: [tag = 4]) ifTrue: [
		(memory u64Of: o into: out) ifFalse: [^false].
		^tag = 4 or: [out value <= 16rFFFFFFFF]].
	^false
!
box: bits tag: tag
	<function>
	<var: #bits type: 'uint64_t'>
	<var: #tag type: 'int32_t'>
	<returns: 'oop'>
	tag = 6 ifTrue: [^memory floatOop: (self doubleFromBits: bits)].
	tag = 7 ifTrue: [^memory nilOop].
	tag = 1 ifTrue: [^self intOop: bits asInt32 asInt64].
	tag = 2 ifTrue: [^self intOop: bits asUInt32 asInt64].
	tag = 3 ifTrue: [
		bits = 16r8000000000000000 ifTrue: [^memory largeIntFrom: bits negative: true].
		^memory int64Oop: bits asInt64].
	bits <= VM_INT_MAX asUInt64 ifTrue: [^self intOop: bits asInt64].
	^memory largeIntFrom: bits negative: false
! !

!FFIPrimitives methodsFor: 'fixed native targets'!
mathTarget: id
	<var: #id type: 'int32_t'>
	<returns: 'uint64_t'>
	^id caseOf: {
		[1] -> [self cCoerce: (self functionPointer: #nativeSin:) to: 'uint64_t'].
		[2] -> [self cCoerce: (self functionPointer: #nativeCos:) to: 'uint64_t'].
		[3] -> [self cCoerce: (self functionPointer: #nativeLog:) to: 'uint64_t'].
		[4] -> [self cCoerce: (self functionPointer: #nativeExp:) to: 'uint64_t'].
		[5] -> [self cCoerce: (self functionPointer: #nativeAtan:) to: 'uint64_t'].
		[6] -> [self cCoerce: (self functionPointer: #nativeSqrt:) to: 'uint64_t'].
		[7] -> [self cCoerce: (self functionPointer: #nativeFabs:) to: 'uint64_t'].
		[8] -> [self cCoerce: (self functionPointer: #nativeTrunc:) to: 'uint64_t'].
		[9] -> [self cCoerce: (self functionPointer: #nativeLdexp:exponent:) to: 'uint64_t'].
		[10] -> [self cCoerce: (self functionPointer: #nativeIlogb:) to: 'uint64_t']}
		otherwise: [0 asUInt64]
!
nativeSin: x
	<function>
	<var: #x type: 'double'>
	<returns: 'double'>
	^libm sin: x
!
nativeCos: x
	<function>
	<var: #x type: 'double'>
	<returns: 'double'>
	^libm cos: x
!
nativeLog: x
	<function>
	<var: #x type: 'double'>
	<returns: 'double'>
	^libm log: x
!
nativeExp: x
	<function>
	<var: #x type: 'double'>
	<returns: 'double'>
	^libm exp: x
!
nativeAtan: x
	<function>
	<var: #x type: 'double'>
	<returns: 'double'>
	^libm atan: x
!
nativeSqrt: x
	<function>
	<var: #x type: 'double'>
	<returns: 'double'>
	^libm sqrt: x
!
nativeFabs: x
	<function>
	<var: #x type: 'double'>
	<returns: 'double'>
	^libm fabs: x
!
nativeTrunc: x
	<function>
	<var: #x type: 'double'>
	<returns: 'double'>
	^libm trunc: x
!
nativeLdexp: x exponent: n
	<function>
	<var: #x type: 'double'>
	<var: #n type: 'int32_t'>
	<returns: 'double'>
	^libm ldexp: x exponent: n
!
nativeIlogb: x
	<function>
	<var: #x type: 'double'>
	<returns: 'int32_t'>
	^libm ilogb: x
!
nativeCompare: a with: b count: count
	<function>
	<var: #a type: 'const void *'>
	<var: #b type: 'const void *'>
	<var: #count type: 'uint64_t'>
	<returns: 'int32_t'>
	count = 0 ifTrue: [^0].
	^libc memcmp: a with: b size: count
! !

VMStruct subclass: #FFIBoundSite
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'VM-Jit'!

FFIBoundSite comment: 'Process-local descriptor for an optimized positional send. The guard compares the weak owner and serial at their stable addresses. The token is an immediate, never an image pointer. The wrapper entry outlives the JIT code cache.'!

!FFIBoundSite class methodsFor: 'declaring'!
fields
	^#((ownerAddr uint64_t) (serialAddr uint64_t) (serial uint64_t) (entry uint64_t) (resultTag uint64_t) (token oop))
! !
