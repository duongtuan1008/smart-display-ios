import AVFoundation
import Foundation

/// IMA ADPCM 4 bit, mono 16 kHz, dùng chung với firmware đồng hồ (docs/watch-ble-protocol.md).
/// Mỗi khối bắt đầu bằng 4 byte trạng thái: i16 predictor, u8 step index, u8 0.
/// Trạng thái là giá trị trước nibble đầu tiên; nibble thấp của mỗi byte là mẫu trước.
enum ADPCM {
    static let blockSize = 256

    private static let steps: [Int32] = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97,
        107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796,
        876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428,
        4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818, 18500, 20350,
        22385, 24623, 27086, 29794, 32767]
    private static let indexTable: [Int32] = [-1, -1, -1, -1, 2, 4, 6, 8, -1, -1, -1, -1, 2, 4, 6, 8]

    private struct State {
        var predictor: Int32 = 0
        var index: Int32 = 0

        mutating func decode(_ nibble: UInt8) -> Int16 {
            let step = ADPCM.steps[Int(index)]
            var diff = step >> 3
            if nibble & 4 != 0 { diff += step }
            if nibble & 2 != 0 { diff += step >> 1 }
            if nibble & 1 != 0 { diff += step >> 2 }
            predictor += nibble & 8 != 0 ? -diff : diff
            predictor = min(32767, max(-32768, predictor))
            index = min(88, max(0, index + ADPCM.indexTable[Int(nibble)]))
            return Int16(predictor)
        }

        mutating func encode(_ sample: Int16) -> UInt8 {
            let step = ADPCM.steps[Int(index)]
            var diff = Int32(sample) - predictor
            var nibble: UInt8 = 0
            if diff < 0 { nibble = 8; diff = -diff }
            var s = step
            if diff >= s { nibble |= 4; diff -= s }
            s >>= 1
            if diff >= s { nibble |= 2; diff -= s }
            s >>= 1
            if diff >= s { nibble |= 1 }
            _ = decode(nibble) // cập nhật predictor đúng như phía giải mã
            return nibble
        }
    }

    /// Giải mã một khối có header 4 byte.
    static func decodeBlock(_ block: Data) -> [Int16] {
        let b = [UInt8](block)
        guard b.count > 4 else { return [] }
        var st = State()
        st.predictor = Int32(Int16(bitPattern: UInt16(b[0]) | UInt16(b[1]) << 8))
        st.index = min(88, Int32(b[2]))
        var out = [Int16]()
        out.reserveCapacity((b.count - 4) * 2)
        for byte in b[4...] {
            out.append(st.decode(byte & 0x0F))
            out.append(st.decode(byte >> 4))
        }
        return out
    }

    /// Ghép các gói theo số thứ tự rồi giải mã. Gói mất được thay bằng im lặng cùng độ dài.
    static func decodePackets(_ packets: [UInt16: Data]) -> [Int16] {
        guard let first = packets.keys.min(), let last = packets.keys.max() else { return [] }
        let typical = packets.values.map(\.count).max() ?? 0
        var out = [Int16]()
        for seq in first...last {
            if let p = packets[seq] {
                out += decodeBlock(p)
            } else {
                out += [Int16](repeating: 0, count: max(0, typical - 4) * 2)
            }
        }
        return out
    }

    /// Mã hóa PCM thành các khối 256 byte (252 byte dữ liệu = 504 mẫu).
    static func encode(_ pcm: [Int16]) -> Data {
        var out = Data()
        var st = State()
        let perBlock = (blockSize - 4) * 2
        var i = 0
        while i < pcm.count {
            let p = Int16(st.predictor)
            out.append(UInt8(truncatingIfNeeded: UInt16(bitPattern: p)))
            out.append(UInt8(truncatingIfNeeded: UInt16(bitPattern: p) >> 8))
            out.append(UInt8(st.index))
            out.append(0)
            let end = min(i + perBlock, pcm.count)
            var j = i
            while j < end {
                let lo = st.encode(pcm[j])
                let hi = j + 1 < end ? st.encode(pcm[j + 1]) : 0
                out.append(lo | hi << 4)
                j += 2
            }
            i = end
        }
        return out
    }

    /// Đóng gói PCM 16 bit thành file WAV để gửi Gemini.
    static func wav(_ pcm: [Int16], rate: Int = 16000) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        let bytes = UInt32(pcm.count * 2)
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes)
        d.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(1)
        u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(bytes)
        pcm.withUnsafeBufferPointer { buf in
            for s in buf { u16(UInt16(bitPattern: s)) }
        }
        return d
    }
}

/// Đọc câu trả lời thành tiếng (giọng tiếng Việt của iOS), ra PCM 16 kHz mono để gửi đồng hồ.
final class SpeechMaker {
    private let synth = AVSpeechSynthesizer()

    /// Gom PCM từ callback của AVSpeechSynthesizer (chạy trên luồng riêng của iOS).
    private final class Collector {
        private let lock = NSLock()
        private var out = [Int16]()
        private var cont: CheckedContinuation<[Int16], Never>?
        private var converter: AVAudioConverter?
        private let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!

        init(_ cont: CheckedContinuation<[Int16], Never>) { self.cont = cont }

        func finish() {
            lock.lock()
            let c = cont
            cont = nil
            let result = out
            lock.unlock()
            c?.resume(returning: result)
        }

        func add(_ buffer: AVAudioBuffer) {
            guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else { finish(); return }
            if converter == nil || converter?.inputFormat != pcm.format {
                converter = AVAudioConverter(from: pcm.format, to: target)
            }
            guard let conv = converter else { return }
            let cap = AVAudioFrameCount(Double(pcm.frameLength) * 16000 / pcm.format.sampleRate) + 64
            guard let dst = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: cap) else { return }
            var fed = false
            var err: NSError?
            conv.convert(to: dst, error: &err) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return pcm
            }
            guard let p = dst.int16ChannelData?[0], dst.frameLength > 0 else { return }
            lock.lock()
            if cont != nil, out.count < 16000 * 45 {
                out.append(contentsOf: UnsafeBufferPointer(start: p, count: Int(dst.frameLength)))
            }
            lock.unlock()
        }
    }

    /// Tối đa khoảng 45 giây tiếng nói.
    @MainActor func pcm(for text: String, language: String) async -> [Int16] {
        let utterance = AVSpeechUtterance(string: String(text.prefix(600)))
        utterance.voice = AVSpeechSynthesisVoice(language: language) ?? AVSpeechSynthesisVoice(language: "vi-VN")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        return await withCheckedContinuation { cont in
            let collector = Collector(cont)
            synth.write(utterance) { collector.add($0) }
            // Phòng khi iOS không gọi buffer kết thúc.
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { collector.finish() }
        }
    }
}
