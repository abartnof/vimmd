# VimMD — Cold-Start Debugging Guide

No `Package.swift`, `pyproject.toml`, `package.json`, or `.github/` CI exists; builds and tests are driven by `Makefile` and `scripts/*.sh`.

> Text/Markdown/code documents use embedded **Neovim (`nvim --embed --clean -u NONE -i NONE --noplugin`)**; CSV/TSV spreadsheets use the built-in C engine (`Sources/CBridge/`). Scoped C engine build/test rules belong in `Sources/CBridge/AGENTS.md` (with `Tests/CBridgeTests/cbridge_test.c`).
>
> `Sources/CBridge/libvim_bridge.c` contains no CSV/TSV-specific logic — it is a standalone custom Vim engine kept only for spreadsheets right now. **At the next spreadsheet bug involving Vim semantics/editing, consider migrating CSV/TSV onto `nvim --embed` instead of patching `libvim_bridge.c`** (first preserving CRLF line endings for RFC 4180 CSVs in `NvimEmbeddedBackend.normalizeLineEndings` and `DocumentCoordinateResolver`, since both currently normalize `\r\n`/`\r` to `\n`).

## Quick Commands

- **Prebuilt CBridge test (verified, 61/61 passed)**: `./build/cbridge_test`
- **Single CBridge rebuild + run**: `clang -Wall -Wextra -Werror -I Sources/CBridge Tests/CBridgeTests/cbridge_test.c build/libCBridge.a -o build/cbridge_test && ./build/cbridge_test` `[VERIFY]`
- **Single Engine test** (needs built `build/lib*.a` & `*.swiftmodule`): `swiftc -module-cache-path /tmp/clang-module-cache -I Sources/CBridge -I build -L build -lViews -lEngine -lCBridge Tests/EngineTests/<Name>Tests.swift -o build/<Name>Tests && ./build/<Name>Tests` `[VERIFY]`
- **Single Views / App / DelimiterColor test**: same as above, linking `-lApp -lViews -lEngine -lCBridge` (path under `Tests/ViewsTests/`, `Tests/AppTests/`, or `Tests/DelimiterColorTests.swift`) `[VERIFY]`
- **Full check**: `./scripts/test.sh` (or `make test`) — runs `scripts/build.sh`, then all C/Swift unit tests, `demo_trial`, `cuj_trial`, `SyntheticCUJSuite`, `*_ux_trial`/`markdown_ux_research`, and `StressTestSuite` `[VERIFY]`
- **Stress benchmarks only**: `./scripts/stress_test.sh` `[VERIFY]`
- **Typecheck**: no Makefile target; equivalent is `swiftc -typecheck -module-cache-path /tmp/clang-module-cache -I Sources/CBridge -I build Sources/<Layer>/*.swift` `[VERIFY]`
- **Build app bundle**: `make app` (or `./scripts/build.sh` -> `build/VimMD.app`; pass `OPTIMIZE_SIZE=0` for unoptimized, unstripped debug build) `[VERIFY]`
- **Seed stress fixtures / launch**: `swift -module-cache-path /tmp/clang-module-cache scripts/generate_edge_case_samples.swift` (writes `/tmp/vimmd_edge_cases/*.csv`); launch with `open build/VimMD.app` `[VERIFY]`

`[VERIFY]` = skipped executing to avoid mutating `build/` during a concurrent build.

## Routing Table

