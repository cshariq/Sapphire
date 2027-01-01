import SwiftUI
import AppKit

struct FocusArcadeProfile: Identifiable, Equatable {
    let id: UUID
    let name: String
    let symbol: String
    let accent: Color
}

struct FocusArcadeAmbientOption: Identifiable, Equatable {
    let id: String
    let name: String
    let symbol: String
}

struct FocusArcadeState {
    enum Stage: Equatable {
        case ready, focusing, onBreak, longBreak, paused, finished
    }

    var stage: Stage
    var timeline: FocusTimeline
    var profileName: String
    var profileSymbol: String
    var accent: Color
    var profiles: [FocusArcadeProfile]
    var selectedProfileID: UUID?
    var readyMinutes: Int
    var readyPresets: [Int]
    var planRounds: Int
    var planBreakMinutes: Int
    var breaksEnabled: Bool
    var streak: Int
    var week: [(letter: String, covered: Bool, isToday: Bool)]
    var focusedTodaySeconds: TimeInterval
    var dailyGoalMinutes: Int
    var canEndEarly: Bool
    var ambientPlaying: Bool
    var ambientSelection: String
    var ambientOptions: [FocusArcadeAmbientOption]
    var dimApps: Bool
    var hideWallpaper: Bool
    var limitApps: Bool
}

struct FocusArcadeActions {
    var start: (Int) -> Void = { _ in }
    var setReadyMinutes: (Int) -> Void = { _ in }
    var selectProfile: (UUID) -> Void = { _ in }
    var togglePause: () -> Void = {}
    var extend: () -> Void = {}
    var skipBreak: () -> Void = {}
    var end: () -> Void = {}
    var dismissFinished: () -> Void = {}
    var toggleAmbient: () -> Void = {}
    var selectAmbient: (String) -> Void = { _ in }
    var toggleDim: () -> Void = {}
    var toggleWallpaper: () -> Void = {}
    var toggleLimit: () -> Void = {}
    var cycleGoal: () -> Void = {}
}

enum FocusArcadePalette {
    static let breakColor = Color(red: 1.00, green: 0.62, blue: 0.11)
    static let longBreakColor = Color(red: 0.18, green: 0.77, blue: 0.71)
    static let pausedColor = Color(red: 0.55, green: 0.60, blue: 0.70)
    static let gold = Color(red: 1.00, green: 0.79, blue: 0.24)
    static let flame = Color(red: 1.00, green: 0.45, blue: 0.13)
    static let card = Color(white: 0.115)
    static let track = Color(white: 0.2)
    static let chip = Color(white: 0.22)
    static let chipDim = Color(white: 0.17)
    static let muted = Color(white: 0.55)

    static func surface(for color: Color) -> Color {
        color.focusBlend(Color(white: 0.07), 0.84)
    }

    static func lip(for color: Color) -> Color {
        color.focusBlend(.black, 0.38)
    }
}

struct FocusArcadeView: View {
    enum Layout { case notch, embedded }

    let state: FocusArcadeState
    let actions: FocusArcadeActions
    var now: Date? = nil
    var layout: Layout = .notch

    private var theme: Color {
        switch state.stage {
        case .ready, .focusing: return state.accent
        case .onBreak: return FocusArcadePalette.breakColor
        case .longBreak: return FocusArcadePalette.longBreakColor
        case .paused: return FocusArcadePalette.pausedColor
        case .finished: return FocusArcadePalette.gold
        }
    }

    var body: some View {
        switch layout {
        case .notch:
            HStack(spacing: 14) {
                stage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                sidebar
                    .frame(width: 236)
            }
            .padding(16)
            .frame(width: 740, height: 360)
            .animation(.spring(response: 0.45, dampingFraction: 0.82), value: state.stage)
        case .embedded:
            stage
                .frame(maxWidth: .infinity)
                .frame(height: 300)
                .animation(.spring(response: 0.45, dampingFraction: 0.82), value: state.stage)
        }
    }

    @ViewBuilder
    private var stage: some View {
        switch state.stage {
        case .ready: readyStage
        case .finished: finishedStage
        default: activeStage
        }
    }

