import Testing
@testable import ArohaUI

@Suite @MainActor struct PlayerModulesTests {
    /// A module that was removed keeps its place. When it is back, the control bar must still hold only three.
    @Test func removedModulesComeBackWithoutOverfillingTheBar() {
        let pins = ["a", "gone", "b", "c"]
        #expect(PlayerModules.shown(pins, available: ["c", "b", "a"]) == ["a", "b", "c"])
        #expect(PlayerModules.shown(pins, available: ["a", "b", "c", "gone"]) == ["a", "gone", "b"])
        #expect(PlayerModules.shown(pins, available: []).isEmpty)
    }
}