| Symptom / Domain | Entry-point file & key symbol | Key dependency or gotcha |
| --- | --- | --- |
| Vim motions, operators, Ex commands, undo, paste (text docs) | `Sources/Engine/NvimEmbeddedBackend.swift` (`feedKeys`, `insertText`, `executeEx`, `undo`, `redo`, `handleNotificationBatch`) | Talks to `nvim --embed` via `NvimRPCClient` + `MessagePack`; Lua bootstrap intercepts `:w`/`:q`/`:wq`/`:e!` and `ZZ`/`ZQ` |
| Embedded Neovim stdio MessagePack-RPC transport | `Sources/Engine/NvimRPCClient.swift` (`resolveNvimPath`, `request`, `drainNotifications`, `onNotificationBatch`) & `Sources/Engine/MessagePack.swift` | Zero external deps; checks `VIMMD_NVIM_PATH`, Homebrew, `/usr/local/bin`, `/usr/bin`, `PATH`; drains notifications synchronously on caller thread |
| Vim motions, operators, Ex commands, undo, paste (CSV/TSV) | `Sources/CBridge/libvim_bridge.c` (`vim_context_feed_keys`, `vim_context_insert_text`, `vim_context_execute_ex`, `emit_line_delta`) | C engine is 1-based UTF-8 byte columns; `vim_context_serialize_buffer` is for saves only |
| Engine-to-UI delta sync, yank/pasteboard, mode callbacks | `Sources/Engine/VimSession.swift` (`VimBackend`, `handleLineDelta`, `handleYank`, `insertText`, `feedKeys`, `executeEx`) | Defaults to `.nvim`; `VimMDDocument` selects `.cbridge` for `.csv`/`.tsv`; CBridge uses `Unmanaged.passUnretained(self)` trampoline |
| Cursor offset drift on multibyte UTF-8 / emoji | `Sources/Engine/UnicodeCoordinateResolver.swift` (`DocumentCoordinateResolver` / `LineIndexTable`, `documentUtf16Offset`, `vimPosition`) | Must stay in sync with C line mutations via `updateLines` |
| File malformation warnings on open | `Sources/Engine/DocumentDiagnosticEngine.swift` (`DocumentDiagnosticEngine.analyze`) | Invoked only in `VimMDDocument.read(from:ofType:)`, gated by `documentSyntaxType` |
| Markdown concealment, bold/italic/code/fence styling | `Sources/Views/MarkdownSyntaxResolver.swift` (`MarkdownSyntaxResolver`, `renderSyntax`, `concealedRanges`, `extractDelimiters`) | Uses precompiled regexes with substring fast-path guards; `MarkdownTextLayoutFragment` has a non-TextKit2 stub |
| Wrapped lines fail to reflow on resize/zoom/unwrap | `Sources/Views/VimMDTextView.swift` (`applyWrapLinesSetting`, `availableContentWidth`, `updateFrameForUnwrappedLines`) | Divides clip/ruler widths by `sv.magnification`; also triggered from `LineNumberRulerView.updateThickness` and `VimMDDocument.applyMagnificationScale` |
| CSV/TSV multiline quotes or wrong column widths | `Sources/Views/TabularSyntaxResolver.swift` (`parseRecordRanges`, `calculateColumnWidths`, `renderTabularSyntax`) | Quotes/CRLF respected only when `!isTSV`; mutations must call `invalidateColumnWidthsCache` |
| Spreadsheet cell wrap clipping, row height, caret box | `Sources/Views/TabularCellLayout.swift` (`TabularLayoutManager`, `TabularCellLayout.computeRowMetrics`, `CellTextKitStack`, `drawCell`) | Custom drawing bypasses default `NSTextView` glyph/background passes when `usesCustomTabularCellRendering` |
| Row 1/2 hidden behind header ruler or viewport jump | `Sources/Views/VimMDTextView.swift` (`pinViewportToTopLeft`, `keepTopRowVisibleIfNeeded`, `verticalRulerOffset`, `horizontalRulerOffset`) | With rulers visible, origin is `(-verticalRulerThickness, -horizontalRulerThickness)`, not `(0, 0)` |
| Column letters missing, slow scroll, or formatting bar appears | `Sources/Views/ColumnLetterRulerView.swift` (`drawHashMarksAndLabels`, `addSubview`, `accessoryView`, `uiScale`) | Overrides `addSubview` to discard AppKit accessories; single-pass `runningStartX` avoids `O(N^2)` `columnRect` loop |
| Frozen header/column drawing or gutter badges | `Sources/Views/VimMDTextView.swift` (`drawFrozenPanes`, `drawTabularCells`), `Sources/Views/LineNumberRulerView.swift` (`tabularRowRect`, `activeRowBadgeRect`), `Sources/Views/VimModeTheme.swift` (`VimModeTheme`) | Gutter thickness resizes trigger wrap reflow for non-tabular docs |
| Delimiter color picker not persisting or updating | `Sources/Views/DelimiterColorManager.swift` (`DelimiterColorManager.shared`, `userDefaultsKey`, `didChangeNotification`) | In-memory `cachedColor` requires `invalidateCache()` when `UserDefaults` changes externally |
| App quits on cancel, file picker fails, or Finder won't open file | `Sources/App/AppDelegate.swift` (`hasOpenedDocument`, `applicationShouldTerminateAfterLastWindowClosed`), `Sources/App/VimMDDocument.swift` (`@objc(VimMDDocument)`, `read(from:ofType:)`, `syntaxType`) | `Sources/App/main.swift` references `NSStringFromClass(VimMDDocument.self)` and `scripts/build.sh` uses `-force_load build/libApp.a` |
| Save/reload/quit Ex actions (`:w`, `:q`, `:e!`) | `Sources/App/VimMDDocument.swift` (`handleSystemAction`, `data(ofType:)`, `configureWrapLinesPolicy`) | `configureWrapLinesPolicy` forces `wrapLines` and `wrapTableCells` to `true` on tabular docs |

