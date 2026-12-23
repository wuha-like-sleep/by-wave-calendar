// WeekView.swift
// N-column × 24-hour time grid, like iOS Calendar / Google Calendar.
// dayCount=7 时是周网格；dayCount=1 时是展开态「日」视图的单日
// 时间轴（苹果日历 iPad 日视图的形态）。
// Events render as colored rounded rectangles positioned by start time
// + duration. Overlapping events split their column width.
//
// Layout:
//   - All-day row at the top (1 line per all-day event, full-width per day)
//   - Header row: weekday labels (Mon-Sun) + date number, today highlighted
//   - Time gutter on left edge (44pt): 0:00, 1:00, ..., 23:00 labels
//   - Body: 7 day-columns × 24 hour-rows
//   - Horizontal red line at "now" if today is in the visible week
//
// Interactions:
//   - Tap event → EventDetailView
//   - Tap empty cell → EventEditView in .create mode, seeded with that hour
//   - Auto-scroll on appear to ~ now - 1h (so current time is visible)

import SwiftUI

struct WeekView: View {
    let weekStart: Date     // Monday of the displayed week (dayCount=1 时就是那一天)
    let events: [EventDTO]
    let calendars: [CalendarMeta]
    let onEventChanged: () -> Void
    // 7 = 周网格；1 = 单日时间轴。展开态（Duo 展开 / iPad）的「日」
    // 视图学苹果日历：不用手机上的议程列表，而是同一套时间网格
    // 只画一列 —— 全天行、红线、点空位新建、拖动改期全部现成。
    var dayCount: Int = 7
    // 紧凑态单日时间轴上方已经有周条（星期/日期/农历一整排），
    // 网格自带的日标题行（Fri / 27）再画一遍就是同一天出现
    // 两次 —— 调用方在那种情形传 false 把标题行关掉。多日和
    // 周视图没有周条代劳，标题行保留。
    var showsDayHeader: Bool = true

    @EnvironmentObject var state: AppState
    @Environment(\.timeZone) private var displayTimeZone

