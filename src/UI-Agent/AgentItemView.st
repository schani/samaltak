Widget subclass: #AgentItemView
	instanceVariableNames: 'item shown heights selectionAnchor selectionEnd selecting selectionWidth'
	classVariableNames: ''
	package: 'UI-Agent'!

AgentItemView comment: 'I am the abstract view of one AgentItem in an AgentWindow''s transcript (AgentTranscript), as tall as heightFor: my width answers. AgentItemView for: anItem answers the view for its kind (nil: not shown, e.g. #reasoning): the seam for richer views. refresh redraws me when what I show of the item changed (an assistant message grows while it streams, a cell gets its result).

Geometry: a gutter of gutterWidth on the left (who speaks), the content up to margin from the right.'!

!AgentItemView methodsFor: 'accessing'!
item
	^item
!
item: anAgentItem
	item := anAgentItem.
	shown := self shownState
!
gutterWidth
	^62
!
margin
	^14
!
contentWidth
	^self width - self gutterWidth - self margin max: 40
!
agentContext
	^AgentContext new
		receiver: item object;
		label: item objectId;
		yourself
! !

!AgentItemView methodsFor: 'updating'!
shownState
	^Array with: item text with: item result with: item failed
!
refresh
	"Redraw me if my item changed since I last showed it."
	| state |
	state := self shownState.
	state = shown ifTrue: [^self].
	shown := state.
	heights := nil.
	self clearTextSelection.
	self invalidate
! !

!AgentItemView methodsFor: 'layout'!
heightFor: aWidth
	"My height when I am aWidth wide (cached)."
	(heights notNil and: [heights key = aWidth]) ifTrue: [^heights value].
	heights := aWidth -> (self computeHeightFor: aWidth).
	^heights value
!
computeHeightFor: aWidth
	^self subclassResponsibility
!
wrap: aString font: aFont width: aWidth
	^(self wrappedRows: aString font: aFont width: aWidth) collect: [:row | row first]
! !

!AgentItemView methodsFor: 'drawing'!
drawOref: anId at: aPoint on: aCanvas
	"An object id boxed in ultramarine (the mock's .oref); answer its width."
	| font w |
	font := self theme font: #codeSmall.
	w := (font widthOf: anId) + 8.
	aCanvas strokeRect: (aPoint extent: w @ font lineHeight) color: self theme ultramarine width: 1.
	aCanvas drawString: anId at: aPoint + (4 @ 0) font: font color: self theme ultramarine.
	^w
!
drawOverlayOn: aCanvas
	(self hasKeyboardFocus and: [item objectId notNil and: [item failed not]]) ifTrue: [
		aCanvas strokeRect: ((self gutterWidth @ 0 corner: (self width - self margin) @ (self height - 8)) insetBy: 1) color: self theme ultramarine width: 2]
!
drawSelectionWith: layout on: canvas
	| start stop color |
	self hasTextSelection ifFalse: [^self].
	start := selectionAnchor min: selectionEnd.
	stop := selectionAnchor max: selectionEnd.
	color := self theme color: #textSelection.
	1 to: layout rowCount do: [:r |
		layout drawSelectionInRow: r from: start to: stop color: color on: canvas]
!
drawTextWithColor: color on: canvas
	| layout |
	layout := self textLayout.
	self drawSelectionWith: layout on: canvas.
	1 to: layout rowCount do: [:r | layout drawRow: r color: color on: canvas]
! !

!AgentItemView methodsFor: 'remote control'!
remoteRole
	^#item
!
remoteLabel
	^item text
