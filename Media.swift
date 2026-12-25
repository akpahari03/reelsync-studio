import Foundation

final class Media {
    static let shared = Media()
    static let inputOptions = [
        "-protocol_whitelist", "file", "-format_whitelist", "mov,matroska,webm,avi,hevc,mpeg,mpegts",
        "-max_pixels", "33554432"
    ]
    private let lock = NSLock()
    private var running: Process?
    static let tools: (ffmpeg: String, ffprobe: String)? = {
        let fm = FileManager.default
        for prefix in ["/opt/homebrew/bin/", "/usr/local/bin/", "/opt/local/bin/"] {
            for suffix in ["", "7"] {
                let ffmpeg = prefix + "ffmpeg" + suffix
                let ffprobe = prefix + "ffprobe" + suffix
                if fm.isExecutableFile(atPath: ffmpeg) && fm.isExecutableFile(atPath: ffprobe) {
                    return (ffmpeg, ffprobe)
                }
            }
        }
        return nil
    }()

    func stop() {
        lock.withLock {
            if let running, running.isRunning { running.terminate() }
        }
    }

    func run(_ args: [String], probe: Bool = false, consume: ((FileHandle) throws -> Void)? = nil) throws -> Data {
        try Task.checkCancellation()
        guard let tools = Self.tools else { throw StudioError("ReelSync needs FFmpeg and FFprobe. See the setup instructions in README.md.") }
        let pipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: probe ? tools.ffprobe : tools.ffmpeg)
        process.arguments = (probe ? ["-v","error"] : ["-nostdin","-loglevel","error","-y"])
            + ["-max_alloc", "536870912"] + args
        process.standardOutput = pipe
        let log = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        guard FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw StudioError("Could not create a temporary log.")
        }
        let error = try FileHandle(forWritingTo: log)
        defer {
            try? error.close()
            try? FileManager.default.removeItem(at: log)
        }
        process.standardError = error
        try lock.withLock {
            try Task.checkCancellation()
            try process.run()
            running = process
        }
        defer { lock.withLock { running = nil } }
        var result = Data()
        do {
            if let consume { try consume(pipe.fileHandleForReading) }
            else {
                while let chunk = try pipe.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
                    try Task.checkCancellation()
                    guard result.count + chunk.count <= 64 * 1024 * 1024 else {
                        throw StudioError("The media analysis exceeded its size limit.")
                    }
                    result.append(chunk)
                }
            }
        } catch {
            if process.isRunning { process.terminate() }
            try? pipe.fileHandleForReading.close()
            process.waitUntilExit()
            throw error
        }
        process.waitUntilExit()
        try Task.checkCancellation()
        guard process.terminationStatus == 0 else {
            let reader = try FileHandle(forReadingFrom: log)
            defer { try? reader.close() }
            let details = String(decoding: try reader.read(upToCount: 4096) ?? Data(), as: UTF8.self)
            throw StudioError(details.isEmpty ? "Video processing failed." : String(details.suffix(480)))
        }
        return result
    }
}

struct Video {
    let url: URL
    let width: Int
    let height: Int
    let duration: Double
    let rate: String
    let fps: Double
    let audio: String?
    let frames: Int?
    let audioStart: Double
    let audioDuration: Double
    let videoStart: Double

    init(_ url: URL) throws {
        try LocalFiles.video(url)
        self.url = url
        let data = try Media.shared.run(["-show_streams","-show_format","-of","json"] + Media.inputOptions + ["-i",url.path],probe: true)
        guard let info = try JSONSerialization.jsonObject(with: data) as? [String:Any],
              let streams = info["streams"] as? [[String:Any]],
              let video = streams.first(where: { $0["codec_type"] as? String == "video" && ($0["disposition"] as? [String:Int])?["attached_pic"] != 1 }),
              let w = video["width"] as? Int, let h = video["height"] as? Int, w > 0, h > 0 else {
            throw StudioError("No readable video in \(url.lastPathComponent).")
        }
        guard w <= 8192, h <= 8192, w * h <= 33554432, max(w,h) <= min(w,h) * 4 else {
            throw StudioError("Unsupported video dimensions in \(url.lastPathComponent).")
        }
        let sound = streams.first(where: { $0["codec_type"] as? String == "audio" })
        audio = sound?["codec_name"] as? String
        videoStart = Double(video["start_time"] as? String ?? "") ?? 0
        audioStart = Double(sound?["start_time"] as? String ?? "") ?? 0
        audioDuration = Double(sound?["duration"] as? String ?? "") ?? 0
        let rotation = (video["side_data_list"] as? [[String:Any]])?.first?["rotation"] as? Int ?? 0
        let turned = abs(rotation) % 180 == 90
        width = turned ? h : w
        height = turned ? w : h
        let format = info["format"] as? [String:Any]
        duration = Double(video["duration"] as? String ?? "") ?? Double(format?["duration"] as? String ?? "") ?? 0
        frames = Int(video["nb_frames"] as? String ?? "")
        let rate = video["avg_frame_rate"] as? String ?? ""
        let values = rate.split(separator:"/").compactMap { Double($0) }
        let raw = values.count == 2 && values[1] > 0 ? values[0] / values[1] : 0
        fps = (1...120).contains(raw) ? raw : 30
        self.rate = fps == raw ? rate : "30"
        guard duration.isFinite, duration > 0, duration <= 1800,
              videoStart.isFinite, audioStart.isFinite, abs(videoStart) <= 86400, abs(audioStart) <= 86400 else {
            throw StudioError("Choose a video up to 30 minutes long with valid timestamps.")
        }
    }

    func scan(fps: String, visit: @escaping (Frame) throws -> Void) throws {
        var previous: Frame?
        let size = Frame.width * Frame.height
        let frameBytes = size * 3 / 2
        let filter = "fps=\(fps),scale=\(Frame.width):\(Frame.height):flags=area,format=yuv420p"
        let limit = Int(ceil(duration * (fps == rate ? self.fps : Double(Footage.rate)))) + 2
        _ = try Media.shared.run(Media.inputOptions + ["-i",url.path,"-map","0:V:0","-vf",filter,"-threads","1","-f","rawvideo","pipe:1"]) { handle in
            var pending = Data()
            var count = 0
            while let data = try handle.read(upToCount: 65536), !data.isEmpty {
                try Task.checkCancellation()
                pending.append(data)
                while pending.count >= frameBytes {
                    count += 1
                    guard count <= limit else { throw StudioError("Too many frames in \(url.lastPathComponent).") }
                    let frame = Frame(Array(pending.prefix(frameBytes)), previous: previous)
                    try visit(frame)
                    previous = frame
                    pending.removeFirst(frameBytes)
                }
            }
        }
    }

    func thumbnail() throws -> Data {
        try Media.shared.run(Media.inputOptions + ["-ss",String(min(0.35,duration/2)),"-i",url.path,"-map","0:V:0","-frames:v","1",
                              "-vf","scale=320:-2","-f","image2pipe","-vcodec","mjpeg","pipe:1"])
    }
}
