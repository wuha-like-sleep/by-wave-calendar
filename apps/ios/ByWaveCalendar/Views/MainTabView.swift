import SwiftUI

/// The four tabs and their navigation stacks keep the same identity as the
/// sidebar appears or disappears. Only the selected tab owns a navigation bar.
struct MainTabView<CalendarContent: View, CalendarTools: View, CalendarActions: View>: View {
    @EnvironmentObject var state: AppState
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var sidebarCollapsed = false
    let pendingInvitationCount: Int
    @ViewBuilder let calendar: (CalendarNavigationLayout) -> CalendarContent
    @ViewBuilder let calendarTools: () -> CalendarTools
    @ViewBuilder let calendarActions: () -> CalendarActions

    enum Tab: CaseIterable {
        case calendar, invitations, shopping, settings

        var title: LocalizedStringKey {
            switch self {
            case .calendar: "日历"
            case .invitations: "邀请"
            case .shopping: "购买清单"
            case .settings: "设置"
            }
        }

        var icon: String {
            switch self {
            case .calendar: "calendar"
            case .invitations: "envelope"
            case .shopping: "cart"
            case .settings: "gearshape"
            }
        }

        var label: some View { Label(title, systemImage: icon) }
    }

    @State private var selection: Tab = .calendar
    @State private var invitationOpenToken: String?

