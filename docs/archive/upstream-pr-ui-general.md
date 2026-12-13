# Proposed upstream PR (1/3): general UI — font ladder and title step-down

> Split from the previously combined UI PR at maintainer request
> (2026-12-11). Branch `master-upstream-ui-general` in the kern fork,
> based on `odudex/master` (`d20497f`). Standalone: no dependencies on
> the keyboard/editor branches (they stack on top of this one).

## Commits

| commit | subject |
|---|---|
| `64e5485` | ui: board-scaled large font and page-title step-down |
| `d68411d` | ui: amber accent FF6600 -> FF9900 |

## What and why

**Large font (`64e5485`).** `theme_font_large()` is the smallest
*enabled* baked size above the board's medium, found by probing the
same per-size guards `font_pair_for_size()` uses — never a pruned
size, so the enlargement ratio holds on small/pruned-font boards
where the arithmetic fallback would silently shrink text. On
displays larger than every policy board (`min_dim > 720`) small and
medium bump one enabled size up, so text keeps proportion with the
min_dim-scaled controls (on policy boards this is a no-op).

**Title step-down.** Page titles step down large -> medium -> small
until they fit one line inside the corner-button band, instead of
wrapping to two lines and spilling into the content below on narrow
panels (e.g. "Card Secrets" at 240px wide).

**Amber accent (`d68411d`).** `FF6600` -> `FF9900` separates the
orange highlight ("changed but valid") from pure red errors at small
sizes. Taste call; separate final commit so it can be dropped without
touching the rest.

## Security & air-gap impact

None. Display metrics and one palette constant; no persisted state,
no new input surface, no network/radio code.

## Testing

Simulator builds and starts clean from this branch; smoke-tested at
240x480, 320x480, 480x800, 720x720, 720x1280, 1024x600 and 1080x1920
(no overlaps at the smallest size). Not yet built/run under ESP-IDF
in this environment — CI should cover that.
