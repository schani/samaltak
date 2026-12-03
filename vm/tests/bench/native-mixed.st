| vm n inputs selectors expected receiver sum start jitTime stats envTime |
vm := Smalltalk vm.
(vm getenv: 'SAMALTAK_MIXED_PROBE') = 'native-vm!' ifFalse: [Smalltalk quit: 1].
n := 4000.
receiver := Object new.
inputs := #('a' #(1 2) 'abc' #(1 2 3 4)).
"Distinct methods give the baseline caches and optimizer fresh feedback sites."
selectors := (1 to: n) collect: [:i | | name |
	name := 'mixedFeedback', i printString, ':'.
	Object compile: name, ' input ^input size + ', i printString.
	name asSymbol].
expected := 180 * ((n * (n + 1) // 2) + (n * 5 // 2)).
sum := 0.
stats := vm statistics.
start := vm threadCpuMicroseconds.
selectors do: [:sel |
	1 to: 180 do: [:i | sum := sum + (receiver perform: sel with: (inputs at: ((i bitAnd: 3) + 1)))]].
jitTime := vm threadCpuMicroseconds - start.
stats := vm statistics - stats.
(sum = expected and: [stats optMethodsCompiled >= n and: [stats jitInlineCacheMisses >= n]]) ifFalse: [
	vm stderrWrite: 'Feedback workload: ', {sum. expected. stats optMethodsCompiled. stats jitInlineCacheMisses} printString.
	Smalltalk quit: 1].
"Visit the populated feedback table as GC roots, outside the timed work."
vm garbageCollect.
(receiver perform: selectors last with: 'abc') = (n + 3) ifFalse: [Smalltalk quit: 1].

"Each approved core FFI lookup copies its counted key through NativeCountedText."
sum := 0.
start := vm threadCpuMicroseconds.
2000000 timesRepeat: [sum := sum + (vm getenv: 'SAMALTAK_MIXED_PROBE') size].
envTime := vm threadCpuMicroseconds - start.
sum = 20000000 ifFalse: [Smalltalk quit: 1].
vm stdoutWrite: 'mixed-ok ', jitTime printString, ' ', envTime printString, ' ',
	stats optMethodsCompiled printString, ' ', stats jitInlineCacheMisses printString,
	(String with: Character lf).
Smalltalk quit: 0
