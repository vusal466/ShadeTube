// Renders Electra's Home Screen widget views (packaging/ios/widgets/WidgetViews.swift) to PNG files, the way a Home Screen
// would lay them out (16 pt margins, the widget's corner), for CI to look at: a simulator can install the widget but not
// place it. Run inside the simulator (tools/ios/sim.sh spawn):
//
//   widget_preview <out dir> [<the app's widget/ folder>]
//
// Made-up states first (playing with a cover and eight recent songs, paused with no cover, nothing playing with recent
// songs, the first run), then, with a second argument, what the app wrote there (state.json and its covers).
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WidgetKit

@MainActor
func render(_ family: WidgetFamily, _ entry: ElectraEntry, size: CGSize, to url: URL) -> Bool {
    let view = WidgetContent(family: family, entry: entry)
        .padding(16)
        .frame(width: size.width, height: size.height)
        .background(Palette.ground)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .environment(\.colorScheme, .dark)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    guard let image = renderer.cgImage,
          let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
    CGImageDestinationAddImage(dest, image, nil)
    return CGImageDestinationFinalize(dest)
}

func madeUpCover(_ ground: UIColor, _ disc: UIColor) -> UIImage {
    let size = CGSize(width: 300, height: 300)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
        ground.setFill()
        ctx.fill(CGRect(origin: .zero, size: size))
        disc.setFill()
        ctx.cgContext.fillEllipse(in: CGRect(x: 60, y: 60, width: 180, height: 180))
        ground.setFill()
        ctx.cgContext.fillEllipse(in: CGRect(x: 135, y: 135, width: 30, height: 30))
    }
}

@main
struct WidgetPreview {
    @MainActor
    static func main() {
        let args = CommandLine.arguments
        guard args.count >= 2 else {
            print("usage: widget_preview <out dir> [<widget dir>]")
            exit(2)
        }
        let out = URL(fileURLWithPath: args[1], isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let now = Date()
        let nowMs = now.timeIntervalSince1970 * 1000

        let palette: [(UIColor, UIColor)] = [
            (.init(red: 0.85, green: 0.65, blue: 0.2, alpha: 1), .init(red: 0.15, green: 0.1, blue: 0.05, alpha: 1)),
            (.init(red: 0.12, green: 0.22, blue: 0.4, alpha: 1), .init(red: 0.5, green: 0.75, blue: 1, alpha: 1)),
            (.init(red: 0.55, green: 0.12, blue: 0.12, alpha: 1), .init(red: 1, green: 0.6, blue: 0.5, alpha: 1)),
            (.init(red: 0.15, green: 0.35, blue: 0.2, alpha: 1), .init(red: 0.85, green: 1, blue: 0.3, alpha: 1)),
        ]
        let titles = [("Together Forever", "Rick Astley"), ("Take On Me", "a-ha"), ("Blue Monday", "New Order"),
                      ("Running Up That Hill", "Kate Bush"), ("Everybody Wants to Rule the World", "Tears for Fears"),
                      ("Africa", "TOTO"), ("Sweet Dreams", "Eurythmics"), ("Don't You (Forget About Me)", "Simple Minds")]
        let recents = titles.map { WidgetTrack(title: $0.0, artist: $0.1, cover: nil, link: "electra://widget/open") }
        let recentCovers: [UIImage?] = (0..<recents.count).map { i in i == 5 ? nil : madeUpCover(palette[i % 4].0, palette[i % 4].1) }

        var playing = WidgetState()
        playing.title = "Never Gonna Give You Up"
        playing.artist = "Rick Astley"
        playing.playing = true
        playing.duration = 213_000
        playing.position = 61_000
        playing.positionAt = nowMs
        playing.recents = recents
        var paused = playing
        paused.playing = false
        paused.title = "Whenever You Need Somebody (2022 Remaster)"
        var idle = WidgetState()
        idle.recents = recents

        var cases: [(String, ElectraEntry)] = [
            ("playing", ElectraEntry(date: now, state: playing, cover: madeUpCover(palette[0].0, palette[0].1), recentCovers: recentCovers)),
            ("paused", ElectraEntry(date: now, state: paused, cover: nil, recentCovers: recentCovers)),
            ("idle", ElectraEntry(date: now, state: idle, cover: nil, recentCovers: recentCovers)),
            ("first-run", ElectraEntry(date: now, state: nil, cover: nil, recentCovers: [])),
        ]
        if args.count >= 3 {
            let dir = URL(fileURLWithPath: args[2], isDirectory: true)
            if let state = WidgetStore.load(from: dir) {
                let covers = state.recents.prefix(8).map { WidgetStore.image($0.cover, in: dir, maxSide: 200) }
                cases.append(("app", ElectraEntry(date: now, state: state, cover: WidgetStore.image(state.cover, in: dir),
                                                  recentCovers: Array(covers))))
                print("widget_preview: the app's state: \"\(state.title)\" by \(state.artist), playing \(state.playing), cover \(state.cover ?? "-"), \(state.recents.count) recent")
            } else {
                print("widget_preview: FAILED: no state.json in \(dir.path)")
            }
        }

        // iPad Pro 13" sizes, and the 11" large (one row of recent songs).
        let sizes: [(String, WidgetFamily, CGSize)] = [
            ("small", .systemSmall, CGSize(width: 170, height: 170)),
            ("medium", .systemMedium, CGSize(width: 378, height: 170)),
            ("large", .systemLarge, CGSize(width: 378, height: 378)),
            ("large11", .systemLarge, CGSize(width: 342, height: 342)),
        ]
        var failed = 0
        for (name, entry) in cases {
            for (sizeName, family, size) in sizes {
                let file = out.appendingPathComponent("\(name)-\(sizeName).png")
                if render(family, entry, size: size, to: file) {
                    print("widget_preview: wrote \(file.lastPathComponent)")
                } else {
                    print("widget_preview: FAILED: \(file.lastPathComponent)")
                    failed += 1
                }
            }
        }
        print(failed == 0 ? "widget_preview: ok" : "widget_preview: FAILED: \(failed) images")
        exit(failed == 0 ? 0 : 1)
    }
}
