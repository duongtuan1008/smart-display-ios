import Foundation

// Kiểm tra mã hóa/giải mã ADPCM khớp nhau: sóng sin 440 Hz, 1 giây.
let pcm: [Int16] = (0..<16000).map { Int16(12000 * sin(2 * Double.pi * 440 * Double($0) / 16000)) }
let enc = ADPCM.encode(pcm)
var packets: [UInt16: Data] = [:]
var seq: UInt16 = 0
var i = 0
while i < enc.count {
    packets[seq] = enc.subdata(in: i..<min(i + ADPCM.blockSize, enc.count))
    seq += 1
    i += ADPCM.blockSize
}
let dec = ADPCM.decodePackets(packets)
let n = min(pcm.count, dec.count)
var err = 0.0, sig = 0.0
for k in 0..<n { let d = Double(pcm[k]) - Double(dec[k]); err += d * d; sig += Double(pcm[k]) * Double(pcm[k]) }
let snr = 10 * log10(sig / max(err, 1))
print("ADPCM: \(pcm.count) mẫu -> \(enc.count) byte -> \(dec.count) mẫu, SNR \(String(format: "%.1f", snr)) dB")
let wav = ADPCM.wav(dec)
print("WAV \(wav.count) byte")
guard dec.count >= pcm.count, snr > 20, wav.count == 44 + dec.count * 2 else { print("LỖI"); exit(1) }
print("OK")
