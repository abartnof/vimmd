import Foundation
import CBridge

/// Embedded Neovim (`nvim --embed`) backend powering `VimSession` for text documents.
///
/// Communicates with a headless Neovim child process over MessagePack-RPC via `NvimRPCClient`.
/// All cursor and visual anchor coordinates exposed by this class use VimMD's 1-based
/// `(line, UTF-8 byteCol)` convention, matching `libvim_bridge.h`.
internal final class NvimEmbeddedBackend {

    // MARK: - Callbacks (wired by VimSession)

    var onLineDelta: ((_ startLine: Int, _ deletedCount: Int, _ newLines: [String]) -> Void)?
    var onYank: ((_ text: String, _ linewise: Bool) -> Void)?
    var onSystemAction: ((VimSystemAction) -> Void)?
    var onModeChanged: ((VimEngineMode) -> Void)?
    var onStatusChanged: (() -> Void)?

    // MARK: - Cached State

    private var client: NvimRPCClient?
    private var chanId: Int = 0
    private var isBlocking: Bool = false

    private(set) var isValid: Bool = false
    private(set) var mode: VimEngineMode = VIM_MODE_NORMAL
    private(set) var commandLineBuffer: String = ""
    private(set) var cursor: VimBytePos = VimBytePos(line: 1, byteCol: 1)
    private(set) var visualAnchor: VimBytePos = VimBytePos(line: 1, byteCol: 1)
    private(set) var isVisualLinewise: Bool = false
    private(set) var commandCount: Int = 0
    private(set) var hasPendingCommand: Bool = false
    private(set) var lastSearchPattern: String?
    private(set) var shouldQuit: Bool = false
    private(set) var isDirty: Bool = false
    private(set) var pendingAction: VimSystemAction = VIM_ACTION_NONE
    private(set) var lastError: String?
    private(set) var canUndo: Bool = false
    private(set) var canRedo: Bool = false

    /// In-memory mirror of the Neovim buffer lines, updated by `nvim_buf_lines_event`.
    /// Allows `serializeBuffer()` to succeed in O(N) without issuing an RPC that could
    /// deadlock when Neovim is in a `blocking` state.
    private var cachedLines: [String]

    /// Tracks the unnamed register (`"`) to detect cuts/deletes (`d`, `c`, `x`, `s`)
    /// because Neovim's `TextYankPost` only fires on `y` operators by default.
    private var lastRegText: String = ""
    private var lastRegType: String = "v"
    private var lastYankCache: (text: String, linewise: Bool)?
    private var suppressRegisterYankCheck: Bool = false
    private var yankEmittedThisCall: Bool = false

    /// Tracks whether the next keystroke is expected to be a literal argument
    /// (e.g. after `f`, `F`, `t`, `T`, `r`, `m`, `"`) so digits aren't accumulated as counts.
    private var awaitingCharArg: Bool = false

    var isEmptyVisualSelection: Bool {
        guard mode == VIM_MODE_VISUAL, !isVisualLinewise else { return false }
        guard cursor.line == visualAnchor.line && cursor.byteCol == visualAnchor.byteCol else {
            return false
        }
        let idx = Int(cursor.line) - 1
        guard idx >= 0 && idx < cachedLines.count else { return true }
        return cachedLines[idx].isEmpty
    }

    var yankBuffer: (text: String, linewise: Bool)? {
        if let cached = lastYankCache {
            return cached
        }
        if !lastRegText.isEmpty {
            return (lastRegText, lastRegType == "V")
        }
        return nil
    }

    // MARK: - Lifecycle

