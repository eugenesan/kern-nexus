# Proposed upstream PR (2/3): keyboard sizing and lv_keyboard polish

> Split from the previously combined UI PR at maintainer request
> (2026-12-11). Branch `master-upstream-ui-keyboard` in the kern
> fork, based on `master-upstream-ui-general` (`64e5485`/`d68411d` on
> `odudex/master` `d20497f`) — please merge the general-UI PR first
> (the keyboard titles use its font ladder).

## Commits

| commit | subject |
|---|---|
| `98e8409` | ui: row-based keyboard sizing infrastructure |
| `89b0163` | ui: lv_keyboard polish - one-shot shift, caps-lock, pagination |

## What and why

**Sizing (`98e8409`).** `theme_keyboard_height(top_y, rows)` is now
the single source for every keyboard surface (seed `ui_keyboard`,
LVGL text/PIN keyboards, numeric and path keypads): height is rows
of standard button height, shrunk only to fit below the reserved
band. Screen-fraction sizing made keys enormous on tall portrait
panels and squeezed them on short landscape ones. Also adds
`theme_chip_height()` (word-chip height for hint/entered lists, used
by the seed-entry branch).

**Text/PIN keyboards (`89b0163`).** In `input_helpers.c`'s compact
`lv_keyboard` maps: arrow-icon shift (`↑`/`↓`) with one-shot
semantics, double-tap (400 ms) for caps-lock with the shift button
drawn filled (located by glyph, not fixed id); Gboard-style two-page
symbol pagination at constant 4-row height (`?1` from alpha cycles
pages, arrow toggle at the shift position on numeric pages, `Ab`
bottom-left returns to alpha — short labels so 1-unit mode keys fit
240px panels). Every key is 1 unit except space, which absorbs the
rest of the bottom row; shift and backspace are 1.5 units. Rows with
9 buttons (alpha home row, third rows) use 2-unit keys with hidden
phantom spacers so key widths match the 10-button rows and the row
stays centred. Numeric pages are remapped (page 1 `@#$_&-+()/` +
`*"':;!?` + `,.`; page 2 `` ~`|_^-={}\ `` + `%"':;[]` + `<>`); every
printable ASCII symbol remains reachable, `&` included.

## Security & air-gap impact

None. No new persisted secrets and no network/radio surface; text
entry buffers stay in the existing wiped page structs. Air-gap model
unchanged.

## Testing

Simulator builds and starts clean from this branch; smoke-tested at
240x480, 320x480, 480x800, 720x720, 720x1280, 1024x600 and 1080x1920
(menus, passphrase/PIN/KEF text pages, numeric/path keypads — no
overlaps at the smallest size). Not yet built/run under ESP-IDF in
this environment — CI should cover that.
