/*
 * NFC reader dispatcher.
 *
 * The SeedKeeper pages open a reader, bring up one ISO-DEP card and exchange
 * APDUs.  Which chip does that is a build-time choice; the pages see only
 * this interface.
 */
#include "nfc.h"
#include "nfc_backend.h"

static const kern_nfc_reader_ops_t *selected_backend(void) {
#if defined(KERN_NFC_BACKEND_PN532)
  return &kern_nfc_pn532_ops;
#elif defined(KERN_NFC_BACKEND_BCM2079X)
  return &kern_nfc_bcm2079x_ops;
#else
  /* The Linux port is the default build in this tree. */
  return &kern_nfc_bcm2079x_ops;
#endif
}

int kern_nfc_open(kern_nfc_t *nfc) {
  if (!nfc)
    return -1;
  if (!nfc->ops)
    nfc->ops = selected_backend();
  nfc->impl = NULL;
  return nfc->ops->open(nfc);
}

void kern_nfc_close(kern_nfc_t *nfc) {
  if (!nfc)
    return;
  if (nfc->ops && nfc->ops->close)
    nfc->ops->close(nfc);
  nfc->ops = NULL;
  nfc->impl = NULL;
  nfc->fd = -1;
}

void kern_nfc_cancel(void) { selected_backend()->cancel(); }

void kern_nfc_reset_cancel(void) {
  const kern_nfc_reader_ops_t *ops = selected_backend();
  if (ops->reset_cancel)
    ops->reset_cancel();
}

int kern_nfc_bring_up(kern_nfc_t *nfc) {
  if (!nfc || !nfc->ops)
    return -1;
  return nfc->ops->bring_up(nfc);
}

int kern_nfc_prepare(kern_nfc_t *nfc) {
  if (!nfc)
    return -1;
  /* Unlike the older entry points, prepare/wait_card are called
   * before any explicit open in the page flow: default the backend
   * here (kern_nfc_open would set it to the same thing).  The BCM
   * prepare opens the fd itself when needed. */
  if (!nfc->ops)
    nfc->ops = selected_backend();
  if (nfc->ops->prepare)
    return nfc->ops->prepare(nfc);
  return 0; /* no split: wait_card() runs the whole bring_up */
}

int kern_nfc_wait_card(kern_nfc_t *nfc) {
  if (!nfc)
    return -1;
  if (!nfc->ops)
    nfc->ops = selected_backend();
  if (nfc->ops->wait_card)
    return nfc->ops->wait_card(nfc);
  return nfc->ops->bring_up(nfc);
}

int kern_nfc_reactivate(kern_nfc_t *nfc) {
  if (!nfc)
    return -1;
  if (!nfc->ops)
    nfc->ops = selected_backend();
  if (nfc->ops->reactivate)
    return nfc->ops->reactivate(nfc);
  return -1;
}

int kern_nfc_wait_card_ms(kern_nfc_t *nfc, int timeout_ms) {
  if (!nfc)
    return -1;
  if (!nfc->ops)
    nfc->ops = selected_backend();
  if (nfc->ops->wait_card_ms)
    return nfc->ops->wait_card_ms(nfc, timeout_ms);
  if (nfc->ops->wait_card)
    return nfc->ops->wait_card(nfc);
  return nfc->ops->bring_up(nfc);
}

int kern_nfc_transceive(kern_nfc_t *nfc, const uint8_t *apdu, size_t apdu_len,
                        uint8_t *resp, size_t *resp_len, uint8_t *sw1,
                        uint8_t *sw2) {
  if (!nfc || !nfc->ops)
    return -1;
  return nfc->ops->transmit(nfc, apdu, apdu_len, resp, resp_len, sw1, sw2);
}
