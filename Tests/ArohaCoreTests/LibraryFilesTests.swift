import Foundation
import Testing
@testable import ArohaCore

private func open(_ web: LibraryWeb, password: String = LibraryWeb.password) throws -> WebDAVFiles {
    try #require(WebDAVFiles(address: web.address, user: LibraryWeb.user, password: password))
}

private final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

@Suite struct LibraryFilesTests {
    @Test(arguments: [LibraryWeb.Style.path, .whole, .relative, .unencoded, .otherRoot]) func listsWhateverTheServerWrites(_ style: LibraryWeb.Style) async throws {
        let web = try await LibraryWeb(style: style)
        web.add("番剧/葬送的芙莉莲/第 1 集 & more.mkv", Data(count: 12))
        web.add("番剧/readme.txt")
        let files = try open(web)
        #expect(try await files.list("").map(\.path) == ["番剧"])
        #expect(try await files.list("番剧").map(\.path) == ["番剧/readme.txt", "番剧/葬送的芙莉莲"])
        let show = try await files.list("番剧/葬送的芙莉莲")
        #expect(show.map(\.path) == ["番剧/葬送的芙莉莲/第 1 集 & more.mkv"])
        #expect(show.first?.size == 12 && show.first?.isFolder == false && show.first!.date > Date(timeIntervalSince1970: 1_700_000_000))
    }

    @Test(arguments: [LibraryWeb.SignIn.basic, .digest]) func signsInTheWayTheServerAsks(_ signIn: LibraryWeb.SignIn) async throws {
        let web = try await LibraryWeb(signIn: signIn)
        web.add("Show #1 100%?.mkv")
        let files = try open(web)
        #expect(try await files.list("").map(\.path) == ["Show #1 100%?.mkv"])
        // Nothing is sent before the server has said how.
        #expect(web.requests.first?.headers["authorization"] == nil)
        let found = try await files.address("Show #1 100%?.mkv")
        #expect(found.login == StreamLogin(user: LibraryWeb.user, password: LibraryWeb.password))
        // Both can end up on another server or in a log.
        #expect(found.headers.keys.sorted() == ["User-Agent"])
        #expect(found.url.user == nil && found.url.password == nil && found.url.absoluteString == web.address + "/Show%20%231%20100%25%3F.mkv")
        #expect(web.requests.last?.headers["user-agent"] == found.headers["User-Agent"])
    }

    @Test func aWrongPasswordIsNotAnOfflineServer() async throws {
        let web = try await LibraryWeb(signIn: .digest)
        let files = try open(web, password: "no")
        await #expect(throws: LibraryFailure.denied) { try await files.list("") }
        let gone = try #require(WebDAVFiles(address: "http://127.0.0.1:1/dav", user: "", password: ""))
        await #expect(throws: LibraryFailure.offline) { try await gone.list("") }
    }

    /// A scan and a film that begin together both learn how to sign in from their own answer.
    @Test(arguments: [LibraryWeb.SignIn.basic, .digest]) func twoFirstRequestsAtOnce(_ signIn: LibraryWeb.SignIn) async throws {
        let web = try await LibraryWeb(signIn: signIn)
        web.add("a.mkv")
        web.gather(2)
        let files = try open(web)
        async let list = files.list(""), film = files.address("a.mkv")
        #expect(try await list.map(\.path) == ["a.mkv"])
        #expect(try await film.login?.user == LibraryWeb.user)
        #expect(web.requests.filter { $0.headers["authorization"] != nil }.map(\.method).sorted() == ["GET", "PROPFIND"])
    }

    /// A front for a cloud drive: the player goes to the drive, and the password stays here.
    @Test func aRedirectElsewhereGetsNoPassword() async throws {
        let web = try await LibraryWeb(signIn: .basic), drive = try await LibraryWeb()
        web.add("a.mkv")
        web.move("a.mkv", to: drive.address + "/raw/a.mkv?sign=1")
        let found = try await open(web).address("a.mkv")
        #expect(found.url.absoluteString == drive.address + "/raw/a.mkv?sign=1" && found.login == nil && found.headers["Authorization"] == nil)
        #expect(drive.requests.isEmpty)
        await #expect(throws: LibraryFailure.gone) { try await open(web).address("b.mkv") }
    }

    @Test func addressesLoseTheirPassword() {
        #expect(WebDAVFiles.cleaned("davs://me:secret@nas.local/dav/") == "https://nas.local/dav")
        #expect(WebDAVFiles.cleaned("http://192.168.1.2:5005") == "http://192.168.1.2:5005")
        #expect(WebDAVFiles.cleaned("nas.example.com/dav//") == "https://nas.example.com/dav")
        let share = ShareMount.Address("smb://me:secret@nas.local/媒体 库/Anime")
        #expect(share?.host == "nas.local" && share?.share == "媒体 库" && share?.folder == "Anime")
        #expect(share.flatMap { ShareMount.Address(url: $0.url) } == share)
        #expect(ShareMount.Address("nas.local", share: "media") == ShareMount.Address("\\\\nas.local\\media"))
        #expect(ShareMount.Address("nas.local") == nil)
    }

    /// Several readers ask at once while the share is still being mounted.
    @Test func everyReaderGetsTheFolderInTheShare() async throws {
        let mounts = Count(), address = try #require(ShareMount.Address("smb://nas/media/Anime"))
        let mount = ShareMount(address) {
            mounts.add()
            Thread.sleep(forTimeInterval: 0.1)
            return URL(fileURLWithPath: "/tmp/media", isDirectory: true)
        }
        let folders = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<8 { group.addTask { try await mount.folder().path } }
            return try await group.reduce(into: Set<String>()) { $0.insert($1) }
        }
        #expect(folders == ["/tmp/media/Anime"])
        #expect(mounts.value == 1)
    }

    @Test func foldersLeaveOutLinksAndHiddenFiles() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aroha-library-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Show"), withIntermediateDirectories: true)
        for name in ["Show/01.mkv", ".hidden.mkv"] { try Data(count: 5).write(to: home.appendingPathComponent(name)) }
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("loop"), withDestinationURL: home)
        let files = FolderFiles(folder: home)
        #expect(try await files.list("").map(\.path) == ["Show"])
        #expect(try await files.list("Show").map(\.size) == [5])
        #expect(try await files.address("Show/01.mkv").url.path == home.appendingPathComponent("Show/01.mkv").path)
        await #expect(throws: LibraryFailure.gone) { try await files.address("Show/02.mkv") }
        await #expect(throws: LibraryFailure.gone) { try await files.list("Other") }
        await #expect(throws: LibraryFailure.offline) { try await FolderFiles(folder: home.appendingPathComponent("unplugged")).list("") }
    }
}
