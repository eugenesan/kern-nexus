# Feature/Improvement draft: live guidance for seed entry

> Split from the combined seed-entry/keyboard-ergonomics issue at
> maintainer request (2026-12-11). Stacked on the keyboard branch
> (chip height, keyboard sizing, font ladder).

## Diff
https://github.com/odudex/Kern/compare/master-upstream-ui-keyboard...eugenesan:Kern:master-upstream-ui-editor

## Problem

Seed entry is the most-used and most error-prone flow on a signing
device:

- **No live guidance.** Typing a word gives no candidate feedback
  until it is complete; the last word of a 12/24-word phrase is
  checksum-constrained, so a wrong final word is only discovered at
  the end, forcing a restart of manual entry.
- **Fixed-size editor grid.** Inserting or deleting a word in the
  middle is awkward or impossible, Load can be enabled with invalid
  content after edits, and the header can collide with the corner
  back button on narrow panels.

## Proposal

- Electrum-style live candidate strip in the shared seed keyboard
  (tap applies immediately; OK only on an unambiguous prefix).
- Entered-words panel (tap to edit, long-press to delete),
  variable-length editor list, checksum-constrained last word for
  12/24 on both entry paths, validity glyph in the title, atomic
  Load-state refresh so Load is never stale-enabled.
- Display-only editor mode for Backup → Words, so the backup words
  screen is the same component as the editor (buttons hidden at
  creation, Load callback guarded).

## Questions for maintainers

- None open from our side; sizing/font dependencies land in the two
  branches below this one in the stack.
