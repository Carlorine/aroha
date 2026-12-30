import CryptoKit
import Foundation
import OSLog
import Testing
@testable import ArohaCore
@testable import ArohaPlayer

extension SharedPlayerTests {
    /// What the real player, and the two readers beside it, tell the servers they meet.
    @MainActor @Suite(.serialized) struct FilmRedirectTests {
        private nonisolated static let login = StreamLogin(user: "us@er", password: "p@:/%#ö\"x y")
        private nonisolated static let secrets = ["authorization", "x-emby-token", "x-plex-token", "cookie"]

        /// How a server asks for the login.
        enum Way: Sendable { case basic, digest }
        /// Where the film really is: another port, another name, or both.
        enum Elsewhere: CaseIterable, Sendable { case port, name, both }
        enum Moment: Sendable { case opening, seek, reconnect }

        /// Hands out files to those who sign in, and points to another server where a film has moved.
        private final class Dav: @unchecked Sendable {
            private let lock = NSLock()
            private var served = 0
            private(set) var web: LocalWeb!
            let drive: LocalWeb
            private var port = ""

            /// `before`: how often the film itself is handed out before it moves. `isCut`: the first time only half of it.
            init(_ data: Data, _ way: Way, before: Int = .max, isCut: Bool = false, to elsewhere: Elsewhere = .port) async throws {
                drive = try await LocalWeb { .file(data, for: $0) }
                web = try await LocalWeb { [unowned self] request in
                    if request.target.hasPrefix("/moved") { return .file(data, for: request) }
                    guard Dav.isRight(request, way) else {
                        return LocalWeb.Answer(status: 401, headers: ["WWW-Authenticate": way == .basic ? "Basic realm=\"r\"" : "Digest realm=\"r\", nonce=\"n1\", qop=\"auth\""])
                    }
                    guard request.target.hasPrefix("/film") else { return .file(data, for: request) }
                    let count = lock.withLock { served += 1; return served }
                    guard count <= before else {
                        let place = elsewhere == .name ? web.address : drive.address
                        return LocalWeb.Answer(status: 302, headers: ["Location": (elsewhere == .port ? place : place.replacingOccurrences(of: "127.0.0.1", with: "localhost")) + "/moved?sign=a%2Fb%3D"])
                    }
                    var answer = LocalWeb.Answer.file(data, for: request)
                    answer.isCut = isCut && count == 1
                    return answer
                }
            }
            func stop() { web.stop(); drive.stop() }
            /// Requests where the film moved to.
            var moved: [LocalWeb.Request] { (web.requests + drive.requests).filter { $0.target.hasPrefix("/moved") } }

            private static func isRight(_ request: LocalWeb.Request, _ way: Way) -> Bool {
                guard let given = request.headers["authorization"] else { return false }
                if way == .basic { return given == "Basic " + Data("\(login.user):\(login.password)".utf8).base64EncodedString() }
                func hash(_ text: String) -> String { Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
                func field(_ name: String) -> String {
                    guard let start = given.range(of: name + "=")?.upperBound else { return "" }
                    return given[start...].prefix { $0 != "," }.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                }
                let secret = hash("\(login.user):r:\(login.password)"), asked = hash("GET:" + request.target)
                return field("response") == hash("\(secret):n1:\(field("nc")):\(field("cnonce")):auth:\(asked)")
            }
        }

