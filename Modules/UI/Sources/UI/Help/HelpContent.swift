import Foundation

// MARK: - HelpSection

/// The pages of the Help window, in sidebar order: guides first, reference after.
enum HelpSection: String, CaseIterable, Hashable {
    case gettingStarted = "Getting Started"
    case podcasts = "Podcasts"
    case internetRadio = "Internet Radio"
    case subsonic = "Subsonic Servers"
    case jellyfin = "Jellyfin Servers"
    case shortcuts = "Keyboard Shortcuts"
    case mouseButtons = "Mouse Buttons"
    case formats = "Supported Formats"

    /// Catalog key of the page title.
    var title: String {
        self.rawValue
    }

    var icon: String {
        Self.icons[self] ?? "questionmark.circle"
    }

    private static let icons: [Self: String] = [
        .gettingStarted: "questionmark.circle",
        .podcasts: "mic",
        .internetRadio: "dot.radiowaves.left.and.right",
        .subsonic: "server.rack",
        .jellyfin: "server.rack",
        .shortcuts: "keyboard",
        .mouseButtons: "computermouse",
        .formats: "music.note.list",
    ]
}

// MARK: - HelpTopic

/// One heading and its paragraph. Both strings are catalog keys.
struct HelpTopic: Equatable {
    let title: String
    let body: String
}

// MARK: - HelpContent

/// All the prose of the Help window. This is the only help text the app ships
/// (the Apple Help Book went in 2026-10: nothing opened it and macOS never
/// indexed it), so a feature's help topic belongs here.
///
/// Every string is a key in `Resources/Localizable.xcstrings`, marked
/// `manual` there because the keys reach `L10n` through variables and Xcode
/// cannot extract them. `HelpContentTests` fails when a string here has no
/// catalog entry. The E2E `ShortcutParityTests` reads this file as text and
/// checks every shortcut it mentions against the menus.
enum HelpContent {
    static let gettingStarted: [HelpTopic] = [
        HelpTopic(
            title: "Add music to your library",
            body: "Choose File → Add Folder to Library… (⌘⇧O) or File → Add Files to Library…"
                + " to point Bòcan at your music. The library scanner indexes audio files and"
                + " reads their tags automatically."
        ),
        HelpTopic(
            title: "Moving your music to a new drive or folder",
            body: "Move or copy the music, then open Settings → Library, remove the old folder"
                + " and add the new one, in that order. Bòcan recognises each file in its new"
                + " place, so your ratings, play counts, playlists and listening history stay"
                + " with it."
        ),
        HelpTopic(
            title: "Playing tracks",
            body: "Double-click any track to start playback."
                + " Use Space to play/pause, ⌘→ for next track, and ⌘← for previous."
        ),
        HelpTopic(
            title: "Up Next queue",
            body: "Right-click tracks and choose Add to Queue, or drag them onto the Up Next"
                + " sidebar section. Open the queue in the right-hand side pane from the toolbar"
                + " button, view it under Playback → Show Up Next (⌘⌥U), or move Up Next out of"
                + " the sidebar under Bòcan → Settings… → Appearance."
        ),
        HelpTopic(
            title: "Editing track info",
            body: "Select one or more tracks and press ⌘I, or choose Track → Get Info."
                + " The editor lets you update tags, artwork, and lyrics for a single track or in bulk."
        ),
        HelpTopic(
            title: "Playlists",
            body: "Create standard playlists with File → New Playlist… (⌘⇧N)"
                + " or rules-based Smart Playlists with File → New Smart Playlist… (⌘⌥N)."
                + " A date rule such as Last Played can use “not in last” days, months or years"
                + " to find songs you have not heard lately, and songs you never played."
                + " Import M3U, PLS, and XSPF playlists via File → Import Playlist…"
        ),
        HelpTopic(
            title: "Search as you type",
            body: "Just start typing over any library view: the first letter jumps into the search"
                + " field and the query builds from there. ⌘F focuses the field too, ⌘A selects"
                + " your typed text for replacing, and Esc leaves the search."
        ),
        HelpTopic(
            title: "Moving around",
            body: "The toolbar's back and forward arrows walk your browsing history, and the back"
                + " and forward side buttons on a mouse do the same. Esc backs out of whatever you"
                + " drilled into: an album returns to the artist you opened it from, then to Artists."
        ),
        HelpTopic(
            title: "Hiding sidebar sections",
            body: "Right-click any sidebar section header to hide it or bring hidden sections back,"
                + " or toggle each section under Bòcan → Settings… → Appearance."
        ),
        HelpTopic(
            title: "Recently added albums",
            body: "Recently Added lists the songs you added in the last 30 days. Switch its toolbar"
                + " from Songs to Albums to see one cover per album instead, newest addition first."
                + " The Albums grid can sort by Date Added too."
        ),
        HelpTopic(
            title: "Lyrics",
            body: "Toggle the lyrics panel with ⌘⌥L."
                + " Bòcan displays embedded LRC timestamps when available and scrolls in sync with playback."
        ),
        HelpTopic(
            title: "Miniplayer",
            body: "Switch to the compact window with ⌘⌥M or View → Toggle Miniplayer."
        ),
        HelpTopic(
            title: "Scrobbling",
            body: "Connect your Last.fm, ListenBrainz, or Rocksky account under Bòcan → Settings… → Scrobbling"
                + " to enable automatic track scrobbling. When you love a track, Bòcan loves it on each"
                + " connected account too. ListenBrainz and Rocksky find the track by its MusicBrainz"
                + " recording ID, so a track without one is loved in Bòcan only."
        ),
        HelpTopic(
            title: "Showing your listening status in Discord",
            body: "Open Bòcan → Settings… → General → Discord and switch on Share listening status"
                + " with Discord. Bòcan sends the current track, artist, album, and playback state to"
                + " the local Discord desktop app on this Mac. The Discord app must be running for the"
                + " status to appear. Switch on Show album art to let Bòcan send artist, album, and"
                + " title to MusicBrainz, Cover Art Archive, and iTunes Search for a cover URL; leave"
                + " it off to keep the lookup off your network."
        ),
        HelpTopic(
            title: "Viewing logs",
            body: "Choose Help → Log Console (⌘⇧L) to open the in-app log console. It shows every log"
                + " line since launch and tails new ones live. Filter by level or category, search the"
                + " message text, pause, copy, or export to a .log file for attaching to a bug report."
                + " To stop the buffer from filling while the app runs unattended, turn off"
                + " Capture in-app logs under Bòcan → Settings… → Diagnostics."
        ),
    ]

