Object subclass: #Compositor
	instanceVariableNames: 'world displayWindow renderer process running vsync vsyncIndex wake sleeping skip tickTimeout lastTick idleFrames frameCount presenting requests recorder lastFrameWork onWorkClock ownsWorkClock gpuTimer clock knownProcesses knownLastCpu knownCount scanProcs scanCpus lastScan lastRecord lastError lastErrorTime pipelineVersion standIn tickCount compositeBytes compositeCanvas compositeList renderQueue lateDelay restMs lastGcCount lastGcMicros'
	classVariableNames: 'Running'
	package: 'UI-Windows'!

Compositor comment: 'I am the compositor: a Process at priority 70 woken by the platform''s vsync semaphore, presenting at 60 Hz (every second refresh on a 120 Hz display). Each frame I step the layer animations (window open/close, focus cross-fades, menus), toasts and the remote pointer, post frame ticks to windows with animations, render every Layer whose DisplayList or chrome changed into its Surface, composite all layers (offset, scale about the center, opacity, hard shadows) over the halftone desk with the top bar and overlays onto the DisplayWindow, and record a FrameRecord (Profiler recordFrame:). I never wait for a window''s Process: a busy window keeps its last frame.

While the World is on screen I present every tick (continuous composition: the screen always shows the current state of every layer, at a steady frame rate). A hidden World (tests), and any World on a device that renders in software (UEFI: continuous composition would take all of its CPU), presents only when something changed, and after each frame rests as long as the frame took, so that the other Processes keep at least half of the CPU: after 20 ticks without a change I stop the vsync semaphore and sleep until World>>changed wakes me (or 500 ms pass, for the top bar''s statistics). Each tick I also poll the GPUTimer for finished frames'' GPU times; while maxFramesInFlight frames are unfinished on the GPU I skip the tick (except when recording, which waits for each frame''s readback, and while a request waits: its caller is blocked until I ran it).

GPU work of other Processes (screenshots, recording) runs in my Process between frames: do: aBlock / sync: aBlock.'!

!Compositor methodsFor: 'initialization'!
setWorld: aWorld
	world := aWorld.
	displayWindow := aWorld displayWindow.
	running := false.
	onWorkClock := false.
	lastFrameWork := 0.
	sleeping := false.
	idleFrames := 0.
	frameCount := 0.
	tickCount := 0.
	presenting := false.
	requests := SharedQueue new.
	knownProcesses := Array new: 64.
	knownLastCpu := Array new: 64 withAll: 0.
	knownCount := 0.
	scanProcs := Array new: 64.
	scanCpus := Array new: 64 withAll: 0.
	renderQueue := OrderedCollection new.
	lateDelay := Delay new.
	lastScan := -1000000000.
	lastErrorTime := 0
! !

!Compositor methodsFor: 'accessing'!
world
	^world
!
process
	^process
!
frameCount
	^frameCount
!
tickCount
	"How many ticks I took, presenting or not."
	^tickCount
!
clock
	"The animation clock at the current frame (ms, Float)."
	^clock ifNil: [Animation now]
!
tickClock
	"The animation clock at the current frame; nil before the first."
	^clock
!
isPresenting
	^presenting
!
recorder
	^recorder
!
renderer
	^renderer
!
gpuTimer
	^gpuTimer
!
tickTimeout: milliseconds
	"How long after the previous tick I tick without a display refresh."
	tickTimeout := milliseconds
! !

