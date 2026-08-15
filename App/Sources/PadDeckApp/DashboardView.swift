import SwiftUI
import UIKit
import PhotosUI
import EventKit

@MainActor
final class CalendarStore: ObservableObject {
    @Published var events: [CalendarEvent] = CalendarEvent.placeholders

    private let store = EKEventStore()
    private var refreshTask: Task<Void, Never>?

    func start() async {
        let granted = await requestAccessIfNeeded()
        guard granted else {
            events = [
                CalendarEvent(
                    id: "calendar-permission",
                    title: "Calendar access needed",
                    calendar: "",
                    startTime: "Settings",
                    dayBadge: "권한",
                    isAllDay: true
                )
            ]
            return
        }

        refresh()
        startRefreshLoop()
    }

    private func startRefreshLoop() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                self?.refresh()
            }
        }
    }

    private func requestAccessIfNeeded() async -> Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        switch status {
        case .fullAccess, .authorized:
            return true
        case .notDetermined:
            do {
                return try await store.requestFullAccessToEvents()
            } catch {
                return false
            }
        default:
            return false
        }
    }

    private func refresh() {
        let calendar = Calendar.current
        let now = Date()
        let today = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: 60, to: today) else { return }

        let predicate = store.predicateForEvents(withStart: today, end: end, calendars: nil)
        let upcoming = store.events(matching: predicate)
            .filter { event in
                event.endDate >= now || event.isAllDay
            }
            .sorted { lhs, rhs in
                lhs.startDate < rhs.startDate
            }
            .prefix(5)
            .map { event in
                let title = event.title ?? "Untitled event"
                return CalendarEvent(
                    id: event.eventIdentifier ?? "\(title)-\(event.startDate.timeIntervalSince1970)",
                    title: title.isEmpty ? "Untitled event" : title,
                    calendar: "",
                    startTime: Self.detailTime(for: event),
                    dayBadge: Self.dayBadge(for: event.startDate, calendar: calendar),
                    isAllDay: event.isAllDay
                )
            }

        events = upcoming.isEmpty ? CalendarEvent.placeholders : Array(upcoming)
    }

    private static func dayBadge(for date: Date, calendar: Calendar) -> String {
        let today = calendar.startOfDay(for: Date())
        let target = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: today, to: target).day ?? 0
        if days == 0 { return "D-DAY" }
        if days > 0 { return "D-\(days)" }
        return "D+\(abs(days))"
    }

    private static func detailTime(for event: EKEvent) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = event.isAllDay ? "M월 d일 EEEE" : "M월 d일 a h:mm"
        return formatter.string(from: event.startDate)
    }
}

