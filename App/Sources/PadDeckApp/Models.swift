import SwiftUI

struct PadAction: Identifiable, Codable {
    var id: String
    let title: String
    let symbol: String
    let tintName: String
    var iconBase64: String?
    var bundleID: String?
    var appName: String?
    var commandID: String?

    var tint: Color {
        switch tintName {
        case "blue": .actionBlue
        case "green": .actionGreen
        case "rose": .actionRose
        case "gold": .actionGold
        case "violet": .actionViolet
        default: .actionSlate
        }
    }

    static let sampleActions: [PadAction] = [
        .init(id: "slot-01", title: "Safari", symbol: "safari.fill", tintName: "blue", commandID: "open-safari"),
        .init(id: "slot-02", title: "YouTube", symbol: "play.rectangle.fill", tintName: "rose", commandID: "open-youtube"),
        .init(id: "slot-03", title: "YouTube Music", symbol: "music.note", tintName: "rose", commandID: "open-youtube-music"),
        .init(id: "slot-04", title: "Xcode", symbol: "hammer.fill", tintName: "violet", commandID: "open-xcode"),
        .init(id: "slot-05", title: "Terminal", symbol: "terminal.fill", tintName: "green", commandID: "open-terminal"),
        .init(id: "slot-06", title: "Music", symbol: "music.note", tintName: "rose", commandID: "open-music"),
        .init(id: "slot-07", title: "Notes", symbol: "note.text", tintName: "gold", commandID: "open-notes"),
        .init(id: "slot-08", title: "Focus", symbol: "moon.fill", tintName: "violet", commandID: "shortcut-focus"),
        .init(id: "slot-09", title: "Finder", symbol: "folder.fill", tintName: "blue", commandID: "open-finder"),
        .init(id: "slot-10", title: "ChatGPT", symbol: "sparkles", tintName: "green", commandID: "open-chatgpt"),
        .init(id: "slot-11", title: "Lock", symbol: "lock.fill", tintName: "rose", commandID: "lock-screen"),
        .init(id: "slot-12", title: "Display", symbol: "display", tintName: "gold", commandID: "sleep-display"),
        .init(id: "slot-13", title: "Studio", symbol: "video.badge.waveform.fill", tintName: "rose", commandID: "open-youtube-studio"),
        .init(id: "slot-14", title: "Mail", symbol: "envelope.fill", tintName: "blue", commandID: "open-mail"),
        .init(id: "slot-15", title: "Calendar", symbol: "calendar", tintName: "green", commandID: "open-calendar"),
        .init(id: "slot-16", title: "Photos", symbol: "photo.fill", tintName: "gold", commandID: "open-photos"),
        .init(id: "slot-17", title: "Settings", symbol: "gearshape.fill", tintName: "violet", commandID: "open-settings"),
        .init(id: "slot-18", title: "App Store", symbol: "a.circle.fill", tintName: "blue", commandID: "open-app-store")
    ]
}

struct MediaState: Codable {
    var title: String
    var artist: String
    var source: String
    var artworkURL: String?
    var sourceURL: String?
    var isPlaying: Bool
    var elapsedSeconds: Double
    var durationSeconds: Double
    var recommendations: [RecommendedTrack]
    var volume: Double // 💡 추가: 맥의 실제 볼륨 상태

    var progress: Double {
        guard elapsedSeconds.isFinite, durationSeconds.isFinite, durationSeconds > 0 else { return 0 }
        let value = elapsedSeconds / durationSeconds
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }

    static let placeholder = MediaState(
        title: "Nothing Playing",
        artist: "Open YouTube Music or Music",
        source: "PadDeck",
        artworkURL: nil,
        sourceURL: nil,
        isPlaying: false,
        elapsedSeconds: 0,
        durationSeconds: 240,
        recommendations: RecommendedTrack.sampleTracks,
        volume: 0.48 // 💡 추가
    )
}

struct CalendarEvent: Identifiable, Codable {
    let id: String
    let title: String
    let calendar: String
    let startTime: String
    let dayBadge: String
    let isAllDay: Bool

    static let placeholders: [CalendarEvent] = [
        .init(id: "empty-1", title: "No upcoming events", calendar: "", startTime: "Today", dayBadge: "-", isAllDay: true)
    ]
}

