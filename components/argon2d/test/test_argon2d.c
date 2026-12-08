#include <stdio.h>
#include <string.h>
#include "../argon2d.h"

static int failures = 0;

static void hex32(const uint8_t *in, size_t len, char *out) {
  static const char h[] = "0123456789abcdef";
  for (size_t i = 0; i < len; i++) {
    out[2 * i] = h[in[i] >> 4];
    out[2 * i + 1] = h[in[i] & 15];
  }
  out[2 * len] = '\0';
}

static void check(const char *name, const uint8_t *pwd, size_t pwd_len,
                  const uint8_t *salt, size_t salt_len, uint32_t t,
                  uint32_t m_kib, uint32_t p, size_t out_len,
                  const char *expect_hex) {
  uint8_t out[64];
  char hex[129];
  int rc = argon2d_hash(pwd, pwd_len, salt, salt_len, m_kib, t, p, out,
                        out_len);
  hex32(out, out_len, hex);
  if (rc != 0 || strcmp(hex, expect_hex) != 0) {
    printf("FAIL %s: rc=%d got %s want %s\n", name, rc, hex, expect_hex);
    failures++;
  } else {
    printf("ok %s\n", name);
  }
}

int main(void) {
  uint8_t pwd32[32], salt16[16];
  memset(pwd32, 1, sizeof(pwd32));
  memset(salt16, 2, sizeof(salt16));
  check("v1 p1 32MiB t3", pwd32, 32, salt16, 16, 3, 32768, 1, 32,
        "85ad9777faa5ee253ba39407f67ee5d862903d76fdc6f50d75899de29be16609");
  check("v2 p4 32MiB t3", pwd32, 32, salt16, 16, 3, 32768, 4, 32,
        "5b8be93ae4a7d6de834a207fc373cb002b4ffae89c681dc6e81da71ac6b46bd3");
  check("v3 p2 small", (const uint8_t *)"password", 8,
        (const uint8_t *)"somesalt12345678", 16, 2, 1024, 2, 32,
        "b2a253f150e901c0cd49fcaaac75627e115a10181def29889cb16414b875743a");
  check("v4 p1 tiny", (const uint8_t *)"password", 8,
        (const uint8_t *)"somesalt12345678", 16, 1, 256, 1, 32,
        "f8a78e56bf52e93848564923fa607534c6812b92573e13f1ec9dd432bb5552e5");
  check("v5 long out 64", (const uint8_t *)"password", 8,
        (const uint8_t *)"somesalt12345678", 16, 2, 1024, 4, 64,
        "e1a57cc8fcc0c6b348520fecbd64f0e04920575b5ef4d7cf76d12a57331784"
        "36cd9a65e243d4ed4dc578f0419e9001fded6425e13af4bdd60a46c74d76c17369");
  printf(failures ? "%d FAILURES\n" : "all argon2d vectors OK\n", failures);
  return failures != 0;
}
