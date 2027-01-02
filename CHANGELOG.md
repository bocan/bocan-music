# Changelog

All notable changes to Bòcan are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [2.27.0](https://github.com/bocan/bocan-music/compare/v2.26.0...v2.27.0) (2027-01-02)

- Just a heads-up: [Bòcan Music for Android](https://play.google.com/store/apps/details?id=io.cloudcauldron.bocan.android) is now available on the Google Play Store!  It is of course absolutely free and open source, and it syncs your music from Bòcan on your Mac to your Android phone or tablet.  I just wanted to be able to listen to my music in the car.  I hope you enjoy it too!

- This release features a LARGE number of features, performance and visual improvements. Many thanks to @Skyblueborb for all the work on this release! They include:

  - You can now show what you are listening to in Discord via Settings, General. Bòcan sends the track, artist, album, and playback state to the local Discord desktop app on your Mac. If you turn on Show album art, Bòcan sends artist, album, and title to MusicBrainz and iTunes Search to find a cover URL.

  - Browsing songs, albums, and streaming libraries now uses much less memory, fixing retained table data when switching views and capping artwork caches.

  - Album covers in the Songs list no longer briefly flash a placeholder icon when you skip to another song, and large libraries keep far more small row thumbnails ready in memory.

  - You can now hide individual sections of the sidebar, such as Local Library, Sources, Recents, Queue, or Playlists. Right-click any section header to hide it or bring hidden sections back, or toggle each section under Settings, Appearance.

  - Scanning your music library, opening the Library Summary, importing playlists, matching Last.fm listening history, and running regular-expression smart playlist rules are all significantly faster.

  - Phone Sync builds your library list and compresses it much faster when syncing large collections.

  - Sorting, filtering, switching between albums and artists, and scanning for duplicate tracks are now much faster on large libraries.

  - You can now open the Up Next queue in the right-hand side pane from a new button in the toolbar, in the same spot as Lyrics and the Visualizer. You can also turn on Show Up Next in side pane under Settings, Appearance to move Up Next out of the sidebar.

  - Refreshed the app interface for macOS Liquid Glass, including translucent song and browse lists, clearer table typography and four-digit years, a floating playback bar, floating Lyrics and Visualizer panels, updated Mini Player and menu bar controls, and translucent headers and banners.

  - Metal visualizers can start faster after first launch on Apple Silicon Macs.

  - Phone sync, artist lookups, podcast chapters, and the log in Diagnostics now use less memory.

  - Playback and audio analysis now use less memory: track changes save only the playback cursor instead of rewriting the whole queue, Now Playing artwork is downsampled once, and analysis reuses its working buffers.

  - Library scans, smart playlists, and large song lists now use much less memory by streaming folders as they go and loading only the track fields needed for each view.

  - Podcast show notes, transcripts, synced lyrics, broken feed dates, and time and date labels across the library and log console now load and format much faster.

  - Shuffling very large queues is now virtually instant, and loudness analysis uses far less memory and finishes over ten times faster with identical results. Crossfades and audio effects also use noticeably less processor time during playback.

  - Closing the Lyrics or Visualizer pane with its close button no longer prevents it from reopening from the toolbar or the View menu. Before, the pane would not open again until playback moved to another song.

  - Long song titles in the Mini Player now stay inside their column instead of overlapping the playback buttons, square Mini Player artwork no longer pushes the controls off the edge of the window, and the visualizer side pane's controls now sit along the bottom clear of the track title.

- And I've been busy too!:

  - Playback is steadier while your Mac is busy. Bòcan prepares the next moment of music on its own, so other work in the app, such as measuring loudness for a batch of songs, can no longer hold it up and cause a short skip. If you still hear a skip, Bòcan now notes it in its log, with what caused it, and the log you export from Settings, Diagnostics carries it. Thanks for reporting this one @go1968.

  - Playing a podcast episode that is still loading no longer turns playback choppy or silent if you click it again, and skipping quickly between episodes or songs keeps playback stable.

  - Returning from an album now keeps your place in the Recently Added, genre, and composer album grids instead of jumping back to the top. Thanks for reporting this one @v0ntr0l.

  - Many chores in keeping dependencies up to date, fixing warnings, and improving the build and test processes.

### For developers

**Added**
- ui: add option to hide sidebar sections ([#760](https://github.com/bocan/bocan-music/pull/760))
- ui: add Up Next side pane and toolbar toggle ([#761](https://github.com/bocan/bocan-music/pull/761))
- ui: refresh interface for macOS Liquid Glass ([#764](https://github.com/bocan/bocan-music/pull/764))
- ui: add local Discord Rich Presence integration ([#765](https://github.com/bocan/bocan-music/pull/765))

**Fixed**
- audio: log playback gaps and keep the refill off shared queues ([#745](https://github.com/bocan/bocan-music/pull/745))
- ui: read and write pane visibility via View AppStorage ([#762](https://github.com/bocan/bocan-music/pull/762))
- ui: prevent Mini Player text, square artwork, and visualizer overlay overlaps ([#763](https://github.com/bocan/bocan-music/pull/763))
- ui: avoid flashing album art placeholder when reloading songs table rows ([#771](https://github.com/bocan/bocan-music/pull/771))
- ui: keep now-playing row title readable when selected ([#790](https://github.com/bocan/bocan-music/pull/790))
- ui: keep album grid scroll position on return ([#791](https://github.com/bocan/bocan-music/pull/791))
- playback: serialize play requests and engine loads ([#792](https://github.com/bocan/bocan-music/pull/792))

**Changed**
- vectorize EBUR128, DSP kernels, and O(N) SmartShuffle ([#766](https://github.com/bocan/bocan-music/pull/766))
- zero-regex parsers and cached formatters ([#767](https://github.com/bocan/bocan-music/pull/767))
- persistence: cache REGEXP, batch import, single-pass stats, and O(N+M) resolver ([#768](https://github.com/bocan/bocan-music/pull/768))
- sync: bulk-load manifest inputs and optimize formatting, gzip, and HTTP parsing ([#769](https://github.com/bocan/bocan-music/pull/769))
- ui: Schwartzian sort, ASCII filter, cached lookups, and arena dedup ([#770](https://github.com/bocan/bocan-music/pull/770))
- persistence: compact Track layout, stream scans, and bound SQLite caches ([#772](https://github.com/bocan/bocan-music/pull/772))
- playback: persist queue cursor separately and stream audio analysis buffers ([#773](https://github.com/bocan/bocan-music/pull/773))
- sync: stream gzip compression and trim service memory ([#774](https://github.com/bocan/bocan-music/pull/774))
- ui: fix table and observer retain cycles, compact row indices, and bound artwork caches ([#775](https://github.com/bocan/bocan-music/pull/775))
- ui: use FP16 half precision and MTLBinaryArchive caching in Metal visualizers ([#776](https://github.com/bocan/bocan-music/pull/776))

## [2.26.0](https://github.com/bocan/bocan-music/compare/v2.25.0...v2.26.0) (2026-11-26)

A happy Thanksgiving to all who celebrate!

- Recently Added can now show albums instead of songs: switch it from Songs to Albums in the toolbar and you get one cover per album you added to in the last 30 days, newest first, whatever year the record came out. Album grids can also sort by date added. Thanks for the idea @v0ntr0l.
- Smart playlist date rules can now say "not in last" a number of days, months or years. A playlist of songs with Last Played not in the last 30 days finds what you have not heard lately, and it includes songs you have never played. Thanks for the idea @patrasco.
- Smart playlist rules on Comment now work. Before, any Comment rule stopped the playlist with a database error. A comment you change in Get Info counts at once, and songs you edited before this update are picked up by the usual check of your library when Bòcan starts. Thanks for reporting this one @patrasco.
- Smart playlist rules on File Format now work. Before, a rule such as File Format is FLAC stopped the playlist with an error about the wrong type of value.
- A Subsonic or Jellyfin server you stop using no longer gets its connection status back a moment later. In rare cases after your Mac woke, or after Bòcan checked a Jellyfin sign-in again, an extra connection check could keep running in the background, and it no longer does.
- You can now drag songs up and down a playlist to change their order, and the new order stays after a restart. Before, the drag did not move them and added copies of them to the end of the playlist instead. Songs dragged onto an open playlist now land where you drop them. Thanks for reporting this one @v0ntr0l.
- When you drag the progress bar to a new spot and let go, it now stays there. Before, it jumped back to the old spot for a moment and then forward again, and while paused it stayed on the old spot until you pressed play. The bar also no longer slides sideways halfway through a song, when the pending scrobbles icon appears beside it. Thanks for reporting this one @v0ntr0l.
- Moving to a new spot in an Ogg, Opus, DSD, WavPack, APE or similar file now starts playback exactly where you asked. Before, it could start up to half a second early, and Opus and DSD files could begin with a short burst of noise.

### For developers

**Added**
- ui: browse Recently Added by album ([#715](https://github.com/bocan/bocan-music/pull/715))
- library: smart playlist "not in last" date rules, and working Comment and File Format rules ([#734](https://github.com/bocan/bocan-music/pull/734))

**Fixed**
- ui: publish Subsonic status only when it changes ([#701](https://github.com/bocan/bocan-music/pull/701))
- ui: speak row status through a table cell for VoiceOver ([#711](https://github.com/bocan/bocan-music/pull/711))
- ui: let a playlist reorder by drag instead of adding copies ([#719](https://github.com/bocan/bocan-music/pull/719))
- ui: stop the progress bar jumping around during a seek ([#721](https://github.com/bocan/bocan-music/pull/721))
- stop a cancelled Subsonic or Jellyfin monitor loop from touching state after its ping ([#722](https://github.com/bocan/bocan-music/pull/722))
- audio: land FFmpeg seeks on the exact sample and honour pre-roll ([#724](https://github.com/bocan/bocan-music/pull/724))
- ui: say when a song is already in the playlist instead of doing nothing ([#725](https://github.com/bocan/bocan-music/pull/725))
- ui: say an empty smart folder has nothing in its window, not to add music ([#726](https://github.com/bocan/bocan-music/pull/726))
- app: run quit work without blocking the main thread ([#730](https://github.com/bocan/bocan-music/pull/730))

**Changed**
- ui: share the text and cover art table cells across the song tables ([#714](https://github.com/bocan/bocan-music/pull/714))
- audio: move DSD to FFmpeg's raw sample format before FFmpeg 10 ([#717](https://github.com/bocan/bocan-music/pull/717))
- ui: one shared progress-bar view for the six scrubbers ([#732](https://github.com/bocan/bocan-music/pull/732))

## [2.25.0](https://github.com/bocan/bocan-music/compare/v2.24.0...v2.25.0) (2026-11-17)

- Bòcan now plays your music from a Jellyfin server, side by side with your local library and any Subsonic servers. Add one under Settings, Sources: sign in with your password or with Quick Connect, and Bòcan keeps only a sign-in token in your Keychain. Each server gets its own sidebar section with Songs, Albums, Artists, Genres, Playlists, Starred, Random, Recently Added and Most Played, and you can search all your Jellyfin servers at once. Play the original files or ask the server for MP3, Opus, AAC or FLAC at a bitrate you choose. A star you set becomes a favourite on the server, and finished plays count there as well as on Last.fm, ListenBrainz and Rocksky.

- Songs streamed from a Subsonic or Jellyfin server now show their bitrate, sample rate and channels in the player bar, not only their format.

- If Bòcan cannot read one song in the Up Next queue it saved when you quit, it now leaves out only that song, not the whole queue.

- Remove Server in the sidebar now removes a Subsonic server. Before, it closed the dialog and left the server in place.

- A Subsonic server's saved password is no longer reported as missing when it is read directly after you save it.

### For developers

**Added**
- jellyfin: add Jellyfin as a streaming source (ADR-097) ([#696](https://github.com/bocan/bocan-music/pull/696))

**Fixed**
- subsonic: read a credential again when the keychain answers not found ([#685](https://github.com/bocan/bocan-music/pull/685))

## [2.24.0](https://github.com/bocan/bocan-music/compare/v2.23.0...v2.24.0) (2026-11-05)

- Loving a track now loves it on [Rocksky](https://rocksky.app/) too, the same way it already did on Last.fm and ListenBrainz. Rocksky finds the track by its MusicBrainz recording ID, so a track without one stays loved in Bòcan only.
- When a love or a now-playing update cannot reach a scrobble service, the log now says it was not sent, instead of promising a retry that never happens. Actual scrobbles are indeed queued for retry.

### For developers

**Added**
- scrobble: send loves to Rocksky ([#678](https://github.com/bocan/bocan-music/pull/678))

**Fixed**
- scrobble: stop love failure logs promising a retry ([#679](https://github.com/bocan/bocan-music/pull/679))

## [2.23.0](https://github.com/bocan/bocan-music/compare/v2.22.1...v2.23.0) (2026-10-18)

- Every podcast episode you have downloaded now has a home of its own. Choose Downloaded in the new switch at the top of the Podcasts page to see them all in one list, from every show. Pick one show, click a column heading to sort by episode, show, date or length, or group them by show, and Play All puts every one you have not finished into Up Next in that order. Right-click any episode, here or on a show's page, to choose Play Next or Add to Queue. Thanks for the idea @GitMyAccount.

- The Podcasts page of Library Summary now shows how many episodes you have downloaded in all, beside the ones you have not started yet. Before, it gave only the unstarted count, so a show's number looked lower than the downloads on its page.

- Clicking a show under the unheard downloads in Library Summary now opens that show's downloads, not the top of its newest episodes, so old downloads are no longer a long scroll away.

### For developers

**Added**
- ui: add a Downloaded view for podcast episodes, and fix the Library Summary download counts ([#659](https://github.com/bocan/bocan-music/pull/659))

## [2.22.1](https://github.com/bocan/bocan-music/compare/v2.22.0...v2.22.1) (2026-10-15)

- Bòcan no longer closes the moment you play a song on macOS 15. The row of small boxes under the title that names the format, bitrate and sample rate stopped the app on that macOS version as soon as a song started. The same kind of stop is now switched off across the whole window, so a screen you have not opened yet cannot close the app that way on macOS 15 either.

### For developers

**Fixed**
- ui: stop the app trapping on macOS 15 when a song plays ([#656](https://github.com/bocan/bocan-music/pull/656))

## [2.22.0](https://github.com/bocan/bocan-music/compare/v2.21.0...v2.22.0) (2026-10-14)

- Removing a folder under Settings → Library now takes its songs out of the library. Before, they stayed behind, so after you moved your music to a new drive and added the new folder, every song appeared twice and no rescan cleared it. If your library already has these doubles, they go away on the next launch. Songs from a folder you removed also no longer come back while the app stays open. Thanks for reporting this one @go1968.

- Moving your music to a new drive or folder no longer costs you your history with it. Remove the old folder under Settings → Library, add the new one, and Bòcan recognises each file in its new place: ratings, play counts, loved songs, playlists and listening history all stay.

- Clicking Add Folder or Add Files again while the dialog is open no longer opens a second dialog beside the first. The one that is open comes to the front. The same goes for every other file dialog in the app: playlist import and export, podcast subscription import and export, playlist cover art, and the log and diagnostics exports.

- Bòcan no longer takes in music from folders you did not add. While a music folder was missing (for example, the app started before its drive was connected), any song that changed elsewhere on that drive could be imported. The same happened to the files beside a song you added by itself. Now only what is inside your folders comes in, and songs that came in this way before are taken out on the next launch.

- A song you added by itself is no longer read again on every launch, and when you delete its file, the song leaves the library.

- A scrobble that the service asked Bòcan to send again later is now sent again at that time. Before, it could wait until you played the next song or the network came back.

### For developers

**Added**
- library: keep history when music moves, and take in only what a source holds ([#648](https://github.com/bocan/bocan-music/pull/648))

**Fixed**
- library: hide a removed folder's tracks, and open one file dialog at a time ([#644](https://github.com/bocan/bocan-music/pull/644))
- podcasts: report a failed play-state action or download start ([#649](https://github.com/bocan/bocan-music/pull/649))

## [2.21.0](https://github.com/bocan/bocan-music/compare/v2.20.0...v2.21.0) (2026-10-06)

- Select several podcast episodes, right-click, and choose "Mark Selected as Played" or "Mark Selected as Unplayed" to change them all at once. Thanks for suggesting this one @GitMyAccount.

### For developers

**Added**
- podcasts: mark a selection of episodes played or unplayed ([#638](https://github.com/bocan/bocan-music/pull/638))

## [2.20.0](https://github.com/bocan/bocan-music/compare/v2.19.0...v2.20.0) (2026-10-02)

We have a wiki now [here](https://github.com/bocan/bocan-music/wiki)

This is mainly a small release to fix a few bugs and add a few things that I felt were missing:

- A podcast no longer stops refreshing because one episode has a date the app cannot read. That episode appears without a date, or with the right day when the date is only written in an unusual way, and the rest of the show updates as normal.

- Right-click an album's cover in Albums, or at the top of the album's page, and choose "Show Original Cover" to open it at full size in Preview. Very large covers are kept at their original resolution for this, even though the app shows a smaller copy.

- Moving from an album with a cover to one without no longer leaves the first album's cover showing at the top of the page.

- VoiceOver and other assistive tools now describe the sleep timer button by what it does and how long is left, instead of the moon icon's own name, "do not disturb".

- With VoiceOver, each sidebar section heading now says its name and whether it is expanded, and offers collapsing and its add buttons (New Playlist, New Smart Playlist, New Folder, Add Source, Add Folder) as actions. Before, the add button in Playlists called itself "Collapse Playlists", and the collapse button could not be reached at all.

- Tracks shorter than 30 seconds are no longer sent to Last.fm, ListenBrainz and the other scrobble services. They still count as plays in your library.

- The download is smaller. The audio libraries inside the app are now built by the project itself, under the LGPL, and the notices that come with the app say exactly which source they are built from.

### For developers

**Added**
- ui: open an album's cover at full size from the Albums grid and the album page ([#599](https://github.com/bocan/bocan-music/pull/599))
- ui: make the in-app Help window the one help surface, and correct it ([#602](https://github.com/bocan/bocan-music/pull/602))
- audio: build FFmpeg and fpcalc from source under the LGPL, for every build ([#626](https://github.com/bocan/bocan-music/pull/626))

**Fixed**
- ui: describe the sleep timer button by its state, not "do not disturb" ([#593](https://github.com/bocan/bocan-music/pull/593))
- ui: give VoiceOver every control in the sidebar section headers ([#598](https://github.com/bocan/bocan-music/pull/598))
- podcasts: keep a feed refreshing when one episode date is unreadable ([#600](https://github.com/bocan/bocan-music/pull/600))
- audio: keep Swift off the real-time thread in the crossfeed and width units ([#601](https://github.com/bocan/bocan-music/pull/601))
- app: correct five defects from the docs-against-code audit ([#618](https://github.com/bocan/bocan-music/pull/618))
- lint: lint every module, and correct the 1983 violations that this exposes ([#623](https://github.com/bocan/bocan-music/pull/623))
- sync: keep the Phone Sync identity when a Keychain read answers late ([#624](https://github.com/bocan/bocan-music/pull/624))
- playback: clear the play history when the queue is cleared ([#625](https://github.com/bocan/bocan-music/pull/625))
- library: match a library root on whole path components, not a bare prefix ([#634](https://github.com/bocan/bocan-music/pull/634))

**Changed**
- library: remove the unreachable iTunes Library.xml reader ([#614](https://github.com/bocan/bocan-music/pull/614))

## [2.19.0](https://github.com/bocan/bocan-music/compare/v2.18.0...v2.19.0) (2026-09-27)

The library scan banner now floats at the bottom of the window instead of pushing the song list down, so the list no longer jumps when the banner goes away. Before, a double-click at that moment could play the song below the one you meant.

ReplayGain analysis now works out album gain as well as track gain, so Album and Auto modes keep an album's quiet and loud songs in proportion instead of levelling each one on its own. If you analysed your library before, "Compute missing ReplayGain values" fills in the album gain from the values you already have, without measuring the songs again.

When one song flows into the next without a gap, the play bar, Now Playing and your listening history now change over at the moment you hear the new song. Before, they moved on almost a second early, while the end of the previous song was still playing.

Crossfade now really crossfades. The next song fades in while the current one fades out, so for a few seconds you hear both, instead of the old fade down to silence and back up again. Songs from the same album still play without a gap while "Keep gapless within albums" is on, and crossfade applies to songs stored on your Mac, so streams and podcasts change over as before. Thanks for reporting this one @aulakhharsh1.

Time Machine, and backup tools that recognise cache folders, now skip the caches Bòcan can rebuild on its own, such as downloaded cover-search thumbnails, podcast show artwork and Phone Sync conversions, which makes backups smaller. Your library, your own cover art, tag backups and downloaded podcast episodes are still backed up as before.

### For developers

**Added**
- app: mark rebuildable cache folders for backup tools ([#577](https://github.com/bocan/bocan-music/pull/577))

**Fixed**
- audio: crossfade overlaps the next song instead of fading through silence ([#572](https://github.com/bocan/bocan-music/pull/572))
- library: never sweep cover art a rescan cannot rebuild ([#578](https://github.com/bocan/bocan-music/pull/578))
- audio: apply ReplayGain at playback, per track in the buffer pump ([#580](https://github.com/bocan/bocan-music/pull/580))
- audio: change track on a gapless boundary when the next one is heard ([#581](https://github.com/bocan/bocan-music/pull/581))
- library: never sweep cover art an album or a track still shows ([#584](https://github.com/bocan/bocan-music/pull/584))
- ui: compute album ReplayGain after a batch analysis ([#585](https://github.com/bocan/bocan-music/pull/585))
- ui: green the E2E suite on macOS 27 and end the UI test deadlock ([#588](https://github.com/bocan/bocan-music/pull/588))

**Changed**
- playback: drop the gapless transition callback nothing called ([#582](https://github.com/bocan/bocan-music/pull/582))

## [2.18.0](https://github.com/bocan/bocan-music/compare/v2.17.1...v2.18.0) (2026-09-23)

The clock beside the progress bar now reads properly on anything over an hour. On a long podcast the last second wrapped onto a line of its own, so the time read as a broken pair of figures instead of one. Thanks for spotting that one @GitMyAccount.

There is a new History view (with dedicated Search) under Recents in the sidebar. It lists every song you have played, one line per play, newest first, with when you played it. Bòcan has stored this record all along; this is the first time you can read it. Expect cheesy year-end "wrap-up" tools in the future.

If you have imported your Last.fm history, the listens that match songs in your library are there too, going back as far as your scrobbles do, and a Source control in the toolbar shows plays recorded here, listens imported from Last.fm, or both.  This is a wild feature as my scrobbles go back 20 years!

A play of a song whose file has since gone missing stays in the list, greyed out, with the actions that need the file left out of its menu. One thing to know: removing a song from your library also removes its plays from the list.

### For developers

**Added**
- ui: History under Recents, every listen of a song you own, with its own search (ADR-094) ([#561](https://github.com/bocan/bocan-music/pull/561))

**Fixed**
- ui: the transport clock reads on one line past an hour ([#564](https://github.com/bocan/bocan-music/pull/564))

## [2.17.1](https://github.com/bocan/bocan-music/compare/v2.17.0...v2.17.1) (2026-09-21)

Right-clicking a song inside an album now always brings up its menu. After you opened an album from the Albums grid, a right-click on one of its songs could do nothing at all until you had clicked a song first, which made it look random.

### For developers

**Fixed**
- ui: right-click in an album opened from the grid raises its menu ([#556](https://github.com/bocan/bocan-music/pull/556))

## [2.17.0](https://github.com/bocan/bocan-music/compare/v2.16.0...v2.17.0) (2026-09-20)

Deleting a song, or removing one from the library, no longer rebuilds the whole songs list. The list keeps your place, so you can work down a long list and delete as you go instead of being thrown back to the top after every one. Removing several songs at once now happens in a single pass rather than one redraw per song, and the songs you did not touch stay selected. If a song cannot be removed, Bòcan now tells you instead of leaving it in the list without a word. An artist's page also keeps up: remove the last song of an album there and the album leaves the page straight away.

Sorting the songs list now sorts all the way down instead of stopping at the column you clicked. Click Artist and each artist's albums stay together with their tracks in order, rather than the songs falling wherever the import happened to leave them. Every column works this way: sort by play count and the songs sharing a count are grouped by artist and album, so a half-played album reads as an album. Your choice is remembered the next time you open Bòcan.

The lyrics items in the Track menu now keep up with what is happening. Clear Lyrics becomes available as soon as lyrics arrive for the song that is playing, and greys out again once you clear them, instead of waiting for the next song. Fetch Lyrics greys out while a fetch is under way, so it cannot be started twice.

Downloading a podcast episode now shows how far it has got. The small download mark beside an episode fills as the file arrives, and hovering over it reads out the percentage, so a long episode on a slow connection no longer just sits there saying it is downloading.

When a scrobbling service is refusing submissions, Bòcan now waits the full backoff before trying again. A timer left over from an earlier wait could end the next one early, so it sometimes retried sooner than intended against a service that had asked it to slow down.

Up Next now marks missing songs reliably. When a song in a restored queue can no longer be found on disk, its row is greyed out. That marking only reached whichever copy of the list happened to be listening first, so the full screen view could disagree with the main window, and after you left Up Next and came back the marking stopped arriving at all until the next restart.

Phone Sync no longer treats finishing a song as a library change. Playing a song used to tell your phone that the library had changed, so the phone fetched the whole list again and found nothing different, and on a Mac preparing smaller copies of your songs that also started a fresh pass over the library. Both now wait for a change the phone can actually see, such as an edit, a rating or a new song. If you sync chosen playlists rather than everything, nothing changes, because a smart playlist can be built on play counts.

Songs from a Subsonic server now download with far less work for your Mac. A large lossless song starts a little sooner, and the download no longer competes with the song that is already playing.

The keyboard shortcut list in Help now includes Immersive Mode. The shortcut worked all along, but the list did not mention it, so the only way to find it was the View menu.

### For developers

**Added**
- ui: sort the songs table by more than one column ([#541](https://github.com/bocan/bocan-music/pull/541))

**Fixed**
- ui: keep the songs list in place when a track is deleted ([#543](https://github.com/bocan/bocan-music/pull/543))
- the seven defects found while auditing the architecture map ([#552](https://github.com/bocan/bocan-music/pull/552))
- e2e: the sidebar-collapse leak, and the drift the E2E run exposed ([#554](https://github.com/bocan/bocan-music/pull/554))

**Changed**
- standards: bring the code and the engineering charter into agreement ([#544](https://github.com/bocan/bocan-music/pull/544))

## [2.16.0](https://github.com/bocan/bocan-music/compare/v2.15.0...v2.16.0) (2026-09-16)

The play bar now says what it is playing. Under the title sits a row of small coloured boxes for the format, the bitrate, the sample rate, the bit depth and the channels of the current song, and hovering over any of them explains what that fact means. Streams and podcasts show what their own source reports. Narrow the window and the row keeps the boxes that fit.

Songs with more than two channels, such as 5.1 mixes in Apple Lossless, AAC, FLAC or Dolby Digital Plus, now play with every channel folded into stereo. Before, such a song at your output's own sample rate stopped with an error, and one at another rate played only the front pair with the surround channels silent. Bòcan does not render Dolby Atmos objects; it plays the mix as stereo.

Songs with more than two channels now get a correct loudness value the next time they are analysed. Bòcan measured the first two channels of the file, which in most surround layouts are not the left and right pair, so a mix carried mostly in the surround channels could measure as near silence and get the wrong volume. It now measures the same stereo fold it plays. Loudness values measured before this release for such songs were wrong; analyse those songs again to replace them.

Dolby Digital and Dolby Digital Plus files with no container, the raw kind that end in .ac3, .eac3 or .ec3, are now found by a library scan and play. They carry no tags, so they are named after the file and show their real length, sample rate and channel count. A song in an MP4 container whose sound the system decoder refuses is now offered to the built-in decoder before Bòcan gives up on it.

The Channels row in Get Info and the track panel now names the layout, such as Stereo, 5.1 or 7.1, instead of showing a bare number. Hovering over it on a surround song says that the mix plays folded to stereo and that Dolby Atmos objects are not rendered.

Surround files that play through the built-in decoder, such as raw Dolby Digital Plus, TrueHD and multichannel Matroska, are now folded to stereo by the same mixer as every other file, so the same mix plays at the same loudness whichever way it was packaged. Loudness analysis now measures that same fold, and it now works for the formats the system cannot open on its own, such as Ogg Vorbis, Opus, WavPack, Monkey's Audio, DSD, Matroska and TrueHD, which could not be analysed before.

A song in an MP4 container that the system decoder opens but cannot actually play, such as Opus in MP4, now plays through the built-in decoder instead of stopping with an error on its first moment.

### For developers

**Added**
- ui: say what is playing, as source badges in the play bar ([#533](https://github.com/bocan/bocan-music/pull/533))
- ui: go to a new playlist on create, and re-centre the play bar title ([#537](https://github.com/bocan/bocan-music/pull/537))

**Fixed**
- audio: fold multichannel files to stereo, with loudness, raw Dolby scanning and channel labels (ADR-091) ([#521](https://github.com/bocan/bocan-music/pull/521))
- audio: one stereo fold for every route, loudness for every format, and the ADR-091 follow-ups ([#532](https://github.com/bocan/bocan-music/pull/532))
- ui: keep the row selected, name a playlist once, and move the count ([#534](https://github.com/bocan/bocan-music/pull/534))

## [2.15.0](https://github.com/bocan/bocan-music/compare/v2.14.1...v2.15.0) (2026-09-13)

A podcast served over plain http from a computer on your home network now keeps refreshing after you subscribe. If one you added earlier stopped updating, add it again by its address: it picks up where it left off, with its episodes and settings.

Adding a podcast whose directory listing gives a plain-http feed address now works when the show is also served securely, which most are. When it is not, the message says the feed is unencrypted-only instead of showing an error number. We don't support plain-http feeds from the internet, but an unencrypted home server is fine.

Saving tags works again when your music lives on an external drive or a network share. Bòcan wrote the new version of a file into a scratch area on the startup disk and then moved it into place, which the system refuses to do between two different drives, so every tag save on such a library failed even though the files were perfectly writable. The new version is now prepared next to the original, on the same drive.

Changing only the cover art no longer rewrites your audio files. Unless you have chosen to embed art into the files, the picture belongs to Bòcan alone, so saving it now touches nothing on disk but Bòcan's own store. Art now saves on albums you cannot write to, such as read-only files or a network drive.

When saving tags or cover art fails, the message now says which file failed and why, such as the file being read-only, instead of an error code.

### For developers

**Added**
- a11y: give every interactive control hover text, and make the audit fail without it ([#516](https://github.com/bocan/bocan-music/pull/516))

**Fixed**
- library: say which file failed and why when a tag or cover-art save fails ([#473](https://github.com/bocan/bocan-music/pull/473))
- podcasts: upgrade plain-http feed URLs to https and surface real error reasons ([#486](https://github.com/bocan/bocan-music/pull/486))
- podcasts: store the feed address that answered, so a plain-http feed on the local network keeps refreshing ([#489](https://github.com/bocan/bocan-music/pull/489))
- errors: report the failures the app was swallowing instead of appearing to succeed ([#499](https://github.com/bocan/bocan-music/pull/499))
- log the failures these modules recovered from silently, and enforce the try? rule ([#500](https://github.com/bocan/bocan-music/pull/500))
- errors: say what went wrong instead of showing a Foundation error code ([#512](https://github.com/bocan/bocan-music/pull/512))
- ui: give the Subsonic song tables an owner for their rows ([#514](https://github.com/bocan/bocan-music/pull/514))
- library: tag saves on external drives, and no rewrite for art-only edits ([#517](https://github.com/bocan/bocan-music/pull/517))

**Changed**
- ui: gate the Subsonic song table's per-row work on a rows version through the shared update plan ([#477](https://github.com/bocan/bocan-music/pull/477))
- ui: stop the tracks view and the root observing the whole lyrics model ([#478](https://github.com/bocan/bocan-music/pull/478))

## [2.14.1](https://github.com/bocan/bocan-music/compare/v2.14.0...v2.14.1) (2026-09-08)

The now-playing display no longer misses a queue change that lands in the first instants after launch while nothing is playing, which could leave it on "Not playing" until the next track change.

Immersive Mode and the visualizer no longer stutter twice a second while a song plays with the full Songs list open. The main window was quietly redrawing every row of the songs table on each playback tick; it now leaves the table alone until something in it actually changes. The table also stopped re-checking every one of its rows whenever anything else in the window updated, such as a synced lyric line changing, so those moments no longer cause a stutter either.

Phone Sync no longer leaves a converted song stuck as pending forever. If the phone lost a song after the Mac had already sent it (for example when Android stopped the app mid-transfer to save battery), the Mac now converts that song again the next time the phone asks for it, instead of answering busy on every sync.

This release pairs with Bòcan Music for Android 0.4.0, which carries the phone side of that fix: the phone now waits while the Mac converts the song again instead of giving up on it until the next sync. Install it from https://github.com/bocan/bocan-music-android/releases/tag/v0.4.0 so both ends match.

### For developers

**Fixed**
- sync: re-encode a released transcode artifact on an urgent request ([#446](https://github.com/bocan/bocan-music/pull/446))
- ui: keep the playback position tick out of the root body and the songs table ([#452](https://github.com/bocan/bocan-music/pull/452))
- ui: subscribe to queue changes before the first reads so a seed cannot fall between them ([#462](https://github.com/bocan/bocan-music/pull/462))

**Changed**
- ui: skip the songs table's per-row walks when its inputs are unchanged ([#457](https://github.com/bocan/bocan-music/pull/457))

## [2.14.0](https://github.com/bocan/bocan-music/compare/v2.13.0...v2.14.0) (2026-09-05)

Experimental: Immersive Mode. Press Shift-Command-I, pick View, Enter Immersive Mode, or click the new three-column button in the toolbar, and Bòcan opens a full-screen window with nothing on it but the music: the oscilloscope running edge to edge in the Drift palette, and three cards over it with the artwork, title and player controls, the next ten songs in your queue (scroll for the rest), and the lyrics, synced where you have them. Esc brings you back. It is marked experimental on purpose: the visualizer behind the cards is heavier than the one in the side pane, and if it turns out to stutter on too many Macs the mode may change shape or be removed in a later update.

Phone Sync conversion no longer takes the whole app down on a file whose sound switches between stereo and mono part way through, which some damaged MP3s do. The converter now adapts mid-file and carries on, so a single odd track cannot stop every sync.

### For developers

**Added**
- ui: Immersive Mode, an experimental full-screen now-playing window (ADR-089) ([#444](https://github.com/bocan/bocan-music/pull/444))

**Fixed**
- audio: rebuild the transcode resampler when a frame's shape changes ([#443](https://github.com/bocan/bocan-music/pull/443))

## [2.13.0](https://github.com/bocan/bocan-music/compare/v2.12.0...v2.13.0) (2026-09-02)

Phone Sync can now shrink your music on the way to the phone. Pick a quality in Settings, from MP3 320 down to Opus 128, and anything bigger is converted before it syncs, so a lossless library fits in a fraction of the space. Each choice shows what your selection would cost the phone in storage, a progress line follows the conversion as it runs ahead of the sync, and your files on the Mac are never touched. Converted copies are made just in time and cleaned up once the phone has them, so the Mac does not fill up either: conversion stays a few gigabytes ahead of the phone, and the progress line says so while the next batch waits. A switch keeps the copies around if you would rather re-sync instantly, and with it on the whole selection converts up front.

### For developers

**Added**
- sync: transcode to MP3/Opus for Phone Sync (ADR-088) ([#437](https://github.com/bocan/bocan-music/pull/437))

## [2.12.0](https://github.com/bocan/bocan-music/compare/v2.11.0...v2.12.0) (2026-08-31)

Deep Dive can now find an album or song on MusicBrainz by name when your files carry no MusicBrainz tags, instead of giving up. A match found this way is labelled in the report, and searches ignore stray spaces around names.

When you agree with a match, one click on Save to Tags writes the MusicBrainz id into the files themselves, with a backup kept, so the match survives rescans and is there for every other tool that reads your tags.

Search now understands release years. Type a year like 1984 over the album gallery and it filters down to the albums released that year, and a fuller date like 2004-06 narrows it to the month, when your files carry full release dates. Your chosen sort order stays exactly as it was.

### For developers

**Added**
- library: save a Deep Dive name match into the file's tags ([#434](https://github.com/bocan/bocan-music/pull/434))
- persistence: album search matches release years and full dates ([#435](https://github.com/bocan/bocan-music/pull/435))

**Fixed**
- ci: stop xcbeautify masking build failures, and build ad-hoc signed on runners ([#429](https://github.com/bocan/bocan-music/pull/429))
- library: Deep Dive searches MusicBrainz by name for albums and tracks without ids ([#433](https://github.com/bocan/bocan-music/pull/433))

## [2.11.0](https://github.com/bocan/bocan-music/compare/v2.10.0...v2.11.0) (2026-08-29)

Deep Dive (off by default)

"Get Info" on any artist, album or song now has a Deep Dive tab: a short, readable report built from MusicBrainz and Wikipedia. For an artist you get a bio, current and past members with their years and instruments, and a full discography with the releases you already own ticked. For an album: label, catalogue number, format, country, release date, barcode, and the artist's other releases from around the same time. For a song: who wrote it, its ISRC, when it was first released, every release it appears on, and a link to its AcoustID. Artists finally have a Get Info of their own (right-click any artist, or press ⌘I on an artist page), with an Info tab alongside the report. Reports are cached on your Mac for a week, so reopening one is instant and they still work offline.

It is deliverately off unless you turn it on, in Settings > Library.

Bòcan promises that, out of the box, the only thing it ever talks to is the update-checking feed, and Deep Dive can't work without asking MusicBrainz and Wikipedia about the music you own. Turning it on sends MusicBrainz identifiers (or an artist's name, for files that carry none) to those two sites, and starts a slow, one-off pass that looks up each artist in your library on MusicBrainz, one request every second and a half, to fill in sort names and "which Nirvana?" disambiguations. A quiet progress line above the library shows how far that has got. My 15000 tracks took about an hour and a half.

The Deep Dive tab explains all this and links to the switch while it's off, and nothing is sent until you flip it. The [privacy page](https://bocan.app/privacy/) has been updated to say exactly that.

If an artist's files carry no MusicBrainz id, Deep Dive matches by name and tells you so; one click keeps that match, and a properly tagged file will override it later. If MusicBrainz asks us to slow down, the report quietly retries three times before giving up.

Your library, tidied underneath

A long audit of the database turned up a lot of information that was being read from your files and then dropped on the floor. It is now kept: artist sort names (so The Beatles file under B), MusicBrainz ids for artists, albums and songs, album release types (album, single, EP, live, compilation), track and disc totals per album, cover-art dimensions and where the art came from, the musical key of a track, podcast guests and credits, and your lyrics sync offset. A full rescan no longer wipes things Bòcan itself worked out, like ReplayGain and skip counts, and a couple of updates will ask for a one-time silent rescan to fill the new fields in. A few columns that nothing ever used have been removed.

Fixes

- Right-click a song and choose Get Info (or Play, Love, Rate…) without selecting it first: it now acts on the song you clicked instead of doing nothing or acting on an old selection.
- Podcast episode artwork now shows in Now Playing.
- Subsonic scrobbles now include the album.
- Podcast subscriptions keep their directory ids across refreshes.

### Added

* **library:** fill artist disambiguation from MusicBrainz in the background ([42c2644](https://github.com/bocan/bocan-music/commit/42c264453646bda90fbbb82ff38af4bda8e3470c)), closes [#401](https://github.com/bocan/bocan-music/issues/401)
* **library:** migrations can request a one-time silent full rescan ([6dd5d96](https://github.com/bocan/bocan-music/commit/6dd5d96264b5425afe06eb693446a140dda6155c)), closes [#425](https://github.com/bocan/bocan-music/issues/425)
* **library:** store the MusicBrainz release type on albums ([eead339](https://github.com/bocan/bocan-music/commit/eead3392d70f1a7ea3ea2de21924b92ba92f52f4)), closes [#403](https://github.com/bocan/bocan-music/issues/403)
* **library:** store track-artist MusicBrainz IDs on tracks and artists ([c0145dd](https://github.com/bocan/bocan-music/commit/c0145dd507f7777050a3abf94269c9b5b170b484)), closes [#399](https://github.com/bocan/bocan-music/issues/399)
* **podcasts:** cache episode artwork on first play and show it in Now Playing ([b4b06a2](https://github.com/bocan/bocan-music/commit/b4b06a2a1e505e14216f0873dd750d967cdc3c65)), closes [#410](https://github.com/bocan/bocan-music/issues/410)
* **tooling:** add make audit-db for data-level schema audits ([52dbfb9](https://github.com/bocan/bocan-music/commit/52dbfb9a577a8728aff74b8e986cd7a3b7177d1a))
* **ui:** album Deep Dive, works and AcoustID on tracks, tab placed after Details ([c5d0118](https://github.com/bocan/bocan-music/commit/c5d0118cc384fec6de152daf261116fccce6d318)), closes [#413](https://github.com/bocan/bocan-music/issues/413)
* **ui:** Deep Dive for artists and tracks, and Get Info for artists ([522f04a](https://github.com/bocan/bocan-music/commit/522f04a366712797655aaca9aaa456186f4e4d42))
* **ui:** Deep Dive retries a rate limit, confirms a guessed artist id, and answers ⌘I on an artist page ([cbcf649](https://github.com/bocan/bocan-music/commit/cbcf649a00bc422778062f6b0d15ee15e1fca70e)), closes [#413](https://github.com/bocan/bocan-music/issues/413)
* **ui:** put Deep Dive behind a setting, off by default ([6bf7c6a](https://github.com/bocan/bocan-music/commit/6bf7c6af603f8f3faa8d4d6cc19722426482fcf7))
* **ui:** show the MusicBrainz artist lookup progress in the scan banner area ([97de309](https://github.com/bocan/bocan-music/commit/97de3096441354b96ad943167cee408a7a158dc5))


### Fixed

* **app:** retain ArtistEnrichmentService so its launch pass actually runs ([7578aa3](https://github.com/bocan/bocan-music/commit/7578aa3f45021b3e025743b94d29ef953678ae70)), closes [#401](https://github.com/bocan/bocan-music/issues/401)
* **library:** keep app-computed and user state across a full rescan ([3aee0fb](https://github.com/bocan/bocan-music/commit/3aee0fb0135b36da68d169dedf1ef2824505a8a3)), closes [#423](https://github.com/bocan/bocan-music/issues/423)
* **library:** pace artist enrichment and back off on 503 instead of parking ([218779b](https://github.com/bocan/bocan-music/commit/218779b1b46444e53ef152ea7632dfdfd519f23a)), closes [#401](https://github.com/bocan/bocan-music/issues/401)
* **library:** record cover-art dimensions, size, and provenance ([3ffa86c](https://github.com/bocan/bocan-music/commit/3ffa86cbbcf3a5e73d561bd19bce09a95af4eaa1)), closes [#417](https://github.com/bocan/bocan-music/issues/417)
* **library:** roll MusicBrainz release IDs up to the album row ([5dd36c6](https://github.com/bocan/bocan-music/commit/5dd36c6360fc7c3c8933c1d024acab5de5ca735b)), closes [#402](https://github.com/bocan/bocan-music/issues/402)
* **library:** roll track and disc totals up to the album row ([dae4e45](https://github.com/bocan/bocan-music/commit/dae4e45866338f340d72d1ad9561723eda99017e)), closes [#404](https://github.com/bocan/bocan-music/issues/404)
* **library:** store artist sort names so 'The Beatles' files under B ([ea5deee](https://github.com/bocan/bocan-music/commit/ea5deeef211c6c771a3f8906144f46449d188ff4)), closes [#400](https://github.com/bocan/bocan-music/issues/400)
* **lyrics:** persist the sync-offset slider per track ([ff4df24](https://github.com/bocan/bocan-music/commit/ff4df245ad10300e1770575a1fb8bb0bbab2afca)), closes [#415](https://github.com/bocan/bocan-music/issues/415)
* **metadata:** prefer a known MusicBrainz release type over junk first values ([0f899a2](https://github.com/bocan/bocan-music/commit/0f899a2d9e757e55329fc443a43ecc2d1a34340f)), closes [#403](https://github.com/bocan/bocan-music/issues/403)
* **metadata:** read a bare KEY Vorbis comment as the musical key ([f0c68ac](https://github.com/bocan/bocan-music/commit/f0c68acd13d092291ea6015c4b16d4a54afd1b90)), closes [#407](https://github.com/bocan/bocan-music/issues/407)
* **metadata:** read bit depth from the container instead of a phantom tag ([001bcf2](https://github.com/bocan/bocan-music/commit/001bcf2692ad299371bfb94127b964ac998bd4ec)), closes [#405](https://github.com/bocan/bocan-music/issues/405)
* **metadata:** unknown release types resolve to nil, and M048 clears stored junk ([ad2904a](https://github.com/bocan/bocan-music/commit/ad2904a22a0bbe6a183c757e012b2c1f6b05ce8b)), closes [#403](https://github.com/bocan/bocan-music/issues/403)
* **playback:** send the album with Subsonic scrobbles ([a815124](https://github.com/bocan/bocan-music/commit/a815124d645e5d5468b590c57c607394c6f68c17)), closes [#408](https://github.com/bocan/bocan-music/issues/408)
* **podcasts:** carry directory IDs through subscribe and keep them across refreshes ([4a15ffd](https://github.com/bocan/bocan-music/commit/4a15ffda43677628f38f20d2030a389b07663aa6)), closes [#409](https://github.com/bocan/bocan-music/issues/409)
* **podcasts:** persist episode-level podcast:person credits ([678ff0a](https://github.com/bocan/bocan-music/commit/678ff0a81557f5b81ca08ab9c001a8b25268972c)), closes [#411](https://github.com/bocan/bocan-music/issues/411)
* **ui:** let NSTableView set clickedRow before the track context menu is built ([cb2bcd9](https://github.com/bocan/bocan-music/commit/cb2bcd9cc3b64450377454ae5b34b210cf6ade7c))
* **ui:** track context menu acts on the right-clicked row when nothing was selected ([9487596](https://github.com/bocan/bocan-music/commit/948759621b68b3b8fcc919dc8df5078e8b733f6c))


### Changed

* **acoustics:** one MusicBrainz client, one shared limiter, artist and Wikipedia endpoints ([a031700](https://github.com/bocan/bocan-music/commit/a031700957fe64ba9fdd3714d1b83ca674137795)), closes [#412](https://github.com/bocan/bocan-music/issues/412)
* **library:** one MusicBrainz lookup per artist MBID, not per artist row ([5c5acfe](https://github.com/bocan/bocan-music/commit/5c5acfebde4407935defec95d9885232985147d6)), closes [#401](https://github.com/bocan/bocan-music/issues/401)
* **library:** skip MBIDs already resolved within an enrichment batch ([b8ec952](https://github.com/bocan/bocan-music/commit/b8ec95220e3bba2e785b45623334bcd4a9987d90)), closes [#401](https://github.com/bocan/bocan-music/issues/401)

## [2.10.0](https://github.com/bocan/bocan-music/compare/v2.9.0...v2.10.0) (2026-08-27)

Search works everywhere now as you'd expect it to. Until now, the search box only did anything in Songs, Albums, and Artists. Type in Genres, Composers, Radio, or Podcasts and it just sat there, dead. Now it filters every view it appears in: genre and composer lists, radio stations (by name or stream address), your podcast shows, the Continue Listening rail, and even the episode list inside a show. If nothing matches, you get a proper "no results" message instead of a mysteriously empty screen.

Escape always does something sensible too. Esc now peels back one layer at a time, wherever your keyboard focus happens to be: inside an album, it steps you back out; on a filtered view, it clears the search. Previously Esc would only clear a search if the search box itself still had focus, which felt broken the moment you clicked anywhere else.

And the rest. Updated docs, a security-scanner bump, and a sad note: in the README.md, we've marked Robert Kaye, founder of MusicBrainz and one of the giants Bòcan stands on, as "the late" in our credits as he passed earlier this year. His work powers the app's tagging, lookup, and scrobbling to this day.

### Added

* **ui:** make the toolbar search filter every browse view ([e171fff](https://github.com/bocan/bocan-music/commit/e171fffebb3a8a32b84fa8dbe6f5cc0da3f73407))
* **ui:** restore the pre-search scroll position when a search clears ([9762dac](https://github.com/bocan/bocan-music/commit/9762dace8462452780c6e635d0292be36784ea3b))


### Fixed

* **tooling:** release-note cleanup no longer strands you on the bot branch ([3da96e4](https://github.com/bocan/bocan-music/commit/3da96e438fda86e555ae674dbd22a274d0e83e0b))

## [2.9.0](https://github.com/bocan/bocan-music/compare/v2.8.0...v2.9.0) (2026-08-22)

Just a small one. The main fix is that history entries now carry the search query that was active alongside the destination. Drilling into a detail page still clears the search (the album page stays clean), but Esc / the mouse back button / the toolbar arrows restore the query the user left behind.

Also, the podcasts home view now has a Continue Listening rail, and the "Rebuild Full-Text Search Index" and "Export Diagnostics" buttons in Settings -> Advanced now work.

### Added

* **podcasts:** context menu on Continue Listening cards ([53f9b5e](https://github.com/bocan/bocan-music/commit/53f9b5e6a82febdee86a6d8e4001912b931101ea))
* **podcasts:** Continue Listening rail on the Podcasts home view ([969348b](https://github.com/bocan/bocan-music/commit/969348b8b01bdc89a9313e11f7ece4a296e489cc))
* **ui:** back/forward restores the search filter left at each view ([2893376](https://github.com/bocan/bocan-music/commit/2893376712973b8daada5ac07a6c1098e43e5fba))
* **ui:** make the Advanced pane's two stub buttons real ([0d65cb1](https://github.com/bocan/bocan-music/commit/0d65cb127a3a083cb889d8c0e29797a4d49f696b))

## [2.8.0](https://github.com/bocan/bocan-music/compare/v2.7.0...v2.8.0) (2026-08-17)

CUE sheets: I've refactored how these work. CUE sheets (files) are a bit of a
legacy thing.  The original idea is that if someone rips an entire CD to a
single file, it can have a CUE sheet that lets you play the individual tracks
within it. In practice, people just use them as playlists because single file
rips are rare these days. So what I've done is this:

- If you manually import a cue file, it treats it as a playlist.
- If you add a queue file into your library tree as a file along with the music
  files, it tries to detect if it's a _true_ cue sheet. If it is indeed a multi
  track file, it creates "markers" in the now playing bar and you can move forward
  and backwards through the tracks like any other.  If it's just a playlist
  pretending to be a cue sheet, it ignores it.
- Added a tab to the Track Info page that shows any real cues.

Internet radio and streaming:

- Fixed Now-playing titles for Ogg Vorbis/Opus stations (#386)
- The TLS saga (#393): FFmpeg 9 turned certificate verification on, which the
  sandbox broke. The proper fix exports the macOS system trust store to a PEM in
  the app container so every stream, HLS included, verifies against real roots.
- Format sniffing for AIFF, Musepack, and TTA magic numbers (#387).

Artwork

- Sidecar cover art (cover.jpg, folder.png and friends) is picked up during
  scans (#388) if there is no embedded art in the tags.
- HEIC and AVIF are accepted in the artwork picker and mime map (#389).

UI and window polish

- The visualizer pane no longer bleeds into the toolbar.
- Tabs have been disabled. They didn't work anyway and much work needs to be
  done to make them useful.
- Back/Forward hover text mentions the bracket shortcuts.
- The Help shortcut tables were corrected and completed with a new Mouse Buttons
  page (including the Logitech notes). Thanks to @go1968 for the assistance in
  testing that! I have one ordered for home.
- Added the Exclude from Shuffle to the Song context menu.

Housekeeping

- Documentation cleanup and standardization across the ADRs.

### Added

* **audio:** now-playing titles for Ogg Vorbis/Opus radio streams ([d85df4c](https://github.com/bocan/bocan-music/commit/d85df4c1b57bb01d820a86e686a59c87afa7840b))
* **e2e:** CUE marker journey and fixture (ADR-087) ([6942ed8](https://github.com/bocan/bocan-music/commit/6942ed8c2b8a99edaa9559d36ded424b94ac082f))
* **library:** attach CUE sheets as in-track markers (ADR-087) ([f957f99](https://github.com/bocan/bocan-music/commit/f957f99df0620effb98e59c1eb26bcb951fae016))
* **library:** pick up external sidecar cover art during scans ([#388](https://github.com/bocan/bocan-music/issues/388)) ([0d78bf2](https://github.com/bocan/bocan-music/commit/0d78bf2fcc3c76669e0b797ad5f793f1025c9390))
* **persistence:** track_markers table, record, and repository (ADR-087) ([adbe3e1](https://github.com/bocan/bocan-music/commit/adbe3e1a35e92fd2ba7407eba19058719579f1a4))
* **playback:** marker-aware transport (ADR-087) ([30c0ec3](https://github.com/bocan/bocan-music/commit/30c0ec35bc8be9b622e5db40917fd4fe7b46f0d9))
* **ui:** marker line and scrubber ticks in the player bar (ADR-087) ([2b2d51c](https://github.com/bocan/bocan-music/commit/2b2d51c08c2c95aee7a7de85c70dbd2413b3176f))
* **ui:** shuffle-exclusion toggle in the track context menu ([10285e1](https://github.com/bocan/bocan-music/commit/10285e1944b2c17500181ae9ae7ae548f34cab0a))
* **ui:** surface CUE markers in Get Info and the track info panel ([cfad7d8](https://github.com/bocan/bocan-music/commit/cfad7d8afa935e63fa9627f47e11b14999ecf445))


### Fixed

* **app:** disable native window tabbing ([855c438](https://github.com/bocan/bocan-music/commit/855c43878c4ab6e67cde6a575599719b93612f0c))
* **app:** strip auto-injected Window-menu items from secondary windows ([322edc8](https://github.com/bocan/bocan-music/commit/322edc8f32bf40ccd4f497e199b4022c20b702af))
* **audio:** compute the CUE segment frame budget in the decoder's rate ([dad305f](https://github.com/bocan/bocan-music/commit/dad305f1f09c1334381f4634f30b2db37effaa14))
* **audio:** disable FFmpeg TLS verification broken by the sandbox ([adbb63a](https://github.com/bocan/bocan-music/commit/adbb63a4e74d2ce70fb8a59621b40ce7063f4955))
* **audio:** read Ogg titles from stream-level metadata ([#386](https://github.com/bocan/bocan-music/issues/386)) ([ba8259a](https://github.com/bocan/bocan-music/commit/ba8259aa657ee282948e1241629d39fe696fd6f8))
* **audio:** sniff AIFF, Musepack, and TTA magics ([#387](https://github.com/bocan/bocan-music/issues/387)) ([7203bec](https://github.com/bocan/bocan-music/commit/7203bec92d213c5d3a51e3c4013190af6ecccd8a))
* **audio:** verify TLS against exported system roots ([#393](https://github.com/bocan/bocan-music/issues/393)) ([c799792](https://github.com/bocan/bocan-music/commit/c7997928b2dccf16ab3f0a2832dfec795ff1a8b5))
* **library:** assign CUE TRACKs to the FILE of their INDEX 01 ([9795c7e](https://github.com/bocan/bocan-music/commit/9795c7efe54cd20f31c772259bfc5187254384c0))
* **library:** materialise CUE PERFORMER and album metadata ([#390](https://github.com/bocan/bocan-music/issues/390)) ([641c781](https://github.com/bocan/bocan-music/commit/641c781034dcca7b60ef83e9476a9637ed274447))
* **library:** mint security-scope bookmarks for CUE audio at import ([#391](https://github.com/bocan/bocan-music/issues/391)) ([75f5e9c](https://github.com/bocan/bocan-music/commit/75f5e9cb9b2149830e8894e107e609d2fea15ff6))
* **library:** probe the last CUE track's real duration instead of storing 0 ([612afeb](https://github.com/bocan/bocan-music/commit/612afeb4df610376faf91848e04fcbebe3550cc3))
* **library:** run the cue pass after a dropped folder's audio imports ([4f58480](https://github.com/bocan/bocan-music/commit/4f58480fd3ffe1c9fa35dac318da53fb07e52aa4))
* **persistence:** delete virtual-row dependents explicitly in M038 ([140559e](https://github.com/bocan/bocan-music/commit/140559e34db5402ec121efda79022150fce18c7a))
* **ui:** accept HEIC/AVIF artwork in the picker and the mime map ([#389](https://github.com/bocan/bocan-music/issues/389)) ([5319369](https://github.com/bocan/bocan-music/commit/5319369d3fbd30bfb2c8860f6d1f4bde0717dcb8))
* **ui:** ask for folder access only when a CUE's audio is truly unreachable ([#391](https://github.com/bocan/bocan-music/issues/391)) ([f8a3c78](https://github.com/bocan/bocan-music/commit/f8a3c78847a54d9de60e63a5ecc648d60525fc90))
* **ui:** drop locale grouping separators from smart playlist integer fields ([8b7a611](https://github.com/bocan/bocan-music/commit/8b7a611b3a7163375e6ca7123d1b83194beea79b))
* **ui:** guard EditMenuRouting against a nil NSApp ([abbd587](https://github.com/bocan/bocan-music/commit/abbd587a6bd68bd4c71194bac004d3cfd6a972ec))
* **ui:** identify the scrobble provider Connect button ([da5699d](https://github.com/bocan/bocan-music/commit/da5699dcf1db435d4fd36b094203cd335ebf7177))
* **ui:** mention .cue in the playlist import sheet copy ([bf792af](https://github.com/bocan/bocan-music/commit/bf792afdea607ecbbd345f12ce091fe728b3f62b))
* **ui:** resolve Sendable capture and QoS inversion diagnostics ([1f8bf77](https://github.com/bocan/bocan-music/commit/1f8bf779d321170510599d9c8d2910581bf88a5c))
* **ui:** show the bracket shortcuts in Back and Forward hover text ([174fec2](https://github.com/bocan/bocan-music/commit/174fec22fd4a31e6b97933ce5420a45bfe578b51))
* **ui:** stop the visualizer pane background bleeding into the toolbar ([91b6986](https://github.com/bocan/bocan-music/commit/91b69868020fd65ffb701d9ea9bcc47c68e002da))

## [2.7.0](https://github.com/bocan/bocan-music/compare/v2.6.2...v2.7.0) (2026-08-15)

The only user-visible change in this release is that now next/previous buttons move forward and backwards through the station lists. Behind the scenes, a lot of work went into making the E2E test suite more robust and comprehensive, including a new loopback fixture server for podcasts and ICY radio streams. The E2E suite now covers almost every surface of the app. In the process of building the E2E coverage, a few minor bugs were found and fixed, including a couple of gaps in queue restoration that could cause playback to stop unexpectedly.

Also, users relying on accessibility features should see a big improvement in the app's accessibility identifiers, which are now complete and consistent across the entire UI. This will make it easier to navigate the app using assistive technologies.

### Added

* **e2e:** add whole-app E2E foundations (phase 28) ([aa513b5](https://github.com/bocan/bocan-music/commit/aa513b567db61ad3bb357666239ea95eba388ab4))
* **e2e:** help-text audit in warning mode (phase 29) ([4f00ca1](https://github.com/bocan/bocan-music/commit/4f00ca1a2ba98c3da25aa968c02c482ac22503f8))
* **e2e:** local-only smoke subset for phase 35, CI scope deferred ([2d8367e](https://github.com/bocan/bocan-music/commit/2d8367eb17444b811d647bb7bac86db37a40b023))
* **e2e:** loopback ICY radio fixture server (phase 34, part 1) ([37be372](https://github.com/bocan/bocan-music/commit/37be3729a1c83428dec5fe669d677ae312d01812))
* **e2e:** loopback podcast fixture server (phase 34, part 2) ([e7a3350](https://github.com/bocan/bocan-music/commit/e7a3350bc0278bb6f3b3cce7a0c98d9d530bddb0))
* **e2e:** menu enablement matrix with a permanent Cmd-A row (phase 30) ([a2c3bf4](https://github.com/bocan/bocan-music/commit/a2c3bf48a133561c47329de97287f605132850e2))
* **e2e:** menu invocation pass (phase 30) ([634e092](https://github.com/bocan/bocan-music/commit/634e09243172d42f207a04e3d95bfce936fdd920))
* **e2e:** menu manifest, structural crawl, shortcut parity (phase 30) ([3f26af3](https://github.com/bocan/bocan-music/commit/3f26af37241b90a775abce4433f722d56c72e30e))
* **e2e:** more surface crawls - Radio, smart playlist, search (phase 31) ([7d0b097](https://github.com/bocan/bocan-music/commit/7d0b09732238ab281eeac5afb7827ab803624b8e))
* **e2e:** podcast journeys against the loopback fixture server (phase 34, part 3) ([be191e2](https://github.com/bocan/bocan-music/commit/be191e2076149e60058fee45c5cba9809733aec1))
* **e2e:** radio add-by-URL journey against the fake ICY server (phase 34) ([22fda4c](https://github.com/bocan/bocan-music/commit/22fda4c1ddc3f170f74e0fc30d5a99585aebc68b))
* **e2e:** radio dial-file import journey (phase 34) ([29f2c57](https://github.com/bocan/bocan-music/commit/29f2c5728e3659d8d76654bdb59d5793291282ad))
* **e2e:** radio playlist-URL indirection journey (phase 34) ([28b859e](https://github.com/bocan/bocan-music/commit/28b859e5f338bb49cfc24966253dfd8e56dd0014))
* **e2e:** radio reconnect journeys (phase 34) ([5538466](https://github.com/bocan/bocan-music/commit/5538466dba92eb92e59066655735d978671623da))
* **e2e:** radio stream-details journey, live and offline (phase 34) ([e521448](https://github.com/bocan/bocan-music/commit/e5214484f554ffa10636bc546e6de44329567f26))
* **e2e:** Recently Added surface crawl (phase 31) ([ea6c5d1](https://github.com/bocan/bocan-music/commit/ea6c5d1442fadf72fedb87f2a4d7af23f46e2633))
* **e2e:** surface crawl foundation (phase 31) ([96852e7](https://github.com/bocan/bocan-music/commit/96852e7dc4494b2bdb4bfb6ad9471f935763287b))
* **e2e:** total accessibility-identifier coverage (phase 29, audit slice) ([a041dc7](https://github.com/bocan/bocan-music/commit/a041dc7fe2dd5b790debd23123002b5a34bb2889))
* **e2e:** visualizer liveness matrix (phase 33) ([9d7db37](https://github.com/bocan/bocan-music/commit/9d7db377c634af716bf3bce09de6f517e642dd9e))
* **e2e:** windows and settings crawl (phase 32) ([564b516](https://github.com/bocan/bocan-music/commit/564b5166bc44598d8cae5af17c7f51693f7a368d))
* **ui:** accessibility identifiers for the radio add and info sheets ([6f8ebf2](https://github.com/bocan/bocan-music/commit/6f8ebf2550f93fe207d32a3dfebdad2608822df5))
* **ui:** next/previous transport buttons skip radio stations, list selection tracks playback ([56f60b2](https://github.com/bocan/bocan-music/commit/56f60b251fa9317b42aa87f58299108cecf312c6))


### Fixed

* **app:** keep menu-bar enablement live, not frozen at body build ([fc2476e](https://github.com/bocan/bocan-music/commit/fc2476edd131b7952011f6418daba7cfa8d4abca))
* **build:** propagate FFmpeg include path to packages that transitively import CFFmpeg ([d2d2cbf](https://github.com/bocan/bocan-music/commit/d2d2cbf12909fb1b08699476d2d36e657e8608e2))
* **e2e:** isolate scrobble credentials from the real keychain in E2E runs ([92f9fe7](https://github.com/bocan/bocan-music/commit/92f9fe7534395d40bb3117a8dc74f1a0c18462ae))
* **library:** full rescan no longer wipes the library ([4c96e02](https://github.com/bocan/bocan-music/commit/4c96e02eb01ff9c2966e4ecd3e0742613a5b4c5f))
* **playback:** close two queue-restore gaps surfaced by the E2E journeys ([937bf6e](https://github.com/bocan/bocan-music/commit/937bf6e0482fe7f7d4d08e3d692cea251f70365b))
* **settings:** centre the Sources empty state ([1fce068](https://github.com/bocan/bocan-music/commit/1fce0681be15857ad04fe57109380782da74d57a))
* **ui:** centre the Duplicate Review empty states ([871acf0](https://github.com/bocan/bocan-music/commit/871acf03ac276e351545ce5e3e98f4031e7391a1))
* **ui:** centre the Phone Sync empty state in its settings card ([7587873](https://github.com/bocan/bocan-music/commit/7587873c4d9f80962d5600ed9c9299532eb82414))
* **ui:** Jump to Current Track works from grids and self-loading views ([99f26d3](https://github.com/bocan/bocan-music/commit/99f26d378b67f57de333d73c503ab2c71c265485))
* **ui:** make sidebar destination rows reachable by accessibility ([48d71c9](https://github.com/bocan/bocan-music/commit/48d71c9fb5f2b36bd1f92a07ab569038435f44b1))
* **ui:** populate the now-playing display from a resting queue ([f492d2d](https://github.com/bocan/bocan-music/commit/f492d2db28cea6a96f0775b8bfc220a78c9da4f0))
* **ui:** stop playback-rate labels rounding away the final digit ([97ca86a](https://github.com/bocan/bocan-music/commit/97ca86a3e88680b0373f359d08fdc6a2614d26a0))
* **ui:** stop redundant UserDefaults writes that crackled playback during navigation ([873b8fe](https://github.com/bocan/bocan-music/commit/873b8fedbd6a375013a1e72b2251292d23be4249))
* **ui:** stop the Contrast Audit view retitling the Settings window ([5bf6e09](https://github.com/bocan/bocan-music/commit/5bf6e09c4ebb189510e47bb3676b13e7e88ce6dc))
* **ui:** stop the mini player wedging or misplacing the next launch ([7406dd1](https://github.com/bocan/bocan-music/commit/7406dd1b697e531cb9cbcd383aed1db87a469266))

## [2.6.2](https://github.com/bocan/bocan-music/compare/v2.6.1...v2.6.2) (2026-08-09)


### Fixed

* **release:** stop doubling the changelog section headings ([f419b35](https://github.com/bocan/bocan-music/commit/f419b35e9e00d4bdeaf1aa0f6ab14fdafe98ab4a))

## [2.6.1](https://github.com/bocan/bocan-music/compare/v2.6.0...v2.6.1) (2026-08-09)

A big one: in-app updates now actually work on macOS 15. A hardcoded value in our release pipeline told Sparkle that every update required macOS 26, so anyone on Sequoia has been quietly informed they were "up to date" since the very first release. That's fixed, both for this release and retroactively for the published feed, so if this update appeared out of nowhere after months of silence: hello, welcome back, you have some catching up to do.

Small polish. While a radio station or podcast plays, the title line in the player is now properly bright instead of dimmed like the subtitle under it. And the website got a cleanup: the front page no longer displays raw arrow codes and HTML where links should be, the feature cards sit in tidy balanced columns, and the screenshot strip lost its stray scrollbar.

Under the hood, a full dependency spring-clean. Every library Bòcan builds on is now at its latest release, including a Sparkle security patch and a major-version move of the cryptography package behind Phone Sync (verified byte-for-byte against the pairing test vectors, so paired phones notice nothing). The third-party notices file now reports true versions and credits three Apache-licensed components it had missed, and a weekly automated check now files an issue the moment any dependency falls behind, so none of this drifts quietly again.


### Fixed

* **release:** appcast minimum system version must match the app's real floor ([feed4d3](https://github.com/bocan/bocan-music/commit/feed4d3f97d075ec2ef1696e52605f4bb7133c74))
* **scripts:** make gen-notices read real pins and cover the Apache packages ([654f2d2](https://github.com/bocan/bocan-music/commit/654f2d288876d6f756428112f812c8c4d3843d8c))
* **ui:** keep the now-playing title at full strength for radio and podcasts ([7a10ded](https://github.com/bocan/bocan-music/commit/7a10dedcb4ed1ecccb7376772c857e80ed27358e))
* **website:** render feature bodies as HTML and tidy the front page ([a4990e8](https://github.com/bocan/bocan-music/commit/a4990e8e992b224fb6be64fccc967502fe1c0512))

## [2.6.0](https://github.com/bocan/bocan-music/compare/v2.5.0...v2.6.0) (2026-08-08)

Internet radio, done properly. There's a new Radio section in the sidebar where you can build your own station list: add a stream by hand, paste a .m3u or .pls playlist link into the Add Station sheet and every station inside gets offered with its name intact, or just drop (or import) a playlist file on Bòcan and its streams become stations instead of "missing tracks". While a station plays, the song title arrives live from the stream and shows in the player and the macOS Now Playing widget, and the player's info button tells you exactly what you're hearing: codec, sample rate, channels, and the bitrate the station claims. Bòcan remembers each station's details, so the info sheet works even offline. Radio never scrobbles, never pretends live audio can rewind, and reconnects by itself if a stream hiccups. There's a starter pack of twelve stations to try. Thanks to @DanaturCode for requesting this one (#376) and pointing out that a playlist full of radio streams deserved better than becoming an empty playlist.

Getting around is quicker. The back and forward side buttons on your mouse should now walk your browsing history, just like a browser. The Escape key backs you out of whatever you've drilled into: an album returns to the artist you opened it from, then to Artists. Esc still does all its old jobs first, so leaving the search box, cancelling a rename, closing sheets, and exiting full screen all work exactly as before (#378).

And one small fix that felt bigger than it was: pressing Cmd+A while typing in the search field now selects your typed text, like every Mac app should, instead of quietly selecting every track in a list you weren't looking at (#379). Both this and the navigation work were suggested by @go1968, so thanks Guy!

### Added

* **audio:** capture stream details and ICY now-playing titles in FFmpegDecoder (phase 27-5) ([bffc1b4](https://github.com/bocan/bocan-music/commit/bffc1b4caddbd59e7bc69d5e8b7e2dbd5c129454))
* **library:** import playlist stream entries as radio stations (phase 27-4) ([1baf399](https://github.com/bocan/bocan-music/commit/1baf399ce35b12eed67655ba5a73adcea9e39b38)), closes [#376](https://github.com/bocan/bocan-music/issues/376)
* **library:** remote playlist resolver for radio station URLs (phase 27-3) ([2892cf9](https://github.com/bocan/bocan-music/commit/2892cf9dd3466b79d4e18fb05638627d0a0f924f))
* **persistence:** add radio station catalog (phase 27-1) ([7e034dd](https://github.com/bocan/bocan-music/commit/7e034dd60697f7ad93d645606d05249b12cd95d9))
* **persistence:** add stream-detail profile columns to radio stations (phase 27-5) ([a8bf227](https://github.com/bocan/bocan-music/commit/a8bf2279d2f1cc346b17faf2eb248228f8977bb4))
* **playback:** forward stream titles and details through QueuePlayer (phase 27-5) ([64e6e3f](https://github.com/bocan/bocan-music/commit/64e6e3f70eec8fa1370c017c1f63be8a65c712e2))
* **ui:** live radio titles and the station stream-details sheet (phase 27-5) ([14e6dce](https://github.com/bocan/bocan-music/commit/14e6dce508a3f9b18a9144ac5e14db9aaa8aa186))
* **ui:** local Radio destination with station catalog (phase 27-3) ([a24df75](https://github.com/bocan/bocan-music/commit/a24df7575b624f19bed7f817918e9310d6ee0685))
* **ui:** mouse back/forward buttons and Esc drill-out navigation ([866ebc4](https://github.com/bocan/bocan-music/commit/866ebc43b94bb8560a9a50f8cff90a23940fd682)), closes [#378](https://github.com/bocan/bocan-music/issues/378)
* **ui:** shared internet radio queue-item factory and play path (phase 27-2) ([82eb7d5](https://github.com/bocan/bocan-music/commit/82eb7d5205d3b2071b1d03183a7b061a749f04ca))


### Fixed

* **audio:** detect ICY title support from evidence, not the consumed icy-metaint header ([a7546b4](https://github.com/bocan/bocan-music/commit/a7546b4acb8092ae24ffd0672457096cba9874be))
* **playback:** never seek a live radio stream on queue restore ([d41044f](https://github.com/bocan/bocan-music/commit/d41044ff4346d671897f4713c958c100a18fb1fb))
* **ui:** advertise playlist URLs in the Add Station sheet ([a027f71](https://github.com/bocan/bocan-music/commit/a027f711096dc4188d17069d2a4bc55b60b8ca8a))
* **ui:** Esc drill-out prefers the artist (or other container) you came from ([11a30b8](https://github.com/bocan/bocan-music/commit/11a30b80a64a769e0aaf09b6e9f3e6a6aef69e2b)), closes [#378](https://github.com/bocan/bocan-music/issues/378)
* **ui:** route Cmd+A to the focused text editor before selecting tracks ([e19b693](https://github.com/bocan/bocan-music/commit/e19b69389b5e08e1914080783db3f00397c55748)), closes [#379](https://github.com/bocan/bocan-music/issues/379)

## [2.5.0](https://github.com/bocan/bocan-music/compare/v2.4.0...v2.5.0) (2026-08-04)

New: Library Summary

Open Tools → Library Summary (⌘⇧Y) for six tabs that tell you the truth about your music collection. Everything is computed on your Mac, from data Bòcan already keeps. Nothing is sent anywhere.

- Basic Info: how many songs, albums, and artists you have, and how many days it would take to play everything once.
- Library Hygiene finds the problems worth fixing: missing track numbers, albums split apart by messy tags, impossible years, missing artwork, and files that have vanished from disk. Click any problem and Bòcan takes you straight to the song.
- Audio Quality shows what your library is made of: formats, sample rates, and your lossless-to-lossy ratio in both songs and gigabytes. It can also analyse your lossless files for fakes: FLACs that were secretly made from MP3s leave a telltale fingerprint in the audio, and Bòcan can spot it. Files are only ever "suspected", and nothing is changed or deleted.
- Collection Shape charts when your music was made against when you actually listen to it, your one-song artists versus your twenty-album favourites, and how album lengths ballooned in the CD era.
- Listening Behaviour can import your Last.fm history, bringing years of listening home and matching it to your library. Then it shows how much of your collection you have actually ever played, which songs you skip more than you finish, the old favourites you have not touched in two years, and a heat map of exactly when in the week you listen.
- Podcasts adds up your unheard backlog in hours and estimates how long it would really take you to clear it, finds subscribed shows that stopped publishing, shows what you download but never play, and includes a Reap button to delete episodes you finished months ago that are still taking up disk space. It always asks first.

Also in this release: fixed a bug where certain FLAC files (ones missing a length header) would fail analysis and could end playback instantly.


### Added

* **audio:** ProvenanceAnalyzer spectral-shelf transcode detection (phase 24-1) ([a78fe26](https://github.com/bocan/bocan-music/commit/a78fe2612e5c5120fbc9e66926a5ceb0144f1c0f))
* **library:** Last.fm listening-history import (phase 25-1) ([40c5d1d](https://github.com/bocan/bocan-music/commit/40c5d1d2fdf2abd005073fbbfc7ff77ee12e0806))
* **persistence:** provenance verdict storage and scanner invalidation (phase 24-2) ([70fbc7f](https://github.com/bocan/bocan-music/commit/70fbc7f7d4e0a2fad8ce3f36956956d3f54e9f2d))
* **persistence:** tiered listen matching from real-export evidence (25-1) ([1c7764f](https://github.com/bocan/bocan-music/commit/1c7764fda8b4ea6820dea63fe60c485fd6203369))
* **ui:** Analyse Provenance batch job in the Tools menu (phase 24-3) ([810ffdd](https://github.com/bocan/bocan-music/commit/810ffdd89cb861b586e6ac247ace793b0eb67bde))
* **ui:** Audio Quality tab with distributions and offenders ([#373](https://github.com/bocan/bocan-music/issues/373)) ([a0669fe](https://github.com/bocan/bocan-music/commit/a0669fe4570dbd1dd05d52dcc8f4e53b64f98d87))
* **ui:** collapsible, navigable hygiene sections; comma-free years ([#373](https://github.com/bocan/bocan-music/issues/373)) ([7e25cbd](https://github.com/bocan/bocan-music/commit/7e25cbd45fdd5fb544a1e42bb9f46112ae0c17c0))
* **ui:** Collection Shape tab with owned-vs-played decades ([#373](https://github.com/bocan/bocan-music/issues/373)) ([dbc02c7](https://github.com/bocan/bocan-music/commit/dbc02c77ca5f869c49bb26e3cbad831e6dc6cf94))
* **ui:** Library Hygiene tab with actionable library problems ([#373](https://github.com/bocan/bocan-music/issues/373)) ([604dbfc](https://github.com/bocan/bocan-music/commit/604dbfc46898c7d33267ae0ccf50338b062b8878))
* **ui:** Library Summary window with whole-library stats ([#373](https://github.com/bocan/bocan-music/issues/373)) ([3a78326](https://github.com/bocan/bocan-music/commit/3a78326f7cd7e4305813294167bc681ea99ebeae))
* **ui:** Listening Behaviour counter analytics (phase 25-2) ([3038412](https://github.com/bocan/bocan-music/commit/3038412ffbfb3df9c78394f20be3a25e4e89edb9))
* **ui:** listening time analytics: heatmap, discovery, seasons (25-3) ([a4cae18](https://github.com/bocan/bocan-music/commit/a4cae189345537c224fcb5417c1ae43152651e2a))
* **ui:** make Analyse Provenance visible and triggerable in place ([6247395](https://github.com/bocan/bocan-music/commit/62473958c4fb0d419328df8eaaed7eff55bf62bc))
* **ui:** podcast behaviour: completion, creep, time-to-listen (26-2) ([84156f0](https://github.com/bocan/bocan-music/commit/84156f07ee3b1a2574cad63d68c4ff935b783f2d))
* **ui:** Podcasts tab: backlog debt, dead feeds, hoards, reapable (26-1) ([ae5884c](https://github.com/bocan/bocan-music/commit/ae5884c221340aa156d89354bd629689406e059b))
* **ui:** Reap Now and dead-feed unsubscribe (26-3): phase 26 complete ([2a2540b](https://github.com/bocan/bocan-music/commit/2a2540b4efa260dec58491fef955682bf0ecbd82))
* **ui:** Suspected Transcodes report in the Audio Quality tab (phase 24-4) ([e1d3b40](https://github.com/bocan/bocan-music/commit/e1d3b40f21b60e481236f96ecb7a8be3d1cf3e52))


### Fixed

* **app:** merge Library Summary into the existing Tools menu ([26c15ac](https://github.com/bocan/bocan-music/commit/26c15acaf4b4dda3e628943422fb9fec1a61ebce))
* **app:** stop the Tools menu appearing twice ([95a4655](https://github.com/bocan/bocan-music/commit/95a465595a9ce71dad60ea0dcfc785b34727ecd1))
* **audio:** decode length-0 FLACs; thermal heatmap; honest failures ([843cdce](https://github.com/bocan/bocan-music/commit/843cdce2e776994fbc8affccc7fe7a019eddacfb))
* **ui:** correct the episodes-and-bytes catalog key; retire stale copy ([2efd49c](https://github.com/bocan/bocan-music/commit/2efd49c7b78cc0e954e80411913def94907ce05d))
* **ui:** restore saved column order in song tables ([7a01984](https://github.com/bocan/bocan-music/commit/7a019846f89442241c55c421196b5b125ed8a491))
* **ui:** summary rows land on the right album and select the song ([11e415f](https://github.com/bocan/bocan-music/commit/11e415f120b83069f821ae51cf3d12a49b2290b3))

## [2.4.0](https://github.com/bocan/bocan-music/compare/v2.3.1...v2.4.0) (2026-07-30)


### Added

* **ui:** double-click an album cover to play it in place ([#369](https://github.com/bocan/bocan-music/issues/369)) ([cb5f892](https://github.com/bocan/bocan-music/commit/cb5f892a29f78e776e049859fd4b183f5bfe5e74))
* **ui:** filter the Artists list to album artists only ([#369](https://github.com/bocan/bocan-music/issues/369)) ([e373f4b](https://github.com/bocan/bocan-music/commit/e373f4b7219a821491c3d56f740a4bb89a22d56b))
* **ui:** type-to-search from any view ([#369](https://github.com/bocan/bocan-music/issues/369)) ([874947d](https://github.com/bocan/bocan-music/commit/874947d5325d78af1958131dc8b8648e7f178bd6))
* **website:** send GNU Terry Pratchett on every page ([5d806af](https://github.com/bocan/bocan-music/commit/5d806affcfbf52190154e22cd42b7021a9667427))


### Fixed

* **playback:** invalidate in-flight artwork loads on podcast updates ([544b1c2](https://github.com/bocan/bocan-music/commit/544b1c2b550b0949182dcc873647812bb9868f12))
* **playback:** show album artwork without Now Playing crashes ([#372](https://github.com/bocan/bocan-music/issues/372)) ([37f68d1](https://github.com/bocan/bocan-music/commit/37f68d17519c84868aecded4f2db701dc75b60b5))
* **ui:** add missing Open artist accessibility-hint catalog key ([ad92d55](https://github.com/bocan/bocan-music/commit/ad92d555074facbb7472c643403c01578be36bb1))
* **ui:** make View-menu List/Grid switch reliably redraw listings ([#363](https://github.com/bocan/bocan-music/issues/363)) ([3c09047](https://github.com/bocan/bocan-music/commit/3c09047f3b0f8608142b63fbcd15e501bdd5296c))


### Changed

* **persistence:** fold fetch-by-id-or-throw into a Database helper ([083de5a](https://github.com/bocan/bocan-music/commit/083de5a980db35925049a143767ecb6a8a773e46))
* **scrobble:** share a ListenBrainz-compatible transport ([889d78d](https://github.com/bocan/bocan-music/commit/889d78db80281117d77cd2c63a99c6f4d1dba034))
* **subsonic:** fold the request wrapper into withClient helpers ([cd7b4fb](https://github.com/bocan/bocan-music/commit/cd7b4fb8f14e7a08d31e1265364aa1b2555e1e7d))
* **ui:** share loadErrorAlert across the Subsonic browse views ([c82de1a](https://github.com/bocan/bocan-music/commit/c82de1a9006403a184c8c94f8779fba1aba4e5fc))
* **ui:** share the alpha-blended Metal pipeline setup ([06fc680](https://github.com/bocan/bocan-music/commit/06fc6808e0357a5c27a86065ff9154c4896c2f1b))

## [2.3.1](https://github.com/bocan/bocan-music/compare/v2.3.0...v2.3.1) (2026-07-19)


### Fixed

* **release:** point the 2.3.0 appcast at the canonical v2.3.0 release ([770871b](https://github.com/bocan/bocan-music/commit/770871b244c8f4302737cab90198f0485f6092c3))
* **release:** point the 2.3.0 appcast entry at the real DMG ([0340175](https://github.com/bocan/bocan-music/commit/03401752bca869ddbed6cb336f9169c7201bff2c))
* **ui:** navigate from artist rows directly ([b7bcb84](https://github.com/bocan/bocan-music/commit/b7bcb84f7ac3593c1c19badb26cbdaa3dee587b2))

## [2.3.0](https://github.com/bocan/bocan-music/compare/v2.2.0...v2.3.0) (2026-07-19)

This one adds a new card-grid view mode to Artists, Genres, and Composers, and adds a new "View" menu to switch between the list and card-grid modes.  The card-grid mode shows album art for each artist, genre, or composer, and lets you browse their details by clicking on the album art.

### Added

* **app:** mirror collection view modes in the View menu ([#363](https://github.com/bocan/bocan-music/issues/363)) ([aa88b52](https://github.com/bocan/bocan-music/commit/aa88b52acb55afae94c428066952b713ac3f3a05))
* **ui:** add card-grid view mode to Artists ([#363](https://github.com/bocan/bocan-music/issues/363)) ([33284bf](https://github.com/bocan/bocan-music/commit/33284bfd7584e5d3fac59f8cbae56f3066fbf76d))
* **ui:** add card-grid view mode to Genres and Composers ([#363](https://github.com/bocan/bocan-music/issues/363)) ([db21e47](https://github.com/bocan/bocan-music/commit/db21e47067d7bb8103f3ae71f3ecd43bb2d602e2))
* **ui:** browse genre and composer destinations by album ([#363](https://github.com/bocan/bocan-music/issues/363)) ([f0a1820](https://github.com/bocan/bocan-music/commit/f0a1820ec548acdd578a1f1a496d57a7a2683a0d))


### Fixed

* **app:** never start the Sparkle updater in debug builds ([7ae9571](https://github.com/bocan/bocan-music/commit/7ae9571506ee15fe42262757612aaf27e0f868ec))


### Changed

* **app:** extract the Tools menu into BocanCommands+Tools.swift ([105d408](https://github.com/bocan/bocan-music/commit/105d40871e977739cdd9c2349296f3613b5c5d1a))
* **ui:** extract the shared collection mode toggles ([#363](https://github.com/bocan/bocan-music/issues/363)) ([742b8db](https://github.com/bocan/bocan-music/commit/742b8db6c70018f521ca49320569d959503eccec))
* **ui:** share the collection list row and sort between Genres and Composers ([f01d13a](https://github.com/bocan/bocan-music/commit/f01d13a9d6789c9026fcffbffd7455d181fc8873))
* **ui:** split GenresComposersView into per-view files ([18c1212](https://github.com/bocan/bocan-music/commit/18c12123857ad281312bf3de7c8c2d0facbb857a))

## [2.2.0](https://github.com/bocan/bocan-music/compare/v2.1.0...v2.2.0) (2026-07-18)

This one's a community release: half of what's below started life as a
sharp-eyed issue or a pull request from users. Thank you both! THIS is why
I make these things open source.

**Smart playlists learned to sort.** The Sort By setting in the rule editor
now actually orders the playlist (it was being quietly thrown away before,
and sorting by Artist or Album could even error out). Better still, sorting
is no longer a single choice: build an ordered list of sort keys with
priorities, like artist, then track number, then title, each ascending or
descending. Track Number is a new sort key, and the column headers in a
smart playlist's track list are now clickable for on-the-fly re-sorting.

**Regular playlists too, without losing your order.** Click any column
header in a manual playlist to browse it sorted. Your hand-arranged order
is kept safe underneath: a Playlist Order button snaps right back to it,
and drag-to-reorder politely pauses while a column sort is active so your
saved order can never be scrambled.

**Compilations stay together.** Thanks to a great report from @lukesutton
(#362): a compilation with no Album Artist tag used to shatter into one
album per track artist. Files flagged as compilations now group under a
single "Various Artists" album, and if your library was already split, it
heals itself automatically on the next scan. No manual cleanup needed.

**Clicking an artist works again.** @0gnev tracked down exactly why
clicking a row in the a view sometimes did nothing (#360) and sent a tidy fix,
regression test included.

**The scrubber stays put when you pause.** Also @0gnev (#361): a quick
play-then-pause could leave the progress bar showing a stale position, or
zero. The paused position is now captured precisely, so playback resumes
exactly where the scrubber says it will.

And a peek ahead: @lukesutton's idea to browse Artists, Genres, and
Composers as album-art card grids (#363) is fully specced and on the list for
2.3.0.

### Added

* **library:** multi-key smart playlist sort with working headers ([3ed00f2](https://github.com/bocan/bocan-music/commit/3ed00f2f93557dc54a41f88f38f4c702fa61e879))
* **ui:** sortable manual playlists with preserved order ([44262f6](https://github.com/bocan/bocan-music/commit/44262f64ae9d341ea41e77f7020fb3159be3beff))


### Fixed

* **library:** group compilations without an album artist ([#362](https://github.com/bocan/bocan-music/issues/362)) ([cfd1ee2](https://github.com/bocan/bocan-music/commit/cfd1ee22b08b2147530775f1445a9d9314e4c846))
* **ui:** restore artist row navigation ([42f42e8](https://github.com/bocan/bocan-music/commit/42f42e81bfd1250cbdc7125fb63fa18d87a2d2f2))
* **ui:** restore artist row navigation ([d3154e8](https://github.com/bocan/bocan-music/commit/d3154e8c3adfee1e0701a805b4bca5168a5f05ce))

## [2.1.0](https://github.com/bocan/bocan-music/compare/v2.0.0...v2.1.0) (2026-07-13)


### Added

* **persistence:** add podcasts.artwork_hash for Phone Sync artwork (22-10 step 1) ([9b7cbfe](https://github.com/bocan/bocan-music/commit/9b7cbfe27d8f9750a2d7aa465c7047a1caadfcfa))
* **podcasts:** hash show artwork at cache time and backfill (22-10 step 2) ([6f62ecd](https://github.com/bocan/bocan-music/commit/6f62ecdb6d497df3eb5f061ea27ff45460a07e68))
* **sync:** advertise podcast artwork hashes in the manifest (22-10 step 3) ([e17b4e0](https://github.com/bocan/bocan-music/commit/e17b4e04d93f7b22b2a6e76602285118d7b53dcc))
* **sync:** serve podcast show art from /v1/artwork (22-10 step 4) ([464b3e8](https://github.com/bocan/bocan-music/commit/464b3e80c2a59316f7638bc138b3b50bd301ebcf))
* **sync:** show library hashing readiness in Phone Sync settings ([7c4b7c0](https://github.com/bocan/bocan-music/commit/7c4b7c0d8f8e408f9f3ae00eefab3b9f0cb63f77))
* **ui:** make the empty Paired Phones state a pairing call to action ([71d35b6](https://github.com/bocan/bocan-music/commit/71d35b6051a7a743dc01e2021550f4bfe4da7c0c))


### Fixed

* **ui:** move Paired Phones above Sync Profile in Phone Sync settings ([a994953](https://github.com/bocan/bocan-music/commit/a9949531899b11ea22611a45ad2de975b4309a99))

## [2.0.0](https://github.com/bocan/bocan-music/compare/v1.17.1...v2.0.0) (2026-07-12)


### ⚠ BREAKING CHANGES

* release v2.0.0

This isn't really breaking changes, but I'm building a free, open source [Android companion](https://github.com/bocan/bocan-music-android) and its pairing and sync protocol requires all track and episode files to have a content hash stored in the database.  This release adds that content hash to all tracks and episodes, and adds a new `sync_meta` table to store the sync manifest generation state.  If you are upgrading from v1.17.1 or earlier, Bòcan will automatically backfill all of your track and episode hashes in the background, and will also create the new `sync_meta` table.

Bòcan music will let you sync some or all of your music to you phone, let you play it in your car via Android Auto, and let you listen to your podcasts on the go.  The sync protocol is end-to-end encrypted, and uses mutual TLS with a self-signed certificate to authenticate the server to the client.  The Mac side generates a pairing code that you enter into the phone, and the Mac then  generates a permanent key that is stored in the Keychain.  The client can then use this permanent key to authenticate to the server without having to enter the pairing code again.

### Added

* **library:** backfill track content hashes in the background ([76793d2](https://github.com/bocan/bocan-music/commit/76793d27a75db9784377ea9014d45b273f8331da))
* **persistence:** add missing-content-hash queries and a single-column hash write ([606a0ce](https://github.com/bocan/bocan-music/commit/606a0ce1326e57bb3b415ea960b736960c2f1efd))
* **persistence:** add Phone Sync tables (M031) and TrustedDevice ([b6d8883](https://github.com/bocan/bocan-music/commit/b6d8883fbf127ef1325f8a1b4ecf73ed45b9c9d4))
* **persistence:** add sync_meta and sync_profile repositories ([62f07ea](https://github.com/bocan/bocan-music/commit/62f07eae25d7758dc81fac699f29f000ace61aa1))
* **podcasts:** store an episode content hash at download time ([b0353b2](https://github.com/bocan/bocan-music/commit/b0353b233b668be81d18a918120708fcd4edfb4b))
* release v2.0.0 ([96448dd](https://github.com/bocan/bocan-music/commit/96448ddebff2dbe4d39be8d804a6c78f3df3167c))
* **sync:** add file serving (track, episode, artwork, lyrics) ([9b925a4](https://github.com/bocan/bocan-music/commit/9b925a4b5cdf97f0201672c3a447fb6d337735dd))
* **sync:** add podcasts to the manifest, the generation observer, and routes ([f936dc1](https://github.com/bocan/bocan-music/commit/f936dc1bc899f5b54a9290ccba3b508504ed2ee8))
* **sync:** add ServerIdentity with a self-signed P-256 TLS certificate ([c13c2c1](https://github.com/bocan/bocan-music/commit/c13c2c1aae00cf924d73349ed3f57f4f76cd5c88))
* **sync:** add SyncServer module with PairingCode and golden vectors ([4cb23ca](https://github.com/bocan/bocan-music/commit/4cb23ca90ebe69287476b00f9564cb16f0df7b4a))
* **sync:** add the HTTP/1.1 parser, router, and connection context ([c4f3967](https://github.com/bocan/bocan-music/commit/c4f396716c3a12961feb9f12937c1a58913f2fe7))
* **sync:** add the manifest DTOs, SyncProfile, and ManifestBuilder core ([e1b7c30](https://github.com/bocan/bocan-music/commit/e1b7c30f9a69a54289bddb4613a7fb5c63ba46b6))
* **sync:** add the mutual-TLS listener, connection driver, and /v1/ping ([c664b3c](https://github.com/bocan/bocan-music/commit/c664b3c1c2c2e862bf041f34ba5cdba84d04f64c))
* **sync:** add the pairing ceremony (server side) ([b24e1cb](https://github.com/bocan/bocan-music/commit/b24e1cbbcb76843f0cc4113c0d3cf38bd07d8bbe))
* **sync:** add the TrustedDevices trust store ([941afeb](https://github.com/bocan/bocan-music/commit/941afebd51b42b6a5a55ddcb52eb0e0ef504494c))
* **sync:** assemble the SyncServer lifecycle with Bonjour advertising and app wiring ([9303bab](https://github.com/bocan/bocan-music/commit/9303babea74b606c65542d71c4395de2e68f4258))
* **sync:** gzip the manifest when the client requests it ([ca54e5c](https://github.com/bocan/bocan-music/commit/ca54e5cfaae6b50c55dd5891833951ab2428460d))
* **sync:** use the stored episode hash for the manifest and If-Match ([f835dbb](https://github.com/bocan/bocan-music/commit/f835dbbc69392937cc12066abb55fda4ab446eaa))
* **ui:** add the Phone Sync settings pane and pairing sheet ([20b6946](https://github.com/bocan/bocan-music/commit/20b6946ca092ce214c4eb40b46620975b50372f7))


### Fixed

* **sync:** serialize permanent key generation in the login Keychain ([c70b2a9](https://github.com/bocan/bocan-music/commit/c70b2a94b82076a0437f7999b134a061afffddb9))
* **sync:** trigger the Local Network prompt so Bonjour advertising works ([f076ca8](https://github.com/bocan/bocan-music/commit/f076ca8016fcb7ec5c8934e0876a73241a618e1f))
* **ui:** use checkboxes for the Phone Sync playlist picker ([dcf941e](https://github.com/bocan/bocan-music/commit/dcf941ec586c5630f5f475ea3bfb6dddcc6da8ed))

## [1.17.1](https://github.com/bocan/bocan-music/compare/v1.17.0...v1.17.1) (2026-07-06)


### Fixed

* **ci:** retry Pages deployment once on transient failure ([87c7f00](https://github.com/bocan/bocan-music/commit/87c7f00211ece1341fb7cea7bc38591ff7457fdd))
* **ui:** hand the idle dock tile back to the Dock's native rendering ([341a96a](https://github.com/bocan/bocan-music/commit/341a96a4fa4b5ed5e13936c5594fd62ae457fc5d))

## [1.17.0](https://github.com/bocan/bocan-music/compare/v1.16.1...v1.17.0) (2026-07-06)


### Added

* **app:** adopt Icon Composer app icon ([714ac12](https://github.com/bocan/bocan-music/commit/714ac1211a38f2aab62930b9a931bebac06cfa79))
* **app:** give the app icon distinct light and dark appearances ([e6aa088](https://github.com/bocan/bocan-music/commit/e6aa088d5f630828fe9836ad2ff26abce84b84c0))
* **website:** light and dark responsive favicon ([ca57321](https://github.com/bocan/bocan-music/commit/ca573214940a2a7b1eeea76dcd9e06068472b6bc))
* **website:** match favicon and brand mark to the new app icon ([9910499](https://github.com/bocan/bocan-music/commit/9910499138bda3c0f7434e349b77a1aba053ffb9))

## [1.16.1](https://github.com/bocan/bocan-music/compare/v1.16.0...v1.16.1) (2026-07-05)


### Fixed

* **library:** ignore metadata-only FSEvents and skip no-op conflict writes ([3e49b23](https://github.com/bocan/bocan-music/commit/3e49b230e0dc5bf2fa99c7bcc9e86d86fdaa9d17))
* **metadata:** open files read-only when reading tags ([5a093ca](https://github.com/bocan/bocan-music/commit/5a093ca2b33966d2665b8cb5d8a5e6a08e7edee2))

## [1.16.0](https://github.com/bocan/bocan-music/compare/v1.15.0...v1.16.0) (2026-07-05)

This release contains a lot of fixes for the metadata editor, including making sure that the cover art you apply to an album actually replaces the existing art, and that the track list shows the new art.  It also makes sure that lyrics are actually written to disk when you choose "Embed in file", and that stored lyrics are shown in the editor for non-playing tracks and in the Get Info lyrics tab.

### Added

* **acoustics:** fetch and rank all MusicBrainz releases with ISRCs ([1e5b9b0](https://github.com/bocan/bocan-music/commit/1e5b9b05bd50bc84044c523de0693894f5056496))
* **library:** thread MusicBrainz IDs through the tag-edit pipeline ([c77d6b2](https://github.com/bocan/bocan-music/commit/c77d6b23c5b271fcff1ced87fe98f5fa7ecad1e2))
* **ui:** release picker and advanced identifier fields in Identify Track ([f93f863](https://github.com/bocan/bocan-music/commit/f93f863b83f1f7e207a1eca0c581fd83301ed1cb))


### Fixed

* **library:** decode Cover Art Archive image ids so art search works ([b21a7f3](https://github.com/bocan/bocan-music/commit/b21a7f38bbc8bf96f1225707a212cb763312e950))
* **library:** link saved cover art to the album so the track list shows it ([f8c67cd](https://github.com/bocan/bocan-music/commit/f8c67cd6219c8365893f8d7ae3814c9242f77174))
* **library:** make Embed in file actually write lyrics to disk ([1e5d930](https://github.com/bocan/bocan-music/commit/1e5d9303813805ff8108ac7520f781471ef888ef))
* **ui:** make cover-art Apply responsive and album edits replace album art ([f3367fb](https://github.com/bocan/bocan-music/commit/f3367fb9add6a0e1d3c8361fba6664aaa174b89f))
* **ui:** make identify-track rows fully clickable and legible ([ba2845a](https://github.com/bocan/bocan-music/commit/ba2845a396d164a5c8460dcda6016ccc8e6d2ed2))
* **ui:** show stored lyrics in editor for non-playing tracks ([89dadf6](https://github.com/bocan/bocan-music/commit/89dadf6c15542e6a70b4bacf7cd1425aef4a94e8))
* **ui:** show stored lyrics in the Get Info lyrics tab ([b85a8de](https://github.com/bocan/bocan-music/commit/b85a8de553fe17bdb9b9d4dd1b331f1a35da7b11))

## [1.15.0](https://github.com/bocan/bocan-music/compare/v1.14.1...v1.15.0) (2026-07-01)

I've gone through the entire UI and made sure that all the browse lists (Albums, Artists, Genres, Composers, and Podcasts) now restore their scroll position when you return to them.  You can even go into Artist view, then into an Album, and when you go back to the Artist view, it will restore your scroll position in the album list. This latter one was mostly a problem for Artists with eleventy thousand albums. I'm looking at you - The Beatles.

I've also added sort choosers to all grids and lists, so you can sort by name, date added, or other criteria. Finally, I've fixed a small UI issue where the visualizer toggle icon was too similar to the Identify Track icon.

### Added

* **ui:** scroll-position restore and sort choosers across browse lists ([69a37ea](https://github.com/bocan/bocan-music/commit/69a37eafeb4fbe37ea376642ea91a5a566fb8fa8))


### Fixed

* **ui:** distinguish the visualizer toggle icon from Identify Track ([12f0a8f](https://github.com/bocan/bocan-music/commit/12f0a8fc50b65a80b2a1a20b8e01547caaf928de))

## [1.14.1](https://github.com/bocan/bocan-music/compare/v1.14.0...v1.14.1) (2026-06-28)


### Fixed

* **ui:** read the correct Info.plist key for PodcastIndex configured-state ([6bb8769](https://github.com/bocan/bocan-music/commit/6bb87694d9be09efcc12855e376617f8c5cf28f2))


### Changed

* **ui:** drop dead default arms in MetalVisualizerFactory switches ([a920402](https://github.com/bocan/bocan-music/commit/a9204021dd36512c3b14e46413e526f673bf23f4))

## [1.14.0](https://github.com/bocan/bocan-music/compare/v1.13.0...v1.14.0) (2026-06-28)

Many thanks to @go1968 and @rjp for their contributions to this release, which stops us loosing the existing song list, adds a sort-order chooser to the Albums grid, restores the album-grid scroll position on return from an album, and splits Play Album / View Album in the album grid.

### Added

* **ui:** add a sort-order chooser to the Albums grid ([#349](https://github.com/bocan/bocan-music/issues/349)) ([476bee7](https://github.com/bocan/bocan-music/commit/476bee745b2f1342b6f7ff3ed9fb66759be24cc4))
* **ui:** restore album-grid scroll position on return from an album ([#349](https://github.com/bocan/bocan-music/issues/349)) ([9bc3b0b](https://github.com/bocan/bocan-music/commit/9bc3b0b12a6ece0dfaa257182057a1fbdac7e1ab))
* **ui:** split Play Album / View Album in the album grid ([#349](https://github.com/bocan/bocan-music/issues/349)) ([f9f1639](https://github.com/bocan/bocan-music/commit/f9f16395c559d2156783340e6a0dcf681ac3af5c))


### Fixed

* **ui:** keep the song list in place after re-scan / shuffle-toggle ([#343](https://github.com/bocan/bocan-music/issues/343)) ([f1c5272](https://github.com/bocan/bocan-music/commit/f1c5272d7952d3327810770f69b76e9fcf06ae62))

## [1.13.0](https://github.com/bocan/bocan-music/compare/v1.12.1...v1.13.0) (2026-06-28)


### Added

* **ui:** add hover tooltips and VoiceOver labels to podcast episode status icons ([b18ad30](https://github.com/bocan/bocan-music/commit/b18ad30d9173dbd1596d009d32f7af29a3e62a96))


### Fixed

* **audio:** recover from or surface a dropped stream instead of silent fake-playback ([0efb073](https://github.com/bocan/bocan-music/commit/0efb0738f1df34a98b48659ba32cc28f901d0663))
* **ui:** give the Podcasts settings pane a visible sidebar icon ([2db73a9](https://github.com/bocan/bocan-music/commit/2db73a9da4e203cf3d4c4c55510d9f4cd4006fda))
* **ui:** surface a terminal playback failure instead of pretending to play ([2f61db4](https://github.com/bocan/bocan-music/commit/2f61db4999979b5a5d7a9eed3e98036803de8fe1))


### Changed

* **library:** skip redundant post-scan reload when nothing changed ([214e3da](https://github.com/bocan/bocan-music/commit/214e3da1668b2449f3869543bd08f0bc67db6d4d))
* **ui:** coalesce playlist-sidebar reloads at startup ([18dd40e](https://github.com/bocan/bocan-music/commit/18dd40ec1ae761a867720b26a385e8435b73354c))
* **ui:** dedupe shuffle toggle to satisfy the body-length gate ([6cf55d0](https://github.com/bocan/bocan-music/commit/6cf55d0038c7998e87fef5d9f53eeb04b5cf7de9))
* **ui:** drop the redundant startup load from the initial search emission ([c813119](https://github.com/bocan/bocan-music/commit/c8131193d42df777265cc593976bba4dcf147180))
* **ui:** extract playlist cover-art file helpers to satisfy file-length gate ([3ab426e](https://github.com/bocan/bocan-music/commit/3ab426ee1fab71ce95fce1cc1d84a5e6e6762335))

## [1.12.1](https://github.com/bocan/bocan-music/compare/v1.12.0...v1.12.1) (2026-06-23)


### Fixed

* **persistence:** force one re-parse of podcast feeds to backfill podroll and persons ([7c00087](https://github.com/bocan/bocan-music/commit/7c0008753510ca8198b6c53f098c8139545c37b2))

## [1.12.0](https://github.com/bocan/bocan-music/compare/v1.11.0...v1.12.0) (2026-06-23)

Fixing a few podcast bugs, and importantly added a new Podcasting 2.0 feature `podcast:podroll` which shows a list of recommended podcasts at the top of a show's show notes. This is a new namespace in the podcasting spec, and Bòcan now parses and persists these recommendations.

### Added

* **podcasts:** parse and persist podcast:podroll recommendations ([3f97a3c](https://github.com/bocan/bocan-music/commit/3f97a3cb0b8db294796c3c483ad291f53b041d97))
* **ui:** add a Show Notes button to the podcast player bar ([b5771e3](https://github.com/bocan/bocan-music/commit/b5771e38e999023853d24a7e2c4769a8050b5c33))
* **ui:** show a podroll recommendation shelf atop podcast show notes ([669b15e](https://github.com/bocan/bocan-music/commit/669b15e70c955fa1020e8f795724d6e2e9ac7787))


### Fixed

* **podcasts:** accept legacy GitHub-docs podcast namespace URI ([33f8792](https://github.com/bocan/bocan-music/commit/33f87927d744e7bef9362f312da90f07973d5d26))
* **ui:** move podcast Show Notes button to the left of the transport row ([818e69e](https://github.com/bocan/bocan-music/commit/818e69ef2a496aee8bf450cf4bba434f68ae013e))
* **ui:** re-resolve now-playing episode when podcastID lags the GUID ([a3f6bd5](https://github.com/bocan/bocan-music/commit/a3f6bd5c58a84c9e8698a152c9a0ade5807f61b8))
* **ui:** render podcast show notes with a safe in-house HTML parser ([1e58e6b](https://github.com/bocan/bocan-music/commit/1e58e6bb0484b2d0c7e484ce2f38d5fca0b4bafb))

## [1.11.0](https://github.com/bocan/bocan-music/compare/v1.10.0...v1.11.0) (2026-06-21)

Added podcast support to Bòcan, including subscriptions, episode downloads, transcripts, show notes, and playback. The Podcasts sidebar shows subscribed shows with unread counts and artwork, and the search sheet lets you find new shows via iTunes Search and Podcast Index. Each show has a detail sheet with a list of episodes, and you can download episodes for offline listening or stream them directly. The Now Playing view now supports podcasts with chapter markers and skip intervals.

### Added

* **app:** wire AppPodcastActions, PodcastService conformance, FeedRefreshScheduler ([d676046](https://github.com/bocan/bocan-music/commit/d676046e2ea4dfe77063bbe18ef6bb811f79cdd0))
* **app:** wire AppPodcastResolver into QueuePlayer ([4c5b3a8](https://github.com/bocan/bocan-music/commit/4c5b3a8d3b65d31af1b34904cca875f31f31c1f7))
* **app:** wire Podcast Index credentials from Secrets.xcconfig ([2ad8ea1](https://github.com/bocan/bocan-music/commit/2ad8ea18f53e50af8c47a936f0fdb7ab26bf8d94))
* **persistence:** add podcast persistence layer (M023) ([157ee92](https://github.com/bocan/bocan-music/commit/157ee9252b59532b81a767a0595df4271e7aca7a))
* **persistence:** query episode state by download state ([5c54bf1](https://github.com/bocan/bocan-music/commit/5c54bf1e85e737689d21a5a3fe330ec4cd2ca69c))
* **playback:** add PlayableSource.podcast case ([2753fe7](https://github.com/bocan/bocan-music/commit/2753fe7ce8bf1899bc6c45640b56e5511c4d622d))
* **playback:** add podcast skip-interval remote commands ([4014714](https://github.com/bocan/bocan-music/commit/40147142f6108f9ab865707e8dc2646d43aa18bf))
* **playback:** play podcast episodes via PodcastEpisodeResolving ([90310e3](https://github.com/bocan/bocan-music/commit/90310e3d57e4b14434d2e82331b47fb8aa80edc6))
* **playback:** podcast Now Playing media type ([d105008](https://github.com/bocan/bocan-music/commit/d105008e4138778cfca5d4ab5747521731a8d077))
* **podcasts:** "Support this show" funding link with confirmation ([b592e01](https://github.com/bocan/bocan-music/commit/b592e01b04957c1bea43f7dc234336f24abd52a8))
* **podcasts:** add manual and bulk episode downloads, wire auto-download ([4f781c4](https://github.com/bocan/bocan-music/commit/4f781c4e8572a301fbee7ae536b835418fb1f892))
* **podcasts:** add Mark All as Played to the podcasts toolbar ([b8c8d40](https://github.com/bocan/bocan-music/commit/b8c8d4065ce1b613eae48144568c5f5938c0dfd6))
* **podcasts:** add markPlayed/markUnplayed by podcastID to PodcastService ([86c27b3](https://github.com/bocan/bocan-music/commit/86c27b3b8f6e532bf9b7f3dcfbfe9b1ee838ee8a))
* **podcasts:** add PodcastIndexAuth SHA-1 request signer ([f862735](https://github.com/bocan/bocan-music/commit/f8627357e57345c29ddd5dda235718120c6fc907))
* **podcasts:** add PodcastIndexClient and ITunesSearchClient actors ([c68af4d](https://github.com/bocan/bocan-music/commit/c68af4ddca246f6e3b3dd94aa6e24f43d580e112))
* **podcasts:** add PodcastSearchResult, PodcastSearchSource, PodcastIndexCredentials types ([7f4b7cf](https://github.com/bocan/bocan-music/commit/7f4b7cff600ef587f78d30a93f9a02673bd15d9e))
* **podcasts:** add PodcastSearchService with dual-index fan-out and merge ([569b304](https://github.com/bocan/bocan-music/commit/569b3049ef1e9872c8ac76255bdd9d10033d3de4))
* **podcasts:** auto-download newest episodes on refresh ([df53aeb](https://github.com/bocan/bocan-music/commit/df53aeb6abe40a42188f185af0c48f48b277d29b))
* **podcasts:** chapters list and live current-chapter in Now Playing ([938b4ae](https://github.com/bocan/bocan-music/commit/938b4aec496c8b347d6c2d25f882d378ace10959))
* **podcasts:** download storage management and stale-file handling ([470ef43](https://github.com/bocan/bocan-music/commit/470ef4378db3b12daa75edb6a2b609d000052acf))
* **podcasts:** DownloadStore on-disk layout for episode downloads ([e158785](https://github.com/bocan/bocan-music/commit/e15878516d163f967f0dcd7b29b3366c2d0d90af))
* **podcasts:** episode transcripts (fetch, cache, view, self-clean) ([23674fa](https://github.com/bocan/bocan-music/commit/23674fac4a9953af730cb9bcb7e39abd9683e3f2))
* **podcasts:** EpisodeDownloadManager with queue, progress, pause/resume ([3b84cf2](https://github.com/bocan/bocan-music/commit/3b84cf245c13936eacc97213a5a90dd285b44644))
* **podcasts:** make chapters discoverable in the list and show notes ([3d14703](https://github.com/bocan/bocan-music/commit/3d14703a4608710f303fc12ca6673523b50f6958))
* **podcasts:** OPML subscription import and export ([c2d5a9e](https://github.com/bocan/bocan-music/commit/c2d5a9e037e0e1158a38f273f0c1d40557d6dc11))
* **podcasts:** parse and store podcast:person credits (data layer) ([2f90828](https://github.com/bocan/bocan-music/commit/2f90828e6a9d754b8d7defb287ca68a5f35a0c36))
* **podcasts:** parse podcast:funding and podcast:chapters via a namespace supplement ([bcdad5b](https://github.com/bocan/bocan-music/commit/bcdad5bf3c3a361e7a92a16fc7751aaaa185d159))
* **podcasts:** per-show speed, sort, retention, and show type ([264f09e](https://github.com/bocan/bocan-music/commit/264f09e94a1d10d716cded0aa185c900f046ba98))
* **podcasts:** phase 21-2 feed fetch and RSS/Atom parsing ([6484b64](https://github.com/bocan/bocan-music/commit/6484b64cb929d2a881a8a893fcad2b7acc6b7a4b))
* **podcasts:** phase 21-4 -- PodcastService facade, artwork cache, refresh scheduler ([5fcf70e](https://github.com/bocan/bocan-music/commit/5fcf70e1856c8450ca0367013d6bfc2420b423af))
* **podcasts:** show episode count in search results and subscribed grid ([80bffd6](https://github.com/bocan/bocan-music/commit/80bffd68d1363f6e64afc25f25c0c36932fb0584))
* **podcasts:** surface podcast:person credits on shows and episodes ([bc63549](https://github.com/bocan/bocan-music/commit/bc63549fe9d373cb5fd9600349650faf0ddbca6e))
* **podcasts:** unread count badges and grid Mark all as played ([b00ad68](https://github.com/bocan/bocan-music/commit/b00ad68b0fa4f42440172d3b5ae46309687b7f97))
* **podcasts:** upgrade FeedKit 9.1.2 to 10.4.0 ([fead155](https://github.com/bocan/bocan-music/commit/fead155481cdd63c1bdf2a25fd0e933b39aaf980))
* **podcasts:** wire Podcast Index API credentials via Secrets.xcconfig ([369a4cd](https://github.com/bocan/bocan-music/commit/369a4cdc941788d89688711de090a197db231a45))
* **ui:** add EpisodeList table with filter, context menu, and show notes ([6158f46](https://github.com/bocan/bocan-music/commit/6158f46dabc26846f2ab302e5c3e698d68e912b5))
* **ui:** add EpisodeStatusIndicator with status derivation and ProgressRing ([7e8e5aa](https://github.com/bocan/bocan-music/commit/7e8e5aa219f0162fa9c9854e8c0abaaf2b069130))
* **ui:** add isPodcast mode and skip methods to NowPlayingViewModel ([91e29e8](https://github.com/bocan/bocan-music/commit/91e29e80ed6e069f300b626941e4f7eadb7d542b))
* **ui:** add Podcasts settings pane ([68dffc6](https://github.com/bocan/bocan-music/commit/68dffc6c9e99eeda584b6fed5029ae452c836f44))
* **ui:** add ShowNotesView with HTML rendering and per-guid cache ([e90943a](https://github.com/bocan/bocan-music/commit/e90943a1d99024e747ec5eafefe1e2a60b3dec79))
* **ui:** add Website and RSS Feed links to podcast detail header ([06171fd](https://github.com/bocan/bocan-music/commit/06171fd88390eb1c8760afd996c94543ad54efb0))
* **ui:** extract music transport and add podcast transport controls to NowPlayingStrip ([e9df427](https://github.com/bocan/bocan-music/commit/e9df427f509fb4bdfa2884bb262a35a34330b55f))
* **ui:** L10n keys and pseudolocale for podcast controls ([a7419c0](https://github.com/bocan/bocan-music/commit/a7419c0d417c0dd83cabe1177f85cb7603e60295))
* **ui:** phase 21-7 Podcasts sidebar, seam protocols, VM, and views ([ddb53ee](https://github.com/bocan/bocan-music/commit/ddb53ee3a69e42cba43f04571df5a139eae98a42))
* **ui:** phase 21-8 podcast search results, source badges, and detail sheet ([7c76410](https://github.com/bocan/bocan-music/commit/7c76410694e5d8737fb8c498cf57b1231cfe355f))
* **ui:** replace PodcastShowView stub with header and episode list ([e6f4901](https://github.com/bocan/bocan-music/commit/e6f49015ef4e5c6846ad83c14fa05a750d66bff6))


### Fixed

* **app:** suppress retroactive conformance warning with [@retroactive](https://github.com/retroactive) ([6ea05e0](https://github.com/bocan/bocan-music/commit/6ea05e0699def60a4943c40ab6c43e533d813aa5))
* **audio:** send our User-Agent when FFmpeg opens HTTP streams ([444d074](https://github.com/bocan/bocan-music/commit/444d07414172cd53be673e2c02e10c361257c3af))
* **audio:** stop progress drifting ahead after repeated pause/resume ([adce682](https://github.com/bocan/bocan-music/commit/adce682bb59ef68a44b3165ce28a902ca5e8017e))
* ensure all tests a run with make tests ([4a9ecff](https://github.com/bocan/bocan-music/commit/4a9ecffe4c2614cafbca3047e6a3bafe9484f424))
* **podcasts:** add a visible Done button to transcript and show-notes sheets ([8c9f400](https://github.com/bocan/bocan-music/commit/8c9f400cff66bfa2f9b0ea09c3ab756f1e0eaf5a))
* **podcasts:** make the auto-download toggle work and clarify its control ([740d914](https://github.com/bocan/bocan-music/commit/740d914b3d6b70230a8e1ef47e0295d6bc2f3e68))
* **podcasts:** move artwork to Application Support and add Get Info to grid context menu ([4aecd7a](https://github.com/bocan/bocan-music/commit/4aecd7a4e29a7b525f9b9c7be03e124d0974294d))
* **podcasts:** OPML import sheet renders empty and collapsed ([df9c341](https://github.com/bocan/bocan-music/commit/df9c341468657b06ec99dfad39629cf485037c5f))
* **podcasts:** parse feeds with an xml-stylesheet PI before the root ([a288f12](https://github.com/bocan/bocan-music/commit/a288f1270b903ce2ae25da0da769693eeda5213b))
* **podcasts:** raise cover-art download cap from 5 MB to 15 MB ([3ce0e0a](https://github.com/bocan/bocan-music/commit/3ce0e0a9e005f7fd3e028ea37de16e23ebc0d6da))
* **podcasts:** raise feed size cap from 15 MB to 50 MB ([536cc04](https://github.com/bocan/bocan-music/commit/536cc04253046a006d4952ddf4294e65bcd36e7b))
* **podcasts:** stop refreshes from wiping cached cover art ([e4af2ed](https://github.com/bocan/bocan-music/commit/e4af2ed5b94e3b622bfedd07aaf5b0c3c826f87e))
* **podcasts:** widen transcript window and roomier episode list columns ([973eaa4](https://github.com/bocan/bocan-music/commit/973eaa4d1c1375529518afcde0403581b804f958))
* **ui:** add VoiceOver names to the three unlabeled icon-only controls ([bb2f56c](https://github.com/bocan/bocan-music/commit/bb2f56c5bd0dccc22eae3cb909fbf177c636ac19))
* **ui:** center the now-playing scrubber between transport and divider ([86721d4](https://github.com/bocan/bocan-music/commit/86721d4d37dbad04fe9a3abc6ca954bb4b7db318))
* **ui:** give the speed and lyrics-offset slider popovers proper VoiceOver values ([d6eb094](https://github.com/bocan/bocan-music/commit/d6eb094112f76ed7d00f369e8d271e779554220d))
* **ui:** inject CSS into show notes HTML for legible system-font rendering ([de0174a](https://github.com/bocan/bocan-music/commit/de0174a9911cc1b792c102c6f91f643eb5e4a301))
* **ui:** stop the podcast Auto-Download checkbox label truncating ([509a5a2](https://github.com/bocan/bocan-music/commit/509a5a2109fab93a98081cf6f7164333e764f204))
* **ui:** widen podcast detail sheet to 780pt min-width ([15f1332](https://github.com/bocan/bocan-music/commit/15f1332f36121957b454762f3cc6c967bba7dfa8))
* **ui:** widen show notes sheet to 500pt min-width to reduce line wrapping ([abc3710](https://github.com/bocan/bocan-music/commit/abc371082e2615407b5bb3080d2131edc40d973b))


### Changed

* **observability:** unify HTTP User-Agent across modules ([86036b5](https://github.com/bocan/bocan-music/commit/86036b55a2eb3a840511ad974c51944c316b1ebb))
* **ui:** make mini-player transport podcast-aware ([3ec2395](https://github.com/bocan/bocan-music/commit/3ec239595182daa1fa6d1af59d9fb21b6aa2cddd))

## [1.10.0](https://github.com/bocan/bocan-music/compare/v1.9.0...v1.10.0) (2026-06-14)

Bòcan 1.10 moves the entire visualizer engine onto Metal, so every frame is drawn on the GPU and stays buttery smooth even on the busiest passages. Six visualizers now ship in the box: classic Spectrum Bars and Oscilloscope alongside four new ones, the scrolling Cascade spectrogram, the beat-rippling Halo, a frequency-warped Starfield, and the slow-burn Nebula. Cycle modes and color palettes right inside the visualizer, and let the music paint the window.

### Added

* **ui:** add Cascade scrolling spectrogram visualizer ([5f82082](https://github.com/bocan/bocan-music/commit/5f82082538a2d96417641fb2995209df3c234cdf))
* **ui:** add Halo radial spectrum visualizer with beat ripples ([90b1d55](https://github.com/bocan/bocan-music/commit/90b1d5567926be27c25098228198434dcf60e69c))
* **ui:** add in-visualizer mode and palette steppers ([a059283](https://github.com/bocan/bocan-music/commit/a0592838111b47f2875af94b028c67c93b012fe8))
* **ui:** add MetalVisualizer protocol and runtime shader library ([51de5ee](https://github.com/bocan/bocan-music/commit/51de5ee4e303143c7ddbfd432cb9fe6ee6a7de8a))
* **ui:** add MTKView host and route VisualizerHost through the Metal factory ([3147731](https://github.com/bocan/bocan-music/commit/3147731ceae33778a9a704cac21bd46a8b9f8a0a))
* **ui:** add Nebula visualizer on Metal (phases 12.5, 12.12) ([5f94710](https://github.com/bocan/bocan-music/commit/5f94710a78c54d8673a5de983c5796b0bbac93eb))
* **ui:** add OnsetEnvelope, PolylineRibbon, and FrameRing helpers ([9b46325](https://github.com/bocan/bocan-music/commit/9b46325181cbfb22f930adf9cc46b9bd46f38cfe))
* **ui:** add Starfield visualizer (frequency-coloured warp field) ([1cc84ab](https://github.com/bocan/bocan-music/commit/1cc84abeca64ec6304fc3694dd2fd2e719dcb33e))
* **ui:** add trackpad haptics for love, rating, seek, volume, and end of queue ([c3d581c](https://github.com/bocan/bocan-music/commit/c3d581c3f740974a9786c6fc770198ff633a264d)), closes [#330](https://github.com/bocan/bocan-music/issues/330)
* **ui:** cross-fade the mini player and main window swap ([5126e08](https://github.com/bocan/bocan-music/commit/5126e0849c477a6ae3639ee2dc7ca4e131cbef85)), closes [#330](https://github.com/bocan/bocan-music/issues/330)
* **ui:** derive Recent Scrobbles filter segments from history ([428b57d](https://github.com/bocan/bocan-music/commit/428b57d58b0c559c9ae29332dd6e3871cee9e8ce))
* **ui:** raise spectrum bar height so loud passages reach the top ([870d891](https://github.com/bocan/bocan-music/commit/870d8913df88dd2c6459a73819f11096305c9c81))
* **ui:** render Cascade through Metal (phase 12.8) ([951168a](https://github.com/bocan/bocan-music/commit/951168abf82412dbc0a7be48969ae27279690555))
* **ui:** render Halo through Metal (phase 12.10) ([50add38](https://github.com/bocan/bocan-music/commit/50add38f5f8168d91722f32dd0f3246c70ccf86f))
* **ui:** render Spectrum Bars through Metal (phase 12.9) ([160a38c](https://github.com/bocan/bocan-music/commit/160a38c2b4ed044f7c6a55ecf2c2afb6b16a6689))
* **ui:** render Starfield through Metal (phase 12.11) ([47958d7](https://github.com/bocan/bocan-music/commit/47958d75e8cfb5fe1d4b7c432db3fc6ab7193a5e))
* **ui:** render the Oscilloscope through Metal (phase 12.7) ([639d12b](https://github.com/bocan/bocan-music/commit/639d12bf92b7b538446700b2940622fcb15f60f9))
* **ui:** soften spectrum bar display gain to 1.1 ([4a4c9f9](https://github.com/bocan/bocan-music/commit/4a4c9f9f71f01078d29e94af972ecd9a3b9db012))
* **ui:** sync Up Next queue with live manual playlist edits ([e67df5e](https://github.com/bocan/bocan-music/commit/e67df5e13893231a4e5d8c5541677d7136cd8452))
* **ui:** visualizer Analysis v2, PaletteResolver, and Drift/Thermal palettes ([68dab85](https://github.com/bocan/bocan-music/commit/68dab85dda07b6433b49a9338adaea9ffbe5a614))


### Fixed

* **app:** clear stale recent-scrobbles sheet flag at launch ([929ccea](https://github.com/bocan/bocan-music/commit/929ccea37fd2cc949e4597fd23b8a97fa962dedd))
* **audio:** rebuild the pump when resuming after a paused seek ([6bb3b2f](https://github.com/bocan/bocan-music/commit/6bb3b2f9e7352cd7f5851c5cc833b7f8df195ed5))
* **audio:** reschedule the pump in place on seek for a seamless jump ([50ff84f](https://github.com/bocan/bocan-music/commit/50ff84faa71b661bf6bb009c24661ee6ae5e3d11))
* **audio:** serialize transport ops to stop the silent-playback race ([b5eefbd](https://github.com/bocan/bocan-music/commit/b5eefbd2338467fc04427788ebe529131c667cd9))
* **observability:** scrub Subsonic and Last.fm wire-format auth params ([fbb5770](https://github.com/bocan/bocan-music/commit/fbb5770e7d18a00f26894b2ad0bbd2d0a0c81c46))
* **observability:** suppress unused-result warning in _removeSubscriber ([ef5199f](https://github.com/bocan/bocan-music/commit/ef5199f6235da90ea8eacd0f041f2afe402326e8))
* **scrobble:** roll up queue row when ignored resolves last submission ([3fd78ac](https://github.com/bocan/bocan-music/commit/3fd78ac10ce636c218ca1b2d5ec9c2a9c905655b))
* **ui:** centre the compact mini-player transport and scrubber ([8c934b6](https://github.com/bocan/bocan-music/commit/8c934b6dffe2f445ad853791f0739537fb3fed3f))
* **ui:** clarify Recent Scrobbles empty-state copy ([4dde406](https://github.com/bocan/bocan-music/commit/4dde4065a25588342f5381ac1928ed5e2ab7e404))
* **ui:** give each mini-player layout a fixed window size ([1da8b49](https://github.com/bocan/bocan-music/commit/1da8b496e8aac1beefcaefc3d4d04afbbe7cfa3b))
* **ui:** harden mini-player swap against a stale main-window reference ([d72098e](https://github.com/bocan/bocan-music/commit/d72098efcdbfce97a9357eb27a18406f575c7ee1))
* **ui:** keep the mini player resizable, snap to size on layout switch ([cd11783](https://github.com/bocan/bocan-music/commit/cd1178347feb0b33713463a2b67450d69deeded0))
* **ui:** make the mini-player layout snap stick by dropping frame autosave ([3582c6e](https://github.com/bocan/bocan-music/commit/3582c6e72c1fcd6828ea779d1ac5e3510de5ffbe))
* **ui:** mark SubsonicSongDrag.payloads(from:NSDraggingInfo) @MainActor ([185bc30](https://github.com/bocan/bocan-music/commit/185bc3050b2aab5b83f6e8c6484123a39a7e2965))
* **ui:** move the mini-player visualizer steppers to the top-left ([d0c9e6f](https://github.com/bocan/bocan-music/commit/d0c9e6f649125b2da98a008f63c56af398b64f3f))
* **ui:** render Nebula at native resolution to stop the live collapse ([7761232](https://github.com/bocan/bocan-music/commit/7761232ace54c5a916c4841cc9640014c8bbe980))
* **ui:** show Subsonic submission status in Recent Scrobbles ([50115b2](https://github.com/bocan/bocan-music/commit/50115b2f35e439e5c13a9b5d84b9187855d2d8f6))
* **ui:** silence WindowFade strict-concurrency warnings in the fade completion ([916613f](https://github.com/bocan/bocan-music/commit/916613f46f7e56f622eda69c6f23bf95aba027a9))
* **ui:** start Recent Scrobbles observation from any presenting surface ([8bbc60f](https://github.com/bocan/bocan-music/commit/8bbc60f3840f37ba796b71e33ae40538297cb417))
* **ui:** step Metal spectrum peak markers on the analysis cadence ([e1aa563](https://github.com/bocan/bocan-music/commit/e1aa5638dbf4c061a545d96a78e8ad5a2f85dcb2))
* **ui:** stop the audio-tap publish storm starving the Metal draw loop ([9ba48a3](https://github.com/bocan/bocan-music/commit/9ba48a36d82b6f67a88b3d788d5d5774c6b1a78b))
* **ui:** stop the Metal watchdog from auto-simplifying a fast renderer ([3c898ee](https://github.com/bocan/bocan-music/commit/3c898ee8c898ccf763eb8e794b3e11d3dfbfd6eb))


### Changed

* **ui:** drop Halo conic gradient that triggered FPS auto-simplify ([1ce0a11](https://github.com/bocan/bocan-music/commit/1ce0a11ffb5a34bb0cfee468f8eb5a1559762656))
* **ui:** extract ColorPacking and PaletteRampLUT from Cascade ([fc4dc47](https://github.com/bocan/bocan-music/commit/fc4dc471ba6c8022da2d7de7078ce29d33646a18))

## [1.9.0](https://github.com/bocan/bocan-music/compare/v1.8.0...v1.9.0) (2026-06-09)


### Added

* **ui:** add en-XA pseudolocale and expansion checks ([#314](https://github.com/bocan/bocan-music/issues/314)) ([1f87af6](https://github.com/bocan/bocan-music/commit/1f87af6502bb403dd563d46888075ad8e9e25895))
* **ui:** localize always-visible chrome and first-run surfaces ([#314](https://github.com/bocan/bocan-music/issues/314)) ([994f867](https://github.com/bocan/bocan-music/commit/994f8679a55f1d067460e9d02de9464c0b6ba76b))
* **ui:** localize cross-module display strings ([#314](https://github.com/bocan/bocan-music/issues/314)) ([093ceed](https://github.com/bocan/bocan-music/commit/093ceed992309a967f8fc65c71fd94dd70cccc71))
* **ui:** localize Fingerprint, Tools, Visualizers, PlaylistIO and Import ([#314](https://github.com/bocan/bocan-music/issues/314)) ([1aa138b](https://github.com/bocan/bocan-music/commit/1aa138b40e83b99c2bdb104b5f0a5cb452df8911))
* **ui:** localize playlist sidebar, rows, sheets and detail views ([#314](https://github.com/bocan/bocan-music/issues/314)) ([5a9ffb0](https://github.com/bocan/bocan-music/commit/5a9ffb0d5f73674057fa3bf9f04a5b7060712d13))
* **ui:** localize remaining surfaces and enforce the guard module-wide ([#314](https://github.com/bocan/bocan-music/issues/314)) ([7f11b81](https://github.com/bocan/bocan-music/commit/7f11b8106eb8d22592948064dbbeca3c1d1a1d93))
* **ui:** localize the Browse area including AppKit table cells ([#314](https://github.com/bocan/bocan-music/issues/314)) ([6b6f58c](https://github.com/bocan/bocan-music/commit/6b6f58c1fd7bd968509bbff9cdbbcd54e1e20aa7))
* **ui:** localize the Diagnostics, Advanced and remaining settings panes ([#314](https://github.com/bocan/bocan-music/issues/314)) ([5ea14b3](https://github.com/bocan/bocan-music/commit/5ea14b35fab037841cf211df1e62db7e9b444309))
* **ui:** localize the DSP panes ([#314](https://github.com/bocan/bocan-music/issues/314)) ([fc4082c](https://github.com/bocan/bocan-music/commit/fc4082c3f0b017a16c8f1dc34c024a4b0052b4dc))
* **ui:** localize the General, Appearance, Playback and Library settings panes ([#314](https://github.com/bocan/bocan-music/issues/314)) ([45d153a](https://github.com/bocan/bocan-music/commit/45d153add2a58cf09374dc15390d5ee7926bf8ea))
* **ui:** localize the Lyrics pane, editor and settings ([#314](https://github.com/bocan/bocan-music/issues/314)) ([68457f5](https://github.com/bocan/bocan-music/commit/68457f5d512bb6b188a476b4544e16880fb216d1))
* **ui:** localize the metadata editor ([#314](https://github.com/bocan/bocan-music/issues/314)) ([69480cf](https://github.com/bocan/bocan-music/commit/69480cf974a9b78d386dab18d7999693e489456a))
* **ui:** localize the Scrobble surfaces ([#314](https://github.com/bocan/bocan-music/issues/314)) ([2d30aa4](https://github.com/bocan/bocan-music/commit/2d30aa44c7e26410fab5fb61ca75c96f62ae76be))
* **ui:** localize the smart-playlist editor and presets ([#314](https://github.com/bocan/bocan-music/issues/314)) ([0339658](https://github.com/bocan/bocan-music/commit/0339658e8e001685e700f83b2cbfb2e090e046a4))
* **ui:** localize the Sources (Subsonic) settings pane ([#314](https://github.com/bocan/bocan-music/issues/314)) ([c78b4fa](https://github.com/bocan/bocan-music/commit/c78b4fae697147d8f5bd0a430d52d7aae4402119))
* **ui:** localize view-model copy ([#314](https://github.com/bocan/bocan-music/issues/314)) ([19e2e4a](https://github.com/bocan/bocan-music/commit/19e2e4af20385b74c1fe29cd5d1f73f365c21008))


### Fixed

* **playback:** drop stale sleep-timer ticks after fire or reschedule ([a6008a6](https://github.com/bocan/bocan-music/commit/a6008a6b1bfb8d8f4be14fa86775653353e96f59))
* **ui:** regenerate en-XA pseudolocale after Xcode catalog re-sync ([bab6699](https://github.com/bocan/bocan-music/commit/bab66998d76a757960bdd7a0c6b2d4ac97aca851))
* **ui:** stop post-scan reload clobbering scoped detail views with the full library ([266087f](https://github.com/bocan/bocan-music/commit/266087fa1c2faa1468fceb4a11f98c73e4326d0f))

## [1.8.0](https://github.com/bocan/bocan-music/compare/v1.7.1...v1.8.0) (2026-06-08)


### Added

* **ui:** pin now-playing track to top of Up Next ([a1557b4](https://github.com/bocan/bocan-music/commit/a1557b43728dbbbeaf936cb736b56c08a2d76366))


### Fixed

* **ui:** give the playlist-row track-drop highlight room to breathe ([7f903a1](https://github.com/bocan/bocan-music/commit/7f903a1afdc5311fb766a17d5c36ecc071344c2f))
* **ui:** group Remove from Playlist under Add to Playlist ([9548b66](https://github.com/bocan/bocan-music/commit/9548b66c0d8ce2eeb3e84517fdfeeff166ace10b))
* **ui:** stop the scan overlay covering non-Songs views on launch ([9f08a9b](https://github.com/bocan/bocan-music/commit/9f08a9b4acdf5d2c1605765478b802df5a186c38))

## [1.7.1](https://github.com/bocan/bocan-music/compare/v1.7.0...v1.7.1) (2026-06-02)


### Fixed

* **scrobble:** store tokens in the login Keychain, not data-protection ([57505bc](https://github.com/bocan/bocan-music/commit/57505bceded765a2df40f3cef895e57b14aeb05e))

## [1.7.0](https://github.com/bocan/bocan-music/compare/v1.6.0...v1.7.0) (2026-06-02)

This has been a hairy one.  I've removed the Airplay feature as it didn't work, and to **make** it work, I'd have had to entirely re-write the playback engine.  You'll have to just rely on Bluetooth I guess.  On a more positive note, I've added a Logging Console under Help if you'd like to see the internals of how the app runs.  Also fixed showing album art via the Dock for any Subsonic clients you may use.


### Added

* **cast:** remove AirPlay / output-device routing entirely ([7678a86](https://github.com/bocan/bocan-music/commit/7678a86f214846659db24246fcdec426abac8f71))
* **observability:** complete the in-app log console (phase 20) ([9a4c2d9](https://github.com/bocan/bocan-music/commit/9a4c2d9f141ec6909a632497f51032c3ef820498))


### Fixed

* **subsonic:** store credentials in the data-protection keychain ([a30e876](https://github.com/bocan/bocan-music/commit/a30e8764dc963c54336fc084b24743a3cec29868))
* **subsonic:** store credentials in the login Keychain, not data-protection ([508329e](https://github.com/bocan/bocan-music/commit/508329ec23b7e24aece6b3410512b32463b62407))
* **ui:** show album art in Dock for Subsonic playback ([0b6d2b7](https://github.com/bocan/bocan-music/commit/0b6d2b7b1722cef1309882053c202a5684fe3ac5))

## [1.6.0](https://github.com/bocan/bocan-music/compare/v1.5.0...v1.6.0) (2026-06-01)

This release is heavily laden with fixes and minor improvements after a running a complex audit against the codebase. Of note is a redesigned settings panel.

### Added

* **ui:** add Will-o'-the-Wisp signature accent identity ([ac2f5c9](https://github.com/bocan/bocan-music/commit/ac2f5c941f47aee32edaa167a94963d583daff02)), closes [#333](https://github.com/bocan/bocan-music/issues/333)
* **ui:** drag streamed Subsonic songs into the Up Next queue ([#332](https://github.com/bocan/bocan-music/issues/332)) ([a466ffd](https://github.com/bocan/bocan-music/commit/a466ffd6dbd58ec197f0bd804fa7fd3b78f3f4f3))
* **ui:** group Settings into sections, always show Sources, add a robust deep-link router ([#305](https://github.com/bocan/bocan-music/issues/305)) ([3111271](https://github.com/bocan/bocan-music/commit/3111271862634106f7f49fe2b8addb5d1724276d))
* **ui:** lay localization foundation and localize the Albums grid ([#314](https://github.com/bocan/bocan-music/issues/314)) ([68d3dab](https://github.com/bocan/bocan-music/commit/68d3dabd9978606f4e6a8e0438146c3f78855330))
* **ui:** Subsonic song tables follow the now-playing track ([fa00923](https://github.com/bocan/bocan-music/commit/fa00923117b31e23ff3c71b9576779190ed1ae0d))
* **website:** add Homebrew install snippet to homepage Get it section ([14094a8](https://github.com/bocan/bocan-music/commit/14094a85238717a0df3e68db6b9aa4ea95ad8c8c))


### Fixed

* **acoustics:** check cancellation after the rate-limiter wait ([2d7e685](https://github.com/bocan/bocan-music/commit/2d7e685eae1314b79671d848c0d90ab09a9ac36a)), closes [#273](https://github.com/bocan/bocan-music/issues/273)
* **acoustics:** move AcoustID API key from URL to POST body ([85c6aef](https://github.com/bocan/bocan-music/commit/85c6aefa7fd0325cc3514b878d22e6965f4193b3)), closes [#282](https://github.com/bocan/bocan-music/issues/282)
* **acoustics:** propagate cancellation through RateLimiter.wait() ([e36c93a](https://github.com/bocan/bocan-music/commit/e36c93a7231a3dfa000de790cbbe48f4adde974b)), closes [#272](https://github.com/bocan/bocan-music/issues/272)
* **acoustics:** validate fpcalc path for file URL and NUL bytes ([fd602fa](https://github.com/bocan/bocan-music/commit/fd602fa35e1f22294d1221bfe0ecfa32b1fcd5b7))
* **audio:** break retain cycles keeping engine and pump alive across track loads ([89b081b](https://github.com/bocan/bocan-music/commit/89b081b632fe05284df95c4c69daa532d2ec5786)), closes [#261](https://github.com/bocan/bocan-music/issues/261)
* **audio:** dispatch BufferPump onEnded without the extra @MainActor hop ([655fccb](https://github.com/bocan/bocan-music/commit/655fccb7e4e9cf5f0305faf2ede312e819d36a0c)), closes [#262](https://github.com/bocan/bocan-music/issues/262)
* **audio:** document and harden FFmpeg partial-alloc cleanup ([9d7bc45](https://github.com/bocan/bocan-music/commit/9d7bc451f0fbdf14a074000001f46d0608b6af7f)), closes [#295](https://github.com/bocan/bocan-music/issues/295)
* **audio:** restrict FFmpeg to network protocols for remote inputs ([137dc59](https://github.com/bocan/bocan-music/commit/137dc5970476f8233d00a9fc636d236fba30db3d)), closes [#280](https://github.com/bocan/bocan-music/issues/280)
* **audio:** use checkCancellation in SubsonicStreamCache download loop ([b746b34](https://github.com/bocan/bocan-music/commit/b746b34319de5ebfff176b00007a14fe4634dbec)), closes [#263](https://github.com/bocan/bocan-music/issues/263)
* **library:** propagate cancellation into LibraryScanner.scan() ([ee338eb](https://github.com/bocan/bocan-music/commit/ee338eb83ed300d0a797d8e755c810f5ad5b27de)), closes [#266](https://github.com/bocan/bocan-music/issues/266)
* **library:** propagate cancellation into the FileWalker directory walk ([45fd207](https://github.com/bocan/bocan-music/commit/45fd20700437aafd0aa1d2bd869af616de0c7e58)), closes [#265](https://github.com/bocan/bocan-music/issues/265)
* **metadata:** harden tag decoding against non-UTF-8 bytes ([246d4cc](https://github.com/bocan/bocan-music/commit/246d4ccdf7a5acbe5a6ecce3c767e6ce1e632f4d)), closes [#259](https://github.com/bocan/bocan-music/issues/259)
* **metadata:** honor empty coverArt array to clear embedded art on write ([89da436](https://github.com/bocan/bocan-music/commit/89da436d43cf658acc753ecc4d76cf9daad924f4))
* **metadata:** log temp-file cleanup failures; guard large-art SHA-256 hash ([58283c0](https://github.com/bocan/bocan-music/commit/58283c0a005f2949dfd7adf5b9a5d760f9ddb437)), closes [#317](https://github.com/bocan/bocan-music/issues/317)
* **metadata:** strip UTF-8 BOM before parsing LRC files ([f4b59d3](https://github.com/bocan/bocan-music/commit/f4b59d32f598ec2ec5f5c040d135a077c3c699cf))
* **observability:** log silently-swallowed errors; drop [@preconcurrency](https://github.com/preconcurrency); add subsonic to standards ([7579b08](https://github.com/bocan/bocan-music/commit/7579b086e7a6ba1fd39448c44cc863bf028bad23)), closes [#315](https://github.com/bocan/bocan-music/issues/315)
* **observability:** omit diagnostic payload JSON from OS log ([c5362ef](https://github.com/bocan/bocan-music/commit/c5362efafd7224c156c2b8efa64d84d5e384cb13)), closes [#284](https://github.com/bocan/bocan-music/issues/284)
* **persistence:** escape LIKE metacharacters in albumsByArtistQuery ([06dd26d](https://github.com/bocan/bocan-music/commit/06dd26d61ace625c704dbd7578600c2d96ae613c))
* **persistence:** extract M016 migration struct; log silently-swallowed errors ([f14a601](https://github.com/bocan/bocan-music/commit/f14a601d00e73be29f58af6b9a3db5697889870b)), closes [#316](https://github.com/bocan/bocan-music/issues/316)
* **persistence:** surface WAL pragma failure as a warning instead of swallowing it ([ee0b5db](https://github.com/bocan/bocan-music/commit/ee0b5dbd3e03b90b1c0cf90509d1383b44f119ef))
* **playback:** clamp crossfade-out delay before the UInt64 cast ([0ece82b](https://github.com/bocan/bocan-music/commit/0ece82b19bc204914c4e10baeacfe5b85ce7ff50)), closes [#271](https://github.com/bocan/bocan-music/issues/271)
* **playback:** guard SleepTimer against a double stop ([7ed7724](https://github.com/bocan/bocan-music/commit/7ed7724ea42f5e5ed698c553a5ee9b271ff87cfe)), closes [#270](https://github.com/bocan/bocan-music/issues/270)
* **playback:** keep correct currentIndex when removing queue items ([c919c3c](https://github.com/bocan/bocan-music/commit/c919c3c594d3f8898878887d1db748936f21a66c)), closes [#257](https://github.com/bocan/bocan-music/issues/257)
* **playback:** make the crossfade fade-in task cancellable ([84aad0d](https://github.com/bocan/bocan-music/commit/84aad0dcb4f566399ee01d8d804e67be05373a6a)), closes [#269](https://github.com/bocan/bocan-music/issues/269)
* **scrobble:** cancel reachability task on stop(); inject clock into observeStats ([de6f3dd](https://github.com/bocan/bocan-music/commit/de6f3dd397c5555faf5f70ffaa24669f0f4757ee))
* **scrobble:** prevent double-submit when success confirmation write fails ([1755a86](https://github.com/bocan/bocan-music/commit/1755a86ee91350c00757c1461b735c8789752651)), closes [#292](https://github.com/bocan/bocan-music/issues/292)
* **scrobble:** show Subsonic-sourced rows in recent-scrobbles list ([0322097](https://github.com/bocan/bocan-music/commit/03220973b972bbaaaba350051ff7cf68c538a0e6)), closes [#291](https://github.com/bocan/bocan-music/issues/291)
* **scrobble:** strip query params from Last.fm auth URL before logging ([0b6d4b4](https://github.com/bocan/bocan-music/commit/0b6d4b487bed4c52eb2f13cb3a110b65cd3decdf)), closes [#283](https://github.com/bocan/bocan-music/issues/283)
* **security:** harden security posture across multiple low-risk items ([8b3f889](https://github.com/bocan/bocan-music/commit/8b3f889b24b69b4488ec247a8d01de8418192680)), closes [#286](https://github.com/bocan/bocan-music/issues/286)
* **subsonic:** add kSecAttrAccessible to Keychain update attributes ([b581780](https://github.com/bocan/bocan-music/commit/b581780c26518c819a82ce1dac1c2151f3b80b76)), closes [#285](https://github.com/bocan/bocan-music/issues/285)
* **subsonic:** manage the connection-monitor wake observer lifecycle ([f7ac9c4](https://github.com/bocan/bocan-music/commit/f7ac9c43a3e4beeaef9d9427f025170a2c846c26)), closes [#274](https://github.com/bocan/bocan-music/issues/274)
* **subsonic:** replace try? with do/catch + log.warning at all capability and Keychain sites ([f0430f2](https://github.com/bocan/bocan-music/commit/f0430f26a83b87cbc5a3bef36a91cb188066855d)), closes [#318](https://github.com/bocan/bocan-music/issues/318)
* **ui,library:** pin DateFormatter to en_US_POSIX locale; use Gregorian calendar for day-bucket math ([6682581](https://github.com/bocan/bocan-music/commit/668258121673629b7bc855f6c392e4cafa8c685b))
* **ui:** a11y polish -- reduce-motion fallback, adjustable sliders, speed-picker focus ring ([79d8218](https://github.com/bocan/bocan-music/commit/79d8218c3e1d937c64941ed708b0367a4702eff9))
* **ui:** add a persistent Add Folder affordance to the Local Library sidebar header ([#308](https://github.com/bocan/bocan-music/issues/308)) ([1f71ff8](https://github.com/bocan/bocan-music/commit/1f71ff8568faea1a6c93334944669c542d1b0599))
* **ui:** add a View menu for the presentation toggles ([#303](https://github.com/bocan/bocan-music/issues/303)) ([0f8aa3b](https://github.com/bocan/bocan-music/commit/0f8aa3b1b6792748fddf9432abbe7018496a9fe8))
* **ui:** add accentColor/bgPrimary pairs to ContrastAudit and ContrastTests ([8c0512e](https://github.com/bocan/bocan-music/commit/8c0512eac3f9045dd50b2a1fff652a42e0241064)), closes [#326](https://github.com/bocan/bocan-music/issues/326)
* **ui:** add accessibilityLabel to ShuffleCheckCell checkbox ([ca7e3e1](https://github.com/bocan/bocan-music/commit/ca7e3e1fa7908a2881cb271fff35b4a2050eb4c6))
* **ui:** add dark-appearance variant to AccentColor for WCAG AA contrast ([6399d4f](https://github.com/bocan/bocan-music/commit/6399d4fc863047f3d9224bfd94608516d082d8c8))
* **ui:** cancel NowPlayingViewModel observation tasks in deinit ([4525a93](https://github.com/bocan/bocan-music/commit/4525a9309c9a327d39a9542d154110737212bdd3)), closes [#279](https://github.com/bocan/bocan-music/issues/279)
* **ui:** confirm before clearing a non-trivial playback queue ([c1b7085](https://github.com/bocan/bocan-music/commit/c1b7085b90e84ced295682a50a1edff4450d29e5)), closes [#260](https://github.com/bocan/bocan-music/issues/260)
* **ui:** confirm before removing albums or artists from the library ([d916ace](https://github.com/bocan/bocan-music/commit/d916aced3c15cd35c587d8548060154f886f1926)), closes [#258](https://github.com/bocan/bocan-music/issues/258)
* **ui:** honor differentiateWithoutColor for transport toggles and Subsonic status dots ([40c88e1](https://github.com/bocan/bocan-music/commit/40c88e175f0a48dcfb2a17c77753f72d34f7b3da))
* **ui:** let tracks be dragged out to Finder ([1cfdeb1](https://github.com/bocan/bocan-music/commit/1cfdeb1e5ce1b8f596f41b44a565d464782df916))
* **ui:** live-update Plays and Love in the Songs table ([0e90f52](https://github.com/bocan/bocan-music/commit/0e90f5294b234d6e545092bb16f8752a7807b9f1))
* **ui:** log empty catch blocks; add WKWebView justification; remove stale comment ([935f909](https://github.com/bocan/bocan-music/commit/935f909d0f6793c215d31263882fc2353a8f8299)), closes [#319](https://github.com/bocan/bocan-music/issues/319)
* **ui:** make the empty Sources sidebar state a tappable 'Add a Server' CTA ([#309](https://github.com/bocan/bocan-music/issues/309)) ([36cb2db](https://github.com/bocan/bocan-music/commit/36cb2db42a91589e5a2251bce59d580bc0084cb7))
* **ui:** make the sidebar server Remove… a real confirm-delete ([#306](https://github.com/bocan/bocan-music/issues/306)) ([94cf3f7](https://github.com/bocan/bocan-music/commit/94cf3f79bb34a0f8f82c0ac63be523de2a755742))
* **ui:** make transport and mini-player fonts honor Dynamic Type ([5dea822](https://github.com/bocan/bocan-music/commit/5dea8224df28f1a686a240a6934553d43d7c0d33))
* **ui:** persist the selected sidebar destination as the user navigates ([14b309b](https://github.com/bocan/bocan-music/commit/14b309bd95b52c443f2e8f29127761232def8e65))
* **ui:** prefix now-playing row label with 'Now playing, ' for VoiceOver ([20c165f](https://github.com/bocan/bocan-music/commit/20c165f84e1bded6416e4d3030baa1f373d8c156))
* **ui:** promote status/affordance colours to semantic tokens ([bd7837d](https://github.com/bocan/bocan-music/commit/bd7837ddb5c1cf6f02807ae9314c7ed5becce299)), closes [#327](https://github.com/bocan/bocan-music/issues/327)
* **ui:** restore Show/Hide Sidebar and converge on the system View menu ([#304](https://github.com/bocan/bocan-music/issues/304)) ([b5fb213](https://github.com/bocan/bocan-music/commit/b5fb213e426197bb194242a3d010335841a5a3d3))
* **ui:** reveal a reorder grip on Up Next rows ([ba802aa](https://github.com/bocan/bocan-music/commit/ba802aa29322fa3c43d67105dc8f055b918c2321))
* **ui:** smooth first-run by deferring consent, dimming idle transport, and improving the URL prompt ([0643548](https://github.com/bocan/bocan-music/commit/06435484a9532bf5c3dd35c48cd0d3f935d602b0))
* **ui:** use lovedTint token for love heart in strip and table cell ([906bd38](https://github.com/bocan/bocan-music/commit/906bd38c182888ce6e20ad00281621102dc7f529)), closes [#325](https://github.com/bocan/bocan-music/issues/325)


### Changed

* **app:** open the database off the launch path behind a loading shell ([899009a](https://github.com/bocan/bocan-music/commit/899009ac7bc8b874f3b2fecde66ad15628d2f12b)), closes [#276](https://github.com/bocan/bocan-music/issues/276)
* **audio:** shrink BufferPump in-flight window back to 4 buffers ([bc16593](https://github.com/bocan/bocan-music/commit/bc16593be52d5eccd28a5c95187f2a87ad7b7dc4)), closes [#277](https://github.com/bocan/bocan-music/issues/277)
* **library:** bound the on-disk cover-art cache with an LRU sweep ([51fb7c5](https://github.com/bocan/bocan-music/commit/51fb7c5f6ecb638c72fcd296045bd4bebea464b6)), closes [#268](https://github.com/bocan/bocan-music/issues/268)
* **library:** cut redundant per-file syscalls in the scan import ([fc47ba7](https://github.com/bocan/bocan-music/commit/fc47ba7cb78ab957232c8dcb14b0d671007d1439)), closes [#278](https://github.com/bocan/bocan-music/issues/278)
* **library:** stream walk output into the import TaskGroup ([7b3b384](https://github.com/bocan/bocan-music/commit/7b3b38435d30c082d069c56a58b660e7744c5fb0)), closes [#267](https://github.com/bocan/bocan-music/issues/267)
* **ui:** downsample cover art and bound the artwork cache ([da0fafb](https://github.com/bocan/bocan-music/commit/da0fafb77ba1820c8755c8ae5127f004fc46381e)), closes [#275](https://github.com/bocan/bocan-music/issues/275)

## [1.5.0](https://github.com/bocan/bocan-music/compare/v1.4.0...v1.5.0) (2026-05-27)


### Added

* **subsonic:** play internet radio stations + add info popover ([0ec5ad8](https://github.com/bocan/bocan-music/commit/0ec5ad87804e10ffaf5112ed9f166a4404fbdd57))
* **subsonic:** probe legacy-core endpoints to detect Radio/Podcasts/Bookmarks ([12bc1b9](https://github.com/bocan/bocan-music/commit/12bc1b9963ed7979190e16b29f7f9ab52e2c269d))
* **subsonic:** rebuild search + add artist/album drill-down ([3d54eea](https://github.com/bocan/bocan-music/commit/3d54eead6ed3328b3be50f117404a9fddc6a7a3e))
* **ui:** add Hidden Sources submenu for one-click sidebar re-enable ([fe4eafc](https://github.com/bocan/bocan-music/commit/fe4eafc78374d8a7657978541433e1cdd7fb06fa))
* **ui:** add hidden-by-default MBID column to the Songs table ([63c39a2](https://github.com/bocan/bocan-music/commit/63c39a2c8da53511ab8cacae3568b1ea43d04c6c))
* **ui:** show Recording + Album MBIDs in the Get Info sheet (read-only) ([740a913](https://github.com/bocan/bocan-music/commit/740a9138cd3d7873d36b313ef7eabfddae160ed6))
* **website:** add Open Graph / Twitter Card preview image ([f477b70](https://github.com/bocan/bocan-music/commit/f477b7014dd430d61bcd816b68d555639a0268b4))


### Fixed

* **audio:** wait for full Subsonic download + sniff format extension ([61b50b4](https://github.com/bocan/bocan-music/commit/61b50b4335a05e0d60066df92f596389d47de24a))
* **persistence:** broaden local Album search to include track-title hits ([66c8c71](https://github.com/bocan/bocan-music/commit/66c8c71afd2606cbab506ff4adf38f8ee66210d8))
* **subsonic:** refresh capabilities on launch so the legacy-core probe runs ([41d0621](https://github.com/bocan/bocan-music/commit/41d06214484af9096047a96cc07debcb82c5effa))
* **subsonic:** stable random shuffle for the Songs view ([3579449](https://github.com/bocan/bocan-music/commit/357944941dbaa84a5a40fedaff9c78d5b7870617))

## [1.4.0](https://github.com/bocan/bocan-music/compare/v1.3.1...v1.4.0) (2026-05-25)

This release adds Subsonic / Navidrome / Airsonic servers as first-class sources alongside your local library. Federated search across every server, per-server status dots, offline banners with one-tap retry, and ⌘⇧1–⌘⇧9 to jump straight to a server.

### Added

* **audio-engine:** add SubsonicStreamCache and RemoteTrackLoader ([7820de2](https://github.com/bocan/bocan-music/commit/7820de23eb7cd1a85f09d4fbbe915fa64dd9502a))
* **playback:** introduce PlayableSource on QueueItem with v1-&gt;v2 migration ([74934d6](https://github.com/bocan/bocan-music/commit/74934d69c3d9d6e1fd1d1b2462f41d7351d34ac1))
* **playback:** wire Subsonic stream resolver into QueuePlayer ([af25e52](https://github.com/bocan/bocan-music/commit/af25e528461baaec5eb3a2a320d795b0aa410c87))
* **scrobble:** Subsonic scrobble write-through (Phase 19 step 15) ([7cb7681](https://github.com/bocan/bocan-music/commit/7cb76816aff0968fd2b2668d1841e6cd81712d0e))
* **subsonic:** capability-driven sidebar refresh (Phase 19 step 16) ([f11d6ed](https://github.com/bocan/bocan-music/commit/f11d6ed4b6745a47268ec7c22fc42996c5b4506f))
* **subsonic:** hydrate browse VMs from metadata cache; prune stale entries on launch ([bd72c7b](https://github.com/bocan/bocan-music/commit/bd72c7bf675a2bb6ea4207bda6710b2b147f3cc6))
* **subsonic:** polish — status dots, offline banner, ⌘⇧1-9 shortcuts (Phase 19 step 17) ([85eb86d](https://github.com/bocan/bocan-music/commit/85eb86d6d0b93767b23fd1a514dcb2d42dfa69f3))
* **subsonic:** scaffold Subsonic module with Navidrome/Subsonic client ([7d02127](https://github.com/bocan/bocan-music/commit/7d02127639578c82211ada1b6872ebcd0f2832eb))
* **ui:** add + button to Sources sidebar header to open Settings → Sources ([dfbf47e](https://github.com/bocan/bocan-music/commit/dfbf47e3c45c90cd42b91be1c4b856d9ec85353a))
* **ui:** add album art column to songs table and NSTableView-based Subsonic songs view ([a94ebfc](https://github.com/bocan/bocan-music/commit/a94ebfcdb9b5cc7cf53eca86a8926c1ce4c2df4a))
* **ui:** add optional per-server Subsonic destinations ([2d5f1f8](https://github.com/bocan/bocan-music/commit/2d5f1f810d451ddc5414efaac71fbcdc79cb6c48))
* **ui:** add per-server Subsonic browse views ([7b9f859](https://github.com/bocan/bocan-music/commit/7b9f8593f13cc9262ffae256ef0d3f1fc59ba51c))
* **ui:** add Settings → Sources tab for Subsonic servers ([b23576d](https://github.com/bocan/bocan-music/commit/b23576d68199d5fe3867e6bba7566220c0db688e))
* **ui:** add SidebarDestination.subsonicRoot(UUID) case ([bced272](https://github.com/bocan/bocan-music/commit/bced27278aa01116983f5c5f7ca0a626677ddaee)), closes [#242](https://github.com/bocan/bocan-music/issues/242)
* **ui:** add spec-mandated Sources sidebar context menus ([2cb9fb2](https://github.com/bocan/bocan-music/commit/2cb9fb29313c8daf180ae62f9e2278f6fa427e5e))
* **ui:** default row density to spacious; hide playlist menu indicator ([dea7b2f](https://github.com/bocan/bocan-music/commit/dea7b2f489cd278076046a78d4b5a82287cbd8d0))
* **ui:** federated Subsonic search panel with per-server cards ([6a56482](https://github.com/bocan/bocan-music/commit/6a56482c9c649bb65bfb7ac897cd9a0f01cea78a))
* **ui:** rename Library to Local Library, add Sources sidebar section ([a6e222d](https://github.com/bocan/bocan-music/commit/a6e222dcdac1df8d7ffce7e2f2a68df9cedbeb2e))
* **ui:** show Subsonic cover art in NowPlaying ([5a8faac](https://github.com/bocan/bocan-music/commit/5a8faac7d2b40b4541a32110a8d452dfd328fb86))
* **ui:** sort local genres by track count descending ([1d97dd8](https://github.com/bocan/bocan-music/commit/1d97dd8461d6fce743378656377aecfb85a67767))
* **ui:** Subsonic star/rating annotation write-through ([82aa01c](https://github.com/bocan/bocan-music/commit/82aa01c6ac5488a98cc9381d78a73d204df7a434))


### Fixed

* **library:** populate Album.year from track tags during import ([e53362e](https://github.com/bocan/bocan-music/commit/e53362e993a085de89440d787db38c7399cd516c))
* **playback:** add version field to QueuePayloadV2 for forward-compatibility ([1c9ded7](https://github.com/bocan/bocan-music/commit/1c9ded73b001fe39187e490e23ecdb2700f33ded))
* **subsonic:** revoke capability flags on 404/501 and rebuild sidebar ([c32ed30](https://github.com/bocan/bocan-music/commit/c32ed30c3c0005a2ee85ba736f3c699a1e359afd)), closes [#250](https://github.com/bocan/bocan-music/issues/250)
* **subsonic:** set ASCII client name to avoid URL-encoded display ([581839a](https://github.com/bocan/bocan-music/commit/581839a106a75183ff0364b93a8662495b35c6d5))
* **subsonic:** wire NWPathMonitor into stream cache and connection monitor ([83317a0](https://github.com/bocan/bocan-music/commit/83317a0209f10edbd056a7514f127782bb2827c4)), closes [#241](https://github.com/bocan/bocan-music/issues/241)
* **ui:** batch AlbumsViewModel published assignments to prevent year/count flash ([f76ac3a](https://github.com/bocan/bocan-music/commit/f76ac3a5141a63e973a23ed309b16207198fd348))
* **ui:** constrain Subsonic album cover art to square via overlay layout ([c24dc92](https://github.com/bocan/bocan-music/commit/c24dc92d74ebcafecdc9e02a683bef1300ff1768))
* **ui:** drop unnecessary await on synchronous handleFailure ([2df2142](https://github.com/bocan/bocan-music/commit/2df21424c184a7b3e64ca13f832b481a53cea51d))
* **ui:** eliminate startup race causing spurious 'No server with id' alert ([5ac4d8e](https://github.com/bocan/bocan-music/commit/5ac4d8e7f877dd350b06850fcdf2f6057101d86d))
* **ui:** keep Sources tab from overflowing Settings sidebar ([a1d0113](https://github.com/bocan/bocan-music/commit/a1d01133f79bc9c3261f063977079e03202da11e))
* **ui:** show Subsonic track metadata in NowPlaying ([8cddfa2](https://github.com/bocan/bocan-music/commit/8cddfa20f6093e522ad595ca381fbd2b347b7bca))
* **ui:** use spec wording for self-signed TLS warning ([0182cd7](https://github.com/bocan/bocan-music/commit/0182cd71bd09046811e2ea36b4f2bed3d004a5ba))


### Changed

* **ui:** rewrite Settings as sidebar navigation ([3255ec1](https://github.com/bocan/bocan-music/commit/3255ec13130ce20dcb61188b6753c8094c9a798d))
* **ui:** split SubsonicSongTable into three files to fix lint violations ([6a32263](https://github.com/bocan/bocan-music/commit/6a3226302216a60027a8433fb7cc2c26babf6f6e))

## [1.3.1](https://github.com/bocan/bocan-music/compare/v1.3.0...v1.3.1) (2026-05-24)


### Fixed

* **playback:** register PlaybackQueue.changes subscribers synchronously ([eaf7bb1](https://github.com/bocan/bocan-music/commit/eaf7bb12813f81285682a3bcda298777ee3b842d))
* **playback:** skip and disable missing-file tracks during auto-advance ([bcfa726](https://github.com/bocan/bocan-music/commit/bcfa7262fdac7f73ff9ecc21dce11e1cb3b748f2))
* **ui:** high-contrast inverted pill for mini-player chrome buttons ([311e255](https://github.com/bocan/bocan-music/commit/311e2558584128bff54b5e5108b3f3f21fe4cc47))
* **ui:** multicast PlaybackQueue.changes so all subscribers receive events ([2a4c16d](https://github.com/bocan/bocan-music/commit/2a4c16d61c93740fb57f7f6aa97ffabe6645ae0c))

## [1.3.0](https://github.com/bocan/bocan-music/compare/v1.2.1...v1.3.0) (2026-05-21)


### Added

* **ui:** add visualizer mini-player mode and toolbar pane toggles ([02facaa](https://github.com/bocan/bocan-music/commit/02facaa2b329e78ba927f3244b38c6043f6661a0))


### Fixed

* **library:** expand FSEvent directory events and suppress watcher reloads during scan ([f27849b](https://github.com/bocan/bocan-music/commit/f27849bb252f7bcf5ad5c94c777c98143198712f))
* **library:** fix two test failures in LibraryScannerTests ([9e152ea](https://github.com/bocan/bocan-music/commit/9e152ea89ffbf03d586f82b1d9a99e5b17205a6a))
* **library:** handle FSEvent deletions and prune missing files on full scan ([ed701b9](https://github.com/bocan/bocan-music/commit/ed701b949c24f669326a5398670f2320150e619a))
* **playback:** filter excludedFromShuffle tracks when building a new shuffle queue ([18eadc0](https://github.com/bocan/bocan-music/commit/18eadc0d2a18869797d302a055208781d324554c))
* **playback:** restore session resumes shuffled queue instead of replacing it ([1a2002d](https://github.com/bocan/bocan-music/commit/1a2002d5d66bf9a2f78d133592bc87a73a0ad1dc))
* **ui:** allow FSEvents reloads during scan in scheduleWatcherReload ([ad4b15b](https://github.com/bocan/bocan-music/commit/ad4b15ba316cc7292954f9420b83cebb64a360de))
* **ui:** remove redundant @EnvironmentObject libraryEnv from TracksView ([9ead8d5](https://github.com/bocan/bocan-music/commit/9ead8d5148be2913786fcdfea213b256e1120666))
* **ui:** remove superfluous swiftlint disable in NowPlayingStrip ([4d79861](https://github.com/bocan/bocan-music/commit/4d79861cde5520917e2216c93d9491796e734034))
* **ui:** update scanCurrentPath during the processing phase of a scan ([4bf3a89](https://github.com/bocan/bocan-music/commit/4bf3a895b15502665960e7f51db161aa9b063b9a))

## [1.2.1](https://github.com/bocan/bocan-music/compare/v1.2.0...v1.2.1) (2026-05-20)


### Fixed

* **library:** expand FSEvent directory events and suppress watcher reloads during scan ([f27849b](https://github.com/bocan/bocan-music/commit/f27849bb252f7bcf5ad5c94c777c98143198712f))
* **library:** fix two test failures in LibraryScannerTests ([9e152ea](https://github.com/bocan/bocan-music/commit/9e152ea89ffbf03d586f82b1d9a99e5b17205a6a))
* **library:** handle FSEvent deletions and prune missing files on full scan ([ed701b9](https://github.com/bocan/bocan-music/commit/ed701b949c24f669326a5398670f2320150e619a))
* **playback:** filter excludedFromShuffle tracks when building a new shuffle queue ([18eadc0](https://github.com/bocan/bocan-music/commit/18eadc0d2a18869797d302a055208781d324554c))
* **playback:** restore session resumes shuffled queue instead of replacing it ([1a2002d](https://github.com/bocan/bocan-music/commit/1a2002d5d66bf9a2f78d133592bc87a73a0ad1dc))
* **ui:** allow FSEvents reloads during scan in scheduleWatcherReload ([ad4b15b](https://github.com/bocan/bocan-music/commit/ad4b15ba316cc7292954f9420b83cebb64a360de))
* **ui:** remove redundant @EnvironmentObject libraryEnv from TracksView ([9ead8d5](https://github.com/bocan/bocan-music/commit/9ead8d5148be2913786fcdfea213b256e1120666))
* **ui:** switch case newline style in RecentScrobblesView ([dd54311](https://github.com/bocan/bocan-music/commit/dd54311a48e31c28ce5085cb000db6d8b9c6b505))
* **ui:** update scanCurrentPath during the processing phase of a scan ([4bf3a89](https://github.com/bocan/bocan-music/commit/4bf3a895b15502665960e7f51db161aa9b063b9a))

## [1.2.0](https://github.com/bocan/bocan-music/compare/v1.1.0...v1.2.0) (2026-05-18)


### Added

* **scrobble:** register Rocksky provider and wire up UI ([f329956](https://github.com/bocan/bocan-music/commit/f3299561b676bf51ce40a6a8a766f2717c95e2d3))
* **scrobble:** switch Rocksky to ListenBrainz-compatible API ([c9ca221](https://github.com/bocan/bocan-music/commit/c9ca221f087b5ac72a16423d480214ed1ff3a802))


### Fixed

* **playback:** wire up periodic scrobble threshold check ([556a438](https://github.com/bocan/bocan-music/commit/556a438c305b9dc48a33710a160ce0e947dc5b46))
* **scrobble:** simplify Rocksky connect UI to API key only ([72b9d00](https://github.com/bocan/bocan-music/commit/72b9d00e4a557264158657b551e21cc32d642810))
* **ui:** add Rocksky to Recent Scrobbles view and fix layout ([30a7768](https://github.com/bocan/bocan-music/commit/30a7768ec833028ddae51ac394300ac605146335))

## [1.1.0](https://github.com/bocan/bocan-music/compare/v1.0.1...v1.1.0) (2026-05-16)


### Added

* **build:** re-establish macOS 15 Sequoia compatibility
* **audio:** add MP2/MP1, AC-3, DTS, WMA, Wave64, RF64, Matroska, AU support ([5850066](https://github.com/bocan/bocan-music/commit/58500664c2399701589042ea3a9ee05520dd8e56))


### Fixed

* **lint:** wrap long FFmpeg format string, extract sync-word checks to reduce cyclomatic complexity ([480e5de](https://github.com/bocan/bocan-music/commit/480e5deaac087286faf19c5a7552948915084323))

## [1.0.1](https://github.com/bocan/bocan-music/compare/v1.0.0...v1.0.1) (2026-05-15)


### Fixed

* **ui:** debounce FSEvents watcher reloads to prevent cascade ([8563099](https://github.com/bocan/bocan-music/commit/8563099c21bcf19143a59ab0ad283e805b698ca9))
* **ui:** pre-mark year as edited when file stores a full date string ([b0f14db](https://github.com/bocan/bocan-music/commit/b0f14db0dd299cae6ab81e0aa811ac517a273a3c))
* **ui:** reduce spectrum bars top padding from 12 to 4 points ([74bce4c](https://github.com/bocan/bocan-music/commit/74bce4cd94ce4302c88818194432be4fce9d6a9c))

## [1.0.0](https://github.com/bocan/bocan-music/compare/v0.12.0...v1.0.0) (2026-05-13)


### ⚠ BREAKING CHANGES

* release v1.0.0

### Added

* release v1.0.0 ([ef27d43](https://github.com/bocan/bocan-music/commit/ef27d43021cff65c499258fa3df1ea693052fddc))
* **ui:** add read-only track info floating panel ([353b7e5](https://github.com/bocan/bocan-music/commit/353b7e5291d08b56b0e38bba47f233499c21edfd))
* **ui:** complete keyboard focus phase — settings nav, sheet focus restore, tests ([71045b7](https://github.com/bocan/bocan-music/commit/71045b79c9f981c34f3b11f11dd787076bf9835d))
* **ui:** Dynamic Type support — semantic fonts, @ScaledMetric grid, NSTableView cell fonts ([4467185](https://github.com/bocan/bocan-music/commit/4467185ec63c43f417bace1c6359dfb4c80b181b))
* **ui:** keyboard focus — album grid arrow nav, transport focusSection, scrubber a11yValue ([5d85ca3](https://github.com/bocan/bocan-music/commit/5d85ca30f685257686bfe73ed5c8c296ccfd703c))
* **ui:** replace Help Viewer with in-app Help and Notices windows ([3ca7a80](https://github.com/bocan/bocan-music/commit/3ca7a803fc4e30783ccac0fa57a24685d7722ba6))
* **ui:** respect Reduce Motion — freeze visualiser, instant track transitions ([c1d9eb7](https://github.com/bocan/bocan-music/commit/c1d9eb7eb0b55e1556ad852423693e4da707ec02))
* **ui:** respect Reduce Transparency — solid backgrounds for mini-player, strip, lyrics ([0e7bbb4](https://github.com/bocan/bocan-music/commit/0e7bbb4da8990db20186ad32a7ad9a5f35292a1d))
* **ui:** VoiceOver support — row labels, live track announcements, combined album cells ([7eb709c](https://github.com/bocan/bocan-music/commit/7eb709c14034fb9b5777c5a7910025cd97bc9df8))
* **ui:** warm light-mode backgrounds from cold white to cream/linen ([0faa95e](https://github.com/bocan/bocan-music/commit/0faa95e3ff243cfeb173982480d2661a3e78b393))
* **ui:** WCAG AA colour contrast audit and token adjustments ([8d4ec14](https://github.com/bocan/bocan-music/commit/8d4ec147066accfb66d475161bdeea9f409b0a56))
* **ui:** wire native Help Book — move to Bocan.help bundle, replace GitHub fallback ([b82acec](https://github.com/bocan/bocan-music/commit/b82acecef9ad51f649972365a073d33793889e4f))


### Fixed

* **ci:** guard Sparkle steps, point DMG at export/ directly ([8e25bac](https://github.com/bocan/bocan-music/commit/8e25bac71bf668b489a44d49a6fd98945fd9e79b))
* **metadata:** use stable taglib opt symlink instead of versioned Cellar path ([5662434](https://github.com/bocan/bocan-music/commit/5662434599238417585f83328e916695caf98f5b))
* **playback:** lower activate() Task priority to .default to silence GRDB QoS inversion warning ([2e5be75](https://github.com/bocan/bocan-music/commit/2e5be7587e0f157baaad055dc28ba4ab0cde9f3d))
* **test:** tighten VisualizerViewModel performance toast timing ([305084d](https://github.com/bocan/bocan-music/commit/305084ded35dcb3754379fbd7ee28fe57a0d7ed8))
* **ui:** consolidate toggleLovedForNowPlaying into Rating extension ([3255859](https://github.com/bocan/bocan-music/commit/32558594bfeb4f6218fcae26a9eaf0c523da0c99))
* **ui:** fix DSP settings layout — use safeAreaInset for segmented picker header ([030dca1](https://github.com/bocan/bocan-music/commit/030dca1e5976b26c9cd753f4a2aa8e6c2152803c))
* **ui:** move DSP section picker into toolbar principal slot ([f4e60b6](https://github.com/bocan/bocan-music/commit/f4e60b65c9d6277abafb41402c29e7cc5cbb48fa))
* **ui:** push fullscreen visualizer overlay below traffic-light buttons ([33daa34](https://github.com/bocan/bocan-music/commit/33daa340fe1bc39ce53bf5500f8c7801394b7f23))
* **ui:** remove focusable TabView causing blue focus ring; increase Settings minHeight to 415 ([88c4c6e](https://github.com/bocan/bocan-music/commit/88c4c6ecdd7f53dde3970289120843cb6d315cac))
* **ui:** remove grey toolbar bar from mini-player window ([46a5fca](https://github.com/bocan/bocan-music/commit/46a5fca4ef0310e4703d440a8019366d568c952a))
* **ui:** remove iOS min-touch-target frames from playbar — restores icon density ([c0cd107](https://github.com/bocan/bocan-music/commit/c0cd1072b6ff287c87f4cf36e0564bb9564758db))
* **ui:** render About Third-Party Notices as HTML; extract shared NoticesHTMLView ([6310289](https://github.com/bocan/bocan-music/commit/63102896a64cd4c20a88c08b21204b4f102f8ed2))
* **ui:** render Notices & Licences window as HTML — headings, links, bold ([def4690](https://github.com/bocan/bocan-music/commit/def4690df6fe009a53ee0df791fc25819dee70f8))
* **ui:** resolve Swift 6 concurrency errors in AirPlayButton.Coordinator ([eed641f](https://github.com/bocan/bocan-music/commit/eed641f80b790e0d4e945735bec91d22d2490162))
* **ui:** restore original transport icon sizes — 24pt play, 18pt prev/next, 15pt secondary ([09be29c](https://github.com/bocan/bocan-music/commit/09be29cb30f4475417a7ebc96146fd152b734e9d))
* **ui:** silence IUO coercion warning — explicitly unwrap NSApp in accessibility post ([94f7f43](https://github.com/bocan/bocan-music/commit/94f7f43a42c7942695516f1f80f387b99a709283))
* **ui:** silence swiftlint violations — file/type length, force_unwrap, multiline_arguments ([e39a5c0](https://github.com/bocan/bocan-music/commit/e39a5c024f6a382e309af89731f1eba2b5f24967))
* **ui:** split DSP & EQ into three separate Settings tabs ([a81132f](https://github.com/bocan/bocan-music/commit/a81132f66106d2dfbab2af4142a586e0d094af6f))

## [0.12.0](https://github.com/bocan/bocan-music/compare/v0.11.0...v0.12.0) (2026-05-12)


### Added

* **ui:** add album context menu in Artist view (play, gapless, shuffle, get info, remove) ([a2557ce](https://github.com/bocan/bocan-music/commit/a2557ce207b6b6af4efb4d2b47b8cd0085eb61d2))
* **ui:** add Composer, BPM, Key, Bit Depth, Channels, Lossless, Skips, Last Played, File Size, Date Modified columns (hidden by default) ([4d565a7](https://github.com/bocan/bocan-music/commit/4d565a7bc6ec3cf64a818b6f9b02f644d95b69a0))
* **ui:** add Disc and Discs columns to track table (hidden by default) ([a47e29b](https://github.com/bocan/bocan-music/commit/a47e29b0747d28b40d6e2453a56ee99da8b564f2))
* **ui:** add song counts to Artists list and detail section headers ([9aab293](https://github.com/bocan/bocan-music/commit/9aab2938973d1984b1866b16efdfe4ea70c81856))


### Fixed

* **audio:** correct gapless position bar by tracking per-track sample offset ([2b47ceb](https://github.com/bocan/bocan-music/commit/2b47ceb95b0dec12e45cd604ceee0cbef5ab7df2))
* **ci:** split AudioEngine to pass file_length lint; fix ArtistsViewModel syntax ([b5a638c](https://github.com/bocan/bocan-music/commit/b5a638ca32c90dea3ba42664b60585c38a1c5a01))
* **ui:** make DSP settings pane scrollable so all sections are accessible ([d74a59f](https://github.com/bocan/bocan-music/commit/d74a59f0f876d780434de322955ac566df54dc90))
* **ui:** preserve search query when drilling into album/artist detail ([135e663](https://github.com/bocan/bocan-music/commit/135e663a855850e2178d343d99358465910fcde8))
* **ui:** replace nested TabView in DSPSettingsView with segmented picker ([9b95b40](https://github.com/bocan/bocan-music/commit/9b95b40728d5b065652e155308cd209c311456ec))
* **ui:** show compilation albums/songs for track artists in Artists view ([09c4af3](https://github.com/bocan/bocan-music/commit/09c4af3f6872474a0c9a61d0f64ff728218e8620))

## [0.11.0](https://github.com/bocan/bocan-music/compare/v0.10.0...v0.11.0) (2026-05-11)


### Added

* **ui:** show song count on album cells in ArtistDetailView ([18881ef](https://github.com/bocan/bocan-music/commit/18881efe293dab1b3be17dc44af925d25918ad1f))


### Fixed

* **ui:** Edit Lyrics context menu now edits the right-clicked track ([f6b7135](https://github.com/bocan/bocan-music/commit/f6b7135de4608dfdd4f227ce8920b0125995ddce))
* **ui:** preserve search after delete, prune orphan albums/artists, add Remove context menus ([5bea2fc](https://github.com/bocan/bocan-music/commit/5bea2fcb55e721c821fd0389ea5fbdbf4074222a))

## [0.10.0](https://github.com/bocan/bocan-music/compare/v0.9.4...v0.10.0) (2026-05-11)


### Added

* **scrobble,ui:** wire loved toggle to scrobble services + add love button to play bar ([db454d5](https://github.com/bocan/bocan-music/commit/db454d59c2fbff2598aa8b9231f81002553e6e07))
* **ui:** add ♥ Loved column to track list (on by default) ([e4ab248](https://github.com/bocan/bocan-music/commit/e4ab248a311490510c73843f9dc39e8ad36af1d4))


### Fixed

* **sparkle:** remove channel tag from stable appcast entries ([37fec24](https://github.com/bocan/bocan-music/commit/37fec246b655ddecdf436acb6e010eefda88a54b))

## [0.9.4](https://github.com/bocan/bocan-music/compare/v0.9.3...v0.9.4) (2026-05-11)


### Fixed

* **ui:** add missing Foundation import in LibraryViewModel+Delete.swift ([f17b10b](https://github.com/bocan/bocan-music/commit/f17b10ba276d31ee56919633eb5969e731e474cd))
* **ui:** batch multi-select Delete from Disk with single DB reload ([14c2a54](https://github.com/bocan/bocan-music/commit/14c2a5411569d3d377d2b41a7f9bb2cf96a190e4))


### Changed

* **ui:** extract delete methods to LibraryViewModel+Delete.swift ([57842bd](https://github.com/bocan/bocan-music/commit/57842bded1ab8a1c227369529da24cb0600f62de))

## [0.9.3](https://github.com/bocan/bocan-music/compare/v0.9.2...v0.9.3) (2026-05-10)


### Fixed

* **audio:** call AudioUnitReset before zeroing EQ band gains in reset() ([fa6783b](https://github.com/bocan/bocan-music/commit/fa6783bcdbc9fa3cf3126df75b8dc03cc4b3d751))

## [0.9.2](https://github.com/bocan/bocan-music/compare/v0.9.1...v0.9.2) (2026-05-10)


### Fixed

* **ci:** trigger website redeploy via workflow_run instead of gh workflow run ([eafbec1](https://github.com/bocan/bocan-music/commit/eafbec1c2a29e45b77e6ecb2036035f97bc9d37d))
* **release:** strip 300dpi metadata from DMG background, stage only .app into DMG ([0cb754a](https://github.com/bocan/bocan-music/commit/0cb754a72ac30f1618667c6f394e0b5f8c999ec3))

## [0.9.1](https://github.com/bocan/bocan-music/compare/v0.9.0...v0.9.1) (2026-05-10)


### Fixed

* **ci:** checkout actual tagged commit on workflow_dispatch, not main HEAD ([3c8e074](https://github.com/bocan/bocan-music/commit/3c8e074c7ee8c39df34eddc3243ae33cc631c0e4))
* **ci:** switch to main before pushing appcast — detached HEAD at tag caused rejection ([e8e57b4](https://github.com/bocan/bocan-music/commit/e8e57b4570a09c8cfa35d851c571892ed6866bac))
* **release:** fix doubled edSignature in appcast, trigger website redeploy after push ([1ee7c82](https://github.com/bocan/bocan-music/commit/1ee7c829b8930d983d6186ed16698db5b8336e11))
* **release:** make appcast update unconditional — was gated on SPARKLE_ED_PRIVATE_KEY ([d12f5df](https://github.com/bocan/bocan-music/commit/d12f5df830cdd99b6225159c1669af8b372ca738))

## [0.9.0](https://github.com/bocan/bocan-music/compare/v0.8.0...v0.9.0) (2026-05-10)


### Added

* **app:** crash recovery via LaunchSanity sentinel and recovery banner ([#208](https://github.com/bocan/bocan-music/issues/208)) ([866e9ca](https://github.com/bocan/bocan-music/commit/866e9caf178a8e7a836c7b62538448e42e65c91d))
* **app:** single-instance enforcement via lock file and distributed notification ([#207](https://github.com/bocan/bocan-music/issues/207)) ([1b6de51](https://github.com/bocan/bocan-music/commit/1b6de51d8206de4e86c574151ddb6d8a932120cf))
* **distribution:** add PrivacyInfo.xcprivacy privacy manifest ([#211](https://github.com/bocan/bocan-music/issues/211)) ([e3fc5e8](https://github.com/bocan/bocan-music/commit/e3fc5e8d42883dfcdda4ddf75a602a1fcbd16bf4))
* **distribution:** add Sparkle EdDSA public key and SUFeedURL to Info.plist ([56c0377](https://github.com/bocan/bocan-music/commit/56c0377ac5ee94c5f9a2b765cac1b2d21e1148f6)), closes [#219](https://github.com/bocan/bocan-music/issues/219)
* **distribution:** branded DMG background and volume icon ([#212](https://github.com/bocan/bocan-music/issues/212)) ([b7044eb](https://github.com/bocan/bocan-music/commit/b7044eb8977fdefbd615df4cc714996f68ee0966))
* **distribution:** deploy appcast.xml to bocan.app on release ([#216](https://github.com/bocan/bocan-music/issues/216)) ([9bdd554](https://github.com/bocan/bocan-music/commit/9bdd554adb2feeec2721156d4aabad8a2789ce35))
* **ui:** add third-party credits and Notices & Licences menu item ([#210](https://github.com/bocan/bocan-music/issues/210)) ([f626da3](https://github.com/bocan/bocan-music/commit/f626da3421c7b06bf65f5d3b412fea4c895fcf93))
* **ui:** wire About window and Check for Updates button ([#206](https://github.com/bocan/bocan-music/issues/206)) ([e86a115](https://github.com/bocan/bocan-music/commit/e86a115c80f16c1f60c4731d1e6f287322951863))
* **updates:** integrate Sparkle 2 — dependency, UpdateController, menu item ([87fce62](https://github.com/bocan/bocan-music/commit/87fce620e6f76d50a8741c9d74120c339f3e72ec)), closes [#205](https://github.com/bocan/bocan-music/issues/205)


### Fixed

* **distribution:** use CURRENT_PROJECT_VERSION for CFBundleVersion ([1c74b93](https://github.com/bocan/bocan-music/commit/1c74b93664a36d5115204e19d6d7f0c27ab2d1e1)), closes [#217](https://github.com/bocan/bocan-music/issues/217)
* **lint:** resolve force-unwrap and line-length violations ([512a649](https://github.com/bocan/bocan-music/commit/512a649d86a5c23f0e2ec1c7a1f2fc2b5a928d36))
* **lint:** shorten fatalError message to survive swiftformat collapse ([3afda99](https://github.com/bocan/bocan-music/commit/3afda99e7e95d6536b30600852d8d72b68d69b48))
* **observability:** crash reporter — consent, disk writes, path redaction, report viewer ([#209](https://github.com/bocan/bocan-music/issues/209)) ([0f4f93b](https://github.com/bocan/bocan-music/commit/0f4f93ba399213225a9b236e82cea7a8f55508ad))
* **ui:** inject toastDismissalDuration to eliminate 6-second flaky test ([dcb5e78](https://github.com/bocan/bocan-music/commit/dcb5e7846d8e53ed3d601e3d4f07a7a980908159))
* **updates:** wire Sparkle product to Bocan target in project.yml ([237f713](https://github.com/bocan/bocan-music/commit/237f71350a32261d6a4bbc6dcb60b230838f9d31))

## [0.8.0](https://github.com/bocan/bocan-music/compare/v0.7.0...v0.8.0) (2026-05-10)


### Added

* playlist import/export fixes, routing teardown, dock menu, and Phase 16 audit ([ed8129b](https://github.com/bocan/bocan-music/commit/ed8129b6d8091c9d7474da8293fba478c9c11081))
* **ui:** add 'Choose Audio Output…' menu item with ⌘⇧U shortcut ([#202](https://github.com/bocan/bocan-music/issues/202)) ([5893fe5](https://github.com/bocan/bocan-music/commit/5893fe5d7ebf9521fda91f945f805760251a9a6f))
* **ui:** dock right-click menu, play/pause badge, and album-art preference ([06a14a2](https://github.com/bocan/bocan-music/commit/06a14a2eb408f62b9461097440655d3cd5695765))
* **ui:** route dropped playlist files to importer instead of scanner ([257df06](https://github.com/bocan/bocan-music/commit/257df06c86a145d18b4eef2af283a3227dd6ed11)), closes [#188](https://github.com/bocan/bocan-music/issues/188)


### Fixed

* **app:** cleanly shut down routing subsystem on app termination ([d5cc1ff](https://github.com/bocan/bocan-music/commit/d5cc1ff719c930665f1e1c5818f1b671a22d48f7))
* **audio-engine:** attach EQUnit node to AVAudioEngine in tests ([9207b3e](https://github.com/bocan/bocan-music/commit/9207b3ebf7e18b259ba082e1caa6a53cd0464048))
* **ci:** use workflow_dispatch tag input for GitHub Release tag_name ([560243a](https://github.com/bocan/bocan-music/commit/560243ab9615c0cebcb529673ccf0ba2501a3b0e))
* **library,persistence:** add step 3 filename-only fallback to TrackResolver ([33b2599](https://github.com/bocan/bocan-music/commit/33b259977b007c5fee54361f775d54acfd315dc4)), closes [#196](https://github.com/bocan/bocan-music/issues/196)
* **library,playback:** wire CUE sheet import and honour start/end offsets ([868ad25](https://github.com/bocan/bocan-music/commit/868ad254b52e924c46aa441f55601b5475d3e472)), closes [#192](https://github.com/bocan/bocan-music/issues/192)
* **library,ui:** populate matched/missed counts in import preview ([e25e881](https://github.com/bocan/bocan-music/commit/e25e881b613d13546be7dac907d98be0a62253d5)), closes [#194](https://github.com/bocan/bocan-music/issues/194)
* **playback:** properly store and remove CoreAudio HAL listener blocks ([#200](https://github.com/bocan/bocan-music/issues/200)) ([54191e4](https://github.com/bocan/bocan-music/commit/54191e49c625e8ed02b601902f0d808e1f6142ce))
* **ui:** add accessibility labels and help tooltips to import/export sheets ([d28ab2f](https://github.com/bocan/bocan-music/commit/d28ab2f84cfcc09a75a8324d1b25367ef11f1629)), closes [#197](https://github.com/bocan/bocan-music/issues/197)
* **ui:** localize ActiveRouteChip strings via xcstrings ([1e24c89](https://github.com/bocan/bocan-music/commit/1e24c89139a61af79f2c6e1ec6b82dc30ca93a2d))
* **ui:** replace runModal() with async panel.begin in import/export sheets ([dfea923](https://github.com/bocan/bocan-music/commit/dfea923c50218ec2fb6cfbda269c3a800a68edd8)), closes [#187](https://github.com/bocan/bocan-music/issues/187)

## [0.7.0](https://github.com/bocan/bocan-music/compare/v0.6.0...v0.7.0) (2026-05-09)


### Added

* **scrobble:** add pending indicator to transport strip ([#175](https://github.com/bocan/bocan-music/issues/175)) ([38b6dd1](https://github.com/bocan/bocan-music/commit/38b6dd17190af486f12f1e4350a8ee438fc29fde))
* **scrobble:** add Show Recent Scrobbles menu item and keyboard shortcut ([#176](https://github.com/bocan/bocan-music/issues/176)) ([f56c484](https://github.com/bocan/bocan-music/commit/f56c48446dbb4812005c64baa8ad6dcf6445946f))
* **scrobble:** implement RecentScrobblesView ([#174](https://github.com/bocan/bocan-music/issues/174)) ([5a120c3](https://github.com/bocan/bocan-music/commit/5a120c34561f353a7188678c0d4a63d95e924510))
* **ui:** add drag-to-resize handle to VisualizerPane ([#168](https://github.com/bocan/bocan-music/issues/168)) ([5c57be3](https://github.com/bocan/bocan-music/commit/5c57be35557b0ddf00c1ccb5536f4edda91730d2))
* **ui:** add now-playing overlay to visualizer pane and fullscreen ([#169](https://github.com/bocan/bocan-music/issues/169)) ([fea3627](https://github.com/bocan/bocan-music/commit/fea36271f6d9a65899391fd84f0ce90c1c4afa6f))
* **ui:** auto-simplify visualizer mode on sustained FPS drop ([#172](https://github.com/bocan/bocan-music/issues/172)) ([15134b1](https://github.com/bocan/bocan-music/commit/15134b18109e79dfa0ea4e03a005e85311f2e63b))
* **ui:** multi-display screen picker for fullscreen visualizer ([#171](https://github.com/bocan/bocan-music/issues/171)) ([94f9947](https://github.com/bocan/bocan-music/commit/94f99479c02f9e709651b00885b8b474c08bbff2))
* **ui:** remove Fluid Metal visualizer ([fe50923](https://github.com/bocan/bocan-music/commit/fe5092370d03d66cbc837916889a5c3bcad0a73d))
* **ui:** show lyrics source badge in pane header ([eadc958](https://github.com/bocan/bocan-music/commit/eadc95813dfe8251661094dddb467030b141bec8))


### Fixed

* **audio:** bypass EQ at Flat preset; skip redundant ramp tasks ([d38dc5d](https://github.com/bocan/bocan-music/commit/d38dc5dee6ba6c76d7b7b6950d7b2201c1098624))
* **audio:** bypass TimePitch at unity rate by default; add pump starvation logging ([75b9770](https://github.com/bocan/bocan-music/commit/75b977053f784bcb8d53839b92af1508c9852e14))
* **audio:** eliminate CoreAudio render-thread pops + community health files ([978c0ad](https://github.com/bocan/bocan-music/commit/978c0ad30f2af66f65d66a534547bf0d86a67867))
* **audio:** eliminate render-thread overhead and IIR pop sources ([7bade91](https://github.com/bocan/bocan-music/commit/7bade91c1c42eb6f19cc92ec2ef28c56209d112f))
* **audio:** ensure each spectrum bar reads unique FFT bins ([902c9df](https://github.com/bocan/bocan-music/commit/902c9dfb64c8e6ba711b1f75eaa7158e9afc1e3e))
* **audio:** increase I/O buffer size to 1024 frames for pop resilience ([1b398e6](https://github.com/bocan/bocan-music/commit/1b398e6eb0420d451c02095070eff45ff4fedb43))
* **audio:** suppress file_length lint violation in AudioEngine.swift ([f751bfb](https://github.com/bocan/bocan-music/commit/f751bfbb93018536557a72237ce71187172d4391))
* **library:** pass resolved album title to LRClib fetch ([218f01a](https://github.com/bocan/bocan-music/commit/218f01ab1f0df6d2bd244b695ff785e24e0e433d))
* **playback:** honour startingAt when shuffle is enabled ([a317121](https://github.com/bocan/bocan-music/commit/a317121b00240ea12608011ed7fcbfa12c898e54))
* **playback:** strip BookmarkBlob from queue persistence payload to prevent audio pops ([255d7a8](https://github.com/bocan/bocan-music/commit/255d7a84b3431d4fec30a0d231827d51d969782a))
* **ui:** add .help() tooltips and .accessibilityHint to ScrobbleSettingsView ([105363d](https://github.com/bocan/bocan-music/commit/105363d56a659744105063adfc87068a7408609f))
* **ui:** add .help() tooltips and full accessibility labels to font size picker ([d5381c1](https://github.com/bocan/bocan-music/commit/d5381c10df742699f4770aca9bc2eff0bd3d5146))
* **ui:** add accessibility labels and tooltips to ConnectSheet ([bd43b60](https://github.com/bocan/bocan-music/commit/bd43b6008cd603faa550dd3e1a739ee2fce25785))
* **ui:** add lyrics actions to context menu and menu bar ([c26c692](https://github.com/bocan/bocan-music/commit/c26c692b3452e4b579a4e1a73bcec5fbf9acb391))
* **ui:** add lyrics sync-offset slider to pane header ([f3d878f](https://github.com/bocan/bocan-music/commit/f3d878fa6cf084f6ca8fa0c817ed460de627ff8f))
* **ui:** add manual LRClib fetch and replace-lyrics buttons ([a99e3db](https://github.com/bocan/bocan-music/commit/a99e3db2fb8b3470a9ba72dd53c8342a6d5f92b2))
* **ui:** correct Edit Lyrics tooltip shortcut hint in pane header ([a89c3cd](https://github.com/bocan/bocan-music/commit/a89c3cd3ab27a422ed4387e5ea052cbcac1611cd))
* **ui:** detect LRC format when saving editor lyrics ([7f1da9e](https://github.com/bocan/bocan-music/commit/7f1da9e6716321aed26c170d379f4f21a2f10fcb))
* **ui:** fix Fluid Metal particle physics — correct bass direction, add ambient turbulence ([9432d9c](https://github.com/bocan/bocan-music/commit/9432d9c70d4757ff5a791f26e28e0205561b8b6f))
* **ui:** fix visualizer disconnect after track changes and size flutter ([c352c6e](https://github.com/bocan/bocan-music/commit/c352c6ea660826ec82afc0d985aa75b79692e82f))
* **ui:** make Fluid Metal audio reactivity direct and eliminate 30s burst ([84c1ed2](https://github.com/bocan/bocan-music/commit/84c1ed268a7c318e7fda9de50fae2a03ed1664c1))
* **ui:** observe lyricsVM and visualizerVM in BocanCommands so menu labels update ([7f5cf71](https://github.com/bocan/bocan-music/commit/7f5cf71143d2d0f9923e1b196b82ec0f3e4998b2))
* **ui:** ref-count tap so closing fullscreen doesn't disconnect pane audio ([1ecf01a](https://github.com/bocan/bocan-music/commit/1ecf01aa1e02f6bfdd05da4c01d47b64f30e9e43))
* **ui:** remove ignoresSafeArea from VisualizerHost black fill ([e03d212](https://github.com/bocan/bocan-music/commit/e03d2129074c702754b44bd7a51e2c2be7f0cd85))
* **ui:** require confirmation before deleting lyrics in editor sheet ([f131e9e](https://github.com/bocan/bocan-music/commit/f131e9e4cbe3d5350b9758e5fdf7a3dc0c1e0434))
* **ui:** show spinner instead of empty state while fetching lyrics ([a48449f](https://github.com/bocan/bocan-music/commit/a48449fb91cdc62079136d9b83433ae5bf452b95))
* **ui:** split lyrics pane header into two rows, add drag-to-resize handle ([9b4fc61](https://github.com/bocan/bocan-music/commit/9b4fc619190c75895d10d20d97c54064db1460ac))
* **ui:** stop 60fps menu rebuilds from causing audio pops ([902c9df](https://github.com/bocan/bocan-music/commit/902c9dfb64c8e6ba711b1f75eaa7158e9afc1e3e))
* **ui:** stop Fluid Metal particles when no audio is playing ([642ccbb](https://github.com/bocan/bocan-music/commit/642ccbb72958b9ad4a3e809f5ceb0194a7d175bc))
* **ui:** unify lyrics font-size AppStorage key ([6927e13](https://github.com/bocan/bocan-music/commit/6927e1388d5c8451c54eccc7592b3aff3a8c54f3))
* **ui:** use IOKit power source for battery detection in VisualizerViewModel ([#170](https://github.com/bocan/bocan-music/issues/170)) ([befa8c3](https://github.com/bocan/bocan-music/commit/befa8c309df53698c5c282257a08e20c5eb32806))
* **ui:** wire audio analysis into Fluid Metal renderer each display tick ([050daa3](https://github.com/bocan/bocan-music/commit/050daa3606a39d70a04b54cac313a85efc327d98)), closes [#167](https://github.com/bocan/bocan-music/issues/167)
* **ui:** wire lyrics pane search bar to LyricsView filtering ([ad01607](https://github.com/bocan/bocan-music/commit/ad01607eb79982f438fcefb2580207b3aaa601d6))


### Changed

* **audio:** split AudioEngine.swift into extension files to fix file_length lint ([d6942b8](https://github.com/bocan/bocan-music/commit/d6942b86c0cc569e4088dc49bdad574d2bfaf71b))

## [0.6.0](https://github.com/bocan/bocan-music/compare/v0.5.1...v0.6.0) (2026-05-07)


### Added

* **app:** prompt before quit when scan or RG analysis is active ([321ceb4](https://github.com/bocan/bocan-music/commit/321ceb45b604cfa06d2ef0ed382cdb2587a6d909))
* **persistence,ui:** add local backup with configurable rolling count ([4e0c879](https://github.com/bocan/bocan-music/commit/4e0c879ef1d7bcc26a4f61cd26ed718bb412c469))
* **persistence,ui:** wire iCloud backup toggle into Advanced Settings ([2a15615](https://github.com/bocan/bocan-music/commit/2a156157cfad8d9a18d6a7c62274d34fea024eb0))
* Phase 10 polish — mini player, quit guard, iCloud & local backups ([0c5d06e](https://github.com/bocan/bocan-music/commit/0c5d06e49f56ba3d6f4335e88d22fced83a4250f))
* **ui:** add collapse/expand toggle to Playlists sidebar section ([d6ef432](https://github.com/bocan/bocan-music/commit/d6ef432736f581fbdc67859c7a2f9afde716b246))
* **ui:** add LoadingState and ErrorState reusable views ([#145](https://github.com/bocan/bocan-music/issues/145)) ([812feda](https://github.com/bocan/bocan-music/commit/812fedae7284bf4e46a90d14c123e59cba7009d8))
* **ui:** implement MarqueeText scrolling for Mini Player and menu-bar extra ([1e5e36f](https://github.com/bocan/bocan-music/commit/1e5e36f2c90a597fa177f218ade6b1cefd098cf4)), closes [#138](https://github.com/bocan/bocan-music/issues/138)
* **ui:** show scanning progress pane during initial library scan ([854a18e](https://github.com/bocan/bocan-music/commit/854a18e2efdad52cdc746c653ed8efdec54a9867))
* **ui:** spring-animate mini player layout transitions ([ecbed96](https://github.com/bocan/bocan-music/commit/ecbed961115d3932e05cd37e49fdac6be4c41119))


### Fixed

* **audio:** prevent pops from VFS contention and CPU bursts at playback start ([c12c1ce](https://github.com/bocan/bocan-music/commit/c12c1ce547f0e91074cce5f27092ccdfe2f764b1))
* **persistence:** use requiresWriteAccess to avoid WAL snapshot deadlock ([c6fda5e](https://github.com/bocan/bocan-music/commit/c6fda5ea61bb1a810b02dccbba5c6200ea32d56a))
* **ui:** call windowMode.restoreIfNeeded() on launch to honour restore-last-mode setting ([dc2a3f1](https://github.com/bocan/bocan-music/commit/dc2a3f18b4d32398c423e17fe1cc093e3f920025)), closes [#139](https://github.com/bocan/bocan-music/issues/139)
* **ui:** convert HighContrastModifier comments to doc comments for SwiftFormat ([5b36fdf](https://github.com/bocan/bocan-music/commit/5b36fdf2d0a9a506e16c128bec4f400eb82bcc45))
* **ui:** inject libraryViewModel into DSP window; remove About from Settings tabs ([6187626](https://github.com/bocan/bocan-music/commit/61876261ff463475dec1725826426230329032c9))
* **ui:** menu bar extra icon reflects playback state ([7a311fd](https://github.com/bocan/bocan-music/commit/7a311fd9f4c299e40debfba2893cb981f0e852a8)), closes [#143](https://github.com/bocan/bocan-music/issues/143)
* **ui:** strengthen separators and materials under accessibilityIncreaseContrast ([#141](https://github.com/bocan/bocan-music/issues/141)) ([66b4f0e](https://github.com/bocan/bocan-music/commit/66b4f0e5aa7cf31d93c0073c0ec9708325565798))

## [0.5.1](https://github.com/bocan/bocan-music/compare/v0.5.0...v0.5.1) (2026-05-06)


### Fixed

* **build:** add stable Homebrew HEADER_SEARCH_PATHS to project.yml ([a5099da](https://github.com/bocan/bocan-music/commit/a5099dab3850602a7d5748ae837ca14cd8d3d723))
* **persistence:** use .async(onQueue:main) scheduler to fix GRDB writer-queue deadlock ([a2a8575](https://github.com/bocan/bocan-music/commit/a2a85752d27eea53ad8c4e33276c12f75d5203c0))

## [0.5.0](https://github.com/bocan/bocan-music/compare/v0.4.0...v0.5.0) (2026-05-06)


### Added

* **ui:** add accessibilityIdentifier to all NowPlayingStrip controls ([2c20f4b](https://github.com/bocan/bocan-music/commit/2c20f4bdb4caea76214f6d857794e1f49545083f))
* **ui:** add Compute Missing ReplayGain to Tools menu ([8b43c9f](https://github.com/bocan/bocan-music/commit/8b43c9fcb18d1bfab64f00d8f74a74fd849cafd8))
* **ui:** add keyboard shortcuts for volume control (⌘↑/⌘↓) ([346178b](https://github.com/bocan/bocan-music/commit/346178b6ce838f170ccff8112d8adf8513281ed8))
* **ui:** add mute button to transport bar (⌘⌥Z) ([cc46904](https://github.com/bocan/bocan-music/commit/cc469046428e4a90c00c99ad2fb302f2e54d8077))
* **ui:** add Play Album, Shuffle Album, Play Artist to context menu and Track menu bar ([8451bbf](https://github.com/bocan/bocan-music/commit/8451bbf09c035fa0fe7dfb4ab0f13b3fb7339de5))
* **ui:** add Play Now, Play Next, Add to Queue to Track menu bar ([9a8cc0d](https://github.com/bocan/bocan-music/commit/9a8cc0d6941d84b062273912cd2e1b782b7f80fd))
* **ui:** add Playback Speed menu and keyboard shortcuts ([9f1aebb](https://github.com/bocan/bocan-music/commit/9f1aebb4cf4f371986d4cdafab40b36762209b6e))
* **ui:** add Rate submenu to track context menu; remove dead ContextMenus.swift ([2d28b80](https://github.com/bocan/bocan-music/commit/2d28b804d811a79feb2463453bc10e8fd334e4e0))
* **ui:** add Select All (⌘A) and Deselect All (⌘⇧A) to Track menu and table ([e449c60](https://github.com/bocan/bocan-music/commit/e449c60e90859c3e06e50dd8cfbcdf6edbed15c4))
* **ui:** add Sleep Timer submenu to Playback menu bar ([4a54e16](https://github.com/bocan/bocan-music/commit/4a54e16262c51bbc6fdb065caa8c62f68d26bc6c))
* **ui:** make artwork in NowPlayingStrip navigate to current album ([05a2ef6](https://github.com/bocan/bocan-music/commit/05a2ef608c36d39d121e1ac1e1e5fa1a8fdf7651))
* **ui:** make track title and artist clickable in NowPlayingStrip ([23e2a5c](https://github.com/bocan/bocan-music/commit/23e2a5c39d2b8d255ad615223f369a8b72828ca7))
* **ui:** previous button restarts track after 3 seconds (iTunes semantics) ([ff79723](https://github.com/bocan/bocan-music/commit/ff797238df61de04039eaaabefae8148df45edc8))
* **ui:** replace DSP modal sheet with non-modal floating window ([3d1650e](https://github.com/bocan/bocan-music/commit/3d1650e2c94447c693da4fe7dc40aa40d5f85042))


### Fixed

* **ci:** redirect codesign stderr so hardened runtime grep works ([cf03508](https://github.com/bocan/bocan-music/commit/cf035088df8799a597d321f656c629721592bda3))
* **persistence:** remove spurious await from DatabaseWriter.backup call ([c43e521](https://github.com/bocan/bocan-music/commit/c43e5215b8cc2ec700006a8491757fb1a9e640f3))
* **persistence:** set GRDB targetQueue to .userInitiated to prevent priority inversion ([43ff5b2](https://github.com/bocan/bocan-music/commit/43ff5b2c74c8b6e54d9c7784c5aa5da6212d655e))
* **scrobble:** remove spurious await from synchronous authorisationURL call ([1204638](https://github.com/bocan/bocan-music/commit/12046380c551c8375e890341a1edf34a05303db6))
* **ui:** add VoiceOver accessibility labels to track table ([b665a18](https://github.com/bocan/bocan-music/commit/b665a18aee9320f421fe57737cd3f404b5a81c64))
* **ui:** copy action now includes all visible track fields as TSV ([#98](https://github.com/bocan/bocan-music/issues/98)) ([ceff30c](https://github.com/bocan/bocan-music/commit/ceff30c3ac449e36f3925d9006c0aa35ead1451d))
* **ui:** DSP button shows persistent active state when EQ is processing ([cd159cc](https://github.com/bocan/bocan-music/commit/cd159cc75da4e4698f0bad0a121e22267dd084a2))
* **ui:** fix love context-menu label for multi-track selection ([2918bf1](https://github.com/bocan/bocan-music/commit/2918bf188bc07c16e07e3f201e2d94ea0f2d6ae5))
* **ui:** fix Swift 6 concurrency errors in MainWindowTracker.Coordinator ([603fbaa](https://github.com/bocan/bocan-music/commit/603fbaa1802ea33af45927e88bc2991e2d80a899))
* **ui:** migrate NowPlayingViewModel from ObservableObject to @Observable ([#113](https://github.com/bocan/bocan-music/issues/113)) ([e12e380](https://github.com/bocan/bocan-music/commit/e12e3802b0df28fc081e020201ccbec6b188b018))
* **ui:** migrate RouteViewModel to @Observable, remove @ObservedObject from usage sites ([9d2fb83](https://github.com/bocan/bocan-music/commit/9d2fb83c48dafd71d0960c8adccea03dff6c4886))
* **ui:** migrate TracksViewModel to @Observable to eliminate publish-during-update warnings ([b385a2b](https://github.com/bocan/bocan-music/commit/b385a2b64e2c1252f0cb20296f2f8f13fc5b2c08))
* **ui:** persist playback rate to UserDefaults and restore on launch ([636602c](https://github.com/bocan/bocan-music/commit/636602c5002594ab876847e6b32645432a3345a7))
* **ui:** remove duplicate fade-out toggle from custom sleep timer popover ([5e07473](https://github.com/bocan/bocan-music/commit/5e07473af77c2c727f3ac1b6f10848407392a5a1))
* **ui:** remove redundant as? URL cast in ArtworkEditor drop handler ([c88d72b](https://github.com/bocan/bocan-music/commit/c88d72bad0ba428f8663ff00ae8d0cdc16fa42ad))
* **ui:** replace NSAlert.runModal() with non-blocking beginSheetModal continuations ([1909661](https://github.com/bocan/bocan-music/commit/190966139b624659e6326a0d474163ddd495f8c9))
* **ui:** silence nonisolated(unsafe) warning on RouteViewModel.consumer ([693dcf8](https://github.com/bocan/bocan-music/commit/693dcf8357b922ccd2f806a899d39899abff6128))
* **ui:** use textTertiary for idle speed label instead of 0.4 opacity ([84caa5d](https://github.com/bocan/bocan-music/commit/84caa5d1a9b32a27d1ebd98d97f4a486232b6594))
* **ui:** wire Love/Unlove context menu to toggleLovedForCurrentSelection ([07e25f5](https://github.com/bocan/bocan-music/commit/07e25f55a817097862a4fa8c1ec06bcff8f1709b))
* **ui:** wire Return/Enter key to play in track table ([9ebed66](https://github.com/bocan/bocan-music/commit/9ebed66af7646a953c9a23c01a7d3e907b6743d5))

## [0.4.0](https://github.com/bocan/bocan-music/compare/v0.3.0...v0.4.0) (2026-05-04)


### Added

* **tests:** add DSPViewModel environment to NowPlayingStrip snapshots ([4f2c448](https://github.com/bocan/bocan-music/commit/4f2c44850735b15b7146b7dad2d1c81102ee0ddf))
* **ui:** add ⌘⌥E keyboard shortcut and menu item for EQ/DSP panel ([#94](https://github.com/bocan/bocan-music/issues/94)) ([37d314b](https://github.com/bocan/bocan-music/commit/37d314b532fbaecfacad891fb3eaa89fd43a7b6f))
* **ui:** implement per-track and per-album EQ scope picker ([#91](https://github.com/bocan/bocan-music/issues/91)) ([7a1da10](https://github.com/bocan/bocan-music/commit/7a1da10906c55b5f841383990ce76783b9333d6e))


### Fixed

* **audio:** flush EQ IIR delay lines before un-bypass to prevent pop ([#92](https://github.com/bocan/bocan-music/issues/92)) ([5e82403](https://github.com/bocan/bocan-music/commit/5e8240315b0f99e29cf56850d1a804d88d168506))
* **ui:** A/B compare is press-and-hold, not a toggle ([#93](https://github.com/bocan/bocan-music/issues/93)) ([fe2379d](https://github.com/bocan/bocan-music/commit/fe2379d6533c6e1217678c99d2497ed26e9d7473))
* **ui:** add full EQ/Effects/ReplayGain tabs to DSP Settings view ([#89](https://github.com/bocan/bocan-music/issues/89)) ([3bf54a4](https://github.com/bocan/bocan-music/commit/3bf54a41fc04944c6217d04bb2e01433a1657687))
* **ui:** eliminate 'publishing during view update' warnings in EQ scope picker ([#95](https://github.com/bocan/bocan-music/issues/95)) ([7b41aeb](https://github.com/bocan/bocan-music/commit/7b41aeb99d693fd20f8b7d62e395fb39eea1565c))
* **ui:** wire EQ output gain slider to preset mutation ([#90](https://github.com/bocan/bocan-music/issues/90)) ([8c18761](https://github.com/bocan/bocan-music/commit/8c187613bc00479398c8630be05933a0f5ece26d))

## [0.3.0](https://github.com/bocan/bocan-music/compare/v0.2.0...v0.3.0) (2026-05-04)


### Added

* **playback:** wire CrossfadeScheduler end-to-end ([#87](https://github.com/bocan/bocan-music/issues/87)) ([7a4f5ce](https://github.com/bocan/bocan-music/commit/7a4f5ceaa854e85f6211beeba4e6eb019d1a4bfd))
* **settings:** add embed cover art preference (phase-8 audit H5) ([08312f1](https://github.com/bocan/bocan-music/commit/08312f198634956e48e5d9583706ccd3447d9082)), closes [#67](https://github.com/bocan/bocan-music/issues/67)
* **ui:** add Bulk Actions section to multi-track editor (phase-8 audit H6) ([0d987b1](https://github.com/bocan/bocan-music/commit/0d987b19288ff69d9d0f1a94e4e1e528d928b748)), closes [#69](https://github.com/bocan/bocan-music/issues/69)
* **ui:** add CommandMenu("Tools") with batch cover art and duplicate finder ([ea16b84](https://github.com/bocan/bocan-music/commit/ea16b8497830fbac9eb92dcd10c8385b2cfcd9d2)), closes [#68](https://github.com/bocan/bocan-music/issues/68)
* **ui:** add Compute Replay Gain to Track menu and right-click context menu ([#88](https://github.com/bocan/bocan-music/issues/88)) ([0f99e39](https://github.com/bocan/bocan-music/commit/0f99e397fd837631bac8c05ff429f613bb82a244))
* **ui:** add explicit Tab-key focus order to tag editor Details tab ([#80](https://github.com/bocan/bocan-music/issues/80)) ([768dc7d](https://github.com/bocan/bocan-music/commit/768dc7d4c41ac3be27c2608de5167a2de6335abf))
* **ui:** add File Info and Advanced tabs to tag editor (phase-8 audit) ([ce942d0](https://github.com/bocan/bocan-music/commit/ce942d034075cb6f517f379fcc4caf83b1ec26e4)), closes [#66](https://github.com/bocan/bocan-music/issues/66)
* **ui:** add Identify Track toolbar button ([#83](https://github.com/bocan/bocan-music/issues/83)) ([cf69fab](https://github.com/bocan/bocan-music/commit/cf69fabfe31f9c87fc801cfab3710fdf0127a647))
* **ui:** add per-field apply-checkboxes for multi-track tag editing ([cc9817c](https://github.com/bocan/bocan-music/commit/cc9817c2c78d7383c9c2a19099808efe4e87a5a5)), closes [#70](https://github.com/bocan/bocan-music/issues/70)
* **ui:** detect LRC timestamps in lyrics tab, save as synced lyrics ([#74](https://github.com/bocan/bocan-music/issues/74)) ([145a6a8](https://github.com/bocan/bocan-music/commit/145a6a874c0c34d11e3f944760ab251009c775a9))
* **ui:** show conflict-resolution banner in TagEditorSheet ([#73](https://github.com/bocan/bocan-music/issues/73)) ([2bde72e](https://github.com/bocan/bocan-music/commit/2bde72e5f568895ecfe613a66dbfed9b4e799e0f))


### Fixed

* **app:** declare playlist-drag UTType in Info.plist, fix conflict log level ([3085d67](https://github.com/bocan/bocan-music/commit/3085d670c85175d67d4be3aafa60ad62497077c2))
* **audio:** ramp bass-boost gain/bypass to prevent audio pop ([#86](https://github.com/bocan/bocan-music/issues/86)) ([e4bb57f](https://github.com/bocan/bocan-music/commit/e4bb57fe06fda6e48e3c1d888646005eeecacbd2))
* **dsp:** improve EQ bypass transitions to prevent audible pops ([f09e2d8](https://github.com/bocan/bocan-music/commit/f09e2d88c562fffe0d10cce1d2ecce2db1a70495))
* **library:** auto-renew stale security-scoped bookmarks on resolution ([317f61c](https://github.com/bocan/bocan-music/commit/317f61cc2f4195c82adf225caa741e75a1e01517))
* **library:** hasCoverArt smart rule checks albums.cover_art_hash not tracks ([e8ab684](https://github.com/bocan/bocan-music/commit/e8ab684426ee80c7056626b00d39cc013de496d4))
* **library:** stamp fileMtime/fileSize after tag write to prevent false-positive conflict ([2340b1e](https://github.com/bocan/bocan-music/commit/2340b1e9c3c8fc5382b7ef56442b9dae9c7ff1df))
* **library:** upgrade http CAA image URLs to https to satisfy ATS ([73856a0](https://github.com/bocan/bocan-music/commit/73856a02824150737cadba20afdb9f240d83ac47))
* **playback:** fire-and-forget nowPlaying to unblock 15s playback delay ([206cd24](https://github.com/bocan/bocan-music/commit/206cd24173a4bc7a6ba69aad06f20d48676abec0))
* **ui,library:** folder-not-found flash + recurring startup conflicts ([5583df3](https://github.com/bocan/bocan-music/commit/5583df3135bd1e30ece3a41244337e6fd97e0ca8))
* **ui,library:** properly fix folder-not-found flash and conflict re-flagging ([ce4767e](https://github.com/bocan/bocan-music/commit/ce4767e92603886dc24618fa380217035c9dc246))
* **ui,persistence:** crash on playlist with duplicate track entries ([9a0fdb9](https://github.com/bocan/bocan-music/commit/9a0fdb9cebec0125564cfd0c10ef8b23cb5b64e9))
* **ui:** acquire security-scoped resource in .fileImporter completion ([#78](https://github.com/bocan/bocan-music/issues/78)) ([fa44a2f](https://github.com/bocan/bocan-music/commit/fa44a2feb20f04e945d03aac6ba9329a73fe1608))
* **ui:** add .accessibilityLabel to TextField in TagFieldRow and IntFieldRow ([#77](https://github.com/bocan/bocan-music/issues/77)) ([bb091d7](https://github.com/bocan/bocan-music/commit/bb091d7992e0058b7d8650a4f9eb83f93940b015))
* **ui:** add .help() to CandidatePickerView buttons ([#83](https://github.com/bocan/bocan-music/issues/83)) ([394d099](https://github.com/bocan/bocan-music/commit/394d099434e0c06fe730f153bc3a45eb1fb1fb74))
* **ui:** add .help() to IdentifyTrackSheet Close button ([#83](https://github.com/bocan/bocan-music/issues/83)) ([43e6a65](https://github.com/bocan/bocan-music/commit/43e6a653f2617f27b247b503a11a1af07a8d6db4))
* **ui:** add .help() tooltip to all ArtworkEditor action buttons ([#82](https://github.com/bocan/bocan-music/issues/82)) ([04d8816](https://github.com/bocan/bocan-music/commit/04d8816911ae8f56e35af11f21c3f32aa16bee16))
* **ui:** add low-confidence warning banner in CandidatePickerView ([#83](https://github.com/bocan/bocan-music/issues/83)) ([bb33629](https://github.com/bocan/bocan-music/commit/bb336291412a19e0a09adee0d781206882a1f125))
* **ui:** Edit Tags button in noMatchView opens tag editor ([#83](https://github.com/bocan/bocan-music/issues/83)) ([07730de](https://github.com/bocan/bocan-music/commit/07730de38b6223f5fbd9df9a6a4a6da346dbb097))
* **ui:** enhance PlaylistSidebarViewModel to handle missing nodes gracefully ([f09e2d8](https://github.com/bocan/bocan-music/commit/f09e2d88c562fffe0d10cce1d2ecce2db1a70495))
* **ui:** guard fieldBinding setter to prevent publish-during-render fault in lyrics tab ([05881ce](https://github.com/bocan/bocan-music/commit/05881ce8278b7549f7267a6fa3566c0cbeb5c65d))
* **ui:** observe sidebar VM in ContentPane so isLoaded triggers re-render ([90f6a34](https://github.com/bocan/bocan-music/commit/90f6a34968562f1dd58bab15f3bcd23f89bd1d61))
* **ui:** refactor TrackTable to simplify scroll view creation ([f09e2d8](https://github.com/bocan/bocan-music/commit/f09e2d88c562fffe0d10cce1d2ecce2db1a70495))
* **ui:** remove duplicate ⌘I shortcut from context menu Get Info button ([#81](https://github.com/bocan/bocan-music/issues/81)) ([d9e2f9b](https://github.com/bocan/bocan-music/commit/d9e2f9bf8ee486bc7cbc9d568bc59f3c81818397))
* **ui:** replace DispatchQueue.main.async with Task in ArtworkEditor.handleDrop ([a7b59c3](https://github.com/bocan/bocan-music/commit/a7b59c3a4a33f7f1978187d8cb1dfd11dfac36bd)), closes [#71](https://github.com/bocan/bocan-music/issues/71)
* **ui:** replace NSOpenPanel.runModal() with .fileImporter() in ArtworkEditor ([#76](https://github.com/bocan/bocan-music/issues/76)) ([b7990ed](https://github.com/bocan/bocan-music/commit/b7990edfd83c5336090f8e9f4c4f5f398e27b670))
* **ui:** streamline TrackTableCoordinator's data handling ([f09e2d8](https://github.com/bocan/bocan-music/commit/f09e2d88c562fffe0d10cce1d2ecce2db1a70495))


### Changed

* **ui:** inject CoverArtFetcher into TagEditorViewModel ([#75](https://github.com/bocan/bocan-music/issues/75)) ([a9cb4cb](https://github.com/bocan/bocan-music/commit/a9cb4cb70baee844b93fbe0ce4313abe9838323b))

## [0.2.0](https://github.com/bocan/bocan-music/compare/v0.1.0...v0.2.0) (2026-05-01)


### Added

* **acoustics:** implement phase 8.5 AcoustID fingerprinting & MusicBrainz auto-tagging ([2228b28](https://github.com/bocan/bocan-music/commit/2228b28d42008413a85c6dceba9e8a9d79b48d4d))
* **albums:** artist + track count + exclude-from-shuffle toggle ([b621b3b](https://github.com/bocan/bocan-music/commit/b621b3b6c784b5fcc3974710b959d35cfb404789))
* **app:** add BocanApp entry point, RootView, resources, and UI test scaffold ([3514516](https://github.com/bocan/bocan-music/commit/351451687da6c6ca991d21a3e0c030a756d55319))
* **app:** expand Playback menu with Next/Previous/Shuffle/Repeat/Stop-After-Current/Clear Queue/Up Next ([6fdbdab](https://github.com/bocan/bocan-music/commit/6fdbdab505d9fbb1eab77b250b177c8b47fe5e18))
* **app:** phase-2 audit fixes [#5](https://github.com/bocan/bocan-music/issues/5) + [#6](https://github.com/bocan/bocan-music/issues/6) — vacuum on quit, iCloud backup at launch ([c005e75](https://github.com/bocan/bocan-music/commit/c005e75cd504def485d685b381abb070311152ce))
* **app:** wire ⌘⇧N to File ▸ New Playlist… ([1132639](https://github.com/bocan/bocan-music/commit/1132639b8acc68ae494f48b42045d48010fcde7d)), closes [#31](https://github.com/bocan/bocan-music/issues/31)
* **audio:** add AudioEngine module and integrate into project structure ([511b965](https://github.com/bocan/bocan-music/commit/511b965d98e7f6e51ddaeaf2119bb272510c38db))
* **audio:** add AudioEngine module with AVFoundation and FFmpeg decoders ([14b98aa](https://github.com/bocan/bocan-music/commit/14b98aa976a647f330543f4650bf5ff63fb21539))
* **audio:** implement Phase 9 DSP chain — EQ, crossfeed, stereo expander, limiter, ReplayGain ([1f09183](https://github.com/bocan/bocan-music/commit/1f091832d370d4afd561a7ac549dccf5dfa13c68))
* **docs:** add post-phase checks for debugging and feature completeness ([6432d16](https://github.com/bocan/bocan-music/commit/6432d16abae80edfc09872ecce69164f374f5579))
* enable column-header sorting on full Songs library ([75ba115](https://github.com/bocan/bocan-music/commit/75ba1157367791df5c6c1cfd6f7eeb422497a651))
* **import:** add media to library — folder picker, file picker, drag-drop, scan banner ([037aa46](https://github.com/bocan/bocan-music/commit/037aa46300ebbe5bb902785761dd0b16d448c2da))
* **library,ui:** sort playlist contents by title / artist / date added ([76122c9](https://github.com/bocan/bocan-music/commit/76122c90ca6fe34bf176a159a7b9ef15e44af1d0))
* **library:** add hasLyrics smart-playlist field ([5ccac49](https://github.com/bocan/bocan-music/commit/5ccac49e2c220e1d51cbc71e647e3d26b6de46aa))
* **library:** add inLastYears smart-playlist comparator ([3b59d85](https://github.com/bocan/bocan-music/commit/3b59d850cc6328d7d30daa4d3854d6154809b3ca))
* **library:** add Library scanning module (FileWalker, ChangeDetector, TrackImporter, FSWatcher, ScanCoordinator, LibraryScanner) ([026d823](https://github.com/bocan/bocan-music/commit/026d82382eb18ab4f782733a8572006b46052b91))
* **library:** add PlaylistService with sparse-position reorder + folders ([6204bcc](https://github.com/bocan/bocan-music/commit/6204bcc649acfbcc10fbc3e3072b1903aac2a1ad))
* **library:** cap smart-playlist group nesting at 3 levels ([133eebb](https://github.com/bocan/bocan-music/commit/133eebbd2200a4c2c78ebad89fd9c6dadeecd5e3))
* **library:** debounce smart playlist observation storms ([a40fc7b](https://github.com/bocan/bocan-music/commit/a40fc7bfa7b9840d0496e4149e623b4330025bc3))
* **library:** forbid smart-playlist refs from in_playlist rules ([94712cd](https://github.com/bocan/bocan-music/commit/94712cd10304141126738ad5b8a46b6c7adcf275))
* **library:** graceful decode of unknown smart-playlist fields ([a91f345](https://github.com/bocan/bocan-music/commit/a91f345d82d74b6294115178f3f58a7793a6712c))
* **library:** implement Phase 7 smart playlists ([b7ffcca](https://github.com/bocan/bocan-music/commit/b7ffcca65a075d04f0ed128f88c3ebabf9d6800d))
* **library:** live FSEvents watcher + move sources to Settings ([54e68ed](https://github.com/bocan/bocan-music/commit/54e68edf1d29d654834b5b27091bc8f73ccec58b))
* **library:** Phase 5.5 – add/remove/rescan media, Track Inspector, force gapless per album ([f796f30](https://github.com/bocan/bocan-music/commit/f796f30b05e906ac51f377ff95f7da083b647117))
* **library:** scaffold playlist import/export (M3U, PLS, XSPF, CUE, iTunes XML) ([12adfd5](https://github.com/bocan/bocan-music/commit/12adfd57cd5233b83cc55c124ce479ea1e638fb2))
* **library:** snapshot mode for non-live smart playlists ([ea56a01](https://github.com/bocan/bocan-music/commit/ea56a01b37e6e33542559d77fc48af551f361a3e)), closes [#48](https://github.com/bocan/bocan-music/issues/48)
* **lyrics:** Phase 11 — lyrics display, editing, and LRClib fetch ([fdc3b20](https://github.com/bocan/bocan-music/commit/fdc3b20021916de7334716585665113af6d0f330))
* **metadata:** add TagLibBridge ObjC++ wrapper and Metadata Swift module (TagReader, ReplayGain, LRCParser, CoverArtExtractor) ([7f3db4f](https://github.com/bocan/bocan-music/commit/7f3db4f6f0e295a352b7a7e97fab16fc2928453c))
* **metadata:** implement full metadata editor (phase 08) ([09d5b41](https://github.com/bocan/bocan-music/commit/09d5b41cf04f73bfbe190dd46f67131dcd7bbe41))
* **metadata:** preserve raw year/date tag text ([cc4e5ed](https://github.com/bocan/bocan-music/commit/cc4e5ed402078bdf3e93ecc00fa9a870b7a460c9))
* **mini-player:** add shuffle toggle to all three layouts ([0fd3263](https://github.com/bocan/bocan-music/commit/0fd326348da39f716da3ffc7b8a40965b91195cf))
* **mini-player:** add track info button and album to compact/square layouts ([11d27b7](https://github.com/bocan/bocan-music/commit/11d27b700d999b1ef53d26769bc83961d37fcf0b))
* **mini-player:** match main player order; add repeat & stop-after toggles ([80807f4](https://github.com/bocan/bocan-music/commit/80807f46d3cfd7abeb02191362e52ef4e6203551))
* **observability:** add AppLogger, LogCategory, Redaction, Telemetry, MetricKitListener ([bd38754](https://github.com/bocan/bocan-music/commit/bd38754d9421127b42c0668e37855f7d6283c189))
* **persistence:** add M012 scrobble dead-letter, unique queue index, submissions table ([f746327](https://github.com/bocan/bocan-music/commit/f74632700b48bf18798f277dd87ed3bca331ffd0))
* **persistence:** add M013 CUE virtual-track columns ([bdfaae1](https://github.com/bocan/bocan-music/commit/bdfaae16c3d623903f3666bc54a0b37d47362042))
* **persistence:** add Persistence module with SQLite/GRDB schema, repositories, FTS, and observation ([418d965](https://github.com/bocan/bocan-music/commit/418d9659306a5379f25a85519a52e75004d7f7c5))
* **persistence:** add playlist kind + accent_color (M007) ([1ddae2b](https://github.com/bocan/bocan-music/commit/1ddae2b2915e4f774bfb262f1cd88a0111db1cc7))
* **persistence:** expose FTS search and smart-folder queries on repositories ([dc8d65b](https://github.com/bocan/bocan-music/commit/dc8d65b1de57894f9215185eb8845dac293e9abe))
* **persistence:** M002 migration — library_roots table and Track phase-3 fields ([70567b1](https://github.com/bocan/bocan-music/commit/70567b1a68b128c5d6f673279e6ac011e49746d8))
* **playback:** add Playback module — queue, shuffle, repeat, gapless, history, persistence ([07d406e](https://github.com/bocan/bocan-music/commit/07d406ec1f032b72f22240933630216d15d67386))
* **playback:** add Route, RouteManager, and CoreAudio output-device observer ([d2f06e1](https://github.com/bocan/bocan-music/commit/d2f06e15f7df4b3ead0fb8d7cdaed3971239468d))
* **playback:** expose ScrobbleSink hook from PlayHistoryRecorder + QueuePlayer ([a1ea1ca](https://github.com/bocan/bocan-music/commit/a1ea1cafbbec87b9228c9d98c429d50b05f1fb30))
* **playback:** persist and restore playback position across launches ([f0dfa32](https://github.com/bocan/bocan-music/commit/f0dfa3289af704b1d45894e47cd9cffffe3f09fc))
* **playback:** Phase 5 – stop-after-current, playAlbum/playArtist, context menus, NowPlayingTests, gapless fixtures ([1dfc97b](https://github.com/bocan/bocan-music/commit/1dfc97bde712858d02b684a8fac1eb84fe84c5d2))
* **playlists:** add smart reshuffle seed and creation-flow parity ([9ccd43a](https://github.com/bocan/bocan-music/commit/9ccd43a2fc7023df6e08cfd2fb35433ffc8ec2c6))
* **queue:** show proper title/artist/genre in Up Next; fix percent-encoded filenames ([53f9d41](https://github.com/bocan/bocan-music/commit/53f9d417323d0432aff5df8ee6742d791a470887))
* **scrobble:** add Scrobble module with rules, providers, queue worker, service ([389b2e3](https://github.com/bocan/bocan-music/commit/389b2e369a236a59b960eb7796d498116c5bbf34))
* **scrobble:** send now-playing on track start ([4a9b42a](https://github.com/bocan/bocan-music/commit/4a9b42a4d162f7d3464f0f904f99a75ac115903c))
* **settings:** add Smart Playlists preferences section ([5f7a003](https://github.com/bocan/bocan-music/commit/5f7a003b45ecfde962198ed0ec39002ac0e56a07))
* **settings:** add VS Code settings for terminal usage ([9f9c78f](https://github.com/bocan/bocan-music/commit/9f9c78faacf2798fe20f3dfed967e66e0fcd1c25))
* **smart-playlists:** implement true snapshot mode with refresh timestamp ([7ae77a0](https://github.com/bocan/bocan-music/commit/7ae77a07b4d2d0889f4ff592213b362f2c2cf9c0))
* **tracks:** improved column layout, default sort, and column persistence ([2f8bc9e](https://github.com/bocan/bocan-music/commit/2f8bc9e8355e1e902ed047a9e182efb8c2bf51cb))
* **ui:** add AirPlay route picker to now-playing strip ([6cdd9ff](https://github.com/bocan/bocan-music/commit/6cdd9ffc1bb90c588582d7f176a64689109d71b8))
* **ui:** add Sample Rate column to Songs table ([a683b8d](https://github.com/bocan/bocan-music/commit/a683b8da288223a0c8b41cf1e44c091ebeaf306a))
* **ui:** add UI module with library browser, search, and now-playing strip ([6cd1194](https://github.com/bocan/bocan-music/commit/6cd119465ffd6623c403ed554e58a487761981a1))
* **ui:** animated bouncing-bars now-playing indicator in QueueView ([02c1ce6](https://github.com/bocan/bocan-music/commit/02c1ce656755f99282b5148d5e6de956bde7022f))
* **ui:** confirmation alerts before Remove from Library / Move to Trash (Phase 5 audit) ([3795557](https://github.com/bocan/bocan-music/commit/3795557950d9f17b98aa40bf8b98b9b7dcac7d4f))
* **ui:** fire track-change notifications when app is in background ([4554240](https://github.com/bocan/bocan-music/commit/4554240c855a491717899621cb7704afc6275a28))
* **ui:** implement Phase 10 — mini player, speed control, sleep timer, settings window ([7e32d1c](https://github.com/bocan/bocan-music/commit/7e32d1caa02a848025b9c00d7fe156e1578680c5))
* **ui:** manual playlist sidebar, detail view, and creation sheets ([c8bac16](https://github.com/bocan/bocan-music/commit/c8bac167231d76e8fc601386a9feac9abf0fd5e0))
* **ui:** mini player window toggling + menu bar extra wiring ([69b68bc](https://github.com/bocan/bocan-music/commit/69b68bc799d4ca17c4856738fc14ec49f7a41844))
* **ui:** move scan progress to Library settings ([9ff67e9](https://github.com/bocan/bocan-music/commit/9ff67e967649ff14bee9967541e3d4f4e73cceae))
* **ui:** new Songs table columns and Go-to context menu ([5f3764b](https://github.com/bocan/bocan-music/commit/5f3764b9e09a2ec5e7aded8aeefd237fe5263adb))
* **ui:** per-field opt-in selection for AcoustID identify sheet ([5d6b86a](https://github.com/bocan/bocan-music/commit/5d6b86a256f69ec3f6ccf42cdd8ac0701d13c626))
* **ui:** persist expanded playlist folders in UIStateV2 ([10e92b1](https://github.com/bocan/bocan-music/commit/10e92b16a9646afe897c976a34be61a64bf5c1b1))
* **ui:** persist Songs table column customization across launches ([c968afc](https://github.com/bocan/bocan-music/commit/c968afc6ba75dd10f1042f7b533df8cdbbc36085))
* **ui:** Phase 10 polish + fix @AppStorage startup freeze ([5629308](https://github.com/bocan/bocan-music/commit/56293087c9b59affcce8cd9efd70bfbab4af53d5))
* **ui:** playlist cover art mosaic, user cover, and accent colour ([d164107](https://github.com/bocan/bocan-music/commit/d16410718b70329e63831f59b554ae097e9c2828))
* **ui:** playlist drag-and-drop reparent to folder ([05073be](https://github.com/bocan/bocan-music/commit/05073bea3239fbeb9d241c3fed723383e14451e8))
* **ui:** playlist import/export sheets and menu commands ([da10c4a](https://github.com/bocan/bocan-music/commit/da10c4abfd3e40b52806f1aa52943b6e62dfd091))
* **ui:** playlist picker for smart-playlist membership rules ([bfe35cc](https://github.com/bocan/bocan-music/commit/bfe35cc3b00bfd837607611d6ca93b106883dd82)), closes [#49](https://github.com/bocan/bocan-music/issues/49)
* **ui:** polish playlist and smart-playlist creation flows ([7d43a1b](https://github.com/bocan/bocan-music/commit/7d43a1bab3d4f1fcf40a911a591f7345a1705bd3))
* **ui:** redesign Get Info window ([f85d0a2](https://github.com/bocan/bocan-music/commit/f85d0a2a773d326c6b179625a45756686bc38dfd))
* **ui:** richer Up Next row context menu ([6fdbdab](https://github.com/bocan/bocan-music/commit/6fdbdab505d9fbb1eab77b250b177c8b47fe5e18))
* **ui:** route playlist folders to dedicated PlaylistFolderView ([a5cd060](https://github.com/bocan/bocan-music/commit/a5cd0600f81a98dee3d365168f7ed1c03f6400be))
* **ui:** scrobble settings, connect sheet, app wiring ([eb9a1a4](https://github.com/bocan/bocan-music/commit/eb9a1a4b13267d913eff2215b6dba98dee17aae2))
* **ui:** toast on Re-scan success, error sheet on failure (Phase 5.5 audit M2) ([8551904](https://github.com/bocan/bocan-music/commit/8551904715c4d0f013db1e38fce704ab5ebed02b))
* **ui:** update app name and copyright in Info.plist; add settings.local.json for permissions ([8a9a0c1](https://github.com/bocan/bocan-music/commit/8a9a0c1c545cc46e4592bb9ec09e8aa480dc02d1))
* **ui:** wire drag-reorder for manual playlist tracks ([cef2b9b](https://github.com/bocan/bocan-music/commit/cef2b9b0799c5aab10b8ab486c5f3b6fb02ab1a0)), closes [#30](https://github.com/bocan/bocan-music/issues/30)
* **ui:** wire QueuePlayer — Up Next view, transport controls, context menus ([6b788ad](https://github.com/bocan/bocan-music/commit/6b788adf162c860dce6105ccefed1078b76fcc48))
* **ui:** wire up SleepTimerMenu Custom… button ([e334587](https://github.com/bocan/bocan-music/commit/e334587d5508f49e0505b00ce595f6f4b49a95e8))
* use bundled AppIcon.icns for the app icon ([a13abfb](https://github.com/bocan/bocan-music/commit/a13abfb13102e8165d99b3421d9e01ffaa7d8161))
* **visualizer:** add fullscreen triggers — pane button + ⌘⇧F menu item ([3834313](https://github.com/bocan/bocan-music/commit/383431308ede19c82d692c8f2e1809807a740d4d))
* **visualizer:** implement Phase 12 — audio visualizer with Metal particle system ([83d25ad](https://github.com/bocan/bocan-music/commit/83d25adbbc5c18e5cc05b88d35f77720ad50d8b9))


### Fixed

* **acoustics:** bundle libchromaprint and add Homebrew sandbox exception ([ebab225](https://github.com/bocan/bocan-music/commit/ebab225381403bdec33a8498dca146c1bf8e542d))
* **acoustics:** correct capitalized(with:) label in titleCased helper ([d084814](https://github.com/bocan/bocan-music/commit/d084814852c6e0c55960d995c1d36cf47eff831e))
* **acoustics:** patch fpcalc rpath to resolve libchromaprint from Homebrew ([e6dc546](https://github.com/bocan/bocan-music/commit/e6dc54607521775995d3f2bce0562ad5c5c797a3))
* **acoustics:** self-contained fpcalc bundle + AcoustID bug fixes ([edd9885](https://github.com/bocan/bocan-music/commit/edd9885f2edef4e773c40bfc804df0f8d437cd98))
* **acoustics:** wire fpcalc binary, AcoustID key, and Secrets.xcconfig into build ([40d3d28](https://github.com/bocan/bocan-music/commit/40d3d288f571614c5dc05ba45ecd688c5401fef0))
* **app:** declare Local Network usage and Bonjour services for AirPlay ([cd4f57e](https://github.com/bocan/bocan-music/commit/cd4f57ee5851c0609192ced3ce04efd51592553f))
* **app:** raise Task.detached priority to .userInitiated to prevent startup freeze ([2c671f5](https://github.com/bocan/bocan-music/commit/2c671f5285412192a513d584c3f7f87a4a00d3fc))
* **app:** resolve MainActor deadlock and Swift 6 Sendability in app init ([7fa5c85](https://github.com/bocan/bocan-music/commit/7fa5c85dda8a1e3ccd297cc2570029bdc92b5439))
* **app:** stop CPU runaway and restore tracks view ([ee108a3](https://github.com/bocan/bocan-music/commit/ee108a330dafa2d671fb9f34c18bf3c24e2dc2e9))
* **audio:** add userInitiated executor to FFmpegDecoder ([9794760](https://github.com/bocan/bocan-music/commit/97947609e54d3a4716fca10443ae5eb6c3bb1794))
* **audio:** anti-pop fades, stereo-layout helper, insertion-point protocol ([0926ea5](https://github.com/bocan/bocan-music/commit/0926ea561c6ac2f8efbffb0b2606f56adbc1c75d))
* **audio:** convert AVFoundationDecoder to actor at userInitiated QoS ([0cd4c7c](https://github.com/bocan/bocan-music/commit/0cd4c7c70ee9f8eb0e041c69732a33f7df8dc059))
* **audio:** don't crash on negative frame delta in AVFoundationDecoder ([7656e70](https://github.com/bocan/bocan-music/commit/7656e70df077c3191f5c38f68d162404b855c74f))
* **audio:** fix ffError lint violations — optional_data_string_conversion, trailing_closure, file_length ([d03ad2a](https://github.com/bocan/bocan-music/commit/d03ad2ab950a057d98665465d11a947b734e793d))
* **audio:** guard empty sample input in EBUR128 and ReplayGain analyzer ([deca1b2](https://github.com/bocan/bocan-music/commit/deca1b25ed25dd994b399c8777beb6d71c478c16))
* **audio:** lower AudioEngine actor QoS to default to avoid priority inversions ([a355dae](https://github.com/bocan/bocan-music/commit/a355dae507b1745f9375e6a8844ae5bd94090cfe))
* **audio:** move playerNode reconnection before engine.prepare() ([ac205cc](https://github.com/bocan/bocan-music/commit/ac205ccf88c88931c8854702b5b5adbc1300af07))
* **audio:** reconnect full playerNode→eq→mixer chain at hardware rate ([2d9eee9](https://github.com/bocan/bocan-music/commit/2d9eee9231e825d945003487ec6037611ef10b0f))
* **audio:** reconnect playerNode at hardware rate after engine.prepare() ([89d95a6](https://github.com/bocan/bocan-music/commit/89d95a615dc4953bf3f95cadfd37c77c9e703715))
* **audio:** resample decoded buffers to hardware rate in BufferPump ([5c662d9](https://github.com/bocan/bocan-music/commit/5c662d97308decfc8ce17d958de8c50ddb744665))
* **audio:** resolve AVAudioFormat Sendable error and deprecated String(cString:) warning ([500ee34](https://github.com/bocan/bocan-music/commit/500ee34092796da8ddb2069d1ce7c531bd4fdb56))
* **audio:** resolve engine-not-running, pump deadlock, and resume judder ([01bc19a](https://github.com/bocan/bocan-music/commit/01bc19a38841f1c7600831c6b93d318ba9f3dfd8))
* **audio:** return Bool from Task closures in AudioTapTests for Swift 6 Sendable ([448a23e](https://github.com/bocan/bocan-music/commit/448a23ec516c95aae198f40410b35d1b1d450d6b))
* **audio:** silence Swift 6 Sendable-capture warning in FormatConverter ([97d3bf6](https://github.com/bocan/bocan-music/commit/97d3bf64934321ebea473ce95192e71f106ccadd))
* build errors in TrackTable + coordinator for Swift 6 strict concurrency ([639dbc4](https://github.com/bocan/bocan-music/commit/639dbc40c448a1b0b2a86469dd98bf70e676fdcf))
* **build:** bundle Resources into app, declare Library dependency ([1cf639d](https://github.com/bocan/bocan-music/commit/1cf639d82ce890075a3f15449e2f60ddcda88782))
* **build:** rewrite [@rpath](https://github.com/rpath) refs to [@loader](https://github.com/loader)_path in bundle-fpcalc script ([b48fec9](https://github.com/bocan/bocan-music/commit/b48fec9ed521a292bae4a05c29199216514a54db))
* **build:** run xcodegen generate after bundle-fpcalc ([1cc07cd](https://github.com/bocan/bocan-music/commit/1cc07cdceb5fdfd6ae51a06df2bc38ab974e2246))
* column-header sort in NSTableView TrackTable ([d43e2b3](https://github.com/bocan/bocan-music/commit/d43e2b3d36a5f0b846a434fc589cc24ffac3e67e))
* **docs:** update minimum macOS version to 26.0 (Tahoe) ([d122566](https://github.com/bocan/bocan-music/commit/d1225661b70c1cfa5e09ba4540cb0dd07429a375))
* **dsp:** equaliser band sliders now persist and update the engine ([ef51f4c](https://github.com/bocan/bocan-music/commit/ef51f4c8e5207d392adbf00395ccc36bbbf1c75b))
* **import:** resolve scan infinite spinner, [@retroactive](https://github.com/retroactive) conformances, nonisolated warning ([f3194ae](https://github.com/bocan/bocan-music/commit/f3194ae6fc778c5509a872250d7a662b49ca0028))
* **library:** allow tag editing for files added as individual roots ([32c8d49](https://github.com/bocan/bocan-music/commit/32c8d498537f7698962261c107f2074cdad7fca7))
* **library:** canonicalize symlinks via realpath in quick-scan seed ([26fe1d8](https://github.com/bocan/bocan-music/commit/26fe1d8fdc8c8fb78240ce7f7a1d87ed185ee289))
* **library:** disabled tracks disappear from FTS search; Remove From Library preserves search ([1ebc627](https://github.com/bocan/bocan-music/commit/1ebc627e8c08cc6b0098de861a70f26f7f1dafb7))
* **library:** handle unknown smart criteria enums safely ([e0237e5](https://github.com/bocan/bocan-music/commit/e0237e586245d31ccbfdecd65c3c6b49e445ea4c))
* **library:** keep security scopes active for the duration of a scan ([38ec74c](https://github.com/bocan/bocan-music/commit/38ec74c47953cad831f86d9cd2776fc4267107ad))
* **library:** link cover art to albums, not just tracks ([2fc121b](https://github.com/bocan/bocan-music/commit/2fc121bd61647bbc0da23f1f4b828dca2aca8d9a))
* **library:** phase-3 audit H6 — multi-value tags + extended_tags column ([b1cdda6](https://github.com/bocan/bocan-music/commit/b1cdda6aab40a73ae10b000033425cbea53912be))
* **library:** phase-3 audit high fixes (H1-H5, H7, H8) ([8ec8e4e](https://github.com/bocan/bocan-music/commit/8ec8e4ec6977964a562e30975697579616124704))
* **library:** phase-3 audit medium fixes (M1-M4) + L4 a11y ([cbae7fb](https://github.com/bocan/bocan-music/commit/cbae7fb6bc181f18bd63b77a0e5bfa40cdebaabc))
* **library:** re-enable user-edited tracks on rescan ([00c0bdc](https://github.com/bocan/bocan-music/commit/00c0bdc195d93cd228ddd7bf28106e570221c74d))
* **library:** register UserDefaults defaults for all @AppStorage keys ([dea4212](https://github.com/bocan/bocan-music/commit/dea42128e6f0d8af7bc18433b108eb56d72c39a5))
* **library:** remove root soft-deletes tracks; FSEvents triggers UI reload ([a921100](https://github.com/bocan/bocan-music/commit/a92110018a2ee4a3f95fffb4329000bf03d2f97d))
* **library:** repair FSWatcher event delivery; clean Library warnings ([7c1ffa5](https://github.com/bocan/bocan-music/commit/7c1ffa5012fdd3581729744cdfaac564fc758335))
* **library:** replace deprecated String(cString:); restrict ARCHS to arm64 ([6035c51](https://github.com/bocan/bocan-music/commit/6035c515c13bb8b96bc88a6e20f60de54ec72839))
* **library:** rescan security scope, disabled filter, gapless URL, inspector window ([fd31970](https://github.com/bocan/bocan-music/commit/fd319708b0f236fb234ba37033777b5da935faa9))
* **library:** scope change-detection to scanned roots only ([e4327ef](https://github.com/bocan/bocan-music/commit/e4327ef057cfeb4faa34467f2a8429ab227ff341))
* **library:** skip redundant DB reads for smart playlists; suppress cancel error ([eb17840](https://github.com/bocan/bocan-music/commit/eb17840e9bebae48738721286efe1b9eedb01a36))
* **library:** smart playlists exclude disabled tracks ([09efdca](https://github.com/bocan/bocan-music/commit/09efdcafdd3724e6c463c9447c8e4102777be122))
* **library:** Unicode-aware case-insensitive text comparators ([3d41284](https://github.com/bocan/bocan-music/commit/3d412846c9339fa475a97809844ddaa85e65decf))
* **library:** Unrated preset matches NULL and 0 ratings ([7f82670](https://github.com/bocan/bocan-music/commit/7f82670912d782f3edc7d1b37474f4e78a3864ad))
* **lint:** resolve all pre-existing SwiftLint violations ([ee9b5fa](https://github.com/bocan/bocan-music/commit/ee9b5fa807b02147e6da78f51873a61d049acd91))
* **lyrics:** move Show Lyrics to Window menu, fix LRClib bypass, implement file embed ([b4f530d](https://github.com/bocan/bocan-music/commit/b4f530d89f3416e3af86e5b19a947479f86ab0b9))
* **lyrics:** update non-goals section to clarify translation status ([547c469](https://github.com/bocan/bocan-music/commit/547c4699e82fb1f95fa0b60e511dd9a2ed88674e))
* **lyrics:** wire LRClib auto-fetch on track change ([d0d1352](https://github.com/bocan/bocan-music/commit/d0d13523d9da72b0f655e4000042b3c5946b95c6))
* **menu,lyrics:** stop menu redraw; source priority; auto-show pane ([303e584](https://github.com/bocan/bocan-music/commit/303e584bc4526a454fa308f1189331fe02c9b062))
* **menu:** extract commands to Commands struct to stop menu bar flashing ([14db0dc](https://github.com/bocan/bocan-music/commit/14db0dcbef931e3c662188ffa7d91a5bdbcd5ad7))
* **metadata-editor:** Get Info shows correct rating, loved, and excluded-from-shuffle ([f8237ed](https://github.com/bocan/bocan-music/commit/f8237edc5f06de1a0c58696a9a7027bb233db068))
* **metadata,library:** phase-3 audit critical fixes (C1, C2, C3) ([d9d409b](https://github.com/bocan/bocan-music/commit/d9d409b13db65407ca537053fad8178f45e486e5))
* **mini-player:** increase compact layout height to 130 pt ([f6dafef](https://github.com/bocan/bocan-music/commit/f6dafefc20b176cfdff112dfa31b13f921dafb38))
* **mini-player:** raise main window when info button is clicked ([fc1b012](https://github.com/bocan/bocan-music/commit/fc1b012fa06cd5c0d5c97e9f043a5c5cc9e898ef))
* **now-playing:** show current track title/artist/artwork during playback ([ef7f2df](https://github.com/bocan/bocan-music/commit/ef7f2dfbfaabe4b4ce6557de305112009d04e641))
* **observability:** remove test for MXMetricPayload which is unavailable on macOS ([c93c10d](https://github.com/bocan/bocan-music/commit/c93c10d42ba84b732db8e3baf058e94b06ddd009))
* **observability:** remove unavailable MXMetricPayload on macOS and fix OSSignpostIntervalState Sendable ([f95a01a](https://github.com/bocan/bocan-music/commit/f95a01a7132a6958a3f55ce97924ae8592813ce9))
* **persistence:** phase-2 audit fixes [#1](https://github.com/bocan/bocan-music/issues/1)–[#4](https://github.com/bocan/bocan-music/issues/4), [#6](https://github.com/bocan/bocan-music/issues/6), [#7](https://github.com/bocan/bocan-music/issues/7), [#17](https://github.com/bocan/bocan-music/issues/17) ([be6bcc9](https://github.com/bocan/bocan-music/commit/be6bcc9ecb44c413230f47b45c3a176a227b17cf))
* **persistence:** pin ValueObservation.start to non-MainActor scheduler ([13695e1](https://github.com/bocan/bocan-music/commit/13695e1e39ea3f09d9641753ab34870f028fb97d))
* **persistence:** update migration test assertions for M002 ([c9cd53c](https://github.com/bocan/bocan-music/commit/c9cd53cf93856e07385356d1e8cc4308f52763b1))
* **phase-1:** debug audio view, WavPack fixture, TSan scheme patch ([50ca5b9](https://github.com/bocan/bocan-music/commit/50ca5b93c77ec4a030642c48862703f83216f732))
* **playback:** auto-load queue item on play, root-scope fallback for nil bookmarks, play-all from library ([54f2fff](https://github.com/bocan/bocan-music/commit/54f2fffdbfceecc9af535f7b3c8e42aba33ec34f))
* **playback:** credit outgoing play on gapless handoff so it scrobbles ([454c9c2](https://github.com/bocan/bocan-music/commit/454c9c2d0ff9c82715d61686e20a2a3c7b1b88e8))
* **playback:** drop redundant 'await' on non-async engine.state access ([7bbdf3e](https://github.com/bocan/bocan-music/commit/7bbdf3e5afc130a9f041601a0d90537846a08957))
* **playback:** fallback to root bookmark when per-file bookmark is stale ([766502f](https://github.com/bocan/bocan-music/commit/766502f0958161b44bc05e3604d1a1e1f42478f6))
* **playback:** forward button, auto-repeat, gapless sandbox scope, UI sync ([7df5457](https://github.com/bocan/bocan-music/commit/7df5457a4da11639c7ff3689e25258c0244565ff))
* **playback:** guard against double-advance when gapless transition + stale .ended race ([4bc9da9](https://github.com/bocan/bocan-music/commit/4bc9da938b140dd173c92100361e876ff0071213))
* **playback:** harden bookmark fallback in QueuePlayer ([3c90c7a](https://github.com/bocan/bocan-music/commit/3c90c7a63ad981ec2afe903ddafc05998667aca2))
* **playback:** honour gapless settings and detect missing restored items ([95ac08f](https://github.com/bocan/bocan-music/commit/95ac08f5c41fd662cb345c54c5d341697cc3e4b3))
* **playback:** log stale root bookmark refresh failure instead of silencing ([8cfa1c9](https://github.com/bocan/bocan-music/commit/8cfa1c9a45208b7e509b57ff8e344cee478ee4f8))
* **playback:** pre-shuffle items before queue load so first track is random ([3475f8f](https://github.com/bocan/bocan-music/commit/3475f8f150d0079f43afa1a14c4ca69f2ed738ea))
* **playback:** prevent double-song, stale-queue, and forward-button failures ([17cbd7d](https://github.com/bocan/bocan-music/commit/17cbd7d30f7f88536fcd8db97bb29186e831f46f))
* **playback:** queue full library on track play; wire volume slider to engine ([16ff006](https://github.com/bocan/bocan-music/commit/16ff006b7a29fe600e81b4295e4265337936e7cb))
* **playback:** replace lastGaplessAdvanceItemID with timestamp settle window ([970dc4f](https://github.com/bocan/bocan-music/commit/970dc4f67d278dcddac127a96c83544390b6aa6f))
* **playback:** restart exhausted queue on play; fix 1-item queue race; fix empty symbol fault ([46a78bc](https://github.com/bocan/bocan-music/commit/46a78bc488f17e3baa9ee95a3bb6695182e1e3a0))
* **playback:** root bookmark fallback was never matching due to URL vs path comparison ([e6a80b7](https://github.com/bocan/bocan-music/commit/e6a80b7d4d969c0294ac557eb1a953df46c0625e))
* **playback:** stop queue wrapping to index 0 on forward; add now-playing indicator ([08976c6](https://github.com/bocan/bocan-music/commit/08976c64ac3bc6361ccc5a1da2b48a87dabb0511))
* **plist:** remove duplicate CFBundleIconFile key ([7ad7402](https://github.com/bocan/bocan-music/commit/7ad7402ec32a51949802db07eee9ef4834c9932a))
* prevent spurious queue.replace racing with track-end callbacks ([2f4e3cd](https://github.com/bocan/bocan-music/commit/2f4e3cd83548c1ae1df050e8306f1b4304949977))
* **project:** disable sandbox/hardened-runtime on UITests target to fix ad-hoc signing mismatch ([0039f30](https://github.com/bocan/bocan-music/commit/0039f30eaaf47a2dcb5f0a8f3e152f5653c0e762))
* **project:** update LastUpgradeCheck and MACOSX_DEPLOYMENT_TARGET values ([36cb2bd](https://github.com/bocan/bocan-music/commit/36cb2bd99c168b771eaa47d5d4d5bc7a5e61c499))
* resolve Sendable warning in FormatConverter and pause blert ([4a657cf](https://github.com/bocan/bocan-music/commit/4a657cf0465fe328d462ea18a75e101398604c67))
* run AudioEngine and BufferPump actors at user-initiated QoS ([2688f4d](https://github.com/bocan/bocan-music/commit/2688f4dbb39b1556692e172acdd2aa75d8a3aa13))
* **search:** correct reactivity, focus loss, and post-navigation state ([83fd515](https://github.com/bocan/bocan-music/commit/83fd5155b6d41206ece97c6c5e47de66bcbaaf6b))
* **search:** prefix matching per token; fix artwork frame in result rows ([a3b82ca](https://github.com/bocan/bocan-music/commit/a3b82ca250b2172b7a0d5bd4a7a37f158fcd06d4))
* **search:** stable focus via overlay; artist name + artwork in track rows ([b6d159d](https://github.com/bocan/bocan-music/commit/b6d159df29c69c72061c4d41dcf538aa69e80a43))
* **search:** use .searchable() to permanently fix toolbar focus ([0b9fa81](https://github.com/bocan/bocan-music/commit/0b9fa81e23d33a70bce6ed238b92609d95863b72))
* **smart-playlists:** show integer stepper for inLastDays / inLastMonths ([d4eac1c](https://github.com/bocan/bocan-music/commit/d4eac1c4ae818f376ba11da7ab13d1491956780a))
* speed selector 1x corruption and playlist click passthrough ([e829b39](https://github.com/bocan/bocan-music/commit/e829b3978b42857bb7635c276194cd79b50b8c2c))
* **tag-editor:** normalise artist/album FKs on save; fix cover art, reload, and UI polish ([d81e1b4](https://github.com/bocan/bocan-music/commit/d81e1b46ea720ae3613b1b79497d0cd40ad10c3c))
* **tests:** fix snapshot flakiness under --enable-code-coverage ([9ff1ef3](https://github.com/bocan/bocan-music/commit/9ff1ef32009fa1b5c73271c78e8b44117812995b))
* **tooling:** disable modifier_order lint rule to resolve SwiftFormat/SwiftLint conflict on nonisolated ([aa59730](https://github.com/bocan/bocan-music/commit/aa59730f9b289d02f1a75d67fb3bb74b934dd385))
* **tooling:** remove stale result bundle before test and add pipefail to Makefile ([c97b3c7](https://github.com/bocan/bocan-music/commit/c97b3c737576eb41b20fee7c1472337ce06679e3))
* **tracks:** bump UIState key to v2 to clear persisted addedAt sort ([f45d83c](https://github.com/bocan/bocan-music/commit/f45d83cd9319f0663a801fefcf3ba8626d6057a4))
* **ui,audio:** per-band spectrum normalization; fix UI test deps ([0ee4721](https://github.com/bocan/bocan-music/commit/0ee4721986d2e8cf4efad5422f72b42fc36da00b))
* **ui:** add @MainActor to notification delegate callbacks; add diagnostic logging ([369c02e](https://github.com/bocan/bocan-music/commit/369c02e02e05df010dd839c5f36f724d4dbc8f70))
* **ui:** add hover text and accessibility metadata for normal playlist controls ([d3dd773](https://github.com/bocan/bocan-music/commit/d3dd773bbd3648fe8a8dc9e20440073b4cd27a60))
* **ui:** add hover text and accessibility metadata for smart rule editor controls ([7f6cd5a](https://github.com/bocan/bocan-music/commit/7f6cd5a650a3021b898f3d68f1d5e030cbee1fe1))
* **ui:** announce Up Next sidebar row is also a drop target (Phase 5 audit L4) ([7671e28](https://github.com/bocan/bocan-music/commit/7671e287808483a7c8b230840f67e533212fbdcb))
* **ui:** attach playlist sheets to PlaylistSidebarSection; wire Add to Playlist menu ([6806f37](https://github.com/bocan/bocan-music/commit/6806f37c18f0343a8167c8516a2431a93b39e552))
* **ui:** clarify Add Files / Add Folder picker copy (Phase 5.5 audit L1) ([64ce199](https://github.com/bocan/bocan-music/commit/64ce1993b295a5c576c17e3739a1c527ad119a02))
* **ui:** clearer ScanBanner summary wording with locale-aware numbers (Phase 5.5 audit M1) ([535c97e](https://github.com/bocan/bocan-music/commit/535c97eaadec56c6ad811ef20a396822afa4cf0a))
* **ui:** copy artwork to temp dir before creating UNNotificationAttachment ([e6759ff](https://github.com/bocan/bocan-music/commit/e6759ff9b46f71092e808e49ce664cbd1a08bb03))
* **ui:** correct database filename in Reveal in Finder button ([8532fc8](https://github.com/bocan/bocan-music/commit/8532fc8b41c5a990634b83edeada5e60b844bb53))
* **ui:** cover art, self-load races, publishing warnings, styled artists/genres ([1622b9e](https://github.com/bocan/bocan-music/commit/1622b9e6dc11f0168d1f0ae7f6c3fefd67dc4c91))
* **ui:** currently-playing row now highlights live, drop waveform icon ([9e92952](https://github.com/bocan/bocan-music/commit/9e929523840e0bc910fcac2cd1f0c615042410c3))
* **ui:** date-based default smart playlist names with sibling collision suffix ([df25722](https://github.com/bocan/bocan-music/commit/df25722b176b4b419bef0e0dbd78ccd261da6a8e))
* **ui:** defer onDidDelete to next tick to prevent crash during sheet dismiss ([571871e](https://github.com/bocan/bocan-music/commit/571871e18bf0e1a975ad8d7ab9855c0c6abc1913))
* **ui:** defer selection publish in tableViewSelectionDidChange ([17907da](https://github.com/bocan/bocan-music/commit/17907daca3f9b0b88f810d60a1f897bd423b943e))
* **ui:** drag tracks to playlists, move-to-folder menu, confirm recursive delete ([7a44cd0](https://github.com/bocan/bocan-music/commit/7a44cd0bb70a7fbfe2ebe04e0bdd3d626650fba7))
* **ui:** finish Phase 5 queue UX (drop-on-Up-Next, opt-dbl-click, missing items) ([0e6c39d](https://github.com/bocan/bocan-music/commit/0e6c39d0a36c783417e33c7a95810779bd1254ed))
* **ui:** fix new-playlist-from-selection adding tracks and double-commit guard ([b07acc5](https://github.com/bocan/bocan-music/commit/b07acc5423c6cb1bdf22bd39c41a997ef978b57a))
* **ui:** hoist playlist sidebar sheets onto parent List ([819ceeb](https://github.com/bocan/bocan-music/commit/819ceebe6a73bc4af8114a6ffa163862bd6f994c)), closes [#63](https://github.com/bocan/bocan-music/issues/63)
* **ui:** keep Artwork strictly square regardless of image aspect ([db7fc12](https://github.com/bocan/bocan-music/commit/db7fc12bcc423e2f3087d97b7c32bb596828dd0c))
* **ui:** live watch toggle, transport hints, album multi-select & info, playlist menu ([e7bba30](https://github.com/bocan/bocan-music/commit/e7bba3072a905a51e44edcb0f7779adaed1e521f))
* **ui:** make Track menu items reactive; fix sandbox file access in tag editor ([e0afdad](https://github.com/bocan/bocan-music/commit/e0afdade7b5b33ad2ff1669c3adb2375381ae27d))
* **ui:** move Folders sidebar section below Playlists ([0f8c937](https://github.com/bocan/bocan-music/commit/0f8c9373b8eff0d2caf5d7a30d1c9569c7ec0b8e))
* **ui:** offer permanent-delete fallback when trash fails (Phase 5.5 audit M3) ([c97f22f](https://github.com/bocan/bocan-music/commit/c97f22fbf8810d2c7fe86af9d8adb9de8ac0f18e))
* **ui:** patch album in-memory instead of full reload on settings toggle ([e3d4f03](https://github.com/bocan/bocan-music/commit/e3d4f03a10df391df53b37b420ba10289238492c))
* **ui:** persist sidebar width, add Album shuffle, wire ⌘F to search ([208acb5](https://github.com/bocan/bocan-music/commit/208acb557ba094c4a908bd51d836b0d137f49608))
* **ui:** prevent hang when sorting large Songs table ([491634a](https://github.com/bocan/bocan-music/commit/491634af766f34e0e0486266d75f9f262e8af596))
* **ui:** prewarm playlist sheet host to reduce first-surface audio hitch risk ([b7ec875](https://github.com/bocan/bocan-music/commit/b7ec8752aa8b465b03062353fea9c963a4f7ce95))
* **ui:** prewarm smart playlist sheets to reduce first-mount audio hitch risk ([74ee75b](https://github.com/bocan/bocan-music/commit/74ee75b4e23060f7eba997d2ea81591a43c01502))
* **ui:** QueueRow accessibility hint + double-click activation (Phase 5 audit L5) ([c744884](https://github.com/bocan/bocan-music/commit/c7448845c556a09aeb73bcc850319efcd627c856))
* **ui:** QueueView empty state offers Add-Music-Folder on fresh install (Phase 5 audit L*) ([39602a3](https://github.com/bocan/bocan-music/commit/39602a332e7b4eb2f4878595196837c2c24aeb27))
* **ui:** re-selection dead zone, UI test window query, cheap artist track count ([fe5c40a](https://github.com/bocan/bocan-music/commit/fe5c40aadb6ce067600cfa4b12b2fff666c9795b))
* **ui:** remove .onDrag from Table cell — breaks row hit-testing ([fdb989a](https://github.com/bocan/bocan-music/commit/fdb989a08067ad7d570bb9859797c3d55217aa89))
* **ui:** remove auto-injected 'Mini Player' item from Window menu ([0e6d73c](https://github.com/bocan/bocan-music/commit/0e6d73c1e9dde5e33afb3d19baa244194dc076de))
* **ui:** remove dual-sort feedback loop in Songs table ([923bc8f](https://github.com/bocan/bocan-music/commit/923bc8f6e7673754ef85e6d6165133d2517a5406))
* **ui:** remove duplicate sidebar toggle button ([0b82126](https://github.com/bocan/bocan-music/commit/0b821260cdce3020746f348eb4679234e4628904))
* **ui:** resolve artist/album columns, file picker, playback bookmark, post-scan refresh ([6b00dfb](https://github.com/bocan/bocan-music/commit/6b00dfbf8b26f39724831ec8fb50c2a70ad5f3f0))
* **ui:** resolve menu shortcut conflicts and wire launchAtLogin ([2783eb2](https://github.com/bocan/bocan-music/commit/2783eb2ddac350f8a41e09a780dbfed95e721822))
* **ui:** row density and notification improvements ([bd7f83b](https://github.com/bocan/bocan-music/commit/bd7f83bfed95c1dc7eea37b7eed51318cd0d5e66))
* **ui:** run Songs table sort off the main actor ([6dda18b](https://github.com/bocan/bocan-music/commit/6dda18bc064b1554c8d3dc79cb889068795f5dee))
* **ui:** ScanBanner Cancel + Dismiss tooltips and a11y hints (Phase 5 audit L6) ([bba3c11](https://github.com/bocan/bocan-music/commit/bba3c1142fff4756776275ec036af679853f9171))
* **ui:** scrubber commits seek on release, not on every mouse move ([69093b6](https://github.com/bocan/bocan-music/commit/69093b61a7e4601885a8a6ac089c9a5f0fa29ad3))
* **ui:** set shuffle mode on QueuePlayer when Shuffle is pressed in SmartPlaylistDetailView ([50d1e90](https://github.com/bocan/bocan-music/commit/50d1e90ad4c0c327775af75b7468d92f11202e11))
* **ui:** simplify Songs table sort to avoid race conditions ([0972828](https://github.com/bocan/bocan-music/commit/0972828084c37cc5e07cc5bed4847b55d055f6fc))
* **ui:** SleepTimerMenu accessibility — tooltips and a11y hint (Phase 5 audit L5) ([da8104c](https://github.com/bocan/bocan-music/commit/da8104c311cc2ab3e817b4d4ceebb20b218ff4f7))
* **ui:** stop crashing on launch when seeding sidebar autosave ([7e86cec](https://github.com/bocan/bocan-music/commit/7e86ceca67d692862dfa59d70f0109cb3d466fe3))
* **ui:** use app accent palette for shuffle/repeat/stop-after buttons ([422c616](https://github.com/bocan/bocan-music/commit/422c61640f2255e437dfc6d3658b8390f86a8e9b))
* **ui:** use NSApp.appearance for theme switching to fix half-repaint bug ([a5b92cd](https://github.com/bocan/bocan-music/commit/a5b92cdee4c1f0ae215586e6de5fa67ea42fd777))
* **ui:** wire appearance settings to app UI ([2a648d8](https://github.com/bocan/bocan-music/commit/2a648d865081271111be6052e4b0d0edefa91955))
* **ui:** wire TagEditorSheet to Get Info and ⌘I ([2f4886e](https://github.com/bocan/bocan-music/commit/2f4886e6471b753f57376bb50d7e8de71286e4e1))
* **visualizer:** pass real AudioSamples to oscilloscope renderer ([78f0060](https://github.com/bocan/bocan-music/commit/78f0060d4a76040348d981b9328aae511ed0c486))
* **visualizer:** replace NSCursor.hide/unhide with setHiddenUntilMouseMoves ([bbf8079](https://github.com/bocan/bocan-music/commit/bbf8079328270dbce9314ca46f688b6564498b5f))
* **visualizer:** rework FluidMetal — additive blending, larger points, correct HSV ([8e3034d](https://github.com/bocan/bocan-music/commit/8e3034d6d85739d68abcd3ca5775c2b8de269cc3))


### Changed

* **playback:** eliminate DB round-trips when queueing full library ([315b003](https://github.com/bocan/bocan-music/commit/315b003dad47f15b7e71ed562dd4f7df91f3ab58))
* **search:** in-place filtering via the current view's VM ([e2ec51e](https://github.com/bocan/bocan-music/commit/e2ec51e0e826f7379612e7f9a196403bde44cde4))
* **ui:** coalesce scan progress + non-blocking Add Folder/Files panels (Phase 5.5 audit L2) ([6c472b3](https://github.com/bocan/bocan-music/commit/6c472b3b13b9500a152d2a6aaa51c173c279b34f))
* **ui:** remove unused read-only TrackInspectorPanel (Phase 5.5 audit H5) ([b27fdb6](https://github.com/bocan/bocan-music/commit/b27fdb6fcf97d8d0f93c66a07b54984d22b647df))
* **ui:** replace PlaylistDetailView custom list with TracksView ([d9be477](https://github.com/bocan/bocan-music/commit/d9be477b66b11e3acfee96af97a60fa8da4615ce))
