#if os(iOS) && canImport(ActivityKit)
import ActivityKit
import Foundation

/// The Live Activity of a game streaming on the iPhone or iPad: Lock Screen and Dynamic Island.
struct SessionActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var game: String?
        var latencyMs: Int
        var mbps: Double
        var viaInternet: Bool
    }
    var console: String
    var started: Date
}
#endif