!
remoteState
	^item failed ifTrue: [#(#failed)] ifFalse: [#()]
! !

!AgentItemView class methodsFor: 'instance creation'!
for: anAgentItem
	"The view for anAgentItem, or nil if it is not shown."
	| class |
	class := Dictionary new
		at: #user put: AgentMessageView;
		at: #assistant put: AgentMessageView;
		at: #error put: AgentMessageView;
		at: #code put: AgentCodeView;
		at: #show put: AgentShowView;
		yourself.
	^(class at: anAgentItem kind ifAbsent: [^nil]) new item: anAgentItem; yourself
! !

!AgentItemView methodsFor: 'events'!
wantsKeyboardFocus
	^item notNil and: [(item objectId notNil and: [item failed not]) or: [self selectionRows notEmpty]]
!
mouseDown: anEvent
	| layout offset gesture shiftAnchor |
	(anEvent button = 1 and: [self wantsKeyboardFocus]) ifFalse: [^false].
	self focus.
	layout := self textLayout.
	layout rowCount = 0 ifTrue: [^true].
	offset := layout positionAt: (self localEventPosition: anEvent).
	shiftAnchor := (anEvent modifiers shift and: [selectionWidth = self width])
		ifTrue: [selectionAnchor] ifFalse: [nil].
	gesture := layout buffer selectionGestureAt: offset clicks: anEvent clickCount anchor: shiftAnchor.
	selecting := {layout. gesture}.
	selectionWidth := self width.
	^self mouseMove: anEvent
!
focusLost
	super focusLost.
	self clearTextSelection.
	self invalidate
!
cursorAt: aPoint
	^(self selectionRows anySatisfy: [:row |
		(aPoint y >= row second y) and: [aPoint y < (row second y + row third lineHeight)]])
			ifTrue: [#ibeam] ifFalse: [super cursorAt: aPoint]
!
mouseMove: anEvent
	| layout range position |
	((selecting isNil or: [selecting == false]) or: [selectionWidth ~= self width]) ifTrue: [^false].
	layout := selecting first.
	position := layout positionAt: (self localEventPosition: anEvent).
	range := layout buffer selectionForGesture: selecting second at: position.
	selectionAnchor := range first.
	selectionEnd := range second.
	self invalidate.
	^true
!
mouseUp: anEvent
	| handled |
	handled := self mouseMove: anEvent.
	selecting := false.
	^handled
!
keyDown: anEvent
	| key |
	key := anEvent key.
	(anEvent modifiers commandKey and: [key isCharacter]) ifTrue: [
		key := key asLowercase.
		(key = $c and: [self hasTextSelection]) ifTrue: [
			self clipboardText: self selectedText.
			^true].
		(key = $a and: [self selectionRows notEmpty]) ifTrue: [
			selectionAnchor := 0.
			selectionEnd := self selectionText size.
			selectionWidth := self width.
			self invalidate.
			^true]].
	^super keyDown: anEvent
! !

!AgentItemView methodsFor: 'selection'!
selectionRows
	"Each row holds its displayed text, origin and font."
	^#()
!
appendSelectionRows: lines at: origin font: font to: rows
	| y |
	y := origin y.
	lines do: [:line |
		rows add: {line. origin x @ y. font}.
		y := y + font lineHeight]
!
selectionText
	^self textOfRows: self selectionRows
!
hasTextSelection
	^selectionAnchor notNil and: [selectionWidth = self width and: [selectionAnchor ~= selectionEnd]]
!
selectedText
	self hasTextSelection ifFalse: [^''].
	^self selectionText copyFrom: (selectionAnchor min: selectionEnd) + 1 to: (selectionAnchor max: selectionEnd)
!
clearTextSelection
	selectionAnchor := selectionEnd := selectionWidth := nil.
	selecting := false
!
wrappedRows: aString font: aFont width: aWidth
	"Pair each displayed line with the separator that follows it."
	| rows |
	rows := OrderedCollection new.
	(aString isEmpty ifTrue: [#('')] ifFalse: [aString lines]) do: [:paragraph | | line |
		line := ''.
		(paragraph substrings: ' ') do: [:word | | candidate |
			candidate := line isEmpty ifTrue: [word] ifFalse: [line, ' ', word].
			((aFont widthOf: candidate) > aWidth and: [line notEmpty])
				ifTrue: [rows add: {line. Character space}. line := word]
				ifFalse: [line := candidate]].
		rows add: {line. Character lf}].
	^rows
!
positionWrappedRows: wrapped at: origin font: font
	| y |
	y := origin y.
	^wrapped collect: [:row | | positioned |
		positioned := {row first. origin x @ y. font. row second}.
		y := y + font lineHeight.
		positioned]
!
textLayout
	| rows |
	rows := self selectionRows.
	^PositionedTextLayout new rows: rows buffer: (TextBuffer string: (self textOfRows: rows)) theme: self theme
!
textOfRows: rows
	^String streamContents: [:stream |
		rows doWithIndex: [:row :i |
			stream nextPutAll: row first.
			i < rows size ifTrue: [stream nextPut: (row size = 4 ifTrue: [row fourth] ifFalse: [Character lf])]]]
! !
