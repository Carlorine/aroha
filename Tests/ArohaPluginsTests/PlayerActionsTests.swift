import Foundation
import Testing
@testable import ArohaCore
@testable import ArohaPlayer
@testable import ArohaPlugins
@testable import ArohaPluginSDK

/// The code of the error an action ends with, nil when it works.
@MainActor func code(_ work: () async throws -> ActionValue) async -> String? {
    do { _ = try await work(); return nil } catch { return (error as? ActionError)?.code ?? "\(error)" }
}

extension SharedPlayerTests {
    @MainActor @Suite struct PlayerActionsTests {
        let table = PlayerActions.shared

        /// Something is open, paused at 100 s of 1400 s, without an engine.
        private func pretend() -> PlayerModel {
            TestFilms.rehearse()
            let model = PlayerModel.shared
            model.stop()
            model.request = PlaybackRequest(url: URL(string: "http://secret.invalid/film?api_key=abc")!, title: "Show")
            model.session.started = true
            model.phase = .paused
            model.duration = 1400
            model.position = 100
            return model
        }

        @Test func nothingOpenIsSaid() async {
            PlayerModel.shared.stop()
            for name in ["play", "pause", "toggle", "next", "previous", "screenshot"] {
                #expect(await code { try await table.perform(name) } == "not_playing", "\(name)")
            }
            #expect(await code { try await table.perform("seek", ["position": .number(1)]) } == "not_playing")
        }

        @Test func wrongArgumentsNeverReachThePlayer() async {
            let model = pretend()
            defer { model.stop() }
            let wrong: [(String, [String: ActionValue])] = [
                ("seek", [:]), ("seek", ["position": .string("10")]), ("seek", ["position": .number(.nan)]),
                ("seek", ["position": .number(-1)]), ("seek", ["position": .number(1401)]), ("seek", ["position": .null]),
                ("skip", ["seconds": .number(.infinity)]), ("speed", ["value": .number(0)]), ("speed", ["value": .number(4.1)]),
                ("pause", ["now": .bool(true)]), ("screenshot", ["subtitles": .number(1)]),
            ]
            for (name, arguments) in wrong {
                #expect(await code { try await table.perform(name, arguments) } == "invalid_argument", "\(name) \(arguments)")
            }
            #expect(model.position == 100 && model.speed == 1)
        }

        @Test func seekingWaitsForTheFilm() async {
            let model = pretend()
            defer { model.stop() }
            model.session.started = false
            model.phase = .loading
            #expect(await code { try await table.perform("seek", ["position": .number(5)]) } == "not_ready")
            // Nobody would keep it for the film: there is no engine yet.
            #expect(await code { try await table.perform("speed", ["value": .number(2)]) } == "not_ready")
            model.phase = .failed("")
            for name in ["play", "toggle"] { #expect(await code { try await table.perform(name) } == "playback_failed", "\(name)") }
            #expect(await code { try await table.perform("next") } == "no_next")
        }

        @Test func statusKeepsAddressesToItself() async throws {
            let model = pretend()
            defer { model.stop() }
            let status = try await table.perform("status")
            #expect(status["title"] == .string("Show") && status["position"] == .number(100) && status["paused"] == .bool(true))
            model.phase = .failed("http://secret.invalid/film?api_key=abc")
            let text = String(decoding: try JSONEncoder().encode(try await table.perform("status")), as: UTF8.self)
            #expect(!text.contains("secret") && !text.contains("api_key"))
        }

        @Test func valuesSurviveJSON() throws {
            let value = ActionValue.object(["a": .array([.null, .bool(true), .number(1), .number(1.5), .string("1")])])
            #expect(try JSONDecoder().decode(ActionValue.self, from: JSONEncoder().encode(value)) == value)
            // A flag must not come out as a number, nor the other way round.
            #expect(try JSONDecoder().decode(ActionValue.self, from: Data("[1,true]".utf8)) == .array([.number(1), .bool(true)]))
            #expect(String(decoding: try JSONEncoder().encode(ActionValue.number(.infinity)), as: UTF8.self) == "null")
        }

        @Test func aModuleTakesItsActionsAlong() async throws {
            // A context does not keep its host.
            let host = PluginHost()
            defer { withExtendedLifetime(host) {} }
            let context = PluginContext(pluginId: "test.actions", host: host)
            context.add(PlayerAction("test-switch", summary: "", state: { .bool(true) }) { _ in .bool(true) })
            // The player's own can't be taken over.
            context.add(PlayerAction("pause", summary: "") { _ in .string("stolen") })
            #expect(try await table.perform("test-switch") == .bool(true))
            #expect(try await table.perform("status")["states"]?["test-switch"] == .bool(true))
            PlayerModel.shared.stop()
            #expect(await code { try await table.perform("pause") } == "not_playing")
            context.tearDown()
            #expect(await code { try await table.perform("test-switch") } == "unavailable")
            #expect(try await table.perform("status")["states"]?["test-switch"] == nil)
            context.add(PlayerAction("test-switch", summary: "") { _ in .null })
            #expect(!table.has("test-switch"))
        }
    }
}
