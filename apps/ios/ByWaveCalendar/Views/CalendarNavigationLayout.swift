import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// The sidebar may use the space left after reserving a readable seven-day grid.
enum CalendarNavigationLayout: Equatable {
    case systemTabs
    case rail(canExpand: Bool)
    case sidebar(width: CGFloat)
    case book(leading: CGFloat, gap: CGFloat)
    case tabletop(top: CGFloat, gap: CGFloat)

    /// The active division is in the local, safe-area-relative coordinate space.
    /// Ignore edges from an adjacent window or an incomplete resize.
    init?(division: CGRect, in size: CGSize) {
        guard size.width.isFinite, size.height.isFinite,
              division.minX.isFinite, division.maxX.isFinite,
              division.minY.isFinite, division.maxY.isFinite,
              !division.isNull, !division.isInfinite else { return nil }
        if division.height > division.width {
            guard size.height > 0, division.minY <= 0, division.maxY >= size.height,
                  division.minX >= 218, size.width - division.maxX >= 280 else { return nil }
            self = .book(leading: division.minX, gap: division.width)
        } else {
            guard size.width >= 320, division.minX <= 0, division.maxX >= size.width,
                  division.minY >= 180, size.height - division.maxY >= 180 else { return nil }
            self = .tabletop(top: division.minY, gap: division.height)
        }
    }

    var upperPaneHeight: CGFloat? {
        if case .tabletop(let top, _) = self { return top }
        return nil
    }

    static let railWidth: CGFloat = 62

    init(width: CGFloat, regular: Bool, accessibilityText: Bool, collapsed: Bool) {
        let gutter: CGFloat = 44
        let divider: CGFloat = 1
        guard regular, width.isFinite, width >= Self.railWidth + divider + gutter + 7 * 44 else {
            self = .systemTabs
            return
        }
        let minimumSidebar: CGFloat = accessibilityText ? 270 : 218
        let preferredDayWidth: CGFloat = accessibilityText ? 60 : 52
        let available = width - divider - gutter - 7 * preferredDayWidth
        let canExpand = available >= minimumSidebar
        if canExpand && !collapsed {
            let preferredWidth = min(310, max(minimumSidebar, width * 0.30))
            self = .sidebar(width: min(preferredWidth, available))
        } else {
            self = .rail(canExpand: canExpand)
        }
    }

    var width: CGFloat? {
        switch self {
        case .systemTabs, .tabletop: nil
        case .rail: Self.railWidth
        case .sidebar(let width), .book(let width, _): width
        }
    }

    var showsCalendarTools: Bool {
        switch self {
        case .sidebar, .book, .tabletop: true
        case .systemTabs, .rail: false
        }
    }

    var canToggle: Bool {
        switch self {
        case .systemTabs, .book, .tabletop: false
        case .rail(let canExpand): canExpand
        case .sidebar: true
        }
    }
}
