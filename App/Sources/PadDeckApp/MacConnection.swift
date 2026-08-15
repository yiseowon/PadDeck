import Foundation

@MainActor
final class MacConnection: NSObject, ObservableObject {
    @Published var status: ConnectionStatus = .searching
    @Published var actions: [PadAction] = PadAction.sampleActions
    @Published var availableApps: [PadAction] = []
    @Published var mediaState: MediaState = .placeholder
    @Published var shouldDimForMacInactivity = false

    private var browser: NetServiceBrowser?
    private var services: [NetService] = []
    private var endpoint: URL?
    private var connectedName: String?
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2.5
        configuration.timeoutIntervalForResource = 4
        return URLSession(configuration: configuration)
    }()
    private var pollTask: Task<Void, Never>?
    private var healthTask: Task<Void, Never>?
    private var mediaTickTask: Task<Void, Never>?
    private var directConnectTask: Task<Void, Never>?
    private var didLoadRemoteActions = false
    private var didPreloadAppLibrary = false
    private var hasConnected = false
    private var hasCustomActions = false
    private var consecutivePollFailures = 0
    private var consecutiveHealthFailures = 0
    private var forcedPlaybackState: Bool?
    private var playbackOverrideExpiresAt = Date.distantPast
    private let directEndpoints = [
        URL(string: "http://192.168.0.114:17321")!,
        URL(string: "http://Yis-Mac-mini.local:17321")!
    ]

    func start() {
        guard browser == nil else { return }
        loadCustomActions()
        loadCachedAppLibrary()

        startDirectConnectionLoop()
        startHealthLoop()
        startMediaTick()

        let browser = NetServiceBrowser()
        browser.delegate = self
        self.browser = browser
        browser.searchForServices(ofType: "_paddeck._tcp.", inDomain: "local.")
    }

    func run(action: PadAction) async {
        await post(path: "/actions/\(action.commandID ?? action.id)")
    }

    func replace(action: PadAction, with replacement: PadAction) {
        guard let index = actions.firstIndex(where: { $0.id == action.id }) else { return }
        var updated = replacement
        updated.id = action.id
        updated.commandID = replacement.commandID ?? replacement.id
        actions[index] = updated
        hasCustomActions = true
        saveCustomActions()
    }

    func refreshAvailableApps() async {
        guard let endpoint else { return }
        do {
            let url = endpoint.appendingPathComponent("apps")
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            let (data, _) = try await session.data(for: request)
            let decoded = try JSONDecoder().decode([PadAction].self, from: data)
            availableApps = decoded
            hydrateCustomActionIcons(from: decoded, shouldSave: false)
            saveCachedAppLibrary(decoded)
            didPreloadAppLibrary = true
            markConnected()
        } catch {
            // Keep the last full app library, if we have one.
        }
    }

    func playPause() async {
        let desiredState = !mediaState.isPlaying
        applyPlaybackOverride(desiredState)
        let didSend = await post(path: "/media/playpause", affectsConnectionStatus: false)
        if !didSend {
            forcedPlaybackState = nil
        }
        await refreshMediaAfterControlDelay()
    }

    func previous() async {
        mediaState.elapsedSeconds = 0
        await post(path: "/media/previous", affectsConnectionStatus: false)
        await refreshMediaAfterControlDelay()
    }

    func next() async {
        mediaState.elapsedSeconds = 0
        await post(path: "/media/next", affectsConnectionStatus: false)
        await refreshMediaAfterControlDelay()
    }

    func seek(to progress: Double) async {
        let clamped = min(max(progress, 0), 1)
        await post(path: "/media/seek?progress=\(clamped)", affectsConnectionStatus: false)
        await refreshMediaAfterControlDelay()
    }

    func setVolume(_ level: Double) async {
        let clamped = min(max(level, 0), 1)
        await post(path: "/media/volume?level=\(clamped)", affectsConnectionStatus: false)
    }

    func likeCurrentMedia() async {
        await post(path: "/media/like", affectsConnectionStatus: false)
    }

    func openCurrentMediaSource() async {
        await post(path: "/media/open-current", affectsConnectionStatus: false)
    }

    @discardableResult
    private func post(path: String, affectsConnectionStatus: Bool = true) async -> Bool {
        guard let endpoint else {
            if affectsConnectionStatus && !hasConnected {
                status = .failed
            }
            return false
        }

        guard let url = URL(string: path, relativeTo: endpoint)?.absoluteURL else {
            return false
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = affectsConnectionStatus ? 3 : 1.5

        do {
            _ = try await session.data(for: request)
            markConnected()
            return true
        } catch {
            if affectsConnectionStatus { markDisconnectedIfNeeded() }
            return false
        }
    }

    func play(recommendation: RecommendedTrack) async {
        await post(path: "/media/play/\(recommendation.id)", affectsConnectionStatus: false)
        await refreshMediaAfterControlDelay()
    }

    private func refreshMediaAfterControlDelay() async {
        try? await Task.sleep(for: .milliseconds(650))
        await refreshMedia()
    }

    private func applyPlaybackOverride(_ isPlaying: Bool) {
        forcedPlaybackState = isPlaying
        playbackOverrideExpiresAt = Date().addingTimeInterval(2)
        mediaState.isPlaying = isPlaying
    }

    private func mergeRemoteMediaState(_ remote: MediaState) -> MediaState {
        guard let forcedPlaybackState else { return remote }
        guard Date() < playbackOverrideExpiresAt else {
            self.forcedPlaybackState = nil
            return remote
        }

        var merged = remote
        merged.isPlaying = forcedPlaybackState
        if remote.sourceURL == mediaState.sourceURL || remote.title == mediaState.title {
            merged.elapsedSeconds = mediaState.elapsedSeconds
        }
        return merged
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                if self?.didPreloadAppLibrary == false {
                    await self?.refreshAvailableApps()
                }
                if self?.didLoadRemoteActions == false {
                    await self?.refreshActions()
                }
                await self?.refreshMedia()
                try? await Task.sleep(for: .milliseconds(1500))
            }
        }
    }

    private func startHealthLoop() {
        healthTask?.cancel()
        healthTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.checkMacActivitySignal()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    private func checkMacActivitySignal() async {
        guard let endpoint else {
            recordMacActivityFailure()
            return
        }

        do {
            var request = URLRequest(url: endpoint.appendingPathComponent("health"))
            request.timeoutInterval = 2
            let (_, response) = try await session.data(for: request)
            if (response as? HTTPURLResponse)?.statusCode == 200 {
                recordMacActivitySuccess()
            } else {
                recordMacActivityFailure()
            }
        } catch {
            recordMacActivityFailure()
        }
    }

    private func recordMacActivitySuccess() {
        consecutiveHealthFailures = 0
        shouldDimForMacInactivity = false
    }

    private func recordMacActivityFailure() {
        consecutiveHealthFailures += 1
        if consecutiveHealthFailures >= 10 {
            shouldDimForMacInactivity = true
        }
    }

    private func startMediaTick() {
        mediaTickTask?.cancel()
        mediaTickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.mediaState.isPlaying else { continue }
                let nextElapsed = min(self.mediaState.elapsedSeconds + 1, self.mediaState.durationSeconds)
                self.mediaState.elapsedSeconds = nextElapsed
            }
        }
    }

    private func refreshActions() async {
        guard let endpoint else { return }
        do {
            let url = endpoint.appendingPathComponent("actions")
            let (data, _) = try await session.data(from: url)
            let decoded = slotActions(from: try JSONDecoder().decode([PadAction].self, from: data))
            if !decoded.isEmpty && !hasCustomActions {
                actions = decoded
                didLoadRemoteActions = true
                markConnected()
            } else if !decoded.isEmpty && hasCustomActions {
                hydrateCustomActionIcons(from: decoded)
                didLoadRemoteActions = true
                markConnected()
            }
        } catch {
        }
    }

    private func refreshMedia() async {
        guard let endpoint else { return }
        do {
            let url = endpoint.appendingPathComponent("media/nowplaying")
            var request = URLRequest(url: url)
            request.timeoutInterval = 2.5
            let (data, _) = try await session.data(for: request)
            let decoded = try JSONDecoder().decode(MediaState.self, from: data)
            mediaState = mergeRemoteMediaState(decoded)
            markConnected()
        } catch {
            // Media polling can fail when Safari is busy or JavaScript is blocked.
            // Keep the deck connection alive; app launching should not go offline
            // just because now-playing metadata missed a beat.
        }
    }

    private func markConnected() {
        consecutivePollFailures = 0
        if let connectedName {
            hasConnected = true
            status = .connected(connectedName)
        }
    }

    private func markDisconnectedIfNeeded() {
        status = .failed
        endpoint = nil
        connectedName = nil
        didLoadRemoteActions = false
        didPreloadAppLibrary = false
    }

    private func loadCustomActions() {
        guard let data = UserDefaults.standard.data(forKey: "PadDeckCustomActions"),
              let decoded = try? JSONDecoder().decode([PadAction].self, from: data),
              !decoded.isEmpty else {
            return
        }
        let restored = slotActions(from: decoded)
        guard restored.allSatisfy({ ($0.commandID ?? $0.id).hasPrefix("open-bundle:") }) else {
            UserDefaults.standard.removeObject(forKey: "PadDeckCustomActions")
            hasCustomActions = false
            return
        }
        actions = restored
        hasCustomActions = true
        if data.count >= 4_000_000 || restored.contains(where: { $0.iconBase64 != nil }) {
            saveCustomActions()
        }
    }

    private func saveCustomActions() {
        let persistable = actions.map { action in
            var copy = action
            copy.iconBase64 = nil
            return copy
        }
        guard let data = try? JSONEncoder().encode(persistable) else { return }
        UserDefaults.standard.set(data, forKey: "PadDeckCustomActions")
    }

    private func loadCachedAppLibrary() {
        guard let data = try? Data(contentsOf: appLibraryCacheURL),
              let decoded = try? JSONDecoder().decode([PadAction].self, from: data),
              !decoded.isEmpty else {
            return
        }
        availableApps = decoded
        hydrateCustomActionIcons(from: decoded, shouldSave: false)
    }

    private func saveCachedAppLibrary(_ apps: [PadAction]) {
        do {
            try FileManager.default.createDirectory(
                at: appLibraryCacheURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(apps)
            try data.write(to: appLibraryCacheURL, options: .atomic)
        } catch {
        }
    }

    private var appLibraryCacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PadDeck", isDirectory: true)
            .appendingPathComponent("AppLibrary.json")
    }

    private func slotActions(from source: [PadAction]) -> [PadAction] {
        let baseSlots = PadAction.sampleActions.map(\.id)
        let normalized = source.prefix(18).enumerated().map { index, action in
            var copy = action
            copy.commandID = action.commandID ?? action.id
            copy.id = index < baseSlots.count ? baseSlots[index] : "slot-\(String(format: "%02d", index + 1))"
            return copy
        }
        if normalized.count >= 18 {
            return normalized
        }
        return normalized + PadAction.sampleActions.dropFirst(normalized.count)
    }

    private func hydrateCustomActionIcons(from remoteActions: [PadAction], shouldSave: Bool = true) {
        let remoteByCommand = Dictionary(uniqueKeysWithValues: remoteActions.map { (($0.commandID ?? $0.id), $0) })
        actions = actions.map { action in
            let commandID = action.commandID ?? action.id
            guard let remote = remoteByCommand[commandID] else { return action }
            var hydrated = action
            hydrated.iconBase64 = remote.iconBase64
            hydrated.bundleID = remote.bundleID
            hydrated.appName = remote.appName
            return hydrated
        }
        if shouldSave {
            saveCustomActions()
        }
    }

    private func startDirectConnectionLoop() {
        directConnectTask?.cancel()
        directConnectTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.endpoint == nil {
                    await self.connectToFirstAvailableDirectEndpoint()
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func connectToFirstAvailableDirectEndpoint() async {
        #if targetEnvironment(simulator)
        let candidates = [URL(string: "http://127.0.0.1:17321")!] + directEndpoints
        #else
        let candidates = directEndpoints
        #endif

        for candidate in candidates {
            do {
                var request = URLRequest(url: candidate.appendingPathComponent("health"))
                request.timeoutInterval = 1
                let (_, response) = try await session.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
                endpoint = candidate
                connectedName = "Mac Mini (M4)"
                status = .connected("Mac Mini (M4)")
                hasConnected = true
                recordMacActivitySuccess()
                startPolling()
                return
            } catch {
                continue
            }
        }

        if !hasConnected {
            status = .searching
        }
    }
}

extension MacConnection: NetServiceBrowserDelegate, NetServiceDelegate {
    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        Task { @MainActor in
            service.delegate = self
            services.append(service)
            service.resolve(withTimeout: 5)
        }
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        Task { @MainActor in
            guard endpoint == nil else { return }
            let host = sender.hostName ?? "\(sender.name).local"
            endpoint = URL(string: "http://\(host):\(sender.port)")
            connectedName = sender.name
            hasConnected = true
            status = .connected(sender.name)
            recordMacActivitySuccess()
            startPolling()
        }
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        Task { @MainActor in
            if !hasConnected {
                status = .failed
            }
        }
    }
}
