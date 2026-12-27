// Chạy trên máy tính: g++ -std=c++17 test/host.cpp -lmbedcrypto && ./a.out ../Tests/ble/vectors.txt
#include "../nha_crypto.h"
#include <fstream>
#include <iostream>
#include <map>
#include <string>
#include <vector>
typedef std::vector<uint8_t> B;
static B un(const std::string &h) { B b; for (size_t i = 0; i + 1 < h.size(); i += 2) b.push_back((uint8_t)std::stoi(h.substr(i, 2), nullptr, 16)); return b; }
static void check(bool ok, const char *what) { std::cout << (ok ? "ok   " : "SAI  ") << what << "\n"; if (!ok) exit(1); }
int main(int, char **argv) {
  std::map<std::string, B> v;
  std::ifstream f(argv[1]);
  std::string a, b;
  while (f >> a >> b) v[a] = un(b);
  check(psa_crypto_init() == PSA_SUCCESS && v.size() >= 12, "khoi dong");
  NhaSession s;
  check(s.begin(v["privE"].data()) && !memcmp(s.pub, v["pubE"].data(), 65), "khoa cong khai");
  check(s.agree(v["pubP"].data()) && !memcmp(s.k, v["k"].data(), 32), "khoa chung");
  uint8_t c[32], buf[256];
  size_t n = 0;
  const char *pin = (const char *)v["pin"].data();
  check(s.commit('p', pin, v["nP"].data(), c) && !memcmp(c, v["cP"].data(), 32), "cam ket dien thoai");
  check(s.commit('e', pin, v["nE"].data(), c) && !memcmp(c, v["cE"].data(), 32), "cam ket mach");
  check(s.open(v["sealP"].data(), v["sealP"].size(), buf, sizeof buf, &n) && B(buf, buf + n) == v["msgP"], "giai ma");
  check(!s.open(v["sealP"].data(), v["sealP"].size(), buf, sizeof buf, &n), "goi phat lai bi tu choi");
  n = s.seal(v["msgE"].data(), v["msgE"].size(), buf, sizeof buf);
  check(B(buf, buf + n) == v["sealE"], "ma hoa");
  B bad = v["pubP"]; bad[40] ^= 1;
  check(!s.agree(bad.data()), "diem khong nam tren duong cong bi tu choi");
  NhaSession r1, r2;
  check(r1.begin() && r2.begin() && memcmp(r1.pub, r2.pub, 65), "khoa moi moi phien");
}
