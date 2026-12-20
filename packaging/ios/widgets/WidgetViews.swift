// Electra's Home Screen widgets: the views (docs/DEVELOPMENT.md 3.96 "Widgets"). The app's look: a near-black ground,
// cream ink, the lime accent. Small: the song with its cover. Medium: the song, its progress and time. Large: the song on
// top, then the recent songs as a grid of covers (two rows of four, one
// on an 11" iPad). With nothing playing: the Electra mark, and the recent songs when
// there are any. A tap opens the app: Now Playing for the song, a recent song plays (its YouTube video id).
// No buttons yet (they need App Intents).
import SwiftUI
import WidgetKit

enum Palette {
    static let ground = Color(red: 15 / 255, green: 15 / 255, blue: 14 / 255)
    static let raised = Color(red: 30 / 255, green: 30 / 255, blue: 27 / 255)
    static let ink = Color(red: 243 / 255, green: 239 / 255, blue: 230 / 255)
    static let muted = Color(red: 156 / 255, green: 154 / 255, blue: 146 / 255)
    static let lime = Color(red: 217 / 255, green: 255 / 255, blue: 63 / 255)
    static let track = Color.white.opacity(0.16)
}

enum Words {
    static var lang: String {
        if let forced = ProcessInfo.processInfo.environment["ELECTRA_WIDGET_LANG"], !forced.isEmpty { return forced }
        return String((Locale.preferredLanguages.first ?? "en").prefix(2))
    }
    private static func pick(_ en: String, _ tr: String, _ az: String) -> String {
        switch lang {
        case "tr": return tr
        case "az": return az
        default: return en
        }
    }
    static var nowPlaying: String { pick("NOW PLAYING", "ŞİMDİ ÇALIYOR", "İNDİ ÇALIR") }
    static var paused: String { pick("PAUSED", "DURAKLATILDI", "DAYANDIRILIB") }
    static var recent: String { pick("Recently played", "Son çalınanlar", "Son dinlənilənlər") }
    static var nothing: String { pick("Nothing playing", "Çalan bir şey yok", "Heç nə çalmır") }
    static var pickSong: String { pick("Open Electra and pick a song", "Electra'yı aç, bir şarkı seç", "Electra-nı aç, mahnı seç") }
    static var gallery: String { pick("The song playing and your recent songs.", "Çalan şarkı ve son çalınanlar.",
                                      "İndi çalan mahnı və son dinlənilənlər.") }
}

struct ElectraEntry: TimelineEntry {
    let date: Date
    let state: WidgetState?
    let cover: UIImage?
    let recentCovers: [UIImage?]
}

enum Links {
    static let nowPlaying = URL(string: "electra://widget/nowplaying")!
    static let open = URL(string: "electra://widget/open")!
    static func of(_ s: String?) -> URL { s.flatMap(URL.init(string:)) ?? open }
}

// ---- parts -------------------------------------------------------------------------------------------------------------

struct Cover: View {
    let image: UIImage?
    let size: CGFloat
    var radius: CGFloat = 10

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    Palette.raised
                    Image(systemName: "music.note").font(.system(size: size * 0.36, weight: .semibold)).foregroundStyle(Palette.lime)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

// The app's mark: a lime disc with a dark notch.
struct Mark: View {
    var size: CGFloat = 34
    var body: some View {
        ZStack {
            Circle().fill(Palette.lime)
            Circle().fill(Palette.ground).frame(width: size * 0.3, height: size * 0.3).offset(x: -size * 0.12, y: size * 0.02)
        }
        .frame(width: size, height: size)
    }
}

struct Status: View {
    let playing: Bool
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: playing ? "waveform" : "pause.fill").font(.system(size: 10, weight: .bold))
            Text(playing ? Words.nowPlaying : Words.paused).font(.system(size: 10, weight: .semibold)).tracking(1.4).lineLimit(1)
        }
        .foregroundStyle(playing ? Palette.lime : Palette.muted)
    }
}

struct ProgressLine: View {
    let state: WidgetState
    let now: Date

    var body: some View {
        if state.playing, state.duration > 0, state.endDate > now, state.startDate < now {
            ProgressView(timerInterval: state.startDate...state.endDate, countsDown: false) {
                EmptyView()
            } currentValueLabel: {
                EmptyView()
            }
            .progressViewStyle(.linear)
            .tint(Palette.lime)
            .labelsHidden()
        } else {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.track)
                    Capsule().fill(state.playing ? Palette.lime : Palette.muted).frame(width: g.size.width * state.fraction(at: now))
                }
            }
            .frame(height: 4)
        }
    }
}

func clock(_ ms: Double) -> String {
    let s = max(0, Int(ms / 1000))
    return String(format: "%d:%02d", s / 60, s % 60)
}

struct Times: View {
    let state: WidgetState
    let now: Date
    var body: some View {
        HStack(spacing: 0) {
            if state.playing, state.duration > 0, state.endDate > now, state.startDate < now {
                Text(state.startDate, style: .timer).monospacedDigit()
            } else {
                Text(clock(state.fraction(at: now) * state.duration)).monospacedDigit()
            }
            Spacer(minLength: 8)
            Text(state.duration > 0 ? clock(state.duration) : "").monospacedDigit()
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Palette.muted)
    }
}

