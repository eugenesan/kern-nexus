# Proposed upstream PR: seed-entry and keyboard UI improvements

> Drafted 2026-12-09. Branch `master-upstream-ui` in the kern fork, based on
> `odudex/master` (`d20497f`). Four commits, each independently reviewable;
> the last is cosmetic and can be dropped without touching the rest.

## Commits

| commit | subject |
|---|---|
| `0816efe` | ui: row-based keyboard sizing infrastructure |
| `c356640` | ui: candidate strip + entered-words panel for seed entry |
| `9c6f7bd` | ui: lv_keyboard polish - one-shot shift, caps-lock, pagination |
| `1971ce2` | ui: amber accent FF6600 -> FF9900 |

## What and why

**Keyboard sizing (`0816efe`).** `theme_keyboard_height(top_y, rows)` is now
the single source for every keyboard surface (seed `ui_keyboard`, LVGL
text/PIN keyboards, numeric and path keypads). Height is rows of standard
button height, shrunk only to fit below the reserved band — screen-fraction
sizing made keys enormous on tall portrait panels and squeezed them on
short landscape ones. Also: `theme_chip_height()`, a board-scaled large
font (next baked size above medium, so the enlargement ratio holds on
small panels), and a one-size bump for small/medium only on displays
larger than every current policy board (no-op on upstream boards).
Page titles also step down a font size when they would otherwise wrap
to two lines inside the corner-button band (e.g. "Card Secrets" at
240px wide previously spilled into the content below).

**Seed entry (`c356640`).** Electrum-style entry in the shared
`ui_keyboard`: a live candidate strip above the keypad applies a word on
tap (OK applies only an unambiguous prefix); an entered-words wrap panel
sits above the edit line (tap a chip to edit it, long-press to delete).
The editor grid got adaptive columns, an Edit button that reopens the
last-edited word, a variable-length word list (middle delete/insert;
deleting the last word clears its slot for retyping), and a validity
glyph in the title. The last word is checksum-constrained whenever the
count is 12/24 and all earlier words are valid, on both entry paths.
Grid/keyboard validity now refreshes atomically, so Load can never be
stale-enabled. Manual entry and the editor share the behaviour. The
entered-words panel now also clears the corner back button (it grazed
it at large panel sizes), and the editor gained a display-only mode
(no editing, no Load/Edit) — Backup → Words uses it, so the words list is
the same screen as New → From SeedKeeper (the
buttons are hidden at creation in that mode and the Load callback
guarded).

**Text/PIN keyboards (`9c6f7bd`).** In `input_helpers.c`'s compact
`lv_keyboard` maps: arrow-icon shift (`↑`/`↓`) with one-shot semantics,
double-tap (400 ms) for caps-lock with the shift button drawn filled
(located by glyph, not fixed id); Gboard-style two-page symbol
pagination at constant 4-row height (`?1` from alpha cycles pages,
arrow toggle at the shift position on numeric pages, `Ab` bottom-left
returns to alpha — short labels so 1-unit mode keys fit 240px panels).
Every key is 1 unit except space, which absorbs the rest of the bottom
row; shift and backspace are 1.5 units. Rows with 9 buttons (alpha
home row, third rows) use 2-unit keys with hidden phantom spacers so
key widths match the 10-button rows and the row stays centred.
Numeric pages are remapped (page 1 `@#$_&-+()/` + `*"':;!?` + `,.`;
page 2 `` ~`|_^-={}\ `` + `%"':;[]` + `<>`); every printable ASCII
symbol remains reachable, `&` included.

**Amber accent (`1971ce2`).** `FF6600` → `FF9900` separates the orange
highlight ("changed but valid") from pure red errors at small sizes.
Taste call; separate commit so it can be dropped.

## Security & air-gap impact

No new persisted secrets and no network/radio surface: seed entry buffers stay in the existing wiped page structs, the candidate filter bound rises to 32 entries, and the editor's display-only mode cannot modify wallet state. Air-gap model unchanged.

## Testing

Developed and smoke-tested in the host simulator at 240×480, 320×480,
480×800, 720×720, 720×1280, 1024×600 and 1080×1920 (menus, manual entry, editor
grid/keyboard, passphrase/PIN/KEF text pages — no overlaps at the
smallest size). The simulator builds and starts clean from this branch;
the UI sources are identical to the fork tree the full host test suite
(`scripts/test.sh`, incl. mnemonic-word tests) passes on. No new
dependencies and no platform-specific code. Not yet built/run under
ESP-IDF in this environment — CI should cover that.
