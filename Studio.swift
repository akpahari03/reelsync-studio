import SwiftUI
import AVKit
import UniformTypeIdentifiers

struct Clip: Identifiable {
    let video: Video
    let thumbnail: NSImage?
    var id: URL { video.url }

    init(_ video: Video) {
        self.video = video
        thumbnail = (try? video.thumbnail()).flatMap { NSImage(data: $0) }
    }
}

@MainActor final class Studio: ObservableObject {
    @Published var options = Preferences() {
        didSet { if oldValue != options { resetEdits() } }
    }
    @Published var reference: Clip?
    @Published var clips = [Clip]()
    @Published var timeline: Timeline?
    @Published var edits = [Edit]()
    @Published var selected = 0
    @Published var progress = 0.0
    @Published var status = ""
    @Published var error: String?
    @Published var player: AVPlayer?
    @Published var position = 0.0
    @Published var playing = false
    @Published var muted = false
    private var task: Task<Void,Never>?
    private var observer: Any?
    private var folder: URL?
    private var cache = [URL:Footage]()
    private let files = FileManager.default
    var busy: Bool { task != nil }
    var ready: Bool { !busy && timeline != nil && !clips.isEmpty }

    private func background<T>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let worker = Task.detached(operation:work)
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
            Media.shared.stop()
        }
    }

    private func run(_ label: String, work: @escaping () async throws -> Void) {
        guard !busy else { return }
        player?.pause()
        status = label
        progress = 0
        task = Task {
            defer { task = nil; status = ""; progress = 0 }
            do { try await work() }
            catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func cancel() {
        task?.cancel()
    }

    func preview(_ index: Int) {
        guard (0...edits.count).contains(index) else { return }
        if let observer { player?.removeTimeObserver(observer) }
        player?.pause()
        selected = index
        position = 0
        playing = false
        guard let url = index == 0 ? reference?.id : edits[index-1].url else { player = nil; return }
        let next = AVPlayer(url: url)
        next.isMuted = muted
        player = next
        observer = next.addPeriodicTimeObserver(forInterval: CMTime(value: 1,timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, time.seconds.isFinite else { return }
                self.position = time.seconds
                self.playing = self.player?.timeControlStatus == .playing
            }
        }
    }

    func seek(_ seconds: Double) {
        position = seconds
        let at = CMTime(seconds: seconds, preferredTimescale: 60000)
        player?.seek(to: at, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func togglePlayback() {
        if playing { player?.pause() }
        else {
            if position >= (timeline?.duration ?? 0) - 0.04 { seek(0) }
            player?.play()
        }
        playing.toggle()
    }

    func resetEdits() {
        if selected != 0 { preview(0) }
        edits = []
        if let folder { try? files.removeItem(at: folder) }
        folder = nil
    }

    func newProject() {
        guard !busy else { return }
        reference = nil
        timeline = nil
        clips = []
        cache = [:]
        resetEdits()
        preview(0)
        options = Preferences()
    }

    func chooseReference() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose a reference video"
        panel.allowedContentTypes = [.movie, .video, .mpeg4Movie, .quickTimeMovie, .init(filenameExtension:"mkv") ?? .data]
        panel.directoryURL = files.urls(for: .downloadsDirectory,in: .userDomainMask).first
        if panel.runModal() == .OK, let url = panel.url { loadReference(url) }
    }

    func loadReference(_ url: URL, template: Template? = nil) {
        run("Analyzing cuts and audio") {
            let (result, clip) = try await self.background {
                let result = try Timeline.analyze(url)
                return (result, Clip(result.video))
            }
            try Task.checkCancellation()
            if let template {
                guard template.cuts.last == result.frames, abs(template.fps - result.video.fps) < 0.001 else {
                    throw StudioError("This template doesn’t match the reference video.")
                }
                self.options = template.options
            }
            self.resetEdits()
            self.reference = clip
            self.timeline = Timeline(video:result.video, audio:result.audio, boundaries:template?.cuts ?? result.boundaries)
            self.clips.removeAll { $0.id == url }
            self.preview(0)
        }
    }

    func chooseClips() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose videos or a folder"
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add footage"
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func add(_ urls: [URL]) {
        let existing = Set(clips.map(\.id) + [reference?.id].compactMap { $0 })
        run("Importing footage") {
            let urls = try await self.background {
                let files = FileManager.default
                var found = [URL]()
                for url in urls {
                    if url.hasDirectoryPath {
                        try LocalFiles.validate(url, directory: true)
                        let children = try files.contentsOfDirectory(at:url,includingPropertiesForKeys:nil,options:[.skipsHiddenFiles])
                        found += children.filter { LocalFiles.extensions.contains($0.pathExtension.lowercased()) }
                    } else { found.append(url) }
                    guard found.count <= 200 else { throw StudioError("Select up to 200 clips at a time.") }
                }
                var seen = existing
                return found.map(\.standardizedFileURL).filter { seen.insert($0).inserted }.sorted {
                    $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
                }
            }
            guard !urls.isEmpty else { throw StudioError("Choose new video files or a folder containing videos.") }
            guard self.clips.count + urls.count <= 200 else { throw StudioError("Use up to 200 clips per project.") }
            var failed = [String]()
            for (index,url) in urls.enumerated() {
                try Task.checkCancellation()
                self.status = "Importing \(index+1) of \(urls.count)"
                do {
                    let clip = try await self.background { try Clip(Video(url)) }
                    try Task.checkCancellation()
                    guard self.clips.reduce(clip.video.duration, { $0 + $1.video.duration }) <= 3600 else {
                        throw StudioError("Use up to one hour of source footage per project.")
                    }
                    self.resetEdits()
                    self.clips.append(clip)
                } catch { failed.append(url.lastPathComponent) }
                self.progress = Double(index+1)/Double(urls.count)
            }
            if !failed.isEmpty { throw StudioError("Unable to import \(failed.joined(separator: ", ")).") }
        }
    }

    func remove(_ url: URL) {
        resetEdits()
        clips.removeAll { $0.id == url }
        cache[url] = nil
    }

    func changeCuts(_ cuts: [Int]) {
        guard let timeline else { return }
        resetEdits()
        self.timeline = Timeline(video:timeline.video,audio:timeline.audio,boundaries:cuts)
    }

    func generate() {
        guard let timeline, ready else { return }
        let options = self.options
        let clips = self.clips
        run("Analyzing footage") {
            var sources = [Footage]()
            for (index,clip) in clips.enumerated() {
                try Task.checkCancellation()
                self.status = "Analyzing clip \(index + 1) of \(clips.count)"
                if let footage = self.cache[clip.id] { sources.append(footage) }
                else {
                    let footage = try await self.background { try Footage(clip.id) }
                    self.cache[clip.id] = footage
                    sources.append(footage)
                }
                self.progress = 0.25 * Double(index+1) / Double(clips.count)
            }
            try Task.checkCancellation()
            let directory = self.files.temporaryDirectory.appendingPathComponent("ReelSync-" + UUID().uuidString)
            let renderer = Renderer(planner:Planner(timeline:timeline,sources:sources,options:options),destination:directory)
            self.status = "Selecting footage"
            do {
                let result = try await self.background {
                    try renderer.render { n,total in
                        Task { @MainActor in
                            self.status = "Rendering variation \((n-1)/timeline.count + 1) of \(options.variations)"
                            self.progress = 0.25 + 0.75 * Double(n) / Double(total)
                        }
                    }
                }
                try Task.checkCancellation()
                self.resetEdits()
                self.folder = directory
                self.edits = result
                self.preview(1)
            } catch {
                try? self.files.removeItem(at:directory)
                throw error
            }
        }
    }

    func export(all: Bool) {
        guard !busy, !edits.isEmpty else { return }
        let name = reference?.id.deletingPathExtension().lastPathComponent ?? "ReelSync"
        do {
            let destination: URL
            if all {
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.canCreateDirectories = true
                panel.prompt = "Export All"
                guard panel.runModal() == .OK, let base = panel.url else { return }
                var folder = base.appendingPathComponent(name + " - Variations")
                var number = 2
                while files.fileExists(atPath:folder.path) {
                    folder = base.appendingPathComponent(name + " - Variations " + String(number))
                    number += 1
                }
                try files.createDirectory(at:folder,withIntermediateDirectories:false)
                do {
                    for edit in edits {
                        try files.copyItem(at:edit.url,to:folder.appendingPathComponent(edit.url.lastPathComponent))
                    }
                } catch {
                    try? files.removeItem(at:folder)
                    throw error
                }
                destination = folder
            } else {
                guard selected > 0 else { return }
                let panel = NSSavePanel()
                panel.canCreateDirectories = true
                panel.nameFieldStringValue = name + " - Variation \(selected).mp4"
                panel.allowedContentTypes = [.mpeg4Movie]
                guard panel.runModal() == .OK, let url = panel.url else { return }
                try checkDestination(url)
                destination = url
                let temporary = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
                defer { try? files.removeItem(at:temporary) }
                try files.copyItem(at:edits[selected-1].url,to:temporary)
                if files.fileExists(atPath:url.path) { _ = try files.replaceItemAt(url,withItemAt:temporary) }
                else { try files.moveItem(at:temporary,to:url) }
            }
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        } catch { self.error = error.localizedDescription }
    }

    private func checkDestination(_ url: URL) throws {
        let inputs = clips.map(\.id) + [reference?.id].compactMap { $0 }
        let path = url.resolvingSymlinksInPath().standardizedFileURL
        guard !inputs.contains(where: { $0.resolvingSymlinksInPath().standardizedFileURL == path }),
              !edits.contains(where: { $0.url == url }) else {
            throw StudioError("Choose a different name to protect the original media.")
        }
        if files.fileExists(atPath: url.path) { try LocalFiles.validate(url) }
    }

    func saveTemplate() {
        guard !busy, let timeline else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = timeline.video.url.deletingPathExtension().lastPathComponent + ".reelsync"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try checkDestination(url)
            let template = Template(reference:timeline.video.url,cuts:timeline.boundaries,fps:timeline.video.fps,options:options)
            try JSONEncoder().encode(template).write(to:url,options:.atomic)
        } catch { self.error = error.localizedDescription }
    }

    func openTemplate() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension:"reelsync") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let template = try Template.read(url)
            let alert = NSAlert()
            alert.messageText = "Open the reference video in this template?"
            alert.informativeText = template.reference.path
            alert.addButton(withTitle: "Open")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            loadReference(template.reference,template:template)
        } catch { self.error = error.localizedDescription }
    }
}
