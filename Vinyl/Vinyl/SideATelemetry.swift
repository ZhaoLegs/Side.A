import Foundation
import TelemetryDeck

/// Product analytics accepts only bounded metadata. Music titles, IDs, search
/// terms and raw errors never enter the transport.
@MainActor
enum SideATelemetry {
    enum Event: String {
        case appLaunched = "app.launched"
        case musicAuthorizationCompleted = "music.authorization.completed"
        case playbackRequested = "playback.requested"
        case playbackRequestFinished = "playback.request.finished"
        case playbackPaused = "playback.paused"
        case playbackResumeFinished = "playback.resume.finished"
        case trackSkipRequested = "playback.skip.requested"
        case lyricSeekRequested = "lyrics.seek.requested"
        case searchCompleted = "search.completed"
        case artistFollowChanged = "artist.follow.changed"
        case collectionFavoriteChanged = "collection.favorite.changed"
        case preferenceChanged = "preference.changed"
    }

    private static var initialized = false
    private static let allowedValues: [String: Set<String>] = [
        "source": ["catalog", "library", "demo"],
        "authorization": ["authorized", "denied", "restricted", "not_determined"],
        "result": ["accepted", "failed", "cancelled", "unavailable", "subscription_required",
                   "completed", "partial"],
        "direction": ["next", "previous"],
        "enabled": ["true", "false"],
        "setting": ["auto_next_album", "swipe_plays_first_track", "spatial_audio", "crossfade"],
        "count_bucket": ["0", "1_5", "6_20", "21_plus"],
    ]

    static func initialize(
        appID: String? = Bundle.main.object(forInfoDictionaryKey: "TelemetryDeckAppID") as? String,
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        guard !initialized, let appID, UUID(uuidString: appID) != nil,
              environment["XCTestConfigurationFilePath"] == nil,
              !arguments.dropFirst().contains(where: {
                  $0.hasPrefix("--debug-") || $0.hasPrefix("--record-")
                      || $0.hasPrefix("--profile") || $0.hasPrefix("--verify-") || $0 == "--no-connect"
              }) else { return }
        var config = TelemetryDeck.Config(appID: appID)
        #if DEBUG || targetEnvironment(simulator)
        config.testMode = true
        #endif
        TelemetryDeck.initialize(config: config)
        initialized = true
        signal(.appLaunched)
    }

    static func signal(_ event: Event, parameters: [String: String] = [:]) {
        guard initialized else { return }
        TelemetryDeck.signal(event.rawValue, parameters: sanitizedParameters(parameters))
    }

    static func sanitizedParameters(_ parameters: [String: String]) -> [String: String] {
        parameters.filter { allowedValues[$0.key]?.contains($0.value) == true }
    }

    static func countBucket(_ count: Int) -> String {
        switch count {
        case ...0: return "0"
        case 1...5: return "1_5"
        case 6...20: return "6_20"
        default: return "21_plus"
        }
    }
}
