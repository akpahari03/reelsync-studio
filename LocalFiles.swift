import Foundation

enum LocalFiles {
    static let extensions: Set<String> = [
        "mov", "mp4", "m4v", "mkv", "avi", "webm", "hevc", "mts", "m2ts", "mpg", "mpeg"
    ]

    static func validate(_ url: URL, directory: Bool = false) throws {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              url.path.hasPrefix("/"), !url.path.utf8.contains(0),
              url.query == nil, url.fragment == nil else {
            throw StudioError("Choose a local file on this Mac.")
        }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true, directory ? values.isDirectory == true : values.isRegularFile == true else {
            throw StudioError("Choose a regular local file or folder.")
        }
    }

    static func video(_ url: URL) throws {
        try validate(url)
        guard extensions.contains(url.pathExtension.lowercased()) else {
            throw StudioError("Unsupported video type: \(url.lastPathComponent)")
        }
    }
}

struct Template: Codable {
    let reference: URL
    let cuts: [Int]
    let fps: Double
    let options: Preferences

    static func read(_ url: URL) throws -> Template {
        try LocalFiles.validate(url)
        guard url.pathExtension.lowercased() == "reelsync" else {
            throw StudioError("Choose a .reelsync template.")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = 64 * 1024
        let data = try file.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw StudioError("This template is too large.") }
        let template = try JSONDecoder().decode(Template.self, from: data)
        try LocalFiles.video(template.reference)
        guard template.cuts.count >= 2, template.cuts.count <= Timeline.maxShots + 1,
              template.cuts.first == 0, zip(template.cuts, template.cuts.dropFirst()).allSatisfy({ $0 < $1 }),
              (1...120).contains(template.fps), [720, 1080, 2160].contains(template.options.resolution),
              ["Original", "9:16", "16:9"].contains(template.options.aspect),
              (1...5).contains(template.options.variations) else {
            throw StudioError("This template contains invalid cuts or preferences.")
        }
        return template
    }
}
