// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
// Run against Contents/Resources/UserGuide in a local test build.
import AppKit
import WebKit
@main struct Guide {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard CommandLine.arguments.count == 2 else { exit(2) }
        let dir = URL(fileURLWithPath:CommandLine.arguments[1], isDirectory:true)
        let config=WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame:CGRect(x:0,y:0,width:1060,height:800), configuration:config)
        func wait(_ js:String) async throws {
            for _ in 0..<120 {
                if (try? await web.evaluateJavaScript(js) as? Bool) == true { return }
                try await Task.sleep(for:.milliseconds(75))
            }
            print("Status",web.url?.fragment ?? "none",web.title ?? "none",web.isLoading)
            do { let state = try await web.evaluateJavaScript("[document.readyState, location.hash, document.title, document.querySelectorAll('article').length, typeof render, document.body.scrollWidth,innerWidth].join('|')") ; print(state as Any) } catch { print(error) }
            print("FAIL",js,web.url?.lastPathComponent ?? "-")
            exit(1)
        }
        web.loadFileURL(dir.appendingPathComponent("edit.html"),allowingReadAccessTo:dir)
        try await wait("location.hash === '#edit' && !!document.querySelector('article#edit:not([hidden])') && document.querySelectorAll('article').length===49")
        let topics = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasSuffix(".html") && $0 != "index.html" }.sorted()
        guard topics.count >= 20 else { exit(1) }
        for (i,file) in topics.enumerated() {
            let topic = String(file.dropLast(5))
            guard topic.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { exit(1) }
            // Avoid WebKit throttling rapid fragment navigation in a single document.
            if i.isMultiple(of: 50) {
                web.loadFileURL(dir.appendingPathComponent(file), allowingReadAccessTo: dir)
            } else {
                _ = try await web.evaluateJavaScript("location.hash='#"+topic+"'")
            }
            try await wait("(() => {const t = document.getElementById('\(topic)'); if (!t || location.hash !== '#'+t.id || t.closest('article').hidden) return false; const r = t.getBoundingClientRect(); return r.top >= 65 && r.top < innerHeight && document.querySelector('#trail .level').textContent.length > 0})()")
        }
        print("PASS local entry and \(topics.count) topics")
        web.setFrameSize(NSSize(width:445,height:700))
        _ = try await web.evaluateJavaScript("document.querySelector('input').value='auto captions';document.querySelector('input').dispatchEvent(new Event('input'));true")
        try await wait("!!document.querySelector('#results a[href^=\"#titles\"]')")
        _ = try await web.evaluateJavaScript("document.querySelector('#results a[href^=\"#titles\"]').click();true")
        try await wait("!document.querySelector('#titles').hidden && document.body.scrollWidth <= innerWidth+1")
        _ = try await web.evaluateJavaScript("document.querySelector('#titles button.zoom').click();true")
        try await wait("!!document.querySelector('dialog[open] img') && document.querySelector('dialog[open] img').naturalWidth>0")
        print("PASS search, section link, narrow layout and zoom")
    }
}
