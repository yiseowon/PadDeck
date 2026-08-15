import SwiftUI

@main
struct PadDeckApp: App {
    @StateObject private var connection = MacConnection()

    var body: some Scene {
        WindowGroup {
            DashboardView()
                .environmentObject(connection)
                .task {
                    connection.start()
                }
        }
    }
}
