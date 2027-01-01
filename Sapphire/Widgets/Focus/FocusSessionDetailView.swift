import AppKit
import SwiftUI

@MainActor
struct FocusSessionDetailView: View {
    @Binding var navigationStack: [NotchWidgetMode]

    var body: some View {
        FocusArcadeLiveView(layout: .notch)
    }
}

@MainActor
struct FocusArcadeLiveView: View {
    var layout: FocusArcadeView.Layout = .notch
    @ObservedObject private var focusManager = FocusSessionManager.shared
    @ObservedSettings var settings: SettingsObserver
    @StateObject private var ambient = FocusAmbientSoundManager.shared
    @StateObject private var profileStore = FocusProfileStore.shared

    @AppStorage("focusDailyGoalMinutes") private var dailyGoalMinutes = 120
    @State private var readyMinutes: Int = 25

    private static let goalSteps = [30, 60, 90, 120, 180, 240]
    private static let presetMinutes = [15, 25, 45, 60, 90]

    static let weekdayLetter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEEEE")
        return formatter
    }()

    var body: some View {
        FocusArcadeView(state: arcadeState, actions: arcadeActions, layout: layout)
            .onAppear { readyMinutes = max(1, profileStore.activeProfile.durationSeconds / 60) }
            .onChange(of: profileStore.activeProfileID) { _, _ in
                readyMinutes = max(1, profileStore.activeProfile.durationSeconds / 60)
            }
    }

    private var stage: FocusArcadeState.Stage {
        switch focusManager.phase {
        case .idle: return .ready
        case .finished: return .finished
        case .focusing: return focusManager.isPaused ? .paused : .focusing
        case .onBreak:
            if focusManager.isPaused { return .paused }
            return focusManager.isLongBreak ? .longBreak : .onBreak
        }
    }

    private var arcadeState: FocusArcadeState {
        let active = profileStore.activeProfile
        let shown = focusManager.isSessionActive || focusManager.phase == .finished ? focusManager.sessionProfile : active
        let plan = active.plan
        var presets = Self.presetMinutes
        if !presets.contains(readyMinutes) { presets = (presets + [readyMinutes]).sorted() }
        return FocusArcadeState(
            stage: stage,
            timeline: focusManager.timeline,
            profileName: shown.name,
            profileSymbol: shown.symbolName,
            accent: shown.accentColor,
            profiles: profileStore.profiles.map {
                FocusArcadeProfile(id: $0.id, name: $0.name, symbol: $0.symbolName, accent: $0.accentColor)
            },
            selectedProfileID: profileStore.activeProfileID,
            readyMinutes: readyMinutes,
            readyPresets: Array(presets.prefix(6)),
            planRounds: plan.rounds,
            planBreakMinutes: max(1, plan.breakSeconds / 60),
            breaksEnabled: plan.breaksEnabled,
            streak: focusManager.streakSnapshot.streak,
            week: week,
            focusedTodaySeconds: focusManager.completedToday,
            dailyGoalMinutes: dailyGoalMinutes,
            canEndEarly: focusManager.canEndSessionEarly,
            ambientPlaying: ambient.isPlaying,
            ambientSelection: settings.settings.focusAmbientSoundType.rawValue,
            ambientOptions: FocusAmbientSoundType.allCases.map {
                FocusArcadeAmbientOption(id: $0.rawValue, name: $0.displayName, symbol: $0.systemImage)
            },
            dimApps: settings.settings.focusDimInactiveApps,
            hideWallpaper: settings.settings.focusHideWallpaper,
            limitApps: settings.settings.focusAppLimitEnabled
        )
    }

    static func week(for manager: FocusSessionManager) -> [(letter: String, covered: Bool, isToday: Bool)] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return (0..<7).reversed().compactMap { daysAgo in
            guard let date = calendar.date(byAdding: .day, value: -daysAgo, to: today) else { return nil }
            return (
                letter: weekdayLetter.string(from: date),
                covered: manager.isStreakCovered(date),
                isToday: daysAgo == 0
            )
        }
    }

    static func weekChart(for manager: FocusSessionManager) -> [FocusWeekChart.Day] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let data = manager.weeklyData
        return data.enumerated().map { index, entry in
            let daysAgo = data.count - 1 - index
            let date = calendar.date(byAdding: .day, value: -daysAgo, to: today) ?? today
            return FocusWeekChart.Day(
                id: index,
                label: weekdayLetter.string(from: date),
                minutes: Int(entry.seconds / 60),
                isToday: daysAgo == 0
            )
        }
    }

    private var week: [(letter: String, covered: Bool, isToday: Bool)] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return (0..<7).reversed().compactMap { daysAgo in
            guard let date = calendar.date(byAdding: .day, value: -daysAgo, to: today) else { return nil }
            return (
                letter: Self.weekdayLetter.string(from: date),
                covered: focusManager.isStreakCovered(date),
                isToday: daysAgo == 0
            )
        }
    }

    private var arcadeActions: FocusArcadeActions {
        FocusArcadeActions(
            start: { minutes in focusManager.startFocusSession(duration: TimeInterval(minutes * 60)) },
            setReadyMinutes: { readyMinutes = $0 },
            selectProfile: { profileStore.select($0) },
            togglePause: { focusManager.togglePause() },
            extend: { focusManager.extend(by: 5 * 60) },
            skipBreak: { focusManager.skipBlock() },
            end: { focusManager.stopSession() },
            dismissFinished: { focusManager.dismissFinishedSession() },
            toggleAmbient: {
                if ambient.isPlaying {
                    ambient.stop()
                } else {
                    ambient.start(type: settings.settings.focusAmbientSoundType, volume: settings.settings.focusAmbientSoundVolume)
                }
            },
            selectAmbient: { raw in
                guard let type = FocusAmbientSoundType(rawValue: raw) else { return }
                settings.settings.focusAmbientSoundType = type
                if ambient.isPlaying { ambient.setType(type) }
            },
            toggleDim: { settings.settings.focusDimInactiveApps.toggle() },
            toggleWallpaper: { settings.settings.focusHideWallpaper.toggle() },
            toggleLimit: { settings.settings.focusAppLimitEnabled.toggle() },
            cycleGoal: {
                let next = Self.goalSteps.first { $0 > dailyGoalMinutes } ?? Self.goalSteps[0]
                dailyGoalMinutes = next
            }
        )
    }
}
