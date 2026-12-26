import Foundation
@preconcurrency import JavaScriptCore
import Observation

/// The comments over the film, as far as other modules may touch them. The danmaku module offers itself through
/// `PluginHost.danmaku` while it is on.
@MainActor
public protocol DanmakuText: AnyObject {
    /// Observable. Another one when other comments were loaded, not when their words were replaced.
    var loaded: Int { get }
    /// Observable. Does the viewer have them on? There are no `texts` while they are off.
    var enabled: Bool { get }
    /// The original words of what is loaded, in order of time, each once.
    func texts() -> [(text: String, count: Int)]
    /// Shows other words for these originals. nil: the originals again. Gone when other comments are loaded.
    func replace(_ words: [String: String]?)
}

extension ScriptPlugin {
    private static let maxReplacement = 8 << 20
    private var danmaku: (any DanmakuText)? {
        jsContext != nil && manifest.requires?.contains("danmaku") == true ? context?.host.danmaku : nil
    }

    func installDanmaku(_ def: (String, Any) -> Void) {
        let texts: @convention(block) () -> String = { [weak self] in
            MainActor.assumeIsolated {
                let list = self?.danmaku?.texts().map { ["text": $0.text, "count": $0.count] as [String: Any] } ?? []
                return (try? JSONSerialization.data(withJSONObject: list)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
            }
        }
        def("danmakuTexts", texts)

        let replace: @convention(block) (JSValue) -> Void = { [weak self] words in
            MainActor.assumeIsolated {
                guard let self, let danmaku = self.danmaku else { return }
                guard let text = Self.text(words) else {
                    self.replacesDanmaku = false
                    return danmaku.replace(nil)
                }
                guard text.utf8.count <= Self.maxReplacement, let words = Self.json(text) as? [String: String] else {
                    return self.refuse("danmaku.replace: needs an object of texts, at most 8 MB")
                }
                self.replacesDanmaku = true
                danmaku.replace(words)
            }
        }
        def("danmakuReplace", replace)

        let onChange: @convention(block) (JSValue) -> Void = { [weak self] fn in
            MainActor.assumeIsolated {
                guard let self, self.manifest.requires?.contains("danmaku") == true else { return }
                self.danmakuHandlers.append(fn)
                if self.danmakuHandlers.count == 1 { self.watchDanmaku() }
            }
        }
        def("danmakuOnChange", onChange)
    }

    private func watchDanmaku() {
        guard let host = context?.host else { return }
        let state: @MainActor @Sendable () -> [Int] = { [weak host] in
            guard let danmaku = host?.danmaku else { return [] }
            return [danmaku.loaded, danmaku.enabled ? 1 : 0]
        }
        let seen = state()
        withObservationTracking { _ = state() } onChange: { [weak self] in
            // This runs just before the change.
            Task { @MainActor in
                guard let self, self.jsContext != nil else { return }
                if state() != seen { for fn in self.danmakuHandlers { self.call(fn, []) } }
                self.watchDanmaku()
            }
        }
    }

    /// The module is switched off: its words go with it.
    func closeDanmaku() {
        if replacesDanmaku { context?.host.danmaku?.replace(nil) }
        replacesDanmaku = false
        danmakuHandlers = []
    }
}
