import Foundation
import Testing
@testable import ArohaCore
@testable import ArohaPlayer

/// A WebDAV address that sends whoever wants the film on to a drive, with a link that only works for a while.
private final class Drive: LibraryFiles, @unchecked Sendable {
    private let lock = NSLock()
    private var number = 1
    private(set) var dav: LocalWeb!
    private(set) var drive: LocalWeb!

    init(_ film: Data) async throws {
        drive = try await LocalWeb { [unowned self] request in
            request.target.hasSuffix("sign=\(sign)") ? .file(film, for: request) : LocalWeb.Answer(status: 403)
        }
        dav = try await LocalWeb { [unowned self] _ in LocalWeb.Answer(status: 302, headers: ["Location": "\(drive.address)/raw?sign=\(sign)"]) }
    }

    var sign: Int { lock.withLock { number } }
    func expire() { lock.withLock { number += 1 } }
    func stop() { dav.stop(); drive.stop() }

    func list(_ folder: String) async throws -> [LibraryEntry] {
        [LibraryEntry(path: "Film (2001).mkv", isFolder: false, size: 9, date: Date(timeIntervalSince1970: 1_790_000_000))]
    }
    func data(_ path: String) async throws -> Data { Data() }
    func address(_ path: String) async throws -> LibraryAddress {
        guard let web = WebDAVFiles(address: dav.address, user: "", password: "") else { throw LibraryFailure.badAddress }
        return try await web.address(path)
    }
}

private struct NoLookup: LibraryLookup {
    func search(_ words: String) -> [LibrarySubject] { [] }
    func subject(_ id: Int) -> LibrarySubject? { nil }
    func chapters(_ id: Int) -> [BangumiChapter] { [] }
    func sequels(_ id: Int) -> [Int] { [] }
}

extension SharedPlayerTests {
    @MainActor @Suite(.serialized) struct LibraryRetryTests {
        @Test func aLinkThatRanOutIsAskedForAgain() async throws {
            TestFilms.rehearse()
            let files = try await Drive(try Data(contentsOf: TestFilms.file(1))), works = WorkStore(fileURL: nil)
            let home = FileManager.default.temporaryDirectory.appendingPathComponent("aroha-retry-\(UUID().uuidString)")
            let account = ServerAccount(id: LibraryIndex.accountPrefix + "drive", kind: .webdav, name: "drive", url: files.dav.address, userId: "", userName: nil, tokenRef: nil)
            let client = LibraryClient(account: account, files: files, home: home, store: works, lookup: NoLookup(),
                                       downloads: LocalShows(memory: home, store: works))
            let launcher = PlaybackLauncher.shared, model = PlayerModel.shared
            launcher.standIn = .init(client: client, works: works)
            defer {
                model.stop()
                launcher.standIn = nil
                files.stop()
                try? FileManager.default.removeItem(at: home)
            }
            _ = try await client.scan()
            let film = try #require(try await client.items(ItemQuery(kinds: [.movie])).items.first)

            try await launcher.play(film, at: 20)
            #expect(await TestRoom.until(20) { model.session.started && model.position >= 20 })
            #expect(model.request?.url.absoluteString == "\(files.drive.address)/raw?sign=1")
            let asked = files.dav.requests.count

            files.expire()
            model.retry()
            #expect(await TestRoom.until(20) { model.session.started && model.position >= 20 })
            #expect(model.request?.url.absoluteString == "\(files.drive.address)/raw?sign=2")
            // What reads the film beside the player takes the address from here, and it is still the same film.
            #expect(model.request?.source?.url == model.request?.url && model.request?.item?.id == film.id && launcher.current?.id == film.id)
            #expect(files.dav.requests.count == asked + 1)

            // A copy that another module has put in its place stays.
            var copy = try #require(model.request)
            copy.url = TestFilms.file(1)
            for _ in 1...2 { #expect(await launcher.renewed(copy) == nil) }
            #expect(files.dav.requests.count == asked + 1)

            // Nor does a download that was played as such, however often.
            copy.source?.url = copy.url
            for _ in 1...3 { #expect(await launcher.renewed(copy) == nil) }
            #expect(files.dav.requests.count == asked + 1)
        }
    }
}
