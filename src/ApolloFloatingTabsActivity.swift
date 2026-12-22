import Foundation
import ImageIO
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

    private var activity: TabsActivity?
    private var startedAt = Date.distantPast
    private var shown: FloatingTabsActivityAttributes.ContentState?
    private var lastWork: Task<Void, Never>?

    func show(keys: [String], titles: [String], faces: [UIImage]) {
        guard !keys.isEmpty, keys.count == titles.count, keys.count == faces.count else {
            endAll()
            return
        }
        let state = Self.state(keys: keys, titles: titles, faces: faces)
        // One left by an earlier run of the app is out of reach of `activity`: start over.
        let usable = activity?.activityState == .active && Date().timeIntervalSince(startedAt) < Self.renewalAge
        if usable, let activity {
            guard state != shown else { return }
            shown = state
            ApolloFloatingTabsActivity.log?("Activity updated to \(keys.count) tab(s)")
            enqueue { await activity.update(ActivityContent(state: state, staleDate: nil)) }
            return
        }
        guard UIApplication.shared.applicationState != .background else { return }
        endAll()
        do {
            activity = try TabsActivity.request(attributes: FloatingTabsActivityAttributes(),
                                                content: ActivityContent(state: state, staleDate: nil))
            startedAt = Date()
            shown = state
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

    /// The sharpest strip of faces that fits: eight tabs get about 48 pixels each,
    /// one or two all there is.
    private static func state(keys: [String], titles: [String], faces: [UIImage]) -> FloatingTabsActivityAttributes.ContentState {
        let titleLength = keys.count > 3 ? 24 : 60 // more than their cells show
        let tabs = zip(keys, titles).map { FloatingTabsActivityAttributes.Tab(key: $0, title: String($1.prefix(titleLength))) }
        for side in [96, 72, 60, 48, 40, 32] {
            for quality in [0.6, 0.3, 0.15] {
                guard let strip = strip(of: faces, side: side, quality: quality) else { continue }
                let state = FloatingTabsActivityAttributes.ContentState(tabs: tabs, faces: strip)
                if let size = try? JSONEncoder().encode(state).count, size <= payloadLimit { return state }
            }
        }
        return FloatingTabsActivityAttributes.ContentState(tabs: tabs, faces: nil)
    }

    /// HEIC: at these sizes a JPEG twice as big looks worse.
    private static func strip(of faces: [UIImage], side: Int, quality: Double) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let edge = CGFloat(side)
        let size = CGSize(width: edge * CGFloat(faces.count), height: edge)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for (index, face) in faces.enumerated() {
                face.draw(in: CGRect(x: edge * CGFloat(index), y: 0, width: edge, height: edge))
            }
        }
        let data = NSMutableData()
        guard let cgImage = image.cgImage,
              let destination = CGImageDestinationCreateWithData(data, "public.heic" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, cgImage, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
#endif
