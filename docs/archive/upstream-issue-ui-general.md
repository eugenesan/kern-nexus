# Feature/Improvement draft: font scaling and page titles on small panels

> Split from the combined seed-entry/keyboard-ergonomics issue at
> maintainer request (2026-12-11). Companion PRs: keyboard sizing
> (branch stack) and seed editor.

## Diff
https://github.com/odudex/Kern/compare/master...eugenesan:Kern:master-upstream-ui-general

## Problem

- **Large text has no board-scaled size.** Boards compile in only
  their small/medium baked fonts; asking for an arithmetic "next
  size" silently falls back to the *smallest* enabled font on
  pruned boards, so security-critical copy (seed words, PIN tips)
  cannot reliably be shown larger.
- **Large displays get disproportionately small text.** Panels
  bigger than every policy board fall into the catch-all font band
  while min_dim-scaled controls keep growing.
- **Long page titles wrap.** At the large size, titles like "Card
  Secrets" wrap to two lines inside the corner-button band on
  narrow (240px) panels and spill into the content below.

## Proposal

- `theme_font_large()`: smallest enabled baked size above the
  board's medium (guarded exactly like `font_pair_for_size()`).
- One-size bump for small/medium only when `min_dim > 720`
  (no-op on policy boards).
- Page titles step down large -> medium -> small until they fit one
  line in the reserved width.

## Questions for maintainers

- Is the `min_dim > 720` bump threshold acceptable, or should new
  policy boards be added instead as larger panels become targets?