struct DashboardView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var connection: MacConnection
    @AppStorage("PadDeckLightTheme") private var isLightTheme = false
    @StateObject private var clock = ClockModel()
    @StateObject private var calendarStore = CalendarStore()
    @State private var clockPhotoItem: PhotosPickerItem?
    @State private var clockPhotoData = UserDefaults.standard.data(forKey: "ClockBackgroundPhoto")
    @State private var pendingClockPhotoData: Data?
    @State private var isShowingClockCropper = false
    
    // 💡 새로운 설정창 표출 상태
    @State private var isShowingSettings = false
    
    @State private var savedBrightness: CGFloat?
    @State private var clockPhotoScale = max(UserDefaults.standard.double(forKey: "ClockPhotoScale"), 1)
    @State private var clockPhotoOffset = CGSize(
        width: UserDefaults.standard.double(forKey: "ClockPhotoOffsetX"),
        height: UserDefaults.standard.double(forKey: "ClockPhotoOffsetY")
    )

    var body: some View {
        GeometryReader { proxy in
            let gap = max(14, proxy.size.width * 0.014)
            let topHeight = proxy.size.height * 0.42
            let leftWidth = proxy.size.width * 0.63

            ZStack {
                Color.deckBackground(light: isLightTheme).ignoresSafeArea()

                HStack(spacing: gap) {
                    VStack(spacing: gap) {
                        ActionGrid(actions: connection.actions) { action in
                            Task { await connection.run(action: action) }
                        }
                        .frame(height: topHeight)

                        CalendarPanel(events: calendarStore.events, isLightTheme: isLightTheme) {
                            isShowingSettings = true
                        } onThemeTap: {
                            withAnimation(.easeInOut(duration: 0.24)) {
                                isLightTheme.toggle()
                            }
                        }
                        .frame(maxHeight: .infinity)
                    }
                    .frame(width: leftWidth)

                    VStack(spacing: gap) {
                        ClockPanel(
                            timeText: clock.timeText,
                            dateText: clock.dateText,
                            status: connection.status,
                            photoData: clockPhotoData,
                            photoScale: clockPhotoScale,
                            photoOffset: clockPhotoOffset,
                            photoItem: $clockPhotoItem
                        )
                            .frame(height: topHeight)

                        FullMusicPlayer(
                            state: connection.mediaState,
                            connection: connection
                        )
                            .frame(maxHeight: .infinity)
                    }
                }
                .padding(gap)
            }
        }
        .sheet(isPresented: $isShowingSettings) {
            SettingsView()
                .environmentObject(connection)
        }
        .preferredColorScheme(isLightTheme ? .light : .dark)
        .animation(.easeInOut(duration: 0.32), value: isLightTheme)
        .onChange(of: clockPhotoItem) { _, newItem in
            Task {
                guard let data = try? await newItem?.loadTransferable(type: Data.self) else { return }
                pendingClockPhotoData = data
                clockPhotoScale = 1
                clockPhotoOffset = .zero
                isShowingClockCropper = true
            }
        }
        .sheet(isPresented: $isShowingClockCropper) {
            if let pendingClockPhotoData {
                ClockPhotoCropper(
                    photoData: pendingClockPhotoData,
                    initialScale: clockPhotoScale,
                    initialOffset: clockPhotoOffset,
                    onCancel: {
                        self.pendingClockPhotoData = nil
                        isShowingClockCropper = false
                    },
                    onApply: { scale, offset in
                        clockPhotoData = pendingClockPhotoData
                        clockPhotoScale = scale
                        clockPhotoOffset = offset
                        UserDefaults.standard.set(pendingClockPhotoData, forKey: "ClockBackgroundPhoto")
                        UserDefaults.standard.set(scale, forKey: "ClockPhotoScale")
                        UserDefaults.standard.set(offset.width, forKey: "ClockPhotoOffsetX")
                        UserDefaults.standard.set(offset.height, forKey: "ClockPhotoOffsetY")
                        self.pendingClockPhotoData = nil
                        isShowingClockCropper = false
                    }
                )
            }
        }
        .task {
            await calendarStore.start()
        }
        .onDisappear {
            restoreScreenBrightness()
        }
        .onChange(of: connection.shouldDimForMacInactivity) { _, shouldDim in
            if shouldDim {
                dimScreenForMacSleep()
            } else {
                restoreScreenBrightness()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                restoreScreenBrightness()
            } else if connection.shouldDimForMacInactivity {
                dimScreenForMacSleep()
            }
        }
        .statusBar(hidden: true)
        .persistentSystemOverlays(.hidden)
    }

    private func dimScreenForMacSleep() {
        if savedBrightness == nil {
            savedBrightness = UIScreen.main.brightness
        }
        UIScreen.main.brightness = 0
    }

    private func restoreScreenBrightness() {
        guard let savedBrightness else { return }
        UIScreen.main.brightness = savedBrightness
        self.savedBrightness = nil
    }
}

private struct ActionGrid: View {
    let actions: [PadAction]
    let onTap: (PadAction) -> Void

    private let spacing: CGFloat = 14
    private let horizontalPadding: CGFloat = 12

