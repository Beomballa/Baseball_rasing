import Foundation

/// 타구·포구·콜은 기존 녹음을 쓰고 보조음은 오디오 큐에서 한 번만 만든다.
enum GameSoundPCM {
    static let sampleRate = 22_050
    /// 같은 입력 없이도 항상 동일한 16비트 모노 WAV를 만든다. 경기 난수는 사용하지 않는다.
    static func confirmation() -> Data {
        let duration: Double = 0.10
        let count = Int(Double(sampleRate) * duration)
        var samples = Data()
        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            let p = Double(i) / Double(count)
            let wave = sin(t * 2 * Double.pi * (p < 0.5 ? 660 : 880)) * sin(p * Double.pi) * 0.3
            var value = Int16(max(-32767, min(32767, Int(wave * 16000)))).littleEndian
            withUnsafeBytes(of: &value) { samples.append(contentsOf: $0) }
        }
        return wav(samples)
    }

    static func data(for cue: GameSoundCue) -> Data? {
        switch cue {
        case .confirm: return confirmation()
        case .cleat, .fabric, .stands, .applause: return park(cue)
        default: return cue.recording?.data()
        }
    }

    // 번들 V110 44.1 kHz 모노 박수 중 짧은 구간만 사용한다. 홈런 환호 전체를 다시 틀지 않는다.
    private static func applauseSamples() -> [Int16] {
        guard let wave = GameRecording.crowd.data(), wave.count >= 44 + 4 * sampleRate * 2,
              wave.prefix(4) == Data("RIFF".utf8), wave[36..<40] == Data("data".utf8),
              wave[22] == 1, wave[24] == 0x44, wave[25] == 0xac, wave[34] == 16 else { return [] }
        return wave.dropFirst(44).prefix(4 * sampleRate * 2).withUnsafeBytes {
            Array($0.bindMemory(to: Int16.self))
        }
    }

    // 고정 노이즈를 주파수별로 나눠 스파이크의 흙 마찰, 옷깃과 타구를 따라가는 웅성임을 만든다.
    // 경기 난수나 디스크에 접근하지 않으며 박수의 어택은 콜 뒤로 비운다.
    private static func park(_ cue: GameSoundCue) -> Data {
        let seconds: Double
        switch cue {
        case .cleat: seconds = 0.235
        case .fabric: seconds = 0.18
        case .stands: seconds = 1.45
        default: seconds = 1.34
        }
        let crowd = cue == .applause ? applauseSamples() : []
        var state: UInt32 = 101
        var low = 0.0, mid = 0.0
        let count = Int(Double(sampleRate) * seconds)
        var pcm = [Int16]()
        pcm.reserveCapacity(count)
        var peak = 1
        for i in 0..<count {
            state = 1664525 &* state &+ 1013904223
            let noise = Double(state) / Double(UInt32.max) * 2 - 1
            let t = Double(i) / Double(sampleRate)
            let p = t / seconds
            mid += (noise - mid) * 0.46
            low += (mid - low) * 0.105
            let env = sin(.pi * p)
            let sample: Double
            switch cue {
            case .cleat:
                let thump = sin(2 * .pi * t * (142 - 172 * t)) * exp(-35 * t)
                sample = thump * 0.72 + (noise - mid) * env * (0.10 + abs(low) * 0.56)
            case .fabric:
                sample = (0.66 * mid - 0.2 * low) * env * env * (0.34 + abs(low))
            case .stands:
                sample = low * env * (0.4 + p) * (0.89 + 0.1 * sin(20 * t))
            default:
                let swell = max(0, min(1, (t - 0.32) * 1.55))
                let fade = max(0, min(1, (seconds - t) * 3.5))
                let source = i * 2
                let claps = source + 1 < crowd.count
                    ? (Double(crowd[source]) + Double(crowd[source + 1])) / 65536 : mid
                sample = claps * swell * fade
            }
            let value = Int(sample * 16000)
            peak = max(peak, abs(value))
            pcm.append(Int16(clamping: value))
        }
        for i in pcm.indices {
            pcm[i] = Int16(Int(pcm[i]) * 24000 / peak).littleEndian
        }
        return wav(pcm.withUnsafeBytes { Data($0) })
    }

    private static func wav(_ samples: Data) -> Data {
        // WAV 헤더의 길이와 샘플 값을 리틀엔디언 순서로 기록한다.
        var result = Data("RIFF".utf8)
        func word<T: FixedWidthInteger>(_ value: T) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { result.append(contentsOf: $0) }
        }
        word(UInt32(36 + samples.count))
        result.append(Data("WAVEfmt ".utf8))
        word(UInt32(16))
        word(UInt16(1))
        word(UInt16(1))
        word(UInt32(sampleRate))
        word(UInt32(sampleRate * 2))
        word(UInt16(2))
        word(UInt16(16))
        result.append(Data("data".utf8))
        word(UInt32(samples.count))
        result.append(samples)
        return result
    }
}
