import Foundation

struct Preferences: Codable, Equatable {
    var reuse = true
    var preventDuplicates = true
    var intelligent = true
    var preserveAudio = true
    var aspect = "Original"
    var resolution = 1080
    var variations = 3

    func dimensions(_ video: Video) -> (Int, Int) {
        let ratio: Double
        switch aspect {
        case "9:16": ratio = 9.0 / 16
        case "16:9": ratio = 16.0 / 9
        default: ratio = Double(video.width) / Double(video.height)
        }
        let short = Double(resolution)
        let width = max(short, short * ratio)
        let height = max(short, short / ratio)
        return (Int((width / 2).rounded()) * 2, Int((height / 2).rounded()) * 2)
    }
}

struct Moment {
    let quality: Double
    let motion: Double
    let fingerprint: [UInt8]
    init(_ frame: Frame) {
        quality = frame.quality
        motion = frame.motion
        var values = [UInt8]()
        for y in stride(from: 3, to: Frame.height, by: 6) {
            for x in stride(from: 4, to: Frame.width, by: 8) {
                values.append(frame.pixels[y * Frame.width + x])
            }
        }
        fingerprint = values
    }
}

struct Footage {
    static let rate = 12
    let video: Video
    let moments: [Moment]

    init(_ url: URL) throws {
        video = try Video(url)
        var samples = [Moment]()
        try video.scan(fps: String(Self.rate)) { samples.append(Moment($0)) }
        guard !samples.isEmpty else { throw StudioError("No usable frames in \(url.lastPathComponent).") }
        moments = samples
    }
}

struct Shot {
    let source: Int
    let start: Double
    let frames: Int
    let duration: Double
    let fingerprint: [UInt8]
    var end: Double { start + duration }

    func repeats(_ other: Shot) -> Bool {
        if source == other.source && start < other.end - 0.00001 && end > other.start + 0.00001 {
            return true
        }
        let difference = zip(fingerprint, other.fingerprint).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        return difference < fingerprint.count * 2
    }
}

struct Edit {
    let shots: [Shot]
    let url: URL
}

struct Planner {
    let timeline: Timeline
    let sources: [Footage]
    let options: Preferences

    func select(previous: [[Shot]]) throws -> [Shot] {
        guard timeline.count <= Timeline.maxShots, timeline.count > 0, !sources.isEmpty,
              sources.count <= 200, sources.reduce(0.0, { $0 + $1.video.duration }) <= 3600 else {
            throw StudioError("Use up to 200 clips, one hour of footage and 300 shots.")
        }
        var selected = [Shot]()
        var usage = [Int](repeating: 0, count: sources.count)
        let rate = Double(Footage.rate)
        for index in 0..<timeline.count {
            try Task.checkCancellation()
            let frames = timeline.boundaries[index+1] - timeline.boundaries[index]
            let duration = timeline.time(frames)
            let position = timeline.time(timeline.boundaries[index])
            let accent = zip(timeline.audio.onsets, timeline.audio.strengths)
                .filter { abs($0.0 - position) < 0.05 }.map { $0.1 }.max() ?? 0
            var best: (Double, Shot)?
            for (id, source) in sources.enumerated() {
                if !options.reuse && usage[id] > 0 { continue }
                let limit = source.video.duration - duration
                if limit < -0.00001 { continue }
                let moments = source.moments
                for offset in 0...min(moments.count-1, Int(max(0, limit) * rate)) {
                    if offset.isMultiple(of: 128) { try Task.checkCancellation() }
                    let start = Double(offset) / rate
                    let stop = min(moments.count, offset + max(1, Int(ceil(duration * rate))))
                    let segment = moments[offset..<stop]
                    let shot = Shot(source: id, start: start, frames: frames, duration: duration,
                                    fingerprint: moments[(offset + stop - 1)/2].fingerprint)
                    let detail = segment.reduce(0.0) { $0 + $1.quality } / Double(segment.count)
                    let motion = segment.dropFirst().reduce(0.0) { $0 + $1.motion } / Double(segment.count)
                    let movement = min(1, motion / 18) - max(0, motion - 32) / 45
                    let quality = options.intelligent ? detail + movement * (0.15 + accent * 0.15) : 0
                    let reused = previous.filter { $0[index].source == id }.count
                    let adjacent = selected.last?.source == id ? 3.0 : 0
                    let score = quality + Double.random(in: 0...0.18) - Double(usage[id]) * 0.12
                        - Double(reused) * 0.45 - adjacent
                    if let best, best.0 >= score { continue }
                    if options.preventDuplicates && selected.contains(where: shot.repeats) { continue }
                    best = (score, shot)
                }
            }
            guard let shot = best?.1 else {
                throw StudioError("Shot \(index + 1) needs \(String(format: "%.2f", duration)) s of fresh footage. Add more clips or adjust reuse and duplicate prevention.")
            }
            selected.append(shot)
            usage[shot.source] += 1
        }
        return selected
    }

