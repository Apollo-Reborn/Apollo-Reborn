import Foundation

#if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
#if APOLLO_TWEAK
@_weakLinked import ActivityKit // the tweak loads on iOS 14
#else
import ActivityKit
#endif

/// What the "Floating Tabs outside Apollo" Live Activity shows. This one file is
/// compiled into both the tweak, which starts and updates the activity
/// (src/ApolloFloatingTabsActivity.swift), and this extension, which draws it:
/// ActivityKit pairs the two by the type's unqualified name and passes the
/// values as `Codable`, so they can't drift apart.
///
/// Attributes and state share a 4 KB limit, and the extension can read nothing
/// else (no network in a Live Activity, no shared app group in a sideload).
@available(iOS 16.1, *)
struct FloatingTabsActivityAttributes: ActivityAttributes {
    struct Tab: Codable, Hashable {
        /// The tab's identity in the app: "t3_…" for a post, "feed:/r/…" for a feed.
        var key: String
        var title: String
    }

    struct ContentState: Codable, Hashable {
        /// Front tab first: the one the compact Dynamic Island shows and opens.
        var tabs: [Tab]
        /// A picture of every tab's face side by side, squares in the same order.
        var faces: Data?
    }
}
#endif