!Compositor methodsFor: 'starting and stopping'!
start
	| rate |
	running ifTrue: [^self].
	running := true.
	renderer := Renderer default.
	pipelineVersion := renderer pipelineVersion.
	vsync := Semaphore new.
	wake := Semaphore new.
	vsyncIndex := Smalltalk vm registerExternalSemaphore: vsync.
	onWorkClock := Smalltalk vm isOnWorkClock.
	Running := self class running copyWith: self.
	self armVsync.
	rate := [displayWindow refreshRate] on: Error do: [:e | e return: 60].
	skip := rate > 61 ifTrue: [(rate / 60) rounded] ifFalse: [1].
	tickTimeout := rate > 0 ifTrue: [(skip * 1500 / rate) rounded] ifFalse: [25].
	lastTick := Time millisecondClockValue.
	gpuTimer := GPUTimer new.
	process := [self run] newProcess.
	process priority: self class priority; name: 'compositor (vsync)'.
	process resume
!
stop
	running := false.
	recorder isNil ifFalse: [self stopRecording].
	Running := self class running copyWithout: self.
	self class armVsync.
	Smalltalk vm unregisterExternalSemaphore: vsyncIndex.
	vsyncIndex := nil.
	gpuTimer isNil ifFalse: [gpuTimer stop].
	(process notNil and: [process ~~ Processor activeProcess]) ifTrue: [process terminate].
	process := nil.
	self dropStandIn
!
abandon
	running := false.
	Running := self class running copyWithout: self.
	Smalltalk vm unregisterExternalSemaphore: vsyncIndex.
	gpuTimer isNil ifFalse: [gpuTimer abandon].
	process isNil ifFalse: [process terminate].
	process := nil.
	self dropStandIn
!
wake
	sleeping ifTrue: [wake signal]
!
startRecording: aFrameRecorder
	"Record on the work clock (the VM's Scheduler): its frame signal replaces the display's refreshes, so I present once per tick of that clock and the recorder gets every frame, whatever the machine does."
	aFrameRecorder open.
	ownsWorkClock := onWorkClock not.
	onWorkClock := true.
	self class armVsync.
	vsync consumeAllSignals.
	aFrameRecorder startAt: (Smalltalk vm workClockStart: FrameRecorder tickRate semaphore: vsyncIndex).
	recorder := aFrameRecorder.
	world changed
!
stopRecording
	"Back to the real clock and the display; answer the recorder."
	| stopped |
	stopped := recorder.
	recorder := nil.
	stopped stop.
	ownsWorkClock ifTrue: [
		Smalltalk vm workClockStop.
		onWorkClock := false.
		self armVsync].
	^stopped
! !

!Compositor methodsFor: 'stand-in'!
processName
	^'compositor (vsync)'
!
process: aProcess
	process := aProcess
!
standIn
	^standIn
!
standIn: aStandInOrNil
	standIn := aStandInOrNil
!
debugged: aProcess changed: aSymbol
	"A debugger holds my Process (#held) or let it go (#released): a stand-in keeps the screen going meanwhile."
	(aProcess == process and: [running]) ifFalse: [^self].
	aSymbol == #held ifTrue: [
		standIn isNil ifTrue: [standIn := StandIn for: self].
		^self].
	standIn isNil ifTrue: [^self].
	aProcess isTerminated ifTrue: [^standIn adopt].
	standIn retire.
	self wake
!
runStandIn
	self run
!
isLoopProcess
	"Whether the active Process is the one that should run my loop: mine, or my stand-in's while my Process is held."
	| active |
	active := Processor activeProcess.
	^active == process or: [standIn notNil and: [standIn process == active]]
!
dropStandIn
	standIn isNil ifFalse: [standIn terminate. standIn := nil]
! !

!Compositor methodsFor: 'running'!
run
	[running and: [self isLoopProcess]] whileTrue: [
		[self runLoop] on: Error do: [:e |
			self reportError: e.
			presenting := false.
			e return: nil]]
!
runLoop
	[running and: [self isLoopProcess]] whileTrue: [
		self waitForTick.
		(running and: [self isLoopProcess]) ifTrue: [
			tickCount := tickCount + 1.
			gpuTimer poll.
			onWorkClock ifTrue: [self frameOnWorkClock] ifFalse: [self frame]]]
