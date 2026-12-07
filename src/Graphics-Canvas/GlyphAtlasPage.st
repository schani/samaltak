Object subclass: #GlyphAtlasPage
	instanceVariableNames: 'size pixels shelves dirty texture uploadedGeneration'
	classVariableNames: ''
	package: 'Graphics-Canvas'!

GlyphAtlasPage comment: 'I am one square R8 page of a GlyphAtlas: the CPU copy of the coverage (pixels, a ByteArray, rows top to bottom), shelf packing state, and the GPU texture, which I upload when glyphs were stored (only their rectangles) or when the texture lost its contents (new session).

A window''s Process stores a glyph while a compositor uploads, and two Worlds'' compositors upload at once: dirty, the rectangles changed since the last upload (an Array of {left. top. right. bottom}, or nil), is one object that store:width:height:at: replaces and textureOn: takes, never a pair of variables changed one after the other.

Glyphs stored between two uploads are often on shelves far apart (a well-used page has short shelves of many sizes): one rectangle per shelf, not a band of whole rows around them all, keeps an upload to the glyphs'' bytes, not a megabyte of rows between them.'!

!GlyphAtlasPage methodsFor: 'initialization'!
setSize: anInteger
	size := anInteger.
	pixels := ByteArray new: anInteger * anInteger.
	shelves := OrderedCollection new.
	dirty := nil.
	uploadedGeneration := nil
! !

!GlyphAtlasPage methodsFor: 'accessing'!
size
	^size
!
pixels
	^pixels
!
coverageAtX: x y: y
	"0-based pixel coordinates."
	^pixels at: y * size + x + 1
!
usedHeight
	shelves isEmpty ifTrue: [^0].
	^(shelves last at: 1) + (shelves last at: 2)
! !

!GlyphAtlasPage methodsFor: 'packing'!
allocateWidth: w height: h
	"Answer the 0-based top-left (x@y) of a free w×h area (keeping 1 px of padding), or nil if I am full."
	| pw ph shelf y x |
	pw := w + 1.
	ph := h + 1.
	pw > size ifTrue: [^nil].
	shelves do: [:each |
		"each is {y. height. nextX}; reuse shelves no more than a third taller than needed"
		((each at: 2) >= ph and: [(each at: 2) * 3 <= (ph * 4 + 3) and: [(each at: 3) + pw <= size]]) ifTrue: [
			x := each at: 3.
			each at: 3 put: x + pw.
			^x @ (each at: 1)]].
	y := self usedHeight.
	y + ph > size ifTrue: [^nil].
	shelf := Array with: y with: ph with: pw.
	shelves add: shelf.
	^0 @ y
!
store: coverage width: w height: h at: aPoint
	"Copy a w×h coverage ByteArray into my pixels at aPoint (0-based). One Process at a time (GlyphAtlas>>add:width:height:); an upload may take the dirty rows meanwhile: mine are then dirty with those it took."
	| x y |
	x := aPoint x.
	y := aPoint y.
	0 to: h - 1 do: [:row |
		pixels replaceFrom: (y + row) * size + x + 1 to: (y + row) * size + x + w with: coverage startingAt: row * w + 1].
	self dirtyLeft: x top: y right: x + w bottom: y + h
!
dirtyLeft: left top: top right: right bottom: bottom
	"The pixels left to right - 1 of the rows top to bottom - 1 are to be uploaded, with those already dirty: one rectangle per shelf (a glyph next to one stored before on its shelf widens that one's), at most 8 (then one around them all)."
	| rects merged l t r b |
	rects := dirty ifNil: [#()].
	merged := false.
	rects := rects collect: [:each |
		((each at: 2) = top and: [(each at: 4) = bottom])
			ifTrue: [
				merged := true.
				Array with: ((each at: 1) min: left) with: top with: ((each at: 3) max: right) with: bottom]
			ifFalse: [each]].
	merged ifFalse: [rects := rects copyWith: (Array with: left with: top with: right with: bottom)].
	rects size > 8 ifTrue: [
		l := left. t := top. r := right. b := bottom.
		rects do: [:each |
			l := l min: (each at: 1). t := t min: (each at: 2).
			r := r max: (each at: 3). b := b max: (each at: 4)].
		rects := Array with: (Array with: l with: t with: r with: b)].
	dirty := rects
! !

!GlyphAtlasPage methodsFor: 'rendering'!
textureOn: aDevice
	"Answer my GPU texture, uploading what changed since the last upload. The dirty rectangles are taken before they are uploaded: what is stored meanwhile is dirty again."
	| generation rects |
	(texture isNil or: [texture device ~~ aDevice]) ifTrue: [
		texture := aDevice textureWidth: size height: size format: #r8 usage: #(#sampler).
		uploadedGeneration := nil].
	generation := texture generation.
	rects := dirty.
	dirty := nil.
	uploadedGeneration = generation
		ifFalse: [
			texture upload: pixels.
			uploadedGeneration := generation]
		ifTrue: [
			rects isNil ifFalse: [| uploaded |
				uploaded := 0.
				[rects do: [:each | self upload: each to: texture. uploaded := uploaded + 1]]
					ifCurtailed: [
						uploaded + 1 to: rects size do: [:i | | each |
							each := rects at: i.
							self dirtyLeft: (each at: 1) top: (each at: 2) right: (each at: 3) bottom: (each at: 4)]]]].
	^texture
!
upload: aRectangle to: aTexture
	"Upload the pixels of aRectangle ({left. top. right. bottom})."
	| left top w h bytes |
	left := aRectangle at: 1.
	top := aRectangle at: 2.
	w := (aRectangle at: 3) - left.
	h := (aRectangle at: 4) - top.
	w = size
		ifTrue: [bytes := pixels copyFrom: top * size + 1 to: (top + h) * size]
		ifFalse: [
			bytes := ByteArray new: w * h.
			0 to: h - 1 do: [:row |
				bytes replaceFrom: row * w + 1 to: row * w + w with: pixels startingAt: (top + row) * size + left + 1]].
	aTexture upload: bytes x: left y: top width: w height: h bytesPerRow: w
!
isLinearFiltered
	"Glyphs are placed on device pixels: sample them exactly."
	^false
! !

!GlyphAtlasPage class methodsFor: 'instance creation'!
size: anInteger
	^self new setSize: anInteger
! !