    init(initialText: String) throws {
        let normalized = Self.normalizeLineEndings(initialText)
        let lines = normalized.isEmpty ? [""] : normalized.components(separatedBy: "\n")
        self.cachedLines = lines

        let rpc = try NvimRPCClient()
        self.client = rpc
        rpc.onNotification = { [weak self] notification in
            self?.handleNotification(notification)
        }
        rpc.onNotificationBatch = { [weak self] batch in
            self?.handleNotificationBatch(batch)
        }

        do {
            // 1. Retrieve RPC channel id
            let apiInfo = try rpc.request("nvim_get_api_info")
            guard let infoArr = apiInfo.asArray, let first = infoArr.first?.asInt else {
                throw NvimRPCError.protocolError("nvim_get_api_info did not return channel id")
            }
            self.chanId = first

            // 2. Attach headless UI with ext_cmdline + ext_messages
            let uiOptions: MsgPackValue = .map([
                (.string("ext_cmdline"), .bool(true)),
                (.string("ext_messages"), .bool(true)),
            ])
            _ = try rpc.request("nvim_ui_attach", params: [.int(80), .int(24), uiOptions])
            rpc.drainNotifications()

            // 3. Single Lua bootstrap round-trip
            let luaLines: [MsgPackValue] = lines.map { .string($0) }
            _ = try rpc.request("nvim_exec_lua", params: [
                .string(Self.bootstrapLuaScript),
                .array([.int(Int64(first)), .array(luaLines)]),
            ])
            // 3b. Attach buffer via RPC so Neovim emits nvim_buf_lines_event notifications
            _ = try rpc.request("nvim_buf_attach", params: [.int(0), .bool(false), .map([])])
            rpc.drainNotifications()

            // 4. Seed initial cached snapshot cleanly without firing yank callbacks
            self.suppressRegisterYankCheck = true
            self.refreshSnapshotIfNotBlocking()
            self.suppressRegisterYankCheck = false

            self.isDirty = false
            self.canUndo = false
            self.canRedo = false
            self.isValid = true
        } catch {
            rpc.close()
            self.client = nil
            self.isValid = false
            throw error
        }
    }

    deinit {
        close()
    }

    func close() {
        isValid = false
        if let rpc = client {
            rpc.onNotification = nil
            rpc.onNotificationBatch = nil
            rpc.close()
            client = nil
        }
    }

    // MARK: - Lua Bootstrap

    private static let bootstrapLuaScript = """
    local chan, initial_lines = ...

    vim.o.swapfile = false
    vim.o.backup = false
    vim.o.writebackup = false
    vim.o.undofile = false
    vim.o.modeline = false
    vim.o.shada = ""
    vim.o.hidden = true
    vim.o.showcmdloc = "statusline"
    vim.o.ttimeout = true
    vim.o.ttimeoutlen = 0
    vim.o.timeout = true
    vim.o.timeoutlen = 1000
    vim.o.autoindent = false
    vim.o.smartindent = false
    vim.o.cindent = false
    vim.o.startofline = true

    -- Remove Neovim 0.13 default snippet <Tab>/<S-Tab> insert/select mappings
    -- so literal Tab always inserts a tab character cleanly.
    pcall(vim.keymap.del, { "i", "s" }, "<Tab>")
    pcall(vim.keymap.del, { "i", "s" }, "<S-Tab>")

    local buf = vim.api.nvim_get_current_buf()
    vim.o.undolevels = -1
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, initial_lines)
    vim.bo[buf].modified = false
    vim.o.undolevels = 1000
    vim.api.nvim_win_set_cursor(0, {1, 0})

    local group = vim.api.nvim_create_augroup("VimMD", { clear = true })
    vim.api.nvim_create_autocmd("TextYankPost", {
        group = group,
        callback = function()
            local ev = vim.v.event
            if not ev then return end
            local lines = ev.regcontents or {}
            if #lines == 0 then return end
            local is_linewise = (ev.regtype == "V")
            local text = table.concat(lines, "\\n")
            if is_linewise then
                text = text .. "\\n"
            end
            vim.rpcnotify(chan, "vimmd_yank", text, is_linewise)
        end,
    })

    local action_map = {
        w = "save",
        ["w!"] = "save_force",
        wa = "save_all",
        wall = "save_all",
        q = "quit",
        ["q!"] = "quit_force",
        wq = "save_and_quit",
        ["wq!"] = "save_and_quit",
        x = "save_and_quit",
        xit = "save_and_quit",
        qa = "quit_all",
        qall = "quit_all",
        ["qa!"] = "quit_all_force",
        ["qall!"] = "quit_all_force",
        ["e!"] = "reload_force",
        ["edit!"] = "reload_force",
        ZZ = "save_and_quit",
        ZQ = "quit_force",
    }

    vim.keymap.set("n", "ZZ", function()
        vim.rpcnotify(chan, "vimmd_action", "save_and_quit")
    end, { noremap = true, silent = true })

    vim.keymap.set("n", "ZQ", function()
        vim.rpcnotify(chan, "vimmd_action", "quit_force")
    end, { noremap = true, silent = true })

    vim.keymap.set("c", "<CR>", function()
        if vim.fn.getcmdtype() == ":" then
            local cmd = vim.fn.getcmdline():match("^%s*(.-)%s*$")
            local action = action_map[cmd]
            if action then
                vim.rpcnotify(chan, "vimmd_action", action)
                return "\\003"
            end
        end
        return "\\r"
    end, { expr = true, noremap = true, replace_keycodes = false })

    _G.__vimmd = {
        buf = buf,
        chan = chan,
        snapshot = function()
            local m = vim.api.nvim_get_mode()
            local pos = vim.fn.getpos(".")
            local vpos = vim.fn.getpos("v")
            local ut = vim.fn.undotree(buf)
            local seq_cur = ut.seq_cur or 0
            local seq_last = ut.seq_last or 0
            return {
                mode = m.mode or "n",
                line = pos[2] or 1,
                col = pos[3] or 1,
                v_line = vpos[2] or 1,
                v_col = vpos[3] or 1,
                dirty = vim.bo[buf].modified,
                can_undo = seq_cur > 0,
                can_redo = seq_cur < seq_last,
                last_search = vim.fn.getreg("/"),
                cmd_type = vim.fn.getcmdtype(),
                cmd_line = vim.fn.getcmdline(),
                reg_text = vim.fn.getreg('"', 1),
                reg_type = vim.fn.getregtype('"'),
            }
        end,
    }
    """

