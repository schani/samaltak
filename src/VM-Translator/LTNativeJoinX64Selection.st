Object subclass: #LTNativeJoinX64Selection
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'VM-Translator'!

!LTNativeJoinX64Selection methodsFor: 'selection'!
select: graph
	graph blocks do: [:block | self selectMaskBranch: block]
!
selectMaskBranch: block
	| term value type zero lhs mask seen |
	term := block terminator.
	(term first == #branch and: [#('e' 'ne') includes: term second]) ifFalse: [^self].
	type := term third.
	value := term fourth root.
	(value opcode == #binary and: [value detail = '&']) ifFalse: [^self].
	(type isInteger and: [value type isInteger and: [
		(#(4 8) includes: type size) and: [type size = value type size and: [
			term fourth type size = type size]]]]) ifFalse: [^self].
	zero := term fifth root.
	(zero opcode == #constant and: [zero detail = 0]) ifFalse: [^self].
	lhs := value inputs first root.
	(#(#fixed #home #load #binary #unary #compare #convert #parameter #address)
		includes: lhs opcode) ifFalse: [^self].
	mask := value inputs second root.
	(mask opcode == #constant and: [mask detail between: 1 and: 255]) ifFalse: [^self].

	"Renaming resolves aliases, and puts merely name versions. All
	 non-alias consumers and the prepared edge arguments/writes count.
	 Canonical entry adapters read only homes, never local producers."
	block edgeInputsDo: [:input | input root == value ifTrue: [^self]].
	seen := false.
	block steps do: [:step |
		step == value
			ifTrue: [seen := true]
			ifFalse: [
				(step root == step and: [step opcode ~~ #put]) ifTrue: [
					(step inputs anySatisfy: [:input | input root == value]) ifTrue: [^self].
					"Don't keep the input live across an instruction, including
					 a fixed write or a materialized (non-imm32) literal."
					(seen and: [(step opcode == #constant and: [
						step detail between: -16r80000000 and: 16r7FFFFFFF]) not]) ifTrue: [^self]]]].
	seen ifFalse: [^self].
	"Only ZF is consumed. The old AND is now dead; the tested root
	 has a real use at the terminator, before either edge runs."
	block terminator: {#maskBranch. term second. mask detail. lhs}
! !
