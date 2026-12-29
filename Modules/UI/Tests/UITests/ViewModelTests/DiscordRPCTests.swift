import Darwin
import Foundation
import Testing
@testable import UI

// MARK: - DiscordRPCTests

@Suite("Discord Rich Presence")
struct DiscordRPCTests {
    @Test("resolveClientID honors priority order and rejects placeholders and non-digits")
    func clientIDResolution() {
        #expect(DiscordRPCConfig.sanitizedClientID(nil) == nil)
        #expect(DiscordRPCConfig.sanitizedClientID("") == nil)
        #expect(DiscordRPCConfig.sanitizedClientID("   \n  ") == nil)
        #expect(DiscordRPCConfig.sanitizedClientID("$(BOCAN_DISCORD_CLIENT_ID)") == nil)
        #expect(DiscordRPCConfig.sanitizedClientID("abc123") == nil)
        #expect(DiscordRPCConfig.sanitizedClientID(" 123456789012345678 ") == "123456789012345678")

        #expect(
            DiscordRPCConfig.resolveClientID(
                customOverride: "111222333",
                defaultID: "999888777"
            ) == "111222333"
        )
        #expect(
            DiscordRPCConfig.resolveClientID(
                customOverride: "invalid",
                defaultID: "999888777"
            ) == "999888777"
        )
        #expect(
            DiscordRPCConfig.resolveClientID(
                customOverride: "",
                defaultID: ""
            ) == nil
        )
    }

    @Test("DiscordIPCFrame encodes and decodes 8-byte little-endian headers")
    func frameRoundTrip() {
        let payload = Data("{\"ok\":true}".utf8)
        let encoded = DiscordIPCFrame.encode(opcode: .frame, payload: payload)
        #expect(encoded.count == 8 + payload.count)

        let decoded = DiscordIPCFrame.decodeHeader(encoded)
        #expect(decoded?.opcode == .frame)
        #expect(decoded?.length == payload.count)

        var bad = Data([0xFF, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00])
        #expect(DiscordIPCFrame.decodeHeader(bad) == nil)
        bad = Data([0x01, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0x7F])
        #expect(DiscordIPCFrame.decodeHeader(bad) == nil)
        #expect(DiscordIPCFrame.decodeHeader(Data([0x01, 0x00])) == nil)
    }

    @Test("DiscordActivityPayload builds listening payloads and explicit null clears")
    func activityPayloads() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let playing = DiscordPresenceSnapshot(
            title: "X",
            artist: String(repeating: "A", count: 150),
            album: "Discovery",
            duration: 240,
            position: 60,
            playbackRate: 2.0,
            isPlaying: true,
            isPaused: false
        )
        let payload = try #require(DiscordActivityPayload.make(
            from: playing,
            now: now,
            artworkURL: URL(string: "https://is1-ssl.mzstatic.com/image/thumb/600x600bb.jpg"),
            showWhenPaused: false,
            showPodcastsAndRadio: true
        ))
        #expect(payload.type == 2)
        #expect(payload.statusDisplayType == 2)
        #expect(payload.details == "X ")
        #expect(payload.state?.count == 128)
        #expect(payload.assets.largeImage == "https://is1-ssl.mzstatic.com/image/thumb/600x600bb.jpg")
        #expect(payload.assets.largeText == "Discovery")
        // 60 s / 2x = 30 s elapsed; 180 s / 2x = 90 s remaining
        #expect(payload.timestamps?.start == 1_699_999_970_000)
        #expect(payload.timestamps?.end == 1_700_000_090_000)

        let encoded = try DiscordActivityPayload.encodeSetActivityCommand(pid: 42, activity: payload, nonce: "n0")
        let encodedJSON = String(decoding: encoded, as: UTF8.self)
        #expect(encodedJSON.contains("\"status_display_type\":2"))

        let paused = DiscordPresenceSnapshot(
            title: "One More Time",
            artist: "Daft Punk",
            album: "Discovery",
            duration: 320,
            position: 10,
            isPlaying: false,
            isPaused: true
        )
        #expect(DiscordActivityPayload.make(
            from: paused,
            now: now,
            showWhenPaused: false,
            showPodcastsAndRadio: true
        ) == nil)
        let pausedShown = try #require(DiscordActivityPayload.make(
            from: paused,
            now: now,
            showWhenPaused: true,
            showPodcastsAndRadio: true
        ))
        #expect(pausedShown.timestamps == nil)
        #expect(pausedShown.assets.largeImage == DiscordRPCConfig.defaultLargeImageKey)
        #expect(pausedShown.assets.smallImage == DiscordRPCConfig.pausedSmallImageKey)

        let radio = DiscordPresenceSnapshot(
            title: "Live Show",
            artist: "",
            album: "",
            duration: 0,
            position: 0,
            isPlaying: true,
            isPaused: false,
            isLiveRadio: true,
            radioStationName: "FIP"
        )
        #expect(DiscordActivityPayload.make(
            from: radio,
            now: now,
            showWhenPaused: true,
            showPodcastsAndRadio: false
        ) == nil)
        let radioShown = try #require(DiscordActivityPayload.make(
            from: radio,
            now: now,
            showWhenPaused: true,
            showPodcastsAndRadio: true
        ))
        #expect(radioShown.state == "FIP")
        #expect(radioShown.timestamps?.start == 1_700_000_000_000)
        #expect(radioShown.timestamps?.end == nil)

        let clearData = try DiscordActivityPayload.encodeSetActivityCommand(pid: 42, activity: nil, nonce: "n1")
        let clearJSON = String(decoding: clearData, as: UTF8.self)
        #expect(clearJSON.contains("\"activity\":null"))
    }

    @Test("significantlyDiffers ignores steady progression and detects seeks or metadata changes")
    func snapshotDiffing() {
        let base = DiscordPresenceSnapshot(
            title: "Track A",
            artist: "Artist",
            album: "Album",
            duration: 180,
            position: 30,
            playbackRate: 1.0,
            isPlaying: true,
            isPaused: false
        )
        let steady = DiscordPresenceSnapshot(
            title: "Track A",
            artist: "Artist",
            album: "Album",
            duration: 180,
            position: 31,
            playbackRate: 1.0,
            isPlaying: true,
            isPaused: false
        )
        let seeked = DiscordPresenceSnapshot(
            title: "Track A",
            artist: "Artist",
            album: "Album",
            duration: 180,
            position: 95,
            playbackRate: 1.0,
            isPlaying: true,
            isPaused: false
        )
        #expect(!steady.significantlyDiffers(from: base, elapsed: 1.0))
        #expect(seeked.significantlyDiffers(from: base, elapsed: 1.0))
    }

    @Test("UnixDiscordIPCTransport completes handshake, SET_ACTIVITY, and clear over local socket")
    func unixSocketIntegration() async throws {
        let socketPath = "/tmp/bocan-discord-test-\(UUID().uuidString).sock"
        defer { unlink(socketPath) }

        let serverFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(serverFD >= 0)
        defer { Darwin.close(serverFD) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() {
                raw[i] = b
            }
            raw[bytes.count] = 0
        }
        let bindOK = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(serverFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bindOK == 0)
        try #require(Darwin.listen(serverFD, 1) == 0)

        let received = Task.detached { () -> [(DiscordIPCOpcode, String)] in
            var frames: [(DiscordIPCOpcode, String)] = []
            let clientFD = Darwin.accept(serverFD, nil, nil)
            guard clientFD >= 0 else { return frames }
            defer { Darwin.close(clientFD) }

            func readExact(_ count: Int) -> Data? {
                var buf = Data(count: count)
                var got = 0
                let ok = buf.withUnsafeMutableBytes { raw -> Bool in
                    guard let base = raw.baseAddress else { return false }
                    while got < count {
                        let n = Darwin.recv(clientFD, base.advanced(by: got), count - got, 0)
                        if n <= 0 { return false }
                        got += n
                    }
                    return true
                }
                return ok ? buf : nil
            }

            func writeFrame(opcode: DiscordIPCOpcode, json: String) {
                let data = DiscordIPCFrame.encode(opcode: opcode, payload: Data(json.utf8))
                data.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    _ = Darwin.send(clientFD, base, raw.count, 0)
                }
            }

            for _ in 0 ..< 3 {
                guard let header = readExact(8),
                      let parsed = DiscordIPCFrame.decodeHeader(header),
                      let payload = readExact(parsed.length) else {
                    break
                }
                frames.append((parsed.opcode, String(decoding: payload, as: UTF8.self)))
                if parsed.opcode == .handshake {
                    writeFrame(opcode: .frame, json: "{\"cmd\":\"DISPATCH\",\"evt\":\"READY\",\"data\":{}}")
                } else {
                    writeFrame(opcode: .frame, json: "{\"cmd\":\"SET_ACTIVITY\",\"evt\":null,\"data\":{}}")
                }
            }
            return frames
        }

        let transport = UnixDiscordIPCTransport(socketPathsProvider: { [socketPath] })
        let service = DiscordRPCService(transport: transport, pid: 1234, debounceDuration: .zero)
        await service.configure(
            enabled: true,
            clientID: "123456789012345678",
            showWhenPaused: false,
            showPodcastsAndRadio: true
        )
        await service.update(snapshot: DiscordPresenceSnapshot(
            title: "Around the World",
            artist: "Daft Punk",
            album: "Homework",
            duration: 429,
            position: 12,
            isPlaying: true,
            isPaused: false
        ))
        let status = await service.currentStatus()
        #expect(status == .connected)
        await service.stop()

        let frames = await received.value
        #expect(frames.count == 3)
        #expect(frames[0].0 == .handshake)
        #expect(frames[0].1.contains("123456789012345678"))
        #expect(frames[1].0 == .frame)
        #expect(frames[1].1.contains("Around the World"))
        #expect(frames[2].0 == .frame)
        #expect(frames[2].1.contains("\"activity\":null"))
    }

    @Test("candidateSocketPaths normalizes, deduplicates, and ignores non-socket files")
    func candidateSocketPathsDiscovery() async throws {
        let paths = UnixDiscordIPCTransport.candidateSocketPaths(environment: [
            "TMPDIR": "/tmp/bocan-dedup-test/",
            "TMP": "/tmp/bocan-dedup-test",
            "TEMP": "",
        ])
        #expect(paths.contains("/tmp/bocan-dedup-test/discord-ipc-0"))
        #expect(paths.contains("/tmp/bocan-dedup-test/discord-ipc-9"))
        #expect(paths.filter { $0 == "/tmp/bocan-dedup-test/discord-ipc-0" }.count == 1)

        let regularFile = "/tmp/bocan-not-a-socket-\(UUID().uuidString)"
        FileManager.default.createFile(atPath: regularFile, contents: Data())
        defer { unlink(regularFile) }

        let transport = UnixDiscordIPCTransport(socketPathsProvider: { [regularFile] })
        do {
            try await transport.connect(clientID: "123456789012345678")
            Issue.record("Expected socketNotFound for non-socket file")
        } catch let error as DiscordIPCError {
            #expect(error == .socketNotFound)
        }
    }

    @Test("DiscordArtworkResolver prefers stored release MBID on Cover Art Archive and caches hit")
    func artworkResolverPrefersStoredReleaseMBID() async throws {
        actor RequestLog {
            var urls: [URL] = []
            func append(_ url: URL) {
                self.urls.append(url)
            }
            func all() -> [URL] {
                self.urls
            }
        }
        let requests = RequestLog()
        let caaJSON = """
        {"images":[{"image":"http://coverartarchive.org/release/rel-1/full.jpg","thumbnails":{"500":"http://coverartarchive.org/release/rel-1/500.jpg"},"front":true,"back":false,"id":12345}]}
        """
        let resolver = DiscordArtworkResolver { url in
            await requests.append(url)
            let response = try #require(HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            ))
            return (Data(caaJSON.utf8), response)
        }

        let first = await resolver.resolveArtworkURL(
            artist: "Daft Punk",
            album: "Discovery",
            title: "One More Time",
            releaseID: "rel-1"
        )
        #expect(first?.absoluteString == "https://coverartarchive.org/release/rel-1/500.jpg")
        let second = await resolver.resolveArtworkURL(
            artist: "Daft Punk",
            album: "Discovery",
            title: "Aerodynamic",
            releaseID: "rel-1"
        )
        #expect(second == first)

        let recorded = await requests.all()
        #expect(recorded.count == 1)
        #expect(recorded[0].host == "coverartarchive.org")
        #expect(recorded[0].path == "/release/rel-1")
        #expect(!recorded.contains { $0.host == "itunes.apple.com" })
    }

    @Test("DiscordArtworkResolver searches MusicBrainz then Cover Art Archive before iTunes")
    func artworkResolverSearchesMusicBrainzFirst() async throws {
        actor RequestLog {
            var urls: [URL] = []
            func append(_ url: URL) {
                self.urls.append(url)
            }
            func all() -> [URL] {
                self.urls
            }
        }
        let requests = RequestLog()
        let mbJSON = """
        {"release-groups":[{"id":"rg-42"}]}
        """
        let caaJSON = """
        {"images":[{"image":"http://coverartarchive.org/release-group/rg-42/full.jpg","thumbnails":{"500":"http://coverartarchive.org/release-group/rg-42/500.jpg"},"front":true,"back":false,"id":"67890"}]}
        """
        let resolver = DiscordArtworkResolver { url in
            await requests.append(url)
            let body: String
            if url.host == "musicbrainz.org" {
                body = mbJSON
            } else {
                body = caaJSON
            }
            let response = try #require(HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            ))
            return (Data(body.utf8), response)
        }

        let resolved = await resolver.resolveArtworkURL(
            artist: "Daft Punk",
            album: "Discovery",
            title: "One More Time"
        )
        #expect(resolved?.absoluteString == "https://coverartarchive.org/release-group/rg-42/500.jpg")

        let recorded = await requests.all()
        #expect(recorded.count == 2)
        #expect(recorded[0].host == "musicbrainz.org")
        #expect(recorded[1].host == "coverartarchive.org")
        #expect(recorded[1].path == "/release-group/rg-42")
        #expect(!recorded.contains { $0.host == "itunes.apple.com" })
    }

    @Test("DiscordArtworkResolver falls back to iTunes Search when MusicBrainz and CAA miss")
    func artworkResolverFallsBackToITunes() async throws {
        actor RequestLog {
            var urls: [URL] = []
            func append(_ url: URL) {
                self.urls.append(url)
            }
            func all() -> [URL] {
                self.urls
            }
        }
        let requests = RequestLog()
        let mbJSON = """
        {"release-groups":[{"id":"rg-missing"}]}
        """
        let itunesJSON = """
        {"results":[{"artistName":"Daft Punk","collectionName":"Discovery","artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/test/100x100bb.jpg"}]}
        """
        let resolver = DiscordArtworkResolver { url in
            await requests.append(url)
            if url.host == "musicbrainz.org" {
                let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                return (Data(mbJSON.utf8), response)
            }
            if url.host == "coverartarchive.org" {
                let response = try #require(HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil))
                return (Data(), response)
            }
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(itunesJSON.utf8), response)
        }

        let first = await resolver.resolveArtworkURL(artist: "Daft Punk", album: "Discovery", title: "One More Time")
        #expect(first?.absoluteString == "https://is1-ssl.mzstatic.com/image/thumb/test/600x600bb.jpg")
        let second = await resolver.resolveArtworkURL(artist: "Daft Punk", album: "Discovery", title: "Aerodynamic")
        #expect(second == first)

        let recorded = await requests.all()
        #expect(recorded.count == 3)
        #expect(recorded[0].host == "musicbrainz.org")
        #expect(recorded[1].host == "coverartarchive.org")
        #expect(recorded[2].host == "itunes.apple.com")
    }

    @Test("DiscordActivityPayload respects all DiscordStatusDisplayMode choices")
    func statusDisplayModes() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshot = DiscordPresenceSnapshot(
            title: "Aerodynamic",
            artist: "Daft Punk",
            album: "Discovery",
            duration: 212,
            position: 45,
            isPlaying: true,
            isPaused: false
        )

        let song = try #require(DiscordActivityPayload.make(
            from: snapshot, now: now, displayMode: .song, showWhenPaused: true, showPodcastsAndRadio: true
        ))
        #expect(song.statusDisplayType == 2)
        #expect(song.details == "Aerodynamic")
        #expect(song.state == "Daft Punk")
        #expect(song.assets.largeText == "Discovery")

        let artist = try #require(DiscordActivityPayload.make(
            from: snapshot, now: now, displayMode: .artist, showWhenPaused: true, showPodcastsAndRadio: true
        ))
        #expect(artist.statusDisplayType == 1)
        #expect(artist.state == "Daft Punk")

        let album = try #require(DiscordActivityPayload.make(
            from: snapshot, now: now, displayMode: .album, showWhenPaused: true, showPodcastsAndRadio: true
        ))
        #expect(album.statusDisplayType == 1)
        #expect(album.state == "Discovery")
        #expect(album.assets.largeText == "Daft Punk")

        let songAndArtist = try #require(DiscordActivityPayload.make(
            from: snapshot, now: now, displayMode: .songAndArtist, showWhenPaused: true, showPodcastsAndRadio: true
        ))
        #expect(songAndArtist.statusDisplayType == 2)
        #expect(songAndArtist.details == "Aerodynamic - Daft Punk")
        #expect(songAndArtist.state == "Discovery")

        let appName = try #require(DiscordActivityPayload.make(
            from: snapshot, now: now, displayMode: .appName, showWhenPaused: true, showPodcastsAndRadio: true
        ))
        #expect(appName.statusDisplayType == 0)
        #expect(appName.details == "Aerodynamic")
    }

    @Test("GeneralSettingsView wires all Discord RPC accessibility identifiers")
    func settingsConvention() throws {
        let uiSourcesURL = URL(filePath: #filePath)
            .deletingLastPathComponent() // ViewModelTests/
            .deletingLastPathComponent() // UITests/
            .deletingLastPathComponent() // Tests/
            .deletingLastPathComponent() // Modules/UI/
            .appendingPathComponent("Sources/UI/Settings/GeneralSettingsView.swift")
        let source = try String(contentsOf: uiSourcesURL, encoding: .utf8)
        #expect(source.contains("A11y.SettingsIDs.discordRPCEnabled"))
        #expect(source.contains("A11y.SettingsIDs.discordRPCShowWhenPaused"))
        #expect(source.contains("A11y.SettingsIDs.discordRPCShowPodcastsAndRadio"))
        #expect(source.contains("A11y.SettingsIDs.discordRPCFetchArtwork"))
        #expect(source.contains("A11y.SettingsIDs.discordRPCStatusDisplay"))
        #expect(source.contains("A11y.SettingsIDs.discordRPCCustomClientID"))
    }
}
