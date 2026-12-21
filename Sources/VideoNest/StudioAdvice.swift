// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

enum StudioDeliveryStatus: Equatable, Sendable {
    case none, inQueue, failed, verified, earlier, partial, unavailable, ancillary
}

/// Pure ranking. A missing observation is never interpreted as detected speech,
/// a pair of microphones, or matching camera angles.
struct StudioEvidence {
    enum Hint: String, CaseIterable {
        case relink = "Locate Original", start = "Start Editing", importMedia = "Choose Clips…"
        case quick = "Open in Quick Edit", review = "Start Reviewing", rough = "Create Rough Cut"
        case cameras = "Set Up Multicam", stills = "Create Slideshow", channels = "Review Channel Mapping"
        case captions = "Add Captions", dialogue = "Review Audio", vertical = "Preview Vertical Format"
        case gap = "Review Gaps", check = "Run Quality Control", output = "Export Movie"
        case music = "Add Music", beats = "Beat Markers", sync = "Sync Audio", quotes = "Edit from Text"
        case inspect = "Review Findings", queue = "View Queue", finished = "View Finished"
        case retry = "Review Queue", missing = "Review Delivery", audio = "Export Audio"
    }
    enum Check { case unchecked, changed, blocked, review, ready }
    var unavailable = false, picked = false, library = false, timeline = false
    var singleVideo = false, stillsOnly = false, cameras = false, microphones = false
    var speech = false, captions = false, portrait = false, gap = false, hasAudio = false
    var finishing = false, exporting = false, canExport = false, hasMusic = false
    var unreviewed = 0, count = 0
    var plan = ""
    var check = Check.unchecked, delivery = StudioDeliveryStatus.none
    var audioOnly = false, canCompare = true
    var suggestions: [Hint] {
        if unavailable { return [.relink] }
        if check == .blocked { return [.inspect] }
        if picked { return [.start] }
        if timeline {
            switch delivery {
            case .failed: return [.retry]
            case .inQueue: return [.queue]
            case .unavailable: return [.missing]
            case .verified: return [.finished]
            case .partial, .ancillary: return [.finished]
            case .none, .earlier: break
            }
            let export: [Hint] = canExport ? [audioOnly ? .audio : .output] : []
            if exporting { return export }
            if check == .ready { return export }
            if check == .review { return [.inspect] + export }
            if finishing || check == .changed { return [.check] }
        }
        var result: [Hint] = []
        if count == 0 { return library ? [.importMedia] : [.start] }
        if !timeline {
            if unreviewed >= 6 || (plan == "Family & Travel" && unreviewed > 1) { result.append(.review) }
            if stillsOnly { result.append(.stills) }
            if singleVideo { result.append(.quick) }
            result.append(.rough)
            return result
        }
        if gap { result.append(.gap) }
        if cameras { result.append(.cameras) }
        if microphones && hasAudio { result.append(.channels) }
        if plan == "Interview" && hasAudio { result.append(.sync) }
        if plan == "Music Video" { result.append(hasMusic ? .beats : .music) }
        if plan == "Family & Travel" && !hasMusic { result.append(.music) }
        if canCompare && (portrait || plan == "Shorts & Reels") { result.append(.vertical) }
        if captions { result.append(.quotes) }
        if speech && hasAudio { result.append(captions ? .dialogue : .captions) }
        if singleVideo { result.append(.quick) }
        if canExport { result.append(.check) }
        return result
    }
}