struct SongText: View {
    let state: WidgetState
    var titleSize: CGFloat = 17
    var titleLines = 2
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(state.title).font(.system(size: titleSize, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(titleLines)
            Text(state.artist).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.muted).lineLimit(1)
        }
    }
}

struct RecentTile: View {
    let track: WidgetTrack
    let image: UIImage?
    let side: CGFloat
    var body: some View {
        Link(destination: Links.of(track.link)) {
            VStack(alignment: .leading, spacing: 4) {
                Cover(image: image, size: side, radius: 8)
                Text(track.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                Text(track.artist).font(.system(size: 11)).foregroundStyle(Palette.muted).lineLimit(1)
            }
            .frame(width: side, alignment: .leading)
        }
    }
}

struct EmptyHead: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(Words.nothing).font(.system(size: 17, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(1).minimumScaleFactor(0.8)
            Text(Words.pickSong).font(.system(size: 13)).foregroundStyle(Palette.muted).lineLimit(2)
        }
    }
}

// ---- families ------------------------------------------------------------------------------------------------------------

struct WidgetContent: View {
    let family: WidgetFamily
    let entry: ElectraEntry

    var body: some View {
        let state = entry.state ?? WidgetState()
        switch family {
        case .systemSmall: small(state)
        case .systemMedium: medium(state)
        default: large(state)
        }
    }

    func cover(_ i: Int) -> UIImage? { i < entry.recentCovers.count ? entry.recentCovers[i] : nil }

    @ViewBuilder func small(_ s: WidgetState) -> some View {
        if s.hasTrack {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    Cover(image: entry.cover, size: 68)
                    Spacer(minLength: 4)
                    Image(systemName: s.playing ? "waveform" : "pause.fill").font(.system(size: 14, weight: .bold))
                        .foregroundStyle(s.playing ? Palette.lime : Palette.muted)
                }
                Spacer(minLength: 6)
                SongText(state: s, titleSize: 15, titleLines: 1)
                ProgressLine(state: s, now: entry.date).padding(.top, 8)
            }
            .widgetURL(Links.nowPlaying)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Mark()
                Spacer(minLength: 6)
                EmptyHead()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .widgetURL(Links.open)
        }
    }

    @ViewBuilder func medium(_ s: WidgetState) -> some View {
        if s.hasTrack {
            GeometryReader { g in
                HStack(spacing: 14) {
                    Cover(image: entry.cover, size: g.size.height, radius: 12)
                    VStack(alignment: .leading, spacing: 0) {
                        Status(playing: s.playing)
                        SongText(state: s).padding(.top, 6)
                        Spacer(minLength: 6)
                        ProgressLine(state: s, now: entry.date)
                        Times(state: s, now: entry.date).padding(.top, 5)
                    }
                }
            }
            .widgetURL(Links.nowPlaying)
        } else {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 0) {
                    Mark()
                    Spacer(minLength: 6)
                    EmptyHead()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                if !s.recents.isEmpty {
                    HStack(spacing: 10) {
                        ForEach(Array(s.recents.prefix(2).enumerated()), id: \.offset) { pair in
                            RecentTile(track: pair.element, image: cover(pair.offset), side: 84)
                        }
                    }
                }
            }
            .widgetURL(Links.open)
        }
    }

    @ViewBuilder func large(_ s: WidgetState) -> some View {
        GeometryReader { g in
            let columns = 4
            let gap: CGFloat = 10
            let side = floor((g.size.width - gap * CGFloat(columns - 1)) / CGFloat(columns))
            // Two rows of covers when they fit under the song (the 13" iPad), else one (the 11").
            let rowH = side + 35
            let avail = g.size.height - (s.hasTrack ? 112 : 76) - (s.hasTrack ? 42 : 48)
            let rowCount = avail >= 2 * rowH + gap ? 2 : 1
            VStack(alignment: .leading, spacing: 0) {
                if s.hasTrack {
                    Link(destination: Links.nowPlaying) {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 14) {
                                Cover(image: entry.cover, size: 76, radius: 12)
                                VStack(alignment: .leading, spacing: 0) {
                                    Status(playing: s.playing)
                                    SongText(state: s, titleSize: 17, titleLines: 2).padding(.top, 5)
                                }
                                Spacer(minLength: 0)
                            }
                            ProgressLine(state: s, now: entry.date).padding(.top, 12)
                            Times(state: s, now: entry.date).padding(.top, 5)
                        }
                    }
                } else {
                    HStack(spacing: 14) {
                        Mark(size: 44)
                        EmptyHead()
                    }
                    .frame(height: 76, alignment: .leading)
                }
                Text(Words.recent).font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.ink)
                    .padding(.top, s.hasTrack ? 16 : 22).padding(.bottom, 10)
                if s.recents.isEmpty {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.raised)
                        .overlay(Image(systemName: "music.note.list").font(.system(size: 28)).foregroundStyle(Palette.muted))
                        .frame(maxHeight: .infinity)
                } else {
                    let rows = Array(s.recents.prefix(columns * rowCount).enumerated())
                    VStack(alignment: .leading, spacing: gap) {
                        ForEach(0..<rowCount, id: \.self) { r in
                            HStack(spacing: gap) {
                                ForEach(rows.filter { $0.offset / columns == r }, id: \.offset) { pair in
                                    RecentTile(track: pair.element, image: cover(pair.offset), side: side)
                                }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .widgetURL(Links.open)
    }
}