    // MARK: - Core Input & Ex Commands

    func feedKeys(_ keys: String) {
        guard isValid, let rpc = client else { return }

        let oldMode = mode
        let wasCommandMode = (oldMode == VIM_MODE_COMMAND)
        let escaped = Self.escapeKeysForNvimInput(keys)
        let pureUndoOrRedo = (oldMode == VIM_MODE_NORMAL && (keys == "u" || keys == "\u{12}"))
        let wasAwaitingArg = awaitingCharArg

        lastError = nil
        yankEmittedThisCall = false
        if pureUndoOrRedo {
            suppressRegisterYankCheck = true
        }
        defer {
            if pureUndoOrRedo {
                suppressRegisterYankCheck = false
            }
        }

        if keys.contains("\u{1b}") {
            awaitingCharArg = false
            commandCount = 0
        }

        do {
            _ = try rpc.request("nvim_input", params: [.string(escaped)])
            let modeResult = try rpc.request("nvim_get_mode")
            rpc.drainNotifications()

            let modeStr = modeResult["mode"]?.asString ?? "n"
            let blocking = modeResult["blocking"]?.asBool ?? false
            self.isBlocking = blocking
            applyModeString(modeStr)

            if blocking {
                hasPendingCommand = true
                if oldMode == VIM_MODE_NORMAL && !wasAwaitingArg {
                    updateCommandCount(for: keys)
                } else {
                    awaitingCharArg = false
                }
            } else {
                awaitingCharArg = false
                refreshSnapshot()
                let isOperatorPending = modeStr.hasPrefix("no")
                hasPendingCommand = isOperatorPending
                if !isOperatorPending {
                    commandCount = 0
                } else if oldMode == VIM_MODE_NORMAL && !wasAwaitingArg {
                    updateCommandCount(for: keys)
                }
                if wasCommandMode && mode != VIM_MODE_COMMAND {
                    commandLineBuffer = ""
                }
            }
        } catch {
            lastError = error.localizedDescription
        }

        if mode != oldMode {
            onModeChanged?(mode)
        }
        onStatusChanged?()
    }

    func undo() {
        performUndoOrRedo(command: "silent undo")
    }

    func redo() {
        performUndoOrRedo(command: "silent redo")
    }

