import AppKit
import Foundation
import Network

let port: UInt16 = 17321
let agent = PadDeckAgent(port: port)
try agent.start()
RunLoop.main.run()

final class PadDeckAgent: @unchecked Sendable {
    private let port: UInt16
    private let queue = DispatchQueue(label: "dev.codex.PadDeckAgent.network")
    private let mediaQueue = DispatchQueue(label: "dev.codex.PadDeckAgent.media")
    private let mediaLock = NSLock()
    private var listener: NWListener?
    private var netService: NetService?
    private var mediaRefreshTimer: DispatchSourceTimer?
    private var launchDate = Date()
    private var cachedInstalledApps: [PadAction] = []
    private var cachedActions: [PadAction] = []
    private var cachedMediaState = MediaState(
        title: "Nothing Playing",
        artist: "Open YouTube Music or Music",
        source: "PadDeck",
        artworkURL: nil,
        sourceURL: nil,
        isPlaying: false,
        elapsedSeconds: 0,
        durationSeconds: 214,
        recommendations: [],
        volume: 0.48
    )
    private var cachedMediaSampleDate = Date()
    private var lastNonIdleMediaDate = Date.distantPast
    private let mediaBrowsers = ["Safari"]
    private let staleMediaGraceInterval: TimeInterval = 8

    init(port: UInt16) {
        self.port = port
    }

