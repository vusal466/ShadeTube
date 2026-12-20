// Electra's widget extension (PlugIns/ElectraWidgets.appex, built by src/app/CMakeLists.txt, packed by
// packaging/ios/make-ipa.sh): one widget, small / medium / large (WidgetViews.swift), on what the app shares
// (WidgetData.swift). The app reloads it when the song, its state or its cover changes (WidgetReload_ios.swift); the
// timeline also ends when the playing song would, and every 30 minutes.
import SwiftUI
import WidgetKit

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> ElectraEntry {
        ElectraEntry(date: Date(), state: nil, cover: nil, recentCovers: [])
    }

    func getSnapshot(in context: Context, completion: @escaping (ElectraEntry) -> Void) {
        completion(entry(at: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ElectraEntry>) -> Void) {
        let now = Date()
        let e = entry(at: now)
        var next = now.addingTimeInterval(30 * 60)
        if let s = e.state, s.playing, s.duration > 0, s.endDate > now { next = min(next, s.endDate.addingTimeInterval(2)) }
        completion(Timeline(entries: [e], policy: .after(next)))
    }

    private func entry(at date: Date) -> ElectraEntry {
        let dir = WidgetStore.folder()
        let state = WidgetStore.load(from: dir)
        let recents = (state?.recents ?? []).prefix(8).map { WidgetStore.image($0.cover, in: dir, maxSide: 200) }
        return ElectraEntry(date: date, state: state, cover: WidgetStore.image(state?.cover, in: dir), recentCovers: Array(recents))
    }
}

struct ElectraWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ElectraEntry
    var body: some View {
        WidgetContent(family: family, entry: entry)
            .containerBackground(Palette.ground, for: .widget)
    }
}

struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "az.electra.nowplaying", provider: Provider()) { entry in
            ElectraWidgetView(entry: entry)
        }
        .configurationDisplayName("Electra")
        .description(Words.gallery)
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct ElectraWidgets: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
    }
}
