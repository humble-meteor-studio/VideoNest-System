// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import WebKit
@main @MainActor enum Offline {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let url = URL(fileURLWithPath:CommandLine.arguments[1]).standardizedFileURL
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame:.init(x:0,y:0,width:900,height:600),configuration:config)
        let panel = NSPanel(contentRect:web.frame,styleMask:[.nonactivatingPanel,.borderless],backing:.buffered,defer:false)
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.contentView = web
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        web.loadFileURL(url,allowingReadAccessTo:url.deletingLastPathComponent())
        for _ in 0..<45 {
            try await Task.sleep(for:.milliseconds(100))
            let ready = try? await web.evaluateJavaScript("document.querySelector('video').readyState") as? Int
            if (ready ?? 0) > 0 { break }
        }
        let result = try await web.evaluateJavaScript("""
        (() => {
          const el=id=>document.getElementById(id), v=el('film')
          if (!v.duration) return 'No media '+[v.error?.message,v.currentSrc,v.networkState,v.readyState,v.error?.code]
          v.currentTime=0.16
          el('author').value='Daniel'
          el('note').focus()
          el('note').value='Check this cut'
          el('add').click()
          if (el('save').disabled) return 'No download'
          let download
          URL.createObjectURL = blob => {download=blob;return 'blob:test'}
          HTMLAnchorElement.prototype.click = function(){ window.downloadName=this.download }
          el('save').click()
          download.text().then(text=>window.json=text)
          return window.downloadName
        })()
        """)
        print(result as Any)
        try await Task.sleep(for:.milliseconds(200))
        guard let data = try await web.evaluateJavaScript("window.json") as? String else { exit(2) }
        print(data)
        let obj = try JSONSerialization.jsonObject(with:Data(data.utf8)) as! [String:Any]
        let note = (obj["notes"] as! [[String:Any]])[0]
        precondition(note["ms"] as? Int == 160 && note["author"] as? String == "Daniel")
        try Data(data.utf8).write(to:url.deletingLastPathComponent().deletingLastPathComponent().appending(path:"browser.json"),options:.withoutOverwriting)
        print("PASS offline WebKit local movie, timed comment and JSON payload")
    }
}
