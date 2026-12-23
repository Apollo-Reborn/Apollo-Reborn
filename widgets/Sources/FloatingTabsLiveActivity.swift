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
            FloatingTabsList(tabs: FloatingTabFace.all(in: context.state), rowIcon: 34, gridIcon: 38)
                .padding(14)
                .widgetURL(context.state.tabs.first?.url)
        } dynamicIsland: { context in
            let tabs = FloatingTabFace.all(in: context.state)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    // About 110 points under the camera: three rows, or two of a grid.
                    FloatingTabsList(tabs: tabs, rowIcon: tabs.count > 2 ? 28 : 34, gridIcon: 30)
                }
            } compactLeading: {
                FloatingTabIcon(tab: tabs.first, size: 24)
            } compactTrailing: {
                if tabs.count == 2 {
                    FloatingTabIcon(tab: tabs.last, size: 24)
                } else if tabs.count > 2 {
                    Text("+\(tabs.count - 1)").font(.footnote).fontWeight(.semibold).monospacedDigit().unredacted()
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

/// The picture is what the island shows of a tab, so it opts out of redaction: a
/// real iPhone blanked it to a grey disc while the tab in it still worked. Titles
/// stay hidden wherever iOS hides them.
private struct FloatingTabIcon: View {
    @Environment(\.displayScale) private var displayScale
    let tab: FloatingTabFace?
    let size: CGFloat

    var body: some View {
        Group {
            if let image = tab?.image {
                Image(uiImage: fitted(image)).resizable().interpolation(.high).scaledToFill()
            } else {
                Image("ApolloAvatar").resizable().scaledToFit()
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .unredacted()
        .accessibilityLabel(tab?.tab.title ?? "Apollo")
    }

    /// No more pixels than the spot has: iOS greys out a picture too big for it.
    private func fitted(_ image: UIImage) -> UIImage {
        let side = (size * displayScale).rounded(.up)
        guard image.size.width > side else { return image }
        return image.preparingThumbnail(of: CGSize(width: side, height: side)) ?? image
    }
}

/// Up to three tabs as rows with room for the title, more as a grid of four a row.
private struct FloatingTabsList: View {
    let tabs: [FloatingTabFace]
    let rowIcon: CGFloat
    let gridIcon: CGFloat

    var body: some View {
        if tabs.count <= 3 {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(tabs) { item in
                    link(item) {
                        HStack(spacing: 10) {
                            FloatingTabIcon(tab: item, size: rowIcon)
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
