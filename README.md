<p align="center">
  <img src="website/src/assets/img/favicon.svg" width="160" alt="The Bòcan icon: a wee spirit with a guitar under the moon">
</p>

# Bòcan Music

[![PR checks](https://github.com/bocan/bocan-music/actions/workflows/pr.yml/badge.svg)](https://github.com/bocan/bocan-music/actions/workflows/pr.yml)
[![GitHub release](https://img.shields.io/github/v/release/bocan/bocan-music?color=4BC51D)](https://github.com/bocan/bocan-music/releases)
[![License: Apache 2.0](https://img.shields.io/badge/License-Apache%202.0-blue.svg)](LICENSE)

![macOS 15+](https://img.shields.io/badge/macOS-15%2B-blue)
![Xcode 27](https://img.shields.io/badge/Xcode-27-1575F9)
[![Swift 6](https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white)](https://swift.org)



**The music player macOS deserves.** No Electron. No Catalyst. No subscription. No cloud. Just your music, played beautifully.

![Bòcan Demo](assets/demo.gif)

---

## Why Bòcan?

Most Mac music players are either abandoned, Electron-wrapped, or stripped-down streaming clients that barely tolerate local files. Bòcan is the answer to all three: a **native Swift 6 app** built entirely around owning and enjoying your own library, the way iTunes used to be before it became a content storefront.

### 🔊 It sounds better

- **True gapless playback** with nanosecond `AVAudioTime` anchoring. Classical transitions, live albums, and DJ mixes play as the artist intended, with zero silence and zero clicks.
- **10-band graphic EQ**, bass boost, stereo expander, binaural crossfeed, and a **peak limiter**, a full DSP chain between your files and your ears.
- **ReplayGain** applied at playback time; analyses missing tags in the background using EBU R128 loudness. The analyser decodes through the same route as playback, so the FFmpeg-only formats (Ogg Vorbis, Opus, WavPack, Monkey's Audio, DSD, Matroska, TrueHD) get a value too, and a surround mix is measured from the stereo fold that actually plays.
- **Crossfade** of up to 10 s that overlaps songs, the next one fading in while the current one fades out (albums can stay gapless), **playback speed** (0.5×–2.0×) with pitch correction, and a **sleep timer** that fades gracefully rather than cutting mid-note.

### 📻 It plays everything

- Everything AVFoundation handles natively: **FLAC, ALAC, AAC, MP3, WAV, AIFF, M4A**.
- The awkward ones too, via an integrated FFmpeg bridge: **Ogg Vorbis, Opus, APE (Monkey's Audio), WavPack, DSD, DTS, Dolby Digital and Dolby Digital Plus (AC-3, E-AC-3), and Matroska with whatever is inside it, TrueHD included**. No plug-ins, no extra installs. A file in an MP4 container that the system decoder opens but cannot play, such as Opus in MP4, falls back to the same bridge rather than stopping.
- **Surround mixes play folded to stereo.** A 5.1 file in ALAC, AAC, FLAC, Dolby Digital Plus, TrueHD or Matroska plays with every channel audible in the stereo fold, through the same mixer whichever engine decoded it. Dolby Atmos objects are not rendered; the bed plays as stereo.
- **CUE sheets as chapter markers.** A single-file album rip keeps its track list: Previous and Next jump between cue points, the progress bar shows a tick at each boundary, and the player bar names the current cue's title and performer. Sheets attach automatically during scans, and a Markers tab in Get Info lists every cue point.
- **The play bar says what it is playing.** A row of small coloured boxes under the title gives the codec, bitrate, sample rate, bit depth and channel layout of the current song, each with hover text explaining what the fact means. The codec comes from the open decoder rather than the file extension, so an `.m4a` reads AAC, ALAC or E-AC-3 as appropriate. Streams, podcasts and radio show what their source reports; the row keeps whichever boxes fit when the window is narrow.

### 📚 It respects your library

- **Folder-based, non-destructive.** Point it at your music directory and it indexes without touching a single file.
- **Live FSEvents watcher** picks up new or changed files automatically; a file is re-read only when its modification time or size changes, so a rescan does not make duplicates.
- **A moved library keeps its history**: remove the old folder, add the new one, and each file is recognised in its new place, so ratings, play counts, playlists and listening history stay with it.
- **AcoustID fingerprinting** against MusicBrainz. Identify any track, preview every proposed tag change side-by-side with what you have now, tick the fields you want to update, and apply. Pick the exact release you own (original pressing, reissue, territory variant) from everything MusicBrainz knows, and optionally write the deep identifiers too: ISRC, track totals, and Picard-compatible MusicBrainz IDs.
- **Deep Dive** (off by default; Settings > Library). Get Info on an artist (new: right-click any artist), an album or a track gains a Deep Dive tab: a concise report from MusicBrainz and Wikipedia with the artist's bio, current and past members with their years and instruments, a discography by year with the albums you own ticked, and external links; for an album the pressing's label, catalogue number, format, country, barcode, track count against what you own, and the artist's other releases from around the same time; for a track the recording's writers, ISRC, first release, every release it appears on, and its AcoustID. Reports are cached on disk for a week and shown stale when offline; an artist without a MusicBrainz id in its tags is matched by name and flagged as a guess. When the tags carry no artist id, the report is matched by name and one click stores that match, which any later tagged id replaces. If MusicBrainz asks us to slow down, the report retries three times before giving up. While the one-off artist lookup pass runs (one request every 1.5 s, so an hour or more for a big library), a line in the scan banner area shows how far it has got. Nothing is sent to MusicBrainz or Wikipedia until you turn it on; the Deep Dive tabs explain the feature and link to the setting until then.
- **In-app tag editor** with multi-track batch editing, embedded cover-art drag-and-drop, and undo. Artwork comes in as JPEG, PNG, HEIC, or AVIF, and scans automatically pick up sidecar art (cover.jpg, folder.png, and friends) sitting next to the music. Right-click an album's cover in Albums or on the album's page and choose Show Original Cover to open it at full size.
- **Exclude from Shuffle** as a first-class flag: set it from the track list's checkbox column, the right-click menu, or the tag editor, and rain sounds, comedy skits, and hour-long DJ mixes stop ambushing your shuffle. Smart Playlists can filter on it too.

### 🎨 It's a pleasure to use

- **Customisable sidebar**: right-click any section header (Local Library, Sources, Recents, Queue, or Playlists) to hide it or restore hidden sections, or toggle each section under **Settings > Appearance**.
- **Up Next side pane**: open the playback queue in the right-hand side pane beside your library from the toolbar button (alongside Lyrics and the Visualizer), or turn on **Show Up Next in side pane** under **Settings > Appearance** to move Up Next out of the sidebar.
- **Three-pane browser**: Albums grid, Tracks list, Artists view, Recently Added, and a History page under Recents that lists every play you have made, one line each, newest first, with your matched Last.fm listens alongside if you have imported them. The Artists, Genres, and Composers views each flip between a plain list and a grid of cover-art cards (a 2x2 mosaic of that collection's albums), and the choice is remembered per section and mirrored in the View menu. Open a genre or composer and you can browse it as songs or as a grid of its albums, and Recently Added can show its albums too, newest addition first. Sort the Albums, Artists, Genres, Composers, and Podcasts lists the way you think (by name, count, year, unplayed episodes, and more), and your choice is remembered across launches. The Artists view can also filter down to album artists only, so one-song guest credits and "feat." appearances stop crowding the list; the funnel icon fills whenever the filter is active, and the choice sticks across launches. Double-click any album cover (Albums grid, a genre or composer's albums, an artist page) to play it on the spot; a single click still opens its track list. And just start typing over any view: the first letter jumps straight into the search box and the query builds from there (`⌘F` focuses it too). Search filters every view it's visible in: Songs, Albums, and Artists, but also Genres, Composers, Radio stations, and Podcasts, right down to the Continue Listening rail and a show's episode list. It understands release years too: type `1984` over the album gallery and it filters to that year's releases, or `2004-06` to narrow to a month when your tags carry full dates, all without touching your sort order. Browse views also remember where you were: scroll halfway down a list, open something, and clicking back returns you to the same spot rather than the top. Compilations stay as one album: files flagged as a compilation group under a single "Various Artists" entry even when the Album Artist tag is empty.
- **Smart Playlists** built from a rule editor, compiled to live SQL and updated automatically as your library changes. Date rules match "in last" or "not in last" N days, months or years, so "Last Played not in last 30 days" digs up what you have not heard lately, never-played songs included. Sort by several keys with priorities (say artist, then track number, then title), and click a column header in the track list to re-sort on the fly.
- **Live playlist sync**: add or remove tracks from a manual playlist while it is playing and Up Next updates immediately. Sequential mode keeps your position and reorders around it; shuffle mode drops removed tracks and slots new ones in.
- **Sortable playlists**: click a column header to sort a playlist for browsing. Your hand-arranged order is kept underneath, and a "Playlist Order" button returns to it (drag-to-reorder pauses while a column sort is active, so the saved order is never scrambled).
- **Import / export** M3U, PLS, and XSPF playlists, with fuzzy track matching on import.
- **Real-time visualisers**: spectrum bars, oscilloscope, Halo (a breathing spectrum ring with beat ripples), Cascade (a scrolling spectrogram waterfall), Starfield (a frequency-coloured warp field that stretches into streaks on the beat), and Nebula (a luminous gas cloud whose churn, drifting wisps, and pressure waves all follow the music), dockable or full-screen with `⌘⇧F`. All six are GPU-rendered with Metal, which moves the drawing off the CPU and onto per-pixel shaders: they stay smooth at full-screen and native Retina resolution, and can sustain effects a CPU renderer could not (Nebula's churning gas is a live shader simulation, not a looping texture). They ship with six colour palettes, including a music-steered Drift and a magnitude-to-heat Thermal ramp. Hover any visualizer to switch the mode or palette in place with the on-screen steppers.
- **Navigate like a browser**: toolbar back/forward chevrons, `⌘[` and `⌘]`, the thumb buttons on a multi-button mouse, and Esc to climb out of any drill-down all walk your browse history. Coming back restores what you left: your scroll position *and* your search filter, so typing "ulr" over the album grid, opening an album, and backing out lands you on the still-filtered grid with the text intact. And when there's nothing left to climb out of, Esc clears an active search filter, wherever keyboard focus happens to be. Clearing a search, by Esc, backspace, or the field's clear button, puts the gallery back exactly where you were when you started typing, not at the top.
- **Mini Player** in four layouts (Strip, Compact, Square, Visualizer) with always-on-top mode.
- **Immersive Mode (experimental)**: `⌘⇧I`, or the three-column toolbar button, opens a full-screen window with nothing but the music on it: the oscilloscope edge to edge in the Drift palette, and three cards over it for the artwork and player controls, the next ten songs in the queue, and synced lyrics. Esc brings you back. Experimental because the full-window visualizer costs more than the side pane; it may change shape or go if it proves too heavy.
- **Mac-native feel**: gentle trackpad haptics when you love, rate, seek, or release the volume slider, and a soft window cross-fade when swapping between the Mini Player and the main window. The system Now Playing controls (Control Center and the media-key overlay) show the current track with its album artwork. Respects Reduce Motion and the system trackpad haptics setting.
- **Discord Rich Presence** (Settings > General > Discord, off by default). Shows the current track, artist, album, playback state, and album art on your Discord profile through the local Discord desktop app. With Show album art on, Bòcan sends artist, album, and title to MusicBrainz, Cover Art Archive, and iTunes Search for a cover URL; leave it off to keep status updates local.
- **[Last.fm](https://www.last.fm), [ListenBrainz](https://listenbrainz.org), and [Rocksky](https://rocksky.app/)** scrobbling, offline-resilient with Keychain auth and a dead-letter queue. Loving a track loves it on every connected account.
- **Subsonic / Navidrome / Airsonic** servers as first-class sources alongside your local library. Federated search across every server that opts in, per-server status dots, offline banners with one-tap retry, `⌘⇧1`–`⌘⇧9` to expand or collapse a server in the sidebar, and drag a streamed song straight into Up Next.
- **[Jellyfin](https://jellyfin.org)** servers too, side by side with your Subsonic ones. Sign in with a password or Quick Connect (Bòcan keeps only a sign-in token in your Keychain), browse Songs, Albums, Artists, Genres, Playlists, Starred, Random, Recently Added and Most Played, search every Jellyfin server at once, and play the original file or ask the server for MP3, Opus, AAC or FLAC with an optional bitrate cap. Stars become Jellyfin favourites, and finished plays reach the server's play counts as well as your scrobbling services.
- **Podcasts** - subscribe by URL or search across Podcast Index and Apple iTunes; RSS and Atom feeds; per-episode resume; download episodes, or mark them played or unplayed, one at a time or as a selection, plus optional per-show auto-download of new episodes; show notes (with safe HTML rendering) reachable from the player bar; Podcasting 2.0 chapters (jump-to and read), transcripts, host/guest credits (`podcast:person`), and recommended-show shelves (`podcast:podroll`); variable speed and skip intervals. A compact **Continue Listening** rail tops the Podcasts view with every episode you've started but not finished, across all your shows; one click resumes right where you left off. A **Shows | Downloaded** switch in the Podcasts toolbar lists every downloaded episode from all your shows in one place, filtered to one show or grouped by show, sorted by any column; **Play All** queues every unfinished one in that order, and Play Next and Add to Queue put any episode or selection into Up Next, from this list or a show's own.
- **Internet radio** - a first-class station catalog in the sidebar. Add stations by hand, paste a `.pls`/`.m3u` playlist URL into Add Station's "Stream or Playlist URL" field and every stream inside it is offered as a station, or import/drop a playlist file and its stream URLs become stations instead of missing tracks. While a station plays, the ICY now-playing title takes the player's title line (the station moves to the artist line, and the system Now Playing widget follows), and the player's info button opens the station sheet with the live stream facts: container, codec and profile (LC vs HE-AAC), sample rate, channels, claimed bitrate, and whether the station sends titles at all. Those facts, plus the station's own name, genre, and homepage from its ICY headers, are remembered per station so the info sheet works offline too. Live streams play through the FFmpeg decoder with automatic reconnect, the scrubber stays honest about live audio having no timeline, and station idents never pollute your scrobbles or play history.
- **Library Summary** : open **Tools -> Library Summary** (`⌘⇧Y`) for six tabs of answers about your collection, all computed locally from data the app already keeps:
  - **Basic Info** : the totals at a glance: songs, albums, artists, album artists, and the full playback duration in days, hours, minutes, and seconds.
  - **Library Hygiene** : the problems worth fixing: track-number gaps (you have 1, 2, 3, 5, 6), albums exploded into one-track shards by inconsistent tags, implausible or contradictory years, albums missing artwork, year, or MusicBrainz IDs, and tracks whose files vanished from disk. Every offender is one click from its album with the guilty song selected.
  - **Audio Quality** : codec, sample-rate, bit-depth, and bitrate distributions; the lossless-to-lossy split by song count and by gigabytes (they tell different stories); mixed-format albums; true-peak clipping; and **Analyse Provenance**, which decodes sample windows from every lossless file, looks for the hard spectral shelf a lossy encoder leaves behind, and files a confidence-weighted **Suspected Transcodes** report ("87% confident · shelf at 16 kHz"). Suspected, never accused: nothing is deleted or retagged, verdicts persist, and new or changed files re-queue automatically.
  - **Collection Shape** : a release-year histogram; ownership versus listening per decade as two aligned strips, because the gap between what you own and what you play is the interesting bit; the one-track guest long tail against your ten-plus-album lifers; the longest and shortest songs and the longest album; and average album length by decade, rising when the CD arrives and falling after.
  - **Listening Behaviour** : import your Last.fm export and years of scrobbles come home, matched to your library by MusicBrainz ID and normalised titles, kept patiently unmatched where the music is gone, and never inflating a local play count. On top of that history: utilisation and a play-count **Gini coefficient** (most people are north of 0.7 and horrified), skip-rate delete candidates with average bail-out points, dormant favourites, the "never got past the singles" abandoned-albums report, an hour-by-weekday listening heatmap on the thermal palette, a discovery-rate chart of new artists per month, and the artists who only exist for you in December.
  - **Podcasts** : the unheard backlog in hours with a projection against your actual listening rate ("about 19 months", or the unflinching "at your current rate: never"); dead feeds with one-click unsubscribe; the downloaded-but-never-played hoard per show with its disk bill; completion rates with the average abandonment point ("62% finished, abandons around 14:03" tells you where the ad break is); episode length creep by year; time-to-listen medians separating news from comfort; and **Reap Now** to delete listened episodes still hoarding disk months later. Both actions are confirmed, and reaping never runs on its own.
- **In-app Log Console** : open **Help -> Log Console** (`⌘⇧L`) to tail every log line since launch, filtered by level or category, with free-text search, live tailing, pause and resume, copy to clipboard, and export to a `.log` file. Diagnose a problem without ever leaving the app.

### 📱 It syncs to your phone

- **Phone Sync** serves your library, read-only, to a paired Android phone over your local network. One way: the Mac is the source, the phone keeps a copy, and nothing is ever written back to your files or your database.
- Turn it on in **Settings > Phone Sync**. The Mac advertises itself on your LAN via Bonjour; there is no cloud relay, no account, and nothing leaves your network.
- **Sync & transcode**: pick a quality for the phone (MP3 320/256 or Opus 192/128) and anything above it is converted before it syncs, so a lossless library fits in a fraction of the phone's storage. Each rung shows a live size estimate for your selection, a progress row follows the preparation, and files at or below the target sync untouched. Converted copies are prepared just ahead of the phone's demand and released once delivered, so the Mac stays lean too; a toggle keeps them for instant re-syncs. Your source files are never modified.
- **Pairing takes seconds.** The Mac shows a six-digit code, you type it on the phone, and the Mac asks for one final "Pair with this phone?" confirmation. The code verifies the connection; trust is only granted when you confirm on the Mac.
- **Sync profiles** decide what travels: everything, or just the playlists you choose, with downloaded podcast episodes optional (show cover art included). A live size estimate shows the total before the phone starts pulling.
- **A "Ready to sync" line** in the same pane counts up while the Mac prepares your library in the background (each track gets a fingerprint the phone uses to verify downloads). On a big library the first pass takes a little while; tracks appear on the phone as they become ready.
- **Locked down by default**: mutual TLS with certificates pinned in both directions. Revoking a phone in Settings blocks it at the TLS layer on its very next connection.
- The companion app is [Bòcan for Android](https://github.com/bocan/bocan-music-android); both sides implement the same open [sync protocol](https://github.com/bocan/bocan-music-android/blob/main/docs/design-spec/sync-protocol.md).

### ♿ It's accessible

I've tried hard to ensure Bòcan is fully navigable without a mouse or a screen:

- **VoiceOver-first track list** : each row announces *"Title, Artist, Album, Duration"* as a single spoken sentence rather than reading every column individually.
- **Live now-playing announcements** : when the track changes, VoiceOver speaks the new track name automatically, without you having to navigate to the transport bar.
- **Full keyboard navigation** with logical focus sections and no focus traps.
- **Dynamic Type** throughout : every label, badge, and table cell scales with your macOS text size setting.
- Album cells, artist rows, and genre chips are grouped with `.combine` so VoiceOver reads them as single logical elements.
- Transport controls carry state via `accessibilityValue` (e.g. *"Shuffle, on, button"*) so you always know what you're toggling.
- EQ band sliders report their gain in the format *"63 Hz EQ band, +3.0 dB"* rather than a raw number.

### 🏗️ It's engineered properly

- **Swift 6 strict concurrency** : `@MainActor` isolation, `Sendable` everywhere it matters, zero data races by design.
- **Twelve clean SPM modules** with no upward imports and their own test suites.
- **80% line-coverage unit testing gate** in CI; the build fails if coverage drops.
- **A full End to End test suite** that drives through the UI, and checks the results against expectations.
- **GRDB 7** with typed repositories, FTS5 full-text search, and `ValueObservation`-based reactive streams. Settings > Advanced can rebuild the search index in place if it ever drifts.
- **One-click support bundles**: Export Diagnostics zips the session log, crash reports, and version info into a single file you can attach to a bug report.
- **XcodeGen** project generation : no hand-edited `.pbxproj` files in the repo.
- **SwiftLint, SwiftFormat, gitleaks, Snyk and Dependabot** on every pull request.
- **Upgradeable via Sparkle**: the app checks for updates automatically, and you can also check manually from the menu bar. The Sparkle feed is signed with a private key; the app verifies it with the public key embedded in the binary. It also displays the release notes for each update, and you can choose to install immediately or later.

---

## On the name

Naming things is hard. I was up from midnight to almost 3 am trying to figure out a name that wasn’t already taken for another app. In the end, I couldn’t find one that was free, so I went with the name I’ve used on the internet since the internet existed.

Bocán (Old Irish) means a young male deer, the root of which is cognate with the Welsh "boc" and the Breton "bok", both meaning "buck".

Bòcan (Scottish Gaelic, roughly *BAW-khan*) is a hobgoblin or a household spirit.

Bòcan curates your music library while you sleep. The short version is that computers don't like `ò`, so the binary, bundle, and repository all use `bocan`:

| Property | Value |
|----------|-------|
| Display name | Bòcan Music |
| Binary / package name | `bocan` |
| Bundle ID | `io.cloudcauldron.bocan` |
| Log subsystem | `io.cloudcauldron.bocan` |
| Minimum macOS | 15.0 (Sequoia) |

---

## What's next

- **File management tools**: move, rename, and organise files directly from the library.
- **Remote control**: iPhone and Android apps to control playback on the Mac; the Mac stays the source.
- **Accessibility**: ongoing work; VoiceOver coverage is good but there's more to do.

Contributions and ideas welcome. Open an issue or a pull request.

---

## Install

**Download the DMG** from [bocan.app/download](https://bocan.app/download) or the [GitHub Releases](https://github.com/bocan/bocan-music/releases) page. Open it, drag Bòcan to Applications, done.

**Verify a download** (optional). Every DMG is signed with a Developer ID and notarized by Apple, and the release workflow also publishes a signed build attestation that ties the exact file to the commit and workflow run that built it. With the [GitHub CLI](https://cli.github.com) installed:

```bash
gh attestation verify Bocan.dmg --repo bocan/bocan-music
```

The command fails if the file was altered or was not built by this repository's release workflow.

**Homebrew**: add the tap once, then install:

```bash
brew tap bocan/bocan
brew install bocan
```

Sparkle keeps the app current automatically. `brew upgrade --greedy bocan` does the same from the terminal if you prefer.

---

## Documentation

The [wiki](https://github.com/bocan/bocan-music/wiki) is the user guide: [Getting Started](https://github.com/bocan/bocan-music/wiki/Getting-Started), the full feature list, keyboard shortcuts, podcasts, internet radio, Subsonic and Jellyfin servers, Phone Sync and [Troubleshooting](https://github.com/bocan/bocan-music/wiki/Troubleshooting). A shorter version is at [bocan.app/docs](https://bocan.app/docs/).

## Building from source

See [DEVELOPMENT.md](DEVELOPMENT.md) for prerequisites, environment setup, the build system, common `make` targets, FFmpeg and fpcalc notes, and contribution guidelines.

## Modules

| Module | Description |
|--------|-------------|
| `Observability` | Structured logging (`AppLogger`), in-process ring buffer (`LogStore`), log console support, telemetry, MetricKit |
| `Persistence` | GRDB schema + migrations, repositories, reactive `ValueObservation` |
| `AudioEngine` | AVFoundation + FFmpeg decoder graph, ring buffer, DSP chain, playback actor |
| `Metadata` | TagLib read/write, cover-art extraction, LRC lyric parser |
| `Acoustics` | Chromaprint fingerprinting, AcoustID + MusicBrainz lookup |
| `Subsonic` | Subsonic / Navidrome / Airsonic client, capability detection, Keychain credentials |
| `Jellyfin` | Jellyfin client over the official Swift SDK, password and Quick Connect sign-in, Keychain token, connection monitor, favourites |
| `Library` | Folder scanner, FSEvents watcher, conflict resolver, cover-art cache |
| `Playback` | Queue, history, shuffle strategies, gapless + crossfade scheduler, MPNowPlaying, sleep timer |
| `Scrobble` | Last.fm / ListenBrainz / Rocksky providers, offline-resilient scrobble queue |
| `Podcasts` | Feed refresh, episode downloads, Podcast Index / iTunes search, Podcasting 2.0 extras |
| `SyncServer` | Phone Sync: pairing, trust store, mutual-TLS HTTP server, manifest + file serving |
| `UI` | SwiftUI views, view models, mini player, settings, theming, snapshot tests |

## Licence

See [LICENSE](LICENSE).

## And Last but Not Least

Much love to the giants whose shoulders I stand on:

- [Christopher Snowhill](https://kode54.net/), maintainer of of the excellent [Cog](https://cog.losno.co/).  The patron saint of native macOS music players and Cog is the direct spiritual ancestor of what I've built here.
- [Fabrice Bellard](https://bellard.org/), creator of [FFmpeg](https://ffmpeg.org/), and QEMU, and TinyCC, and a dozen other earth-shaking projects. The reason Bòcan can play Ogg, Opus, APE, WavPack, and DSD without making users install plugins.
- [Christopher "Monty" Montgomery](https://people.xiph.org/~xiphmont/) and the [Xiph.Org Foundation](https://xiph.org/): Vorbis, FLAC, Opus, Speex. The entire free codec stack on which lossless audio on the open web is built.
- [Peter Pawlowski](https://www.foobar2000.org/), maintainer of [foobar2000](https://www.foobar2000.org/), solo since 2002. Even though no foobar code touches Bòcan, foobar's design DNA (modular DSP, smart playlists, gapless, format breadth) is the spiritual blueprint of every audiophile-flavour music player that has followed.
- [Lukáš Lalinský](https://oxygene.sk/), creator of [Chromaprint](https://acoustid.org/chromaprint) and [AcoustID](https://acoustid.org/). The entire fingerprinting and auto-tagging pipeline in Bòcan exists because of his work. Also a long-time TagLib contributor. A one-person open-source music-metadata hero.
- [Scott Wheeler](https://github.com/wheels/) and the [TagLib](https://taglib.org/) contributors: without TagLib, I'd be reimplementing ID3v2.4 + Vorbis comments + APE tags + MP4 atoms by hand.
- The late [Robert Kaye](https://blog.metabrainz.org/2026/02/24/robert-kaye/) (1970-2026) and the [MetaBrainz Foundation](https://metabrainz.org/): [MusicBrainz](https://musicbrainz.org/), [ListenBrainz](https://listenbrainz.org/), [Cover Art Archive](https://coverartarchive.org/). Bòcan's auto-tagging, lookup, and open scrobbling all sit on this stack.
- [Gwendal Roué](https://github.com/groue), maintainer of [GRDB.swift](https://github.com/groue/GRDB.swift). Quietly one of the best-maintained Swift libraries in existence, solo for over a decade. My entire persistence layer is built on it.
- [Justin Frankel](https://1014.org/), co-creator of [Winamp](https://en.wikipedia.org/wiki/Winamp) (back in his Nullsoft days), later [REAPER](https://www.reaper.fm/), NSIS, gnutella, and most of [Cockos](https://www.cockos.com/). Winamp basically invented the modern desktop music player. Anyone building one stands on this work whether they realise it or not.
- [Jean-Marc Valin](https://jmvalin.dreamwidth.org/), primary author of [Opus](https://opus-codec.org/) (and Speex before that), one of the great open codec achievements of the last twenty years.
- [Yonas Kolb](https://github.com/yonaskolb), creator of [XcodeGen](https://github.com/yonaskolb/XcodeGen). Saved me (and everyone else) from hand-editing `.pbxproj` and weeping in merge conflicts.
- [Nick Lockwood](https://github.com/nicklockwood), author of [SwiftFormat](https://github.com/nicklockwood/SwiftFormat). Keeps my codebase from looking like it was written by seven different people on seven different keyboards.
- [JP Simard](https://github.com/jpsim), creator of [SwiftLint](https://github.com/realm/SwiftLint), the linter that enforces my `.swiftlint.yml` on every commit.
- [Mathieu Dubart](https://github.com/MathieuDubart), builder of [SwiftSonic](https://github.com/MathieuDubart/SwiftSonic) and [Cassette](https://github.com/MathieuDubart/Cassette). Bòcan's entire Subsonic / Navidrome / Airsonic stack rides on SwiftSonic; without it, talking to OpenSubsonic servers would be a hand-rolled mess.
- [Tsiry Sandratraina](https://github.com/tsirysndr), builder of [Rocksky](https://github.com/tsirysndr/rocksky). The third leg of Bòcan's scrobbling stool, alongside Last.fm and ListenBrainz.
- [Nuno Dias](https://github.com/nmdias), creator of [FeedKit](https://github.com/nmdias/FeedKit). Bòcan's entire podcast layer parses RSS, Atom, and the Podcasting 2.0 namespace through FeedKit; without it I'd be hand-rolling feed XML and weeping into my `podcast:person` tags.

