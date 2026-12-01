#if os(iOS)
import ActivityKit
import Foundation

/// Starts, refreshes and ends the Live Activity of a streaming session.
@MainActor
final class SessionActivity {
    private var activity: Activity<SessionActivityAttributes>?
    private var timer: Timer?

    func start(_ session: StreamSession) {
        end()
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let attributes = SessionActivityAttributes(console: session.console.nickname, started: Date())
        activity = try? Activity.request(attributes: attributes, content: .init(state: state(session), staleDate: nil))
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self, weak session] _ in
            MainActor.assumeIsolated {
                guard let self, let session, let activity = self.activity else { return }
                let content = ActivityContent(state: self.state(session), staleDate: nil)
                Task { await activity.update(content) }
            }
        }
    }

    func end() {
        timer?.invalidate()
        timer = nil
        guard let activity else { return }
        self.activity = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    private func state(_ session: StreamSession) -> SessionActivityAttributes.ContentState {
        let stats = session.history.last?.stats
        return .init(game: session.game, latencyMs: Int((stats?.rttMs ?? 0).rounded()),
                     mbps: stats?.bitrateMbps ?? 0, viaInternet: session.viaInternet)
    }
}
#endif
