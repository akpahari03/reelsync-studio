import SwiftUI
import AVKit

@MainActor
final class ShotPicker: ObservableObject, Identifiable {
    let index: Int
    let variation: Int
    let clips: [Clip]
    let sources: [Footage]
    let suggestions: [Shot]
    let plans: [[Shot]]
    let options: Preferences
    @Published var selection = 0
    @Published var shot: Shot
    @Published var applyToAll = false
    @Published var playing = false
    let player = AVPlayer()

    init(index: Int, variation: Int, clips: [Clip], sources: [Footage], suggestions: [Shot],
         plans: [[Shot]], options: Preferences) {
        self.index = index
        self.variation = variation
        self.clips = clips
        self.sources = sources
        self.suggestions = suggestions
        self.plans = plans
        self.options = options
        shot = suggestions[0]
        player.isMuted = true
        let current = plans[variation][index].source
        choose(clips.firstIndex(where: { $0.uid != current }) ?? 0)
    }

    var replacement: Replacement {
        Replacement(index: index, variation: variation, shot: shot, applyToAll: applyToAll)
    }

    var maxStart: Double {
        max(0, clips[selection].video.duration - shot.duration * shot.speed)
    }

    func choose(_ index: Int) {
        selection = index
        shot = suggestions[index]
        player.pause()
        player.replaceCurrentItem(with: AVPlayerItem(url: clips[index].id))
        adjust(shot.start)
    }

    func adjust(_ time: Double) {
        player.pause()
        playing = false
        shot.start = max(0, min(maxStart, time))
        let moments = sources[selection].moments
        let center = Int((shot.start + shot.duration * shot.speed / 2) * Double(Footage.rate))
        shot.fingerprint = moments[min(moments.count - 1, center)].fingerprint
        player.currentItem?.forwardPlaybackEndTime = CMTime(seconds: shot.end, preferredTimescale: 60000)
        player.seek(to: CMTime(seconds: shot.start, preferredTimescale: 60000),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func play() {
        if playing {
            player.pause()
            playing = false
        } else {
            adjust(shot.start)
            player.playImmediately(atRate: Float(shot.speed))
            playing = true
        }
    }
}

struct ReplacementSheet: View {
    @ObservedObject var studio: Studio
    @ObservedObject var picker: ShotPicker

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Replace shot \(picker.index + 1)").font(.title2.bold())
                Spacer()
                Text(String(format: "%.3f s · Variation %d", picker.shot.duration, picker.variation + 1))
                    .foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 18) {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(picker.clips.indices, id: \.self) { index in
                            let clip = picker.clips[index]
                            Button { picker.choose(index) } label: {
                                HStack(spacing: 10) {
                                    Thumbnail(image: clip.thumbnail).frame(width: 76, height: 49)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(clip.name).lineLimit(1).truncationMode(.middle)
                                        Text(String(format: "%.2f s", clip.video.duration))
                                            .foregroundStyle(.secondary).font(.caption)
                                    }
                                    Spacer(minLength: 0)
                                    if index == picker.selection { Image(systemName: "checkmark").foregroundStyle(.mint) }
                                }
                                .padding(7).contentShape(Rectangle())
                                .background(index == picker.selection ? Color.mint.opacity(0.16) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(width: 245)
                VStack(alignment: .leading, spacing: 12) {
                    PlayerSurface(player: picker.player)
                        .frame(height: 258).background(Color.black).clipShape(RoundedRectangle(cornerRadius: 10))
                    HStack {
                        Button(action: picker.play) {
                            Label(picker.playing ? "Pause" : "Preview", systemImage: picker.playing ? "pause.fill" : "play.fill")
                        }
                        Spacer()
                        Text(String(format: "%.3f–%.3f s", picker.shot.start, picker.shot.end)).monospacedDigit()
                    }
                    if picker.shot.speed < 1 {
                        Text("Short clip · Use slow motion at \(Int((picker.shot.speed * 100).rounded()))% speed to fill this shot.")
                            .foregroundStyle(.orange)
                    } else if picker.maxStart > 0 {
                        HStack {
                            Text("Start")
                            Slider(value: Binding(get: { picker.shot.start }, set: picker.adjust), in: 0...picker.maxStart)
                            Button("Auto") { picker.adjust(picker.suggestions[picker.selection].start) }
                        }
                    }
                    if picker.plans.count > 1 { Toggle("Apply to all variations", isOn: $picker.applyToAll) }
                    let conflicts = picker.replacement.conflicts(in: picker.plans, options: picker.options)
                    if !conflicts.isEmpty {
                        Text("Repeated footage · " + conflicts.prefix(3).joined(separator: " · ")
                             + (conflicts.count > 3 ? " and \(conflicts.count - 3) more" : ""))
                            .font(.callout).foregroundStyle(.orange)
                    }
                    Spacer(minLength: 0)
                }
            }
            HStack {
                Text("Replaced shots lock automatically.").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { studio.replacement = nil }.keyboardShortcut(.cancelAction)
                Button(picker.shot.speed < 1 ? "Use slow motion" : "Apply") { apply() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 805, height: 555)
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { notification in
            if notification.object as? AVPlayerItem === picker.player.currentItem { picker.playing = false }
        }
        .onDisappear { picker.player.pause() }
    }

    private func apply() {
        let change = picker.replacement
        let conflicts = change.conflicts(in: picker.plans, options: picker.options)
        if !conflicts.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Use this footage again?"
            alert.informativeText = "This replacement conflicts with your reuse or duplicate settings in "
                + conflicts.prefix(8).joined(separator: ", ") + (conflicts.count > 8 ? " and \(conflicts.count - 8) more." : ".")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Use anyway")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        studio.apply(change, override: !conflicts.isEmpty)
    }
}
