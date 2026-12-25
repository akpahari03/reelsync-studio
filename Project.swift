import Foundation

struct ProjectMedia: Codable, Equatable {
    let id: UUID
    var path: String
    let name: String
    let duration: Double?

    init(_ video: Video, id: UUID, name: String? = nil) {
        self.id = id
        path = video.url.path
        self.name = name ?? video.url.lastPathComponent
        duration = video.duration
    }

    init(legacy url: URL) {
        id = UUID()
        path = url.path
        name = url.lastPathComponent
        duration = nil
    }

    var url: URL { URL(fileURLWithPath: path) }
}

struct Project: Codable, Equatable {
    let version: Int
    var reference: ProjectMedia
    var clips: [ProjectMedia]
    let cuts: [Int]
    let fps: Double
    let options: Preferences
    let variations: [[Shot]]
    let selected: Int
    let position: Double

    init(reference: ProjectMedia, clips: [ProjectMedia], cuts: [Int], fps: Double, options: Preferences,
         variations: [[Shot]], selected: Int, position: Double) {
        version = 2
        self.reference = reference
        self.clips = clips
        self.cuts = cuts
        self.fps = fps
        self.options = options
        self.variations = variations
        self.selected = selected
        self.position = position
    }

    private static let limit = 2 * 1024 * 1024
    private static let manifest = "project.json"
    private var items: [ProjectMedia] { [reference] + clips }

    private mutating func updateMedia(_ transform: (ProjectMedia) throws -> ProjectMedia) rethrows {
        reference = try transform(reference)
        clips = try clips.map(transform)
    }

    func validate() throws {
        let invalid = StudioError("This project has invalid media, settings or shot timing.")
        guard version == 2, clips.count <= 200, Set(items.map(\.id)).count == items.count,
              Set(items.map(\.path)).count == items.count,
              items.allSatisfy({ $0.path.hasPrefix("/") && !$0.path.utf8.contains(0) &&
                  LocalFiles.extensions.contains($0.url.pathExtension.lowercased()) &&
                  !$0.name.isEmpty && $0.name.count <= 255 &&
                  ($0.duration == nil || (0...1800).contains($0.duration!)) }),
              cuts.count >= 2, cuts.count <= Timeline.maxShots + 1, cuts.first == 0,
              zip(cuts, cuts.dropFirst()).allSatisfy({ $0 < $1 }), cuts.last! <= 36000,
              (1...120).contains(fps), [720, 1080, 2160].contains(options.resolution),
              ["Original", "9:16", "16:9"].contains(options.aspect), (1...5).contains(options.variations),
              variations.isEmpty || variations.count == options.variations,
              (0...variations.count).contains(selected), (0...Double(cuts.last!) / fps + 0.001).contains(position) else {
            throw invalid
        }
        let byID = Dictionary(uniqueKeysWithValues: clips.map { ($0.id, $0) })
        for variation in variations {
            guard variation.count == cuts.count - 1 else { throw invalid }
            for (index, shot) in variation.enumerated() {
                guard let clip = byID[shot.source], let length = clip.duration,
                      shot.frames == cuts[index + 1] - cuts[index],
                      abs(shot.duration - Double(shot.frames) / fps) < 0.00001,
                      shot.start >= 0, shot.speed > 0, shot.speed <= 1, shot.end <= length + 0.001,
                      shot.fingerprint.count == 108 else { throw invalid }
            }
        }
    }

    static func read(_ url: URL) throws -> Project {
        guard url.pathExtension.lowercased() == "reelsync" else { throw StudioError("Choose a .reelsync project.") }
        let portable = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        try LocalFiles.validate(url, directory: portable)
        let fileURL = portable ? url.appendingPathComponent(manifest) : url
        try LocalFiles.validate(fileURL)
        let file = try FileHandle(forReadingFrom: fileURL)
        defer { try? file.close() }
        let data = try file.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw StudioError("This project is too large.") }
        struct Header: Decodable { let version: Int? }
        let decoder = JSONDecoder()
        guard try decoder.decode(Header.self, from: data).version != nil else {
            guard !portable else { throw StudioError("Invalid portable project.") }
            let legacy = try Template.read(url)
            return Project(reference: ProjectMedia(legacy: legacy.reference), clips: [], cuts: legacy.cuts,
                           fps: legacy.fps, options: legacy.options, variations: [], selected: 0, position: 0)
        }
        var project = try decoder.decode(Project.self, from: data)
        if portable {
            let media = url.appendingPathComponent("Media", isDirectory: true)
            try LocalFiles.validate(media, directory: true)
            try project.updateMedia { item in
                let parts = item.path.split(separator: "/", omittingEmptySubsequences: false)
                guard parts.count == 2, parts[0] == "Media",
                      parts[1].hasPrefix(item.id.uuidString + "."),
                      LocalFiles.extensions.contains((String(parts[1]) as NSString).pathExtension.lowercased()) else {
                    throw StudioError("Invalid media path in portable project.")
                }
                var resolved = item
                resolved.path = media.appendingPathComponent(String(parts[1])).path
                return resolved
            }
        }
        try project.validate()
        return project
    }

    var missing: [ProjectMedia] {
        items.filter { !FileManager.default.fileExists(atPath: $0.path) }
    }

    mutating func relink(_ id: UUID, to url: URL) throws {
        try LocalFiles.video(url)
        updateMedia { item in
            guard item.id == id else { return item }
            var replacement = item
            replacement.path = url.path
            return replacement
        }
        try validate()
    }

    func save(to url: URL, portable: Bool = false) throws {
        try validate()
        let fm = FileManager.default
        let encoder = JSONEncoder()
        if !portable {
            let data = try encoder.encode(self)
            guard data.count <= Self.limit else { throw StudioError("This project is too large.") }
            try data.write(to: url, options: .atomic)
            return
        }
        let staging = url.deletingLastPathComponent().appendingPathComponent(".reelsync-" + UUID().uuidString)
        let media = staging.appendingPathComponent("Media")
        try fm.createDirectory(at: media, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        var copy = self
        try copy.updateMedia { item in
            try Task.checkCancellation()
            try LocalFiles.video(item.url)
            let name = item.id.uuidString + "." + item.url.pathExtension.lowercased()
            try fm.copyItem(at: item.url, to: media.appendingPathComponent(name))
            var local = item
            local.path = "Media/" + name
            return local
        }
        try encoder.encode(copy).write(to: staging.appendingPathComponent(Self.manifest), options: .atomic)
        try Task.checkCancellation()
        try fm.moveItem(at: staging, to: url)
    }
}