    static let podcasts: [HelpTopic] = [
        HelpTopic(
            title: "Subscribing to a podcast",
            body: "Click the Podcasts item in the sidebar. Type a show name into the field at the top,"
                + " or paste a feed URL there."
                + " Bòcan checks Podcast Index and the Apple iTunes catalogue."
        ),
        HelpTopic(
            title: "Browsing episodes",
            body: "Click any show in the Podcasts sidebar section to open the episode list."
                + " Episodes are listed newest first, or oldest first for a serial show; change the"
                + " order in the show's settings. A download button appears next to each"
                + " undownloaded episode."
        ),
        HelpTopic(
            title: "Downloading episodes",
            body: "Click the download button on an episode row to save it locally. Downloaded episodes"
                + " play from disk and are available offline. Bòcan can download new episodes of a show"
                + " by itself: switch that on in the show's settings, and set how many under"
                + " Settings → Podcasts."
        ),
        HelpTopic(
            title: "Playing your downloads",
            body: "Choose Downloaded in the switch at the top of the Podcasts page to see every"
                + " episode you have downloaded, from all your shows. Pick one show from the Show menu,"
                + " click a column heading to sort by it, or turn on Group by Show. Play All puts every listed"
                + " episode you have not finished into Up Next, in the order shown. Right-click an"
                + " episode, or a selection, to choose Play Next or Add to Queue; these work on a show's"
                + " own episode list too."
        ),
        HelpTopic(
            title: "Marking episodes played",
            body: "Right-click an episode to mark it played or unplayed. To change several at once,"
                + " select them with Shift-click or Command-click, then right-click and choose Mark"
                + " Selected as Played or Mark Selected as Unplayed. Download Selected and Remove"
                + " Downloads work on a selection the same way. To mark a whole show played, use Mark"
                + " All as Played on the show's page."
        ),
        HelpTopic(
            title: "Resuming playback",
            body: "Bòcan remembers your position in every episode."
                + " Play the episode again to resume from where you left off."
        ),
        HelpTopic(
            title: "Skip intervals and playback speed",
            body: "While a podcast is playing, the transport bar shows skip-back and skip-forward buttons"
                + " instead of previous and next track. The default intervals are 15 seconds back and"
                + " 30 seconds forward. Change these under Settings → Podcasts → Playback. You can also"
                + " set a default playback speed for podcasts independently of the speed used for music."
        ),
    ]

