// swift-tools-version: 6.0
// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import PackageDescription

let package = Package(
    name: "VideoNest",
    platforms: [.macOS("27.0")],
    products: [.executable(name: "VideoNest", targets: ["VideoNest"])],
    targets: [
        .target(name: "Nest360", exclude: ["Sphere.metal"]),
        .executableTarget(name: "VideoNest", dependencies: ["Nest360"])
    ]
)
