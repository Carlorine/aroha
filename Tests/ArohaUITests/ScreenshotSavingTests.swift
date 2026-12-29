import CoreGraphics
import Foundation
import Testing
import ArohaCore
@testable import ArohaPlayer
@testable import ArohaUI

/// The player's own screenshot button: the saved file and the one written again after an edit.
@MainActor @Suite struct ScreenshotSavingTests {
    @Test func savedAndEditedFilesBothKeepTheMetadataOfTheShot() async throws {
        let context = try #require(CGContext(data: nil, width: 320, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        let picture = try #require(context.makeImage())
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("saved-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }

        var options = ScreenshotOptions()
        options.subtitles = false
        options.danmaku = false
        options.watermark = false
        let request = PlaybackRequest(url: URL(fileURLWithPath: "/secret/a.mkv"), title: "某部电影")
        let shot = ScreenshotItem(id: UUID(), fileURL: file, frame: ScreenshotFrame(video: picture, subtitled: nil), danmaku: nil,
                                  stamp: ScreenshotStamp(title: "某部电影", episode: nil, time: "1:05"),
                                  metadata: ScreenshotMetadata(request, position: 65.5, works: WorkStore(fileURL: nil)),
                                  options: options, rendered: picture)
        let position = Data("<aroha:position>65.5</aroha:position>".utf8)

        var saved = try #require(await shot.saved(replacing: false))
        let first = try Data(contentsOf: file)
        #expect(first.range(of: position) != nil)
        #expect(first.range(of: Data("secret".utf8)) == nil)

        saved.options.watermark = true
        _ = try #require(await saved.saved(replacing: true))
        let second = try Data(contentsOf: file)
        #expect(second != first)
        #expect(second.range(of: position) != nil)
    }
}