    private var displayCalendar: Calendar {
        var calendar = Calendar.current
        calendar.timeZone = displayTimeZone
        return calendar
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var detailFor: EventDTO?
    @State private var createSeed: (calendarId: String, start: Date)?
    @State private var dayListDate: CalendarDaySelection?
    // Drag-to-move state. Set when a long-press completes on an event;
    // updated as the finger moves; consumed (commit/cancel) on release.
    @State private var dragState: DragState?
    /// Column width from the event layer's latest layout pass. The drag
    /// snap math needs it at gesture-commit time; it used to estimate
    /// from UIScreen, which is wrong whenever the week view isn't the
    /// full screen width (iPad split view / Stage Manager / foldables).
    @State private var lastColumnWidth: CGFloat = 0
    @State private var dragLayoutInvalidated = false
    // Unlike onEnded, GestureState also resets when iOS cancels the
    // recognizer (rotation, interruption, or another gesture winning).
    @GestureState private var eventGestureActive = false
    // After release on a recurring event, hold this until the user picks
    // a scope (or cancels), then fire the PATCH.
    @State private var pendingMove: PendingMove?
    @State private var moveErrorMessage: String?

    // Keep the seven day columns aligned with the calendar's sidebar budget.
    // Taller text gets taller time slots instead of stealing a day column.
    @ScaledMetric(relativeTo: .caption) private var eventLineHeight: CGFloat = 16
    private var hourHeight: CGFloat { max(56, ceil(eventLineHeight + 8) * 2) }
    private let timeGutterWidth: CGFloat = 44
    private let allDayMaxRows = 3

    private var calLookup: [String: CalendarMeta] {
        Dictionary(uniqueKeysWithValues: calendars.map { ($0.id, $0) })
    }

    private var dayStarts: [Date] {
        let cal = displayCalendar
        return (0..<dayCount).compactMap { cal.date(byAdding: .day, value: $0, to: weekStart) }
    }

    // Split events: all-day stays at the top, timed go in the grid.
    private var timedEvents: [EventDTO] { events.filter { !$0.allDay } }

    var body: some View {
        // 宽度只在一个地方量：根上的 GeometryReader。日期条、全天行、
        // 网格三者共用它算出的 columnWidth，列宽 1:1 是构造出来的、
        // 不是碰巧一致。以前日期条靠 VStack 撑满、网格靠 ScrollView
        // 里的 GeometryReader 各量各的，两个来源没有任何机制保证
        // 给出同一个数——在 Duo 折叠画布（466×678pt，宽高比和普通
        // iPhone 完全不同）上迟早分家。
        // GeometryReader 本身贪婪地占满提议尺寸，VStack 不会被
        // CalendarView 的 ZStack 垂直居中（v0.7.6 那次的毛病）。
        GeometryReader { geo in
            weekContent(totalWidth: geo.size.width, availableHeight: geo.size.height)
                .onChange(of: geo.size) { _, _ in cancelDragForLayoutChange() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: displayTimeZone) { _, _ in cancelDragForLayoutChange() }
        .onChange(of: dynamicTypeSize) { _, _ in cancelDragForLayoutChange() }
        .onChange(of: weekStart) { _, _ in cancelDragForLayoutChange() }
        .onChange(of: dayCount) { _, _ in cancelDragForLayoutChange() }
        .onChange(of: eventGestureActive) { _, active in
            if !active {
                dragState = nil
                dragLayoutInvalidated = false
            }
        }
        .sheet(item: $detailFor) { ev in
            NavigationStack {
                EventDetailView(
                    event: ev,
                    calendar: calLookup[ev.calendarId],
                    allCalendars: calendars,
                    onChanged: onEventChanged,
                )
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("关闭") { detailFor = nil }
                    }
                }
            }
        }
        .sheet(item: $dayListDate) { selection in
            let day = selection.date(in: displayCalendar, fallback: weekStart)
            NavigationStack {
                DayView(anchor: day, events: eventsForDay(day), calendars: calendars,
                        onEventChanged: onEventChanged)
                    .navigationTitle(DateFormatters.localFormatter("yMMMd", template: true,
                                                                   zone: displayTimeZone).string(from: day))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("关闭") { dayListDate = nil }
                        }
                    }
            }
        }
        .sheet(item: Binding(
            get: { createSeed.map { CreateSeedItem(id: "\($0.calendarId)@\($0.start.timeIntervalSince1970)", calendarId: $0.calendarId, start: $0.start) } },
            set: { _ in createSeed = nil },
        )) { seed in
            NavigationStack {
                EventEditView(
                    mode: .create,
                    calendars: calendars,
                    prefilledStart: seed.start,
                    onSaved: { _ in
                        createSeed = nil
                        onEventChanged()
                    },
                    onCancel: { createSeed = nil },
                )
            }
        }
        // Recurring drag → scope picker sheet. Picking commits PATCH;
        // dismissing cancels the move (parent reload puts the event
        // back since we didn't fire PATCH).
        .sheet(isPresented: Binding(
            get: { pendingMove != nil && pendingMove!.event.rrule != nil },
            set: { if !$0 { pendingMove = nil } },
        )) {
            RecurringScopePicker(action: .edit, onPick: { scope in
                if let m = pendingMove {
                    Task { await commitMove(m, scope: scope) }
                }
                pendingMove = nil
            }, onCancel: { pendingMove = nil })
        }
        .alert("移动失败", isPresented: Binding(
            get: { moveErrorMessage != nil },
            set: { if !$0 { moveErrorMessage = nil } },
        )) {
            Button("好") { moveErrorMessage = nil }
        } message: {
            Text(moveErrorMessage ?? "")
        }
    }

    // The week's vertical stack. `totalWidth` comes from the single
    // GeometryReader in body; every horizontal measurement below
    // (header columns, all-day columns, grid) derives from it.
    private func weekContent(totalWidth: CGFloat, availableHeight: CGFloat) -> some View {
        let columnWidth = gridColumnWidth(totalWidth)
        let visibleAllDay = bucketAllDayByDay()
        let shortViewport = availableHeight < 320
        return VStack(spacing: 0) {
            // fixedSize 是硬要求不是装饰：headerRow 里的 Color.clear
            // 时间槽垫片在纵向是完全弹性的，VStack 会把剩余高度
            // 分给它和 ScrollView —— 标题行于是膨胀到占半屏、
            // DayHeader 被竖直居中在里面，全天行和网格被顶到
            // 下半屏（展开态日视图截图里那片大黑空）。两个行都
            // 钉死理想高度，剩余高度全部归 ScrollView。
            if showsDayHeader {
                headerRow(columnWidth: columnWidth, compact: shortViewport)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !visibleAllDay.isEmpty {
                allDayRow(visibleAllDay, columnWidth: columnWidth,
                          rowLimit: shortViewport || dynamicTypeSize.isAccessibilitySize ? 1 : allDayMaxRows)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    ZStack(alignment: .topLeading) {
                        gridBackground
                        eventLayer
                        nowLine
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    // Explicit width, not just height: the stack must
                    // span the same totalWidth the header used, so the
                    // grid is full-bleed on any canvas (folded Duo,
                    // unfolded, iPad split) instead of sizing to
                    // whatever its children happen to propose.
                    .frame(width: totalWidth, height: hourHeight * 24)
                }
                .frame(maxHeight: .infinity)
                .onAppear {
                    // Land somewhere useful: an hour before current time
                    // when today is in this week; otherwise 8 AM.
                    let cal = displayCalendar
                    let now = Date()
                    let hour = dayStarts.contains(where: { cal.isDateInToday($0) })
                        ? max(0, cal.component(.hour, from: now) - 1)
                        : 8
                    proxy.scrollTo("hour-\(hour)", anchor: .top)
                }
            }
        }
    }

    // MARK: - Header (weekday labels + date numbers)
    // Height discipline matters as much as width here. DayHeader used
    // to carry `.frame(maxHeight: .infinity)`, which made this whole
    // row height-flexible: WeekView's VStack then split its leftover
    // height between this row and the ScrollView, the row ballooned
    // to a third of the screen, and its (vertically centered) labels
    // floated mid-screen with the all-day row and grid shoved below —
    // exactly the folded-Duo screenshot. The row now takes only its
    // natural height: minHeight 52 is a floor, not a claim (the labels
    // are Dynamic Type fonts and a hard 52pt clipped them at the
    // largest sizes).
    private func headerRow(columnWidth: CGFloat, compact: Bool) -> some View {
        HStack(spacing: 0) {
            // Time gutter spacer
            Color.clear.frame(width: timeGutterWidth)
            ForEach(dayStarts, id: \.self) { day in
                Button { dayListDate = CalendarDaySelection(day, calendar: displayCalendar) } label: {
                    DayHeader(day: day, calendar: displayCalendar, columnWidth: columnWidth,
                              compact: compact && dynamicTypeSize.isAccessibilitySize)
                        .frame(width: columnWidth)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(DateFormatters.localFormatter("yMMMMEEEEd", template: true,
                                                                 zone: displayTimeZone).string(from: day))
                .accessibilityHint("打开这一天".loc)
            }
        }
        .frame(minHeight: compact ? 44 : 52)
        .padding(.vertical, compact ? 1 : 4)
        .background(Color(.systemBackground))
        .overlay(Divider(), alignment: .bottom)
    }

    // MARK: - All-day row
    // Cap the row count, not the font's height. Short viewports and accessibility
    // text sizes show one row plus access to the full day's existing list.
    private func allDayRow(_ perDay: [Date: [EventDTO]], columnWidth: CGFloat, rowLimit: Int) -> some View {
        let maxRows = min(rowLimit, perDay.values.map { $0.count }.max() ?? 0)
        return HStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                Text("全天").fixedSize()
                Image(systemName: "sun.max")
            }
            .font(.caption2)
            .foregroundStyle(Theme.calendarAnnotation)
            .frame(width: timeGutterWidth)
            .accessibilityLabel(Text("全天"))
            // Same fixed columnWidth as the header and the grid — the
            // pills used to distribute by maxWidth inside their own
            // HStack (with an extra 1pt inter-column spacing), a third
            // independent width model that could drift from the grid.
            ForEach(dayStarts, id: \.self) { day in
                let rows = perDay[day] ?? []
                let dayLabel = DateFormatters.localFormatter("MMMd", template: true,
                                                             zone: displayTimeZone).string(from: day)
                // Reserve one row for a real control when there are more
                // events. Natural text height also respects Dynamic Type.
                let visibleCount = rows.count > maxRows ? max(0, maxRows - 1) : maxRows
                VStack(spacing: 2) {
                    ForEach(rows.prefix(visibleCount), id: \.weekOccurrenceKey) { ev in
                        allDayPill(ev: ev, dayLabel: dayLabel)
                    }
                    if rows.count > visibleCount {
                        Button { dayListDate = CalendarDaySelection(day, calendar: displayCalendar) } label: {
                            Text("+\(rows.count - visibleCount)")
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(dayLabel + " " + "还有 %lld 个…".locFormat(rows.count - visibleCount))
                        .accessibilityHint("打开这一天".loc)
                    }
                }
                .padding(.horizontal, 2)
                .frame(width: columnWidth, alignment: .leading)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
        .background(Theme.subtleSurface)
        .overlay(Divider(), alignment: .bottom)
    }

    private func allDayPill(ev: EventDTO, dayLabel: String) -> some View {
        let color = Color(hex: calLookup[ev.calendarId]?.color) ?? .accentColor
        // The contrast calculation uses the calendar's opaque fill.
        let textColor = Theme.eventTextColor(forHex: calLookup[ev.calendarId]?.color)
        return Button { detailFor = ev } label: {
            Text(ev.summary)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(textColor)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(color, in: RoundedRectangle(cornerRadius: Theme.Radius.eventBlock))
                .frame(minHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(ev.summary)
        .accessibilityValue(dayLabel + " " + "全天".loc)
    }

    // MARK: - Grid background (hour lines + time labels)
    private var gridBackground: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hour in
                HStack(alignment: .top, spacing: 0) {
                    let time = String(format: "%02d:00", hour)
                    ViewThatFits(in: .horizontal) {
                        Text(time).fixedSize()
                        Text(String(format: "%02d", hour)).lineLimit(1).minimumScaleFactor(0.65)
                    }
                    .font(.caption2.monospacedDigit())
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(Theme.calendarAnnotation)
                    .frame(width: timeGutterWidth - 4, alignment: .trailing)
                    .padding(.trailing, 4)
                    .padding(.top, 2)
                    .accessibilityLabel(time)
                    Rectangle()
                        .fill(Color.clear)
                        .frame(maxWidth: .infinity)
                }
                .frame(height: hourHeight, alignment: .top)
                .id("hour-\(hour)")
                .overlay(
                    Rectangle().fill(Theme.gridLine).frame(height: 0.5),
                    alignment: .top,
                )
            }
        }
        // Column separators
        .overlay(
            HStack(spacing: 0) {
                Color.clear.frame(width: timeGutterWidth)
                ForEach(0..<dayCount, id: \.self) { _ in
                    Rectangle()
                        .fill(Theme.gridLine)
                        .frame(width: 0.5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            },
        )
    }

    // MARK: - Event layer (positions all timed events)
    //
    // v1.3.2 BUGFIX — the inner ZStack used to be sized by its largest
    // child's natural frame (~ 52 × 124 — one tap-cell or one event
    // rect). All children were then `.offset(x: 244, y: 756)` etc. to
    // their grid positions. SwiftUI silently culled those rects because
    // they sit OUTSIDE the ZStack's tiny layout frame — `.offset` does
    // shift the visual position but the renderer was treating the
    // offset target area as unreachable. nowLine "worked" only because
    // its Rectangle was `.frame(width: columnWidth, ...)` which alone
    // grew the ZStack to (at least) `columnWidth` × 1.5 — wide enough
    // for the offset target to fall inside, but events still went past
    // its bottom edge.
    //
    // Fix: switch from `.frame() + .offset()` to `.position(x:, y:)`,
    // which positions children's CENTER at the given point in the
    // parent's coordinate space. Parent is the GR (full grid 414×1344).
    // This way SwiftUI knows the children are inside the parent's
    // rendering area and renders them properly. Cleaner intent too —
    // we're saying "put this rect at this point", not "lay it out at
    // 0,0 and shift visually."
    private var eventLayer: some View {
        GeometryReader { geo in
            let columnWidth = gridColumnWidth(geo.size.width)
            let cal = displayCalendar
            ZStack(alignment: .topLeading) {
                // Tap-to-create background — one transparent rect per
                // (day, hour) cell. Stacked behind the event rectangles
                // so events still get tapped first.
                ForEach(Array(dayStarts.enumerated()), id: \.offset) { dayIdx, day in
                    ForEach(0..<24, id: \.self) { hour in
                        Color.clear
                            .frame(width: columnWidth, height: hourHeight)
                            .contentShape(Rectangle())
                            .position(
                                x: timeGutterWidth + (CGFloat(dayIdx) + 0.5) * columnWidth,
                                y: (CGFloat(hour) + 0.5) * hourHeight,
                            )
                            .onTapGesture {
                                guard let firstCal = calendars.first else { return }
                                let start = cal.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
                                createSeed = (firstCal.id, start)
                            }
                    }
                }
                ForEach(positionedEvents(width: columnWidth)) { p in
                    // `.position` anchors the view's CENTER at (x, y).
                    // positionedEvents emits top-left coords, so add
                    // half width/height to convert.
                    eventRect(for: p)
                        .position(x: p.x + p.width / 2, y: p.y + p.height / 2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: columnWidth) { _, newWidth in
                cancelDragForLayoutChange()
                lastColumnWidth = newWidth
            }
            .onAppear { lastColumnWidth = columnWidth }
        }
    }

    private func eventRect(for p: PositionedEvent) -> some View {
        let color = Color(hex: calLookup[p.event.calendarId]?.color) ?? .accentColor
        let isDragging = dragState?.segmentId == p.id
        let mode = dragState?.mode
        let isPast = p.event.endsAt < Date()
        // Move mode: rect translates dx/dy. Resize mode: rect height
        // grows by dy (start stays put); we ignore dx in resize.
        let dragDx = (isDragging && mode == .move) ? dragState!.dx : 0
        let dragDy = (isDragging && mode == .move) ? dragState!.dy : 0
        let resizeDy = (isDragging && mode == .resize) ? dragState!.dy : 0
        let blockHeight = max(p.height + resizeDy, min(18, p.height))
        let availableLines = max(1, Int((blockHeight - 4) / (eventLineHeight + 2)))
        // Keep the calendar colour in the leading edge. Past events use a
        // quieter fill while their title and location remain readable.
        let roomy = p.width >= 152 && availableLines >= 2
        let edge = min(p.width / 6, 3)
        // Cross-day continuation: square off the corners on any side
        // where the event runs on into the neighbouring day, so the
        // per-day segments read as one continuous bar across the grid
        // instead of separate pills. Shape only — position and size
        // come from positionedEvents unchanged.
        let r = Theme.Radius.eventBlock
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: p.continuesFromPreviousDay ? 0 : r,
            bottomLeadingRadius: p.continuesFromPreviousDay ? 0 : r,
            bottomTrailingRadius: p.continuesToNextDay ? 0 : r,
            topTrailingRadius: p.continuesToNextDay ? 0 : r,
            style: .continuous,
        )
        let showLocation = p.width >= 3.5 * eventLineHeight && availableLines >= 2
        let body = eventText(p.event, roomy: roomy, lines: availableLines, showLocation: showLocation)
            .frame(width: p.width, height: blockHeight, alignment: .topLeading)
            .background(color.opacity(isPast ? 0.12 : 0.20))
            .background(Color(.systemBackground))
            .overlay(alignment: .leading) {
                Rectangle().fill(color).frame(width: edge)
            }
            .clipShape(shape)
            .contentShape(Rectangle())
            .gesture(dragGesture(for: p))
        return ZStack(alignment: .bottom) {
            body
            // Midnight splits a trip into visual segments. Only its actual
            // endpoint may resize the event.
            if !p.continuesToNextDay {
                Rectangle()
                    .fill(Color.clear)
                    // The handle must never take a neighboring event's taps.
                    .frame(width: p.width, height: min(12, blockHeight))
                    .overlay(
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(.primary.opacity(0.55))
                            .frame(width: min(16, p.width), height: 3)
                            .opacity(blockHeight > 30 ? 0.6 : 0)
                    )
                    .contentShape(Rectangle())
                    .gesture(resizeGesture(for: p))
            }
        }
        .scaleEffect(!reduceMotion && isDragging && mode == .move ? 1.04 : 1.0)
        .shadow(color: isDragging ? .black.opacity(0.25) : .clear, radius: isDragging ? 8 : 0, y: isDragging ? 4 : 0)
        // Positional offset moved up to the eventLayer's ForEach where we
        // use `.position(x:y:)` on the whole eventRect. Only the in-drag
        // dx/dy translation stays here so the drag preview still slides
        // under the user's finger.
        .offset(x: dragDx, y: dragDy + (blockHeight - p.height) / 2)
        .zIndex(isDragging ? 100 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isDragging)
        // Tap = open detail; long-press + drag (on body) = move.
        .onTapGesture { detailFor = p.event }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([p.event.summary, p.event.location].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityValue(DateFormatters.timedRange(start: p.event.startsAt, end: p.event.endsAt,
                                                     zone: displayTimeZone, includeDate: true, includeYear: true))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { detailFor = p.event }
    }

    private func eventText(_ event: EventDTO, roomy: Bool, lines: Int, showLocation: Bool) -> some View {
        let titleFont: Font = roomy ? .subheadline : .caption
        let locationFont: Font = roomy ? .caption : .caption2
        return VStack(alignment: .leading, spacing: 2) {
            Text(event.summary)
                .font(titleFont.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(min(2, lines))
                .layoutPriority(1)
            if showLocation, let location = event.location, !location.isEmpty {
                Text(location)
                    .font(locationFont)
                    .foregroundStyle(Color.primary.opacity(0.8))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, roomy ? 10 : 5)
        .padding(.trailing, roomy ? 6 : 2)
        .padding(.vertical, roomy ? 5 : 3)
    }

    // Resize gesture — fires on the bottom-edge handle. Gated behind a
    // short long-press (0.3s) BEFORE the drag, exactly like move: a plain
    // vertical SCROLL over the handle used to start a resize by accident
    // while the user was just browsing their day. Requiring a deliberate
    // press-then-drag means a scroll (which never holds) can no longer
    // steal into a resize.
    private func resizeGesture(for p: PositionedEvent) -> some Gesture {
        LongPressGesture(minimumDuration: 0.3)
            .sequenced(before: DragGesture(minimumDistance: 8))
            .updating($eventGestureActive) { _, active, _ in active = true }
            .onChanged { value in
                switch value {
                case .first:
                    // Press in progress; nothing visible until the drag begins.
                    if dragState == nil { dragLayoutInvalidated = false }
                    return
                case .second(true, let drag):
                    guard let drag, !dragLayoutInvalidated else { return }
                    if dragState == nil {
                        dragState = DragState(
                            segmentId: p.id,
                            eventId: p.event.id,
                            mode: .resize,
                            origStart: p.event.startsAt,
                            origEnd: p.event.endsAt,
                            origDayIdx: p.dayIndex,
                            dx: 0, dy: 0,
                        )
                        UISelectionFeedbackGenerator().selectionChanged()
                    }
                    guard dragState?.segmentId == p.id, dragState?.mode == .resize else { return }
                    dragState?.dy = drag.translation.height
                default:
                    return
                }
            }
            .onEnded { _ in
                // Only commit if we actually entered the resize drag phase.
                guard !dragLayoutInvalidated, let s = dragState, s.segmentId == p.id, s.mode == .resize else { return }
                dragState = nil
                // Convert dy to minutes, snap 15-min, apply to endsAt only.
                let rawMin = (s.dy / hourHeight) * 60.0
                let snapped = Int((rawMin / 15.0).rounded()) * 15
                if abs(snapped) < 5 { return }
                guard let originalEvent = events.first(where: { $0.id == s.eventId && $0.startsAt == s.origStart }) else { return }
                let newEnd = displayCalendar.date(byAdding: .minute, value: snapped, to: s.origEnd)!
                // Don't allow newEnd to dip below newStart + 15 min.
                let minEnd = displayCalendar.date(byAdding: .minute, value: 15, to: originalEvent.startsAt)!
                let finalEnd = max(newEnd, minEnd)
                let move = PendingMove(event: originalEvent, newStart: originalEvent.startsAt, newEnd: finalEnd)
                if originalEvent.rrule != nil {
                    pendingMove = move
                } else {
                    Task { await commitMove(move, scope: nil) }
                }
            }
    }

    // Long-press 0.4s → drag. Visible feedback (scale + shadow + offset)
    // tied to dragState. On release, snap and commit.
    private func dragGesture(for p: PositionedEvent) -> some Gesture {
        LongPressGesture(minimumDuration: 0.4)
            // Require a clear 10pt drag AFTER the long-press before we start
            // moving — a micro-jitter while holding shouldn't nudge the time.
            .sequenced(before: DragGesture(minimumDistance: 10))
            .updating($eventGestureActive) { _, active, _ in active = true }
            .onChanged { value in
                switch value {
                case .first:
                    // Long-press in progress; nothing visible until drag.
                    if dragState == nil { dragLayoutInvalidated = false }
                    return
                case .second(true, let drag):
                    guard let drag, !dragLayoutInvalidated else { return }
                    // First tick: latch onto this event.
                    if dragState == nil {
                        dragState = DragState(
                            segmentId: p.id,
                            eventId: p.event.id,
                            mode: .move,
                            origStart: p.event.startsAt,
                            origEnd: p.event.endsAt,
                            origDayIdx: p.dayIndex,
                            dx: 0, dy: 0,
                        )
                        // Light haptic on grab
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    }
                    guard dragState?.segmentId == p.id, dragState?.mode == .move else { return }
                    dragState?.dx = drag.translation.width
                    dragState?.dy = drag.translation.height
                default: return
                }
            }
            .onEnded { _ in
                guard !dragLayoutInvalidated, let s = dragState, s.segmentId == p.id, s.mode == .move else { return }
                dragState = nil
                // Compute the new start time from the drag offset. snap
                // hour delta is "translation.height / hourHeight" rounded
                // to nearest 15-min; day delta is dx / columnWidth rounded
                // to whole columns.
                let snapped = computeSnappedMove(s)
                // No-op moves: < 5 minutes shift and same day.
                if abs(snapped.minuteDelta) < 5 && snapped.dayDelta == 0 { return }
                guard let originalEvent = events.first(where: { $0.id == s.eventId && $0.startsAt == s.origStart }) else { return }
                // A calendar day can be 23 or 25 hours. Horizontal movement
                // keeps the clock reading; the event's elapsed duration stays.
                guard let shiftedDay = displayCalendar.date(byAdding: .day, value: snapped.dayDelta, to: s.origStart),
                      let newStart = displayCalendar.date(byAdding: .minute, value: snapped.minuteDelta, to: shiftedDay) else { return }
                let newEnd = newStart.addingTimeInterval(s.origEnd.timeIntervalSince(s.origStart))
                let move = PendingMove(event: originalEvent, newStart: newStart, newEnd: newEnd)
                if originalEvent.rrule != nil {
                    // Recurring: prompt for scope. The .sheet(isPresented:)
                    // higher up watches pendingMove and shows RecurringScopePicker.
                    pendingMove = move
                } else {
                    Task { await commitMove(move, scope: nil) }
                }
            }
    }

    // Snap the in-progress drag to grid increments. Day delta = full
    // columns. Time delta = 15-min increments within the column.
    private func computeSnappedMove(_ s: DragState) -> (minuteDelta: Int, dayDelta: Int) {
        // Day delta from horizontal translation, using the column width
        // the event layer actually laid out with (stashed via onChange
        // above). A drag can only start on a rendered event, which
        // means the event layer has laid out and stashed the real
        // width — so there is no honest fallback: the old UIScreen
        // estimate read the full device canvas, which is the wrong
        // width in split view / Stage Manager / unfolded Duo detail
        // columns. No measured width → no day shift, time-only move.
        // 钳在可见列内：单日时间轴（dayCount=1）横向拖不能把事件
        // 拖出画面消失；周网格里也以可见周为界（与原来靠列数自然
        // 限制的体感一致，只是现在显式写出来）。
        let dayDelta: Int
        if lastColumnWidth > 0 {
            let rawDayDelta = Int((s.dx / lastColumnWidth).rounded())
            dayDelta = min(max(rawDayDelta, -s.origDayIdx), dayCount - 1 - s.origDayIdx)
        } else {
            dayDelta = 0
        }
        // Minutes from vertical translation: dy / hourHeight * 60
        let rawMin = (s.dy / hourHeight) * 60.0
        // Round to nearest 15-min step
        let snappedMin = Int((rawMin / 15.0).rounded()) * 15
        return (snappedMin, dayDelta)
    }

    private func gridColumnWidth(_ totalWidth: CGFloat) -> CGFloat {
        max(0, totalWidth - timeGutterWidth) / CGFloat(max(1, dayCount))
    }

    private func cancelDragForLayoutChange() {
        guard eventGestureActive || dragState != nil else { return }
        dragLayoutInvalidated = true
        dragState = nil
    }

    private func eventsForDay(_ day: Date) -> [EventDTO] {
        let calendar = displayCalendar
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start
        return events.filter { event in
            event.allDay ? AllDayDates.occupies(event, localDay: day, calendar: calendar)
                : event.startsAt < end && event.endsAt > start
        }.sorted { $0.startsAt < $1.startsAt }
    }

    // Returns the day-column index (0-6) for a given start date, if
    // it falls within the visible week. Used to seed DragState.
    private func dayIndex(for date: Date) -> Int? {
        let cal = displayCalendar
        for (i, day) in dayStarts.enumerated() where cal.isDate(date, inSameDayAs: day) {
            return i
        }
        return nil
    }

    // Fire the PATCH and let the parent reload reflect the result.
    // Failure surfaces via moveErrorMessage alert; the parent reload
    // also runs on success so the optimistic move is replaced with the
    // true server response (which may differ if there were concurrent
    // changes).
    private func commitMove(_ m: PendingMove, scope: RecurringScope?) async {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let recIso: String? = scope == nil ? nil : f.string(from: m.event.startsAt)
        let body = EventUpdateInput(
            calendarId: nil,
            summary: nil,
            description: nil,
            location: nil,
            startsAt: f.string(from: m.newStart),
            endsAt: f.string(from: m.newEnd),
            allDay: nil,
            rrule: nil,
            // Drag-to-move only changes start/end — leave the event's
            // existing timezone / attendees / category untouched. Server
            // treats a nil extra as "no change" (PATCH semantics).
            extra: nil,
            scope: scope?.rawValue,
            recurrenceId: recIso,
            // 拖动只改起止时间，删失的期次名单不归这里管：省略 = 不动。
            exdates: nil,
        )
        // 走离线队列：拖动改时间先落本地 + 入队，没网不再弹错把事件
        // 弹回原位——新位置保留显示、标待同步，网络恢复自动送出。
        // 被服务端明确拒绝（停进待处理）时，日历页顶上的待处理条
        // 会让用户去裁决。
        if let bodyData = try? JSONEncoder.iso().encode(AnyEncodable(body)) {
            state.offlineSync.enqueueUpdate(
                eventId: m.event.id, bodyData: bodyData,
                scope: scope?.rawValue, recurrenceId: recIso,
                baseStartsAt: f.string(from: m.event.startsAt),
                snapshot: [m.event], summary: m.event.summary,
            )
            await state.offlineSync.replay()
        }
        onEventChanged()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    // MARK: - Current-time line (only on today's column)
    // 定版口径（三端一致）：线连续走，位置按当前时刻精确计算，不再
    // 每分钟跳一格。TimelineView 按秒重绘的只有这条线本身，网格与
    // 事件层不跟着刷新；视图离开层级（切到日/月/年视图）或 App
    // 退到后台时它自动停摆，不留常驻定时器。系统「减少动态效果」
    // 开启时回退到每 60 秒刷新 + 只算到分钟，即原来的跳格行为。
    private var nowLine: some View {
        TimelineView(.periodic(from: .now, by: reduceMotion ? 60 : 1)) { context in
            nowLineContent(at: context.date)
        }
    }

    private func nowLineContent(at now: Date) -> some View {
        GeometryReader { geo in
            let cal = displayCalendar
            if let todayIdx = dayStarts.firstIndex(where: { cal.isDateInToday($0) }) {
                let columnWidth = gridColumnWidth(geo.size.width)
                let hour = cal.component(.hour, from: now)
                let minute = cal.component(.minute, from: now)
                // 连续口径把秒也算进位置：56pt 一小时，秒步进约
                // 0.016pt，肉眼就是平滑滑动。减少动态时秒归零，
                // 与每分钟一次的刷新对齐成整格跳动。
                let second = reduceMotion ? 0 : cal.component(.second, from: now)
                let y = (CGFloat(hour) + CGFloat(minute) / 60.0 + CGFloat(second) / 3600.0) * hourHeight
                let x = timeGutterWidth + CGFloat(todayIdx) * columnWidth
                ZStack(alignment: .topLeading) {
                    // Dot on left + line across the column. The red is
                    // pinned to the cross-client value (#E5484D, same as
                    // web + Android + desktop) instead of Color.red,
                    // whose system value shifts between light and dark
                    // appearances — the line must be the identical red
                    // in both. This view stays last in the grid ZStack
                    // so event blocks never cover it.
                    Circle().fill(Color(hex: "#E5484D") ?? .red).frame(width: 8, height: 8)
                        .offset(x: x - 4, y: y - 4)
                    Rectangle().fill(Color(hex: "#E5484D") ?? .red).frame(width: columnWidth, height: 1.5)
                        .offset(x: x, y: y - 0.75)
                }
            }
        }
    }

    // MARK: - Event positioning (with overlap clusters)
    private func positionedEvents(width columnWidth: CGFloat) -> [PositionedEvent] {
        var out: [PositionedEvent] = []
        let cal = displayCalendar

        for (dayIdx, day) in dayStarts.enumerated() {
            // Events that touch this day (start before day-end and end
            // after day-start). Clip event height to the day boundaries.
            let dayStart = cal.startOfDay(for: day)
            let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart)!
            let onDay = timedEvents
                .filter { $0.startsAt < dayEnd && $0.endsAt > dayStart }
                .sorted { $0.startsAt < $1.startsAt }

            // Cluster overlapping events so we can split column width
            // evenly across each cluster. A cluster's "frontier" is the
            // latest end time seen so far; a new event that starts after
            // the frontier breaks into a new cluster.
            var clusters: [[EventDTO]] = []
            var currentCluster: [EventDTO] = []
            var frontier: Date = .distantPast
            for ev in onDay {
                // Compare the stored instants directly: SDK 27.2's new
                // Date.>= entry point is absent in early 27.2 runtimes.
                if ev.startsAt.timeIntervalSinceReferenceDate >= frontier.timeIntervalSinceReferenceDate {
                    if !currentCluster.isEmpty { clusters.append(currentCluster) }
                    currentCluster = [ev]
                    frontier = ev.endsAt
                } else {
                    currentCluster.append(ev)
                    if ev.endsAt > frontier { frontier = ev.endsAt }
                }
            }
            if !currentCluster.isEmpty { clusters.append(currentCluster) }

            for cluster in clusters {
                let count = CGFloat(cluster.count)
                let slotWidth = columnWidth / count
                for (i, ev) in cluster.enumerated() {
                    // Clip to the day's bounds
                    let minutes = CalendarDisplayDates.timelineMinutes(
                        start: ev.startsAt, end: ev.endsAt, day: DateInterval(start: dayStart, end: dayEnd), calendar: cal
                    )
                    let y = CGFloat(minutes.lowerBound / 60) * hourHeight
                    let h = CGFloat((minutes.upperBound - minutes.lowerBound) / 60) * hourHeight
                    let x = timeGutterWidth + CGFloat(dayIdx) * columnWidth + CGFloat(i) * slotWidth
                    out.append(PositionedEvent(
                        id: "\(ev.id)@\(ev.startsAt.timeIntervalSince1970)@\(dayIdx)",
                        event: ev,
                        dayIndex: dayIdx,
                        x: x,
                        y: y,
                        width: max(1, slotWidth - 2),
                        // Reserve one line for short appointments without
                        // spilling past midnight.
                        height: min(max(h - 2, ceil(eventLineHeight) + 6), max(0, 24 * hourHeight - y)),
                        continuesFromPreviousDay: ev.startsAt < dayStart,
                        continuesToNextDay: ev.endsAt > dayEnd,
                    ))
                }
            }
        }
        return out
    }

    private func bucketAllDayByDay() -> [Date: [EventDTO]] {
        // 以前这里拿本地时区的日界去比全天事件的 startsAt/endsAt，
        // 而全天存的是 UTC 午夜 —— 东八区里一个「9 月 21 日」的全天事件
        // 会同时落进 21 日和 22 日两格，界面上并排画两遍。见 AllDayDates。
        let cal = displayCalendar
        var out: [Date: [EventDTO]] = [:]
        for ev in events where ev.allDay {
            for day in dayStarts where AllDayDates.occupies(ev, localDay: day, calendar: cal) {
                out[day, default: []].append(ev)
            }
        }
        return out
    }
}

// MARK: - Helpers

private struct PositionedEvent: Identifiable {
    let id: String
    let event: EventDTO
    let dayIndex: Int
    let x: CGFloat
    let y: CGFloat
    let width: CGFloat
    let height: CGFloat
    // Cross-day continuation, carried alongside the (unchanged)
    // position so the rect can square off the corners on a side where
    // the event runs on into the neighbouring day.
    let continuesFromPreviousDay: Bool
    let continuesToNextDay: Bool
}

private struct CreateSeedItem: Identifiable {
    let id: String
    let calendarId: String
    let start: Date
}

private extension EventDTO {
    var weekOccurrenceKey: String { "\(id)@\(startsAt.timeIntervalSince1970)" }
}

// Held while the user is actively dragging an event with their finger.
// dx/dy are the live translation in points; we apply them as .offset on
// the event rect (move mode) or stretch the height (resize mode). On
// release we snap (15-min on Y, full-day on X) and call commitMove.
private enum DragMode { case move, resize }
private struct DragState {
    let segmentId: String
    let eventId: String
    let mode: DragMode
    let origStart: Date
    let origEnd: Date
    let origDayIdx: Int
    var dx: CGFloat
    var dy: CGFloat
}

// Held between drag-release and PATCH completion. For recurring events,
// the RecurringScopePicker is presented in this state — the user picks
// scope before we actually fire the API call.
private struct PendingMove {
    let event: EventDTO
    let newStart: Date
    let newEnd: Date
}

private struct DayHeader: View {
    @EnvironmentObject private var state: AppState
    let day: Date
    let calendar: Calendar
    let columnWidth: CGFloat
    let compact: Bool
    @ScaledMetric(relativeTo: .callout) private var dayDiameter: CGFloat = 26

    var body: some View {
        let isToday = calendar.isDateInToday(day)
        let diameter = min(dayDiameter, max(0, columnWidth - 2))
        VStack(spacing: 2) {
            if !compact {
                ViewThatFits(in: .horizontal) {
                    Text(weekday("EEE")).fixedSize()
                    Text(weekday("EEEEE")).lineLimit(1).minimumScaleFactor(0.6)
                }
                .font(.caption2.weight(.medium))
                .foregroundStyle(Theme.calendarAnnotation)
            }
            Text("\(calendar.component(.day, from: day))")
                .font(.callout.weight(isToday ? .bold : .regular))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.45)
                .frame(width: diameter, height: diameter)
                .background(isToday ? state.themeAccent : .clear, in: Circle())
                .foregroundStyle(isToday ? Theme.eventTextColor(forHex: state.themeAccentHex) : .primary)
        }
    }
    private func weekday(_ pattern: String) -> String {
        DateFormatters.localFormatter(pattern, template: false, zone: calendar.timeZone).string(from: day)
    }
}
