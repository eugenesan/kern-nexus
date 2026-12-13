# Feature/Improvement draft: keyboard sizing and text-keyboard ergonomics

> Split from the combined seed-entry/keyboard-ergonomics issue at
> maintainer request (2026-12-11). Stacked on the general-UI branch
> (font ladder); the seed-editor branch stacks on this one.

## Diff
https://github.com/odudex/Kern/compare/master-upstream-ui-general...eugenesan:Kern:master-upstream-ui-keyboard

## Problem

- **Keyboard sizing is screen-fraction based.** Keys become
  enormous on tall portrait panels and squeezed on short landscape
  ones, across the seed keyboard, LVGL text/PIN keyboards, and the
  numeric/path keypads — each surface sizing independently.
- **Shift is a persistent toggle** (caps-lock by accident), symbol
  pages change the keyboard height when opened, and mode buttons
  sized for findability overflow 1-unit keys on 240px-wide panels.

## Proposal

- Row-based `theme_keyboard_height()` as the single sizing source
  for every keyboard surface (rows of standard button height,
  shrunk only to fit below the reserved band), plus
  `theme_chip_height()` for word chips.
- Uniform 1-unit keys (space absorbs the rest of the bottom row),
  1.5x shift/backspace, centred 9-button rows via hidden phantom
  spacers, one-shot shift with arrow icons + double-tap caps-lock
  (filled shift button), Gboard-style two-page symbols at constant
  height with `?1`/`Ab` mode labels, numeric pages remapped so
  every printable ASCII symbol stays reachable.

## Questions for maintainers

- Is the centred-short-row geometry (hidden phantom spacers)
  acceptable, or should short rows simply left-align with wider
  keys?
- Any objection to the numeric-page remapping proposed in the PR?
