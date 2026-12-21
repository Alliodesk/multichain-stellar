import DyorKit
import Foundation

/// The read of the owner's links (`AppLinks`) for the Stellar app, whose root (`StellarAppRoot`) never runs `UpdateGate`:
/// the same public `app_config` row 'ios', at launch and on every return to the foreground, at most once every ten
/// minutes. It adopts the links only (kept on this iPhone for the next launch) and nothing else of the row: the minimum
/// build and the switches stay `UpdateGate`'s, for `RootView`. Fails open: a failed or unreadable read keeps the links
/// the app has.
@MainActor
enum AppLinksRead {
    private static var lastRead: Date?
    private static var reading = false
    private static let interval: TimeInterval = 10 * 60

    static func refresh(client: SupabaseClient) async {
        guard !reading else { return }
        if let lastRead, Date().timeIntervalSince(lastRead) < interval { return }
        reading = true
        defer { reading = false }
        lastRead = Date()
        guard let config = try? await client.iosAppConfig() else { return }
        AppLinks.adopt(config.links)
    }
}