## Diagnostics

- **Logs**: `NSLog` sites live in `Sources/App/VimMDDocument.swift` (`handleSystemAction` save/reload failures) and `Sources/Engine/VimSession.swift` (`nvim --embed` launch failures); view via macOS Console / `log stream --process VimMD`. CBridge and Views do not log.
- **Env vars**: Runtime optionally reads `VIMMD_NVIM_PATH` to override `nvim` lookup. Build uses `OPTIMIZE_SIZE` (default `1` in `Makefile` and `scripts/build.sh`).
- **Persisted prefs (`UserDefaults`)**: `VimMDAppearancePreference`, `VimMDWrapLinesPreference`, `VimMDDelimiterColorKey`.
- **Silent failures**:
  - `VimSession.init(initialText:backend:.nvim)` logs via `NSLog` and leaves `isValid == false` (no silent fallback to CBridge) if `nvim` is missing or fails to launch.
  - `VimMDDocument.read(from:ofType:)` uses lossy `String(decoding:as:UTF8.self)` fallback — invalid UTF-8 opens silently with replacement chars.
  - `VimMDDocument.data(ofType:)` returns empty `Data()` if `session == nil`.
  - `VimMDTextView.applyDelta` silently skips buffer replacement if `targetRange` exceeds `textStorage.length` (no assertion/log).
  - `ColumnLetterRulerView.addSubview` silently discards every subview.
  - `VimMDDocument.applyMagnificationScale` returns early when `isApplyingMagnification` is true.

## Invariants / Do-Not-Break

