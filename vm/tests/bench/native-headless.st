| vm storage richards makeProbes sendProbes warm cold measure |
vm := Smalltalk vm.
[
	(Smalltalk vm primitiveNames includes: 'ffiVsyncPoll') ifTrue: [Error signal: 'expected a headless VM'].
	storage := (Smalltalk at: #Storage) new.
	richards := (Smalltalk at: #Richards) new.
	2 timesRepeat: [
		(storage innerBenchmarkLoop: 30) ifFalse: [Error signal: 'Storage result'].
		(richards innerBenchmarkLoop: 1) ifFalse: [Error signal: 'Richards result']].

	measure := [:phase :work | | before start cpu delta |
		before := vm statistics.
		start := vm threadCpuMicroseconds.
		work value.
		cpu := vm threadCpuMicroseconds - start.
		delta := vm statistics - before.
		vm stdoutWrite: phase, ',', cpu printString, ',', delta scavenges printString, ',',
			delta bytesAllocated printString, ',', delta jitMethodsCompiled printString, ',',
			delta optMethodsCompiled printString, (String with: Character lf)].

	measure value: 'storage' value: [
		(storage innerBenchmarkLoop: 120) ifFalse: [Error signal: 'Storage result']].
	measure value: 'richards' value: [
		(richards innerBenchmarkLoop: 4) ifFalse: [Error signal: 'Richards result']].

	"Warm the caller and JIT infrastructure without executing the measured methods."
	makeProbes := [:prefix :count | (1 to: count) collect: [:i | | name |
		name := prefix, i printString, ':'.
		Object compile: name, ' x ^x > 0 ifTrue: [x + ', i printString,
			'] ifFalse: [x - ', (i * 2) printString, ']'.
		name asSymbol]].
	sendProbes := [:selectors | | sum n receiver |
		sum := 0.
		receiver := Object new.
		selectors do: [:selector |
			#(1 2 3 -2 4 5) do: [:x | sum := sum + (receiver perform: selector with: x)]].
		n := selectors size.
		sum = ((13 * n) + (3 * (n * (n + 1) // 2))) ifFalse: [Error signal: 'Probe result']].
	warm := makeProbes value: 'nativeHeadlessWarm' value: 32.
	cold := makeProbes value: 'nativeHeadlessCold' value: 512.
	sendProbes value: warm.
	measure value: 'cold' value: [sendProbes value: cold].
	Smalltalk quit: 0
] on: Error do: [:error |
	vm stderrWrite: error messageText, (String with: Character lf).
	Smalltalk quit: 1]
