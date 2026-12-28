import CryptoKit
import Foundation

var v: [String: Data] = [:]
for line in try! String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8).split(separator: "\n") {
    let p = line.split(separator: " ")
    var d = Data(), hex = p[1]
    while !hex.isEmpty { d.append(UInt8(hex.prefix(2), radix: 16)!); hex = hex.dropFirst(2) }
    v[String(p[0])] = d
}
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "SAI ", what)
    if !ok { exit(1) }
}
var s = NhaBleSession(try! P256.KeyAgreement.PrivateKey(rawRepresentation: v["privP"]!))
check(s.publicKey == v["pubP"], "khóa công khai")
try! s.agree(v["pubE"]!)
check(s.key == v["k"], "khóa chung")
let pin = String(data: v["pin"]!, encoding: .utf8)!
check(s.commit("p", pin: pin, nonce: v["nP"]!) == v["cP"], "cam kết điện thoại")
check(s.verify(v["cE"]!, "e", pin: pin, nonce: v["nE"]!), "cam kết mạch")
check(!s.verify(v["cE"]!, "e", pin: "111", nonce: v["nE"]!), "mã sai bị từ chối")
check(try! s.seal(v["msgP"]!) == v["sealP"], "mã hóa")
check(try! s.open(v["sealE"]!) == v["msgE"], "giải mã")
check((try? s.open(v["sealE"]!)) == nil, "gói phát lại bị từ chối")
