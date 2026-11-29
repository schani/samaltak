AgentItemView subclass: #AgentCodeView
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'UI-Agent'!

AgentCodeView comment: 'I show a code-mode cell (the mock''s .call): a frame with a CODE-MODE header, the source highlighted as the editors do (TextHighlighter, Theme syntax styles), and below a dotted rule the result: its object id boxed (oN) and its printString, or the error of a failed cell, or ''running…''. Lines too long for my width are cut.'!

!AgentCodeView methodsFor: 'accessing'!
source
	"The cell's source as I draw it: tabs as spaces, no trailing newlines."
	| s |
	s := (item text copyReplaceAll: (String with: Character tab) with: '    ') copyWithout: Character cr.
	^s trimRight
!
sourceLines
	^self source isEmpty ifTrue: [#('')] ifFalse: [self source lines]
!
resultLines
	| text lines |
	item result isNil ifTrue: [^#('running…')].
	text := (item failed or: [item objectId isNil])
		ifTrue: [item result]
		ifFalse: [item result allButFirst: item objectId size + 1].
	lines := text lines.
	lines isEmpty ifTrue: [^#('')].
	^lines size > 12 ifTrue: [(lines first: 12) copyWith: '…'] ifFalse: [lines]
!
headerHeight
	^21
!
codeFont
	^self theme font: #code
!
resultFont
	^self theme font: #codeSmall
! !

!AgentCodeView methodsFor: 'layout'!
computeHeightFor: aWidth
	^self headerHeight + (self sourceLines size * self codeFont lineHeight) + 8 + (self resultLines size * self resultFont lineHeight) + 5 + 8
!
gutterWidth
	^0
!
margin
	^0
! !

!AgentCodeView methodsFor: 'drawing'!
drawSelfOn: aCanvas
	| box x y layout sourceCount highlighter font |
	box := self gutterWidth @ 0 corner: (self width - self margin) @ (self height - 8).
	aCanvas fillRect: box color: self theme paper.
	aCanvas strokeRect: box color: self theme ink width: 1.
	x := box left + 8.
	aCanvas drawString: 'Code-mode' at: x @ 4 font: (self theme font: #header) color: self theme ink.
	aCanvas fillRect: (box left @ (self headerHeight - 1) extent: box width @ 1) color: self theme rule.
	layout := self textLayout.
	sourceCount := self sourceLines size.
	highlighter := TextHighlighter on: (TextBuffer string: self source).
	highlighter ensureTokens.
	aCanvas clip: (box insetBy: 1) during: [
		self drawSelectionWith: layout on: aCanvas.
		1 to: sourceCount do: [:r |
			layout drawRow: r at: (layout rowOrigin: r) highlighter: highlighter
				overrides: #() color: nil defaultColor: self theme ink on: aCanvas].
		y := (layout rowOrigin: sourceCount + 1) y.
		x := box left + 1.
		[x < (box right - 1)] whileTrue: [
			aCanvas fillRect: (x @ (y - 3) extent: 1 @ 1) color: self theme ink.
			x := x + 3].
		x := box left + 8.
		font := self resultFont.
		aCanvas drawString: '→' at: x @ y font: font color: self theme muted.
		(item failed not and: [item objectId notNil]) ifTrue: [
			self drawOref: item objectId at: (x + (font widthOf: '→ ')) @ y on: aCanvas].
		sourceCount + 1 to: layout rowCount do: [:r |
			layout drawRow: r color: self theme ink on: aCanvas]]
! !

!AgentCodeView methodsFor: 'selection'!
selectionRows
	| rows sourceRows x y font |
	rows := OrderedCollection new.
	sourceRows := self sourceLines.
	x := self gutterWidth + 8.
	y := self headerHeight + 3.
	self appendSelectionRows: sourceRows at: x @ y font: self codeFont to: rows.
	y := y + (sourceRows size * self codeFont lineHeight) + 6.
	font := self resultFont.
	x := x + (font widthOf: '→ ').
	(item failed not and: [item objectId notNil]) ifTrue: [
		x := x + ((self theme font: #codeSmall) widthOf: item objectId) + 14].
	self appendSelectionRows: self resultLines at: x @ y
		font: (item result isNil ifTrue: [self theme font: #smallItalic] ifFalse: [font]) to: rows.
	^rows
! !
