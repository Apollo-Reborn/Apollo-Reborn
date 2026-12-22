import ActivityKit
import SwiftUI
import UIKit
import WidgetKit

/// Floating Tabs while Apollo isn't on screen: the open tabs in the Dynamic
/// Island and on the Lock Screen, each one a link back to its post or subreddit.
/// Off unless "Show Outside Apollo" is on. See `FloatingTabsActivityAttributes`.
struct FloatingTabsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FloatingTabsActivityAttributes.self) { context in
            FloatingTabsList(tabs: FloatingTabFace.all(in: context.state), gridIcon: 38)
                .padding(14)
                .widgetURL(context.state.tabs.first?.url)
        } dynamicIsland: { context in
            let tabs = FloatingTabFace.all(in: context.state)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    // Two rows and their titles under the camera, in 160 points.
                    FloatingTabsList(tabs: tabs, gridIcon: 30)
                }
            } compactLeading: {
                FloatingTabIcon(tab: tabs.first, size: 24)
            } compactTrailing: {
                if tabs.count == 2 {
                    FloatingTabIcon(tab: tabs.last, size: 24)
                } else if tabs.count > 2 {
                    Text("+\(tabs.count - 1)").font(.footnote).fontWeight(.semibold).monospacedDigit()
                }
            } minimal: {
                FloatingTabIcon(tab: tabs.first, size: 22)
            }
            .widgetURL(context.state.tabs.first?.url)
        }
    }
}

extension FloatingTabsActivityAttributes.Tab {
    /// `apollo://reborn/tab?key=…`, handled by ApolloQuickActions.xm.
    var url: URL? {
        var components = URLComponents()
        components.scheme = "apollo"
        components.host = "reborn"
        components.path = "/tab"
        components.queryItems = [URLQueryItem(name: "key", value: key)]
        return components.url
    }
}

/// One tab with its own square cut out of the strip.
private struct FloatingTabFace: Identifiable {
    let tab: FloatingTabsActivityAttributes.Tab
    let image: UIImage?
    var id: String { tab.key }

    static func all(in state: FloatingTabsActivityAttributes.ContentState) -> [FloatingTabFace] {
        let strip = state.faces.flatMap { UIImage(data: $0)?.cgImage }
        let side = strip?.height ?? 0
        return state.tabs.enumerated().map { index, tab in
            let square = strip?.cropping(to: CGRect(x: index * side, y: 0, width: side, height: side))
            return FloatingTabFace(tab: tab, image: square.map { UIImage(cgImage: $0) })
        }
    }
}

private struct FloatingTabIcon: View {
    let tab: FloatingTabFace?
    let size: CGFloat

    var body: some View {
        Group {
            if let image = tab?.image {
                Image(uiImage: image).resizable().interpolation(.high).scaledToFill()
            } else {
                Image("ApolloAvatar").resizable().scaledToFit()
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityLabel(tab?.tab.title ?? "Apollo")
    }
}

/// Up to three tabs as rows with room for the title, more as a grid of four a row.
private struct FloatingTabsList: View {
    let tabs: [FloatingTabFace]
    let gridIcon: CGFloat

    var body: some View {
        if tabs.count <= 3 {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(tabs) { item in
                    link(item) {
                        HStack(spacing: 10) {
                            FloatingTabIcon(tab: item, size: 34)
                            Text(item.tab.title).font(.subheadline).fontWeight(.medium).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        } else {
            VStack(spacing: 6) {
                ForEach(Array(stride(from: 0, to: tabs.count, by: 4)), id: \.self) { start in
                    HStack(alignment: .top, spacing: 6) {
                        ForEach(tabs[start..<min(start + 4, tabs.count)]) { item in
                            link(item) {
                                VStack(spacing: 2) {
                                    FloatingTabIcon(tab: item, size: gridIcon)
                                    Text(item.tab.title).font(.caption2).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity)
                            }
                        }
                        // A short last row keeps the columns of the one above.
                        ForEach(0..<max(0, start + 4 - tabs.count), id: \.self) { _ in
                            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func link<Content: View>(_ item: FloatingTabFace, @ViewBuilder content: () -> Content) -> some View {
        if let url = item.tab.url {
            Link(destination: url, label: content)
        } else {
            content()
        }
    }
}
