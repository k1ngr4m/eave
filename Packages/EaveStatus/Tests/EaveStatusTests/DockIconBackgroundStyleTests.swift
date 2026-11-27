import Testing
@testable import EaveStatus

struct DockIconBackgroundStyleTests {
    @Test func exposesDarkAndLightStyles() {
        #expect(DockIconBackgroundStyle.allCases == [.dark, .light, .clear])
    }

    @Test func exposesSystemDarkAndLightPreferences() {
        #expect(DockIconBackgroundPreference.allCases == [.system, .dark, .light])
    }
}