    private func performUndoOrRedo(command: String) {
        guard isValid, let rpc = client else { return }

        let oldMode = mode
        lastError = nil
        yankEmittedThisCall = false
        suppressRegisterYankCheck = true
        defer { suppressRegisterYankCheck = false }

        if isBlocking {
            if oldMode != VIM_MODE_NORMAL {
                feedKeys("\u{1b}")
            }
            feedKeys(command == "silent undo" ? "u" : "\u{12}")
            return
        }

        let lua = """
        if vim.fn.mode() ~= "n" then
            local esc = vim.api.nvim_replace_termcodes("<Esc>", true, false, true)
            vim.api.nvim_feedkeys(esc, "nx", false)
        end
        pcall(vim.cmd, "\(command)")
        return _G.__vimmd.snapshot()
        """

        do {
            let result = try rpc.request("nvim_exec_lua", params: [
                .string(lua),
                .array([]),
            ])
            rpc.drainNotifications()
            applySnapshot(result)
            hasPendingCommand = false
            commandCount = 0
            awaitingCharArg = false
            if oldMode == VIM_MODE_COMMAND && mode != VIM_MODE_COMMAND {
                commandLineBuffer = ""
            }
        } catch {
            lastError = error.localizedDescription
        }

        if mode != oldMode {
            onModeChanged?(mode)
        }
        onStatusChanged?()
    }

    func insertText(_ text: String) {
        guard isValid, let rpc = client else { return }

        let oldMode = mode
        let normalized = Self.normalizeLineEndings(text)
        lastError = nil
        suppressRegisterYankCheck = true
        defer { suppressRegisterYankCheck = false }

        do {
            _ = try rpc.request("nvim_paste", params: [
                .string(normalized),
                .bool(false),
                .int(-1),
            ])
            rpc.drainNotifications()
            refreshSnapshotIfNotBlocking()
        } catch {
            lastError = error.localizedDescription
        }

        if mode != oldMode {
            onModeChanged?(mode)
        }
        onStatusChanged?()
    }

    func executeEx(_ command: String) {
        guard isValid, let rpc = client else { return }

        let oldMode = mode
        var trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix(":") {
            trimmed.removeFirst()
        }
        trimmed = trimmed.trimmingCharacters(in: .whitespaces)

        if trimmed.isEmpty {
            onStatusChanged?()
            return
        }

        lastError = nil

        if handleSystemActionCommand(trimmed) {
            if mode != oldMode {
                onModeChanged?(mode)
            }
            onStatusChanged?()
            return
        }

        do {
            // If Neovim is blocked waiting for a key or in Visual mode with a range command,
            // exit to Normal mode first so marks (`'<`, `'>`) are updated and nvim_exec2 won't hang.
            if isBlocking || (trimmed.hasPrefix("'<,'>") && mode == VIM_MODE_VISUAL) {
                _ = try rpc.request("nvim_input", params: [.string("<Esc>")])
                let modeResult = try rpc.request("nvim_get_mode")
                rpc.drainNotifications()
                self.isBlocking = modeResult["blocking"]?.asBool ?? false
                applyModeString(modeResult["mode"]?.asString ?? "n")
            }

            let opts: MsgPackValue = .map([
                (.string("output"), .bool(true)),
            ])
            let result = try rpc.request("nvim_exec2", params: [
                .string(trimmed),
                opts,
            ])
            rpc.drainNotifications()
            _ = result

            refreshSnapshotIfNotBlocking()
        } catch let NvimRPCError.rpcError(msg) {
            lastError = Self.cleanVimError(msg)
            rpc.drainNotifications()
            refreshSnapshotIfNotBlocking()
        } catch {
            lastError = error.localizedDescription
        }

        if mode != oldMode {
            onModeChanged?(mode)
        }
        onStatusChanged?()
    }

    // MARK: - State Accessors & Mutators