        private nonisolated static func request(_ address: String, _ login: StreamLogin? = login) throws -> PlaybackRequest {
            var request = PlaybackRequest(url: try #require(URL(string: address)), title: "x")
            request.headers = ["User-Agent": "Aroha-Test"]
            request.login = login
            return request
        }

        private func play(_ request: PlaybackRequest) async {
            TestFilms.rehearse()
            let player = PlayerModel.shared
            player.load(request)
            #expect(await TestRoom.until(20) { player.session.started && player.duration > 0 })
        }

        private func gotNoSecret(_ requests: [LocalWeb.Request]) -> Bool {
            !requests.isEmpty && requests.allSatisfy { request in Self.secrets.allSatisfy { request.headers[$0] == nil } }
        }

        // MARK: The player

        @Test func everyFilmHasItsOwnHeaders() async throws {
            let data = try Data(contentsOf: ToneFilms.wav("headers.wav", seconds: 5, loud: []))
            let first = try await Dav(data, .basic), second = try await LocalWeb { .file(data, for: $0) }
            defer { PlayerModel.shared.stop(); first.stop(); second.stop() }
            await play(try Self.request(first.web.address + "/film"))
            for request in first.web.requests {
                #expect(request.headers["user-agent"] == "Aroha-Test" && request.names.count { $0 == "user-agent" } == 1)
            }

            var other = try Self.request(second.address + "/other", nil)
            other.headers = ["X-Other": "1"]
            await play(other)
            other.url = try #require(URL(string: second.address + "/none"))
            other.headers = [:]
            await play(other)
            #expect(gotNoSecret(second.requests))
            #expect(second.requests.allSatisfy { ($0.headers["x-other"] == "1") == ($0.target == "/other") && $0.headers["user-agent"] != "Aroha-Test" })
        }

        @Test(arguments: [(Way.basic, Moment.opening, Elsewhere.port), (.basic, .opening, .name), (.basic, .opening, .both), (.digest, .opening, .name),
                          (.basic, .seek, .port), (.digest, .seek, .both), (.basic, .reconnect, .name), (.digest, .reconnect, .port)])
        func theLoginStaysWithItsServer(way: Way, moment: Moment, elsewhere: Elsewhere) async throws {
            let data = try Data(contentsOf: ToneFilms.wav("long.wav", seconds: 600, loud: []))
            let dav = try await Dav(data, way, before: moment == .opening ? 0 : 1, isCut: moment == .reconnect, to: elsewhere)
            let player = PlayerModel.shared
            defer { player.stop(); dav.stop() }
            player.stop()
            // Else the whole film is there before anyone seeks.
            if moment == .seek { player.ensureEngine().setProperty("demuxer-max-bytes", string: "1MiB") }
            await play(try Self.request(dav.web.address + "/film"))
            if moment == .seek { player.seek(to: 550) }
            #expect(await TestRoom.until(10) { !dav.moved.isEmpty })
            #expect(gotNoSecret(dav.moved) && dav.moved.allSatisfy { $0.target == "/moved?sign=a%2Fb%3D" })
        }

        /// The film would go on from where it was, as if nobody had asked.
        @Test(arguments: [LocalWeb.Answer(status: 502), .init(hangsUp: true)])
        func aJumpSurvivesOneFailedRequest(failure: LocalWeb.Answer) async throws {
            let data = try Data(contentsOf: ToneFilms.wav("long.wav", seconds: 600, loud: []))
            let failures = OSAllocatedUnfairLock(initialState: 0)
            let web = try await LocalWeb { request in
                let isFar = (request.headers["range"]?.firstMatch(of: /\d+/).flatMap { Int($0.output) } ?? 0) > data.count / 2
                let fails = isFar && failures.withLock { $0 += 1; return $0 == 1 }
                return fails ? failure : .file(data, for: request)
            }
            let player = PlayerModel.shared
            defer { player.stop(); web.stop() }
            player.stop()
            // Else the whole film is there before anyone seeks.
            let engine = player.ensureEngine()
            engine.setProperty("demuxer-max-bytes", string: "1MiB")
            await play(try Self.request(web.address + "/film", nil))
            player.seek(to: 550)
            var place = 0.0
            for _ in 0..<100 where !(551...565).contains(place) {
                try await Task.sleep(for: .milliseconds(100))
                // The place it aims at is told at once, without any data. Only a film that plays goes past it.
                place = await withCheckedContinuation { done in engine.getProperty("time-pos") { done.resume(returning: $0.flatMap(Double.init) ?? 0) } }
            }
            #expect((551...565).contains(place), "\(place)")
            #expect(failures.withLock { $0 } > 1)
        }

        @Test func filesBesideTheFilm() async throws {
            let data = try Data(contentsOf: ToneFilms.wav("beside.wav", seconds: 20, loud: []))
            let dav = try await Dav(data, .basic), other = try await LocalWeb { .file(data, for: $0) }
            let player = PlayerModel.shared
            defer { player.stop(); dav.stop(); other.stop() }
            var request = try Self.request(dav.web.address + "/film")
            request.externalSubtitles = try [dav.web.address + "/own.wav", other.address + "/other.wav"].map {
                ExternalTrack(kind: .audio, url: try #require(URL(string: $0)), title: "a")
            }
            await play(request)
            #expect(await TestRoom.until(10) { player.tracks.count == 3 })
            #expect(gotNoSecret(other.requests))
            #expect(Set(player.tracks.compactMap(\.file)) == [dav.web.address + "/own.wav", other.address + "/other.wav"])
        }

        // MARK: The readers

        @Test(arguments: [Way.basic, .digest], Elsewhere.allCases) func soundReader(way: Way, elsewhere: Elsewhere) async throws {
            let data = try Data(contentsOf: ToneFilms.wav("moved.wav", seconds: 40, loud: [20...20.5]))
            let dav = try await Dav(data, way, before: 0, to: elsewhere)
            defer { dav.stop() }
            let track = Track(id: 1, kind: .audio, title: nil, language: nil, codec: nil, isExternal: false, isSelected: true, isDefault: true)
            let film = try FilmAudio(try Self.request(dav.web.address + "/film"), tracks: [track], startTime: nil)
            let found = try await film.read(from: 15, length: 10)
            let loud = try #require(found.samples.firstIndex { abs(Int($0)) > 3000 })
            #expect(abs(15 + Double(loud) / Double(WaveFile.rate) - 20) < 0.02)
            #expect(gotNoSecret(dav.moved))
        }

        /// The first is read with URLSession alone, the second one's format only FFmpeg knows.
        @Test(arguments: ["1\n00:00:01,000 --> 00:00:02,000\nhello\n", "{1}{1}25\n{25}{50}hello\n{75}{100}again\n"], [Way.basic, .digest])
        func subtitleReader(text: String, way: Way) async throws {
            for elsewhere in Elsewhere.allCases {
                let dav = try await Dav(Data(text.utf8), way, before: 0, to: elsewhere)
                defer { dav.stop() }
                var track = Track(id: 1, kind: .subtitle, title: nil, language: nil, codec: nil, isExternal: true, isSelected: true, isDefault: true)
                // Moved to another server, and beside the film.
                for path in ["/film", "/own"] {
                    track.file = dav.web.address + path
                    let cues = try await FilmSubtitles.cues(of: track, in: try Self.request(dav.web.address + "/x"), tracks: [track], startTime: nil)
                    #expect(cues.first?.text == "hello" && cues.first?.start == 1)
                }
                #expect(gotNoSecret(dav.moved))
                // Beside a film on another server.
                track.file = dav.drive.address + "/a"
                _ = try await FilmSubtitles.cues(of: track, in: try Self.request(dav.web.address + "/x"), tracks: [track], startTime: nil)
                #expect(gotNoSecret(dav.drive.requests))
            }
        }

        /// Nobody asks for ever.
        @Test func aWrongPasswordEndsTheReaders() async throws {
            let data = try Data(contentsOf: ToneFilms.wav("refused.wav", seconds: 5, loud: [])), dav = try await Dav(data, .digest)
            defer { dav.stop() }
            let request = try Self.request(dav.web.address + "/film", StreamLogin(user: Self.login.user, password: "wrong"))
            let sound = Track(id: 1, kind: .audio, title: nil, language: nil, codec: nil, isExternal: false, isSelected: true, isDefault: true)
            let film = try FilmAudio(request, tracks: [sound], startTime: nil)
            await #expect(throws: FilmAudio.Problem.unreadable) { try await film.read(from: 0, length: 5) }
            #expect(dav.web.requests.count <= 4)
            var text = Track(id: 1, kind: .subtitle, title: nil, language: nil, codec: nil, isExternal: true, isSelected: true, isDefault: true)
            text.file = dav.web.address + "/own"
            let wanted = text
            await #expect(throws: SubtitleProblem.unreadable) { try await FilmSubtitles.cues(of: wanted, in: request, tracks: [wanted], startTime: nil) }
            #expect(dav.web.requests.count <= 8)
        }

        /// As with a media server, whose key is in the address. mpv tells of a 401 only when the server asks for a login.
        @Test func aRefusedFilmWithoutALogin() async throws {
            let web = try await LocalWeb { _ in LocalWeb.Answer(status: 401, headers: ["WWW-Authenticate": "Basic realm=\"r\""]) }
            let player = PlayerModel.shared
            defer { player.stop(); web.stop() }
            TestFilms.rehearse()
            player.load(try Self.request(web.address + "/film?api_key=old", nil))
            #expect(await TestRoom.until(20) { if case .failed = player.phase { true } else { false } })
            #expect(player.phase == .failed("登录已失效，或者没有播放权限"))
        }

        // MARK: Where the password could show

        @Test func nobodySeesThePassword() async throws {
            let begun = Date()
            let data = try Data(contentsOf: ToneFilms.wav("quiet.wav", seconds: 5, loud: [])), dav = try await Dav(data, .basic)
            let player = PlayerModel.shared
            defer { player.stop(); dav.stop() }
            var request = try Self.request(dav.web.address + "/film")
            request.title = ""
            request.externalSubtitles = [ExternalTrack(kind: .subtitle, url: try #require(URL(string: dav.web.address + "/no.srt")), title: "s")]
            await play(request)
            var seen = ["\(request)", String(reflecting: request), "\(Self.login)"]
            for name in ["path", "stream-open-filename", "filename", "filename/no-ext", "media-title", "playlist", "stream-path", "track-list", "metadata",
                         "demuxer-cache-state", "options/http-header-fields", "current-demuxer", "file-format"] {
                seen.append(await player.property(name) ?? "")
            }
            #expect(seen.contains { $0.contains(dav.web.address.dropFirst(7)) }, "mpv tells the address without the login")

            // A password the server doesn't take.
            request.login = StreamLogin(user: Self.login.user, password: Self.login.password + "2")
            let before = dav.web.requests.count
            player.load(request)
            #expect(await TestRoom.until(20) { if case .failed = player.phase { true } else { false } })
            #expect(player.phase == .failed("用户名或密码不对，或者没有权限"))
            #expect(dav.web.requests.count - before <= 4)
            seen.append("\(player.phase)")

            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let lines = try store.getEntries(at: store.position(date: begun), matching: NSPredicate(format: "subsystem == 'win.aroha.player'")).map(\.composedMessage)
            #expect(!lines.isEmpty)
            seen += lines
            // Pieces of it too: mpv unescapes addresses in some of its messages.
            let secrets = [":/%#", "x y", "p@", "%2F%25", "us@er", "us%40er", Data("\(Self.login.user):\(Self.login.password)".utf8).base64EncodedString()]
            for text in seen { for secret in secrets { #expect(!text.contains(secret), "\(text)") } }
        }

        // MARK: What sources give

        @Test func noServerPutsASecretIntoTheHeaders() async throws {
            let item = MediaItem(ref: ItemRef(serverId: "s", itemId: "1"), kind: .movie, title: "t")
            for source in [["SupportsDirectPlay": true, "DirectStreamUrl": "/videos/1/stream"], ["SupportsDirectPlay": true, "Protocol": "Http", "IsRemote": true, "Path": "http://a/b"],
                           ["SupportsDirectPlay": true], ["TranscodingUrl": "/videos/1/master.m3u8"]] as [[String: any Sendable]] {
                let web = try await LocalWeb { $0.target.contains("PlaybackInfo") ? .json(["MediaSources": [source]]) : .json([:], status: 404) }
                defer { web.stop() }
                for kind in [ServerKind.emby, .jellyfin] {
                    let account = ServerAccount(id: "s", kind: kind, name: "s", url: web.address, userId: "u", userName: nil, tokenRef: nil)
                    let found = try await EmbyClient(account: account, token: "TOK").playbackSource(for: item, startPosition: nil, audioStream: nil, subtitleStream: nil)
                    #expect(Set(found.headers.keys) == ["User-Agent"] && found.login == nil)
                }
            }
            let web = try await LocalWeb { _ in
                .json(["MediaContainer": ["Metadata": [["ratingKey": "1", "type": "movie", "title": "t", "Media": [["Part": [["id": 1, "key": "/library/parts/1/a.mkv"]]]]]]]])
            }
            defer { web.stop() }
            let account = ServerAccount(id: "s", kind: .plex, name: "s", url: web.address, userId: "u", userName: nil, tokenRef: nil)
            let found = try await PlexClient(account: account, token: "TOK").playbackSource(for: item, startPosition: nil, audioStream: nil, subtitleStream: nil)
            #expect(found.headers.keys.allSatisfy { !Self.secrets.contains($0.lowercased()) } && !found.headers.values.contains { $0.contains("TOK") })
            #expect(found.login == nil && !found.headers.isEmpty)
        }
    }
}
