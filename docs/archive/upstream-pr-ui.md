# Proposed upstream PR: seed-entry and keyboard UI improvements

> Drafted 2026-12-09. Branch `master-upstream-ui` in the kern fork, based on
> `odudex/master` (`79dd95f`). Four commits, each independently reviewable;
> the last is cosmetic and can be dropped without touching the rest.

## Commits

| commit | subject |
|---|---|
| `0a67794` | ui: row-based keyboard sizing infrastructure |
| `2ec56b1` | ui: candidate strip + entered-words panel for seed entry |
| `6cd94ac` | ui: lv_keyboard polish - one-shot shift, caps-lock, pagination |
| `4f58e3d` | ui: amber accent FF6600 -> FF9900 |

## What and why

**Keyboard sizing (`0a67794`).** `theme_keyboard_height(top_y, rows)` is now
the single source for every keyboard surface (seed `ui_keyboard`, LVGL
text/PIN keyboards, numeric and path keypads). Height is rows of standard
button height, shrunk only to fit below the reserved band — screen-fraction
sizing made keys enormous on tall portrait panels and squeezed them on
short landscape ones. Also: `theme_chip_height()`, a board-scaled large
font (next baked size above medium, so the enlargement ratio holds on
small panels), and a one-size bump for small/medium only on displays
larger than every current policy board (no-op on upstream boards).

**Seed entry (`2ec56b1`).** Electrum-style entry in the shared
`ui_keyboard`: a live candidate strip above the keypad applies a word on
tap (OK applies only an unambiguous prefix); an entered-words wrap panel
sits above the edit line (tap a chip to edit it, long-press to delete).
The editor grid got adaptive columns, an Edit button that reopens the
last-edited word, a variable-length word list (middle delete/insert;
deleting the last word clears its slot for retyping), and a validity
glyph in the title. The last word is checksum-constrained whenever the
count is 12/24 and all earlier words are valid, on both entry paths.
Grid/keyboard validity now refreshes atomically, so Load can never be
stale-enabled. Manual entry and the editor share the behaviour.

**Text/PIN keyboards (`6cd94ac`).** In `input_helpers.c`'s compact
`lv_keyboard` maps: arrow-icon shift (`↑`/`↓`) with one-shot semantics,
double-tap (400 ms) for caps-lock with the shift button drawn filled;
Gboard-style two-page symbol pagination at constant 4-row height
(`?123` cycles pages from alpha, arrow toggle at the shift position on
numeric pages, `ABC` bottom-left returns to alpha); uniform 1-unit key
widths except wider bottom-row mode buttons and space. Note: `&` is not
currently mapped on the symbol pages — easy follow-up if wanted.

**Amber accent (`4f58e3d`).** `FF6600` → `FF9900` separates the orange
highlight ("changed but valid") from pure red errors at small sizes.
Taste call; separate commit so it can be dropped.

## Testing

Developed and smoke-tested in the host simulator at 320×480, 480×800,
720×720, 720×1280, 1024×600 and 1080×1920 (menus, manual entry, editor
grid/keyboard, passphrase/PIN/KEF text pages — no overlaps at the
smallest size). The simulator builds and starts clean from this branch;
the UI sources are identical to the fork tree the full host test suite
(`scripts/test.sh`, incl. mnemonic-word tests) passes on. No new
dependencies and no platform-specific code. Not yet built/run under
ESP-IDF in this environment — CI should cover that.
