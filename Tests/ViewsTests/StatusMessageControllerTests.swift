import Foundation
import Views

func runTest(name: String, test: () throws -> Void) -> Bool {
    print("[RUN ] \(name)")
    do {
        try test()
        print("[PASS] \(name)")
        return true
    } catch {
        print("[FAIL] \(name): \(error)")
        return false
    }
}

func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "", file: String = #file, line: Int = #line) throws {
    guard actual == expected else {
        throw NSError(
            domain: "StatusMessageControllerTests",
            code: line,
            userInfo: [NSLocalizedDescriptionKey: "Assertion failed at \(file):\(line) \(message): got '\(actual)', expected '\(expected)'"]
        )
    }
}

func testInitialStateIsEmpty() throws {
    let controller = StatusMessageController()
    try assertEqual(controller.state, .empty)
    try assertEqual(controller.text, "")
    try assertEqual(controller.isWarning, false)
    try assertEqual(controller.activeLoadDiagnosticText, nil)
    try assertEqual(controller.activeErrorText, nil)
}

func testSearchEchoClearsOnUserActionNotOnSyncErrorNil() throws {
    let controller = StatusMessageController()
    controller.showSearchEcho("/These")
    try assertEqual(controller.state.kind, .searchEcho)
    try assertEqual(controller.text, "/These")
    try assertEqual(controller.isWarning, false)

    // Trailing updateStatusDisplay calls syncError(nil) — must NOT wipe the fresh search echo.
    controller.syncError(nil)
    try assertEqual(controller.text, "/These")

    // Next user action dismisses the search echo.
    controller.handleUserAction()
    try assertEqual(controller.state, .empty)
}

func testTransientFeedbackClearsOnUserActionNotOnSyncErrorNil() throws {
    let controller = StatusMessageController()
    controller.showTransientFeedback("\"notes.md\" 148L, 2048B written")
    try assertEqual(controller.state.kind, .transientFeedback)
    try assertEqual(controller.isWarning, false)

    controller.syncError(nil)
    try assertEqual(controller.text, "\"notes.md\" 148L, 2048B written")

    controller.handleUserAction()
    try assertEqual(controller.state, .empty)
}

func testActionWarningClearsOnUserAction() throws {
    let controller = StatusMessageController()
    controller.showActionWarning("[Warning] E37: No write since last change (add ! to override)")
    try assertEqual(controller.state.kind, .actionWarning)
    try assertEqual(controller.isWarning, true)

    controller.syncError(nil)
    try assertEqual(controller.state.kind, .actionWarning)

    controller.handleUserAction()
    try assertEqual(controller.state, .empty)
}

func testEngineErrorLifecycle() throws {
    let controller = StatusMessageController()
    controller.syncError("E492: Not an editor command: bogus")
    try assertEqual(controller.state.kind, .error)
    try assertEqual(controller.text, "[Warning] E492: Not an editor command: bogus")
    try assertEqual(controller.isWarning, true)
    try assertEqual(controller.activeErrorText, "[Warning] E492: Not an editor command: bogus")

    // Already prefixed errors must not double-prefix.
    controller.syncError("[Warning] E35: No previous regular expression")
    try assertEqual(controller.text, "[Warning] E35: No previous regular expression")

    // User action does not clear an active engine error; syncError(nil) owns it.
    controller.handleUserAction()
    try assertEqual(controller.state.kind, .error)

    controller.syncError(nil)
    try assertEqual(controller.state, .empty)
    try assertEqual(controller.activeErrorText, nil)
}

func testLoadDiagnosticPreservedAcrossUserActionAndCancel() throws {
    let controller = StatusMessageController()
    controller.handleLoadDiagnostic("[Warning] Unclosed quote at line 2")
    try assertEqual(controller.state.kind, .loadDiagnostic)
    try assertEqual(controller.isWarning, true)
    try assertEqual(controller.activeLoadDiagnosticText, "[Warning] Unclosed quote at line 2")

    controller.handleUserAction()
    try assertEqual(controller.state.kind, .loadDiagnostic)

    controller.handleCommandCancelled()
    try assertEqual(controller.state.kind, .loadDiagnostic)

    controller.syncError(nil)
    try assertEqual(controller.state.kind, .loadDiagnostic)

    // Clean re-read clears the stale load diagnostic.
    controller.handleLoadDiagnostic(nil)
    try assertEqual(controller.state, .empty)
    try assertEqual(controller.activeLoadDiagnosticText, nil)
}

func testCleanRereadDoesNotClobberUnrelatedFeedback() throws {
    let controller = StatusMessageController()
    controller.handleLoadDiagnostic("[Warning] Unclosed quote at line 2")
    controller.showTransientFeedback("\"f.csv\" 2L, 10B written")
    try assertEqual(controller.activeLoadDiagnosticText, nil)

    controller.handleLoadDiagnostic(nil)
    try assertEqual(controller.text, "\"f.csv\" 2L, 10B written")
    try assertEqual(controller.state.kind, .transientFeedback)
}

func testCommandCancelClearsTransientAndErrors() throws {
    let controller = StatusMessageController()

    controller.showSearchEcho("/foo")
    controller.handleCommandCancelled()
    try assertEqual(controller.state, .empty)

    controller.showTransientFeedback("Copied header")
    controller.handleCommandCancelled()
    try assertEqual(controller.state, .empty)

    controller.showActionWarning("[Warning] E32: No file name")
    controller.handleCommandCancelled()
    try assertEqual(controller.state, .empty)

    controller.syncError("E486: Pattern not found: foo")
    controller.handleCommandCancelled()
    try assertEqual(controller.state, .empty)
}

func testEmptyInputsClearSlot() throws {
    let controller = StatusMessageController()
    controller.showSearchEcho("/foo")
    controller.showSearchEcho("")
    try assertEqual(controller.state, .empty)

    controller.showTransientFeedback("ok")
    controller.showTransientFeedback("")
    try assertEqual(controller.state, .empty)

    controller.showActionWarning("warn")
    controller.showMessage("", isWarning: false)
    try assertEqual(controller.state, .empty)
}

let tests: [(String, () throws -> Void)] = [
    ("testInitialStateIsEmpty", testInitialStateIsEmpty),
    ("testSearchEchoClearsOnUserActionNotOnSyncErrorNil", testSearchEchoClearsOnUserActionNotOnSyncErrorNil),
    ("testTransientFeedbackClearsOnUserActionNotOnSyncErrorNil", testTransientFeedbackClearsOnUserActionNotOnSyncErrorNil),
    ("testActionWarningClearsOnUserAction", testActionWarningClearsOnUserAction),
    ("testEngineErrorLifecycle", testEngineErrorLifecycle),
    ("testLoadDiagnosticPreservedAcrossUserActionAndCancel", testLoadDiagnosticPreservedAcrossUserActionAndCancel),
    ("testCleanRereadDoesNotClobberUnrelatedFeedback", testCleanRereadDoesNotClobberUnrelatedFeedback),
    ("testCommandCancelClearsTransientAndErrors", testCommandCancelClearsTransientAndErrors),
    ("testEmptyInputsClearSlot", testEmptyInputsClearSlot),
]

print("=== StatusMessageControllerTests ===")
var passed = 0
for (name, test) in tests {
    if runTest(name: name, test: test) {
        passed += 1
    } else {
        exit(1)
    }
}
print("Result: \(passed)/\(tests.count) tests passed.")