- **Generated outputs**: `build/VimMD.app` (including `Info.plist` and `AppIcon.icns` generated by `scripts/generate_app_icon.swift`), `build/lib*.a`, and `build/*.swiftmodule` are generated by `scripts/build.sh`. Do not hand-edit `Info.plist` inside `build/`.
- **ObjC symbol retention**: Keep `@objc(VimMDDocument)` in `Sources/App/VimMDDocument.swift`, `_ = NSStringFromClass(VimMDDocument.self)` in `Sources/App/main.swift`, and `-Xlinker -force_load -Xlinker build/libApp.a` in `scripts/build.sh` so `NSDocumentController` finds the class under `-dead_strip`.
- **Module build order**: `CBridge` -> `Engine` -> `Views` -> `App` (`Makefile` enforces strict layer dependencies; `CBridge` compiles with `-Wall -Wextra -Werror`).
- **Cache invalidation**: Any tabular mutation or `customColumnWidths` change must go through `invalidateColumnWidthsCache()` (which cascades to `invalidateRecordRangesCache()` and clears `cachedRowMetrics`).
- **Coordinate contract**: CBridge speaks 1-based `(line, byteCol)` UTF-8; AppKit/`NSTextStorage` speaks 0-based UTF-16 `NSRange`. Always convert via `DocumentCoordinateResolver` (`LineIndexTable`).
- **Module cache**: All `swiftc` invocations pass `-module-cache-path /tmp/clang-module-cache`.

## Tribal Knowledge / Gotchas

- **Large paste pinwheel hang**: Feeding large pasted text character-by-character through `vim_context_feed_keys` stalls the main thread; bulk insert must use batched `vim_context_insert_text` and reserve string capacity in `applyDelta` (over 100 lines).
- **Row 1/2 ruler occlusion**: AppKit positions the horizontal ruler above the document using negative `clip.bounds.origin.y` (`-horizontalRulerThickness`); clamping scroll origin to `0` hides Row 1 under `ColumnLetterRulerView`.
- **Wide CSV `O(N^2)` hang**: Calling `columnRect(for:)` inside `ColumnLetterRulerView.drawHashMarksAndLabels` hung on 115+ columns; keep the single-pass `runningStartX` accumulator and `cachedColumnWidths`.
- **Open-line delta off-by-one**: `o`/`O` in `libvim_bridge.c` must call `emit_line_delta(ctx, orig_line, 1, 2)` (replacing the original line with two), not `(cursor.line, 0, 1)`.
- **Unintentional app exit / missing file types**: `applicationShouldTerminateAfterLastWindowClosed` must gate on `hasOpenedDocument` so canceling the launch file dialog does not quit immediately; supported extensions live inline in `scripts/build.sh`'s `CFBundleTypeExtensions`.
- **Embedded Neovim (`0.13+`) gotchas**:
  - `nvim_exec_lua` unpacks RPC `args` as varargs (`local chan, initial_lines = ...`), and `vim.rpcnotify(chan, method, arg1, arg2)` takes varargs directly (do not wrap in a Lua table).
  - `nvim_buf_attach` must be called via RPC (not Lua with `{}`) to receive `nvim_buf_lines_event` notifications; drain notifications *after* `refreshSnapshot()` for FIFO delivery of `vimmd_action` / `vimmd_yank`.
  - Never call `nvim_exec_lua` while `nvim_get_mode()` reports `blocking == true` (e.g. pending count `3`); `serializeBuffer()` reads the in-memory `cachedLines` mirror to avoid deadlocks.
  - Delete Neovim `0.13`'s default Insert/Select `<Tab>` and `<S-Tab>` snippet-jump mappings in bootstrap Lua so literal `\t` inserts cleanly; set `vim.o.startofline = true` for standard Vim `gg`/`G`.
  - Coalesce batches with `>= 2` `nvim_buf_lines_event` notifications (`handleNotificationBatch`) so 5,000-line `:%s` undo/redo triggers one `LineIndexTable` update instead of 5,000.
  - `NvimEmbeddedBackend` relies on authentic Vim semantics: forward `/` starts strictly after `(1, 1)`, `$` lands on the start byte of a trailing multibyte char, multiline `di{` is linewise, `di"`/`di'`/`di[` are no-ops on empty delimiters, `<C-r>` in Insert mode waits for a register (two `<Esc>`s to exit), `:sort invalid` reports `E475`, and `p` is paste (not search-prev).
  - `nvim` child stderr is redirected to `/dev/null`; `NSPasteboard` and `iconutil` (in `scripts/build.sh`) require running outside a restricted sandbox.