    func setCursor(line: Int, byteCol: Int) {
        guard isValid, let rpc = client else { return }
        let clampedLine = max(1, min(line, max(1, cachedLines.count)))
        let lineBytes = cachedLines.indices.contains(clampedLine - 1)
            ? cachedLines[clampedLine - 1].utf8.count
            : 0
        let maxCol = (mode == VIM_MODE_INSERT || mode == VIM_MODE_REPLACE)
            ? lineBytes + 1
            : max(1, lineBytes)
        let clampedByteCol = max(1, min(byteCol, maxCol))
        let nvimCol = max(0, clampedByteCol - 1)

        cursor = VimBytePos(line: Int32(clampedLine), byteCol: Int32(clampedByteCol))

        guard !isBlocking else { return }
        do {
            _ = try rpc.request("nvim_win_set_cursor", params: [
                .int(0),
                .array([.int(Int64(clampedLine)), .int(Int64(nvimCol))]),
            ])
            rpc.drainNotifications()
        } catch {
            // Best-effort cursor sync
        }
    }

    func setYankBuffer(text: String, linewise: Bool) {
        lastYankCache = (text, linewise)
        lastRegText = text
        lastRegType = linewise ? "V" : "v"

        guard isValid, let rpc = client, !isBlocking else { return }
        let regType = linewise ? "V" : "v"
        do {
            _ = try rpc.request("nvim_call_function", params: [
                .string("setreg"),
                .array([.string("\""), .string(text), .string(regType)]),
            ])
            rpc.drainNotifications()
        } catch {
            // Best-effort register sync
        }
    }

    func clearCommandCount() {
        commandCount = 0
    }

    func clearDirty() {
        isDirty = false
        guard isValid, let rpc = client, !isBlocking else { return }
        do {
            let opts: MsgPackValue = .map([(.string("buf"), .int(0))])
            _ = try rpc.request("nvim_set_option_value", params: [
                .string("modified"),
                .bool(false),
                opts,
            ])
            rpc.drainNotifications()
        } catch {
            // Ignore transient shutdown errors
        }
    }

    func clearPendingAction() {
        pendingAction = VIM_ACTION_NONE
    }

    func clearLastError() {
        lastError = nil
    }

    func serializeBuffer() -> String {
        return cachedLines.joined(separator: "\n")
    }

    func triggerLineDelta(startLine: Int, deletedCount: Int, newLines: [String]) {
        applyLinesDeltaToCache(startLine: startLine, deletedCount: deletedCount, newLines: newLines)
        onLineDelta?(startLine, deletedCount, newLines)
    }

    // MARK: - Snapshot & Mode Mapping

    private func refreshSnapshotIfNotBlocking() {
        guard isValid, let rpc = client else { return }
        do {
            let modeResult = try rpc.request("nvim_get_mode")
            let modeStr = modeResult["mode"]?.asString ?? "n"
            let blocking = modeResult["blocking"]?.asBool ?? false
            self.isBlocking = blocking
            applyModeString(modeStr)
            if !blocking {
                refreshSnapshot()
            }
        } catch {
            // Ignore transient shutdown errors
        }
    }

    private func refreshSnapshot() {
        guard let rpc = client else { return }
        do {
            let result = try rpc.request("nvim_exec_lua", params: [
                .string("return _G.__vimmd.snapshot()"),
                .array([]),
            ])
            rpc.drainNotifications()
            applySnapshot(result)
        } catch {
            // Keep previous cached state if snapshot fails
        }
    }

    private func applySnapshot(_ snap: MsgPackValue) {
        if let modeStr = snap["mode"]?.asString {
            applyModeString(modeStr)
        }

        if let line = snap["line"]?.asInt, let col = snap["col"]?.asInt {
            cursor = VimBytePos(line: Int32(max(1, line)), byteCol: Int32(max(1, col)))
        }

        if let vLine = snap["v_line"]?.asInt, let vCol = snap["v_col"]?.asInt {
            visualAnchor = VimBytePos(line: Int32(max(1, vLine)), byteCol: Int32(max(1, vCol)))
        }

        if let dirty = snap["dirty"]?.asBool {
            isDirty = dirty
        }

        if let undo = snap["can_undo"]?.asBool {
            canUndo = undo
        }

        if let redo = snap["can_redo"]?.asBool {
            canRedo = redo
        }

        if let search = snap["last_search"]?.asString {
            lastSearchPattern = search.isEmpty ? nil : search
        }

        if let cmdType = snap["cmd_type"]?.asString, let cmdLine = snap["cmd_line"]?.asString {
            if !cmdType.isEmpty {
                commandLineBuffer = cmdType + cmdLine
            } else if mode != VIM_MODE_COMMAND {
                commandLineBuffer = ""
            }
        }

        if let regText = snap["reg_text"]?.asString, let regType = snap["reg_type"]?.asString {
            let changed = (regText != lastRegText || regType != lastRegType)
            lastRegText = regText
            lastRegType = regType
            if changed {
                let isLinewise = (regType == "V")
                lastYankCache = (regText, isLinewise)
                if !suppressRegisterYankCheck && !yankEmittedThisCall && !regText.isEmpty {
                    yankEmittedThisCall = true
                    onYank?(regText, isLinewise)
                }
            }
        }
    }

