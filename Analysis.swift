import Foundation
import Accelerate

struct StudioError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Frame {
    let pixels: [UInt8]
    let color: [UInt8]
    let quality: Double
    let motion: Double
    static let width = 96
    static let height = 54

    init(_ bytes: [UInt8], previous: Frame?) {
        let columns = Self.width
        let rows = Self.height
        let pixels = Array(bytes.prefix(columns * rows))
        let color = Array(bytes.dropFirst(columns * rows))
        var brightness = 0, edges = 0, clipped = 0, change = 0
        for row in 0..<rows {
            for column in 0..<columns {
                let i = row * columns + column
                let value = Int(pixels[i])
                brightness += value
                if value <= 19 || value >= 232 { clipped += 1 }
                if column > 0 { edges += abs(value - Int(pixels[i - 1])) }
                if row > 0 { edges += abs(value - Int(pixels[i - columns])) }
                if let previous { change += abs(value - Int(previous.pixels[i])) }
            }
        }
        self.pixels = pixels
        self.color = color
        let count = Double(pixels.count)
        let exposure = 1 - abs(Double(brightness) / count - 120) / 120
        let detail = min(1, Double(edges) / count / 48)
        motion = Double(change) / count
        quality = 0.46 * detail + 0.38 * exposure + 0.16 * (1 - Double(clipped) / count)
    }

    func distance(to previous: Frame) -> Double {
        var colorShift = 0
        for i in color.indices { colorShift += abs(Int(color[i]) - Int(previous.color[i])) }
        return motion + Double(colorShift) / Double(color.count)
    }
}

struct AudioMap {
    var bpm: Double?
    var waveform = [Double]()
    var beats = [Double]()
    var onsets = [Double]()
    var strengths = [Double]()
    static func read(_ video: Video) throws -> AudioMap {
        var result = AudioMap()
        guard video.audio != nil else { return result }
        let data = try Media.shared.run(Media.inputOptions + ["-i",video.url.path,"-map","0:a:0","-t",String(video.duration),
                                         "-ac","1","-ar","48000","-f","f32le","pipe:1"])
        let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        guard samples.allSatisfy({ $0.isFinite && abs($0) < 1000 }) else { throw StudioError("Invalid audio samples.") }
        try result.analyze(samples)
        return result
    }