    var body: some View {
        GeometryReader { proxy in
            let metrics = gridMetrics(for: proxy.size)
            let columns = Array(repeating: GridItem(.fixed(metrics.cellWidth), spacing: spacing), count: 6)

            LazyVGrid(columns: columns, spacing: spacing) {
                ForEach(Array(actions.prefix(18))) { action in
                    Button {
                        onTap(action)
                    } label: {
                        AppIconTile(action: action)
                            .frame(width: metrics.iconSide, height: metrics.iconSide)
                    }
                    .buttonStyle(.plain)
                    .frame(width: metrics.cellWidth, height: metrics.cellHeight)
                    .contentShape(Rectangle())
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.top, 28) // 상단 멀티태스킹 점 3개 시스템 영역 회피용 안전거리
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
        }
    }

    private func gridMetrics(for size: CGSize) -> (cellWidth: CGFloat, cellHeight: CGFloat, iconSide: CGFloat) {
        let availableWidth = size.width - horizontalPadding * 2 - spacing * 5
        let availableHeight = size.height - 28 - spacing * 2
        
        let cellWidth = floor(max(availableWidth / 6, 1))
        let cellHeight = floor(max(availableHeight / 3, 1))
        let iconSide = min(cellWidth, cellHeight, 104)
        
        return (cellWidth, cellHeight, iconSide)
    }
}

private struct AppIconTile: View {
    let action: PadAction

    var body: some View {
        ZStack {
            if let image = action.iconImage {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(0)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .shadow(color: .black.opacity(0.42), radius: 18, y: 10)
            } else {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(action.tint.gradient)
                    .overlay {
                        Image(systemName: action.symbol)
                            .font(.system(size: 42, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .padding(2)
                    .shadow(color: .black.opacity(0.42), radius: 18, y: 10)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel(action.title)
    }
}

private struct ActionEditSheet: View {
    let action: PadAction
    let apps: [PadAction]
    let onCancel: () -> Void
    let onSelect: (PadAction) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 18), count: 4)

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 22) {
                    ForEach(apps) { app in
                        Button {
                            onSelect(app)
                        } label: {
                            VStack(spacing: 10) {
                                AppIconTile(action: app)
                                    .frame(width: 86, height: 86)
                                Text(app.title)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.76))
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(24)
            }
            .background(Color.deckBackground.ignoresSafeArea())
            .navigationTitle("\(action.title) 변경")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("취소", action: onCancel)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

// 💡 새로운 설정 뷰 (앱 슬롯 편집용)
private struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var connection: MacConnection
    @State private var editingAction: PadAction?
    @State private var isLoading = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(connection.actions.prefix(18).enumerated()), id: \.element.id) { index, action in
                        Button {
                            editingAction = action
                        } label: {
                            HStack(spacing: 16) {
                                Text("\(index + 1)")
                                    .font(.system(size: 16, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(.white.opacity(0.4))
                                    .frame(width: 24, alignment: .leading)
                                
                                AppIconTile(action: action)
                                    .frame(width: 36, height: 36)
                                
                                Text(action.title)
                                    .font(.system(size: 17, weight: .medium))
                                    .foregroundStyle(.white)
                                
                                Spacer()
                                
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.3))
                            }
                        }
                        .listRowBackground(Color.tile.opacity(0.6))
                        .padding(.vertical, 4)
                    }
                } header: {
                    Text("독 아이콘 슬롯 (가로 6 × 세로 3)")
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.deckBackground.ignoresSafeArea())
            .navigationTitle("PadDeck 설정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("완료") { dismiss() }
                        .fontWeight(.bold)
                }
            }
            .overlay {
                if isLoading {
                    ProgressView()
                        .tint(.white)
                        .controlSize(.large)
                        .padding(26)
                        .background(.black.opacity(0.42), in: Circle())
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            // 설정창을 열 때마다 무조건 맥에서 최신 앱 목록을 다시 가져오도록 수정!
            isLoading = true
            await connection.refreshAvailableApps()
            isLoading = false
        }
        .sheet(item: $editingAction) { action in
            ActionEditSheet(
                action: action,
                apps: connection.availableApps.isEmpty ? connection.actions : connection.availableApps,
                onCancel: { editingAction = nil },
                onSelect: { replacement in
                    connection.replace(action: action, with: replacement)
                    editingAction = nil
                }
            )
        }
    }
}

private struct ClockPanel: View {
    let timeText: String
    let dateText: String
    let status: ConnectionStatus
    let photoData: Data?
    let photoScale: Double
    let photoOffset: CGSize
    @Binding var photoItem: PhotosPickerItem?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            ClockPanelBackground(photoData: photoData, photoScale: photoScale, photoOffset: photoOffset)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(status.color)
                        .frame(width: 13, height: 13)
                    Text(status.title)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white.opacity(0.78))