    private func applyModeString(_ modeStr: String) {
        if modeStr.hasPrefix("i") {
            mode = VIM_MODE_INSERT
            isVisualLinewise = false
        } else if modeStr == "v" || modeStr == "V" || modeStr == "\u{16}"
            || modeStr == "s" || modeStr == "S" || modeStr == "\u{13}"
        {
            mode = VIM_MODE_VISUAL
            isVisualLinewise = (modeStr == "V" || modeStr == "S")
        } else if modeStr.hasPrefix("c") || modeStr == "r" || modeStr == "rm" || modeStr == "r?" {
            mode = VIM_MODE_COMMAND
            isVisualLinewise = false
        } else if modeStr.hasPrefix("R") {
            mode = VIM_MODE_REPLACE
            isVisualLinewise = false
        } else {
            mode = VIM_MODE_NORMAL
            isVisualLinewise = false
        }
    }

    // MARK: - Notifications

    private func handleNotificationBatch(_ batch: [NvimNotification]) {
        var bufEventCount = 0
        for note in batch {
            if note.method == "nvim_buf_lines_event" {
                bufEventCount += 1
                if bufEventCount >= 2 { break }
            }
        }

        guard bufEventCount >= 2 else {
            for note in batch {
                handleNotification(note)
            }
            return
        }

        var hasPendingDelta = false
        var pendingOldCount = 0
        var minPrefix = 0
        var minSuffix = 0

        func flushPendingDelta() {
            guard hasPendingDelta else { return }
            hasPendingDelta = false
            let newCount = cachedLines.count
            let clampedPrefix = max(0, min(minPrefix, min(pendingOldCount, newCount)))
            let clampedSuffix = max(0, min(minSuffix, min(pendingOldCount - clampedPrefix, newCount - clampedPrefix)))
            let startLine = clampedPrefix + 1
            let deletedCount = max(0, pendingOldCount - clampedPrefix - clampedSuffix)
            let newLines = Array(cachedLines[clampedPrefix..<(newCount - clampedSuffix)])
            onLineDelta?(startLine, deletedCount, newLines)
        }

        for note in batch {
            switch note.method {
            case "nvim_buf_lines_event":
                let params = note.params
                guard params.count >= 5,
                      let firstline = params[2].asInt,
                      let lastline = params[3].asInt,
                      let lineData = params[4].asArray else {
                    continue
                }
                let curCount = cachedLines.count
                let startLine = firstline + 1
                let deletedCount = max(0, lastline - firstline)
                let startIdx = max(0, min(startLine - 1, curCount))
                let endIdx = max(startIdx, min(startIdx + deletedCount, curCount))

                if !hasPendingDelta {
                    pendingOldCount = curCount
                    minPrefix = startIdx
                    minSuffix = curCount - endIdx
                    hasPendingDelta = true
                } else {
                    minPrefix = min(minPrefix, startIdx)
                    minSuffix = min(minSuffix, curCount - endIdx)
                }

                if endIdx - startIdx == 1 && lineData.count == 1 {
                    cachedLines[startIdx] = lineData[0].asString ?? ""
                } else {
                    let newLines = lineData.map { $0.asString ?? "" }
                    cachedLines.replaceSubrange(startIdx..<endIdx, with: newLines)
                    if cachedLines.isEmpty {
                        cachedLines = [""]
                    }
                }
            case "vimmd_action":
                flushPendingDelta()
                handleActionEvent(note.params)
            default:
                handleNotification(note)
            }
        }

        flushPendingDelta()
    }

