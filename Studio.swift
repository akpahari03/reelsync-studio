import SwiftUI
import AVKit
import UniformTypeIdentifiers

struct Clip: Identifiable {
    let uid: UUID
    let name: String
    let video: Video
    let thumbnail: NSImage?
    var id: URL { video.url }

    init(_ video: Video, uid: UUID = UUID(), name: String? = nil) {
        self.uid = uid
        self.name = name ?? video.url.lastPathComponent
        self.video = video
        thumbnail = (try? video.thumbnail()).flatMap { NSImage(data: $0) }
    }
}

@MainActor final class Studio: ObservableObject {
    @Published var options = Preferences() {
        didSet {
            guard oldValue != options else { return }
            resetEdits()
            recordDraft()
        }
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
    @Published var replacement: ShotPicker?
    @Published private(set) var undoStack = [[[Shot]]]()
    @Published private(set) var redoStack = [[[Shot]]]()
    private var task: Task<Void,Never>?
    private var draftTask: Task<Void,Never>?
    private var restored = false
    private var dirty = false
    private var projectURL: URL?
    private let recoveryURL: URL
    private var observer: Any?
    private var folder: URL?
    private var cache = [UUID:Footage]()
    private let files = FileManager.default
    var busy: Bool { task != nil }
    var ready: Bool { !busy && timeline != nil && !clips.isEmpty }
    var plans: [[Shot]] { edits.map(\.shots) }

    init(recoveryURL: URL? = nil) {
        self.recoveryURL = recoveryURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ReelSync Studio/Recovery.reelsync")
    }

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
                self.position = min(self.timeline?.duration ?? time.seconds, max(0, time.seconds))
                self.playing = self.player?.timeControlStatus == .playing
            }
        }
        if dirty { scheduleDraft() }
    }

    func seek(_ seconds: Double) {
        position = seconds
        let at = CMTime(seconds: seconds, preferredTimescale: 60000)
        player?.seek(to: at, toleranceBefore: .zero, toleranceAfter: .zero)
        if dirty { scheduleDraft() }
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
        undoStack.removeAll()
        redoStack.removeAll()
        if let folder { try? files.removeItem(at: folder) }
        folder = nil
    }

    func newProject() {
        guard !busy, confirmDiscard() else { return }
        reference = nil
        timeline = nil
        clips = []
        cache = [:]
        resetEdits()
        preview(0)
        options = Preferences()
        projectURL = nil
        clearDraft()
    }

    func chooseReference() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose a reference video"
        panel.allowedContentTypes = [.movie, .video, .mpeg4Movie, .quickTimeMovie, .init(filenameExtension:"mkv") ?? .data]
        panel.directoryURL = files.urls(for: .downloadsDirectory,in: .userDomainMask).first
        if panel.runModal() == .OK, let url = panel.url { loadReference(url) }
    }

    func loadReference(_ url: URL) {
        guard confirmDiscard() else { return }
        run("Analyzing cuts and audio") {
            let (result, clip) = try await self.background {
                let result = try Timeline.analyze(url)
                return (result, Clip(result.video))
            }
            try Task.checkCancellation()
            self.resetEdits()
            self.reference = clip
            self.timeline = result
            self.projectURL = nil
            self.clips.removeAll { $0.id == url }
            self.preview(0)
            self.recordDraft()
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
                    self.clips.append(clip)
                    self.recordDraft()
                } catch { failed.append(url.lastPathComponent) }
                self.progress = Double(index+1)/Double(urls.count)
            }
            if !failed.isEmpty { throw StudioError("Unable to import \(failed.joined(separator: ", ")).") }
        }
    }

    func remove(_ url: URL) {
        guard let clip = clips.first(where: { $0.id == url }) else { return }
        if edits.contains(where: { $0.shots.contains(where: { $0.source == clip.uid }) }) {
            error = "This clip is used in a variation. Replace those shots before removing it."
            return
        }
        undoStack.removeAll()
        redoStack.removeAll()
        clips.removeAll { $0.id == url }
        cache[clip.uid] = nil
        recordDraft()
    }

    func changeCuts(_ cuts: [Int]) {
        guard let timeline else { return }
        resetEdits()
        self.timeline = Timeline(video:timeline.video,audio:timeline.audio,boundaries:cuts)
        recordDraft()
    }

    private func analyzeFootage(_ clips: [Clip]) async throws -> [Footage] {
        var sources = [Footage]()
        for (index, clip) in clips.enumerated() {
            try Task.checkCancellation()
            status = "Analyzing clip \(index + 1) of \(clips.count)"
            if let footage = cache[clip.uid], footage.video.url == clip.id {
                sources.append(footage)
            } else {
                let footage = try await background { try Footage(clip.id, id: clip.uid) }
                cache[clip.uid] = footage
                sources.append(footage)
            }
            progress = 0.25 * Double(index + 1) / Double(clips.count)
        }
        return sources
    }

    private func render(_ planner: Planner, plans: [[Shot]], reuse: [Edit]) async throws -> [Edit] {
        let directory = files.temporaryDirectory.appendingPathComponent("ReelSync-" + UUID().uuidString)
        let renderer = Renderer(planner: planner, destination: directory)
        do {
            let result = try await background {
                try renderer.render(plans: plans, reusing: reuse) { n, total in
                    Task { @MainActor in
                        self.status = "Rendering variation \((n - 1) / planner.timeline.count + 1) of \(plans.count)"
                        self.progress = 0.25 + 0.75 * Double(n) / Double(total)
                    }
                }
            }
            try Task.checkCancellation()
            return result
        } catch {
            try? files.removeItem(at: directory)
            throw error
        }
    }

    private func present(_ result: [Edit], selection: Int, at seconds: Double) {
        let old = folder
        folder = result.first?.url.deletingLastPathComponent()
        edits = result
        preview(selection)
        seek(seconds)
        if let old { try? files.removeItem(at: old) }
    }

    func generate() {
        guard let timeline, ready else { return }
        let options = self.options
        let existing = plans
        run("Analyzing footage") {
            let sources = try await self.analyzeFootage(self.clips)
            let planner = Planner(timeline: timeline, sources: sources, options: options)
            self.status = "Selecting footage"
            let next = try await self.background { try planner.plan(preserving: existing) }
            let result = try await self.render(planner, plans: next, reuse: self.edits)
            self.undoStack.removeAll()
            self.redoStack.removeAll()
            self.present(result, selection: max(1, self.selected), at: 0)
            self.recordDraft()
        }
    }

    func chooseReplacement(index: Int) {
        guard !busy, let timeline, selected > 0, (0..<timeline.count).contains(index) else { return }
        let variation = selected - 1
        let existing = plans
        let clips = self.clips
        run("Preparing replacement") {
            let sources = try await self.analyzeFootage(clips)
            let planner = Planner(timeline: timeline, sources: sources, options: self.options)
            let suggestions = try await self.background {
                try sources.map { try planner.suggest(source: $0.id, index: index, variations: [existing[variation]]) }
            }
            self.replacement = ShotPicker(index: index, variation: variation, clips: clips, sources: sources,
                                          suggestions: suggestions, plans: existing, options: self.options)
        }
    }

    func apply(_ replacement: Replacement, override: Bool) {
        do {
            let updated = try replacement.applying(to: plans, options: options, override: override)
            self.replacement = nil
            changeShots(updated, at: replacement.index)
        } catch { self.error = error.localizedDescription }
    }

    func toggleLock(_ index: Int) {
        guard !busy, selected > 0, edits[selected - 1].shots.indices.contains(index) else { return }
        pushUndo(plans)
        edits[selected - 1].shots[index].locked.toggle()
        recordDraft()
    }

    private func pushUndo(_ current: [[Shot]]) {
        undoStack.append(current)
        if undoStack.count > 40 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func undo() {
        if let target = undoStack.last { changeShots(target, history: .undo) }
    }

    func redo() {
        if let target = redoStack.last { changeShots(target, history: .redo) }
    }

    private enum History { case edit, undo, redo }

    private func changeShots(_ updated: [[Shot]], at index: Int? = nil, history: History = .edit) {
        guard !busy, let timeline, updated != plans else { return }
        let previous = plans
        let selection = selected
        let seconds = index.map { timeline.time(timeline.boundaries[$0]) } ?? position
        run("Updating preview") {
            let sources = try await self.analyzeFootage(self.clips)
            let planner = Planner(timeline: timeline, sources: sources, options: self.options)
            let result = try await self.render(planner, plans: updated, reuse: self.edits)
            switch history {
            case .edit: self.pushUndo(previous)
            case .undo: self.undoStack.removeLast(); self.redoStack.append(previous)
            case .redo: self.redoStack.removeLast(); self.undoStack.append(previous)
            }
            self.present(result, selection: selection, at: seconds)
            self.recordDraft()
        }
    }

    func export(all: Bool) {
        guard !busy, !edits.isEmpty else { return }
        let name = reference.map { ($0.name as NSString).deletingPathExtension } ?? "ReelSync"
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

    func snapshot() -> Project? {
        guard let timeline, let reference else { return nil }
        let media = clips.map { ProjectMedia($0.video, id: $0.uid, name: $0.name) }
        return Project(reference: ProjectMedia(reference.video, id: reference.uid, name: reference.name),
                       clips: media, cuts: timeline.boundaries, fps: timeline.video.fps,
                       options: options, variations: plans, selected: selected, position: min(position, timeline.duration))
    }

    private func scheduleDraft() {
        draftTask?.cancel()
        draftTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if !Task.isCancelled && dirty { recordDraft() }
        }
    }

    private func recordDraft() {
        guard let project = snapshot() else { return }
        dirty = true
        do {
            try files.createDirectory(at: recoveryURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            try project.save(to: recoveryURL)
        } catch { self.error = "Could not save the recovery draft. \(error.localizedDescription)" }
    }

    private func clearDraft() {
        draftTask?.cancel()
        dirty = false
        if files.fileExists(atPath: recoveryURL.path) { try? files.removeItem(at: recoveryURL) }
    }

    func recoverIfNeeded() {
        guard !restored else { return }
        restored = true
        guard files.fileExists(atPath: recoveryURL.path) else { return }
        let alert = NSAlert()
        alert.messageText = "Restore unsaved edits?"
        alert.informativeText = "ReelSync found a local draft. Your last saved project is separate."
        alert.addButton(withTitle: "Restore")
        alert.addButton(withTitle: "Discard Draft")
        if alert.runModal() == .alertFirstButtonReturn {
            openProject(at: recoveryURL, recovering: true)
        } else { clearDraft() }
    }

    private func confirmDiscard() -> Bool {
        guard !dirty else {
            let alert = NSAlert()
            alert.messageText = "Discard unsaved edits?"
            alert.informativeText = "Save the project first if you want to keep these changes."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Discard")
            return alert.runModal() == .alertSecondButtonReturn
        }
        return true
    }

    func saveProject(portable: Bool = false, saveAs: Bool = false) {
        guard !busy, let project = snapshot() else { return }
        let url: URL
        if !portable, !saveAs, let projectURL {
            url = projectURL
        } else {
            let panel = NSSavePanel()
            panel.title = portable ? "Save Portable Copy" : "Save Project"
            panel.nameFieldStringValue = (project.reference.name as NSString).deletingPathExtension
                + (portable ? " - Portable" : "") + ".reelsync"
            guard panel.runModal() == .OK, let chosen = panel.url else { return }
            url = chosen
        }
        guard url.pathExtension.lowercased() == "reelsync", url != recoveryURL else {
            error = "Choose a .reelsync filename outside the recovery folder."
            return
        }
        run(portable ? "Copying project media" : "Saving project") {
            try self.checkDestination(url)
            try await self.background { try project.save(to: url, portable: portable) }
            if !portable {
                self.projectURL = url
                self.clearDraft()
            }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    func openProject() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.title = "Open Project or Template"
        guard panel.runModal() == .OK, let url = panel.url, confirmDiscard() else { return }
        openProject(at: url)
    }

    func openProject(at url: URL, recovering: Bool = false) {
        guard !busy else { return }
        do {
            var project = try Project.read(url)
            for missing in project.missing {
                let panel = NSOpenPanel()
                panel.title = "Locate \(missing.name)"
                panel.message = "This project needs \(missing.name). Choose its new location."
                panel.prompt = "Relink"
                guard panel.runModal() == .OK, let file = panel.url else { return }
                try project.relink(missing.id, to: file)
            }
            if !recovering {
                let alert = NSAlert()
                alert.messageText = "Open \(url.lastPathComponent)?"
                alert.informativeText = "ReelSync will read \(project.reference.name) and \(project.clips.count) source clips from this project."
                alert.addButton(withTitle: "Open")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
            }
            restore(project, url: url, recovering: recovering)
        } catch { self.error = error.localizedDescription }
    }

    func restore(_ project: Project, url: URL, recovering: Bool) {
        run("Opening project") {
            let (timeline, reference, clips) = try await self.background {
                let analyzed = try Timeline.analyze(project.reference.url)
                guard project.cuts.last == analyzed.frames, abs(project.fps - analyzed.video.fps) < 0.001 else {
                    throw StudioError("The reference video no longer matches the saved cuts.")
                }
                let timeline = Timeline(video: analyzed.video, audio: analyzed.audio, boundaries: project.cuts)
                let reference = Clip(analyzed.video, uid: project.reference.id, name: project.reference.name)
                let clips = try project.clips.map { item in
                    try Task.checkCancellation()
                    let video = try Video(item.url)
                    guard let duration = item.duration, abs(video.duration - duration) < 0.001 else {
                        throw StudioError("\(item.name) does not match the saved clip duration.")
                    }
                    return Clip(video, uid: item.id, name: item.name)
                }
                return (timeline, reference, clips)
            }
            let result: [Edit]
            if project.variations.isEmpty { result = [] }
            else {
                let sources = try await self.analyzeFootage(clips)
                let planner = Planner(timeline: timeline, sources: sources, options: project.options)
                result = try await self.render(planner, plans: project.variations, reuse: [])
            }
            try Task.checkCancellation()
            self.resetEdits()
            self.timeline = nil
            self.options = project.options
            self.reference = reference
            self.clips = clips
            self.timeline = timeline
            self.cache = self.cache.filter { entry in clips.contains { $0.uid == entry.key } }
            self.present(result, selection: project.selected, at: project.position)
            self.projectURL = recovering || url.hasDirectoryPath ? nil : url
            if recovering { self.recordDraft() } else { self.clearDraft() }
        }
    }
}
