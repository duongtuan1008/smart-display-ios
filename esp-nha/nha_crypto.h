// Mã hóa cho mạch ESP: chỉ dùng PSA Crypto (có sẵn trong mbedTLS 3 và 4). Giao thức: docs/esp-protocol.md
#pragma once
#include <psa/crypto.h>
#include <stdint.h>
#include <string.h>

inline bool nhaSha256(const uint8_t *d, size_t n, uint8_t out[32]) {
  size_t len = 0;
  return psa_hash_compute(PSA_ALG_SHA_256, d, n, out, 32, &len) == PSA_SUCCESS && len == 32;
}

inline bool nhaHmac(const uint8_t key[32], const uint8_t *d, size_t n, uint8_t out[32]) {
  psa_key_attributes_t a = PSA_KEY_ATTRIBUTES_INIT;
  psa_set_key_type(&a, PSA_KEY_TYPE_HMAC);
  psa_set_key_bits(&a, 256);
  psa_set_key_usage_flags(&a, PSA_KEY_USAGE_SIGN_MESSAGE);
  psa_set_key_algorithm(&a, PSA_ALG_HMAC(PSA_ALG_SHA_256));
  psa_key_id_t id = 0;
  if (psa_import_key(&a, key, 32, &id) != PSA_SUCCESS) return false;
  size_t len = 0;
  psa_status_t r = psa_mac_compute(id, PSA_ALG_HMAC(PSA_ALG_SHA_256), d, n, out, 32, &len);
  psa_destroy_key(id);
  return r == PSA_SUCCESS && len == 32;
}

inline bool nhaEqual(const uint8_t *a, const uint8_t *b, size_t n) {
  uint8_t d = 0;
  for (size_t i = 0; i < n; i++) d |= a[i] ^ b[i];
  return d == 0;
}

// Một phiên ghép qua Bluetooth, phía mạch.
struct NhaSession {
  psa_key_id_t priv = 0;
  uint8_t pub[65];
  uint8_t k[32], kPhone[32], kEsp[32];
  uint64_t inCount = 0, outCount = 0;

  static void ecAttr(psa_key_attributes_t *a) {
    psa_set_key_type(a, PSA_KEY_TYPE_ECC_KEY_PAIR(PSA_ECC_FAMILY_SECP_R1));
    psa_set_key_bits(a, 256);
    psa_set_key_usage_flags(a, PSA_KEY_USAGE_DERIVE);
    psa_set_key_algorithm(a, PSA_ALG_ECDH);
  }
  // fixed: chỉ dùng khi kiểm thử; mạch luôn gọi begin() để tạo khóa mới cho mỗi phiên.
  bool begin(const uint8_t *fixed = nullptr) {
    end();
    psa_key_attributes_t a = PSA_KEY_ATTRIBUTES_INIT;
    ecAttr(&a);
    psa_status_t r = fixed ? psa_import_key(&a, fixed, 32, &priv) : psa_generate_key(&a, &priv);
    size_t n = 0;
    return r == PSA_SUCCESS && psa_export_public_key(priv, pub, sizeof pub, &n) == PSA_SUCCESS && n == 65;
  }
  bool agree(const uint8_t phonePub[65]) {
    uint8_t buf[10 + 32 + 65 + 65];
    memcpy(buf, "nha-ble-v1", 10);
    size_t n = 0;
    if (psa_raw_key_agreement(PSA_ALG_ECDH, priv, phonePub, 65, buf + 10, 32, &n) != PSA_SUCCESS || n != 32) return false;
    memcpy(buf + 42, phonePub, 65);
    memcpy(buf + 107, pub, 65);
    bool ok = nhaSha256(buf, sizeof buf, k) && nhaHmac(k, (const uint8_t *)"phone", 5, kPhone) && nhaHmac(k, (const uint8_t *)"esp", 3, kEsp);
    memset(buf, 0, sizeof buf);
    inCount = outCount = 0;
    return ok;
  }
  // Cam kết mã xác nhận: who = 'p' (điện thoại) hoặc 'e' (mạch), pin gồm 3 chữ số ASCII.
  bool commit(char who, const char pin[3], const uint8_t nonce[16], uint8_t out[32]) const {
    uint8_t b[20];
    b[0] = who;
    memcpy(b + 1, pin, 3);
    memcpy(b + 4, nonce, 16);
    return nhaHmac(k, b, sizeof b, out);
  }
  static void nonceOf(uint64_t c, uint8_t n[12]) {
    memset(n, 0, 12);
    for (int i = 0; i < 8; i++) n[11 - i] = (uint8_t)(c >> (8 * i));
  }
  static psa_key_id_t aes(const uint8_t key[32], psa_key_usage_t use) {
    psa_key_attributes_t a = PSA_KEY_ATTRIBUTES_INIT;
    psa_set_key_type(&a, PSA_KEY_TYPE_AES);
    psa_set_key_bits(&a, 256);
    psa_set_key_usage_flags(&a, use);
    psa_set_key_algorithm(&a, PSA_ALG_GCM);
    psa_key_id_t id = 0;
    return psa_import_key(&a, key, 32, &id) == PSA_SUCCESS ? id : 0;
  }
  // out cần thêm 16 byte. Trả về độ dài, 0 là lỗi.
  size_t seal(const uint8_t *d, size_t n, uint8_t *out, size_t cap) {
    uint8_t nonce[12];
    nonceOf(outCount++, nonce);
    psa_key_id_t id = aes(kEsp, PSA_KEY_USAGE_ENCRYPT);
    size_t len = 0;
    psa_status_t r = psa_aead_encrypt(id, PSA_ALG_GCM, nonce, 12, nullptr, 0, d, n, out, cap, &len);
    psa_destroy_key(id);
    return r == PSA_SUCCESS ? len : 0;
  }
  bool open(const uint8_t *d, size_t n, uint8_t *out, size_t cap, size_t *len) {
    uint8_t nonce[12];
    nonceOf(inCount++, nonce);
    psa_key_id_t id = aes(kPhone, PSA_KEY_USAGE_DECRYPT);
    psa_status_t r = psa_aead_decrypt(id, PSA_ALG_GCM, nonce, 12, nullptr, 0, d, n, out, cap, len);
    psa_destroy_key(id);
    return r == PSA_SUCCESS;
  }
  void end() {
    if (priv) psa_destroy_key(priv);
    priv = 0;
    memset(k, 0, 32);
    memset(kPhone, 0, 32);
    memset(kEsp, 0, 32);
  }
};
