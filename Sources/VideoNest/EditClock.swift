// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum EditClock {
    /// Seconds, minutes:seconds or hours:minutes:seconds. A single
    /// minutes field can exceed 59, matching the timeline display.
    static func parse(_ text: String) -> Double? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        let fields = input.components(separatedBy: ":")
        guard input.count <= 30, (1...3).contains(fields.count) else { return nil }
        var result = 0.0
        for (index, field) in fields.enumerated() {
            let parts = field.components(separatedBy: ".")
            guard parts.count == 1 || (index == fields.count - 1 && parts.count == 2 && parts[1].count <= 3),
                  parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
                  let value = Double(field), index == 0 || value < 60 else { return nil }
            result = result * 60 + value
        }
        return result.isFinite ? result : nil
    }
}