    // Positive spectral flux measured every 5 ms over overlapping 20 ms windows.
    mutating func analyze(_ samples: [Float]) throws {
        let hop = 240
        let size = 1024
        guard samples.count >= size, let fft = vDSP_DFT_zop_CreateSetup(nil, 1024, .FORWARD) else { return }
        defer { vDSP_DFT_DestroySetup(fft) }
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        let zeros = [Float](repeating: 0, count: size)
        var real = zeros, imaginary = zeros, previous = zeros
        var flux = [Double]()
        for start in stride(from: 0, through: samples.count - size, by: hop) {
            try Task.checkCancellation()
            let input = vDSP.multiply(Array(samples[start..<(start + size)]), window)
            vDSP_DFT_Execute(fft, input, zeros, &real, &imaginary)
            var rise = 0.0
            for bin in 1..<400 {
                let power = sqrt(real[bin] * real[bin] + imaginary[bin] * imaginary[bin])
                rise += Double(max(0, power - previous[bin]))
                previous[bin] = power
            }
            flux.append(rise)
            waveform.append(Double(vDSP.maximumMagnitude(input)))
        }
        guard flux.count >= 3, let peak = flux.max(), peak > 0.001 else { return }
        let maxVolume = max(waveform.max() ?? 0, 0.0001)
        waveform = waveform.map { $0 / maxVolume }
        var pulses = [Double](repeating: 0, count: flux.count)
        for i in 1..<(flux.count - 1) {
            guard flux[i] > peak * 0.035, flux[i] > flux[i - 1], flux[i] >= flux[i + 1] else { continue }
            let local = flux[max(0, i-7)...min(i+7, flux.count-1)]
            guard flux[i] == local.max(), flux[i] > 1.6 * local.reduce(0,+) / Double(local.count) else { continue }
            onsets.append(Double(i) * 0.005 + 0.010)
            strengths.append(flux[i] / peak)
            pulses[i] = sqrt(flux[i] / peak)
        }
        guard onsets.count >= 4 else { return }
        var best = 0.0
        var lag = 0
        for period in 65...180 where period < pulses.count {
            try Task.checkCancellation()
            var correlation = 0.0
            for i in period..<pulses.count where pulses[i] > 0 {
                let neighborhood = pulses[max(0,i-period-2)...min(pulses.count-1,i-period+2)]
                correlation += pulses[i] * (neighborhood.max() ?? 0)
            }
            let score = correlation * (1 - 0.002 * abs(Double(period) - 108))
            if score > best { best = score; lag = period }
        }
        guard lag > 0, best > 1 else { return }
        // Refine the period and phase against all onsets, avoiding drift from a rounded FFT hop.
        var bestFit = 0.0
        var interval = 0.0, phase = 0.0
        for period in (lag * 5 - 10)...(lag * 5 + 10) {
            var bins = [Double](repeating: 0, count: period)
            for (time, strength) in zip(onsets, strengths) {
                let index = Int((time * 1000).rounded()) % period
                for d in -25...25 {
                    bins[(index + d + period) % period] += strength * (1 - Double(abs(d)) / 26)
                }
            }
            if let maximum = bins.max(), maximum > bestFit {
                bestFit = maximum
                interval = Double(period) / 1000
                phase = Double(bins.firstIndex(of: maximum)!) / 1000
            }
        }
        guard interval > 0, bestFit >= 1.5 else { return }
        var chosen = [Int: Int]()
        for (index, time) in onsets.enumerated() {
            let cycle = Int(((time - phase) / interval).rounded())
            let distance = abs(time - phase - Double(cycle) * interval)
            guard distance < 0.035 else { continue }
            if let old = chosen[cycle], strengths[old] >= strengths[index] { continue }
            chosen[cycle] = index
        }
        beats = chosen.values.sorted().map { onsets[$0] }
        if beats.count >= 3 { bpm = 60 / interval }
    }
}

struct Timeline {
    static let maxShots = 300
    let video: Video
    let audio: AudioMap
    let boundaries: [Int]
    var count: Int { boundaries.count - 1 }
    var frames: Int { boundaries.last ?? 0 }
    var duration: Double { time(frames) }
    func time(_ frame: Int) -> Double { Double(frame) / video.fps }

    static func analyze(_ url: URL, sensitivity: Double = 1) throws -> Timeline {
        let video = try Video(url)
        guard video.duration <= 300 else { throw StudioError("Choose a reference up to five minutes long.") }
        let sound = try AudioMap.read(video)
        var previous: Frame?
        var differences = [Double]()
        try video.scan(fps: video.rate) { current in
            differences.append(previous.map { current.distance(to: $0) } ?? 0)
            previous = current
        }
        let end = differences.count
        guard end > 0 else { throw StudioError("Reference is too short.") }
        var cuts = [0]
        var onset = 0
        for i in 1..<differences.count {
            let value = differences[i]
            let neighbors = differences[max(0,i-3)...min(i+3,differences.count-1)]
            let baseline = neighbors.sorted()[neighbors.count/2]
            let at = i
            let time = Double(at) / video.fps
            while onset < sound.onsets.count && sound.onsets[onset] <= time - 0.045 { onset += 1 }
            let aligned = onset < sound.onsets.count && sound.onsets[onset] < time + 0.045
            let threshold = max(34, baseline * 1.9 + 5) * sensitivity * (aligned ? 0.88 : 1)
            if value >= threshold && value == neighbors.max() && at > cuts.last! && at < end {
                cuts.append(at)
                guard cuts.count <= maxShots else { throw StudioError("This reference has more than 300 shots.") }
            }
        }
        cuts.append(end)
        return Timeline(video: video, audio: sound, boundaries: cuts)
    }
}