    static let internetRadio: [HelpTopic] = [
        HelpTopic(
            title: "Adding a station",
            body: "Click Radio in the sidebar, then Add Station. Paste a stream URL, give it a name if"
                + " you like (Bòcan fills one in from the station itself after the first listen), and add."
        ),
        HelpTopic(
            title: "Adding a whole station list at once",
            body: "Paste a .m3u or .pls playlist link into the Stream or Playlist URL field and every"
                + " station inside is offered with its name intact. Importing or dropping a playlist file"
                + " works too: its stream entries become stations, and any local tracks still become a"
                + " normal playlist."
        ),
        HelpTopic(
            title: "Now playing",
            body: "While a station plays, the song title arrives live from the stream and the station"
                + " name moves to the artist line. Live radio has no timeline, so there is no seeking,"
                + " and stations never scrobble or touch your play history. If a stream drops, Bòcan"
                + " reconnects on its own before giving up."
        ),
        HelpTopic(
            title: "Stream details",
            body: "Click the info button in the player (or the i on any station row) to see what you're"
                + " hearing: codec, sample rate, channels, the bitrate the station claims, and whether it"
                + " sends song titles. Details are remembered per station, so the sheet works offline too."
        ),
    ]

    static let mouseButtons: [HelpTopic] = [
        HelpTopic(
            title: "Back and forward buttons",
            body: "The thumb buttons on a multi-button mouse walk your browse history,"
                + " exactly like a web browser: the back button returns to the previous"
                + " view, the forward button revisits it. They mirror the toolbar's"
                + " chevron buttons and the ⌘[ and ⌘] shortcuts."
        ),
        HelpTopic(
            title: "Escape backs out of a drill-down",
            body: "Press Esc inside an album, artist, genre, or composer detail view to"
                + " return to its parent listing. Esc never jumps across sidebar sections;"
                + " it only climbs out of the current drill-down."
        ),
        HelpTopic(
            title: "Logitech mice and Logi Options+",
            body: "Logi Options+ intercepts the thumb buttons before they reach Bòcan, so"
                + " back and forward may do nothing even though the hardware supports them."
                + " To fix it, open Logi Options+, add Bòcan as an application profile, and"
                + " assign the thumb buttons the keystrokes ⌘[ (back) and ⌘] (forward)."
                + " Without Options+ installed, the buttons work with no setup."
        ),
    ]

    static let subsonicIntro = "Bòcan treats Subsonic-compatible servers (including Navidrome and Airsonic)"
        + " as first-class sources alongside your local library."

    static let subsonic: [HelpTopic] = [
        HelpTopic(
            title: "Adding a server",
            body: "Open Bòcan → Settings… → Sources, then click Add Server."
                + " Enter the server URL (including https://), a username, and a password."
                + " Credentials are stored in the macOS Keychain; the password is never written to"
                + " the library or to preferences."
                + " You can add more than one Subsonic, Navidrome, or Airsonic server."
        ),
        HelpTopic(
            title: "Connection status dots",
            body: "Each server in the sidebar shows its state:"
                + " a spinner = connecting, green = online, orange = authentication failed,"
                + " red = unreachable or server error, grey = not checked yet. Every dot has a"
                + " VoiceOver label announcing the server name and current state."
        ),
        HelpTopic(
            title: "Offline banner",
            body: "When a server you are browsing goes offline, an orange banner appears"
                + " at the top of the content area with a Retry now button. Other servers"
                + " and your local library continue to work normally."
        ),
        HelpTopic(
            title: "Browsing",
            body: "Each server has its own sidebar section: Songs, Albums, Artists, Genres, Playlists,"
                + " Starred, Random, Recently Added and Most Played, plus Internet Radio, Podcasts and"
                + " Bookmarks when the server supports them. Bòcan checks what a server supports at"
                + " launch, at most once a day, and when you click Test Connection in Settings → Sources."
        ),
        HelpTopic(
            title: "Federated search",
            body: "Press ⌘F in a server's Songs, Albums or Artists view and start typing. Bòcan searches"
                + " every server that has Include in global search switched on, in parallel, and a"
                + " Source column shows which server each result is from."
        ),
        HelpTopic(
            title: "Stars and ratings",
            body: "Starring a track or setting a 1–5 star rating writes back to the server"
                + " via the standard Subsonic star and setRating calls. Changes appear on the"
                + " server immediately and survive a relaunch."
        ),
        HelpTopic(
            title: "Streaming and scrobbling",
            body: "Tracks play through the same gapless audio engine as local files."
                + " Bòcan downloads each track completely before it starts, so seeking is exact."
                + " Scrobbles are sent both to the server's own scrobble endpoint and to your"
                + " configured Last.fm, ListenBrainz, or Rocksky accounts."
        ),
        HelpTopic(
            title: "Server shortcuts",
            body: "⌘⇧1 through ⌘⇧9 expand or collapse the first nine servers in the sidebar,"
                + " in the order they appear there."
        ),
    ]

    static let jellyfinIntro = "Bòcan plays the music on a Jellyfin server alongside your local library"
        + " and your Subsonic servers."

