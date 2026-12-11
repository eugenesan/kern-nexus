# Feature/Improvement draft: SeedKeeper smartcard support

## Diff
https://github.com/odudex/Kern/compare/master...eugenesan:Kern:master-upstream-sk

## Problem

There is no smartcard backup path: seeds can only be written to files
or QRs, with no secure-element storage option comparable to
SeedSigner's SeedKeeper workflow (Satochip SeedKeeper JavaCard applet:
PIN-protected secrets over ISO14443-4 APDUs, secure channel v0.1).

## Proposal

- **Applet layer** (`components/seedkeeper`): select/status/VERIFY_PIN,
  secret list/import/export/generate/delete, BIP39 masterseed packing,
  secure channel with authentikey recover-and-pin. Transport-neutral
  behind a vtable; plaintext mode refused for PIN/secret operations
  (secure channel default-on, latched, page-level refusal).
  Host mock-transport + applet-emulator flow tests included.
- **NFC dispatcher** (`components/nfc`): build-time backend vtable
  (prepare/wait split for the tap prompt, light reactivate, sticky
  cancel). PN532 backend starts as a documented reference stub so the
  stack is reviewable and host-testable before hardware support lands.
- **Pages**: hub (standalone Identify Card with fingerprint words,
  list/delete, info, free space, backup), PIN-first single-presentation
  card page, New Seed from card, Load from SeedKeeper — wired into
  Home/Settings/Backup/Load/New menus.
- **Simulator**: optional PC/SC host backend (`KERN_SIM_PCSC=ON`) so
  the full flow can be exercised on the host against a real reader
  and card (verified: identify, PIN login, status).

## Questions for maintainers

- Air-gap stance: NFC *reader* functionality only (field energized
  during user-initiated card operations, no network stack) — is that
  acceptable within Kern's model?
- Is a stub PN532 backend acceptable for the first PR, with the real
  I2C driver as a follow-up once hardware validation is possible?
- Component placement (`components/seedkeeper`, `components/nfc`)
  and the plaintext-refusal policy: any concerns?
