# Gotchas

Hard-won traps, procedures and settled decisions for this codebase. Each one cost a debugging session at least once. They are here, in the repository, because the agent's private memory is per machine: a different session, model or checkout starts without them.

Every entry has the same four parts. **Problem** is the symptom you will actually see. **Rule** is what to do. **Why** is the mechanism, so you can tell when the rule stops applying. **Canonical file** is where to look, verified against the tree when the entry was written or last touched.

This is not a style guide. The binding engineering rules live in `docs/design-spec/_standards.md`, and the architecture lives in the `CLAUDE.md` files. This file is for the things that are true but not deducible.

---

## SwiftUI observation and the menu bar

### MenuBarExtra `isInserted:` must bind to `@State`, never to storage

**Problem:** 100% CPU at launch, no tracks load, the app locks instantly. Or three "Publishing changes from within view updates" faults at the same timestamp.

**Rule:** Bind `isInserted:` to `@State` in the App struct, seeded from `UserDefaults.standard.bool(forKey:)` and persisted with `.onChange`. To let a Settings scene drive it, pass the binding through a custom `EnvironmentKey`, never through a shared `ObservableObject`.

**Why:** three separate routes to the same storm. An `@AppStorage` binding subscribes to the key-agnostic `UserDefaults.didChangeNotification`, which macOS fires constantly while autosaving window frames. A `@Published` binding re-enters the attribute graph when SwiftUI writes back to the setter. An `@AppStorage` inside a `@StateObject` in `App.body` does the same via `objectWillChange`. All three end in a full main-menu rebuild every run loop tick.

**Canonical file:** `Modules/UI/Sources/UI/Settings/MenuBarExtraKey.swift`

### Guard every `UserDefaults` mirror write on an actual value change

**Problem:** audio crackles while navigating. This is the bug the project nearly died to early on, and it came back in August 2026 through a new route.

**Rule:** any `didSet` that mirrors view-model state into `UserDefaults` for a menu-bar `@AppStorage` read must compare before writing:

```swift
if UserDefaults.standard.bool(forKey: key) != value {
    UserDefaults.standard.set(value, forKey: key)
}
```

Add the guard on the first write, not after a crackle report.

**Why:** `UserDefaults.set` broadcasts the key-agnostic change notification on every call, with no value-equality dedupe. `BocanCommands` subscribes through its own `@AppStorage` properties, so an unguarded mirror on a per-click property rebuilds the menu bar on the main thread during playback. Same mechanism as the `MenuBarExtra` traps above, reached from a different call site.

**Canonical file:** `Modules/UI/Sources/UI/ViewModels/LibraryViewModel.swift`

### Never share a bare enum `@AppStorage` between a menu and a view

**Problem:** the View menu changes the layout only sometimes. The in-view toggle always works.

**Rule:** store the raw value as a `String` and project the enum through a `DynamicProperty` wrapper. Any new menu-mirrored enum state uses that pattern.

**Why:** `@AppStorage` does not reliably deliver cross-instance invalidation for `RawRepresentable` values. The primitive overloads do. The menu writes its own instance; the view reads a different one on the same key. The tell is that every working menu mirror in `BocanCommands` is a `Bool`, and the one flaky mirror was the only enum.

**Canonical file:** `Modules/UI/Sources/UI/Browse/CollectionViewMode.swift`

### Gate menu items only on `@AppStorage` or `@Observable` reads

**Problem:** a menu item's `.disabled` state is frozen at the value it had when the body was built, and never revalidates, not even when the menu opens.

**Rule:** gate on `@AppStorage` or on `@Observable` state. Never on an `ObservableObject`'s `@Published` bridge. When the facts live on an `ObservableObject`, give it a small `@Observable` companion that mirrors only what the menu needs, with each write guarded to a real change, and gate on that: `LyricsMenuState` (`Modules/UI/Sources/UI/Lyrics/LyricsMenuState.swift`) is the model, and it costs no `UserDefaults` traffic. For radio-style gated items use checkmarked `Toggle`s, because a menu `Picker`'s option rows ignore `.disabled` entirely: the options stay clickable and only the header greys out.

**Why:** a `Commands` body re-evaluates only when a declared `@AppStorage` property or `@Observable` state it reads changes. The view models are passed as plain `let` on purpose, to keep the menu bar off the high-frequency render path, so nothing else can invalidate it. There is no per-open validation pass.

**Canonical file:** `App/BocanCommands.swift`

### The content area is destination-history, not a `NavigationStack`

**Problem:** adding a `NavigationStack` for album drill-down fights the existing model and does not work.

**Rule:** do not add one. Navigation replaces the detail view through a `@ViewBuilder switch` on the selected destination, and Back and Forward are custom toolbar buttons over `backStack` and `forwardStack`.

**Why:** the detail column deliberately swaps views rather than pushing, because of a macOS issue with `NavigationStack` in this position. Opening an album destroys the grid and builds the detail view, which is also why scroll position has to be captured and restored by hand rather than preserved.

**Canonical file:** `Modules/UI/Sources/UI/AppRoot/ContentPane.swift`

---

## AppKit hosts and the UI module

### Never write `drawableSize` inside `layout()`

**Problem:** the visualizer is a flat colour that still moves with the audio, or looks frozen. `NSDetectedLayoutRecursion` appears in the log.

**Rule:** there is no `layout()` override on the Metal view, and there must not be one. Do not give any renderer a `renderScale` below 1.0 until adaptive resolution renders offscreen and blits up.

**Why:** setting `drawableSize` during the layout pass triggers a nested layout that zeroes the view's bounds, so every later frame computes a 1x1 drawable stretched over the pane. The per-frame draw already applies the drawable size outside layout, so the override was redundant. It surfaced twice: once through a sub-1.0 render scale, once through a window that resizes every frame while animating.

Diagnose live-only visualizer bugs by logging the real per-frame uniforms from the renderer, not with more offscreen tests. Snapshot hosts pin the drawable size and never exercise the layout path.

**Canonical file:** `Modules/UI/Sources/UI/Visualizers/Metal/MetalVisualizerView.swift`

### A SwiftUI view torn down while focused stops right-clicks reaching AppKit tables

**Problem:** right-clicking a row in a `TrackTable` raises no menu at all, on a page reached from a SwiftUI grid. It looks intermittent, because one left-click on any row cures it for that visit, and the same page reached another way never shows it.

**Rule:** a `.focusable()` view that navigates away on click must give up its focus before the navigation (`focusedX = nil`, then `selectDestination`). Do not add `.focusable()` to anything that replaces the content pane on click without doing this. To diagnose, log from `ContextMenuTableView.rightMouseDown` and from a local `.rightMouseDown` monitor: if the monitor fires and hit-tests to the table cell but `rightMouseDown` never arrives, this is the cause.

**Why:** a click focuses the view, and the view is removed from the hierarchy while it still holds keyboard focus. From then on SwiftUI's `AppKitWindow` consumes `rightMouseDown` before AppKit dispatches it, so `menu(for:)` is never asked. Left clicks still get through, and the first one makes the table first responder, which ends it. Found on the Albums grid, whose tiles are focusable for arrow-key navigation (ADR-006); the artist cards use a plain tap and never had it.

When writing an E2E check for a context menu, wait on an item only that menu has. `Play Now` is also a menu bar item, which is always in the accessibility tree, so waiting on it passes whether or not the context menu opened.

**Canonical file:** `Modules/UI/Sources/UI/Browse/AlbumsGridView.swift`, regression tests in `UITests/Surfaces/BrowseSurfaceTests.swift`

### A drop target over an AppKit table takes the table's own drags

