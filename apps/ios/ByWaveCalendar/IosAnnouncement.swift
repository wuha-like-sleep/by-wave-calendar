// An administrator announcement is separate from Apple's release availability.
// Its primary action opens the verified update page. An explicit announcement
// link remains available under its own label; it is not an Apple lookup result.

import Foundation

struct IosAnnouncement: Decodable, Equatable {
    let version: String
    let title: String
    let body: String
    let storeUrl: String
    let publishedAt: String

    var explicitLink: URL? {
        guard let url = URL(string: storeUrl), url.scheme == "https", url.host != nil else { return nil }
        return url
    }

    private static let dismissedKey = "bwc.announcement.dismissed"
    private var dismissalStamp: String { "\(version)@\(publishedAt)" }

    var isDismissed: Bool {
        UserDefaults.standard.string(forKey: Self.dismissedKey) == dismissalStamp
    }

    func markDismissed() {
        UserDefaults.standard.set(dismissalStamp, forKey: Self.dismissedKey)
    }

    /// 该不该现在展示：比本机新、且这一版（这一轮发布）没被关掉过。
    var shouldShow: Bool {
        version.compare(PairingService.appVersion, options: .numeric) == .orderedDescending
            && !isDismissed
    }
}
