import Foundation

@main struct Smoke {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let reference = root.appendingPathComponent("reference.mp4")
        let timeline = try Timeline.analyze(reference)
        let cuts = [0, 15, 30, 45, 60, 75, 90]
        try check(timeline.boundaries == cuts, "Unexpected reference cuts: \(timeline.boundaries)")
        let sources = try (1...4).map { try Footage(root.appendingPathComponent("source \($0).mp4")) }
        let options = Preferences()
        let planner = Planner(timeline: timeline, sources: sources, options: options)
        try validateInputs(root, reference, options)
        let renderer = Renderer(planner: planner, destination: root.appendingPathComponent("edits"))
        let results = try renderer.render(forceSoftware: true) { _, _ in }
        try check(results.count == 3, "Expected three variations")
        var sequences = Set<String>()
        for edit in results {
            let shots = edit.shots
            try check(shots.count == 6, "Missing shots")
            let sequence = shots.map { "\($0.source):\($0.start)" }.joined(separator: ",")
            try check(sequences.insert(sequence).inserted, "Repeated variation")
            for (index, shot) in shots.enumerated() {
                try check(!shots.prefix(index).contains(where: shot.repeats), "Repeated excerpt")
                if index > 0 { try check(shots[index-1].source != shot.source, "Adjacent source repeated") }
            }
            let video = try Video(edit.url)
            try check(video.frames == 90 && video.fps == 30 && video.width == 1920 && video.height == 1080,
                      "Unexpected output format")
            try check(video.audio == "aac" && abs(video.audioStart - video.videoStart) < 0.001, "Audio offset")
            try check(try audioPackets(edit.url) == audioPackets(reference), "Reference audio changed")
            _ = try Media.shared.run(["-xerror"] + Media.inputOptions + ["-i", edit.url.path, "-f", "null", "-"])
        }
        var silent = options
        silent.preserveAudio = false
        silent.variations = 1
        silent.aspect = "9:16"
        silent.resolution = 720
        let alternate = Planner(timeline: timeline, sources: sources, options: silent)
        let vertical = Renderer(planner: alternate, destination: root.appendingPathComponent("vertical"))
        let result = try vertical.render { _, _ in }
        let output = try Video(result[0].url)
        try check(output.audio == nil && output.width == 720 && output.height == 1280, "Silent portrait export failed")
        print("Passed: six shots, three distinct 1080p variations, unchanged AAC, and a silent portrait export.")
    }

    static func audioPackets(_ url: URL) throws -> Data {
        try Media.shared.run(["-select_streams", "a:0", "-show_packets", "-show_data_hash", "sha256",
                              "-show_entries", "packet=pts_time,data_hash", "-of", "csv=p=0"]
                             + Media.inputOptions + ["-i", url.path], probe: true)
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw StudioError(message) }
    }

    static func reject(_ label: String, _ operation: () throws -> Void) throws {
        do { try operation() } catch { return }
        throw StudioError("Accepted invalid input: \(label)")
    }

    static func validateInputs(_ root: URL, _ reference: URL, _ options: Preferences) throws {
        let path = root.appendingPathComponent("test.reelsync")
        let valid = Template(reference: reference, cuts: [0, 90], fps: 30, options: options)
        try JSONEncoder().encode(valid).write(to: path)
        try check(try Template.read(path).reference == reference, "Template failed to round-trip")
        let remote = Template(reference: URL(string: "https://example.invalid/movie.mp4")!, cuts: [0, 90], fps: 30, options: options)
        try JSONEncoder().encode(remote).write(to: path)
        try reject("remote template") { _ = try Template.read(path) }
        let invalid = Template(reference: reference, cuts: [0, 90, 40], fps: 30, options: options)
        try JSONEncoder().encode(invalid).write(to: path)
        try reject("unordered cuts") { _ = try Template.read(path) }
        try Data(repeating: 0, count: 65537).write(to: path)
        try reject("oversized template") { _ = try Template.read(path) }
        let fake = root.appendingPathComponent("playlist.mp4")
        try Data("#EXTM3U\n#EXTINF:1,\nreference.mp4\n".utf8).write(to: fake)
        try reject("disguised playlist") { _ = try Video(fake) }
        let link = root.appendingPathComponent("link.mp4")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: reference)
        try reject("symbolic link") { _ = try Video(link) }
    }
}
