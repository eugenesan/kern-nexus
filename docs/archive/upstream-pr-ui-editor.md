# Proposed upstream PR (3/3): seed-entry candidate strip and editor

> Split from the previously combined UI PR at maintainer request
> (2026-12-11). Branch `master-upstream-ui-editor` in the kern fork,
> based on `master-upstream-ui-keyboard` (`98e8409`/`89b0163` on the
> general-UI branch) — it uses that branch's chip height, keyboard
> sizing, and font ladder. Please merge in stack order: general,
> then keyboard, then this one.

## Commits

| commit | subject |
|---|---|
| `efe77aa` | ui: candidate strip + entered-words panel for seed entry |

## What and why

Electrum-style entry in the shared `ui_keyboard`: a live candidate
strip above the keypad applies a word on tap (OK applies only an
unambiguous prefix); an entered-words wrap panel sits above the edit
line (tap a chip to edit it, long-press to delete). The editor grid
got adaptive columns, an Edit button that reopens the last-edited
word, a variable-length word list (middle delete/insert; deleting
the last word clears its slot for retyping), and a validity glyph in
the title. The last word is checksum-constrained whenever the count
is 12/24 and all earlier words are valid, on both entry paths.
Grid/keyboard validity now refreshes atomically, so Load can never
be stale-enabled. Manual entry and the editor share the behaviour.
The entered-words panel also clears the corner back button (it
grazed it at large panel sizes), and the editor gained a
display-only mode (no editing, no Load/Edit) — Backup → Words uses
it, so the words list is the same screen as New → From SeedKeeper
(the buttons are hidden at creation in that mode and the Load
callback guarded).

## Security & air-gap impact

No new persisted secrets and no network/radio surface: seed entry
buffers stay in the existing wiped page structs, the candidate
filter bound rises to 32 entries, and the editor's display-only mode
cannot modify wallet state. Air-gap model unchanged.

## Testing

Simulator builds and starts clean from this branch (stack tip tree
is byte-identical to the previously submitted combined branch);
smoke-tested at 240x480, 320x480, 480x800, 720x720, 720x1280,
1024x600 and 1080x1920 (manual entry, editor grid/keyboard — no
overlaps at the smallest size). The mnemonic-word host tests
(`test_mnemonic_words`) are updated in the commit. Not yet
built/run under ESP-IDF in this environment — CI should cover that.