!
waitForTick
	"Wait for skip display refreshes, at most one and a half ticks after the previous tick: the display link may be missing (the display sleeps) or late (macOS throttles it to about 10 Hz while the VM runs in the background role), then I tick on that timeout."
	| timeout refreshes |
	(restMs notNil and: [restMs > 0]) ifTrue: [
		(Delay forMilliseconds: restMs) wait.
		restMs := 0].
	(idleFrames >= 20 and: [gpuTimer isIdle and: [recorder isNil]]) ifTrue: [
		self sleep.
		lastTick := Time millisecondClockValue.
		^self].
	timeout := lastTick + tickTimeout - Time millisecondClockValue max: 1.
	lateDelay isNil ifTrue: [lateDelay := Delay new].
	lateDelay signal: vsync after: timeout.
	refreshes := onWorkClock ifTrue: [1] ifFalse: [skip].
	1 to: refreshes do: [:i |
		lateDelay isExpired ifFalse: [vsync wait].
		vsync consumeAllSignals].
	lateDelay cancel.
	lastTick := Time millisecondClockValue
!
armVsync
	"Have the display link signal vsync on every refresh, the recording clock on each of its ticks. While the display sleeps there is none: waitForTick ticks on its timeout."
	onWorkClock ifTrue: [^Smalltalk vm workClockStart: FrameRecorder tickRate semaphore: vsyncIndex].
	self class armVsync
!
wantsVsync
	^sleeping not and: [onWorkClock not]
!
vsyncIndex
	^vsyncIndex