    var body: some View {
        GeometryReader { geometry in
            let layout = navigationLayout(in: geometry)
            let fallbackRail = layout == .systemTabs && needsLegacyRail(size: geometry.size)
            // Keep the TabView in the same structural position through all poses.
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    if let width = layout.width {
                        navigationPane(layout)
                            .frame(width: width)
                        if case .book(_, let gap) = layout {
                            Color.clear.frame(width: gap)
                        } else {
                            Divider()
                        }
                    }
                    tabs(layout, hideBar: layout != .systemTabs || fallbackRail)
                    if fallbackRail {
                        ViewThatFits(in: .vertical) {
                            sideRail
                            ScrollView { sideRail }.scrollIndicators(.hidden)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.trailing, 8)
                    }
                }
                .frame(height: layout.upperPaneHeight)
                if case .tabletop(_, let gap) = layout {
                    Color.clear.frame(height: gap)
                    HStack(spacing: 0) {
                        if selection == .calendar {
                            ScrollView { railButtons.padding(.vertical, 8) }
                                .frame(width: CalendarNavigationLayout.railWidth)
                            Divider()
                        }
                        navigationPane(layout)
                    }
                }
            }
            .tint(selection == .calendar ? calendarTint : state.themeAccent)
        }
        .onAppear { consumeInvitationToken(state.pendingInvitationToken) }
        .onChange(of: state.pendingInvitationToken) { _, token in consumeInvitationToken(token) }
        .onReceive(NotificationCenter.default.publisher(for: .bwcRemoteDataChanged)) { note in
            if let info = note.userInfo, let token = InvitationPushRouting.token(from: info) {
                consumeInvitationToken(token)
            }
        }
    }

    private func navigationLayout(in geometry: GeometryProxy) -> CalendarNavigationLayout {
        #if canImport(SwiftUI, _version: 8.1)
        if #available(iOS 27.1, *) {
            for region in geometry.reservedRegions(kind: .division) where region.isActive {
                let bounds = region.frame
                let margins = region.margins
                let exclusion = CGRect(
                    x: bounds.minX - margins.leading, y: bounds.minY - margins.top,
                    width: bounds.width + margins.leading + margins.trailing,
                    height: bounds.height + margins.top + margins.bottom
                )
                if let split = CalendarNavigationLayout(division: exclusion, in: geometry.size) {
                    return split
                }
            }
        }
        #endif
        return CalendarNavigationLayout(width: geometry.size.width, regular: sizeClass == .regular,
                                        accessibilityText: dynamicTypeSize.isAccessibilitySize,
                                        collapsed: sidebarCollapsed)
    }

    private func navigationPane(_ layout: CalendarNavigationLayout) -> some View {
        VStack(spacing: 0) {
            if layout.canToggle || (selection == .calendar && layout.showsCalendarTools) {
                HStack(spacing: 0) {
                    if layout.canToggle {
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                                sidebarCollapsed.toggle()
                            }
                        } label: {
                            Label(sidebarCollapsed ? "展开侧边栏" : "收起侧边栏", systemImage: "sidebar.leading")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                    }
                    if selection == .calendar && layout.showsCalendarTools {
                        if layout.upperPaneHeight != nil || (layout.width ?? 0) >= 350 {
                            Text(Tab.calendar.title)
                                .font(.headline)
                                .lineLimit(1)
                                .padding(.leading, 8)
                        }
                        Spacer(minLength: 0)
                        calendarActions()
                    } else if layout.showsCalendarTools {
                        Spacer(minLength: 0)
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .font(.title3)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
            if layout.showsCalendarTools {
                List {
                    if layout.upperPaneHeight == nil || selection != .calendar {
                        Section {
                            ForEach(Tab.allCases, id: \.self) { destination($0) }
                                .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
                                .listRowSeparator(.hidden)
                        }
                    }
                    if selection == .calendar { calendarTools() }
                }
                .listStyle(.insetGrouped)
                .listSectionSpacing(.compact)
                .contentMargins(.horizontal, 10, for: .scrollContent)
                .contentMargins(.top, 4, for: .scrollContent)
            } else {
                ScrollView { railButtons }.scrollIndicators(.hidden)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private var calendarTint: Color {
        if colorScheme == .dark && state.themeAccentHex.uppercased() == "#4F46E5" {
            return Theme.sidebarAccentDark
        }
        return state.themeAccent
    }

    private func tabs(_ layout: CalendarNavigationLayout, hideBar: Bool) -> some View {
        let visibility: Visibility = hideBar ? .hidden : .automatic
        return TabView(selection: $selection) {
            NavigationStack { calendar(layout) }
                .toolbar(visibility, for: .tabBar)
                .tabItem { Tab.calendar.label }
                .tag(Tab.calendar)
            InvitationsView(openToken: invitationOpenToken, showsDoneButton: false)
                .id(invitationOpenToken)
                .toolbar(visibility, for: .tabBar)
                .tabItem { Tab.invitations.label }
                .tag(Tab.invitations)
                .badge(pendingInvitationCount)
            NavigationStack { ShoppingListsView() }
                .toolbar(visibility, for: .tabBar)
                .tabItem { Tab.shopping.label }
                .tag(Tab.shopping)
            SettingsView(showsDoneButton: false)
                .toolbar(visibility, for: .tabBar)
                .tabItem { Tab.settings.label }
                .tag(Tab.settings)
        }
    }

    private func destination(_ tab: Tab) -> some View {
        Button {
            selection = tab
        } label: {
            HStack(spacing: 8) {
                tab.label
                    .symbolVariant(selection == tab ? .fill : .none)
                    .fontWeight(selection == tab ? .semibold : .regular)
                    .labelStyle(.titleAndIcon)
                Spacer(minLength: 0)
                if tab == .invitations && pendingInvitationCount > 0 {
                    Text(pendingInvitationCount, format: .number)
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Theme.invitationBadge, in: Capsule())
                }
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(selection == tab ? calendarTint.opacity(0.18) : Color(.secondarySystemGroupedBackground))
        .accessibilityAddTraits(selection == tab ? .isSelected : [])
    }

    private func needsLegacyRail(size: CGSize) -> Bool {
        // With the 27.1 SDK the system places tabs at the device's outer
        // edge, including when the window changes sides in multitasking.
        #if canImport(SwiftUI, _version: 8.1)
        return false
        #else
        guard #available(iOS 27.1, *) else { return false }
        return UIDevice.current.userInterfaceIdiom == .phone && sizeClass == .compact
            && size.height > size.width && size.width >= 420 && size.width / size.height >= 0.62
        #endif
    }

    private var railButtons: some View {
        VStack(spacing: 10) {
            ForEach(Tab.allCases, id: \.self) { railButton($0) }
        }
    }

    private var sideRail: some View {
        railButtons
            .padding(.vertical, 12)
            .padding(.horizontal, 5)
            .background(reduceTransparency ? AnyShapeStyle(Color(.systemBackground)) : AnyShapeStyle(.regularMaterial), in: RoundedRectangle(cornerRadius: 26))
            .overlay(
                RoundedRectangle(cornerRadius: 26)
                    .strokeBorder(Color.primary.opacity(0.08)),
            )
            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }

    private func railButton(_ tab: Tab) -> some View {
        let badge = tab == .invitations ? pendingInvitationCount : 0
        let selected = selection == tab
        return Button {
            selection = tab
        } label: {
            VStack(spacing: 3) {
                Image(systemName: tab.icon)
                    .font(.title3)
                    .symbolVariant(selected ? .fill : .none)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .overlay(alignment: .topTrailing) {
                        if badge > 0 {
                            Text(verbatim: badge > 99 ? "99+" : String(badge))
                                .font(.caption2.bold())
                                .dynamicTypeSize(...DynamicTypeSize.large)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Theme.invitationBadge))
                                .offset(x: 9, y: -8)
                        }
                    }
                ViewThatFits(in: .horizontal) {
                    Text(tab.title)
                        .font(.caption2)
                        .fixedSize(horizontal: true, vertical: false)
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            .foregroundStyle(.primary)
            .fontWeight(selected ? .semibold : .regular)
            .frame(width: 54)
            .frame(minHeight: 54)
            .contentShape(Rectangle())
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 15)
                        .fill(calendarTint.opacity(0.18))
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(tab.title))
        .accessibilityValue(badge > 0 ? Text(verbatim: String(badge)) : Text(""))
        .accessibilityShowsLargeContentViewer { tab.label }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func consumeInvitationToken(_ token: String?) {
        guard let token else { return }
        state.pendingInvitationToken = nil
        invitationOpenToken = token
        selection = .invitations
    }
}
