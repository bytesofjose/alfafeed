# Dev setup

Requirements: KOReader dev install, Lua 5.1, luarocks with luacheck and busted.

Link the plugin: place or symlink `alfafeed.koplugin/` into KOReader's plugins folder, then restart KOReader.

Run `luacheck alfafeed.koplugin/sync.lua alfafeed.koplugin/_meta.lua` and `busted spec` before pushing.

## Tests

- `busted spec` — unit specs for sync/parsing logic.
- `lua5.1 alfafeed.koplugin/tests/endofbook_harness.lua` — component harness with stubbed KOReader modules. Its `UIManager` stub dispatches events with real UIManager semantics:
  - `show` inserts the widget on the stack, then dispatches `Show` (`onShow`).
  - `close` dispatches `FlushSettings` then `CloseWidget` while the widget is still on the stack, then removes it.
  - `press_close_key()` simulates a device Back key press: it resolves the top widget's `Close` key binding (`seq.event` or `"Close"`) and calls the matching handler.
- Deliberate simplifications: no modal/toast stack reordering, no container event propagation to children, and key matching is reduced to the `Close` binding.
- Regression guard: a check recreates the PR #66 failure shape (navigation side effect inside `onCloseWidget`) and asserts the landing check detects it, so close-behaviour regressions fail in the harness instead of on device.
- Known gap documented by a harness check: `NewsScreen` and `SettingsScreen` bind the Close key but define no `onClose` handler, so device Back is currently unhandled on those screens.

## Modals

All AlfaFeed modals go through `screens/modals.lua`:

- Show with `show_modal(dialog)`, which puts a custom full-screen hatched backdrop under the dialog.
- Close only with `close_modal(dialog)`. It closes the dialog, removes the backdrop on the next tick, and forces a full repaint (immediately and again after 0.2s). Never call `UIManager:close(dialog)` or `close_modal_backdrop(dialog)` at a site: the backdrop paints the full screen, so closing without the forced repaint leaves hatched, clipped screen corruption (#162).
- Titles come from `bold_modal_title(text)` as the first `_added_widgets` entry on ButtonDialogs. InputDialogs render their own TitleBar, so they keep the `title` string and pass the dialog through `bold_input_title`, which swaps in a TitleBar with a bold face.
- Widgets shown without `show_modal` have no backdrop and close with plain `UIManager:close`.

## E2E (emulator)

`tests/e2e/run.sh` runs the kept-after-cancel scenario (#115, issue #116) inside a real KOReader emulator runtime: a throwaway sandbox home with a copy of `alfafeed.koplugin` plus a test-only driver plugin, a loopback fixture feed server, then deterministic asserts on the produced EPUBs (embedded images, well-formed XHTML). The dev emulator install is never mutated; the sandbox is deleted afterwards unless `ALFAFEED_E2E_KEEP=1`.

```sh
ALFAFEED_KO_EMULATOR=/path/to/koreader-x86_64.AppImage ./tests/e2e/run.sh
```

Pinned runtime for the baseline: KOReader v2026.07.1 emulator (same version as the #115 device report). Optional env: `ALFAFEED_E2E_PORT` (loopback fixture port, default 18765), `ALFAFEED_E2E_TIMEOUT` (seconds, default 240). Monitor a run with `ALFAFEED_E2E_KEEP=1` and `tail -f <sandbox>/emu.log`.

The harness runs two scenarios per invocation: kept-after-cancel (cancel during Images, then Keep export) and completed (full sync, no cancel), with the same EPUB asserts on both. CI runs the same harness as the `e2e-smoke` job (pinned v2026.07.1 runtime tarball, cached, under Xvfb, sandbox uploaded as an artifact). It was red on `main` as the #115 baseline proof and turns green with the #115 fix; flipping it to a required check is a branch-protection setting for the maintainer after that fix merges. The portable `busted spec` gate above stays mandatory either way.
