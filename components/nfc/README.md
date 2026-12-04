# components/nfc

Low-level BCM2079x transport (`nfc_bcm2079x.c`) and the C API in `nfc.h`.
The chip protocol is **not yet ported**; the reference is
`krux-nexus/krux/src/nfc.py` and `krux-nexus/docs/nfc-transport.md`.

What is here now:

* open/power/wake/read/write/close on `/dev/bcm2079x`;
* the ioctl numbers (0xFA01–0xFA07);
* one whole framed packet per `read()`;
* the `kern_nfc_transport_t` contract for the card layer.

Reader backends:

* `nfc_bcm2079x.c` + `nfc_nci.c` — BCM2079x over `/dev/bcm2079x`, the
  Nexus 5 path (NCI framing, ISO-DEP, APDUs).
* `nfc_pn532.c` — PN532 over I2C, a documented reference stub.  Fill in
  `InListPassiveTarget`/`InDataExchange` to use it.
* `nfc.c` — the dispatcher behind `kern_nfc_open/bring_up/transceive`.
  `KERN_NFC_BACKEND_BCM2079X` or `KERN_NFC_BACKEND_PN532` selects one at
  build time; `Kconfig` and `CMakeLists.txt` wire it for ESP-IDF.

The NFC chip firmware is already in the chip; no download is needed.  The
`.ncd` blobs in `krux-nexus/nfc/blobs` are for recovery/reference only.

Do not open `/dev/i2c-0` directly: the kernel driver owns address 0x77.
Do not power-cycle the chip while another client has it open.

See [../../docs/hardware.md](../../docs/hardware.md#nfc-bcm2079x) for the
measured framing and bring-up trace.

## Implemented C layer

`nfc_nci.c` contains the NCI/ISO-DEP implementation ported from
`krux/src/nfc.py`, behind the BCM2079x backend:

- `bcm2079x_bring_up()` — the vendor bring-up sequence, exact SET_CONFIG
  payloads, discover/select;
- `bcm2079x_transceive()` — one APDU, data + SW1/SW2;
- 8 s poll window, 1 s rediscover, 200 ms activation settle, 5 s APDU
  timeout;
- `nfc_nci_internal.h` exposes the framing helpers for the host test.

```sh
cd components/nfc/test
make test
# nfc_nci: 78 checks passed
```

The hardware path is still untested; the next device check is no-card →
tag → SeedKeeper.