    private func handleNotification(_ notification: NvimNotification) {
        switch notification.method {
        case "nvim_buf_lines_event":
            handleBufLinesEvent(notification.params)
        case "vimmd_yank":
            handleYankEvent(notification.params)
        case "vimmd_action":
            handleActionEvent(notification.params)
        case "redraw":
            handleRedrawEvent(notification.params)
        default:
            break
        }
    }

    private func handleBufLinesEvent(_ params: [MsgPackValue]) {
        // [buf_ext, changedtick, firstline, lastline, linedata, more]
        guard params.count >= 5,
              let firstline = params[2].asInt,
              let lastline = params[3].asInt,
              let lineData = params[4].asArray else {
            return
        }

        let newLines = lineData.map { $0.asString ?? "" }
        let startLine = firstline + 1 // Convert 0-based to 1-based
        let deletedCount = max(0, lastline - firstline)

        applyLinesDeltaToCache(startLine: startLine, deletedCount: deletedCount, newLines: newLines)
        onLineDelta?(startLine, deletedCount, newLines)
    }

    private func applyLinesDeltaToCache(startLine: Int, deletedCount: Int, newLines: [String]) {
        let startIdx = max(0, min(startLine - 1, cachedLines.count))
        let endIdx = max(startIdx, min(startIdx + max(0, deletedCount), cachedLines.count))
        cachedLines.replaceSubrange(startIdx..<endIdx, with: newLines)
        if cachedLines.isEmpty {
            cachedLines = [""]
        }
    }

    private func handleYankEvent(_ params: [MsgPackValue]) {
        guard let text = params.first?.asString else { return }
        let linewise = (params.count >= 2) ? (params[1].asBool ?? false) : false
        lastYankCache = (text, linewise)
        lastRegText = text
        lastRegType = linewise ? "V" : "v"
        yankEmittedThisCall = true
        onYank?(text, linewise)
    }

    private func handleActionEvent(_ params: [MsgPackValue]) {
        guard let name = params.first?.asString else { return }
        handleActionName(name)
    }

    private func handleRedrawEvent(_ batches: [MsgPackValue]) {
        for batch in batches {
            guard let arr = batch.asArray, let eventName = arr.first?.asString else { continue }
            switch eventName {
            case "cmdline_show":
                // [ "cmdline_show", [content, pos, firstc, prompt, indent, level], ... ]
                if let lastUpdate = arr.dropFirst().last?.asArray, lastUpdate.count >= 3 {
                    let content = lastUpdate[0].asArray ?? []
                    let firstc = lastUpdate[2].asString ?? ""
                    let prompt = lastUpdate.count >= 4 ? (lastUpdate[3].asString ?? "") : ""
                    let text = Self.extractHighlightedText(from: content)
                    commandLineBuffer = firstc + prompt + text
                }
            case "cmdline_hide":
                commandLineBuffer = ""
            case "msg_show":
                for updateVal in arr.dropFirst() {
                    guard let update = updateVal.asArray, update.count >= 2 else { continue }
                    let kind = update[0].asString ?? ""
                    if kind == "emsg" || kind == "err_msg" || kind == "lua_error" || kind == "rpc_error" {
                        let content = update[1].asArray ?? []
                        let text = Self.extractHighlightedText(from: content)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty {
                            lastError = text
                        }
                    }
                }
            case "msg_clear":
                lastError = nil
            default:
                break
            }
        }
    }

    private static func extractHighlightedText(from chunks: [MsgPackValue]) -> String {
        var result = ""
        for chunk in chunks {
            if let pair = chunk.asArray, pair.count >= 2, let text = pair[1].asString {
                result.append(text)
            }
        }
        return result
    }

    // MARK: - System Action Handling