                    Spacer()

                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Image(systemName: "photo")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.74))
                            .frame(width: 36, height: 36)
                            .background(.white.opacity(0.10), in: Circle())
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                FlipClockText(timeText: timeText)

                Text(dateText)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
            }
            .padding(28)

        }
    }
}

private struct FlipClockText: View {
    let timeText: String

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(timeText.enumerated()), id: \.offset) { _, character in
                if character == ":" {
                    Text(":")
                        .font(.system(size: 72, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 2)
                } else {
                    FlipClockDigit(value: character)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: timeText)
    }
}

private struct FlipClockDigit: View {
    let value: Character

    var body: some View {
        Text(String(value))
            .id(value)
            .font(.system(size: 72, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .transition(
                .asymmetric(
                    insertion: .opacity.combined(with: .move(edge: .top)),
                    removal: .opacity.combined(with: .move(edge: .bottom))
                )
            )
            .shadow(color: .black.opacity(0.22), radius: 8, y: 5)
    }
}

private struct ClockPanelBackground: View {
    let photoData: Data?
    let photoScale: Double
    let photoOffset: CGSize

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let photoData, let image = UIImage(data: photoData) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .scaleEffect(photoScale)
                        .offset(photoOffset)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                        .overlay(.black.opacity(0.10))
                        .overlay(
                            LinearGradient(
                                colors: [.black.opacity(0.04), .black.opacity(0.00), .black.opacity(0.14)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                } else if UIImage(named: "ClockBackground") != nil {
                    Image("ClockBackground")
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                        .overlay(.black.opacity(0.10))
                        .overlay(
                            LinearGradient(
                                colors: [.black.opacity(0.06), .black.opacity(0.00), .black.opacity(0.12)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                } else {
                    LinearGradient(colors: [.panelA, .panelB], startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
    }
}

private struct CalendarPanel: View {
    let events: [CalendarEvent]
    let isLightTheme: Bool
    var onSettingsTap: () -> Void
    var onThemeTap: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Calendar")
                        .font(.system(size: 25, weight: .bold))
                        .foregroundStyle(Color.deckPrimary(light: isLightTheme))
                    Text("Upcoming")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.deckSecondary(light: isLightTheme).opacity(isLightTheme ? 0.9 : 0.78))
                }

                Spacer()

                Image(systemName: "calendar")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Color.deckPrimary(light: isLightTheme).opacity(0.72))
                    .frame(width: 52, height: 52)
                    .background(Color.deckControlFill(light: isLightTheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }

            VStack(spacing: 12) {
                ForEach(events.prefix(5)) { event in
                    CalendarEventRow(event: event, isLightTheme: isLightTheme)
                }
            }

            Spacer(minLength: 0)
            
            HStack(spacing: 10) {
                Button(action: onSettingsTap) {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(Color.deckPrimary(light: isLightTheme).opacity(0.62))
                        .frame(width: 44, height: 44)
                        .background(Color.deckControlFill(light: isLightTheme), in: Circle())
                }
                Button(action: onThemeTap) {
                    Image(systemName: isLightTheme ? "moon.fill" : "sun.max.fill")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(Color.deckPrimary(light: isLightTheme).opacity(0.68))
                        .frame(width: 44, height: 44)
                        .background(Color.deckControlFill(light: isLightTheme), in: Circle())
                }
                Spacer()
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.deckTile(light: isLightTheme).opacity(isLightTheme ? 0.92 : 0.64), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .shadow(color: .black.opacity(isLightTheme ? 0.08 : 0), radius: 18, y: 10)
    }
}

private struct ClockPhotoCropper: View {
    let photoData: Data
    let initialScale: Double
    let initialOffset: CGSize
    let onCancel: () -> Void
    let onApply: (Double, CGSize) -> Void

    @State private var scale: Double
    @State private var lastScale: Double
    @State private var offset: CGSize
    @State private var lastOffset: CGSize

    init(
        photoData: Data,
        initialScale: Double,
        initialOffset: CGSize,
        onCancel: @escaping () -> Void,
        onApply: @escaping (Double, CGSize) -> Void
    ) {
        self.photoData = photoData
        self.initialScale = initialScale
        self.initialOffset = initialOffset
        self.onCancel = onCancel
        self.onApply = onApply
        _scale = State(initialValue: max(initialScale, 1))
        _lastScale = State(initialValue: max(initialScale, 1))
        _offset = State(initialValue: initialOffset)
        _lastOffset = State(initialValue: initialOffset)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let width = min(proxy.size.width - 48, 720)
                let height = width / 1.14

                VStack {
                    Spacer(minLength: 0)

                    cropPreview(width: width, height: height)
                        .shadow(color: .black.opacity(0.28), radius: 24, y: 16)

                    HStack(spacing: 14) {
                        Button {
                            scale = 1
                            lastScale = 1
                            offset = .zero
                            lastOffset = .zero
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 18, weight: .bold))
                                .frame(width: 46, height: 46)
                        }
                        .buttonStyle(.bordered)

                        Slider(value: $scale, in: 1...3)
                            .onChange(of: scale) { _, newValue in
                                lastScale = newValue
                            }
                    }
                    .padding(.top, 22)
                    .frame(width: width)

                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color.deckBackground.ignoresSafeArea())
            .navigationTitle("시계 사진")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("취소", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("적용") {
                        onApply(scale, offset)
                    }
                    .fontWeight(.bold)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func cropPreview(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 32, style: .continuous)
                .fill(Color.panelA)

            if let image = UIImage(data: photoData) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .scaleEffect(scale)
                    .offset(offset)
                    .frame(width: width, height: height)
                    .clipped()
                    .gesture(
                        DragGesture()
                            .onChanged { gesture in
                                offset = CGSize(
                                    width: lastOffset.width + gesture.translation.width,
                                    height: lastOffset.height + gesture.translation.height
                                )
                            }
                            .onEnded { _ in
                                lastOffset = offset
                            }
                    )
                    .simultaneousGesture(
                        MagnificationGesture()
                            .onChanged { value in
                                scale = min(max(lastScale * value, 1), 3)
                            }
                            .onEnded { _ in
                                lastScale = scale
                            }
                    )
            }

            LinearGradient(
                colors: [.black.opacity(0.18), .black.opacity(0.08), .black.opacity(0.48)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            VStack(alignment: .leading, spacing: 8) {
                Spacer()
                Text("21:09")
                    .font(.system(size: 64, weight: .semibold))
                    .monospacedDigit()
                Text("5월 30일 토요일")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(28)
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 32, style: .continuous)
                .stroke(.white.opacity(0.16), lineWidth: 1)
        )
    }
}

private struct CalendarEventRow: View {
    let event: CalendarEvent
    let isLightTheme: Bool

    var body: some View {
        HStack(spacing: 14) {
            VStack(spacing: 2) {
                Text(event.dayBadge)
                    .font(.system(size: 13, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Color.deckPrimary(light: isLightTheme))
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
            }
            .frame(width: 66, height: 52)
            .background(Color.deckControlFill(light: isLightTheme), in: RoundedRectangle(cornerRadius: 15, style: .continuous))

            VStack(alignment: .leading, spacing: 5) {
                Text(event.title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color.deckPrimary(light: isLightTheme))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(event.startTime)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.deckSecondary(light: isLightTheme))
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
        .background((isLightTheme ? Color(red: 0.965, green: 0.97, blue: 0.985) : Color.tile.opacity(0.78)), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

private struct FullMusicPlayer: View {
    let state: MediaState
    let connection: MacConnection
    @State private var volumeLevel = 0.48
    @State private var artworkPalette: [Color] = [.coverCoral, .coverPlum, .coverInk]

    var body: some View {
        GeometryReader { proxy in
            let artworkWidth = min(max(proxy.size.width - 36, 250), 390)
            let artworkHeight = artworkWidth * 9 / 16

            ZStack {
                RoundedRectangle(cornerRadius: 32, style: .continuous)
                    .fill(.linearGradient(colors: artworkPalette, startPoint: .topLeading, endPoint: .bottomTrailing))
                    .animation(.easeInOut(duration: 0.35), value: artworkPalette)

                VStack(spacing: 18) {
                    MediaArtwork(
                        title: state.title,
                        source: state.source,
                        artworkURL: state.artworkURL,
                        colors: [.coverSky, .coverCoral],
                        onPaletteChange: { colors in
                            artworkPalette = colors
                        }
                    )
                    .frame(width: artworkWidth, height: artworkHeight)
                    .shadow(color: .black.opacity(0.24), radius: 22, y: 14)

                    playerControls
                }
                .padding(24)
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .onAppear {
            volumeLevel = state.volume
        }
        .onChange(of: state.volume) { _, newValue in
            volumeLevel = newValue
        }
    }

    private var playerControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .bottom, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(state.title)
                        .font(.system(size: 25, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(3)
                        .minimumScaleFactor(0.62)

                    Text(state.artist)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                }

                Spacer()
            }

            VStack(spacing: 8) {
                InteractiveProgressBar(value: state.progress) { progress in
                    Task { await connection.seek(to: progress) }
                }
                .frame(height: 9)

                HStack {
                    Text(timeString(state.elapsedSeconds))
                    Spacer()
                    Text("-\(timeString(max(state.durationSeconds - state.elapsedSeconds, 0)))")
                }
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.62))
            }

            HStack {
                Spacer()
                TransportButton(symbol: "backward.fill") {
                    Task { await connection.previous() }
                }
                Spacer()
                TransportButton(symbol: state.isPlaying ? "pause.fill" : "play.fill", large: true) {
                    Task { await connection.playPause() }
                }
                Spacer()
                TransportButton(symbol: "forward.fill") {
                    Task { await connection.next() }
                }
                Spacer()
            }

            HStack(spacing: 12) {
                Image(systemName: "speaker.fill")
                    .font(.system(size: 16, weight: .bold))
                InteractiveProgressBar(value: volumeLevel, onEditingChanged: { level in
                    volumeLevel = level
                }, onCommit: { level in
                    Task { await connection.setVolume(level) }
                })
                .frame(height: 8)
                Image(systemName: "speaker.wave.3.fill")
                    .font(.system(size: 16, weight: .bold))
            }
            .foregroundStyle(.white.opacity(0.72))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func timeString(_ seconds: Double) -> String {
        let value = seconds.isFinite ? max(Int(seconds), 0) : 0
        return "\(value / 60):\(String(format: "%02d", value % 60))"
    }
}

private struct CleanProgressBar: View {
    let value: Double

    var body: some View {
        GeometryReader { proxy in
            let safeValue = value.isFinite ? value : 0
            let width = max(proxy.size.width * min(max(safeValue, 0), 1), 0)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.34))
                Capsule()
                    .fill(.white.opacity(0.92))
                    .frame(width: width)
            }
        }
    }
}

private struct InteractiveProgressBar: View {
    let value: Double
    let onEditingChanged: ((Double) -> Void)?
    let onCommit: (Double) -> Void
    @State private var dragValue: Double?

    init(value: Double, onChange: @escaping (Double) -> Void) {
        self.value = value
        self.onEditingChanged = nil
        self.onCommit = onChange
    }

    init(value: Double, onEditingChanged: @escaping (Double) -> Void, onCommit: @escaping (Double) -> Void) {
        self.value = value
        self.onEditingChanged = onEditingChanged
        self.onCommit = onCommit
    }

    var body: some View {
        GeometryReader { proxy in
            CleanProgressBar(value: dragValue ?? value)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            let progress = clampedProgress(gesture.location.x, width: proxy.size.width)
                            dragValue = progress
                            onEditingChanged?(progress)
                        }
                        .onEnded { gesture in
                            let progress = clampedProgress(gesture.location.x, width: proxy.size.width)
                            dragValue = nil
                            onEditingChanged?(progress)
                            onCommit(progress)
                        }
                )
                .accessibilityValue("\(Int((dragValue ?? value) * 100)) percent")
                .accessibilityAdjustableAction { direction in
                    let step = direction == .increment ? 0.05 : -0.05
                    let next = min(max(value + step, 0), 1)
                    onEditingChanged?(next)
                    onCommit(next)
                }
        }
    }

    private func clampedProgress(_ x: CGFloat, width: CGFloat) -> Double {
        min(max(x / max(width, 1), 0), 1)
    }
}

private struct CircleIconButton: View {
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .bold))
                .frame(width: 42, height: 42)
                .foregroundStyle(.white)
                .background(.white.opacity(0.16), in: Circle())
        }
        .buttonStyle(.plain)
    }
}

private struct TransportButton: View {
    let symbol: String
    var large = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: large ? 28 : 19, weight: .bold))
                .frame(width: large ? 74 : 54, height: large ? 74 : 54)
                .foregroundStyle(.white)
                .background(.white.opacity(large ? 0.18 : 0.11), in: Circle())
        }
        .buttonStyle(.plain)
    }
}

