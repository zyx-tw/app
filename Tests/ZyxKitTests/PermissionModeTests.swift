import Testing
@testable import ZyxKit

/// The host's permission mode (issue #430): unset keeps today's mode, an unknown one is refused, never read as another.
struct PermissionModeTests {
    @Test func unsetIsBypassed() {
        #expect(PermissionMode.parse(nil) == "bypassPermissions")
        #expect(PermissionMode.parse("  ") == "bypassPermissions")
    }

    @Test func everyDocumentedModeIsTaken() {
        for mode in ["default", "acceptEdits", "plan", "auto", "dontAsk", "bypassPermissions"] {
            #expect(PermissionMode.parse(mode) == mode)
        }
        #expect(PermissionMode.parse("manual") == "default")
    }

    @Test func anythingElseIsRefused() {
        for raw in ["Auto", "bypass", "yolo", "auto,default", "dangerously-skip-permissions"] {
            #expect(PermissionMode.parse(raw) == nil)
        }
        #expect(PermissionMode.refusal("yolo").contains("KILO_PERMISSION_MODE=yolo"))
    }
}
