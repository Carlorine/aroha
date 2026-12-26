#if os(macOS)
import Foundation
import Testing
@testable import ArohaCore

private let folder = URL(fileURLWithPath: "/Users/mira/Library/Application Support/Aroha/Mounts", isDirectory: true)

private func address(_ text: String) -> ShareMount.Address { ShareMount.Address(text)! }
private func account(_ id: String, _ address: String, user: String = "mira") -> ServerAccount {
    ServerAccount(id: LibraryIndex.accountPrefix + id, kind: .smb, name: id, url: ShareMount.Address(address)!.url, userId: user, userName: user, tokenRef: nil)
}

/// Which share is where. Mounting itself needs a server and isn't tried here.
@Suite struct LibraryShareTests {
    /// An edited address, or another user, must not go on reading the share from before.
    @Test func everyShareHasAPlaceOfItsOwn() {
        let anime = ShareMount.point(address("smb://nas/media/Anime"), user: "mira")
        #expect(ShareMount.point(address("smb://NAS/media/Films"), user: "mira") == anime)
        for (other, user) in [("smb://nas2/media/Anime", "mira"), ("smb://nas/video/Anime", "mira"), ("smb://nas/media/Anime", "tom"), ("smb://nas/media/Anime", "")] {
            #expect(ShareMount.point(address(other), user: user) != anime)
        }
        #expect(ShareMount.point(ServerAccount(id: "e", kind: .emby, name: "", url: "https://nas/media", userId: "", userName: nil, tokenRef: nil)) == nil)
    }

    @Test func aShareThatFinderHasIsUsedAsItIs() {
        let share = address("smb://nas/media/Anime"), own = folder.appendingPathComponent("own", isDirectory: true)
        func find(_ table: [(String, String, String)]) -> String? {
            ShareMount.find(share, at: own, in: table.map { .init(place: $0.0, kind: $0.1, from: $0.2) })?.path
        }
        #expect(find([("/", "apfs", "/dev/disk1")]) == nil)
        #expect(find([("/Volumes/media", "smbfs", "//mira@NAS/media")]) == "/Volumes/media")
        #expect(find([("/Volumes/video", "smbfs", "//mira@nas/video"), ("/Volumes/x", "nfs", "nas/media")]) == nil)
        // Aroha's for another user: that one can go at any time.
        #expect(find([(folder.path + "/other", "smbfs", "//tom@nas/media")]) == nil)
        #expect(find([("/Volumes/media", "smbfs", "//mira@nas/media"), (own.path, "smbfs", "//mira@nas/media")]) == own.path)
    }

    /// Removing one library leaves a film of the other one playing. What was only tried is not left behind.
    @MainActor @Test func aShareGoesWithItsLastLibrary() {
        let anime = account("1", "smb://nas/media/Anime"), films = account("2", "smb://nas/media/Films"), other = account("3", "smb://nas/video")
        let media = ShareMount.point(anime)!, video = ShareMount.point(other)!
        #expect(LibraryCenter.shares([anime, films, other], []) == [media, video])
        #expect(LibraryCenter.shares([films, other], []) == [media, video])
        #expect(LibraryCenter.shares([other], []) == [video])
        #expect(LibraryCenter.shares([other], [media]) == [media, video])
        #expect(LibraryCenter.shares([], []).isEmpty)
    }
}
#endif
