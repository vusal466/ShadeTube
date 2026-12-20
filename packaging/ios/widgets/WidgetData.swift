// Electra's Home Screen widgets (docs/DEVELOPMENT.md 3.96 "Widgets"): what the app shares with them.
//
// The app (src/app/WidgetBridge_ios.mm) writes widget/state.json and widget/covers/*.jpg into the App Group container;
// the widget extension and tools/ios/widget_preview.swift read them here. state.json:
//   {"v":1, "title", "artist", "playing", "position" (ms at "positionAt", unix ms), "duration" (ms), "cover" (a file
//    under widget/), "link", "recents": [{"title", "artist", "cover", "link"}]}
// The App Group: Sideloadly / AltStore may register it under another name (a free Apple ID's team suffix), so both sides
// read the group their provisioning profile grants (embedded.mobileprovision) and fall back to group.az.electra.ipad.
import Foundation
import UIKit

struct WidgetTrack: Hashable {
    var title: String
    var artist: String
    var cover: String?
    var link: String?
}

struct WidgetState {
    var title = ""
    var artist = ""
    var playing = false
    var position: Double = 0     // ms at positionAt
    var positionAt: Double = 0   // unix ms
    var duration: Double = 0     // ms
    var cover: String?
    var link: String?
    var recents: [WidgetTrack] = []

    var hasTrack: Bool { !title.isEmpty }

    // Where the song started if it had played straight through (for the live progress and elapsed time).
    var startDate: Date { Date(timeIntervalSince1970: (positionAt - position) / 1000) }
    var endDate: Date { startDate.addingTimeInterval(duration / 1000) }

    func fraction(at now: Date) -> Double {
        guard duration > 0 else { return 0 }
        let ms = playing ? position + (now.timeIntervalSince1970 * 1000 - positionAt) : position
        return min(1, max(0, ms / duration))
    }

    init() {}

    init?(json data: Data) {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        title = o["title"] as? String ?? ""
        artist = o["artist"] as? String ?? ""
        playing = o["playing"] as? Bool ?? false
        position = (o["position"] as? NSNumber)?.doubleValue ?? 0
        positionAt = (o["positionAt"] as? NSNumber)?.doubleValue ?? 0
        duration = (o["duration"] as? NSNumber)?.doubleValue ?? 0
        cover = o["cover"] as? String
        link = o["link"] as? String
        for r in o["recents"] as? [[String: Any]] ?? [] {
            guard let t = r["title"] as? String, !t.isEmpty else { continue }
            recents.append(WidgetTrack(title: t, artist: r["artist"] as? String ?? "", cover: r["cover"] as? String,
                                       link: r["link"] as? String))
        }
    }
}

enum WidgetStore {
    static let fallbackGroup = "group.az.electra.ipad"

    // The first application group the bundle's provisioning profile grants (Sideloadly / AltStore write one), else the
    // group the ad hoc signature names.
    static func groupId() -> String {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .isoLatin1),
              let key = text.range(of: "<key>com.apple.security.application-groups</key>"),
              let open = text.range(of: "<array>", range: key.upperBound..<text.endIndex),
              let close = text.range(of: "</array>", range: open.upperBound..<text.endIndex) else { return fallbackGroup }
        let body = text[open.upperBound..<close.lowerBound]
        var rest = body[...]
        while let a = rest.range(of: "<string>"), let b = rest.range(of: "</string>", range: a.upperBound..<rest.endIndex) {
            let id = rest[a.upperBound..<b.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if id.hasPrefix("group.") { return id }
            rest = rest[b.upperBound...]
        }
        return fallbackGroup
    }

    static func folder() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupId())?.appendingPathComponent("widget")
    }

    static func load(from dir: URL?) -> WidgetState? {
        guard let dir, let data = try? Data(contentsOf: dir.appendingPathComponent("state.json")) else { return nil }
        return WidgetState(json: data)
    }

    // A cover, decoded small (a widget has little memory).
    static func image(_ name: String?, in dir: URL?, maxSide: CGFloat = 360) -> UIImage? {
        guard let dir, let name, !name.isEmpty, !name.contains(".."),
              let image = UIImage(contentsOfFile: dir.appendingPathComponent(name).path) else { return nil }
        let side = max(image.size.width, image.size.height)
        guard side > maxSide else { return image }
        let scale = maxSide / side
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }
}
