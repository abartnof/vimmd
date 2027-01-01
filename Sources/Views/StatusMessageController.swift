import Foundation

/// Owns the lifecycle and display policy for the VimMD status bar's message slot.
///
/// ## Why this module exists
/// Previously, status messages were managed via several loosely coupled fields on
/// `VimMDDocument` (`currentStatusMessage`, `isCurrentStatusMessageWarning`,
/// `lastErrorStatusMessage`, `loadDiagnosticStatusMessage`) plus an ad-hoc check
/// that re-displayed `session.lastSearchPattern` on every `COMMAND -> NORMAL`
/// transition. That created two affordance bugs:
///
/// 1. **Stale search echoes**: `/pattern` remained on-screen indefinitely after a
///    search finished, making it look like an active mode or pending command long
///    after the user returned to normal editing.
/// 2. **Phantom re-display**: Running an unrelated Ex command (e.g. `:w` or pressing
///    `Esc` in command mode) echoed the previous search pattern again even though
///    no search had occurred.
///
/// ## Affordance model (Vim-like transient feedback)
/// The status bar message slot is designed to stay **empty during calm editing**.
/// Each message category follows an explicit lifetime tied to user actions rather
/// than arbitrary timers:
///
/// | Kind | Examples | Rendered as warning? | Cleared by |
/// | --- | --- | --- | --- |
/// | `.none` | *(empty)* | No | — |
/// | `.searchEcho` | `/These`, `?pattern` | No | Next user action (`handleUserAction`), command cancel, or replacement |
/// | `.transientFeedback` | `"file.md" 148L, 2048B written`, wrap toggle | No | Next user action (`handleUserAction`), command cancel, or replacement |
/// | `.error` | `[Warning] E492: Not an editor command` | Yes (orange) | When `session.lastError` clears (next `syncError(nil)`) or replacement |
/// | `.actionWarning` | `[Warning] E37: No write since last change` | Yes (orange) | Next user action (`handleUserAction`), command cancel, or replacement |
/// | `.loadDiagnostic` | `[Warning] Unclosed quote at line 2` | Yes (orange) | Clean re-read (`handleLoadDiagnostic(nil)`) or replacement |
///
/// ## Critical ordering invariant
/// `handleUserAction()` must be called **at the start** of a keystroke (before
/// feeding keys to the Vim engine), *not* inside `updateStatusDisplay()`.
///
/// Why? Within a single `keyDown` event:
/// - `updateStatusDisplay()` may run multiple times (from `onModeChanged`,
///   `onCursorMoved`, and `onStatusChanged`). Clearing inside it would immediately
///   erase a `.searchEcho` or `.transientFeedback` that the keystroke just produced.
/// - Calling `handleUserAction()` before `session.feedKeys(...)` ensures the *old*
///   message is dismissed cleanly while allowing the *current* keystroke (such as
///   `:w<CR>`, `/foo<CR>`, `n`, or `N`) to emit a fresh confirmation that survives
///   the trailing `updateStatusDisplay()` passes.
///
/// ## Threading
/// Main-thread UI state only (matches `VimMDDocument` and `VimMDTextView`).
public final class StatusMessageController {

    /// Semantic category governing how long a status bar message stays visible.
    public enum Kind: Equatable {
        /// No message; status bar shows only the mode badge and cursor position.
        case none
        /// Confirmation of a search execution (`/foo<CR>`, `?foo<CR>`) or jump (`n`, `N`).
        case searchEcho
        /// Confirmation of a completed non-search action (save, wrap toggle, etc.).
        case transientFeedback
        /// Engine-reported error sourced from `VimSession.lastError`.
        case error
        /// Document-level warning from a user action (e.g. `E37`, `E32`, `E212`).
        case actionWarning
        /// Non-modal file malformation diagnostic computed on load/re-read.
        case loadDiagnostic
    }

    /// Snapshot of the currently displayed status message.
    public struct State: Equatable {
        public let text: String
        public let isWarning: Bool
        public let kind: Kind

        public static let empty = State(text: "", isWarning: false, kind: .none)
    }

    /// Current status message state. Read-only outside this controller.
    public private(set) var state: State = .empty

    /// Current display text (`""` when empty).
    public var text: String { state.text }

    /// Whether the current message should be styled as a warning (orange text).
    public var isWarning: Bool { state.isWarning }

    /// The exact text last posted by a load diagnostic, if it is still the active
    /// message (or `nil` if none / overwritten by another message).
    ///
    /// Used to guarantee that a clean re-read clears only a stale load diagnostic
    /// and never clobbers unrelated feedback such as a save confirmation.
    public var activeLoadDiagnosticText: String? {
        state.kind == .loadDiagnostic ? state.text : nil
    }