**Problem:** dragging songs inside a manual playlist never reordered it, and the drop most likely added copies of them to the end. Drag-to-reorder had been wired in May and never worked (#709).

**Rule:** never lay a `TrackDropTarget` (or any view registered for drags) over a songs table. Give the table the drop instead: `TrackTable`'s `onDropTracks` inserts songs from another table, and `onMove` reorders. Keep an overlay only where no table is showing, such as an empty state. A table's drop registration follows its handlers through `TrackTable.configureDragging`, which runs on every update.

**Why:** `DropTargetNSView` claims the hit test for the whole area during any drag, so AppKit picks it as the destination even for a drag that starts in the table beneath it. The table's `validateDrop` and `acceptDrop` never run. Separately, the table registered for drops only when it was first built, so one built before its playlist loaded never took a drop at all.

**Canonical file:** `Modules/UI/Sources/UI/Browse/TrackTableHelpers.swift` (`TrackDropRules`, `configureDragging`), with `Modules/UI/Sources/UI/Playlists/PlaylistDetailView.swift` for the overlay placement

### `Podcast` and `PodcastEpisode` are ambiguous in the UI module

**Problem:** an honest "ambiguous for type lookup" error, followed by a misleading one: `Value of type 'PodcastRepository' has no member 'fetchByFeedURLIgnoringScheme'`. That member does exist, and there is only one `PodcastRepository`.

**Rule:** prefer a form that infers the type rather than annotating it. Where an annotation is unavoidable, qualify it: `Persistence.Podcast`, `Persistence.PodcastEpisode`.

**Why:** the UI module imports both `Persistence` and the Subsonic client, and each exports those names. Most UI code never writes them, so the clash stays hidden until someone needs an explicitly typed binding. The second error is overload resolution failing and blaming the wrong thing.

**Canonical file:** `Modules/UI/Sources/UI/Common/RecoveredRead.swift`

### A track removal edits the songs table in place; nothing reloads the destination

**Problem:** the songs table jumps to the top with nothing selected after a delete. Or the opposite: a list beside the table (the album strip on an artist page) keeps an album whose last track is gone.

**Rule:** a removal ends in `TracksViewModel.removeRows(ids:)`, never in `loadCurrentDestination()`, and a batch is one call, not one per track. `TracksView` renders the table whenever it has rows, and the loading state only when it has none; `selectDestination` empties the rows on a real move to pay for that. Anything beside the table that depends on the track set reloads itself on `TracksViewModel.removalVersion`, and that reload must not touch the table.

**Why:** a reload replaces the `rows` array, and a view that swaps the table for a spinner makes AppKit discard the `NSTableView`; the replacement starts at the top. Detail pages keep their own lists in view state (`ArtistDetailView.albums`), which no view-model reload ever reached, so they need a signal of their own. A write to `selectedDestination` that bypasses `selectDestination` also bypasses the row clear.

**Canonical file:** `Modules/UI/Sources/UI/ViewModels/TracksViewModel.swift`

### A fixed-width time label sized for `m:ss` wraps its last digit at an hour

**Problem:** on a podcast over an hour long, the clock beside the progress bar reads `1:02:0` with a lone `3` under it. It looks like a truncation bug; it is a line wrap.

**Rule:** any fixed-width label carrying `Formatters.duration` output takes its width from `Formatters.timeLabelWidth(longest:)`, and the argument is the longest value the label can show, `max(duration, position)`, not the current position. Add `.lineLimit(1)` to every time label, including the ones with no fixed frame.

**Why:** the labels either side of the scrubber are fixed-width so the slider does not shift as the clock ticks, which makes the slot a promise to fit every string the formatter can return. At caption size `1:02:03` measures 38.25 pt against the old 36 pt slot, and SwiftUI wraps rather than overflows. Sizing on the total rather than the position keeps the slot still as playback crosses the hour; a live stream reports no duration, so only its elapsed reading ever tells the slot an hour has passed. Measure with `NSFont.monospacedDigitSystemFont` before choosing a width, rather than estimating from the character count: the colons are narrower than the digits.

**Canonical file:** `Modules/UI/Sources/UI/Common/Formatters.swift`

---

### A sidebar section header is one accessibility element

**Problem:** a control in a sidebar section header answers to VoiceOver with another control's label. The Playlists "+" said "Collapse Playlists", and the collapse button beside it did not exist for VoiceOver at all.

**Rule:** apply `.sidebarHeaderAccessibility(title:isExpanded:toggle:)` to every sidebar section header, and offer each extra control in it (the "+", its menu items) as `.accessibilityAction(named:)`. Do not switch the sections to `Section(isExpanded:)`: its chevron appears on hover at the trailing edge and pushes the "+" out from under the mouse, which the maintainer rejected.

**Why:** a `List` in the sidebar style turns each section header into a single element and merges every control in it: titles joined, the first control's value, the help texts joined, the identifiers joined with a dash. `.accessibilityElement(children: .contain)` on the header or on each control does not separate them; it leaves an empty heading. Making the merge deliberate (one heading with the section's name, its state, and named actions) gives VoiceOver every control without changing the look. Checked on macOS 27 in 2026-10 (#596).

**Canonical file:** `Modules/UI/Sources/UI/AppRoot/SidebarHeaderAccessibility.swift`

---

### An AppKit table row cannot carry a VoiceOver label

**Problem:** a label written for a whole table row never reaches VoiceOver. Four table coordinators implemented `tableView(_:accessibilityLabelForRow:)`, and a unit test called it directly and passed, but AppKit has no such delegate method, so "Now playing" and "file missing" were never spoken (#694).

**Rule:** put a fact about the whole row on exactly one cell, chosen with `TableRowStatus.carrierColumn`, and rebuild the affected rows when a column is shown or hidden. Check an accessibility claim through the real `AXUIElement` tree, not by calling the method that should supply it.

**Why:** the `AXRow` is a private `NSTableRow` object with no `AXDescription` attribute, and it does not read the `NSTableRowView`, so `setAccessibilityLabel` or an `accessibilityLabel()` override on the row view has no effect. The `AXCell` does expose the `NSTableCellView` label. A diffable data source also ignores the delegate's `tableView(_:rowViewForRow:)`; it uses its own `rowViewProvider`. Measured on macOS 27.2 in 2026-11.

**Canonical file:** `Modules/UI/Sources/UI/Browse/TableRowStatus.swift`

---

### SwiftUI runs some view closures off the main thread on macOS 15, and Swift 6 traps on it

**Problem:** 2.21.0 closed the moment a listener played a song on macOS 15. `EXC_BREAKPOINT` on `com.apple.SwiftUI.DisplayLink`, `dispatch_assert_queue_fail` under `swift_task_isCurrentExecutor`, inside the content closure of a `ForEach` in `SourceBadgesRow`. CI never saw it because every dev machine and every CI job except the smoketest runs macOS 26 or 27.

**Rule:** the `UI` package and the app target build with `-Xfrontend -disable-dynamic-actor-isolation`, which drops the runtime isolation check (compile-time checking stays). Keep it in both `Modules/UI/Package.swift` and `project.yml` (`OTHER_SWIFT_FLAGS`). Do not remove it until the `smoketest` workflow passes its playback check on macOS 15 without it. Do not rely on `ForEach` content closures being main-actor safe on macOS 15; `SourceBadgesRow` also avoids `ForEach` outright.

**Why:** on macOS 15 SwiftUI evaluates some container content closures (layout-time, `DynamicContainerInfo.updateItems`) off the main thread. The closure is inferred `@MainActor`, and the Swift 6 runtime asserts the executor on entry. The flag was proven on 2026-10-15: macOS 15 trapped in 3 of 3 runs without it and passed with it, and with the badge fix alone. Apple forum report FB20692404 describes the same class. The cost is that a real isolation bug becomes a silent data race instead of a trap.

**Canonical file:** `Scripts/smoke-launch.sh` (the playback check that catches it) and `Modules/UI/Package.swift`

### A confirmation dialog's button must use the item the dialog presents

**Problem:** "Remove Server" in the sidebar's Jellyfin removal dialog closed the dialog and did nothing: the server, its token and its row all stayed. No error was logged. The unit tests passed, because they set the pending item and called the confirm method directly.

**Rule:** in `.confirmationDialog(_:isPresented:presenting:actions:)`, take the item from the `actions` closure parameter and pass it to the action (`{ server in Button(...) { Task { await model.confirmRemoveServer(server) } } }`). Never read it back from the pending property that drives `isPresented`.

**Why:** the button's action runs, then SwiftUI dismisses the dialog through the `isPresented` binding, whose setter clears the pending property. The action only starts a `Task`, and that task runs after the setter, so a confirm method that reads the pending property finds nil and returns. Found by the ADR-097 slice 9 E2E journey. The Subsonic removal dialog had the same defect and is fixed the same way (`LibraryViewModel.confirmRemoveSubsonicServer(_:)`).

**Canonical file:** `Modules/UI/Sources/UI/AppRoot/Sidebar.swift`

### A toolbar control must survive the overflow menu

**Problem:** in a narrow window a segmented picker in the toolbar moves into the » overflow menu and shows there as bare checkmarks with no labels. Or it works once from the menu, and then the menu comes back without it.

**Rule:** give every segment of a toolbar `Picker` a `Label` with an icon (`.labelStyle(.titleAndIcon)` keeps the words in the full toolbar). Keep a toolbar item in the toolbar always and disable it, never wrap it in `if`. When two destinations are the two sides of one toolbar switch, route both through one `ContentPane` arm and pass the side as a parameter.

**Why:** the overflow menu draws a segmented picker as a palette, and a palette draws only images, so a text-only segment is blank. Two `ContentPane` arms are two view identities, so a switch builds a new view and a new toolbar, and the rebuilt overflow menu dropped the switch. Found on the Podcasts Shows | Downloaded switch (#651), 2026-10-17. Neither fault shows at normal window widths, so shrink the window when you test a toolbar change.

**Canonical file:** `Modules/UI/Sources/UI/Browse/Podcasts/PodcastsHomeView.swift` (the switch) and `Modules/UI/Sources/UI/AppRoot/ContentPane.swift` (the shared arm)

---

## Audio engine and playback

### Transport operations stay behind the async-mutex gate

**Problem:** silent playback with an advancing progress bar. In the log, the same pump stopped twice, or a start immediately followed by a stop with nothing scheduled.

**Rule:** the public `load`, `play`, `pause`, `seek` and `stop` call `acquireTransport()`, run the matching `performLoad` / `performPlay` / `performPause` / `performSeek` / `performStop` body, then `releaseTransport()`. Any internal caller that already holds the gate must call the `perform*` variant directly or it deadlocks, which is why the seek resume and the default-device-change handler do. Any new entry point that mutates the pump or the player node must hold the gate for its whole body. Queue-replacing play methods in `QueuePlayer` also hold a play gate and check a generation token, so a newer play request wins and older requests stop after their current await before seeking, playing, or updating Now Playing.

**Why:** the engine is an actor, but transport methods suspend partway through, and actor reentrancy lets a second call interleave at those suspension points and tear down the pump the first one just built. The player node keeps running, so time advances with nothing feeding it. The gapless end-of-track pump swap is not gated yet; if a track-change race shows the same symptom, extend the gate there.

**Canonical file:** `Modules/AudioEngine/Sources/AudioEngine/AudioEngine.swift`, regression test `Modules/AudioEngine/Tests/AudioEngineTests/EngineTransportTests.swift`

### Playlist edits mirror into Up Next through one bridge

**Problem:** editing a playing manual playlist used to leave stale items in the queue.

**Rule:** if the sync needs extending, to smart playlists or Subsonic playlists, follow the existing shape: a play entry point that takes the playlist id, a background task observing the playlist, and a sync function that branches on shuffle state. Every queue-replacing play method must stop the sync.

**Why:** sequential and shuffled queues need different reconciliation. Sequential reorders the whole queue and reuses item identities; shuffled removes and appends individually.

**Canonical file:** `Modules/UI/Sources/UI/ViewModels/LibraryViewModel+PlaylistSync.swift`

---

### `AVAudioFile.framePosition` raises an Objective-C exception on a file that cannot be read

**Problem:** the whole process aborts with `*** Terminating app due to uncaught exception 'com.apple.coreaudio.avfaudio', reason: 'error 1885563711'`. No Swift `catch` fires, and the crash lands in a `defer` block or a seek, not in the read that failed.

**Rule:** never set `framePosition` on an `AVAudioFile` whose `read(into:)` has just thrown, and never from a `defer` that also runs on the failure path. Rewind only after a successful read. A new seek on the AVFoundation route follows the same rule. Since #574, `AVFoundationDecoder` keeps its first read failure and every later `seek` throws `decoderFailure` instead of touching `framePosition`, so a user seek, a device-change rewind or a crossfade re-arm after a mid-file failure cannot abort the app; keep that guard in front of any new `framePosition` write.

**Why:** `AVAudioFile` opens some files it cannot decode; Opus in MP4 on macOS 26 opens with `length == 0` and fails on the first read. `read(into:)` reports that as a Swift error, but the `framePosition` setter has no error channel and raises `NSException` with the same OSStatus, which Swift cannot catch. The open-time probe in `AVFoundationDecoder` exists to catch such files before the pump does (#523); it reads a few thousand frames and rewinds only on success.

**Canonical file:** `Modules/AudioEngine/Sources/AudioEngine/Decoder/AVFoundationDecoder.swift`

### The current-track change arrives before the decoder is open

**Problem:** a view model that reads a live decoder fact (the codec, the stream details) when the current-track stream emits gets the previous track's answer, or nil.

**Rule:** read live decoder facts on the transport's `.ready` state, which the engine emits only after it has installed the decoder. Keep the read on the current-item stream too: a gapless transition swaps the decoder inside the engine and emits no `.ready`, so `.ready` alone misses it. Both paths must recompute from the item's own columns rather than merging onto the last answer, or one track's facts leak into the next.

**Why:** `QueuePlayer.loadAndPlay` emits the current track (and the CUE markers) before it calls `engine.load`, so the UI task can run while the old decoder is still installed, or after `load` has closed it and before the new one opens. `AudioEngine.load` assigns `self.decoder` and then emits `.ready`, so that state is the first moment the new codec can be read. Note also that `stop()` leaves the last decoder installed, so a cleared display must not ask the engine anything.

**Canonical file:** `Modules/Playback/Sources/Playback/QueuePlayer+Loading.swift` (the emit before `engine.load`); the consumer is `Modules/UI/Sources/UI/ViewModels/NowPlayingViewModel.swift`

### Crossfade and gapless hand over inside the pump, never on the node

**Problem:** a crossfade that fades the current track to silence and then fades the next one in from silence, so the two are never heard together (#567). Or a track change that the play bar, Now Playing and history show about 0.8 s before the new track is audible, which is what plain gapless did until #574.

**Rule:** during a crossfade the buffer pump reads both tracks, mixes them with equal-power gains, and schedules only the mixed buffers on the one player node. Never schedule an incoming buffer on the node directly, and never ramp the node volume to fake an overlap. Fire the transition from the completion of the last unmixed buffer, not when the first mixed one is scheduled. `stop` and `reschedule` return whether the transition of the crossfade the engine is waiting on was heard, and the engine settles its pending crossfade from that value, so any new pump state that changes which crossfade is pending must keep that value right (a crossfade queued behind a running mix reports "not heard"). A plain gapless boundary is the same machinery with an overlap of length 0: it never mixes, hands over at the outgoing track's end, and fires its transition when the incoming track is heard. Never fire a track change from the outgoing decoder's end of stream. The separate pending pump (`installGaplessNext`, `performGaplessTransition`) is only the fallback for a CUE segment or when no pump is playing, and only its transitions (`NextTrackPreparation.separatePump`) need the settle window against a spurious end. A device change rebuilds the pump: rewind the playing decoder to the heard position first (`rewindForRebuild`; its read position is up to ~0.8 s ahead), keep the unheard incoming decoder open through `stop(keepingOpen:)` and re-arm it with `AudioEngine.rearm`; never reopen its URL, which fails in the sandboxed debug build once the player has released the file's scope. The re-arm goes only to the rebuilt pump and only while `decoder` is still the track it leads out of, checked again after every await: a `load` takes no transport gate, and a boundary armed onto the next track would advance the queue from the wrong song.

**Why:** the node plays buffers in FIFO order, so an incoming buffer scheduled directly plays after the outgoing tail, not over it. A buffer is heard up to four buffers (about 0.8 s) after it is scheduled. The completion type is `.dataPlayedBack` in the app, but offline manual rendering never reports that type, so the render tests pass `.dataRendered` through `BufferPump.init`. The design, its phases and every seek, stop and device-change rule are in ADR-095. The decoder reaches its end while those four buffers are still queued, so an end-of-stream handoff is always about 0.8 s early.

**Canonical file:** `Modules/AudioEngine/Sources/AudioEngine/Graph/BufferPump.swift` and `Graph/BufferPump+Overlap.swift`; the render proofs are `Modules/AudioEngine/Tests/AudioEngineTests/CrossfadeRenderTests.swift` and `GaplessHandoverTests.swift`

### ReplayGain is a gain per track in the pump, never a node in the graph

**Problem:** during a crossfade the incoming track plays at the outgoing track's level, or jumps to its own level partway through. Or a ReplayGain setting that saves but changes nothing, which is how the feature sat until #573: a `GainStage` node existed and nothing drove it.

**Rule:** each `PumpSource` scales its own samples by its `gain`, after conversion and before any mix. The engine keeps each track's ReplayGain facts beside its decoder (`currentReplayGain`, `pendingNextReplayGain`, `PendingCrossfade.replayGain`), moves them with the decoder at every transition, and resolves them with the mode and pre-amp that `applyDSPState` passes in. A settings change is pushed to the pump by decoder identity (`BufferPump.setGain(_:forDecoder:)`). Do not add a gain node to the DSP chain for this.

**Why:** a crossfade mixes two tracks into buffers for one player node (ADR-095), so anything downstream of the node applies to both at once. The pump is the last place where the tracks are still apart. Matching by decoder, not by "current" or "incoming", stays right however far a crossfade has got. A track with no stored values plays as it is, pre-amp included, and so do Subsonic, podcast and radio items.

**Canonical file:** `Modules/AudioEngine/Sources/AudioEngine/AudioEngine+ReplayGain.swift` and `Graph/PumpSource.swift`; the render proof is `Modules/AudioEngine/Tests/AudioEngineTests/ReplayGainPumpTests.swift`

### A render block is Objective-C, never a Swift closure

**Problem:** the debug build crackles when a menu, Settings or the sleep timer opens, and the release build does not. A Swift `internalRenderBlock` looks allocation-free and is not. Measured on 2026-10-01: the bridge that hands Core Audio's pull-input block to a Swift closure boxes it on the heap, one allocation per unit per render cycle, in the optimized build too. The unoptimized build adds one allocation per sample when the effect is on (513 per 512-frame cycle), and runtime metadata lookups for an `= []` option-set literal and the generic `abs`.

**Rule:** a custom `AUAudioUnit`'s render block and its state live in the Objective-C target `AudioEngineKernels`, in a class that overrides `internalRenderBlock` itself. The Swift subclass adds buses, the parameter tree and registration, and writes parameters through `renderState`. Do not override `internalRenderBlock` in Swift, not even to return a block made in C: the override wraps it in a Swift closure and the bridge comes back. A new unit gets a case in `RenderKernelTests`, which counts allocations on the render call and must read zero. Do not "fix" this by optimizing the debug build: the real-time thread must be safe in every configuration.

**Why:** the audio thread has a deadline of a few milliseconds and must not wait for the allocator or a runtime lock. The main thread uses the same allocator and the same metadata cache, and it uses them hardest when SwiftUI builds views for the first time, which is why UI actions set off the crackle. The optimizer hides most of the cost, so the shipped build was the last place to show it. The sample that found it: `sample <pid>`, then read the `com.apple.audio.IOThread.client` thread for `swift_allocObject`, `_swift_getGenericMetadata` and `malloc`. The Thread Sanitizer is a separate cause of crackle and is on for the test action only (`Scripts/patch-scheme.sh`); `otool -L` on the built `Bocan.debug.dylib` shows whether a binary carries it.

**Canonical file:** `Modules/AudioEngine/Sources/AudioEngineKernels/AudioEngineKernels.m`; the proof is `Modules/AudioEngine/Tests/AudioEngineTests/DSP/RenderKernelTests.swift` with the probe in `Modules/AudioEngine/Tests/RenderProbe/RenderProbe.m`

### A stopped player node reports every queued buffer done

**Problem:** a pump check that reads "every scheduled buffer is done" as "the node ran dry" fires on every track change, stop and reconnect. #745 logged a false `pump.starved` on a skip in the first debug run.

**Rule:** a check on the node's queue must also require `playerNode.isPlaying`, or run only for completions of the pump's current generation that arrive while the node plays. Do not count completions that `playerNode.stop()` flushed as audio that was heard.

**Why:** the engine calls `graph.playerNode.stop()` before `pump.stop()` in `load`, `stop`, the reconnect paths and the anti-pop rebuild, and `AVAudioPlayerNode.stop()` fires the completion handler of every buffer still queued. Those completions reach the pump before its `stop()` bumps the generation. Also: the device overload signal (`kAudioDeviceProcessorOverload`) calls its listener synchronously on the real-time IO thread, so that listener is C in `AudioEngineKernels` and only bumps an atomic counter.

**Canonical file:** `Modules/AudioEngine/Sources/AudioEngine/Graph/BufferPump.swift` (`bufferCompleted`); the proof is `Modules/AudioEngine/Tests/AudioEngineTests/BufferPumpHealthTests.swift`

## Scanning, TagLib and feed parsing

### TagLib reads must use a read-only `FileStream`

**Problem:** a self-sustaining rescan loop over the same files forever, at the watcher's latency.

**Rule:** any new TagLib read path constructs `TagLib::FileStream(path, /* openReadOnly */ true)` and builds the `FileRef` from that stream. The stream must outlive the `FileRef`.

**Why:** `FileRef(path)` opens read-write by default. On files carrying a quarantine attribute, which the atomic temp-and-rename write stamps on everything the app rewrites, macOS updates provenance metadata on every write-intent open even with zero bytes written. That bumps ctime, which emits an FSEvents event, which re-triggers the rescan that did the read.

Related: FSEvents fires for metadata-only changes, so rescans are gated on size and mtime, and the conflict branch must not write unchanged rows or `ValueObservation` re-fires.

**Canonical file:** `Modules/Metadata/Sources/TagLibBridge/BocanTagLib.mm` (line 188 at time of writing)

### `tracks.extended_tags` is the file's tag map, and the only place a comment lives

**Problem:** a smart playlist rule on a tag with no column of its own (Comment) failed with an SQLite error (#727), and once fixed, missed every track edited in Get Info before the fix (#735).

**Rule:** there is no `comment` column; the Comment field reads `COMMENT` from `tracks.extended_tags` with `json_each`. That column mirrors the file, not the user's edit, so every path that reads a file's tags refreshes it, user-edited rows included: the importer, the scan's user-edit conflict branch, the tag editor's read-back, and the quick scan's one-time backfill. Encode through `ExtendedTagsJSON` only. NULL means "never read" and a tagless file stores `{}`; keep that split, or the quick scan reads tagless files on every launch. A new smart playlist field must be run against a migrated database (`SmartPlaylistFieldSweepTests`), not only checked as SQL text.

**Why:** a quick scan never opens a file whose size and mtime match its row, and a Get Info save stamps the new mtime, so before the backfill a NULL map on an edited row stayed NULL for good.

**Canonical file:** `Modules/Library/Sources/Library/ScanCoordinator+TagMap.swift`

### We read only two Podcasting 2.0 tags from FeedKit

**Problem:** FeedKit before 10.8 left `podcast:funding`, `podcast:chapters`, `podcast:person` and `podcast:podroll` out of a parsed feed. From 10.8 it models the whole namespace, but it decodes typed attributes strictly: one unparseable value (`fee="True"`, `split="0.5"`, a non-numeric `podcast:season`) throws out of `Feed(data:)` and fails the whole feed, not only that tag. Dates behave the same on every 10.x version: one `pubDate` FeedKit cannot read (`2024-01-01`, `01 Sept 2024`) throws out of `Feed(data:)`. `FeedDateRepair` catches that case: after a failed parse it rewrites the few shapes it knows, removes the other unreadable date elements, and the parser retries, so the episode loses its date and the feed still refreshes (#597). 10.9.4 reads more spellings than 10.9.0 (zone names such as BST or CEST, no zone, two-digit years), and the parser tests pin that floor.

**Rule:** everything beyond `podcast:guid` and `podcast:transcript` comes from the supplementary `XMLParser` pass over the original bytes. The supplement must match on namespace URI and accept both bindings feeds use in the wild, because publishers use either the current or the legacy one and the spec says to treat them as identical. Moving those reads to FeedKit's models is a change of its own: compare real subscribed feeds before and after, and never let a decode error on an optional tag fail a refresh that parsed before. Any FeedKit bump gets the same real-feed comparison (parse the same downloaded bytes with the old and new version and diff the counts).

**Why:** FeedKit matches on prefix, so guid and transcript are URI-agnostic, which is why the URI gap is easy to miss. And FeedKit's error on one bad attribute propagates through the channel and item decoders, so a richer model means more ways for the whole parse to fail.

**Canonical file:** `Modules/Podcasts/Sources/Podcasts/Parsing/PodcastNamespaceSupplement.swift`, background in `docs/design-spec/ADR-048-feedkit-upgrade.md`

### The cover art sweep keeps every cover something shows

**Problem:** albums and tracks lose their covers in a large library (over about 1 GiB of cover art), and a quick scan does not bring them back; only a full rescan does (#576). Or, in a test, the sweep evicts the newest file and keeps an old one it should have taken.

**Rule:** `CoverArtCache.sweep` evicts only working art no album or track uses (`CoverArtRepository.hashesInUse`) and never art from `unrebuildableSources` (#570); it lets the folder stay over `totalBytesLimit` when nothing else is left. It also keeps working art newer than `newArtGracePeriod` (5 minutes): callers link art only after `persist` returns and a scan runs up to four imports at once, so without the grace a folder where everything older is in use would evict each new cover the moment it is written. A test about eviction order passes `newArtGracePeriod: 0`. Originals of rebuildable art stay evictable, because nothing reads `originals/`. Tell an original apart by its folder's name, never by comparing full paths with `cacheRoot`.

**Why:** evicting a `cover_art` row sets `albums.cover_art_hash` and `tracks.cover_art_hash` to NULL (`ON DELETE SET NULL`), and `ChangeDetector.check` skips a file whose mtime and size are unchanged, so nothing re-extracts the cover. `FileManager.enumerator` can return a path with its symlinks resolved (`/var` comes back as `/private/var`), so a full-path comparison with `cacheRoot` fails; an original taken for working art would then be judged by the in-use rule, and its eviction would delete the row of the working art with the same hash.

**Canonical file:** `Modules/Library/Sources/Library/CoverArtCache.swift`; the tests are `Modules/Library/Tests/LibraryTests/CoverArtSweepInUseTests.swift` and `CoverArtSweepProvenanceTests.swift`

### A track is stored as a `file://` URL and a root as a plain path

**Problem:** a write meant for "every track in this folder" changes no rows and reports success. Removing a music source left all its tracks in the library, so a library moved to a new drive showed every song twice, and no rescan cleared it (#643).

**Rule:** never compare `tracks.file_url` with `library_roots.path` as strings, in SQL or in Swift. Ask `RootCoverage` which tracks a set of roots holds; it decodes the URL, compares whole path components, matches a single-file root by equality and tries each path with symlinks resolved. Pass it the bookmark's resolved path as well as the stored one. For the one hot path that stays in SQL (a folder deleted on disk), give `TrackRepository.disableAll(underDirectoryURL:)` a `file://` string from `URL.absoluteString`. Hide, never delete: a hidden row keeps its ratings, play counts and playlist entries (ADR-003).

**Why:** `file_url` is `URL.absoluteString`, so it starts with `file://` and a space is `%20`, while `LibraryRoot.path` is `url.path`. A `LIKE '/Volumes/x/Music/%'` therefore matched nothing, on every library, since the feature was written. The scan and the watcher also follow the root's bookmark, which still resolves after the folder is renamed, so the tracks of one root can sit under a path its row does not show. A scan only compares disk with the tracks inside its roots, so a track outside every root is never looked at again; `LibraryScanner.hideTracksOutsideRoots` is what clears those. It hides nothing while any root cannot be reached (an unplugged drive): with no bookmark to resolve, only the stored path is known, and that root's tracks may be stored under another spelling of the same place, so they would look left behind when they are not.

**Canonical file:** `Modules/Library/Sources/Library/RootCoverage.swift`, used from `Modules/Library/Sources/Library/LibraryScanner+Roots.swift`

### The folder watcher hears about more than the roots

**Problem:** albums appear in the library from a folder that is not a music source (#643). They sat beside the music folder on the same drive.

**Rule:** every import path that does not start from a root walk must ask `RootCoverage` whether a root holds the file. `LibraryScanner.handleFSChange` does this for each watcher event and drops the ones outside. Do not import a path only because FSEvents named it.

**Why:** FSEvents watches directories. `LibraryScanner.watchableURL` gives the watcher the parent folder for a single-file root, and also for a root whose path is missing when the watcher starts and whose bookmark does not resolve (the app started before the drive was connected, or the folder was moved away). For a root at the top of a drive, that parent is the whole drive. Before the check, every audio file that changed there was imported through `scanSingleFile`, which needs no root.

**Canonical file:** `Modules/Library/Sources/Library/LibraryScanner+FSChanges.swift`

### A file that is new by path can take the row of a hidden track

**Problem:** a library moved to a new drive came in as new tracks, and the ratings, play counts, playlist entries and history stayed on the hidden rows of the old folder (#647).

**Rule:** identity across a move is decided in one place, `TrackRelinker`, and only hidden rows (`disabled = 1`) are candidates. Same size, name and modification time is enough; with only the name or only the time equal, the new file's SHA-256 must equal the stored `content_hash`. The claim is one `UPDATE ... WHERE disabled = 1`, so two files never get the same row. A re-linked row has no bookmark until the import that follows mints one, and a user-edited row whose album was pruned goes through the importer, not the conflict path, so it gets an album again. The order matters to the listener: remove the old folder first, then add the new one. A file added while its old row is still visible is a second track.

**Why:** rows are keyed by `file_url`. Re-using the row keeps its id, and every table that refers to a track follows without a list of those tables to maintain. Hashing every new file during the scan would turn a few minutes into an hour on a large library, so the whole-file read is kept for the case where the cheap evidence is incomplete.

**Canonical file:** `Modules/Library/Sources/Library/TrackRelinker.swift`

---

## Persistence and keychain

### A whole-table observation region fans every unrelated write out to its subscribers

**Problem:** work that looks unrelated runs after every finished track. Phone Sync bumped its manifest generation, and its transcode coordinator started a whole-library pass, because the end-of-play write touches `tracks` and both observed `Table("tracks")`.

**Rule:** observe the columns the subscriber actually reads, not the table: `Table("tracks").select(columns)` is a `DatabaseRegionConvertible` with column granularity, and GRDB then ignores an `UPDATE` that touches nothing in the set. Two traps come with it. A subscriber must not observe a table it writes itself, or each pass re-arms the next one. And a region is only as narrow as what the fetched value depends on: library membership through a smart playlist can key on `play_count`, so a narrowed `tracks` region is correct for a sync profile of "everything" and wrong for one that selects playlists. Where both are possible, pick the region from the current setting and re-subscribe when it changes.

**Why:** `Database.observe` sets `requiresWriteAccess = true` to avoid a WAL snapshot deadlock, so every re-fetch runs on the single writer connection and delivers on the main queue. A wide region therefore costs writer contention and main-actor work per write, not just a wasted callback. The end-of-play write (`play_count`, `last_played_at`, `play_duration_total`) and the content-hash backfill are the two high-rate writers to watch.

**Canonical file:** `Modules/Persistence/Sources/Persistence/Repositories/SyncMetaRepository.swift`

### Credentials live in the plain login keychain with no accessibility class

**Problem:** intermittent "Server Unreachable" and "No server with id" disconnects.

**Rule:** do not set any `kSecAttrAccessible*` attribute on these items, and do not reintroduce the data-protection keychain.

**Why:** those attributes are data-protection only. Setting one on a legacy-keychain item is undefined behaviour per Apple TN3137 and caused intermittent read failures. A 2026-06 move to the data-protection keychain was reverted, and the provisioning-profile requirements were dropped with it, so this choice no longer constrains code signing.

**Canonical file:** `Modules/Scrobble/Sources/Scrobble/Auth/Credentials.swift`

### A login-keychain item written a moment ago can read as "not found"

**Problem:** the `KeychainIdentityStore` test "loadOrCreate persists a stable identity across calls" failed in about half of the full SyncServer runs (#617). The second call did not find the certificate that the first call had stored, and made a new one.

**Rule:** never treat one `errSecItemNotFound` as proof that an item does not exist when the result is the replacement of stored material. Read again with a wait first (`KeychainIdentityStore.readAgain`), and replace only when the miss is stable. The same applies to a read that reports a missing credential: `SubsonicServerStore.secret(for:)` reads again the same way (`settledKeychainRead`), after its "update without newSecret" test failed on CI with -25300 directly after the write.

**Why:** measured on 2026-10-02 with eight threads that each made identities: 31 of 96 reads of a generic-password item done directly after its `SecItemAdd` answered `errSecItemNotFound`, and the same read succeeded 30 to 100 ms later. An item older than 300 ms was never missed in 3840 reads under the same load, and the key was never missed. So this is a read-after-write delay while other writes are in progress, not a loss of data. A new Phone Sync identity breaks every pairing (#622), so the cost of a wrong "not found" is high.

**Canonical file:** `Modules/SyncServer/Sources/SyncServer/Identity/IdentityStore.swift`

### The Keychain labels a certificate with its common name, whatever label you give it

**Problem:** every `KeychainIdentityStore` that a test made left its certificate in the login keychain of the machine that ran the tests. The cleanup deleted by a `kSecAttrLabel` of its own, which matched nothing, so each run added more.

**Rule:** find a stored certificate by its subject common name (that is its `kSecAttrLabel`) or by `kSecAttrPublicKeyHash`, which equals the `kSecAttrApplicationLabel` of its key. Never send a certificate `SecItemDelete` without a label: on macOS a delete removes every match. A test that adds a Keychain item proves the cleanup with a query after it.

**Why:** the file-based keychain ignores a label given to `SecItemAdd` for a certificate and writes the common name. The delete then fails without an error, because "not found" is a normal answer for a cleanup.

**Canonical file:** `Modules/SyncServer/Sources/SyncServer/Identity/IdentityStore.swift`

### The debug build and the installed release app use different libraries

**Problem:** numbers quoted from "the library" are wrong, or a destructive change appears to have hit the real data when it did not, or the reverse.

**Rule:** before quoting anything from the library, find the running process and ask it which file it has open:

```
pgrep -x Bocan
lsof -p <pid> -F n | grep library.sqlite
```

Reading defaults reads the release app's preferences only.

**Why:** the bundle id is shared, but sandboxing decides the container. The debug build is sandboxed and uses the container path. The release build lost its entitlements in the deep re-sign step, so it is unsandboxed and uses the normal Application Support path. The two have diverged. Fixing the re-sign would silently move every user into an empty container on update, so it needs a migration plan rather than a one-line change. Both can run at once, which makes a log reading ambiguous.

**Canonical file:** `Scripts/embed-deps.sh` (the deep re-sign, with no `--entitlements`), entitlements in `Resources/Bocan.entitlements`

---

## Jellyfin (ADR-097)

### A Jellyfin ping must be an authenticated call

**Problem:** a revoked access token never showed "Sign in again": the status dot stayed green.

**Rule:** the connection monitor's ping is `GET /Users/Me`, never `GET /System/Ping`. Keep it behind `JellyfinClientProtocol.ping()` and keep a test that a 401 reaches `JellyfinError.unauthorized`.

**Why:** `/System/Ping` needs no token, so it answers 200 whatever the token's state. Only an authenticated call can notice a revoked token, and the monitor stops pinging and shows `authFailed` only on a 401.

**Canonical file:** `Modules/Jellyfin/Sources/Jellyfin/JellyfinSDKClient.swift`

### The Jellyfin SDK is confined to one module and needs `Get` named beside it

**Problem:** a view or the App imports `JellyfinAPI`, and the SDK can no longer be replaced by a thin client without touching the UI.

**Rule:** only `Modules/Jellyfin` imports `JellyfinAPI` or `Get`. `Scripts/audit-jellyfin-sdk-imports.py` (run by `make lint`) enforces it. Everything above the module sees `Jellyfin*` models and `JellyfinService`.

**Why:** the SDK does not re-export `Get`, but `APIError.unacceptableStatusCode` is the only place the HTTP status of a failure lives, so the module declares `Get` itself. The SDK also marks `/Artists/AlbumArtists` deprecated; the request for it is built by hand in one place (`JellyfinSDKClient+Browse.swift`), so there is one line to change when the SDK or the server moves it. It sends a list parameter as a repeated name (`sortBy=A&sortBy=B`), which the request tests read back.

**Canonical file:** `Modules/Jellyfin/Sources/Jellyfin/JellyfinSDKClient.swift`

### Every value in the Jellyfin `Authorization` header must be plain ASCII

**Problem:** a Jellyfin server "lost" its sign-in: the status dot turned orange a minute after signing in, after a restart, and while browsing, with "Sign-in no longer accepted". The server had not revoked anything. A script with the same token got 200 for minutes.

**Rule:** every value the module hands the SDK for the header (client name, device name, device id, version) goes through `JellyfinClientIdentity.headerSafe`: typographic characters become ASCII ("’" becomes "'"), and anything else outside printable ASCII, plus `,`, `=` and `"`, is dropped. Keep the wire test in `JellyfinAuthorizationHeaderTests` that makes 25 requests and checks that every header holds all five fields in ASCII.

**Why:** the SDK builds the header from a Swift dictionary (`PassthroughAPIClientDelegate.authorizationHeaders`), with unquoted values and a new field order on every request. CFNetwork cuts a header off at its first non-ASCII byte. A computer name such as "Chris’s MacBook Pro" (U+2019) therefore dropped whichever fields followed it on that request: the token on about half of all requests (401), and `Client` on some sign-ins (400). The monitor takes one 401 as a revoked token and stops, so one unlucky ping was enough. Images kept loading because they carry the token in the URL. To see what really goes on the wire, point a client at `nc -l 127.0.0.1 8999` with a fake user; the opt-in `JellyfinLiveProbeTests` checks a real server.

**Canonical file:** `Modules/Jellyfin/Sources/Jellyfin/JellyfinClientProtocol.swift`

### A cancelled monitor loop must return before it touches state after any `await`

**Problem:** the CI test "stopMonitoring ends the loop and forgets the status" failed now and then: a server's status came back after it had been stopped. Rarer: after a Jellyfin recheck or a wake, a polling loop kept running that nothing could stop, and the next start added a second one.

**Rule:** in `SubsonicConnectionMonitor` and `JellyfinConnectionMonitor`, `runLoop` checks `Task.isCancelled` at its start, after the ping returns and when the ping throws, before it emits a status or edits `tasks`. A new loop of the same kind (a monitor, a refresher, anything an actor restarts) needs the same guards.

**Why:** both monitors are actors. While a loop waits for its ping, `stopMonitoring`, `recheck` or `wakeAll` runs, cancels that loop and may store a new one under the same server. A ping does not always throw `CancellationError` when cancelled: it can return or fail normally. The old loop then wrote a status for a server that was gone, or, on a 401, removed the entry that now held the new loop. The tests hold a ping open to force the order (`stopDuringPing`, `recheckDuringRefusedPing`, `wakeDuringRefusedPing`).

**Canonical file:** `Modules/Jellyfin/Sources/Jellyfin/JellyfinConnectionMonitor.swift` (`runLoop`), with the same guards in `Modules/Subsonic/Sources/Subsonic/SubsonicConnectionMonitor.swift`

## Testing

### The XCUITest runner is sandboxed no matter what the project says

**Problem:** a UI test hangs mid-run with no dialog, or a file the test wrote is invisible to the app.

**Rule:** the app builds its own fixture world, keyed by an identifier passed in the launch environment, never a path. Never read file contents from the app's container in a journey; existence checks are safe and non-vacuity checks go through the UI. Use the real home from `getpwuid` when the runner needs true paths. Bind loopback only, and only after merging the network-server entitlement into the runner target.

**Why:** Xcode generates the runner's entitlements from a template and enforces the sandbox regardless of the project setting. Its read-only exception does not beat container protection: opening a directory parks forever on an unattended consent prompt. Its home points at the runner's own container, so writes get shadow-redirected where the app cannot see them. All-interfaces binding trips the local-network consent prompt and stalls forever unattended.

**Canonical file:** `App/E2ESeeder.swift`, runner entitlements in `UITests/BocanUITests.entitlements`

### Two deterministic causes of whole-suite E2E failure that look like a wedge

**Problem:** either every test fails with the fixture scan never producing rows, or fixtures seed fine but every window postcondition times out. Rebooting does not fix either.

**Rule:** diagnose from the captured evidence, not by rebooting. Export the result bundle's attachments, read the UI hierarchy text to see which window is actually up, and pull the last frame of the screen recording to see whether a modal dialog is covering everything. The launch arguments pin both causes: disable persistence, force the mini player closed, and disable sync.

**Why:** macOS scene restoration can reopen the mini player window at cold launch, and the mini player orders out the main window before bootstrap runs. Separately, enabling sync starts the Bonjour server, and an OS upgrade resets the local-network grant so the permission dialog returns and blocks the UI. Any future E2E-visible feature touching Bonjour needs the same treatment.

**Canonical file:** `UITests/Support/E2ESession.swift`, scene behaviour in `App/BocanApp.swift`

### A third cause: one test hides the sidebar and poisons every run after it

**Problem:** most of the suite fails with `sidebar row "<name>" never appeared`, while a handful of early tests pass. Running a failing test on its own still fails, hours later and after a reboot, so it reads like a code defect in the sidebar. It is not: the sidebar is present but collapsed to zero width, and a collapsed split view column publishes no rows to the accessibility tree at all.

**Rule:** any run-scoped state that AppKit or the app writes into the container's shared `UserDefaults` must be reset in `E2ESeeder.prepareHomeIfRequested()`, not pinned in the argument domain. Split view frames are already handled there by prefix; add new leaks beside them. Before believing a sidebar or pane failure, read the split view's autosave key and check the collapsed flag:

```
defaults read ~/Library/Containers/io.cloudcauldron.bocan/Data/Library/Preferences/io.cloudcauldron.bocan.plist \
  "NSSplitView Subview Frames main-AppWindow-1, SidebarNavigationSplitView"
```

The entries are `x, y, width, height, collapsed, hidden`. A first entry ending `YES, YES` is the bug, whatever the width says.

**Why:** AppKit autosaves each split view's subview frames under a key named after the split view, and the menu invocation pass walks every menu item, View ▸ Hide Sidebar included. One invocation collapses the sidebar and AppKit writes it to disk, so every later launch starts collapsed, in that run and in every future run until something expands it. `-ApplePersistenceIgnoreState` does not help, because an autosave is not scene restoration. This is what makes it look like flakiness or a slow machine: the tests that ran before the menu pass pass, everything after it fails, and the failure outlives the run that caused it.

Two things hid this for a while. The failure is reported by whichever helper looks the row up, so it surfaces as a sidebar-row timeout far from its cause. And `IdentifierAuditTests` looked destinations up as `staticTexts[title]`, which matched the window title rather than a sidebar row, so it reported the failure one destination late, as `Albums not found`, and had never actually audited any destination.

**Canonical file:** `App/E2ESeeder.swift`, cause in `UITests/Menus/MenuInvocationTests.swift`

### Gesture at a visible anchor, never at an off-screen row

**Problem:** a coordinate tap silently lands on nothing, and scrolling the target itself fails outright with "Unable to find hit point".

**Rule:** whenever a test needs a list row that might be outside the viewport, scroll from a different element already known to be hittable, and re-check the target after each step. Use a large scroll step, around 300 points, not a small increment. After scrolling, still fall back to a coordinate tap, because macOS list rows report themselves as not hittable even when fully visible.

**Why:** rows below the fold still report an accessibility frame, but XCUITest cannot resolve a real screen point there, and scrolling needs a resolvable starting location too. Small steps can scroll the anchor itself off-screen before the target arrives, after which nothing works.

**Canonical file:** `UITests/Windows/SettingsCrawlTests.swift`

### Check `.value` as well as `.label`

**Problem:** an assertion against `.label` never matches an element you can see in a screenshot.

**Rule:** for any toast, banner or static-text assertion, check both attributes before concluding the feature is broken or the timing is wrong. Especially when the element carries an accessibility trait.

**Why:** AppKit's accessibility bridge maps static-text and live-updating roles to the value attribute rather than the description attribute, and XCUITest's `.label` reads the latter. This is decided by the trait stack, not by which SwiftUI API supplied the string. Confirmed on elements using the frequently-updating trait, text selection, and the static-text trait. This cost an entire session once: the toast was visible the whole time and the query was reading the wrong attribute.

**Canonical file:** `Modules/UI/Sources/UI/Common/ToastBanner.swift`

A SwiftUI `Menu` is a third case, and it adds `.title`: on macOS 27 the `.accessibilityLabel` set on the `Menu` lands in the menu button's title, and its label (the AX description) is the label image's own accessibility description. For `Image(systemName:)` that is the symbol's name ("do not disturb" for `moon.fill`). No SwiftUI modifier changes it: a label on the `Menu`, on the label view, or on the image, an icon-only `Label`, and a hidden image were all tried in 2026-09. What works is an AppKit symbol image that carries the text, `Image(nsImage: NSImage(systemSymbolName:accessibilityDescription:))`, sized with `NSImage.SymbolConfiguration` because `.font` does not reach it. Read `label` and `title` together, as `MenuInvocationTests` does for the sleep timer. A borderless `Menu` also ignores `.foregroundStyle` on its label image and draws it in the environment's tint, which in Bòcan is the accent chosen in Appearance. A probe app that leaves out the root `.tint` draws it grey and suggests a bug that the app does not have (#594).

**Canonical file for the `Menu` case:** `Modules/UI/Sources/UI/Transport/SleepTimerMenu.swift` (`moonImage`)

### On macOS 27 a coordinate `tap()` does nothing; click

**Problem:** an E2E step that taps a coordinate changes nothing, and the test times out on the next wait, or passes without testing anything. `MenuInvoker.selectSidebar` left the app on its launch destination (11 failures in one run), and the visualizer steppers never moved, so the mini-player matrix passed after visiting one mode.

**Rule:** use `click()`, on the element when it is hittable, else on `coordinate(withNormalizedOffset:)`. Never `XCUICoordinate.tap()` in this suite. When a loop stops on a repeated value, make sure the step that should change it did.

**Why:** on macOS 27 `XCUICoordinate.tap()` delivers nothing the app acts on, while `click()` on the same point does; found on 2026-09-21 for the sidebar and confirmed across the harness on 2026-09-27 from a failed run's accessibility snapshot (mode and palette still at their first values).

**Canonical file:** `UITests/Menus/MenuInvoker.swift`

### Replace fixed sleeps with bounded waits

**Problem:** a test that passes locally fails on a loaded CI runner.

**Rule:** await the work deterministically instead of sleeping. Expose the timer task and await its value, or poll for the signal with a bounded timeout.

**Why:** a test that waits a fixed wall-clock interval for an async main-actor timer flakes when the runner starves the task past the wait. Several suites have been hardened this way; others with real-time waits remain and are known flake candidates rather than regressions.

A poll with a wall-clock deadline (`while Date() < deadline`) is not enough when the test and the awaited task both need the main actor. Other suites can hold the main actor for longer than the timeout; the deadline is then already past when the poll resumes, and it gives up before the awaited task has had its turn. Count the allowance in turns that each yield (a fixed number of short sleeps), so time spent blocked uses none of it. The toast auto-dismiss test failed this way in CI on 2026-10-01 with a 6 s allowance.

**Canonical file:** `Modules/UI/Tests/UITests/ViewModelTests/VisualizerViewModelTests.swift`, and `LibraryViewModelToastTests.swift` beside it for the turn-counted poll

### The UI test host catches SIGPIPE, and every socket still needs `SO_NOSIGPIPE`

**Problem:** `Test UI package` ends in seconds with `swiftpm-testing-helper ... exited with unexpected signal code 13`, no failing test, and a rerun passes. Or a Discord IPC test server writes after the client closed.

**Rule:** keep the `UITestSupport` target linked into `UITests`; its constructor installs a `SA_RESTART` SIGPIPE handler so a stray write returns `EPIPE` instead of ending the process. Still set `SO_NOSIGPIPE` on every socket, before `listen` where accepted sockets inherit it, and check `setsockopt` before using the socket. For a debounce test, inject the service's sleep and open a gate from the test instead of waiting out a short real sleep.

**Why:** SIGPIPE is process-wide, so one unguarded write from any parallel test kills all of Swift Testing. On macOS, setting `SO_NOSIGPIPE` on an accepted socket after the peer closed fails with `EINVAL`, and the next send raises SIGPIPE. `DiscordRPCService` takes a `debounceSleep` seam so the burst test controls when the pending flush runs rather than racing the runner's scheduler.

**Canonical file:** `Modules/UI/Tests/UITestSupport/SIGPIPEHandler.c`, `Modules/UI/Tests/UITests/ViewModelTests/DiscordRPCTestSupport.swift`, `Modules/UI/Sources/UI/DiscordRPC/DiscordRPCService.swift`

### A UI test that touches AppKit is `@MainActor`

**Problem:** the UI test run hangs with no output until CI's 90-minute job limit cancels it, now and then, in a step that normally takes a few minutes. A rerun passes. Locally `swift test` sits for as long as you let it.

**Rule:** a test suite that calls AppKit (`NSFont`, `NSWindow`, `NSHostingView`, `NSImage`, text measurement) is `@MainActor`. `AppKitTestIsolationConventionTests` fails a test file that calls those APIs without it. To diagnose a hang, `sample` the test helper process and look at the main thread and at any thread in an Objective-C `+initialize`.

**Why:** Swift Testing runs a suite without `@MainActor` on the cooperative pool. The first `NSFont` use in the process runs `+[NSFont initialize]`, which registers defaults and waits for an observer on the main queue; if a main-thread test is creating an `NSWindow` at that moment, the window waits for the font class to finish initialising, and each side waits for the other. It depends on test order and timing, so it reads as a flaky runner. Found on 2026-09-27 from a sample of a hung local run (`TransportTimeLabelTests` against `WindowFadeTests`).

**Canonical file:** `Modules/UI/Tests/UITests/ViewModelTests/AppKitTestIsolationConventionTests.swift`

### Offline render tests render on the pump's executor

**Problem:** an offline render test (crossfade, gapless hand-over) fails about once in ten full `make test-audio-engine` runs and passes on its own. The rendered audio holds a stretch of exact silence mid-stream, often starting on a buffer boundary, or a transition is timed a few frames before the boundary it follows.

**Rule:** `OfflineRenderHarness.render` calls `renderOffline` inside `BufferPump.runOnExecutor`, and sets the render clock inside that same call. Any new harness or test that renders a pump's node offline does the same. Never call `renderOffline` from the test's own thread while a pump is feeding the node.

**Why:** the pump schedules buffers on its serial executor. With `renderOffline` running on the test thread at the same moment, a buffer the pump had already counted as scheduled could miss the render, which then output silence. The completion that render fires hops to the pump, so a clock set after the render returned could be read first. On the pump's executor neither can interleave. The app is not affected: real-time rendering runs on the audio IO thread, the case the player node is built for. 30 suite runs with the fix had no failure, against 3 in 30 before it.

**Canonical file:** `Modules/AudioEngine/Tests/AudioEngineTests/Support/OfflineRenderHarness.swift`

### Capture the real exit code, and do not import GRDB into a `@testable` Persistence test

**Problem:** a broken test file gets committed because the gate reported success. Or a Persistence test target stops compiling with key-path ambiguity and type-checker timeouts.

**Rule:** redirect to a log, capture the status, then grep the log:

```
cmd > log 2>&1; r=$?; grep -E "error:|Test run" log | tail -3
```

Never gate on a piped grep, whose status is grep's. And in a test file that uses `@testable import Persistence`, do not add `import GRDB`; expose what you need as a static function taking the database and call that.

**Why:** the pipeline returns the last command's status, so a compile failure in the test target passes through an `&&` chain. The GRDB import makes key paths ambiguous between the two visible module scopes.

**Canonical file:** Makefile targets under `make test-<module>`

### Never put `allSatisfy` with a key path inside `#expect`

**Problem:** a test compiles under `swift test` but the Xcode bundle fails to build with `call can throw, but it is not marked with 'try'` pointing at `$0.allSatisfy($1)` inside a macro expansion. Writing it as a closure fixes it, and then `make format` puts the key path back and the build breaks again.

**Rule:** do not call a `rethrows` predicate method (`allSatisfy`, `contains(where:)`, `filter`) as the outermost expression of a `#expect`. Compare sets or hoist the result:

```swift
#expect(Set(rows.map(\.starred)) == Set([true]))
```

**Why:** the `#expect` macro decomposes the outermost boolean call into `$0.allSatisfy($1)` to build its failure message, and that rewrite loses the `rethrows` inference for a key-path argument. SwiftFormat's `preferKeyPath` rule rewrites `allSatisfy { $0.x }` into `allSatisfy(\.x)`, so a closure is not a stable workaround. `map(\.x)` is fine because it is not the outermost call.

**Canonical file:** `Modules/UI/Tests/UITests/ViewModelTests/SubsonicBrowseViewModelTests.swift`

### A test that stars a song can fail the transport-haptics test

**Problem:** `NowPlayingViewModelTests.transportHaptics` fails in a full `make test-ui` run with "Expectation failed: !patterns.contains(.levelChange)", and passes when run alone or with a few suites.

**Rule:** a test that writes a Subsonic star or rating for any reason other than testing the haptic wraps the call in `silencingHaptics { … }` (`SubsonicAnnotationCoordinatorTests.swift`). A test that is about the haptic installs its own recorder instead.

**Why:** `Haptics.performPattern` is one process-global closure. `transportHaptics` installs a recorder and keeps it installed across suspension points, so a `.levelChange` performed by any concurrently running test lands in its array. The helper swaps the seam and restores it with no suspension point in between, which makes the swap invisible to other `@MainActor` tests.

**Canonical file:** `Modules/UI/Sources/UI/Common/Haptics.swift`

### Diagnosing a frozen debug run

**Problem:** the app is unresponsive and it is not obvious whether it crashed, hung, or is paused.

**Rule:** check the process state first. A state of `X` means it is traced, so the debugger has it stopped. Then sample it twice. Every thread frozen at the same frame across both samples means the debugger stopped it, and the thread whose deepest frame is app or library code is the interesting one. Open files show what it was working on.

**Why:** a process that is technically alive tells you nothing about whether it is working. The symptom that matters is where the threads are, not whether the process exists.

**Canonical file:** not code; `ps -o state -p <pid>`, `sample <pid> 2`, `lsof -p <pid>`

---

## Tooling and repo

### The pre-commit hook lints only the staged files; `make lint` is the full gate

**Problem:** a commit passes the hook and then fails CI on a lint step. Or a hook edit in `Scripts/pre-commit` has no effect on commits.

**Rule:** run `make lint` yourself before considering a change done. After `Scripts/pre-commit` changes, run `make install-hooks` again. Never pass `--use-stdin` to SwiftLint behind `xargs`. When a file tips over, extract a cohesive section into an extension file named for the type and the feature, the way `Modules/UI/Sources/UI/ViewModels/LibraryViewModel+PlaylistSync.swift` is, rather than adding a suppression.

**Why:** the hook runs gitleaks, `swiftformat --lint` and `swiftlint lint --strict --quiet --force-exclude` on the staged Swift files, the same strictness as `make lint`. It does not run the three audit scripts (help text, `try?`, AppKit imports) or the `Package.resolved` check; those run only in `make lint` and CI, so that a commit stays fast. It checks the working-tree copy of a staged file, not the staged content. `make install-hooks` copies the script to `.git/hooks/pre-commit` (no symlink), and all worktrees share that copy. SwiftLint applies an `included` list only when it walks the tree; a path given as an argument is linted wherever it lives. The hook therefore reads `included` from `.swiftlint.yml` and skips a staged file outside it; with no list, as now, it lints every staged Swift file. `.swiftlint.yml` must not get an `included` list again: one was added on the second day of the project, was never widened, and left nine modules, `Tests/AppTests` and `UITests` out of `make lint` and CI until #615 (1983 violations by then). An allowlist skips new code silently; `excluded` fails the other way. Without the list SwiftLint walks every `.build` directory, where a dependency checkout crashes its parser with a bus error, so `excluded` carries the glob `**/.build`. Until #610 the SwiftLint step checked nothing: it called `xargs swiftlint lint --use-stdin --strict`, and with `--use-stdin` SwiftLint lints its standard input, which `xargs` has already consumed, so it exited 0 whatever the staged files held. The size rules are configured as a warning at 500 lines and an error at 700. Four source files already carry an explicit `file_length` suppression and should not gain company: `App/BocanApp.swift`, `Modules/UI/Sources/UI/ViewModels/LibraryViewModel.swift`, `Modules/UI/Sources/UI/ViewModels/NowPlayingViewModel.swift`, `Modules/UI/Sources/UI/Playlists/Smart/RuleRowView.swift`.

The same applies to cyclomatic complexity, which is capped at 10. The graph builder in `App/BocanApp.swift` sits at that limit, so adding any branching there means extracting a method, not suppressing the rule.

**Canonical file:** `.swiftlint.yml` and `Scripts/pre-commit`

### A PR title takes one scope, never a comma list

**Problem:** the "Conventional Commit title" check fails on a PR whose commits all passed the hook, for example `fix(subsonic,jellyfin): ...` (#722).

**Rule:** a PR title has at most one scope, made of `[a-z0-9._-]`. For a change that spans two modules, either drop the scope and name both modules in the subject (`fix: stop a cancelled Subsonic or Jellyfin monitor loop ...`), or split the change into one PR per module.

**Why:** the squash merge uses the PR title as the commit subject on main, so the title is what the workflow checks, and its pattern is `^(feat|fix|...)(\([a-z0-9._-]+\))?!?: [^ ].*$`. Nothing checks commit subjects locally, so a comma scope in a branch commit passes until the PR is opened.

**Canonical file:** `.github/workflows/pr-metadata.yml`

### A file split can break a test or an audit that names the file

**Problem:** a pure move of code into a `Type+Topic.swift` extension file makes `make lint` fail in the `try?` audit, or makes a convention test fail, although no behaviour changed.

**Rule:** before you move code out of a file, search for the file's name in `Scripts/*allowlist*.txt` and in the `*ConventionTests.swift` files of that module. Keep a pinned line in the file that names it, or change the allowlist entry or the test in the same commit. Do not trust `swiftlint --fix` either: review and compile its output.

**Why:** the audit allowlists key each permitted site on a path, and the source-convention tests read a named source file as text and assert that given log event names or declarations are in it. During #615 this pinned `ScanCoordinator.swift` and `LibraryScanner.swift` at 499 lines (the limit is 500), kept the transcript functions in `PodcastService.swift`, and made the Playback convention test read `QueuePlayer.swift` together with its `QueuePlayer+*.swift` extensions. In the same work `swiftlint --fix` wrote code that was wrong four ways: it removed `?? nil` on a double optional (not redundant), removed a `catch let` name but not its uses, rewrote a plain counter to `.isEmpty`, and left `count { ... }== 1` inside `#expect`.

**Canonical file:** `Scripts/audit-try-optional-allowlist.txt` and `Modules/Library/Tests/LibraryTests/SwallowedErrorLibraryConventionTests.swift`

### Moving SPM pins takes more than a resolve

**Problem:** re-running the resolve, or even raising a manifest floor, does not move the pin. Downstream modules then fail on symbols that clearly exist.

**Rule:** bump the declared floor in the owning module's package manifest under `Modules/`, delete the workspace resolved-versions file, and if transitive pins still will not move, delete the derived-data source-packages directory, not just the user cache. Resolve, then verify with the drift script. Delete `Modules/*/.build` before running module suites. Dependency changes get the full suite.

**Why:** the resolve anchors on the existing resolved file and on cached repository mirrors, which do not know about new tags, so it can silently keep a version below a new floor. Stale module build plans fail to see files recently added to a dependency.

Two follow-on hazards. A stale explicit-modules cache produces a precompile failure whose real error only appears in raw build output, and only deleting the whole derived-data directory clears it. Never delete derived data while Xcode has the project open, because it immediately re-resolves into it and both operations fail.

When a transitive patch release still will not move (swift-issue-reporting stayed on 2.1.0 in September 2026 with 2.1.1 in both mirrors and no constraint capping it), resolve the owning module with plain `swift package resolve`, which picks the latest at once, and copy that pin's revision and version into the workspace resolved file. The Xcode resolve then keeps it, because it anchors on the file. In October 2026 (2.1.1 to 2.1.2) plain `swift package resolve` also kept the old version, because the user-cache mirror did not have the new tag; `swift package update swift-issue-reporting` in the owning module fetched the mirror and picked 2.1.2, and the copy step then worked as before. The gitignored `Modules/*/Package.resolved` files are stale local artifacts from module test runs; delete them together with `Modules/*/.build`.

**Canonical file:** `Scripts/check-package-updates.py`

### The workspace resolved file must stay in git

**Problem:** a commit deleted `Bocan.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`, every gate stayed green, and 2.19.0 shipped with FeedKit 10.9.4 instead of the pinned 10.9.0. The file was absent from disk and a `git add -A` staged the deletion.

**Rule:** never stage a deletion of that file. If it is missing on disk, restore it from git history before building, and only after that change pins with the procedure above. `make lint` fails when the file is missing or untracked, so the branch CI catches it.

**Why:** without the file, Xcode and the release build resolve every package to the newest version its range allows, and nothing warns. A dependency then moves without the review a bump needs (FeedKit bumps need a real-feed comparison).

**Canonical file:** `Makefile` (`WORKSPACE_RESOLVED`)

### Regenerate the project after a rebase or merge, even with no conflict

**Problem:** `ci/xcode-27-2` rebased onto the Jellyfin merge with no conflict, but the result had two `Secrets.xcconfig` file references, two `baseConfigurationReference` lines in Debug and Release, and a group cut in half in `project.pbxproj`.

**Rule:** after any rebase or merge where both sides changed `Bocan.xcodeproj`, run `make generate` and commit the result. Before you push, check that `xcodebuild -list -project Bocan.xcodeproj` still reads the project.

**Why:** XcodeGen gives the `Secrets.xcconfig` reference a new random `TEMP_<UUID>` id on every run. Two branches that each regenerated the project change neighbouring lines with different ids, and git's line merge can keep both sides without seeing a conflict.

**Canonical file:** `project.yml`

### Xcode can miss a new file in a module package that `make build` compiles

**Problem:** after #732 added `Modules/UI/Sources/UI/Transport/PlaybackPositionSlider.swift`, the Xcode run failed with "cannot find `PlaybackPositionSlider` in scope" in six views, while `make build` and `make test-coverage` built the same commit cleanly. Xcode's build log showed it compiled every other file in `Transport/` and skipped the new one.

**Rule:** when Xcode reports a missing type that the command line builds, check the newest `.xcactivitylog` under `~/Library/Developer/Xcode/DerivedData/Bocan-*/Logs/Build/` for whether the file was compiled at all. If not, do File > Packages > Reset Package Caches in Xcode and build again; if that fails, quit Xcode and reopen with `make open`. Do not change code or `project.yml` for it.

**Why:** the module packages are local SPM packages, and a running Xcode keeps its own package file list, which can miss a file that arrived through a pull or branch switch while it was open. `xcodebuild` reads each package again on every run, so the command-line gates do not see the problem.

**Canonical file:** `Modules/UI/Package.swift`

### Snapshot references follow the macOS version that recorded them

**Problem:** after a macOS upgrade, a full local `make test-ui` fails a group of snapshot tests with "does not match reference", although no view changed. On macOS 27 these were the 13 views built on `ContentUnavailableView` (Phone Sync pane, Identify Track no-match and error, Radio empty), because the system draws its title smaller and moves the layout. CI does not catch it: the whole `UISnapshotTests` suite is disabled there.

**Rule:** look at the new image next to the old one first (the failure message prints both paths). When the change is only the system's own drawing, record again with `SNAPSHOT_TESTING_RECORD=failed swift test --filter UISnapshotTests` under `Modules/UI`, which rewrites only the failing references, then run the suite once more without the variable to confirm it passes. Commit the images on their own branch.

**Why:** a reference is a picture of what one macOS version draws, so it moves when AppKit or SwiftUI does. Recording only the failures keeps the rest of the suite's history. An older trap is gone: on macOS 27 the suite used to abort with `-[NSConcreteValue CGRectValue]: unrecognized selector` inside `perceptuallyCompare`, which swift-snapshot-testing 1.19.6 fixed (upstream #1120, now the floor in `Modules/UI/Package.swift`), so `--skip UISnapshotTests` is no longer needed.

**Canonical file:** `Modules/UI/Tests/UITests/SnapshotTests/SnapshotTests.swift`

### A snapshot of a mostly empty view checks nothing without `hostSparse`

**Problem:** the references for the empty states built on `ContentUnavailableView` (Radio, Identify Track no-match and error, the Phone Sync pane) looked blank, and it was recorded here that the offscreen host does not capture that view's icon and text. That was wrong. The label was in the image, in white on a transparent background, which a viewer shows as white on white. The real faults were three, and together they let a view with no label at all pass (#641).

**Rule:** host a mostly empty view with `hostSparse(_:size:dark:)` and compare with `.sparseImage`. Never judge a reference by how it looks in a viewer: composite it over black and over white first, or count its opaque pixels. Give every snapshot test an explicit colour scheme, the light one included.

**Why:** (1) a view with no background of its own gives a transparent image; (2) a test that sets no colour scheme follows the appearance of the Mac that runs it, so the "light" Radio reference was the dark one, byte for byte, recorded on a Mac in dark mode; (3) the label of an empty state covers under 2% of the pixels (26,691 of 1,344,000 for Radio), and the suite's usual `precision: 0.98` lets 2% differ. `hostSparse` adds the window background and pins the scheme; `.sparseImage` allows one pixel in a thousand. Proved by changing the Radio title and seeing both tests fail. Many older "light" tests in the suite still set no colour scheme; their views are dense enough that the copy is checked, but their references depend on the recording Mac's appearance.

**Canonical file:** `Modules/UI/Tests/UITests/SnapshotTests/SnapshotHosting.swift`

### There is one FFmpeg, the project's LGPL source build, and never Homebrew's

**Problem:** the project has required an LGPL-only FFmpeg since ADR-002 and ADR-032, and no commit ever built one: the app linked Homebrew's `ffmpeg`, which is a GPLv3 build with libx264 and libx265. Every release from v0.2.0 to 2.19.0 bundled that build, twice (in `Contents/Frameworks` and beside `fpcalc` in `Contents/Resources`), while `NOTICES.md`, the website and the wiki said "LGPL". No script, test or workflow step read the licence of a built or bundled library, so nothing failed for five months.

**Rule:** every build links one FFmpeg, the project's own source build under the LGPL v2.1 or later: Debug, the test suites, all CI workflows and the release. Never Homebrew's `ffmpeg` or `chromaprint`; neither goes back in the `Brewfile`. Never `/opt/homebrew/include` or `/opt/homebrew/lib` in a package manifest or in `project.yml`. Never `--enable-gpl` or `--enable-version3` in the configure line. Never `|| true` after the checksum check, the build or the licence gate. Do not fix a licence mismatch by editing the notice.

**Why:** `make ffmpeg-lgpl` builds the release pinned in `.ffmpeg-source` into `build/ffmpeg-lgpl` and refuses the result unless `libavutil` reports "LGPL version 2.1 or later". `make bundle-fpcalc` builds `fpcalc` from the pinned Chromaprint source against the same FFmpeg, because Homebrew's `chromaprint` depends on Homebrew's `ffmpeg`. Three checks keep it true: `RequiredCodecsTests` asserts the licence of the linked library (and the codec list), `make doctor` fails when the build is missing or not LGPL, and the release workflow runs the licence gate on the exported app after `Scripts/embed-deps.sh` and before the signature check. The shared Homebrew directories are forbidden because they hold Homebrew's FFmpeg when it is installed, and a build that names them takes that library with no error. The original defect survived because a step could not fail, which is why `|| true` is forbidden here.

Two smaller traps from the same work. In a script with `set -o pipefail`, `strings file | grep -q` fails when grep finds its match and closes the pipe early, so a correct library is reported as wrong; read the strings into a variable first and grep the variable. And FFmpeg's `configure` links what it finds on the build machine (libX11, libxcb and SDL2 on a machine that has them) unless `--disable-autodetect` is passed, so two machines build two different libraries.

The decisions, and where the implementation differs from the plan, are in `docs/design-spec/ADR-096-lgpl-ffmpeg-build.md`. Nothing in that ADR or in this entry is legal advice.

**Canonical file:** `Scripts/build-ffmpeg-lgpl.sh` and `Scripts/check-bundle-licence.sh`

### The FFmpeg include flag is carried by five manifests and is load-bearing

**Problem:** a package that depends on `AudioEngine` fails to build with "libavcodec/avcodec.h file not found" while the compiler scans the module `CFFmpeg`, although the package never imports FFmpeg itself.

**Rule:** `AudioEngine`, `Playback`, `Scrobble`, `SyncServer` and `UI` each pass `-Xcc -I<prefix>/include`, where the prefix is the LGPL build (`Context.packageDirectory/../../build/ffmpeg-lgpl`, or `FFMPEG_PREFIX` for command-line builds). Keep all five. A new package that depends on `AudioEngine`, directly or through another package, needs the same lines. Do not replace the flag with `pkgConfig:` on the system library, and do not point it at `/opt/homebrew/include`. If the header is not found although the flag is there, the build is missing: run `make ffmpeg-lgpl`. A git worktree has its own empty `build/` and needs its own run.

**Why:** unsafe flags do not cross package boundaries, and Swift loads the C module `CFFmpeg` in every package that imports `AudioEngine`, so each of them must name the headers. Changing `AudioEngine` to `internal import CFFmpeg` was tried and does not remove the need: Swift still loads the C module in the dependents. pkg-config is not used because Xcode does not pass the shell environment to SwiftPM, so a `PKG_CONFIG_PATH` set in a shell or in CI does not reach a lookup made inside Xcode, and that lookup finds Homebrew's GPL FFmpeg when it is installed. A path in the manifest is the same in Xcode, in `swift build` and in CI. `FFMPEG_PREFIX` is read by the manifests through `Context.environment`, so for the same reason it works on the command line only.

This entry replaces one written on 2026-09-20 (#549), which said the flag (then `-I/opt/homebrew/include`, in four manifests) was not load-bearing. That was true while pkg-config supplied the header path. It stopped being true when ADR-096 removed pkg-config.

**Canonical file:** `Modules/AudioEngine/Package.swift`

### Fresh SwiftPM clones hang because of the git fsmonitor

**Problem:** a build with a new derived-data path, or a Periphery scan, sits at zero CPU forever with every package already cloned.

**Rule:** prefix the spawning command with `GIT_CONFIG_PARAMETERS="'core.fsmonitor=false'"`. If something is already stalled, sample it and look for a git checkout frame in the stack, then kill it and rerun with the prefix. Do not run two Periphery scans at once; they share a derived-data folder and the second waits on the lock.

**Why:** the fsmonitor is enabled globally on this machine. Each fresh clone starts a monitor daemon, and the checkout waits on it and never returns. Builds into the repository's own derived data do not hit it.

**Canonical file:** `Scripts/vital-signs.sh`, which already does this for its release build and scan

### Do not hand-fix String Catalog churn

**Problem:** thousands of lines of reordering in the catalogue after an Xcode build, plus newly extracted keys with no pseudolocale variant, which fails the coverage gate.

**Rule:** run `make pseudolocale`. It re-serialises the catalogue into the committed canonical form and generates the missing variants. Commit the small residue on its own.

**Why:** extraction runs during Xcode builds and serialises in a different order than the committed form.

**Canonical file:** `Modules/UI/Sources/UI/Resources/Localizable.xcstrings`

### There is one help surface, the in-app Help window

**Problem:** help text written where no user can read it. From May to October 2026 the repository carried an Apple Help Book (`HelpBook/Bocan.help`) beside the in-app Help window. The Help menu opened only the window. The book was never registered (`Info.plist` used `NSHelpBook`, which macOS does not read; the real keys are `CFBundleHelpBookFolder` and `CFBundleHelpBookName`) and never indexed (`hiutil ... || true` hid the failure), yet it was bundled, tested for parity, and kept up to date: the Podcasts and Internet Radio help went only into the book. The same audit found that the help described `⌘⇧1` to `⌘⇧9` as "jump straight to" a server; the shortcut exists, but it is bound on the sidebar's disclosure rows (`SourceServerShortcut`), not on a menu item, and it expands or collapses the server's section. A search of the menu sources and `KeyBindings.swift` alone missed it and it was first recorded as unimplemented.

**Rule:** a feature's help topic goes in `HelpContent`, and nowhere else in the app. Do not add a second help surface without code that opens it and a check that macOS registers it. Help strings are catalog keys held in variables, so each needs a `manual` catalog entry, then `make pseudolocale`. Do not document a shortcut the app does not have: the E2E `ShortcutParityTests` checks every shortcut token in the help sources against the menu manifest. A shortcut that a view binds, not a menu, goes in `MenuManifest.viewBoundShortcuts` with a pointer to the code; before you call a shortcut missing, search for `.keyboardShortcut(` in all of `Modules/UI`, not only in the menu sources. The test is not in `make test` or CI, so run it by hand after editing help text (`xcodebuild ... -only-testing:BocanUITests/ShortcutParityTests test`; it does not launch the app).

**Why:** two hand-maintained copies drift, and a copy nothing opens gets no reader to notice. A parity test between two copies proves they agree, not that either is reachable or true.

**Canonical file:** `Modules/UI/Sources/UI/Help/HelpContent.swift` and `HelpShortcuts.swift`; the guards are `Modules/UI/Tests/UITests/ViewModelTests/HelpContentTests.swift` and `UITests/Menus/ShortcutParityTests.swift`

### Capturing a usable performance trace

**Problem:** a trace that contains none of the app's own signpost spans.

**Rule:** arm a system-wide recording first, then launch the app with `open`. Do not use the launcher's own launch flag. Build without the thread sanitizer for real numbers. Emit signposts to the points-of-interest log, not a custom category.

**Why:** launching through the trace tool makes AppKit relaunch into a second process, and only the first is signpost-enabled, so the real worker's spans are never captured. The scheme has the thread sanitizer on, which roughly doubles timings, and an incremental build will not relink off the cached sanitizer runtime. A custom signpost category is not enabled by the default recording configuration, so intervals silently do nothing.

An all-process save can spin for ten minutes and never finish. To verify a single post-launch interaction, attach to the running process instead: the trace is small and saves in seconds. Any `@AppStorage` key can be passed as a launch argument, which is how a specific surface gets put on screen before recording.

**Canonical file:** `Modules/Observability/Sources/Observability/Telemetry.swift`

### Verify a push by refs, never by grepping its output

**Problem:** a retry loop reports success while the mirror sits on an orphaned commit. Or a rebase reports success and a local commit is gone.

**Rule:** compare `git ls-remote <url> refs/heads/main` against the local tip. After any `git pull --rebase`, check the log for your commit before pushing; if it is missing it is still in the reflog and can be cherry-picked. Prefer fetch plus an explicit rebase onto the remote branch.

**Why:** grepping for a success pattern also matches the rejection line, which contains the same branch mapping. A "successful" rebase is not proof the commits survived; a fork-point misfire can check out the new upstream head and never replay local work, leaving a clean-looking tree.

**Canonical file:** not code; `git ls-remote`, `git reflog`

### `origin` is GitHub only; the mirrors are a separate remote

**Problem:** a fresh clone silently loses the mirrors, because this is local git configuration.

**Rule:** the mirrors live on a second remote with two push URLs, pushed by hand. When restoring it, add the fetch URL explicitly as a push URL too.

**Why:** the moment any push URL is added to a remote, git stops using the fetch URL for pushes, so the mirror that is also the fetch URL gets silently skipped. Verify with `git remote -v`: the backup remote should show one fetch line and two push lines.

**Canonical file:** not code; `git remote -v`

### Repeat the closing keyword for every issue a PR closes

**Problem:** a merged PR closes only the first issue in its list.

**Rule:** write `Closes #1. Closes #2.` and not `Closes #1, #2`. After merging a PR that closes several issues, check that they actually closed.

**Why:** the keyword applies only to the reference immediately after it. The usual safety net, a closing line in each branch commit, does not exist here because the repository squash merges and the branch commits disappear. This repository's audit pattern produces one issue per module landed by a single PR, so the shape recurs.

**Canonical file:** not code; see the git history of PR #500

### When a tool moves, move the pin forward

**Problem:** a Homebrew update breaks a gate.

**Rule:** bump the pin to the installed version on a chore branch, fix every new violation properly rather than with disable comments, and run the full gates. Do not install or pin an older version to get a green gate.

**Why:** the project is kept working against current tooling, deliberately. A relinked FFmpeg additionally leaves stale build manifests naming the removed directory, which a scheme clean fixes, and a major bump also needs the bundled helper rebuilt.

**Canonical file:** `.swiftlint-version`, `.swiftformat-version`

---

## Decisions not to revisit

### Follow-the-playhead track centring

Built in full, tried, and rejected on 2026-08-31: "Now that I've tried it, I don't like it." The behaviour felt wrong in practice; this is not a bug report about the implementation. Do not re-suggest auto-scrolling or centring the tracks list when playback advances.

### The locked-looking spectrum bars on internet radio

Observed and explicitly accepted on 2026-05-27. The top few bars sit at the same level because low-bitrate streams low-pass well below Nyquist, so those FFT bins all land in the near-zero floor. That is an honest spectrogram of a band-limited signal, not a bug. If a softening is ever wanted, it will be asked for.

### The data-protection keychain

Tried in June 2026 and reverted. See the keychain entry above for what stays true.

### A `NavigationStack` in the detail column

See the content navigation entry above. The destination-history model is deliberate.

### Isolating E2E runs from the developer's debug preferences

E2E launches use the debug bundle ID, so they read the developer's saved debug preferences (DSP state, view modes, table columns, window frames). Closed as not a real problem on 2026-10-01 (#587). Do not propose snapshot and restore, a domain wipe or a broad reset list. If one saved key demonstrably breaks a journey, add that key to the reset list in `App/E2ESeeder.swift`.

### "Never phones home" stays, and the update check does not count

The website says "Bòcan never phones home" (`website/src/_data/features.json`, `website/src/index.njk`). The app checks for updates once a day by fetching the appcast, and the privacy page says so. The maintainer decided on 2026-10-01 that an update check is not phoning home: the phrase means telemetry and licence checks, and the app does neither. Do not flag the wording as a contradiction or soften it.

### The Android companion's stack

Settled in the sibling repository and not to be relitigated: Kotlin with Compose, Media3 with the FFmpeg decoder extension, Room, manual dependency injection. Sync is strictly one way, Mac to phone, over the LAN. The phone edits nothing. The wire contract in that repository is normative for both sides; the Mac half is specified in `docs/design-spec/ADR-060-phone-sync.md` and the ADRs that follow it.