    static let jellyfin: [HelpTopic] = [
        HelpTopic(
            title: "Adding a Jellyfin server",
            body: "Open Bòcan → Settings… → Sources, choose Jellyfin in the switch at the top, then"
                + " click Add Server. Enter the server URL (including http:// or https://) and click"
                + " Test Server. Sign in with your user name and password, or click Use Quick Connect"
                + " and enter the code it shows in a Jellyfin app where you are already signed in."
                + " Bòcan keeps only a sign-in token in your Keychain, never the password."
        ),
        HelpTopic(
            title: "Signing in again",
            body: "If the server stops accepting the saved sign-in, for example after the device is"
                + " removed in the Jellyfin dashboard, the server's dot turns orange and the banner"
                + " offers Sign in again. It opens Settings → Sources, where you sign in once more."
        ),
        HelpTopic(
            title: "Browsing a Jellyfin server",
            body: "Each Jellyfin server has its own sidebar section under your Subsonic servers:"
                + " Songs, Albums, Artists, Genres, Playlists, Starred, Random, Recently Added and"
                + " Most Played. The status dots, the offline banner with Retry now, and the"
                + " server shortcuts work as they do for Subsonic servers."
        ),
        HelpTopic(
            title: "Searching your Jellyfin servers",
            body: "Type in the search field in a Jellyfin server's Songs, Albums or Artists view."
                + " Bòcan searches every Jellyfin server that has Include in global search switched on,"
                + " and each result shows which server it is from."
        ),
        HelpTopic(
            title: "Favourites",
            body: "Starring a song, in the star column or from the right-click menu, marks it as a"
                + " favourite on the server, so the Jellyfin apps show it too. With Sync starred items"
                + " switched off in the server's settings, a star is not sent and is lost when you quit."
        ),
        HelpTopic(
            title: "Streaming from Jellyfin",
            body: "Each song downloads completely before it starts, so seeking is exact. In the"
                + " server's settings you can ask for MP3, Opus, AAC or FLAC instead of the original"
                + " file, cap the bitrate, and fetch the next song in the queue while one plays."
        ),
        HelpTopic(
            title: "Play reports",
            body: "With Scrobble to this server switched on, Bòcan tells the server when a song starts"
                + " and when it ends, so its play counts and listening history stay current. The same"
                + " plays also go to the scrobbling services you connected under Settings → Scrobbling."
        ),
        HelpTopic(
            title: "Removing a Jellyfin server",
            body: "Select the server in Settings → Sources and click Remove. Bòcan asks the server to"
                + " end the sign-in, then deletes the token, the downloaded songs and the saved"
                + " server details."
        ),
    ]

    static let formatsIntro = "Bòcan plays all formats supported by macOS Core Audio"
        + " plus additional formats via its built-in FFmpeg engine."

    /// Engine name and the formats it plays.
    static let formatRows: [HelpTopic] = [
        HelpTopic(
            title: "Core Audio",
            body: "FLAC, ALAC/M4A, MP3, AAC, AIFF, WAV"
        ),
        HelpTopic(
            title: "FFmpeg engine",
            body: "OGG Vorbis / Speex / Ogg FLAC, Opus, MP2/MP1, AC-3, DTS, WMA,"
                + " Wave64, RF64, Matroska/MKV/WebM, AU/SND,"
                + " APE (Monkey's Audio), WavPack, DSD (DSF/DFF)"
        ),
    ]

    static let formatsTags = "Tag formats: ID3v2 (MP3), Vorbis Comments (FLAC/OGG/Opus),"
        + " MP4/iTunes tags (M4A/AAC), APEv2."

    /// The topics of a prose page; empty for the two pages with their own layout.
    static func topics(for section: HelpSection) -> [HelpTopic] {
        self.topicsBySection[section] ?? []
    }

    private static let topicsBySection: [HelpSection: [HelpTopic]] = [
        .gettingStarted: gettingStarted,
        .podcasts: podcasts,
        .internetRadio: internetRadio,
        .subsonic: subsonic,
        .jellyfin: jellyfin,
        .mouseButtons: mouseButtons,
    ]

    /// The paragraph under a page title, where the page has one.
    static func intro(for section: HelpSection) -> String? {
        self.intros[section]
    }

    private static let intros: [HelpSection: String] = [
        .subsonic: subsonicIntro,
        .jellyfin: jellyfinIntro,
        .formats: formatsIntro,
    ]

    /// Every catalog key the Help window can show.
    static var allKeys: [String] {
        var keys: [String] = HelpSection.allCases.map(\.title)
        for topic in HelpSection.allCases.flatMap({ self.topics(for: $0) }) + self.formatRows {
            keys.append(topic.title)
            keys.append(topic.body)
        }
        keys += [self.subsonicIntro, self.jellyfinIntro, self.formatsIntro, self.formatsTags, HelpShortcuts.spaceKey]
        for group in HelpShortcuts.groups {
            keys.append(group.title)
            keys += group.shortcuts.map(\.action)
        }
        return keys
    }
}
