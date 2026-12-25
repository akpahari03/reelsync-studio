import SwiftUI
import AVKit

private let mint = Color(red:0.66,green:0.98,blue:0.77)
private let canvas = Color(red:0.086,green:0.092,blue:0.10)
private let panel = Color(white:0.125)
private let line = Color.white.opacity(0.10)

@main struct ReelSync: App {
    @StateObject private var studio = Studio()
    var body: some Scene {
        Window("ReelSync Studio",id:"studio") {
            Workspace(studio:studio)
                .frame(minWidth:950,minHeight:650)
                .preferredColorScheme(.dark)
                .onDisappear { studio.cancel(); studio.resetEdits() }
        }
        .defaultSize(width:1140,height:765)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing:.newItem) {
                Button("New Project",action:studio.newProject).keyboardShortcut("n")
                Button("Open Project…") { studio.openProject() }.keyboardShortcut("o")
                Button("Save Project…") { studio.saveProject() }.keyboardShortcut("s").disabled(studio.timeline == nil || studio.busy)
                Button("Save As…") { studio.saveProject(saveAs: true) }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(studio.timeline == nil || studio.busy)
                Button("Save Portable Copy…") { studio.saveProject(portable: true) }.disabled(studio.timeline == nil || studio.busy)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo", action: studio.undo).keyboardShortcut("z").disabled(studio.undoStack.isEmpty || studio.busy || studio.replacement != nil)
                Button("Redo", action: studio.redo).keyboardShortcut("z", modifiers: [.command, .shift]).disabled(studio.redoStack.isEmpty || studio.busy || studio.replacement != nil)
            }
            CommandMenu("Edit Reel") {
                Button("Choose Reference…",action:studio.chooseReference)
                Button("Add Footage…",action:studio.chooseClips)
                Button("Generate",action:studio.generate).keyboardShortcut(.return).disabled(!studio.ready)
                Button("Export Selected…") { studio.export(all:false) }.disabled(studio.selected == 0)
            }
        }
    }
}

final class WorkspaceState: ObservableObject {
    @Published var preferences = false
    @Published var showCuts = false
}

struct Workspace: View {
    @ObservedObject var studio: Studio
    @StateObject private var state = WorkspaceState()