private struct MediaArtwork: View {
    let title: String
    let source: String
    var artworkURL: String? = nil
    let colors: [Color]
    let onPaletteChange: ([Color]) -> Void
    @State private var loadedImage: UIImage?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(.linearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))

                if let loadedImage {
                    Image(uiImage: loadedImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                } else {
                    fallbackIcon
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .clipped()
        }
        .task(id: artworkURL) {
            await loadArtwork()
        }
    }

    private var fallbackIcon: some View {
        Image(systemName: source.lowercased().contains("youtube") ? "play.rectangle.fill" : "waveform")
            .font(.system(size: 46, weight: .thin))
            .foregroundStyle(.white.opacity(0.50))
    }

    @MainActor
    private func loadArtwork() async {
        guard let artworkURL, let url = URL(string: artworkURL) else {
            loadedImage = nil
            onPaletteChange([.coverCoral, .coverPlum, .coverInk])
            return
        }

        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            guard let image = UIImage(data: data) else { return }
            loadedImage = image
            onPaletteChange(image.musicPalette)
        } catch {
            loadedImage = nil
            onPaletteChange([.coverCoral, .coverPlum, .coverInk])
        }
    }
}

private extension PadAction {
    var iconImage: UIImage? {
        guard let iconBase64, let data = Data(base64Encoded: iconBase64) else { return nil }
        return UIImage(data: data)
    }
}

