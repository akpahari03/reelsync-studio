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
    let id: UUID
    static let rate = 12
    let video: Video
    let moments: [Moment]

    init(_ url: URL, id: UUID = UUID()) throws {
        self.id = id
        video = try Video(url)
        var samples = [Moment]()
        try video.scan(fps: String(Self.rate)) { samples.append(Moment($0)) }
        guard !samples.isEmpty else { throw StudioError("No usable frames in \(url.lastPathComponent).") }
        moments = samples
    }
}

struct Shot: Codable, Equatable {
    let source: UUID
    var start: Double
    let frames: Int
    let duration: Double
    var fingerprint: [UInt8]
    var speed = 1.0
    var locked = false
    var allowRepeat = false
    var end: Double { start + duration * speed }

    func repeats(_ other: Shot) -> Bool {
        if source == other.source && start < other.end - 0.00001 && end > other.start + 0.00001 {
            return true
        }
        guard !fingerprint.isEmpty, fingerprint.count == other.fingerprint.count else { return false }
        let difference = zip(fingerprint, other.fingerprint).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        return difference < fingerprint.count * 2
    }
}

struct Edit {
    var shots: [Shot]
    let url: URL
}

struct Renderer {
    let planner: Planner
    let destination: URL
    private let media = Media.shared
    private let fm = FileManager.default

    func render(plans: [[Shot]]? = nil, reusing previous: [Edit] = [], forceSoftware: Bool = false,
                progress: (Int,Int) -> Void) throws -> [Edit] {
        let timeline = planner.timeline
        let options = planner.options
        let (width, height) = options.dimensions(timeline.video)
        let variants = try plans ?? planner.plan()
        let sources = Dictionary(uniqueKeysWithValues: planner.sources.map { ($0.id, $0.video) })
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
            try Task.checkCancellation()
            let folder = destination.appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: folder) }
            let result = destination.appendingPathComponent("ReelSync - Variation \(variant + 1).mp4")
            if previous.indices.contains(variant), previous[variant].shots == shots {
                try fm.linkItem(at: previous[variant].url, to: result)
                edits.append(Edit(shots: shots, url: result))
                progress((variant + 1) * timeline.count, total)
                continue
            }
            var manifest = ""
            var index = 0
            while index < shots.count {
                try Task.checkCancellation()
                let shot = shots[index]
                let name = "part-\(index).mp4"
                let path = folder.appendingPathComponent(name).path
                guard let source = sources[shot.source], shot.frames > 0, shot.start >= 0,
                      shot.speed > 0, shot.speed <= 1, shot.end <= source.duration + 0.001 else {
                    throw StudioError("A source clip is missing or too short for shot \(index + 1).")
                }
                let timing = shot.speed == 1 ? "" : "setpts=(PTS-STARTPTS)/\(shot.speed),"
                let videoFilter = timing + filter
                let input = Media.inputOptions + ["-ss",String(shot.start),"-i",source.url.path,"-map","0:V:0","-an",
                             "-vf",videoFilter,"-frames:v",String(shot.frames),"-bf","0","-g","10000","-sc_threshold","0","-video_track_timescale","120000"]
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