    var body: some View {
        VStack(spacing:0) {
            header
            Divider()
            HStack(spacing:0) {
                Library(studio:studio).frame(width:302).disabled(studio.busy)
                Divider()
                VStack(spacing:16) {
                    Preview(studio:studio)
                    if let timeline = studio.timeline {
                        TimelineView(studio:studio,timeline:timeline,showCuts:$state.showCuts)
                    }
                    actions
                }
                .padding(22)
                .frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }
        .background(canvas)
        .tint(mint)
        .alert("ReelSync Studio",isPresented:Binding(get:{studio.error != nil},set:{ if !$0 { studio.error = nil } })) {
            Button("OK") { studio.error = nil }
        } message: { Text(studio.error ?? "") }
        .onAppear { studio.recoverIfNeeded() }
        .sheet(item: $studio.replacement) { picker in
            ReplacementSheet(studio: studio, picker: picker)
        }
        .sheet(isPresented:$state.showCuts) {
            if let timeline = studio.timeline { CutEditor(studio:studio,timeline:timeline) }
        }
    }

    var header: some View {
        HStack(spacing:10) {
            Image(systemName:"waveform.path").font(.system(size:23,weight:.bold)).foregroundStyle(mint)
            Text("ReelSync").font(.system(size:20,weight:.bold,design:.rounded))
            Text("Studio").foregroundStyle(.secondary).font(.system(size:19,weight:.medium,design:.rounded)).padding(.leading,-6)
            Spacer()
            Button(action: studio.undo) { Image(systemName: "arrow.uturn.backward") }.disabled(studio.undoStack.isEmpty).help("Undo")
            Button(action: studio.redo) { Image(systemName: "arrow.uturn.forward") }.disabled(studio.redoStack.isEmpty).help("Redo")
            Menu {
                Button("New Project",action:studio.newProject)
                Button("Open Project…") { studio.openProject() }
                Button("Save Project…") { studio.saveProject() }.disabled(studio.timeline == nil)
                Button("Save As…") { studio.saveProject(saveAs: true) }.disabled(studio.timeline == nil)
                Button("Save Portable Copy…") { studio.saveProject(portable: true) }.disabled(studio.timeline == nil)
            } label: { Label("Project",systemImage:"folder") }
            .fixedSize()
            Button { state.preferences.toggle() } label: { Label("Preferences",systemImage:"slider.horizontal.3") }
                .popover(isPresented:$state.preferences,arrowEdge:.bottom) { Settings(options:$studio.options) }
        }
        .controlSize(.large)
        .padding(.leading,91).padding(.trailing,22).frame(height:64)
        .disabled(studio.busy)
    }

    var actions: some View {
        HStack(spacing:12) {
            if studio.busy {
                Text(studio.status).fontWeight(.medium)
                ProgressView(value:studio.progress).frame(maxWidth:240)
                Spacer()
                Button("Cancel",action:studio.cancel)
            } else {
                VStack(alignment:.leading,spacing:4) {
                    if let timeline = studio.timeline {
                        let (w,h) = studio.options.dimensions(timeline.video)
                        Text("\(w) × \(h)   ·   \(timeline.video.fps.formatted()) fps   ·   MP4")
                            .font(.system(size:13,weight:.medium))
                        Text(studio.options.preserveAudio && timeline.video.audio != nil ? "Reference audio" : "Silent export")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Choose a reference video to begin").fontWeight(.medium)
                        Text("All processing stays on this Mac").foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if studio.selected > 0 {
                    Menu {
                        Button("Export Variation \(studio.selected)…") { studio.export(all:false) }
                        if studio.edits.count > 1 { Button("Export All…") { studio.export(all:true) } }
                    } label: { Label("Export",systemImage:"square.and.arrow.up") }
                    .fixedSize()
                }
                Button(action:studio.generate) {
                    Label(studio.edits.isEmpty ? "Generate \(studio.options.variations == 1 ? "Reel" : "\(studio.options.variations) Variations")" : "Regenerate",systemImage:"wand.and.stars")
                        .fontWeight(.semibold).padding(.horizontal,8)
                }
                .buttonStyle(.borderedProminent).tint(mint).foregroundStyle(.black)
                .disabled(!studio.ready)
            }
        }
        .font(.system(size:13)).controlSize(.large).frame(height:42)
    }
}

struct Settings: View {
    @Binding var options: Preferences
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            Text("Editing preferences").font(.headline)
            Toggle("Reuse different parts of a clip",isOn:$options.reuse)
            Toggle("Prevent duplicate footage",isOn:$options.preventDuplicates)
            Toggle("Select footage by quality and motion",isOn:$options.intelligent)
            Toggle("Preserve reference audio",isOn:$options.preserveAudio)
            Divider()
            Picker("Aspect ratio",selection:$options.aspect) {
                ForEach(["Original","9:16","16:9"],id:\.self) { Text($0) }
            }
            Picker("Resolution",selection:$options.resolution) {
                Text("720p").tag(720); Text("1080p").tag(1080); Text("4K").tag(2160)
            }
            Picker("Variations",selection:$options.variations) {
                ForEach(1...5,id:\.self) { Text(String($0)) }
            }
        }
        .toggleStyle(.switch).controlSize(.small).padding(22).frame(width:345)
    }
}

final class HoverState: ObservableObject {
    @Published var reference = false
    @Published var footage = false
}

struct Library: View {
    @ObservedObject var studio: Studio
    @StateObject private var hover = HoverState()
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("Reference").font(.headline)
                Spacer()
                if studio.reference != nil { Button("Change",action:studio.chooseReference).buttonStyle(.plain).foregroundStyle(mint) }
            }
            Button(action:studio.chooseReference) {
                if let clip = studio.reference {
                    VStack(alignment:.leading,spacing:8) {
                        Thumbnail(image:clip.thumbnail).frame(height:132)
                        Text(clip.name).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                        Text("\(clip.video.width) × \(clip.video.height)   ·   \(String(format:"%.2f",clip.video.duration)) s")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    dropArea("Choose reference","film",hover.reference)
                }
            }
            .buttonStyle(.plain)
            .dropDestination(for:URL.self) { urls,_ in
                guard let url = urls.first, !studio.busy else { return false }
                studio.loadReference(url)
                return true
            } isTargeted: { hover.reference = $0 }
            Divider().padding(.vertical,6)
            HStack {
                Text("Source footage").font(.headline)
                if !studio.clips.isEmpty { Text(String(studio.clips.count)).foregroundStyle(.secondary) }
                Spacer()
                Button(action:studio.chooseClips) { Image(systemName:"plus") }.help("Add videos or a folder")
            }
            if studio.clips.isEmpty {
                Button(action:studio.chooseClips) { dropArea("Add videos or a folder","folder.badge.plus",hover.footage) }
                    .buttonStyle(.plain)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing:12) {
                        ForEach(studio.clips) { clip in
                            HStack(spacing:10) {
                                Thumbnail(image:clip.thumbnail).frame(width:62,height:40)
                                VStack(alignment:.leading,spacing:4) {
                                    Text(clip.name).lineLimit(1).truncationMode(.middle)
                                    Text(String(format:"%.2f s",clip.video.duration)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength:0)
                                Button { studio.remove(clip.id) } label: { Image(systemName:"xmark").font(.caption) }
                                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove clip")
                            }
                        }
                    }
                }
            }
        }
        .padding(20).frame(maxHeight:.infinity,alignment:.top).background(panel)
        .dropDestination(for:URL.self) { urls,_ in
            guard !studio.busy else { return false }
            studio.add(urls)
            return true
        } isTargeted: { hover.footage = $0 }
    }

    func dropArea(_ title:String,_ symbol:String,_ active:Bool) -> some View {
        VStack(spacing:10) {
            Image(systemName:symbol).font(.system(size:27,weight:.light)).foregroundStyle(mint)
            Text(title).fontWeight(.medium)
            Text("Click or drag here").foregroundStyle(.secondary).font(.caption)
        }
        .frame(maxWidth:.infinity).frame(height:135)
        .background(active ? mint.opacity(0.14) : Color.white.opacity(0.025),in:RoundedRectangle(cornerRadius:12))
        .overlay(RoundedRectangle(cornerRadius:12).stroke(active ? mint : Color.white.opacity(0.22),style:StrokeStyle(lineWidth:1,dash:[5,4])))
    }
}

