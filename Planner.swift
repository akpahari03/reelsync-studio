import Foundation

struct Planner {
    let timeline: Timeline
    let sources: [Footage]
    let options: Preferences

    // Automatic choices and replacement suggestions use the same quality score.
    private func bestShot(for index: Int, from source: Footage, avoiding used: [Shot],
                          previous: Int = 0, adjacent: Bool = false, manual: Bool = false) throws -> (Shot, Double)? {
        let frames = timeline.boundaries[index + 1] - timeline.boundaries[index]
        let duration = timeline.time(frames)
        let limit = source.video.duration - duration
        if limit < -0.00001 && !manual { return nil }
        let speed = min(1, source.video.duration / duration)
        let rate = Double(Footage.rate)
        let length = max(1, Int(ceil(duration * speed * rate)))
        let position = timeline.time(timeline.boundaries[index])
        let accent = zip(timeline.audio.onsets, timeline.audio.strengths)
            .filter { abs($0.0 - position) < 0.05 }.map { $0.1 }.max() ?? 0
        let usage = used.filter { $0.source == source.id }.count
        if !manual && !options.reuse && usage > 0 { return nil }
        let last = min(source.moments.count - 1, Int(max(0, limit) * rate))
        var best: (Shot, Double)?
        for offset in 0...last {
            if offset.isMultiple(of: 128) { try Task.checkCancellation() }
            let stop = min(source.moments.count, offset + length)
            let segment = source.moments[offset..<stop]
            let shot = Shot(source: source.id, start: Double(offset) / rate, frames: frames, duration: duration,
                            fingerprint: source.moments[(offset + stop - 1) / 2].fingerprint, speed: speed)
            let detail = segment.reduce(0.0) { $0 + $1.quality } / Double(segment.count)
            let motion = segment.dropFirst().reduce(0.0) { $0 + $1.motion } / Double(segment.count)
            let movement = min(1, motion / 18) - max(0, motion - 32) / 45
            let quality = options.intelligent ? detail + movement * (0.15 + accent * 0.15) : 0
            let score = quality + (manual ? 0 : Double.random(in: 0...0.18)) - Double(usage) * 0.12
                - Double(previous) * 0.45 - (adjacent ? 3 : 0)
            if let best, best.1 >= score { continue }
            let repeated = options.preventDuplicates && used.contains(where: shot.repeats)
            if repeated && !manual { continue }
            let adjusted = repeated ? score - 10 : score
            if best == nil || adjusted > best!.1 { best = (shot, adjusted) }
        }
        return best
    }

    func suggest(source: UUID, index: Int, variations: [[Shot]]) throws -> Shot {
        guard let footage = sources.first(where: { $0.id == source }), (0..<timeline.count).contains(index),
              variations.allSatisfy({ $0.count == timeline.count }) else {
            throw StudioError("The selected clip or shot is unavailable.")
        }
        let used = variations.flatMap { $0.enumerated().filter { $0.offset != index }.map(\.element) }
        guard let (shot, _) = try bestShot(for: index, from: footage, avoiding: used, manual: true) else {
            throw StudioError("No usable excerpt in this clip.")
        }
        return shot
    }

    func plan(preserving existing: [[Shot]] = []) throws -> [[Shot]] {
        guard timeline.count <= Timeline.maxShots, timeline.count > 0, !sources.isEmpty,
              sources.count <= 200, sources.reduce(0.0, { $0 + $1.video.duration }) <= 3600,
              existing.allSatisfy({ $0.count == timeline.count }) else {
            throw StudioError("Check the footage and timeline before generating.")
        }
        var plans = [[Shot]]()
        for variant in 0..<options.variations {
            let previous = variant < existing.count ? existing[variant] : []
            let fixed = previous.filter(\.locked)
            var candidate = [Shot]()
            for _ in 0..<4 {
                candidate = []
                var used = fixed
                for index in 0..<timeline.count {
                    try Task.checkCancellation()
                    if !previous.isEmpty && previous[index].locked {
                        candidate.append(previous[index])
                        continue
                    }
                    var best: (Shot, Double)?
                    for source in sources {
                        let count = plans.filter { $0[index].source == source.id }.count
                        let adjacent = candidate.last?.source == source.id ||
                            (index + 1 < previous.count && previous[index + 1].locked && previous[index + 1].source == source.id)
                        if let choice = try bestShot(for: index, from: source, avoiding: used, previous: count, adjacent: adjacent),
                           best == nil || choice.1 > best!.1 { best = choice }
                    }
                    guard let shot = best?.0 else {
                        throw StudioError("Shot \(index + 1) needs more unused footage. Add clips or adjust the reuse settings.")
                    }
                    candidate.append(shot)
                    used.append(shot)
                }
                if fixed.count == timeline.count || !plans.contains(where: { old in
                    zip(old, candidate).allSatisfy { $0.source == $1.source && abs($0.start - $1.start) < 0.001 }
                }) { break }
                candidate = []
            }
            guard !candidate.isEmpty else { throw StudioError("Add more footage to create distinct variations.") }
            plans.append(candidate)
        }
        return plans
    }
}

struct Replacement {
    let index: Int
    let variation: Int
    let shot: Shot
    let applyToAll: Bool

    func conflicts(in plans: [[Shot]], options: Preferences) -> [String] {
        let targets = applyToAll ? Array(plans.indices) : [variation]
        return targets.flatMap { variant in
            plans[variant].enumerated().compactMap { otherIndex, other in
                guard otherIndex != index else { return nil }
                guard (!options.reuse && shot.source == other.source) ||
                      (options.preventDuplicates && shot.repeats(other)) else { return nil }
                return "Variation \(variant + 1), shot \(otherIndex + 1)"
            }
        }
    }

    func applying(to plans: [[Shot]], options: Preferences, override: Bool) throws -> [[Shot]] {
        guard plans.indices.contains(variation), plans.allSatisfy({ $0.indices.contains(index) }),
              plans[variation][index].frames == shot.frames else { throw StudioError("The timeline changed. Select a shot again.") }
        let repeated = !conflicts(in: plans, options: options).isEmpty
        guard !repeated || override else { throw StudioError("Confirm the repeated footage before applying.") }
        var updated = plans
        var edited = shot
        edited.locked = true
        edited.allowRepeat = repeated
        for v in plans.indices where applyToAll || v == variation { updated[v][index] = edited }
        return updated
    }
}
