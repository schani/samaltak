TextLayout subclass: #PositionedTextLayout
	instanceVariableNames: 'rows'
	classVariableNames: ''
	package: 'UI-Widgets'!

PositionedTextLayout comment: 'I am a text layout whose rows are positioned by a containing view. I share text geometry and rendering with editor layouts.'!

!PositionedTextLayout methodsFor: 'initialization'!
rows: positionedRows buffer: textBuffer theme: aTheme
	| start |
	rows := positionedRows.
	view := aTheme.
	buffer := textBuffer.
	rowStarts := Array new: rows size.
	rowEnds := Array new: rows size.
	start := 0.
	rows doWithIndex: [:row :i |
		rowStarts at: i put: start.
		start := start + row first size.
		rowEnds at: i put: start.
		start := start + 1]
! !

!PositionedTextLayout methodsFor: 'layout'!
ensureRows
	"Rows are provided by the container."
! !

!PositionedTextLayout methodsFor: 'geometry'!
rowOrigin: r
	^(rows at: r) second
!
fontOfRow: r
	^(rows at: r) third
!
rowAtY: y
	rows doWithIndex: [:row :i |
		y < (row second y + row third lineHeight) ifTrue: [^i]].
	^rows size
!
xFrom: start to: stop inRow: r startX: x
	^self advanceFrom: start to: stop startX: x font: (self fontOfRow: r)
!
monoAdvanceOfRow: r
	^nil
!
positionAt: point
	| last |
	rows isEmpty ifTrue: [^0].
	last := rows last.
	point y >= (last second y + last third lineHeight) ifTrue: [^buffer size].
	^super positionAt: point
! !

!PositionedTextLayout methodsFor: 'accessing'!
theme
	^view
! !
