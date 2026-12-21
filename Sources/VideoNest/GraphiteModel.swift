// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Combine

enum HomeSection: String, CaseIterable {
    case watch, cleanUp, review, quickEdit, studio
}

struct HomeItem: Identifiable {
    var id: URL { url }
    let url: URL
    let title: String
    let detail: String
    var progress: Double? = nil
    var image: NSImage? = nil
    var modified: String? = nil
    var resumeAction: String? = nil
}

enum HomeAction: Equatable {
    case cancelOpen, files, folder, openProject, newProject, browsePresets, recover, template, back, startReview, resumeReview
    case duplicates, health, quickEdit, project(URL), forget(URL), clearRecent, library, scenes, settings
}

@MainActor
final class GraphiteModel: ObservableObject {
    @Published var showManager = false
    @Published var refreshID = UUID()
    @Published var section = HomeSection(rawValue: UserDefaults.standard.string(forKey: "home.startSection") ?? "") ?? .watch
    @Published var recent: [HomeItem] = []
    @Published var review: HomeItem?
    @Published var resumeTitle: String?
    @Published var busy = false
    @Published var previewsHidden = UserDefaults.standard.bool(forKey: "homeHidePreviews") {
        didSet { UserDefaults.standard.set(previewsHidden, forKey: "homeHidePreviews") }
    }
}
