// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Snapshot only. Never register or write defaults in the stable app's domain.
struct ReviewKeys {
  private var shortcuts: [String: String] = [:]
  let archiveName: String
  let advance: Bool
  let skipSeconds: Int

  static var current: Self {
    #if PREVIEW_TEST || BRIDGE_TEST
      return Self()
    #elseif EMBEDDED_360
      return Self(UserDefaults.standard.dictionaryRepresentation())
    #else
      return Self(
        UserDefaults.standard.persistentDomain(forName: "app.humblemeteor.videonest.system") ?? [:])
    #endif
  }

  init(_ preferences: [String: Any] = [:]) {
    archiveName = preferences["archiveFolder"] as? String ?? "archive"
    advance = preferences["reviewAdvance"] as? Bool ?? true
    skipSeconds = min(3600, max(1, preferences["skipInterval"] as? Int ?? 5))
    let actions = [
      ("Keep", "k"), ("Review Again", "r"), ("Remove Later", "x"), ("Skip", "s"),
      ("Unreviewed", "u"), ("Move to Trash", ""), ("Undo", ""),
    ]
    func normalized(_ key: String) -> String? {
      guard key.count == 1, let c = key.first, !c.isWhitespace,
        !c.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
      else { return nil }
      return key.lowercased()
    }
    shortcuts["Archive"] = normalized(preferences["archiveShortcut"] as? String ?? "") ?? "a"
    for (name, _) in actions {
      if let saved = preferences["reviewKey." + name] as? String, let key = normalized(saved),
        !shortcuts.values.contains(key)
      {
        shortcuts[name] = key
      }
    }
    for (name, key) in actions
    where preferences["reviewKey." + name] == nil && !key.isEmpty && !shortcuts.values.contains(key)
    {
      shortcuts[name] = key
    }
  }

  func action(_ key: String) -> String? { shortcuts.first { $0.value == key.lowercased() }?.key }
  func label(_ name: String) -> String {
    if let key = shortcuts[name] {
      if let scalar = key.unicodeScalars.first, (0xF704...0xF726).contains(scalar.value) {
        return "F\(scalar.value-0xF704+1)"
      }
      return key.uppercased()
    }
    switch name {
    case "Undo": return "⌘Z"
    case "Move to Trash": return "⌘⌫"
    default: return ""
    }
  }
}