    func plan() throws -> [[Shot]] {
        var plans = [[Shot]]()
        for _ in 0..<options.variations {
            var result: [Shot]?
            for _ in 0..<4 {
                let candidate = try select(previous: plans)
                if !plans.contains(where: { old in
                    zip(old, candidate).allSatisfy { $0.source == $1.source && abs($0.start - $1.start) < 0.001 }
                }) {
                    result = candidate
                    break
                }
            }
            guard let result else { throw StudioError("Add more footage to create distinct variations.") }
            plans.append(result)
        }
        return plans
    }
}

struct Renderer {
    let planner: Planner
    let destination: URL
    private let media = Media.shared
    private let fm = FileManager.default

    func render(forceSoftware: Bool = false, progress: (Int,Int) -> Void) throws -> [Edit] {
        let timeline = planner.timeline
        let options = planner.options
        let (width, height) = options.dimensions(timeline.video)
        let variants = try planner.plan()
        let useSound = options.preserveAudio && timeline.video.audio != nil
        let rate = timeline.video.rate
        guard width <= 8192, height <= 8192, width * height <= 33554432 else {
            throw StudioError("Choose a smaller export resolution.")
        }
        let step = Int((120000 / timeline.video.fps).rounded())
        let timestamps = "setts=pts=N*\(step):dts=N*\(step):duration=\(step)"
        let filter = "tpad=stop_mode=clone:stop_duration=0.05,fps=\(rate),scale=\(width):\(height):force_original_aspect_ratio=increase:force_divisible_by=2,crop=\(width):\(height),setsar=1,format=yuv420p"
        var edits = [Edit]()
        var hardware = !forceSoftware
        let total = timeline.count * variants.count
        for (variant, shots) in variants.enumerated() {
            let folder = destination.appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: folder) }
            let result = destination.appendingPathComponent("ReelSync - Variation \(variant + 1).mp4")
            var manifest = ""
            var index = 0
            while index < shots.count {
                try Task.checkCancellation()
                let shot = shots[index]
                let name = "part-\(index).mp4"
                let path = folder.appendingPathComponent(name).path
                let source = planner.sources[shot.source].video
                let input = Media.inputOptions + ["-ss",String(shot.start),"-i",source.url.path,"-map","0:V:0","-an",
                             "-vf",filter,"-frames:v",String(shot.frames),"-bf","0","-g","10000","-sc_threshold","0","-video_track_timescale","120000"]
                if hardware {
                    do {
                        _ = try media.run(input + ["-c:v","h264_videotoolbox","-b:v",options.resolution == 1080 ? "18M" : "45M",path])
                    } catch {
                        try Task.checkCancellation()
                        // All parts must use the same encoder and H.264 parameters.
                        hardware = false
                        manifest = ""
                        index = 0
                        continue
                    }
                }
                if !hardware {
                    _ = try media.run(input + ["-c:v","libx264","-preset","veryfast","-crf","17","-threads","4",path])
                }
                manifest += "file '\(name)'\nduration \(shot.duration)\n"
                progress(variant * timeline.count + index + 1, total)
                index += 1
            }
            let list = folder.appendingPathComponent("parts.txt")
            try manifest.write(to: list, atomically: true, encoding: .utf8)
            var join = ["-protocol_whitelist","file","-f","concat","-safe","1","-i",list.path]
            if useSound {
                let ref = timeline.video
                join += Media.inputOptions + ["-itsoffset",String(-ref.videoStart),"-i",ref.url.path,"-map","0:v:0","-map","1:a:0"]
                if ref.audio == "aac" && abs(ref.audioStart - ref.videoStart) < 0.001 {
                    join += ["-c:a","copy"]
                } else {
                    join += ["-c:a","aac","-b:a","256k"]
                }
            }
            join += ["-c:v","copy","-bsf:v",timestamps,"-video_track_timescale","120000","-t",String(timeline.duration),"-movflags","+faststart",result.path]
            _ = try media.run(join)
            let rendered = try Video(result)
            let packets = try media.run(["-select_streams","v:0","-show_entries","packet=flags","-of","csv=p=0"] + Media.inputOptions + ["-i",result.path], probe:true)
            let starts = String(decoding: packets, as: UTF8.self).split(separator:"\n").enumerated()
                .compactMap { $0.element.contains("K") ? $0.offset : nil }
            let keyframes = Set(starts)
            guard timeline.boundaries.dropLast().allSatisfy(keyframes.contains) else {
                throw StudioError("The export is missing a cut. Try a different source clip.")
            }
            guard rendered.width == width, rendered.height == height, rendered.frames == timeline.frames,
                  abs(rendered.duration - timeline.duration) < 0.001, (rendered.audio != nil) == useSound else {
                throw StudioError("Export verification failed for variation \(variant+1). Check the source clips and try again.")
            }
            edits.append(Edit(shots: shots, url: result))
        }
        return edits
    }
}