    private var activeStage: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                profileBadge
                Spacer(minLength: 0)
                phasePill
            }
            Spacer(minLength: 6)
            HStack(spacing: 18) {
                FocusGemMascot(mood: mood, color: theme, size: 92)
                    .frame(width: 104)
                timerRing
            }
            Spacer(minLength: 8)
            FocusRoundPath(timeline: state.timeline, color: theme, now: now)
                .frame(height: 40)
            Spacer(minLength: 10)
            controls
        }
        .padding(14)
        .background(stageBackground)
    }

    private var mood: FocusGemMascot.Mood {
        switch state.stage {
        case .ready: return .ready
        case .focusing: return .focused
        case .onBreak, .longBreak: return .resting
        case .paused: return .sleepy
        case .finished: return .celebrating
        }
    }

    private var stageBackground: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
            .fill(FocusArcadePalette.surface(for: theme))
    }

    private var profileBadge: some View {
        HStack(spacing: 6) {
            Image(systemName: state.profileSymbol)
                .font(.system(size: 11, weight: .bold))
            Text(verbatim: state.profileName)
                .font(.system(size: 12, weight: .heavy, design: .rounded))
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Capsule().fill(FocusArcadePalette.chip))
    }

    private var phasePill: some View {
        let label: String = {
            switch state.stage {
            case .focusing: return String(localized: "FOCUS")
            case .onBreak: return String(localized: "BREAK")
            case .longBreak: return String(localized: "LONG BREAK")
            case .paused: return String(localized: "PAUSED")
            default: return ""
            }
        }()
        let rounds = state.timeline.plan.rounds
        let round = (state.timeline.currentSegment(at: now ?? Date())?.round ?? 0) + 1
        return HStack(spacing: 6) {
            Text(verbatim: label)
                .font(.system(size: 11, weight: .black, design: .rounded))
                .tracking(0.8)
            if rounds > 1 {
                Text(verbatim: "\(round)/\(rounds)")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .opacity(0.75)
            }
        }
        .foregroundStyle(FocusArcadePalette.lip(for: theme).focusBlend(.black, 0.35))
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Capsule().fill(theme))
    }

    private var timerRing: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let date = now ?? context.date
            let segment = state.timeline.currentSegment(at: date)
            let remaining = state.timeline.remaining(at: date)
            let length = segment?.duration ?? 1
            let progress = min(1, max(0, 1 - remaining / max(1, length)))
            ZStack {
                Circle()
                    .stroke(FocusArcadePalette.track, lineWidth: 16)
                Circle()
                    .trim(from: 0, to: max(0.002, progress))
                    .stroke(theme, style: StrokeStyle(lineWidth: 16, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 2) {
                    Text(verbatim: Self.clock(remaining))
                        .font(.system(size: 38, weight: .heavy, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                        .contentTransition(.numericText(countsDown: true))
                    Text(verbatim: ringCaption(segment: segment))
                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                        .foregroundStyle(theme)
                        .lineLimit(1)
                }
            }
            .frame(width: 150, height: 150)
        }
    }

    private func ringCaption(segment: FocusSegment?) -> String {
        if state.stage == .paused { return String(localized: "Tap resume") }
        guard let segment else { return "" }
        if segment.isFocus { return String(localized: "Stay with it") }
        return segment.isLongBreak ? String(localized: "You earned it") : String(localized: "Stretch, sip water")
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Button(action: actions.togglePause) {
                Label(
                    state.stage == .paused ? String(localized: "Resume") : String(localized: "Pause"),
                    systemImage: state.stage == .paused ? "play.fill" : "pause.fill"
                )
            }
            .buttonStyle(FocusChunkyButtonStyle(fill: theme, height: 40))

            Button(action: actions.extend) {
                Text(verbatim: "+5")
            }
            .buttonStyle(FocusChunkyButtonStyle(fill: FocusArcadePalette.chip, foreground: .white, height: 40, width: 58))
            .help(String(localized: "Add 5 minutes"))

            if state.stage == .onBreak || state.stage == .longBreak {
                Button(action: actions.skipBreak) {
                    Image(systemName: "forward.end.fill")
                }
                .buttonStyle(FocusChunkyButtonStyle(fill: FocusArcadePalette.chip, foreground: .white, height: 40, width: 50))
                .help(String(localized: "Skip break"))
            }

            Button(action: actions.end) {
                Image(systemName: state.canEndEarly ? "xmark" : "lock.fill")
            }
            .buttonStyle(FocusChunkyButtonStyle(
                fill: state.canEndEarly ? FocusArcadePalette.chip : FocusArcadePalette.chipDim,
                foreground: state.canEndEarly ? Color(red: 1, green: 0.45, blue: 0.45) : .white.opacity(0.35),
                height: 40, width: 50
            ))
            .disabled(!state.canEndEarly)
            .help(state.canEndEarly ? String(localized: "End session") : String(localized: "Strict sessions can't be ended early."))
        }
    }

    private var readyStage: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 16) {
                FocusGemMascot(mood: .ready, color: theme, size: 84)
                    .frame(width: 96)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Ready to focus?")
                        .font(.system(size: 24, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                    Text(verbatim: readySummary)
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            Spacer(minLength: 8)
            profileRow
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                ForEach(state.readyPresets, id: \.self) { minutes in
                    let selected = minutes == state.readyMinutes
                    Button { actions.setReadyMinutes(minutes) } label: {
                        Text(verbatim: "\(minutes)m")
                    }
                    .buttonStyle(FocusChunkyButtonStyle(
                        fill: selected ? theme : FocusArcadePalette.chip,
                        foreground: .white, height: 30, corner: 11, fontSize: 13
                    ))
                }
            }
            Spacer(minLength: 10)
            Button { actions.start(state.readyMinutes) } label: {
                Label(String(localized: "START FOCUS"), systemImage: "play.fill")
            }
            .buttonStyle(FocusChunkyButtonStyle(fill: theme, height: 46, fontSize: 16))
        }
        .padding(14)
        .background(stageBackground)
    }

    private var readySummary: String {
        let minutes = state.readyMinutes
        guard state.planRounds > 1 else { return String(localized: "One \(String(minutes)) minute block. Let's go!") }
        if !state.breaksEnabled {
            return String(localized: "\(String(state.planRounds)) rounds of \(String(minutes)) min, back to back.")
        }
        return String(localized: "\(String(state.planRounds)) rounds of \(String(minutes)) min with \(String(state.planBreakMinutes)) min breaks.")
    }

    private var profileRow: some View {
        ViewThatFits(in: .horizontal) {
            profileChips(compact: false)
            profileChips(compact: true)
        }
    }

    private func profileChips(compact: Bool) -> some View {
        HStack(spacing: 8) {
            ForEach(state.profiles) { profile in
                let selected = profile.id == state.selectedProfileID
                Button { actions.selectProfile(profile.id) } label: {
                    if compact && !selected {
                        Image(systemName: profile.symbol)
                            .font(.system(size: 12, weight: .bold))
                    } else {
                        HStack(spacing: 5) {
                            Image(systemName: profile.symbol)
                                .font(.system(size: 11, weight: .bold))
                            Text(verbatim: profile.name)
                                .lineLimit(1)
                        }
                    }
                }
                .buttonStyle(FocusChunkyButtonStyle(
                    fill: selected ? profile.accent : FocusArcadePalette.chip,
                    foreground: selected ? .white : .white.opacity(0.7),
                    height: 30, width: compact && !selected ? 38 : nil, corner: 15, fontSize: 12, fill_width: false
                ))
                .fixedSize()
                .help(profile.name)
            }
            Spacer(minLength: 0)
        }
    }

    private var finishedStage: some View {
        let focused = state.timeline.segments().filter(\.isFocus).reduce(0) { $0 + $1.duration }
        return ZStack {
            FocusConfetti(colors: [state.accent, FocusArcadePalette.gold, FocusArcadePalette.breakColor, FocusArcadePalette.longBreakColor, .pink])
            VStack(spacing: 10) {
                FocusGemMascot(mood: .celebrating, color: state.accent, size: 86)
                Text("Session complete!")
                    .font(.system(size: 26, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                HStack(spacing: 8) {
                    rewardChip(symbol: "clock.fill", value: "+\(Int(focused / 60))", label: String(localized: "min"), color: state.accent)
                    rewardChip(symbol: "checkmark.seal.fill", value: "\(state.timeline.plan.rounds)", label: String(localized: "rounds"), color: FocusArcadePalette.longBreakColor)
                    rewardChip(symbol: "flame.fill", value: "\(state.streak)", label: String(localized: "day streak"), color: FocusArcadePalette.flame)
                }
                HStack(spacing: 10) {
                    Button { actions.start(state.readyMinutes) } label: {
                        Label(String(localized: "GO AGAIN"), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(FocusChunkyButtonStyle(fill: FocusArcadePalette.gold, height: 40))
                    Button(action: actions.dismissFinished) {
                        Text("Done")
                    }
                    .buttonStyle(FocusChunkyButtonStyle(fill: FocusArcadePalette.chip, foreground: .white, height: 40, width: 96))
                }
                .padding(.top, 2)
            }
            .padding(14)
        }
        .background(stageBackground)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func rewardChip(symbol: String, value: String, label: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(color)
            Text(verbatim: value)
                .font(.system(size: 16, weight: .black, design: .rounded))
                .foregroundStyle(.white)
            Text(verbatim: label)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.6))
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(color.focusBlend(Color(white: 0.1), 0.72))
        )
    }

    private var sidebar: some View {
        VStack(spacing: 10) {
            streakCard
            goalCard
            toolsCard
        }
    }

    private var streakCard: some View {
        FocusStreakCard(streak: state.streak, week: state.week)
    }

    private var goalCard: some View {
        FocusGoalCard(
            focusedSeconds: state.focusedTodaySeconds,
            goalMinutes: state.dailyGoalMinutes,
            accent: state.accent,
            onTap: actions.cycleGoal
        )
    }

    private var toolsCard: some View {
        let current = state.ambientOptions.first(where: { $0.id == state.ambientSelection })
        return VStack(alignment: .leading, spacing: 7) {
            Text("Sound")
                .font(.system(size: 10, weight: .heavy, design: .rounded))
                .foregroundStyle(.white.opacity(0.5))
            HStack(spacing: 8) {
                Button(action: actions.toggleAmbient) {
                    Image(systemName: state.ambientPlaying ? "speaker.wave.2.fill" : "speaker.slash.fill")
                }
                .buttonStyle(FocusChunkyButtonStyle(
                    fill: state.ambientPlaying ? state.accent : FocusArcadePalette.chip,
                    foreground: .white, height: 30, width: 40, corner: 10, fontSize: 12
                ))
                .help(state.ambientPlaying ? String(localized: "Stop sound") : String(localized: "Play sound"))
                Button {
                    guard !state.ambientOptions.isEmpty else { return }
                    let index = state.ambientOptions.firstIndex(where: { $0.id == state.ambientSelection }) ?? -1
                    actions.selectAmbient(state.ambientOptions[(index + 1) % state.ambientOptions.count].id)
                } label: {
                    Label(current?.name ?? "", systemImage: current?.symbol ?? "waveform")
                }
                .buttonStyle(FocusChunkyButtonStyle(fill: FocusArcadePalette.chip, foreground: .white.opacity(0.9), height: 30, corner: 10, fontSize: 12))
                .help(String(localized: "Click for the next sound"))
            }
            Text("Environment")
                .font(.system(size: 10, weight: .heavy, design: .rounded))
                .foregroundStyle(.white.opacity(0.5))
                .padding(.top, 2)
            HStack(spacing: 8) {
                toolToggle("moon.fill", isOn: state.dimApps, help: String(localized: "Dim Inactive Apps"), action: actions.toggleDim)
                toolToggle("photo.fill", isOn: state.hideWallpaper, help: String(localized: "Hide Wallpaper"), action: actions.toggleWallpaper)
                toolToggle("square.stack.3d.up.fill", isOn: state.limitApps, help: String(localized: "Limit Visible Apps"), action: actions.toggleLimit)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(cardBackground)
    }

    private func toolToggle(_ symbol: String, isOn: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
        }
        .buttonStyle(FocusChunkyButtonStyle(
            fill: isOn ? state.accent : FocusArcadePalette.chip,
            foreground: isOn ? .white : .white.opacity(0.5),
            height: 30, corner: 10, fontSize: 12
        ))
        .help(help)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(FocusArcadePalette.card)
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

struct FocusStreakCard: View {
    let streak: Int
    let week: [(letter: String, covered: Bool, isToday: Bool)]
    var large = false

    var body: some View {
        VStack(alignment: .leading, spacing: large ? 12 : 8) {
            HStack(spacing: large ? 10 : 8) {
                Image(systemName: "flame.fill")
                    .font(.system(size: large ? 34 : 24, weight: .bold))
                    .foregroundStyle(FocusArcadePalette.flame)
                    .opacity(streak > 0 ? 1 : 0.35)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: "\(streak)")
                        .font(.system(size: large ? 32 : 22, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                    Text("day streak")
                        .font(.system(size: large ? 12 : 10, weight: .heavy, design: .rounded))
                        .foregroundStyle(FocusArcadePalette.flame)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 0) {
                ForEach(Array(week.enumerated()), id: \.offset) { _, day in
                    VStack(spacing: 3) {
                        ZStack {
                            Circle()
                                .fill(day.covered ? FocusArcadePalette.flame : (day.isToday ? FocusArcadePalette.chip : FocusArcadePalette.chipDim))
                            if day.covered {
                                Image(systemName: "checkmark")
                                    .font(.system(size: large ? 10 : 8, weight: .black))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: large ? 26 : 20, height: large ? 26 : 20)
                        Text(verbatim: day.letter)
                            .font(.system(size: large ? 10 : 9, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white.opacity(day.isToday ? 0.9 : 0.4))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(large ? 16 : 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(FocusArcadePalette.card))
    }
}

struct FocusGoalCard: View {
    let focusedSeconds: TimeInterval
    let goalMinutes: Int
    let accent: Color
    var large = false
    var onTap: () -> Void = {}

    var body: some View {
        let goal = max(1, goalMinutes)
        let minutes = Int(focusedSeconds / 60)
        let progress = min(1, Double(minutes) / Double(goal))
        let ring: CGFloat = large ? 68 : 44
        let line: CGFloat = large ? 10 : 7
        return Button(action: onTap) {
            HStack(spacing: large ? 16 : 12) {
                ZStack {
                    Circle().stroke(FocusArcadePalette.track, lineWidth: line)
                    Circle()
                        .trim(from: 0, to: max(0.004, progress))
                        .stroke(progress >= 1 ? FocusArcadePalette.gold : accent, style: StrokeStyle(lineWidth: line, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Image(systemName: progress >= 1 ? "trophy.fill" : "target")
                        .font(.system(size: large ? 20 : 13, weight: .bold))
                        .foregroundStyle(progress >= 1 ? FocusArcadePalette.gold : .white.opacity(0.8))
                }
                .frame(width: ring, height: ring)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Daily goal")
                        .font(.system(size: large ? 12 : 10, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white.opacity(0.5))
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(verbatim: "\(minutes)")
                            .font(.system(size: large ? 30 : 20, weight: .black, design: .rounded))
                            .foregroundStyle(.white)
                        Text(verbatim: "/ \(goal) min")
                            .font(.system(size: large ? 13 : 11, weight: .bold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.5))
                    }
                    if large {
                        Text(progress >= 1 ? String(localized: "Goal reached. Nice!") : String(localized: "Click to change your goal"))
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(progress >= 1 ? FocusArcadePalette.gold : .white.opacity(0.4))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(large ? 16 : 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(FocusArcadePalette.card))
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(String(localized: "Click to change your daily goal"))
    }
}

struct FocusWeekChart: View {
    struct Day: Identifiable {
        let id: Int
        let label: String
        let minutes: Int
        let isToday: Bool
    }

    let days: [Day]
    let accent: Color
    var goalMinutes: Int? = nil

    var body: some View {
        let peak = max(days.map(\.minutes).max() ?? 0, goalMinutes ?? 0, 30)
        let total = days.reduce(0) { $0 + $1.minutes }
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("This week")
                    .font(.system(size: 12, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white.opacity(0.5))
                Spacer()
                Text(verbatim: FocusWeekChart.duration(total))
                    .font(.system(size: 18, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
            }
            HStack(alignment: .bottom, spacing: 10) {
                ForEach(days) { day in
                    VStack(spacing: 6) {
                        Text(verbatim: day.minutes > 0 ? "\(day.minutes)" : "")
                            .font(.system(size: 10, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white.opacity(day.isToday ? 0.95 : 0.5))
                            .frame(height: 12)
                        GeometryReader { geo in
                            let height = max(8, geo.size.height * CGFloat(day.minutes) / CGFloat(peak))
                            VStack(spacing: 0) {
                                Spacer(minLength: 0)
                                ZStack(alignment: .bottom) {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(day.minutes > 0 ? FocusArcadePalette.lip(for: day.isToday ? accent : accent.focusBlend(Color(white: 0.3), 0.5)) : FocusArcadePalette.chipDim)
                                        .frame(height: height)
                                        .offset(y: 3)
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(day.minutes > 0 ? (day.isToday ? accent : accent.focusBlend(Color(white: 0.3), 0.5)) : FocusArcadePalette.chip)
                                        .frame(height: height)
                                }
                            }
                        }
                        Text(verbatim: day.label)
                            .font(.system(size: 10, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white.opacity(day.isToday ? 0.95 : 0.45))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 120)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(FocusArcadePalette.card))
    }

    static func duration(_ minutes: Int) -> String {
        minutes >= 60 ? String(localized: "\(String(minutes / 60))h \(String(minutes % 60))m") : String(localized: "\(String(minutes))m")
    }
}

struct FocusStatChip: View {
    let symbol: String
    let value: String
    let label: String
    let color: Color

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(Circle().fill(color))
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: value)
                    .font(.system(size: 17, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                Text(verbatim: label)
                    .font(.system(size: 10, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white.opacity(0.5))
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(FocusArcadePalette.card))
    }
}

struct FocusChunkyButtonStyle: ButtonStyle {
    var fill: Color
    var foreground: Color = .white
    var height: CGFloat = 40
    var width: CGFloat? = nil
    var corner: CGFloat = 14
    var fontSize: CGFloat = 14
    var fill_width: Bool = true

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let lipHeight: CGFloat = height >= 36 ? 4 : 3
        let pressed = configuration.isPressed && isEnabled
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        return configuration.label
            .font(.system(size: fontSize, weight: .heavy, design: .rounded))
            .labelStyle(.titleAndIcon)
            .foregroundStyle(foreground)
            .lineLimit(1)
            .padding(.horizontal, width == nil ? 12 : 0)
            .frame(width: width)
            .frame(maxWidth: width == nil && fill_width ? .infinity : nil)
            .frame(height: height)
            .background(shape.fill(fill))
            .offset(y: pressed ? lipHeight : 0)
            .background(shape.fill(FocusArcadePalette.lip(for: fill)).offset(y: lipHeight))
            .padding(.bottom, lipHeight)
            .contentShape(shape)
            .animation(.spring(response: 0.18, dampingFraction: 0.6), value: pressed)
    }
}

struct FocusRoundPath: View {
    let timeline: FocusTimeline
    let color: Color
    var now: Date? = nil

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let date = now ?? context.date
            let segments = timeline.segments()
            let current = timeline.currentSegment(at: date)?.index ?? segments.count
            let nodeSize: CGFloat = timeline.plan.rounds > 7 ? 22 : 30
            HStack(spacing: 0) {
                ForEach(segments, id: \.index) { segment in
                    if segment.isFocus {
                        node(segment, current: current, size: nodeSize)
                    } else {
                        connector(segment, current: current)
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func node(_ segment: FocusSegment, current: Int, size: CGFloat) -> some View {
        let done = segment.index < current
        let active = segment.index == current
        let fill = done || active ? color : FocusArcadePalette.chip
        return ZStack {
            Circle()
                .fill(done || active ? FocusArcadePalette.lip(for: color) : FocusArcadePalette.chipDim)
                .offset(y: 3)
            Circle().fill(fill)
            if done {
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.42, weight: .black))
                    .foregroundStyle(.white)
            } else if active {
                Image(systemName: "bolt.fill")
                    .font(.system(size: size * 0.42, weight: .black))
                    .foregroundStyle(.white)
            } else {
                Text(verbatim: "\(segment.round + 1)")
                    .font(.system(size: size * 0.4, weight: .black, design: .rounded))
                    .foregroundStyle(FocusArcadePalette.muted)
            }
        }
        .frame(width: active ? size + 10 : size, height: active ? size + 10 : size)
    }

    private func connector(_ segment: FocusSegment, current: Int) -> some View {
        let done = segment.index < current
        let active = segment.index == current
        return ZStack {
            Capsule()
                .fill(done ? color : FocusArcadePalette.chip)
                .frame(height: 6)
            if segment.isLongBreak {
                Image(systemName: "gift.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(active || done ? FocusArcadePalette.gold : FocusArcadePalette.muted)
                    .padding(5)
                    .background(Circle().fill(FocusArcadePalette.chipDim))
            } else if active {
                Image(systemName: "cup.and.saucer.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(FocusArcadePalette.breakColor)
                    .padding(5)
                    .background(Circle().fill(FocusArcadePalette.chipDim))
            }
        }
        .frame(minWidth: 10, maxWidth: segment.isLongBreak ? 46 : 34)
    }
}

struct FocusGemMascot: View {
    enum Mood { case ready, focused, resting, sleepy, celebrating }

    let mood: Mood
    let color: Color
    var size: CGFloat = 90

    var body: some View {
        ZStack {
            Ellipse()
                .fill(Color(white: 0.05))
                .frame(width: size * 0.7, height: size * 0.12)
                .offset(y: size * 0.52)
            GemBody()
                .fill(FocusArcadePalette.lip(for: color))
                .offset(y: size * 0.045)
            GemBody()
                .fill(color)
            GemFacet(.crown)
                .fill(color.focusBlend(.white, 0.26))
            GemFacet(.table)
                .fill(color.focusBlend(.white, 0.42))
            GemFacet(.leftPavilion)
                .fill(color.focusBlend(.white, 0.1))
            GemFacet(.rightPavilion)
                .fill(color.focusBlend(.black, 0.16))
            face
                .offset(y: size * 0.08)
            if mood == .sleepy {
                Text(verbatim: "z")
                    .font(.system(size: size * 0.2, weight: .black, design: .rounded))
                    .foregroundStyle(.white.opacity(0.8))
                    .offset(x: size * 0.42, y: -size * 0.38)
                Text(verbatim: "z")
                    .font(.system(size: size * 0.14, weight: .black, design: .rounded))
                    .foregroundStyle(.white.opacity(0.6))
                    .offset(x: size * 0.55, y: -size * 0.52)
            }
            if mood == .celebrating {
                ForEach(0..<3) { i in
                    Image(systemName: "sparkle")
                        .font(.system(size: size * [0.18, 0.13, 0.15][i], weight: .bold))
                        .foregroundStyle(FocusArcadePalette.gold)
                        .offset(x: size * [-0.55, 0.56, 0.45][i], y: size * [-0.35, -0.42, 0.18][i])
                }
            }
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private var face: some View {
        let eyeSpacing = size * 0.24
        let eye = size * 0.15
        HStack(spacing: eyeSpacing - eye) {
            ForEach(0..<2, id: \.self) { side in
                eyeView(eye: eye, side: side)
            }
        }
        .overlay(alignment: .bottom) {
            mouth
                .offset(y: size * 0.16)
        }
    }

    @ViewBuilder
    private func eyeView(eye: CGFloat, side: Int) -> some View {
        switch mood {
        case .ready:
            ZStack {
                Ellipse().fill(.white).frame(width: eye, height: eye * 1.15)
                Circle().fill(Color.black.opacity(0.85)).frame(width: eye * 0.55).offset(x: eye * 0.08, y: eye * 0.08)
                Circle().fill(.white).frame(width: eye * 0.2).offset(x: eye * 0.18, y: -eye * 0.05)
            }
        case .focused:
            ZStack {
                Ellipse().fill(.white).frame(width: eye, height: eye * 1.05)
                Circle().fill(Color.black.opacity(0.85)).frame(width: eye * 0.55).offset(y: eye * 0.12)
                Rectangle()
                    .fill(FocusArcadePalette.lip(for: color))
                    .frame(width: eye * 1.25, height: eye * 0.42)
                    .rotationEffect(.degrees(side == 0 ? 7 : -7))
                    .offset(y: -eye * 0.5)
            }
            .clipShape(Ellipse().size(width: eye, height: eye * 1.05).offset(x: 0, y: 0))
            .frame(width: eye, height: eye * 1.05)
        case .resting, .celebrating:
            ArcShape(upward: true)
                .stroke(Color.black.opacity(0.75), style: StrokeStyle(lineWidth: eye * 0.26, lineCap: .round))
                .frame(width: eye, height: eye * 0.55)
        case .sleepy:
            Capsule()
                .fill(Color.black.opacity(0.7))
                .frame(width: eye, height: eye * 0.22)
        }
    }

    @ViewBuilder
    private var mouth: some View {
        switch mood {
        case .celebrating:
            ArcShape(upward: false, closed: true)
                .fill(Color.black.opacity(0.75))
                .frame(width: size * 0.2, height: size * 0.12)
        case .focused:
            ArcShape(upward: false)
                .stroke(Color.black.opacity(0.65), style: StrokeStyle(lineWidth: size * 0.028, lineCap: .round))
                .frame(width: size * 0.1, height: size * 0.035)
        case .sleepy:
            Circle()
                .fill(Color.black.opacity(0.55))
                .frame(width: size * 0.05)
        case .ready, .resting:
            ArcShape(upward: false)
                .stroke(Color.black.opacity(0.7), style: StrokeStyle(lineWidth: size * 0.03, lineCap: .round))
                .frame(width: size * 0.16, height: size * 0.07)
        }
    }
}

private struct GemBody: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: w * 0.28, y: h * 0.08))
        p.addLine(to: CGPoint(x: w * 0.72, y: h * 0.08))
        p.addLine(to: CGPoint(x: w * 0.95, y: h * 0.34))
        p.addLine(to: CGPoint(x: w * 0.5, y: h * 0.95))
        p.addLine(to: CGPoint(x: w * 0.05, y: h * 0.34))
        p.closeSubpath()
        return p.strokedPath(StrokeStyle(lineWidth: w * 0.08, lineJoin: .round)).union(p)
    }
}

private struct GemFacet: Shape {
    enum Part { case crown, table, leftPavilion, rightPavilion }
    let part: Part

    init(_ part: Part) { self.part = part }

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: w * x, y: h * y) }
        var p = Path()
        switch part {
        case .crown:
            p.addLines([pt(-0.1, -0.1), pt(1.1, -0.1), pt(1.1, 0.34), pt(-0.1, 0.34)])
        case .table:
            p.addLines([pt(0.34, -0.1), pt(0.66, -0.1), pt(0.6, 0.34), pt(0.4, 0.34)])
        case .leftPavilion:
            p.addLines([pt(-0.1, 0.34), pt(0.4, 0.34), pt(0.5, 1.1), pt(-0.1, 1.1)])
        case .rightPavilion:
            p.addLines([pt(0.6, 0.34), pt(1.1, 0.34), pt(1.1, 1.1), pt(0.5, 1.1)])
        }
        p.closeSubpath()
        return p.intersection(GemBody().path(in: rect))
    }
}

private struct ArcShape: Shape {
    var upward: Bool
    var closed: Bool = false

    func path(in rect: CGRect) -> Path {
        var p = Path()
        if upward {
            p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY), control: CGPoint(x: rect.midX, y: rect.minY - rect.height * 0.6))
        } else {
            p.move(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.midX, y: rect.maxY + rect.height * 0.6))
            if closed { p.closeSubpath() }
        }
        return p
    }
}

private struct FocusConfetti: View {
    let colors: [Color]
    @State private var burst = false

    private static let pieces: [(x: CGFloat, y: CGFloat, r: Double, w: CGFloat, h: CGFloat)] = (0..<34).map { i in
        let a = Double(i) * 2.399963
        let radius = 0.30 + 0.17 * Double((i * 37) % 100) / 100
        let y = sin(a) * radius * 0.9
        return (
            x: CGFloat(cos(a) * radius),
            y: CGFloat(y > 0.05 ? -y * 0.6 : y),
            r: Double((i * 53) % 180),
            w: CGFloat(4 + (i % 3) * 2),
            h: CGFloat(8 + (i % 4) * 2)
        )
    }

    var body: some View {
        GeometryReader { geo in
            ForEach(Array(Self.pieces.enumerated()), id: \.offset) { index, piece in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(colors[index % colors.count])
                    .frame(width: piece.w, height: piece.h)
                    .rotationEffect(.degrees(piece.r + (burst ? 160 : 0)))
                    .position(
                        x: geo.size.width / 2 + (burst ? piece.x * geo.size.width : 0),
                        y: geo.size.height * 0.36 + (burst ? piece.y * geo.size.height : 0)
                    )
                    .opacity(burst ? 0.9 : 0)
            }
        }
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(.spring(response: 0.9, dampingFraction: 0.7)) { burst = true }
        }
    }
}

extension Color {
    func focusBlend(_ other: Color, _ fraction: CGFloat) -> Color {
        let base = NSColor(self).usingColorSpace(.sRGB) ?? NSColor(self)
        let target = NSColor(other).usingColorSpace(.sRGB) ?? NSColor(other)
        return Color(nsColor: base.blended(withFraction: fraction, of: target) ?? base)
    }
}