!
sleep
	| dispatcher |
	wake consumeAllSignals.
	sleeping := true.
	self class armVsync.
	world needsFrame ifFalse: [
		dispatcher := world dispatcher.
		(world remoteRole == #app and: [dispatcher isNil or: [dispatcher tooltipPending not]])
			ifTrue: [wake wait]
			ifFalse: [wake waitTimeoutMSecs: 500]].
	sleeping := false.
	wake consumeAllSignals.
	self armVsync.
	vsync consumeAllSignals
!
frame
	| t0 now animating needs |
	"On the recording clock the GPU's frames, like an external program, take real time: while any are unfinished the clock moves with real time instead of jumping to the next deadline. Not while recording: the recorder waits for each frame, and every tick gets its own."
	onWorkClock ifTrue: [Smalltalk vm workClockPaced: (OSProcess externalWork or: [recorder isNil and: [gpuTimer inFlight > 0]])].
	(recorder isNil and: [requests isEmpty and: [gpuTimer inFlight >= self class maxFramesInFlight]]) ifTrue: [^self].
	(recorder isNil and: [world awaitsResize]) ifTrue: [^self].
	t0 := Time microsecondClockValue.
	recorder isNil ifFalse: [t0 := recorder tickStartAt: t0].
	now := Animation nowAt: t0 / 1000.0.
	clock := now.
	animating := self stepAt: now.
	t0 - lastScan > 1000000 ifTrue: [self scanProcesses: t0].
	needs := world consumeNeedsFrame.
	needs := (world topBar updateAt: t0) | needs | animating | requests isEmpty not
		| (world presentsContinuously and: [renderer device isSoftware not]) | recorder notNil.
	needs ifFalse: [
		idleFrames := idleFrames + 1.
		^self].
	idleFrames := 0.
	presenting := true.
	self present: t0 now: now.
	presenting := false.
	renderer device isSoftware ifTrue: [restMs := Time microsecondClockValue - t0 // 1000]
!
frameOnWorkClock
	"A frame on the recording clock: its work does not move the clock (the time of the GPU driver's calls is noise, in every recording another one), unless the CPU work of the previous frame did not fit in a tick: that would have missed a refresh of a real screen, and the clock passes the excess. GPU time is reported only (the fences' latencies are milliseconds of queueing: no measure of a frame's GPU work). The real time a recorded frame waits for the GPU and for the reader does not move the clock either, even while it keeps pace with real time: a reader slower than the ticks would otherwise leave the clock behind for good, each tick due as the frame before it ends, and no other Process would run."
	| excess recording |
	excess := lastFrameWork - (1000000 // FrameRecorder tickRate).
	excess > 0 ifTrue: [Smalltalk vm workClockCharge: excess].
	recording := recorder notNil.
	Smalltalk vm workClockHold.
	[self frame] ensure: [
		"Skipped while the clock still stands: released, its next reading would count the wait."
		recording ifTrue: [Smalltalk vm workClockSkipRealTime].
		lastFrameWork := Smalltalk vm workClockRelease]
!
frameClock
	"The clock of the times a frame reports: on the recording clock its work moves this one but not that (frameOnWorkClock)."
	^onWorkClock ifTrue: [Smalltalk vm workClockHeldMicros] ifFalse: [Time microsecondClockValue]
!
stepAt: now
	"Advance animations; post frame ticks; answer whether anything needs further frames."
	| any list d ptr |
	any := false.
	list := world windows.
	1 to: list size do: [:i |
		(self stepWindow: (list at: i) at: now) ifTrue: [any := true]].
	list := world closingWindows.
	1 to: list size do: [:i |
		(self stepWindow: (list at: i) at: now) ifTrue: [any := true]].
	list := world overlays.
	1 to: list size do: [:i |
		(self stepWindow: (list at: i) at: now) ifTrue: [any := true]].
	list := world toasts.
	1 to: list size do: [:i | | t |
		t := list at: i.
		(t stepAt: now) ifTrue: [any := true].
		(t needsFramesAt: now) ifTrue: [any := true]].
	d := world dispatcher.
	ptr := d isNil ifTrue: [nil] ifFalse: [d pointer].
	(world remotePointer pollAt: now pointer: ptr) ifTrue: [any := true].
	world stepCurtain ifTrue: [any := true].
	d isNil ifFalse: [d checkTooltipAt: now].
	^any
!
stepWindow: w at: now
	| any |
	any := false.
	(w layer stepAnimationsAt: now) ifTrue: [any := true].
	(w isOpen and: [w wantsFrames]) ifTrue: [w postFrameTick: now. any := true].
	(w decorationsNeedFrameAt: now) ifTrue: [any := true].
	^any
!
allWindowsDo: aBlock
	world windows do: aBlock.
	world closingWindows do: aBlock.
	world overlays do: aBlock
! !

!Compositor methodsFor: 'compositing'!
drawWindow: aWindow on: c time: now
	| layer bnd ext x y w h s off shadow |
	layer := aWindow layer.
	(layer isRendered and: [(layer isWaitingAt: now) not]) ifFalse: [^self].
	bnd := aWindow bounds.
	ext := layer renderedExtent.
	x := bnd left.
	y := bnd top.
	w := ext x.
	h := ext y.
	s := layer scale.
	s = 1 ifFalse: [
		x := x + (w * (1 - s) / 2).
		y := y + (h * (1 - s) / 2).
		w := w * s.
		h := h * s].
	off := layer offset.
	x := x + off x.
	y := y + off y.
	shadow := (aWindow isOverlay ifTrue: [2] ifFalse: [1 + aWindow focusAmount]) * s.
	layer opacity = 1
		ifTrue: [self drawWindowBody: aWindow layer: layer x: x y: y width: w height: h scale: s shadow: shadow on: c time: now]
		ifFalse: [
			c alpha: layer opacity during: [
				self drawWindowBody: aWindow layer: layer x: x y: y width: w height: h scale: s shadow: shadow on: c time: now]]
!
drawWindowBody: aWindow layer: layer x: x y: y width: w height: h scale: s shadow: shadow on: c time: now
	| px |
	c fillLeft: x + shadow top: y + shadow right: x + w + shadow bottom: y + h + shadow color: Color shadow.
	px := layer pixelExtent.
	c image: layer surface fromLeft: 0 top: 0 right: px x bottom: px y left: x top: y right: x + w bottom: y + h.
	(s = 1 and: [aWindow isOpen and: [aWindow needsDecorations: now]]) ifTrue: [
		c translateBy: x @ y during: [
			c clip: (0 @ 0 extent: w @ h) during: [aWindow drawDecorationsOn: c time: now]]]
!
drawToastsOn: c
	| list y |
	list := world toasts.
	list isEmpty ifTrue: [^self].
	y := world topBar height + 16.
	1 to: list size do: [:i | | t |
		t := list at: i.
		t isDone ifFalse: [
			t drawOn: c at: (world extent x / 2) @ y.
			y := y + t extent y + 8]]
! !

!Compositor methodsFor: 'requests'!
do: aBlock
	"Run aBlock (with me as argument) in my Process after the next frame, which I present at my next tick however many frames are in flight."
	requests nextPut: aBlock.
	world changed
!
sync: aBlock
	"Run aBlock in my Process; answer its value (at most 10 s)."
	| done result error |
	Processor activeProcess == process ifTrue: [^aBlock cull: self].
	done := Semaphore new.
	self do: [:c | [result := [aBlock cull: c] on: Error do: [:e | error := e messageText. e return: nil]] ensure: [done signal]].
	(done waitTimeoutMSecs: 10000) ifTrue: [^self error: 'The compositor did not answer within 10 s'].
	error isNil ifFalse: [^self error: error].
	^result
!
runRequests
	| request |
	[(request := requests nextOrNil) notNil] whileTrue: [request cull: self]
! !

!Compositor methodsFor: 'readback'!
screenshotScale: aNumber
	"A Form of the whole screen (without the remote pointer) at aNumber pixels per point. My Process only."
	^self screenshotScale: aNumber pointer: false
!
screenshotScale: aNumber pointer: aBoolean
	| full form |
	full := self renderScreenPointer: aBoolean.
	form := self readback: full from: (0 @ 0 extent: full pixelExtent) extent: world extent scale: aNumber.
	full release.
	^form
!
renderScreenPointer: aBoolean
	| full cmd |
	full := Surface extent: world extent scale: world displayScale.
	cmd := renderer device commandBuffer.
	renderer render: (self compositeListScale: world displayScale pointer: aBoolean time: self clock)
		into: full texture clear: Color paper commandBuffer: cmd.
	cmd submit.
	^full
!
screenshotRect: aRectangle scale: aNumber
	"A Form of part of the screen (points)."
	| full form s |
	full := self renderScreenPointer: false.
	s := world displayScale.
	form := self readback: full from: ((aRectangle origin * s) rounded corner: (aRectangle corner * s) rounded) extent: aRectangle extent scale: aNumber.
	full release.
	^form
!
screenshotOf: aWindowOrView scale: aNumber
	"A Form of a window's layer (frame, content and busy decorations), or of a View's part of it."
	| window layer rect src c ext |
	window := aWindowOrView window.
	window isNil ifTrue: [^self error: 'not in a window'].
	layer := window layer.
	layer isRendered ifFalse: [^self error: 'window not rendered yet'].
	rect := aWindowOrView isWindow
		ifTrue: [0 @ 0 extent: layer renderedExtent]
		ifFalse: [aWindowOrView boundsInWindow translateBy: window contentRectInWindow origin].
	src := (rect origin * world displayScale) rounded corner: (rect corner * world displayScale) rounded.
	ext := rect extent.
	c := Canvas extent: ext scale: aNumber.
	c image: layer surface from: src in: (0 @ 0 extent: ext).
	(window isOpen and: [window needsDecorations: self clock]) ifTrue: [
		c translateBy: rect origin negated during: [
			c clip: (rect origin extent: ext) during: [window drawDecorationsOn: c time: self clock]]].
	^self readbackList: c displayList extent: ext scale: aNumber
!
readbackList: aDisplayList extent: anExtent scale: aNumber
	| target cmd form |
	target := Surface extent: anExtent scale: aNumber.
	cmd := renderer device commandBuffer.
	renderer render: aDisplayList into: target texture clear: Color paper commandBuffer: cmd.
	cmd submit.
	form := target readback.
	target release.
	^form
!
readback: aSurface from: sourceRect extent: anExtent scale: aNumber
	"Draw sourceRect (pixels) of aSurface into a new surface of anExtent points at aNumber, read it back."
	| c |
	(aNumber = aSurface scale and: [sourceRect origin = (0 @ 0) and: [sourceRect extent = aSurface pixelExtent]])
		ifTrue: [^aSurface readback].
	c := Canvas extent: anExtent scale: aNumber.
	c image: aSurface from: sourceRect in: (0 @ 0 extent: anExtent).
	^self readbackList: c displayList extent: anExtent scale: aNumber
!
downsample: aSurface to: aPoint into: aTargetSurface bytes: aByteArray
	"Render aSurface scaled to aPoint pixels into aTargetSurface (scale 1), read its RGBA bytes back into aByteArray and answer it."
	| c cmd |
	c := Canvas extent: aPoint scale: 1.
	c image: aSurface from: (0 @ 0 extent: aSurface pixelExtent) in: (0 @ 0 extent: aPoint).
	cmd := renderer device commandBuffer.
	renderer render: c displayList into: aTargetSurface texture clear: Color black commandBuffer: cmd.
	cmd submit.
	^aTargetSurface readbackBytesInto: aByteArray
! !

!Compositor methodsFor: 'statistics'!
scanProcesses: nowMicros
	| n oldCount tmpP tmpC |
	lastScan := nowMicros.
	scanProcs isNil ifTrue: [
		knownProcesses := Array new: 64.
		knownLastCpu := Array new: 64 withAll: 0.
		knownCount := 0.
		scanProcs := Array new: 64.
		scanCpus := Array new: 64 withAll: 0].
	n := Processor liveProcessesInto: scanProcs.
	[n > scanProcs size] whileTrue: [
		scanProcs := Array new: (n * 2 max: 64).
		scanCpus := Array new: scanProcs size withAll: 0.
		n := Processor liveProcessesInto: scanProcs].
	oldCount := knownCount.
	1 to: n do: [:i | | p prev |
		p := scanProcs at: i.
		prev := nil.
		1 to: oldCount do: [:j |
			(knownProcesses at: j) == p ifTrue: [prev := knownLastCpu at: j]].
		scanCpus at: i put: (prev isNil ifTrue: [p cpuMicroseconds] ifFalse: [prev])].
	1 to: oldCount do: [:i | knownProcesses at: i put: nil].
	tmpP := knownProcesses. knownProcesses := scanProcs. scanProcs := tmpP.
	tmpC := knownLastCpu. knownLastCpu := scanCpus. scanCpus := tmpC.
	knownCount := n.
	world topBar processCount: n
!
processTimes: ownMicros
	"Microseconds each Process ran since the previous frame: of those the last scan found, and the windows' (a window opened since is not missed)."
	| times wins |
	times := IdentityDictionary new: 4.
	knownCount isNil ifTrue: [knownCount := 0].
	wins := world windows.
	1 to: wins size do: [:i | | wp found |
		wp := (wins at: i) process.
		wp isNil ifFalse: [
			found := false.
			1 to: knownCount do: [:j | (knownProcesses at: j) == wp ifTrue: [found := true]].
			found ifFalse: [
				knownCount >= knownProcesses size ifTrue: [ | newP newC |
					newP := Array new: (knownProcesses size * 2 max: 64).
					newC := Array new: newP size withAll: 0.
					newP replaceFrom: 1 to: knownCount with: knownProcesses startingAt: 1.
					newC replaceFrom: 1 to: knownCount with: knownLastCpu startingAt: 1.
					knownProcesses := newP.
					knownLastCpu := newC].
				knownCount := knownCount + 1.
				knownProcesses at: knownCount put: wp.
				knownLastCpu at: knownCount put: wp cpuMicroseconds]]].
	1 to: knownCount do: [:i | | p cpu old |
		p := knownProcesses at: i.
		cpu := p cpuMicroseconds.
		old := knownLastCpu at: i.
		cpu > old ifTrue: [times at: p put: cpu - old].
		knownLastCpu at: i put: cpu].
	process isNil ifFalse: [times at: process put: ownMicros].
	^times
!
recordFrameStart: t0 end: t1 draw: drawUs raster: rasterUs gcCount: n gcMicros: gcUs dropped: aBoolean
	| record |
	record := FrameRecord start: t0 end: t1 processTimes: (self processTimes: t1 - t0)
		draw: drawUs raster: rasterUs gpu: 0 gcCount: n gcMicros: gcUs dropped: aBoolean.
	Profiler recordFrame: record.
	world topBar noteFrame: t1 - t0 end: t1.
	lastRecord := record
!
reportError: anException
	| now |
	now := Time millisecondClockValue.
	lastError := anException.
	now - lastErrorTime < 2000 ifTrue: [^self].
	lastErrorTime := now.
	Transcript show: 'Compositor error: ', ([anException messageText asString] on: Error do: [:e | e return: anException class name]); cr
!
lastError
	^lastError
! !

!Compositor class methodsFor: 'accessing'!
priority
	^70
!
running
	"The running compositors in start order."
	^Running ifNil: [#()]
!
armVsync
	"The VM signals one vsync semaphore: the first running compositor that wants it gets it; the others tick on their timeout (waitForTick)."
	| c |
	c := self running detect: [:each | each wantsVsync] ifNone: [nil].
	[DisplayWindow vsyncSemaphoreIndex: (c isNil ifTrue: [0] ifFalse: [c vsyncIndex])] on: Error do: [:e | e return: nil]
!
maxFramesInFlight
	"Frames submitted and not yet finished by the GPU before I skip ticks (the World's changes stay pending for the next one): the GPU works on one while I build the next; a hidden window has no swapchain to hold me back, and closing a window waits for all of them."
	^2
! !

!Compositor class methodsFor: 'instance creation'!
world: aWorld
	^self new setWorld: aWorld
! !

!Compositor methodsFor: 'drawing'!
drawSceneOn: c pointer: showPointer time: now
	| list i |
	world drawDeskOn: c.
	world closingWindows isEmpty
		ifTrue: [
			list := world windows.
			i := list size.
			[i >= 1] whileTrue: [
				self drawWindow: (list at: i) on: c time: now.
				i := i - 1]]
		ifFalse: [
			world windowsInPaintOrderDo: [:w | self drawWindow: w on: c time: now]].
	world topBar drawOn: c.
	list := world overlays.
	1 to: list size do: [:k | self drawWindow: (list at: k) on: c time: now].
	list := world closingWindows.
	1 to: list size do: [:k | | w |
		w := list at: k.
		w isOverlay ifTrue: [self drawWindow: w on: c time: now]].
	self drawToastsOn: c.
	world tooltip isNil ifFalse: [world tooltip drawOn: c].
	world curtain isNil ifFalse: [world curtain drawOn: c].
	showPointer ifTrue: [world remotePointer drawOn: c time: now]
!
compositeOn: c pointer: showPointer time: now
	"The whole screen as a DisplayList."
	self drawSceneOn: c pointer: showPointer time: now.
	^c displayList
!
compositeListScale: aNumber pointer: showPointer time: now
	"The whole screen as an independently owned DisplayList."
	^self compositeOn: (Canvas extent: world extent scale: aNumber) pointer: showPointer time: now
! !

!Compositor methodsFor: 'private'!
collectRenderFrom: list scale: scale
	1 to: list size do: [:i | | w layer |
		w := list at: i.
		layer := w layer.
		(w chromeMatches: layer chromeKey) ifFalse: [
			layer chromeList: (w chromeDisplayListScale: scale); chromeKey: w chromeKey].
		layer needsRender ifTrue: [renderQueue add: w]]
!
present: t0 now: now
	| scale drawUs rasterUs t cmd list c1 gcCount1 gcUs1 gcCountDelta gcUsDelta t1 shown gpuStart fence fenceAt |
	scale := world displayScale.
	t := self frameClock.
	renderer updatePipeline.
	pipelineVersion = renderer pipelineVersion ifFalse: [
		pipelineVersion := renderer pipelineVersion.
		self allWindowsDo: [:w | w layer markNeedsRender]].
	renderQueue isNil ifTrue: [renderQueue := OrderedCollection new] ifFalse: [renderQueue reset].
	self collectRenderFrom: world windows scale: scale.
	self collectRenderFrom: world closingWindows scale: scale.
	self collectRenderFrom: world overlays scale: scale.
	drawUs := self frameClock - t.
	t := self frameClock.
	renderQueue isEmpty ifFalse: [
		cmd := renderer device commandBuffer.
		1 to: renderQueue size do: [:i | | w |
			w := renderQueue at: i.
			w layer renderExtent: w extent scale: scale renderer: renderer commandBuffer: cmd].
		renderQueue reset.
		gpuStart := self frameClock.
		cmd submit].
	rasterUs := self frameClock - t.
	t := self frameClock.
	compositeBytes isNil ifTrue: [compositeBytes := ByteArray new: 32768].
	compositeCanvas isNil
		ifTrue: [compositeCanvas := Canvas extent: world extent scale: scale buffer: compositeBytes]
		ifFalse: [compositeCanvas resetForExtent: world extent scale: scale buffer: compositeBytes].
	compositeList isNil ifTrue: [compositeList := DisplayList new].
	self drawSceneOn: compositeCanvas pointer: true time: now.
	list := compositeCanvas displayListInto: compositeList.
	drawUs := drawUs + (self frameClock - t).
	t := self frameClock.
	gpuStart isNil ifTrue: [gpuStart := t].
	shown := displayWindow show: list clear: Color desk.
	"The upload has copied these bytes; screenshots use independently owned lists."
	compositeBytes := list vertices.
	fenceAt := self frameClock.
	fence := renderer device commandBuffer submitWithFence.
	rasterUs := rasterUs + (self frameClock - t).
	recorder isNil ifFalse: [recorder captureFrom: displayWindow surface compositor: self].
	self runRequests.
	frameCount := frameCount + 1.
	t1 := self frameClock.
	c1 := Smalltalk vm primStatistics.
	gcCount1 := c1 size >= 2 ifTrue: [(c1 at: 1) + (c1 at: 2)] ifFalse: [0].
	gcUs1 := c1 size >= 4 ifTrue: [(c1 at: 3) + (c1 at: 4)] ifFalse: [0].
	lastGcCount isNil
		ifTrue: [gcCountDelta := 0. gcUsDelta := 0]
		ifFalse: [
			gcCountDelta := gcCount1 - lastGcCount max: 0.
			gcUsDelta := gcUs1 - lastGcMicros max: 0].
	lastGcCount := gcCount1.
	lastGcMicros := gcUs1.
	self recordFrameStart: t0 end: t1 draw: drawUs raster: rasterUs
		gcCount: gcCountDelta
		gcMicros: gcUsDelta
		dropped: (recorder isNil ifTrue: [shown not] ifFalse: [recorder missedTickBefore: t0]).
	gpuTimer fence: fence submittedAt: fenceAt - gpuStart record: lastRecord
! !
