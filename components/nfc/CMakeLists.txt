# ESP-IDF component metadata.  The Linux port links these sources directly
# through ports/nexus5/CMakeLists.txt.
if(CONFIG_KERN_NFC_BACKEND_PN532)
  set(nfc_srcs "nfc.c" "nfc_pn532.c")
  set(nfc_reqs driver esp_driver_i2c esp_driver_gpio)
elseif(CONFIG_KERN_NFC_BACKEND_BCM2079X)
  set(nfc_srcs "nfc.c" "nfc_bcm2079x.c" "nfc_nci.c")
  set(nfc_reqs "")
else()
  set(nfc_srcs "nfc.c")
  set(nfc_reqs "")
endif()

idf_component_register(SRCS ${nfc_srcs}
                       INCLUDE_DIRS "."
                       PRIV_REQUIRES ${nfc_reqs})

if(CONFIG_KERN_NFC_BACKEND_PN532)
  target_compile_definitions(${COMPONENT_LIB} PRIVATE KERN_NFC_BACKEND_PN532=1)
elseif(CONFIG_KERN_NFC_BACKEND_BCM2079X)
  target_compile_definitions(${COMPONENT_LIB} PRIVATE KERN_NFC_BACKEND_BCM2079X=1)
endif()
