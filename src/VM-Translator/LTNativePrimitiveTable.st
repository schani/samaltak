Object subclass: #LTNativePrimitiveTable
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'VM-Translator'!

!LTNativePrimitiveTable class methodsFor: 'emitting'!
assemblyFor: functions layout: layout
	| names |
	self checkLayout: layout.
	names := functions collect: [:f | '.Llt_primitive_name_' , f primitive first printString].
	^String streamContents: [:s |
		s nextPutAll: '.section .rodata'; lf.
		functions with: names do: [:f :label |
			s nextPutAll: label; nextPut: $:; lf.
			self writeName: (f primitive at: 2) on: s].
		s nextPutAll: '.data'; lf.
		self define: 'vm_primitive_table' align: layout alignment on: s.
		functions with: names do: [:f :label |
			| row flags |
			row := f primitive.
			flags := ((row at: 3) ifTrue: [1] ifFalse: [0]) + ((row at: 4) ifTrue: [2] ifFalse: [0]).
			s tab; nextPutAll: '.long '; print: row first; nextPutAll: ', '; print: flags; lf.
			s tab; nextPutAll: '.quad '; nextPutAll: label; nextPutAll: ', '; nextPutAll: f cName; lf].
		s nextPutAll: '.size vm_primitive_table, .-vm_primitive_table'; lf.
		self define: 'vm_primitive_count' align: 4 on: s.
		s tab; nextPutAll: '.long '; print: functions size; lf.
		s nextPutAll: '.size vm_primitive_count, .-vm_primitive_count'; lf]
!
checkLayout: layout
	| fields |
	fields := layout fields collect: [:f | {f name. f offset. f type size}].
	((fields = #(('number' 0 4) ('flags' 4 4) ('name' 8 8) ('function' 16 8))) and: [layout size = 24])
		ifFalse: [TranslationError signal: 'Unsupported x86-64 PrimitiveEntry layout']
!
define: name align: alignment on: s
	s nextPutAll: '.balign '; print: alignment; lf;
		nextPutAll: '.globl '; nextPutAll: name; lf;
		nextPutAll: '.type '; nextPutAll: name; nextPutAll: ', @object'; lf;
		nextPutAll: name; nextPut: $:; lf
!
writeName: aString on: s
	s tab; nextPutAll: '.byte '.
	aString utf8Encoded do: [:b | s print: b; nextPutAll: ', '].
	s nextPut: $0; lf
! !