struct Thumbnail: View {
    let image: NSImage?
    var body: some View {
        GeometryReader { proxy in
            if let image { Image(nsImage:image).resizable().scaledToFill().frame(width:proxy.size.width,height:proxy.size.height) }
            else { Image(systemName:"film").frame(maxWidth:.infinity,maxHeight:.infinity) }
        }.background(.black).clipShape(RoundedRectangle(cornerRadius:7))
    }
}

struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context:Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }
    func updateNSView(_ view:AVPlayerView,context:Context) {
        if view.player !== player { view.player = player }
    }
}

struct Preview: View {
    @ObservedObject var studio: Studio
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:6) {
                ForEach(0...studio.edits.count,id:\.self) { index in
                    Button { studio.preview(index) } label: {
                        Text(index == 0 ? "Reference" : "Variation \(index)").fontWeight(.medium)
                            .padding(.horizontal,12).padding(.vertical,7)
                            .foregroundStyle(index == studio.selected ? mint : Color.secondary)
                            .background(index == studio.selected ? mint.opacity(0.11) : Color.clear,in: RoundedRectangle(cornerRadius:6))
                    }.buttonStyle(.plain)
                }
                Spacer()
                if let timeline = studio.timeline {
                    Text("\(timeline.count) shots").foregroundStyle(.secondary)
                    if let bpm = timeline.audio.bpm { Text(String(format:"%.1f BPM",bpm)).foregroundStyle(mint).padding(.leading,7) }
                }
            }.padding(.horizontal,12).frame(height:48).background(panel)
            ZStack {
                Color.black
                if let player = studio.player { PlayerSurface(player:player) }
                else {
                    VStack(spacing:16) {
                        Image(systemName:"play.rectangle.on.rectangle").font(.system(size:46,weight:.thin)).foregroundStyle(.secondary)
                        Text("Video preview").font(.system(size:17,weight:.medium))
                        Text("Your reference and generated edits appear here.").foregroundStyle(.secondary)
                    }
                }
            }.frame(maxHeight:.infinity)
            if let timeline = studio.timeline {
                HStack(spacing:13) {
                    Button(action:studio.togglePlayback) { Image(systemName:studio.playing ? "pause.fill":"play.fill").frame(width:18) }
                        .keyboardShortcut(.space,modifiers:[])
                    Text(String(format:"%.3f",studio.position)).monospacedDigit()
                    Slider(value:Binding(get:{ min(studio.position,timeline.duration) },set:studio.seek),in:0...timeline.duration)
                    Text(String(format:"%.3f",timeline.duration)).monospacedDigit().foregroundStyle(.secondary)
                    Button { studio.muted.toggle(); studio.player?.isMuted = studio.muted } label: {
                        Image(systemName:studio.muted ? "speaker.slash.fill":"speaker.wave.2.fill").frame(width:22)
                    }
                }.buttonStyle(.plain).padding(.horizontal,16).frame(height:43).background(panel)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius:13))
        .overlay(RoundedRectangle(cornerRadius:13).stroke(line))
        .disabled(studio.busy)
    }
}
