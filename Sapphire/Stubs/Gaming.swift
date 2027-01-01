#if !SAPPHIRE_FULL_BUILD
import Combine
import SwiftUI

struct NotchSwipes: Codable, Equatable {}

enum GameFigure: String, Codable {
    case frames
}

struct GamingOptions: Codable, Equatable {
    static let searchTerms: [String] = []

    var showsStats = false
    var stats: [GameFigure] = []
    var swipes = NotchSwipes()
    var usualSwipes = NotchSwipes()
}

struct GameFigures: Equatable {}

struct GameStatsPayload: Equatable {
    init?(_ figures: GameFigures, showing chosen: [GameFigure]) { nil }
}

@MainActor
final class GameLink: ObservableObject {
    struct Game: Equatable, Identifiable {
        let id: UUID
    }

    static let shared = GameLink()

    @Published private(set) var game: Game?
    @Published private(set) var figures: GameFigures?
    @Published private(set) var isMusicMoment = false

    var options: GamingOptions? { nil }

    func start() {}
    func stop() {}
}

@MainActor
final class GameMusicLink {
    static let shared = GameMusicLink()

    func start() {}
    func stop() {}
}

enum GamingNotchPolicy {
    static func hides(_ activity: ActivityType, options: GamingOptions, isMusicMoment: Bool, isAlerting: Bool = false) -> Bool { false }
    static func yieldsToStats(_ activity: ActivityType, options: GamingOptions) -> Bool { false }
}

enum GameStatsActivityView {
    static func left(for payload: GameStatsPayload) -> some View { EmptyView() }
    static func right(for payload: GameStatsPayload) -> some View { EmptyView() }
}

@MainActor
enum NotchSwipePerformer {
    static func perform(_ vector: CGVector, swipes: NotchSwipes) -> Bool { false }
}
#endif