    func start() throws {
        let listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
        listener.stateUpdateHandler = { state in
            print("PadDeckAgent listener state: \(state)")
        }
        listener.newConnectionHandler = { connection in
            connection.start(queue: self.queue)
            self.receive(on: connection)
        }
        listener.start(queue: queue)
        self.listener = listener

        let service = NetService(domain: "local.", type: "_paddeck._tcp.", name: Host.current().localizedName ?? "PadDeck Mac", port: Int32(port))
        service.publish()
        self.netService = service

        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.refreshInstalledAppCache()
        }
        startMediaCacheLoop()
        print("PadDeckAgent listening on :\(port)")
    }

    private func refreshInstalledAppCache() {
        cachedInstalledApps = loadInstalledApps()
        cachedActions = Array(cachedInstalledApps.prefix(18))
    }

    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, error in
            guard error == nil, let data, let request = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }

            let firstLine = request.components(separatedBy: "\r\n").first ?? ""
            let parts = firstLine.split(separator: " ")
            let path = parts.count > 1 ? String(parts[1]) : "/"
            let body = self.handle(path: path)
            self.respond(body: body, connection: connection)
        }
    }

    private func handle(path: String) -> String {
        let components = URLComponents(string: "http://paddeck.local\(path)")
        let route = components?.path ?? path
        let queryItems = components?.queryItems ?? []

        switch route {
        case "/health":
            return #"{"ok":true}"#
        case "/actions":
            return encoded(cachedActions)
        case "/apps":
            return encoded(cachedInstalledApps)
        case "/media/nowplaying":
            return encoded(cachedNowPlaying())
        case "/calendar/upcoming":
            return encoded(upcomingCalendarEvents())
        case "/media/playpause":
            if !controlYouTube("playpause") { runMediaKey(16) }
            toggleCachedPlayback()
            requestMediaCacheRefresh()
            return #"{"ok":true,"command":"playpause"}"#
        case "/media/previous":
            if !controlYouTube("previous") { runMediaKey(18) }
            requestMediaCacheRefresh()
            return #"{"ok":true,"command":"previous"}"#
        case "/media/next":
            if !controlYouTube("next") { runMediaKey(17) }
            requestMediaCacheRefresh()
            return #"{"ok":true,"command":"next"}"#
        case "/media/seek":
            seekMedia(to: queryItems.doubleValue(named: "progress") ?? 0)
            setCachedPlaybackProgress(queryItems.doubleValue(named: "progress") ?? 0)
            requestMediaCacheRefresh()
            return #"{"ok":true,"command":"seek"}"#
        case "/media/volume":
            setMediaVolume(queryItems.doubleValue(named: "level") ?? 0.5)
            return #"{"ok":true,"command":"volume"}"#
        case "/media/like":
            return likeCurrentMedia() ? #"{"ok":true,"command":"like"}"# : #"{"ok":false,"command":"like"}"#
        case "/media/open-current":
            return openCurrentMediaSource() ? #"{"ok":true,"command":"open_current"}"# : #"{"ok":false,"command":"open_current"}"#
        default:
            if route.hasPrefix("/actions/") {
                return runAction(id: String(route.dropFirst("/actions/".count)))
            }
            if route.hasPrefix("/media/play/") {
                return #"{"ok":true,"command":"favorite"}"#
            }
            return #"{"ok":false,"error":"unknown_path"}"#
        }
    }

    private func runAction(id: String) -> String {
        if id.hasPrefix("open-bundle:") {
            let bundleID = String(id.dropFirst("open-bundle:".count))
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                NSWorkspace.shared.open(url)
                return #"{"ok":true,"command":"open_bundle"}"#
            }
            return #"{"ok":false,"error":"bundle_not_found"}"#
        }

        switch id {
        case "open-safari":
            openApp("Safari")
        case "open-xcode":
            openApp("Xcode")
        case "open-terminal":
            openApp("Terminal")
        case "open-music":
            openApp("Music")
        case "open-youtube":
            openAppNamedThenURL(["YouTube"], fallback: "https://www.youtube.com/")
        case "open-youtube-music":
            openAppNamedThenURL(["Youtube Music", "YouTube Music"], fallback: "https://music.youtube.com/")
        case "open-youtube-studio":
            openURLSchemeThenFallback(primary: "youtube://studio.youtube.com", fallback: "https://studio.youtube.com/")
        case "open-notes":
            openApp("Notes")
        case "open-mail":
            openApp("Mail")
        case "open-calendar":
            openApp("Calendar")
        case "open-photos":
            openApp("Photos")
        case "open-settings":
            openBundleThenURL("com.apple.systempreferences", fallback: "x-apple.systempreferences:")
        case "open-app-store":
            openApp("App Store")
        case "open-finder":
            NSWorkspace.shared.activateFileViewerSelecting([])
        case "lock-screen":
            runShell("/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession", arguments: ["-suspend"])
        case "sleep-display":
            runShell("/usr/bin/pmset", arguments: ["displaysleepnow"])
        case "shortcut-focus":
            runShell("/usr/bin/shortcuts", arguments: ["run", "Focus"])
        case "open-chatgpt":
            NSWorkspace.shared.open(URL(string: "https://chatgpt.com")!)
        default:
            return #"{"ok":false,"error":"unknown_action"}"#
        }

        return #"{"ok":true,"command":"action"}"#
    }

    private func loadInstalledApps() -> [PadAction] {
        let roots = [
            URL(fileURLWithPath: "/Applications"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
            URL(fileURLWithPath: "/System/Applications"),
            URL(fileURLWithPath: "/System/Applications/Utilities"),
            URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications"),
            URL(fileURLWithPath: "/System/Library/CoreServices"),
            URL(fileURLWithPath: "/System/Library/CoreServices/Applications")
        ]

        let priorityURLs = [
            URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"),
            URL(fileURLWithPath: "/Applications/Safari.app"),
            appURL(named: "YouTube"),
            appURL(named: "Youtube Music"),
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.AppStore"),
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences")
        ].compactMap { $0 }

        let urls = roots.flatMap { root -> [URL] in
            guard let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isApplicationKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else {
                return []
            }
            return enumerator.compactMap { item -> URL? in
                guard let url = item as? URL, url.pathExtension == "app" else { return nil }
                return url
            }
        }

        var seen = Set<String>()
        return (priorityURLs + urls)
            .compactMap { url -> PadAction? in
                let resolvedURL = url.resolvingSymlinksInPath()
                guard let bundle = Bundle(url: resolvedURL) ?? Bundle(url: url) else { return nil }
                let bundleID = bundle.bundleIdentifier ?? url.deletingPathExtension().lastPathComponent
                guard seen.insert(bundleID).inserted else { return nil }
                let displayName = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                let bundleName = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
                let appName = displayName ?? bundleName ?? url.deletingPathExtension().lastPathComponent
                return PadAction(
                    id: "open-bundle:\(bundleID)",
                    title: appName,
                    symbol: "app.fill",
                    tintName: "blue",
                    bundleID: bundleID,
                    appName: appName,
                    iconBase64: iconBase64(bundleID: bundleID, appName: appName, appURL: resolvedURL)
                )
            }
    }

    private func startMediaCacheLoop() {
        mediaQueue.async { [weak self] in
            self?.refreshMediaCache()
        }

        let timer = DispatchSource.makeTimerSource(queue: mediaQueue)
        timer.schedule(deadline: .now() + .milliseconds(900), repeating: .milliseconds(900), leeway: .milliseconds(120))
        timer.setEventHandler { [weak self] in
            self?.refreshMediaCache()
        }
        timer.resume()
        mediaRefreshTimer = timer
    }

    private func requestMediaCacheRefresh() {
        mediaQueue.asyncAfter(deadline: .now() + .milliseconds(350)) { [weak self] in
            self?.refreshMediaCache()
        }
    }

    private func refreshMediaCache() {
        let state = withCurrentVolume(nowPlaying())
        let now = Date()

        mediaLock.lock()
        let previousState = cachedMediaState
        let previousSampleDate = cachedMediaSampleDate
        let shouldHoldPreviousMedia =
            isIdleMedia(state)
            && !isIdleMedia(previousState)
            && now.timeIntervalSince(lastNonIdleMediaDate) < staleMediaGraceInterval

        if isIdleMedia(state) {
            if shouldHoldPreviousMedia {
                cachedMediaState = MediaState(
                    title: previousState.title,
                    artist: previousState.artist,
                    source: previousState.source,
                    artworkURL: previousState.artworkURL,
                    sourceURL: previousState.sourceURL,
                    isPlaying: previousState.isPlaying,
                    elapsedSeconds: previousState.elapsedSeconds,
                    durationSeconds: previousState.durationSeconds,
                    recommendations: previousState.recommendations,
                    volume: state.volume
                )
                cachedMediaSampleDate = previousSampleDate
            } else {
                cachedMediaState = state
                cachedMediaSampleDate = now
            }
        } else {
            lastNonIdleMediaDate = now
            cachedMediaState = state
            cachedMediaSampleDate = now
        }
        mediaLock.unlock()
    }

    private func isIdleMedia(_ state: MediaState) -> Bool {
        state.source == "PadDeck" || state.title == "Nothing Playing"
    }

    private func cachedNowPlaying() -> MediaState {
        mediaLock.lock()
        let state = cachedMediaState
        let sampleDate = cachedMediaSampleDate
        mediaLock.unlock()

        guard state.isPlaying else { return state }
        let age = max(Date().timeIntervalSince(sampleDate), 0)
        let elapsed = min(max(state.elapsedSeconds + age, 0), max(state.durationSeconds, 0))
        return MediaState(
            title: state.title,
            artist: state.artist,
            source: state.source,
            artworkURL: state.artworkURL,
            sourceURL: state.sourceURL,
            isPlaying: state.isPlaying,
            elapsedSeconds: elapsed,
            durationSeconds: state.durationSeconds,
            recommendations: state.recommendations,
            volume: state.volume
        )
    }

    private func toggleCachedPlayback() {
        mediaLock.lock()
        let state = cachedMediaState
        cachedMediaState = MediaState(
            title: state.title,
            artist: state.artist,
            source: state.source,
            artworkURL: state.artworkURL,
            sourceURL: state.sourceURL,
            isPlaying: !state.isPlaying,
            elapsedSeconds: state.elapsedSeconds,
            durationSeconds: state.durationSeconds,
            recommendations: state.recommendations,
            volume: state.volume
        )
        cachedMediaSampleDate = Date()
        mediaLock.unlock()
    }

    private func setCachedPlaybackProgress(_ progress: Double) {
        mediaLock.lock()
        let state = cachedMediaState
        let clamped = min(max(progress, 0), 1)
        cachedMediaState = MediaState(
            title: state.title,
            artist: state.artist,
            source: state.source,
            artworkURL: state.artworkURL,
            sourceURL: state.sourceURL,
            isPlaying: state.isPlaying,
            elapsedSeconds: state.durationSeconds * clamped,
            durationSeconds: state.durationSeconds,
            recommendations: state.recommendations,
            volume: state.volume
        )
        cachedMediaSampleDate = Date()
        mediaLock.unlock()
    }

    private func withCurrentVolume(_ state: MediaState) -> MediaState {
        MediaState(
            title: state.title,
            artist: state.artist,
            source: state.source,
            artworkURL: state.artworkURL,
            sourceURL: state.sourceURL,
            isPlaying: state.isPlaying,
            elapsedSeconds: state.elapsedSeconds,
            durationSeconds: state.durationSeconds,
            recommendations: state.recommendations,
            volume: currentSystemVolume()
        )
    }

    private func nowPlaying() -> MediaState {
        if let music = musicNowPlaying() {
            return music
        }

        if let youtube = youtubeNowPlaying() {
            return youtube
        }

        let elapsed = Date().timeIntervalSince(launchDate).truncatingRemainder(dividingBy: 214)
        return MediaState(
            title: "Nothing Playing",
            artist: "Open YouTube Music or Music",
            source: "PadDeck",
            artworkURL: nil,
            sourceURL: nil,
            isPlaying: false,
            elapsedSeconds: elapsed,
            durationSeconds: 214,
            recommendations: recommendations(seed: "idle"),
            volume: 0.48
        )
    }

    private func musicNowPlaying() -> MediaState? {
        let script = """
        tell application "Music"
          if it is running and player state is not stopped then
            set trackName to name of current track
            set artistName to artist of current track
            set playerPos to player position
            set trackTime to duration of current track
            set playState to player state as text
            return trackName & linefeed & artistName & linefeed & playerPos & linefeed & trackTime & linefeed & playState
          end if
        end tell
        """

        guard let output = runAppleScriptReturning(script, timeout: 1.2) else { return nil }
        let lines = output.components(separatedBy: "\n")
        guard lines.count >= 5 else { return nil }
        let title = lines[0].isEmpty ? "Unknown Track" : lines[0]
        let artist = lines[1].isEmpty ? "Music" : lines[1]
        let elapsed = Double(lines[2]) ?? 0
        let duration = Double(lines[3]) ?? 240

        return MediaState(
            title: title,
            artist: artist,
            source: "Music",
            artworkURL: nil,
            sourceURL: nil,
            isPlaying: lines[4].lowercased().contains("playing"),
            elapsedSeconds: elapsed,
            durationSeconds: duration,
            recommendations: recommendations(seed: title),
            volume: 0.48
        )
    }

    private func youtubeNowPlaying() -> MediaState? {
        for browser in mediaBrowsers {
            if let info = browserYouTubeInfo(browserName: browser) {
                return MediaState(
                    title: cleanedYouTubeTitle(info.title),
                    artist: info.uploader.isEmpty ? browser : info.uploader,
                    source: info.url.lowercased().contains("music.youtube.com") ? "YouTube Music" : "YouTube",
                    artworkURL: youtubeArtworkURL(from: info.url),
                    sourceURL: info.url,
                    isPlaying: !info.paused,
                    elapsedSeconds: info.currentTime,
                    durationSeconds: info.duration > 0 ? info.duration : 245,
                    recommendations: recommendations(seed: info.title),
                    volume: 0.48
                )
            }
        }
        return nil
    }

    private func browserYouTubeInfo(browserName: String) -> YouTubeInfo? {
        guard let raw = browserYouTubeRawInfo(browserName: browserName) else { return nil }
        let parts = raw.components(separatedBy: "\n")
        guard parts.count >= 5 else { return nil }
        let currentTime = Double(parts[2]) ?? Date().timeIntervalSince(launchDate).truncatingRemainder(dividingBy: 245)
        let duration = Double(parts[3]) ?? 245
        return YouTubeInfo(
            title: parts[0],
            url: parts[1],
            currentTime: currentTime.isFinite ? currentTime : 0,
            duration: duration.isFinite && duration > 0 ? duration : 245,
            paused: parts[4] == "true",
            uploader: parts.count > 5 ? parts[5] : ""
        )
    }

    private func browserYouTubeRawInfo(browserName: String) -> String? {
        let script: String
        let js = """
        (function() {
          const v = document.querySelector('video');
          const uploader =
            document.querySelector('#owner #channel-name a')?.textContent ||
            document.querySelector('ytd-video-owner-renderer a.yt-simple-endpoint')?.textContent ||
            document.querySelector('.ytmusic-player-bar .subtitle')?.textContent ||
            document.querySelector('yt-formatted-string.byline')?.textContent ||
            '';
          return [document.title, location.href, v ? v.currentTime : 0, v ? v.duration : 0, v ? v.paused : true, uploader.trim()].join('\\n');
        })()
        """

        if browserName == "Safari" {
            script = """
            tell application "Safari"
              if it is running then
                repeat with w in windows
                  repeat with t in tabs of w
                    set tabURL to URL of t
                    if (tabURL contains "youtube.com") or (tabURL contains "music.youtube.com") then
                      try
                        return do JavaScript "\(escapedForAppleScript(js))" in t
                      on error
                        return (name of t) & linefeed & tabURL & linefeed & "0" & linefeed & "245" & linefeed & "false" & linefeed
                      end try
                    end if
                  end repeat
                end repeat
              end if
            end tell
            """
        } else {
            script = """
            tell application "\(browserName)"
              if it is running then
                repeat with w in windows
                  repeat with t in tabs of w
                    set tabURL to URL of t
                    if (tabURL contains "youtube.com") or (tabURL contains "music.youtube.com") then
                      try
                        return execute javascript "\(escapedForAppleScript(js))" in t
                      on error
                        return (title of t) & linefeed & tabURL & linefeed & "0" & linefeed & "245" & linefeed & "false" & linefeed
                      end try
                    end if
                  end repeat
                end repeat
              end if
            end tell
            """
        }

        guard let value = runAppleScriptReturning(script, timeout: 2.0), !value.isEmpty else { return nil }
        return value
    }

    private func controlYouTube(_ command: String) -> Bool {
        for browser in mediaBrowsers {
            if runYouTubeControl(command, browserName: browser) {
                return true
            }
        }
        return false
    }

    private func runYouTubeControl(_ command: String, browserName: String) -> Bool {
        let jsCommand: String
        switch command {
        case "next":
            jsCommand = "(function(){ var player = document.querySelector('#movie_player'); if (player && typeof player.nextVideo === 'function') { player.nextVideo(); return 'ok'; } var b = document.querySelector('.next-button, .ytp-next-button'); if (!b) return 'miss'; b.click(); return 'ok'; })();"
        case "previous":
            jsCommand = "(function(){ var player = document.querySelector('#movie_player'); if (player && typeof player.previousVideo === 'function') { player.previousVideo(); return 'ok'; } var b = document.querySelector('.previous-button, .ytp-prev-button'); if (!b) return 'miss'; b.click(); return 'ok'; })();"
        default:
            jsCommand = "(function(){ var player = document.querySelector('#movie_player'); var v = document.querySelector('video'); if (player && v) { if (v.paused && typeof player.playVideo === 'function') { player.playVideo(); return 'ok'; } if (!v.paused && typeof player.pauseVideo === 'function') { player.pauseVideo(); return 'ok'; } } if (!v) return 'miss'; if (v.paused) { v.play(); } else { v.pause(); } return 'ok'; })();"
        }

        let script: String
        if browserName == "Safari" {
            script = """
            tell application "Safari"
              if it is running then
                repeat with w in windows
                  repeat with t in tabs of w
                    set tabURL to URL of t
                    if (tabURL contains "youtube.com") or (tabURL contains "music.youtube.com") then
                      set jsResult to do JavaScript "\(escapedForAppleScript(jsCommand))" in t
                      return jsResult as text
                    end if
                  end repeat
                end repeat
              end if
            end tell
            """
        } else {
            script = """
            tell application "\(browserName)"
              if it is running then
                repeat with w in windows
                  repeat with t in tabs of w
                    set tabURL to URL of t
                    if (tabURL contains "youtube.com") or (tabURL contains "music.youtube.com") then
                      set jsResult to execute javascript "\(escapedForAppleScript(jsCommand))" in t
                      return jsResult as text
                    end if
                  end repeat
                end repeat
              end if
            end tell
            """
        }

        let result = runAppleScriptReturning(script, timeout: 1.5)?.lowercased()
        return result == "ok" || result == "true" || result == "1"
    }

    private func seekMedia(to progress: Double) {
        let clamped = min(max(progress, 0), 1)
        if seekYouTube(to: clamped) {
            return
        }

        let script = """
        tell application "Music"
          if it is running and player state is not stopped then
            set player position to (duration of current track) * \(clamped)
          end if
        end tell
        """
        _ = runAppleScriptReturning(script, timeout: 1.5)
    }

    private func setMediaVolume(_ level: Double) {
        let clamped = min(max(level, 0), 1)
        let outputVolume = Int(clamped * 100)
        let script = "set volume output volume \(outputVolume)"
        _ = runAppleScriptReturning(script, timeout: 1.0)

        mediaLock.lock()
        let state = cachedMediaState
        cachedMediaState = MediaState(
            title: state.title,
            artist: state.artist,
            source: state.source,
            artworkURL: state.artworkURL,
            sourceURL: state.sourceURL,
            isPlaying: state.isPlaying,
            elapsedSeconds: state.elapsedSeconds,
            durationSeconds: state.durationSeconds,
            recommendations: state.recommendations,
            volume: clamped
        )
        cachedMediaSampleDate = Date()
        mediaLock.unlock()
    }

    private func currentSystemVolume() -> Double {
        let script = "output volume of (get volume settings)"
        guard let output = runAppleScriptReturning(script, timeout: 0.7),
              let percent = Double(output) else {
            return cachedMediaState.volume
        }
        return min(max(percent / 100, 0), 1)
    }

    private func seekYouTube(to progress: Double) -> Bool {
        runYouTubeJavaScript("""
        (function(){
          const v = document.querySelector('video');
          if (!v || !Number.isFinite(v.duration)) return false;
          v.currentTime = v.duration * \(progress);
          return true;
        })();
        """)
    }

    private func setYouTubeVolume(_ level: Double) -> Bool {
        runYouTubeJavaScript("""
        (function(){
          const level = \(level);
          const percent = Math.round(level * 100);
          const player = document.querySelector('#movie_player');
          const v = document.querySelector('video');
          if (player && typeof player.setVolume === 'function') {
            if (typeof player.unMute === 'function') player.unMute();
            player.setVolume(percent);
            if (v) {
              v.muted = false;
              v.volume = level;
            }
            return 'ok';
          }
          if (!v) return 'miss';
          v.volume = level;
          v.muted = false;
          return 'ok';
        })();
        """)
    }

    private func runYouTubeJavaScript(_ javaScript: String) -> Bool {
        for browser in mediaBrowsers {
            if runJavaScriptOnYouTube(javaScript, browserName: browser) {
                return true
            }
        }
        return false
    }

    private func runJavaScriptOnYouTube(_ javaScript: String, browserName: String) -> Bool {
        let script: String
        if browserName == "Safari" {
            script = """
            tell application "Safari"
              if it is running then
                repeat with w in windows
                  repeat with t in tabs of w
                    set tabURL to URL of t
                    if (tabURL contains "youtube.com") or (tabURL contains "music.youtube.com") then
                      set jsResult to do JavaScript "\(escapedForAppleScript(javaScript))" in t
                      return jsResult as text
                    end if
                  end repeat
                end repeat
              end if
            end tell
            """
        } else {
            script = """
            tell application "\(browserName)"
              if it is running then
                repeat with w in windows
                  repeat with t in tabs of w
                    set tabURL to URL of t
                    if (tabURL contains "youtube.com") or (tabURL contains "music.youtube.com") then
                      set jsResult to execute javascript "\(escapedForAppleScript(javaScript))" in t
                      return jsResult as text
                    end if
                  end repeat
                end repeat
              end if
            end tell
            """
        }

        guard let result = runAppleScriptReturning(script, timeout: 1.5)?.lowercased() else { return false }
        return result == "ok" || result == "true" || result == "1"
    }

    private func cleanedYouTubeTitle(_ title: String) -> String {
        title
            .replacingOccurrences(of: " - YouTube Music", with: "")
            .replacingOccurrences(of: " - YouTube", with: "")
            .replacingOccurrences(of: "YouTube Music", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func recommendations(seed: String) -> [RecommendedTrack] {
        [
            RecommendedTrack(id: "rec-mix", title: "Your Mix", artist: "From YouTube Music", symbol: "play.rectangle.fill", colorNames: ["coral", "indigo"]),
            RecommendedTrack(id: "rec-radio", title: "\(seed.isEmpty ? "Current" : "Similar") Radio", artist: "Recommended next", symbol: "dot.radiowaves.left.and.right", colorNames: ["mint", "navy"]),
            RecommendedTrack(id: "rec-live", title: "Live Versions", artist: "Because you watched", symbol: "waveform", colorNames: ["gold", "plum"]),
            RecommendedTrack(id: "rec-night", title: "Late Night Queue", artist: "Autoplay", symbol: "moon.stars.fill", colorNames: ["sky", "ink"])
        ]
    }

    private func upcomingCalendarEvents() -> [CalendarEvent] {
        let isCalendarRunning = NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == "com.apple.iCal"
        }
        guard isCalendarRunning else {
            return [CalendarEvent(id: "empty", title: "No upcoming events", calendar: "Calendar", startTime: "Today", dayBadge: "TODAY", isAllDay: true)]
        }

        let script = """
        set nowDate to current date
        set todayStart to nowDate - (time of nowDate)
        set endDate to nowDate + (7 * days)
        set output to ""
        tell application "Calendar"
          repeat with c in calendars
            try
              set matches to every event of c whose start date is greater than or equal to nowDate and start date is less than endDate
              repeat with e in matches
                set eventTitle to summary of e
                set calendarName to name of c
                set eventStart to start date of e
                set eventTime to time string of eventStart
                set eventDayStart to eventStart - (time of eventStart)
                set daysAway to (eventDayStart - todayStart) div days
                set allDayFlag to allday event of e
                set output to output & eventTitle & "||" & calendarName & "||" & eventTime & "||" & daysAway & "||" & allDayFlag & linefeed
              end repeat
            end try
          end repeat
        end tell
        return output
        """

        guard let output = runAppleScriptReturning(script, timeout: 2), !output.isEmpty else {
            return [CalendarEvent(id: "empty", title: "No upcoming events", calendar: "Calendar", startTime: "Today", dayBadge: "TODAY", isAllDay: true)]
        }

        return output
            .split(separator: "\n")
            .enumerated()
            .compactMap { index, line in
                let parts = line.components(separatedBy: "||")
                guard parts.count >= 5 else { return nil }
                let daysAway = Int(parts[3]) ?? 0
                let isAllDay = parts[4].lowercased().contains("true")
                return CalendarEvent(
                    id: "\(index)-\(parts[0])",
                    title: parts[0],
                    calendar: parts[1],
                    startTime: isAllDay ? "ALL" : parts[2],
                    dayBadge: dayBadge(daysAway: daysAway),
                    isAllDay: isAllDay
                )
            }
            .sorted { lhs, rhs in
                calendarSortKey(lhs) < calendarSortKey(rhs)
            }
            .prefix(8)
            .map { $0 }
    }

    private func calendarSortKey(_ event: CalendarEvent) -> Int {
        if event.dayBadge == "TODAY" {
            return 0
        }
        if event.dayBadge.hasPrefix("D-"), let value = Int(event.dayBadge.dropFirst(2)) {
            return value
        }
        return Int.max
    }

    private func openApp(_ name: String) {
        runShell("/usr/bin/open", arguments: ["-a", name])
    }

    private func openAppNamedThenURL(_ names: [String], fallback: String) {
        for name in names {
            if let url = appURL(named: name) {
                NSWorkspace.shared.open(url)
                return
            }
        }
        runShell("/usr/bin/open", arguments: [fallback])
    }

    private func openBundleThenURL(_ bundleID: String, fallback: String) {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.open(url)
            return
        }
        runShell("/usr/bin/open", arguments: [fallback])
    }

    private func openURLSchemeThenFallback(primary: String, fallback: String) {
        let primaryResult = runShellAndWait("/usr/bin/open", arguments: [primary])
        if primaryResult != 0 {
            runShell("/usr/bin/open", arguments: [fallback])
        }
    }

    private func likeCurrentMedia() -> Bool {
        runYouTubeJavaScript("""
        (function(){
          const selectors = [
            'button[aria-label*="좋아요"]',
            'button[aria-label*="like this"]',
            'button[aria-label*="Like"]',
            '.ytp-like-button'
          ];
          for (const selector of selectors) {
            const button = document.querySelector(selector);
            if (button) { button.click(); return 'ok'; }
          }
          return 'miss';
        })();
        """)
    }

    private func openCurrentMediaSource() -> Bool {
        guard let url = currentYouTubeURL() else { return false }
        runShell("/usr/bin/open", arguments: [url])
        return true
    }

    private func currentYouTubeURL() -> String? {
        for browser in ["Safari", "Google Chrome", "Arc"] {
            if let raw = browserYouTubeRawInfo(browserName: browser) {
                let parts = raw.components(separatedBy: "\n")
                if parts.count >= 2, !parts[1].isEmpty {
                    return parts[1]
                }
            }
        }
        return nil
    }

    private func encoded<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(value), let string = String(data: data, encoding: .utf8) else {
            return #"{"ok":false,"error":"encoding_failed"}"#
        }
        return string
    }

    private func youtubeArtworkURL(from url: String) -> String? {
        guard let id = youtubeVideoID(from: url) else { return nil }
        return "https://i.ytimg.com/vi/\(id)/hqdefault.jpg"
    }

    private func youtubeVideoID(from url: String) -> String? {
        if let range = url.range(of: "v=") {
            let tail = url[range.upperBound...]
            return String(tail.split(whereSeparator: { "&?#/".contains($0) }).first ?? "")
        }
        if let range = url.range(of: "youtu.be/") {
            let tail = url[range.upperBound...]
            return String(tail.split(whereSeparator: { "&?#/".contains($0) }).first ?? "")
        }
        return nil
    }

    private func escapedForAppleScript(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    private func javaScriptLiteral(_ value: String) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let literal = String(data: data, encoding: .utf8) else {
            return "\"\""
        }
        return literal
    }

    @discardableResult
    private func runShellAndWait(_ executable: String, arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            print("Shell error: \(error)")
            return -1
        }
    }

    private func dayBadge(daysAway: Int) -> String {
        if daysAway <= 0 {
            return "TODAY"
        }
        return "D-\(daysAway)"
    }

    private func iconBase64(bundleID: String?, appName: String?, appURL providedURL: URL? = nil) -> String? {
        let workspace = NSWorkspace.shared
        var appURL = providedURL

        if appURL == nil, let bundleID {
            appURL = workspace.urlForApplication(withBundleIdentifier: bundleID)
        }

        if appURL == nil, let appName {
            appURL = self.appURL(named: appName)
        }

        guard let appURL else { return nil }
        let image = workspace.icon(forFile: appURL.path)
        let size = NSSize(width: 64, height: 64)
        let resized = NSImage(size: size)
        resized.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
        resized.unlockFocus()

        guard let tiff = resized.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            return nil
        }
        return png.base64EncodedString()
    }

    private func appURL(named appName: String) -> URL? {
        let roots = [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/System/Applications"),
            URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications"),
            URL(fileURLWithPath: "/System/Library/CoreServices"),
            URL(fileURLWithPath: "/System/Library/CoreServices/Applications")
        ]

        for root in roots {
            let direct = root.appendingPathComponent("\(appName).app")
            if FileManager.default.fileExists(atPath: direct.path) {
                return direct
            }
        }

        for root in roots {
            guard let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isApplicationKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }
            for case let url as URL in enumerator where url.pathExtension == "app" {
                let name = url.deletingPathExtension().lastPathComponent
                if name.localizedCaseInsensitiveCompare(appName) == .orderedSame {
                    return url
                }
            }
        }

        return nil
    }

    private func respond(body: String, connection: NWConnection) {
        let response = """
        HTTP/1.1 200 OK\r
        Content-Type: application/json\r
        Content-Length: \(body.utf8.count)\r
        Connection: close\r
        Access-Control-Allow-Origin: *\r
        \r
        \(body)
        """

        connection.send(content: response.data(using: .utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func runAppleScript(_ source: String) {
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            print("AppleScript error: \(error)")
        }
    }

    private func runAppleScriptReturning(_ source: String, timeout: TimeInterval? = nil) -> String? {
        if let timeout {
            return runAppleScriptProcessReturning(source, timeout: timeout)
        }

        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            print("AppleScript error: \(error)")
        }
        return result?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func runAppleScriptProcessReturning(_ source: String, timeout: TimeInterval) -> String? {
        let process = Process()
        let output = Pipe()
        let error = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        process.standardOutput = output
        process.standardError = error

        do {
            try process.run()
        } catch {
            print("AppleScript process error: \(error)")
            return nil
        }

        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            process.waitUntilExit()
            group.leave()
        }

        if group.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return nil
        }

        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = error.fileHandleForReading.readDataToEndOfFile()
        if !errorData.isEmpty, let message = String(data: errorData, encoding: .utf8), !message.isEmpty {
            print("AppleScript stderr: \(message)")
        }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func runJXAReturning(_ source: String, timeout: TimeInterval = 1.5) -> String? {
        let process = Process()
        let output = Pipe()
        let error = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", source]
        process.standardOutput = output
        process.standardError = error

        do {
            try process.run()
        } catch {
            print("JXA process error: \(error)")
            return nil
        }

        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            process.waitUntilExit()
            group.leave()
        }

        if group.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return nil
        }

        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = error.fileHandleForReading.readDataToEndOfFile()
        if !errorData.isEmpty, let message = String(data: errorData, encoding: .utf8), !message.isEmpty {
            print("JXA stderr: \(message)")
        }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func runShell(_ executable: String, arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        do {
            try process.run()
        } catch {
            print("Shell error: \(error)")
        }
    }

    @discardableResult
    private func runMediaKey(_ keyCode: Int) -> Bool {
        runAppleScript("tell application \"System Events\" to key code \(keyCode)")
        return true
    }
}

struct YouTubeInfo {
    let title: String
    let url: String
    let currentTime: Double
    let duration: Double
    let paused: Bool
    let uploader: String
}

struct PadAction: Encodable {
    let id: String
    let title: String
    let symbol: String
    let tintName: String
    let bundleID: String?
    let appName: String?
    var iconBase64: String?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case symbol
        case tintName
        case bundleID
        case appName
        case iconBase64
    }
}

struct MediaState: Encodable {
    let title: String
    let artist: String
    let source: String
    let artworkURL: String?
    let sourceURL: String?
    let isPlaying: Bool
    let elapsedSeconds: Double
    let durationSeconds: Double
    let recommendations: [RecommendedTrack]
    let volume: Double
}

struct RecommendedTrack: Encodable {
    let id: String
    let title: String
    let artist: String
    let symbol: String
    let colorNames: [String]
}

struct CalendarEvent: Encodable {
    let id: String
    let title: String
    let calendar: String
    let startTime: String
    let dayBadge: String
    let isAllDay: Bool
}

extension Array where Element == URLQueryItem {
    func doubleValue(named name: String) -> Double? {
        first(where: { $0.name == name }).flatMap { item in
            item.value.flatMap(Double.init)
        }
    }
}