    /// The exact text last posted from `VimSession.lastError`, if still active.
    public var activeErrorText: String? {
        state.kind == .error ? state.text : nil
    }

    public init() {}

    // MARK: - Posting Messages

    /// Displays a transient search echo (e.g. `"/These"` or `"?foo"`).
    ///
    /// Call only when the user actually executes a `/` or `?` search or navigates
    /// with `n` / `N`. Never call on arbitrary `COMMAND -> NORMAL` transitions.
    public func showSearchEcho(_ patternWithPrefix: String) {
        let trimmed = patternWithPrefix
        guard !trimmed.isEmpty else {
            clear()
            return
        }
        state = State(text: trimmed, isWarning: false, kind: .searchEcho)
    }

    /// Displays transient action feedback (e.g. save confirmation or wrap toggle).
    public func showTransientFeedback(_ text: String) {
        guard !text.isEmpty else {
            clear()
            return
        }
        state = State(text: text, isWarning: false, kind: .transientFeedback)
    }

    /// Displays a document-level warning produced by a user action (e.g. `E37`).
    ///
    /// Formatted consistently with the `[Warning] ` prefix only by callers that
    /// choose the exact Vim error wording.
    public func showActionWarning(_ text: String) {
        guard !text.isEmpty else {
            clear()
            return
        }
        state = State(text: text, isWarning: true, kind: .actionWarning)
    }

    /// Displays a generic status message, matching the legacy `showStatusMessage` API.
    ///
    /// - If `text` is empty, clears the slot.
    /// - If `isWarning` is true, records as `.actionWarning`.
    /// - Otherwise records as `.transientFeedback`.
    public func showMessage(_ text: String, isWarning: Bool) {
        if text.isEmpty {
            clear()
        } else if isWarning {
            state = State(text: text, isWarning: true, kind: .actionWarning)
        } else {
            state = State(text: text, isWarning: false, kind: .transientFeedback)
        }
    }

    /// Updates the slot for a file load diagnostic.
    ///
    /// - When `text` is non-nil, posts it as `.loadDiagnostic` (warning styling).
    /// - When `text` is `nil` (a clean load or re-read), clears the slot **only** if
    ///   it is currently displaying a `.loadDiagnostic`. Unrelated messages (such as
    ///   save feedback) are preserved.
    public func handleLoadDiagnostic(_ text: String?) {
        guard let text = text, !text.isEmpty else {
            if state.kind == .loadDiagnostic {
                clear()
            }
            return
        }
        state = State(text: text, isWarning: true, kind: .loadDiagnostic)
    }

    // MARK: - Synchronization & Clearing

    /// Synchronizes engine-reported errors (`VimSession.lastError`).
    ///
    /// - When `rawError` is non-empty, normalizes the `[Warning] ` prefix and posts
    ///   it as `.error`.
    /// - When `rawError` is `nil` or empty, clears the slot **only** if the current
    ///   message is an `.error`. All other kinds are left intact.
    public func syncError(_ rawError: String?) {
        if let err = rawError, !err.isEmpty {
            let warningText = err.hasPrefix("[Warning]") ? err : "[Warning] \(err)"
            state = State(text: warningText, isWarning: true, kind: .error)
        } else if state.kind == .error {
            clear()
        }
    }

    /// Dismisses transient feedback, search echoes, and action warnings when the user
    /// begins a new editing/navigation action.
    ///
    /// Must be called **before** feeding the keystroke into the Vim engine so any
    /// fresh feedback emitted by that keystroke (e.g. `:w<CR>`, `/foo<CR>`, `n`, `N`)
    /// is preserved.
    ///
    /// `.error` is controlled strictly by `syncError(_:)` and `.loadDiagnostic` is
    /// controlled strictly by `handleLoadDiagnostic(_:)`, so neither is wiped here.
    public func handleUserAction() {
        switch state.kind {
        case .searchEcho, .transientFeedback, .actionWarning:
            clear()
        case .none, .error, .loadDiagnostic:
            break
        }
    }

    /// Clears transient state when the user cancels command mode (`Esc`).
    ///
    /// Leaves `.loadDiagnostic` intact so opening a malformed file and pressing `Esc`
    /// doesn't silently hide the file diagnostic.
    public func handleCommandCancelled() {
        switch state.kind {
        case .searchEcho, .transientFeedback, .actionWarning, .error:
            clear()
        case .none, .loadDiagnostic:
            break
        }
    }

    /// Unconditionally resets the status message slot to `.empty`.
    public func clear() {
        state = .empty
    }
}
