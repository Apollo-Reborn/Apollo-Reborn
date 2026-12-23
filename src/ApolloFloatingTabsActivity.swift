import Foundation
import UIKit

#if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
// ActivityKit is iOS 16.1+; the tweak loads on iOS 14.
@_weakLinked import ActivityKit
#endif

// Floating Tabs outside Apollo ("Show Outside Apollo", off by default). iOS lets
// no app draw over another one, so the bubbles themselves can't stay up; a Live
// Activity can. While tabs are open one lists them in the Dynamic Island and on
// the Lock Screen, and tapping a tab there opens it (apollo://reborn/tab, see
// ApolloQuickActions.xm). iOS hides an app's own activity while the app is in
// front, so nothing doubles up with the bubbles.
//
// The views are in the Reborn widget extension (FloatingTabsLiveActivity.swift);
// the attributes type is one file compiled into both. Everything the activity
// shows travels in its content state, 4 KB in all, because a sideloaded app and
// its extension share no storage: hence one picture for every face, shrunk until
// it fits.
@objc(ApolloFloatingTabsActivity)
public final class ApolloFloatingTabsActivity: NSObject {
    /// This iPhone or iPad can show it: iOS 17 (the widget extension's floor)
    /// and a build that contains the extension.
    @objc public static let isSupported: Bool = {
        #if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
        guard #available(iOS 17.0, *), !ProcessInfo.processInfo.isiOSAppOnMac,
              let plugIns = Bundle.main.builtInPlugInsURL else { return false }
        return FileManager.default.fileExists(atPath: plugIns.appendingPathComponent("ApolloRebornWidgets.appex").path)
        #else
        return false
        #endif
    }()

    /// ApolloLog, handed over by ApolloFloatingTabs.xm: a line from os_log alone
    /// never reaches the log people export.
    @objc public static var log: ((String) -> Void)?

    /// Live Activities are allowed for Apollo in iOS Settings.
    @objc public static var isAllowed: Bool {
        #if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
        if #available(iOS 17.0, *), isSupported { return ActivityAuthorizationInfo().areActivitiesEnabled }
        #endif
        return false
    }

    /// Makes the activity show these tabs, front one first; none ends it. `faces`
    /// runs parallel to `keys` and `titles`. Main thread; only a call made with
    /// the app in front can start one.
    @objc public static func show(keys: [String], titles: [String], faces: [UIImage]) {
        #if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
        guard #available(iOS 17.0, *), isSupported else { return }
        FloatingTabsActivityPresenter.shared.show(keys: keys, titles: titles, faces: faces)
        #endif
    }
}

#if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
@available(iOS 17.0, *)
private final class FloatingTabsActivityPresenter {
    static let shared = FloatingTabsActivityPresenter()

    private typealias TabsActivity = Activity<FloatingTabsActivityAttributes>
    /// ActivityKit's limit for attributes and state together, less some margin.
    private static let payloadLimit = 3900
    /// iOS ends an activity after eight hours and only an app in front can start
    /// one, so leaving Apollo replaces any this old: seven hours are always left.
    private static let renewalAge: TimeInterval = 3600

    private struct Contents: Equatable {
        let keys: [String]
        let titles: [String]
        let faces: Data
    }

    private var activity: TabsActivity?
    private var startedAt = Date.distantPast
    private var shown: Contents?
    private var lastWork: Task<Void, Never>?

    func show(keys: [String], titles: [String], faces: [UIImage]) {
        guard !keys.isEmpty, keys.count == titles.count, keys.count == faces.count else {
            endAll()
            return
        }
        // One left by an earlier run of the app is out of reach of `activity`: start over.
        let usable = activity?.activityState == .active && Date().timeIntervalSince(startedAt) < Self.renewalAge
        // Every glance at Control Center comes through here, mostly with nothing
        // new to show: find that out before drawing the pictures again.
        let contents = Contents(keys: keys, titles: titles, faces: FloatingTabsFaceStrip.fingerprint(of: faces))
        if usable, contents == shown { return }
        guard usable || UIApplication.shared.applicationState != .background else { return }
        let state = Self.state(keys: keys, titles: titles, faces: faces)
        if usable, let activity {
            shown = contents
            ApolloFloatingTabsActivity.log?("Activity updated to \(keys.count) tab(s)")
            enqueue { await activity.update(ActivityContent(state: state, staleDate: nil)) }
            return
        }
        endAll()
        do {
            activity = try TabsActivity.request(attributes: FloatingTabsActivityAttributes(),
                                                content: ActivityContent(state: state, staleDate: nil))
            startedAt = Date()
            shown = contents
            ApolloFloatingTabsActivity.log?("Activity started with \(keys.count) tab(s), \(state.faces?.count ?? 0) bytes of pictures")
        } catch {
            ApolloFloatingTabsActivity.log?("Activity not started: \(error)")
        }
    }

    private func endAll() {
        activity = nil
        shown = nil
        for old in TabsActivity.activities {
            enqueue { await old.end(nil, dismissalPolicy: .immediate) }
        }
    }

    /// Updates reach the system in the order they were made.
    private func enqueue(_ work: @escaping () async -> Void) {
        let previous = lastWork
        lastWork = Task {
            await previous?.value
            await work()
        }
    }

    /// The tabs with the sharpest picture of their faces that still fits.
    private static func state(keys: [String], titles: [String], faces: [UIImage]) -> FloatingTabsActivityAttributes.ContentState {
        let titleLength = keys.count > 3 ? 24 : 60 // more than their cells show
        let tabs = zip(keys, titles).map { FloatingTabsActivityAttributes.Tab(key: $0, title: String($1.prefix(titleLength))) }
        let strip = FloatingTabsFaceStrip.sharpest(of: faces) { strip in
            let state = FloatingTabsActivityAttributes.ContentState(tabs: tabs, faces: strip)
            guard let size = try? JSONEncoder().encode(state).count else { return false }
            return size <= payloadLimit
        }
        return FloatingTabsActivityAttributes.ContentState(tabs: tabs, faces: strip)
    }
}
#endif