struct RecommendedTrack: Identifiable, Codable {
    let id: String
    let title: String
    let artist: String
    let symbol: String
    let colorNames: [String]

    var shortTitle: String {
        title.components(separatedBy: " ").prefix(2).joined(separator: " ")
    }

    var colors: [Color] {
        colorNames.map(Color.namedCover)
    }

    static let sampleTracks: [RecommendedTrack] = [
        .init(id: "rec-1", title: "Your Mix", artist: "YouTube Music", symbol: "play.rectangle.fill", colorNames: ["coral", "indigo"]),
        .init(id: "rec-2", title: "Replay Queue", artist: "Because you listened", symbol: "repeat", colorNames: ["mint", "navy"]),
        .init(id: "rec-3", title: "Late Night Radio", artist: "Recommended", symbol: "dot.radiowaves.left.and.right", colorNames: ["gold", "plum"]),
        .init(id: "rec-4", title: "Similar Tracks", artist: "More like this", symbol: "sparkles", colorNames: ["sky", "ink"])
    ]
}

enum ConnectionStatus {
    case searching
    case connected(String)
    case failed

    var title: String {
        switch self {
        case .searching: "Searching Mac"
        case .connected(let name): name
        case .failed: "Offline"
        }
    }

    var color: Color {
        switch self {
        case .searching: .yellow
        case .connected: .green
        case .failed: .red
        }
    }

    var isOffline: Bool {
        if case .failed = self { return true }
        return false
    }

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

extension Color {
    static let deckBackground = Color(red: 0.055, green: 0.063, blue: 0.078)
    static let tile = Color(red: 0.105, green: 0.122, blue: 0.145)
    static let transport = Color(red: 0.13, green: 0.145, blue: 0.17)
    static let panelA = Color(red: 0.14, green: 0.22, blue: 0.34)
    static let panelB = Color(red: 0.08, green: 0.15, blue: 0.22)
    static let actionBlue = Color(red: 0.12, green: 0.39, blue: 0.76)
    static let actionGreen = Color(red: 0.04, green: 0.50, blue: 0.39)
    static let actionRose = Color(red: 0.78, green: 0.20, blue: 0.35)
    static let actionGold = Color(red: 0.82, green: 0.54, blue: 0.17)
    static let actionViolet = Color(red: 0.42, green: 0.30, blue: 0.78)
    static let actionSlate = Color(red: 0.22, green: 0.28, blue: 0.34)
    static let coverCoral = Color(red: 0.93, green: 0.33, blue: 0.29)
    static let coverIndigo = Color(red: 0.22, green: 0.24, blue: 0.70)
    static let coverMint = Color(red: 0.12, green: 0.74, blue: 0.58)
    static let coverNavy = Color(red: 0.04, green: 0.11, blue: 0.24)
    static let coverGold = Color(red: 0.95, green: 0.68, blue: 0.25)
    static let coverPlum = Color(red: 0.36, green: 0.18, blue: 0.44)
    static let coverSky = Color(red: 0.18, green: 0.56, blue: 0.90)
    static let coverInk = Color(red: 0.04, green: 0.05, blue: 0.09)

    static func deckBackground(light: Bool) -> Color {
        light ? Color(red: 0.93, green: 0.94, blue: 0.965) : .deckBackground
    }

    static func deckTile(light: Bool) -> Color {
        light ? Color.white : .tile
    }

    static func deckPrimary(light: Bool) -> Color {
        light ? Color(red: 0.08, green: 0.09, blue: 0.12) : .white
    }

    static func deckSecondary(light: Bool) -> Color {
        light ? Color(red: 0.35, green: 0.38, blue: 0.44) : .white.opacity(0.54)
    }

    static func deckControlFill(light: Bool) -> Color {
        light ? Color.black.opacity(0.06) : Color.white.opacity(0.08)
    }

    static func namedCover(_ name: String) -> Color {
        switch name {
        case "coral": .coverCoral
        case "indigo": .coverIndigo
        case "mint": .coverMint
        case "navy": .coverNavy
        case "gold": .coverGold
        case "plum": .coverPlum
        case "sky": .coverSky
        case "ink": .coverInk
        default: .actionSlate
        }
    }
}