private extension UIImage {
    var musicPalette: [Color] {
        guard let cgImage else { return [.coverCoral, .coverPlum, .coverInk] }

        let width = 24
        let height = 14
        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: width * height * bytesPerPixel)

        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return [.coverCoral, .coverPlum, .coverInk]
        }

        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var red = 0.0
        var green = 0.0
        var blue = 0.0
        var brightest = (r: 0.2, g: 0.2, b: 0.2, score: 0.0)

        for index in stride(from: 0, to: pixels.count, by: bytesPerPixel) {
            let r = Double(pixels[index]) / 255
            let g = Double(pixels[index + 1]) / 255
            let b = Double(pixels[index + 2]) / 255
            red += r
            green += g
            blue += b

            let saturation = max(r, g, b) - min(r, g, b)
            let brightness = (r + g + b) / 3
            let score = saturation * 0.65 + brightness * 0.35
            if score > brightest.score {
                brightest = (r, g, b, score)
            }
        }

        let count = Double(width * height)
        let base = UIColor(red: red / count, green: green / count, blue: blue / count, alpha: 1)
        let accent = UIColor(red: brightest.r, green: brightest.g, blue: brightest.b, alpha: 1)
        return [
            Color(uiColor: accent.adjusted(saturation: 1.18, brightness: 0.62)).opacity(0.96),
            Color(uiColor: base.adjusted(saturation: 1.06, brightness: 0.46)).opacity(0.96),
            Color(uiColor: base.adjusted(saturation: 0.92, brightness: 0.22))
        ]
    }
}

private extension UIColor {
    func adjusted(saturation saturationMultiplier: CGFloat, brightness brightnessMultiplier: CGFloat) -> UIColor {
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return UIColor(
            hue: hue,
            saturation: min(max(saturation * saturationMultiplier, 0.18), 1),
            brightness: min(max(brightness * brightnessMultiplier, 0.12), 0.88),
            alpha: alpha
        )
    }
}

#Preview {
    DashboardView()
        .environmentObject(MacConnection())
}
