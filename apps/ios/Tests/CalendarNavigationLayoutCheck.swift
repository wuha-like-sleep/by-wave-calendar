import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main struct CalendarNavigationLayoutCheck {
    static func main() {
        typealias Layout = CalendarNavigationLayout
        func layout(_ width: CGFloat, _ regular: Bool = true, large: Bool = false, collapsed: Bool = false) -> Layout {
            Layout(width: width, regular: regular, accessibilityText: large, collapsed: collapsed)
        }
        for width in [0, 320, 375, 466, 678, 951] {
            precondition(layout(CGFloat(width), false) == .systemTabs)
        }
        precondition(layout(.nan) == .systemTabs)
        precondition(layout(414) == .systemTabs)
        precondition(layout(415) == .rail(canExpand: false))
        precondition(layout(626) == .rail(canExpand: false))
        precondition(layout(627) == .sidebar(width: 218))
        precondition(layout(669, large: true) == .rail(canExpand: false))
        precondition(layout(951, collapsed: true) == .rail(canExpand: true))
        // A fold overrides the sidebar preference only while active. Widths
        // and gaps include the system's recommended margins.
        let landscape = CGSize(width: 951, height: 669)
        let portrait = CGSize(width: 669, height: 951)
        let book = Layout(division: CGRect(x: 460, y: -10, width: 31, height: 680), in: landscape)
        precondition(book == .book(leading: 460, gap: 31))
        precondition(book?.width == 460 && book?.showsCalendarTools == true && book?.canToggle == false)
        let table = Layout(division: CGRect(x: 0, y: 450, width: 669, height: 51), in: portrait)
        precondition(table == .tabletop(top: 450, gap: 51))
        precondition(table?.upperPaneHeight == 450 && table?.width == nil && table?.showsCalendarTools == true)
        precondition(Layout(division: CGRect(x: 440, y: 0, width: 0, height: 669), in: landscape)
                     == .book(leading: 440, gap: 0))
        for invalid in [CGRect.null, .infinite, .zero, CGRect(x: CGFloat.nan, y: 0, width: 10, height: 669),
                        CGRect(x: 460, y: 0, width: 10, height: 80),
                        CGRect(x: 460, y: 0, width: 400, height: 669),
                        CGRect(x: 0, y: 10, width: 951, height: 30),
                        CGRect(x: 0, y: 620, width: 951, height: 30)] {
            precondition(Layout(division: invalid, in: landscape) == nil)
        }
        for width in stride(from: 0, through: 1600, by: 1) {
            for large in [false, true] {
                let result = layout(CGFloat(width), large: large)
                if case .sidebar(let sidebar) = result {
                    let dayWidth = (CGFloat(width) - sidebar - 1 - 44) / 7
                    precondition(dayWidth >= (large ? 60 : 52))
                    precondition(sidebar <= 310)
                }
            }
        }
        print("CalendarNavigationLayoutCheck passed")
    }
}
