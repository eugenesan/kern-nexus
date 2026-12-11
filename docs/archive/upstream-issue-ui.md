# Issue draft: seed entry and keyboard ergonomics

> Draft for GitHub (to be opened before/with the UI PR). Problem-first;
> implementation follows in the linked PR.

## Problem

Seed entry is the most-used and most error-prone flow on a signing
device, and several issues compound:

- **Word entry has no live guidance.** Typing a word gives no candidate
  feedback until it is complete; the last word of a 12/24-word phrase is
  checksum-constrained, so a wrong final word is only discovered at the
  end, forcing a restart of manual entry.
- **The editor grid is fixed-size.** Inserting or deleting a word in the
  middle is awkward or impossible, Load can be enabled with invalid
  content after edits, and the fingerprint/header can collide with the
  corner back button on narrow panels.
- **Keyboard sizing is screen-fraction based.** Keys become enormous on
  tall portrait panels and squeezed on short landscape ones, across the
  seed keyboard, LVGL text/PIN keyboards, and the numeric/path keypads.
- **Text-keyboard ergonomics:** shift behaves as a persistent toggle
  (caps-lock by accident), symbol pages grow the keyboard height, and
  mode buttons sized for findability overflow 1-unit keys on 240px-wide
  panels. Long page titles wrap into the content below on narrow panels.

## Proposal

- Electrum-style live candidate strip in the shared seed keyboard
  (tap applies immediately; OK only on an unambiguous prefix).
- Entered-words panel (tap to edit, long-press to delete), variable-
  length editor list, checksum-constrained last word, validity glyph,
  atomic Load-state refresh, display-only editor mode for Backup→Words.
- Row-based keyboard sizing as the single source for all keyboards;
  board-scaled large font with small-panel title step-down.
- Uniform 1-unit keys (space absorbs the rest), 1.5× shift/backspace,
  centred 9-button rows, one-shot shift + double-tap caps-lock, Gboard-
  style two-page symbols at constant height, `?1`/`Ab` mode labels.

## Questions for maintainers

- Is the centred-short-row geometry (hidden phantom spacers) acceptable,
  or should short rows simply left-align with wider keys?
- Any objection to the numeric-page remapping proposed in the PR?