    private func handleSystemActionCommand(_ trimmed: String) -> Bool {
        let actionName: String
        switch trimmed {
        case "w": actionName = "save"
        case "w!": actionName = "save_force"
        case "wa", "wall": actionName = "save_all"
        case "q": actionName = "quit"
        case "q!", "ZQ": actionName = "quit_force"
        case "wq", "wq!", "x", "xit", "ZZ": actionName = "save_and_quit"
        case "qa", "qall": actionName = "quit_all"
        case "qa!", "qall!": actionName = "quit_all_force"
        case "e!", "edit!": actionName = "reload_force"
        default:
            return false
        }
        handleActionName(actionName)
        return true
    }

    private func handleActionName(_ name: String) {
        lastError = nil
        switch name {
        case "save":
            pendingAction = VIM_ACTION_SAVE
        case "save_force":
            pendingAction = VIM_ACTION_SAVE_FORCE
        case "save_all":
            pendingAction = VIM_ACTION_SAVE_ALL
        case "quit":
            if isDirty {
                lastError = "E37: No write since last change (add ! to override)"
                pendingAction = VIM_ACTION_NONE
                shouldQuit = false
            } else {
                pendingAction = VIM_ACTION_QUIT
                shouldQuit = true
            }
        case "quit_force":
            pendingAction = VIM_ACTION_QUIT_FORCE
            shouldQuit = true
        case "save_and_quit":
            pendingAction = VIM_ACTION_SAVE_AND_QUIT
            shouldQuit = true
        case "quit_all":
            if isDirty {
                lastError = "E37: No write since last change (add ! to override)"
                pendingAction = VIM_ACTION_NONE
                shouldQuit = false
            } else {
                pendingAction = VIM_ACTION_QUIT_ALL
                shouldQuit = true
            }
        case "quit_all_force":
            pendingAction = VIM_ACTION_QUIT_ALL_FORCE
            shouldQuit = true
        case "reload_force":
            pendingAction = VIM_ACTION_RELOAD_FORCE
        default:
            pendingAction = VIM_ACTION_NONE
        }

        if pendingAction != VIM_ACTION_NONE {
            onSystemAction?(pendingAction)
        }
    }

    // MARK: - Command Count Accumulation

    private func updateCommandCount(for keys: String) {
        for scalar in keys.unicodeScalars {
            if awaitingCharArg {
                awaitingCharArg = false
                continue
            }
            if scalar == "f" || scalar == "F" || scalar == "t" || scalar == "T"
                || scalar == "r" || scalar == "m" || scalar == "\""
            {
                awaitingCharArg = true
                continue
            }
            if scalar >= "0" && scalar <= "9" {
                let digit = Int(scalar.value - 48)
                if digit == 0 && commandCount == 0 {
                    // `0` with no prior count is the line-start motion.
                    continue
                }
                if commandCount < 100_000_000 {
                    commandCount = commandCount * 10 + digit
                }
            } else if scalar == "d" || scalar == "c" || scalar == "y" || scalar == "g" || scalar == "z" {
                // Keep accumulated count across operator/prefix keys
                continue
            } else {
                commandCount = 0
            }
        }
    }

    // MARK: - Helpers

    private static func normalizeLineEndings(_ text: String) -> String {
        if !text.contains("\r") {
            return text
        }
        return text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    static func escapeKeysForNvimInput(_ keys: String) -> String {
        var result = ""
        result.reserveCapacity(keys.count)
        var skipLF = false

        for ch in keys {
            if skipLF {
                skipLF = false
                if ch == "\n" {
                    continue
                }
            }
            switch ch {
            case "<":
                result.append("<LT>")
            case "\u{1b}":
                result.append("<Esc>")
            case "\r":
                result.append("<CR>")
                skipLF = true
            case "\n":
                result.append("<CR>")
            case "\t":
                result.append("<Tab>")
            case "\u{7f}":
                result.append("<BS>")
            case "\u{12}":
                result.append("<C-r>")
            default:
                result.append(ch)
            }
        }
        return result
    }

    private static func cleanVimError(_ raw: String) -> String {
        // Neovim RPC errors from nvim_exec2 often look like "nvim_exec2(): Vim:E492: Not an editor command: foo"
        if let range = raw.range(of: "Vim:") {
            return String(raw[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
