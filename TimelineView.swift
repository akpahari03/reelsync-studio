import SwiftUI

struct TimelineView: View {
    @ObservedObject var studio: Studio
    let timeline: Timeline
    @Binding var showCuts: Bool

    var index: Int {
        max(0,min(timeline.count-1,(timeline.boundaries.lastIndex { timeline.time($0) <= studio.position } ?? 0)))
    }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("Shot \(index+1) of \(timeline.count)").fontWeight(.semibold)
                let start = timeline.time(timeline.boundaries[index])
                let end = timeline.time(timeline.boundaries[index+1])
                Text(String(format:"%.3f–%.3f s",start,end)).monospacedDigit().foregroundStyle(.secondary)
                if studio.selected > 0 {
                    let shot = studio.edits[studio.selected - 1].shots[index]
                    Text(studio.clips.first { $0.uid == shot.source }?.name ?? "Missing clip").lineLimit(1).truncationMode(.middle)
                    Text(String(format:"@ %.2f s",shot.start)).foregroundStyle(.secondary)
                    if shot.speed < 1 { Text("\(Int((shot.speed * 100).rounded()))%").foregroundStyle(.orange) }
                    Spacer()
                    Button { studio.toggleLock(index) } label: {
                        Image(systemName: shot.locked ? "lock.fill" : "lock.open")
                    }.help(shot.locked ? "Unlock for regeneration" : "Keep this shot when regenerating")
                    Button("Replace clip") { studio.chooseReplacement(index: index) }
                } else {
                    Spacer()
                    Button("Edit cuts") { showCuts = true }
                }

            }
            GeometryReader { proxy in
                let current = studio.selected > 0 ? studio.edits[studio.selected - 1].shots : []
                Canvas { context,size in
                    let width = size.width
                    let height = size.height
                    let audio = timeline.audio
                    let middle = (height-25)/2
                    let samples = audio.waveform.count
                    for x in 0..<Int(width) where samples > 0 {
                        let start = Int(Double(x)/width * Double(samples))
                        let end = min(samples,max(start+1,Int(Double(x+1)/width * Double(samples))))
                        let peak = audio.waveform[start..<end].max() ?? 0
                        let bar = max(1,peak * (middle-2))
                        let rect = CGRect(x:Double(x),y:middle-bar,width:1,height:bar*2)
                        context.fill(Path(rect),with:.color(.white.opacity(0.52)))
                    }
                    for time in audio.beats {
                        let x = time/timeline.duration * width
                        context.fill(Path(CGRect(x:x,y:1,width:1,height:middle*2)),with:.color(.orange.opacity(0.8)))
                    }
                    for shot in 0..<timeline.count {
                        let start = Double(timeline.boundaries[shot])/Double(timeline.frames) * width
                        let end = Double(timeline.boundaries[shot+1])/Double(timeline.frames) * width
                        let rect = CGRect(x:start,y:height-21,width:max(1,end-start-1),height:20)
                        let shade = shot == index ? 0.90 : (shot % 2 == 0 ? 0.32 : 0.18)
                        context.fill(Path(roundedRect:rect,cornerRadius:3),with:.color(Color.mint.opacity(shade)))
                        if current.indices.contains(shot) && current[shot].locked {
                            context.fill(Path(CGRect(x: rect.minX + 1, y: rect.minY, width: max(1, rect.width - 2), height: 2)),
                                         with: .color(.white))
                        }
                        if rect.width > 13 {
                            let label = Text(String(shot+1)).font(.system(size:rect.width > 19 ? 10 : 8,weight:.medium))
                                .foregroundColor(shot == index ? .black : .white)
                            context.draw(label,at:CGPoint(x:rect.midX,y:rect.midY))
                        }
                    }
                    let x = min(width-1,studio.position/timeline.duration * width)
                    context.fill(Path(CGRect(x:x,y:0,width:1.5,height:height)),with:.color(.white))
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:0).onChanged { gesture in
                    let fraction = min(1,max(0,gesture.location.x/proxy.size.width))
                    studio.seek(timeline.duration * fraction)
                })
            }.frame(height:72)
        }
        .padding(14).background(Color(white:0.125),in:RoundedRectangle(cornerRadius:12))
        .disabled(studio.busy)
    }
}

final class CutDraft: ObservableObject {
    @Published var cuts: [Int]
    @Published var frame = 1
    init(_ cuts: [Int]) { self.cuts = cuts }
}

struct CutEditor: View {
    @ObservedObject var studio: Studio
    let timeline: Timeline
    @StateObject private var draft: CutDraft
    @Environment(\.dismiss) var dismiss

    init(studio:Studio,timeline:Timeline) {
        self.studio = studio
        self.timeline = timeline
        _draft = StateObject(wrappedValue:CutDraft(timeline.boundaries))
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Reference cuts").font(.title2.bold())
            Text("Adjust cut frames or add a cut. Exports use these exact boundaries.").foregroundStyle(.secondary)
            List {
                ForEach(1..<(draft.cuts.count-1),id:\.self) { i in
                    HStack {
                        Text("Cut \(i)").frame(width:70,alignment:.leading)
                        Text(String(format:"%.3f s",timeline.time(draft.cuts[i]))).monospacedDigit().frame(width:90)
                        Spacer()
                        Stepper("Frame \(draft.cuts[i])", value:$draft.cuts[i],in:(draft.cuts[i-1]+1)...(draft.cuts[i+1]-1))
                            .monospacedDigit()
                        Button { draft.cuts.remove(at:i) } label: { Image(systemName:"minus.circle") }.buttonStyle(.plain)
                    }
                }
            }
            HStack {
                TextField("Frame",value:$draft.frame,format:.number).frame(width:90)
                Button("Add cut") { draft.cuts.append(draft.frame); draft.cuts.sort() }
                    .disabled(draft.frame <= 0 || draft.frame >= timeline.frames || draft.cuts.contains(draft.frame)
                              || draft.cuts.count > Timeline.maxShots)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { studio.changeCuts(draft.cuts); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width:530,height:510)
    }
}
