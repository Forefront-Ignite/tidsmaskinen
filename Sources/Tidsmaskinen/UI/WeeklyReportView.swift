import SwiftUI
import AppKit

struct WeeklyReportView: View {
    @EnvironmentObject private var state: AppState
    @State private var weekStart: Date = Calendar.weekStartingMonday().currentWeekInterval().start
    // Tracks which week was "current" the last time we computed the report.
    // If the wall clock rolls into a new week while the window is open AND the
    // user hasn't manually navigated, we snap weekStart forward.
    @State private var lastKnownCurrentWeekStart: Date = Calendar.weekStartingMonday().currentWeekInterval().start
    @State private var report: WeeklyReport?
    @State private var lastWeekTotal: Double = 0
    @State private var loadError: String?
    @State private var copied: Bool = false
    @State private var expandedCustomerID: String?
    @State private var reloadTask: Task<Void, Never>?
    @State private var customers: [Customer] = []
    @State private var projects: [Project] = []
    /// Derived per-(customer, project) per-day grid rows, recomputed only when
    /// the report reloads (the source for the "Hours by project & day" table).
    @State private var gridGroups: [GridGroup] = []
    /// The review backlog for this week — the actionable items the Review screen
    /// would show. Drives the hero's "things worth reviewing" indicator so it
    /// only nags when there's genuine work (not for ambient app/sub-threshold
    /// time, which is tracked but not reviewable).
    @State private var backlogCount: Int = 0
    @State private var backlogHours: Double = 0
    /// Review's open backlog per day of the week (count, hours) — the day
    /// headers link into Review scoped to that day.
    @State private var openCountPerDay: [Int] = Array(repeating: 0, count: 7)
    @State private var openHoursPerDay: [Double] = Array(repeating: 0, count: 7)
    @State private var reported: ReportedWeek?
    /// Captured time with no customer, split the way Review treats it.
    @State private var notAttributed: [NotAttributedLine] = []
    @State private var notAttributedExpanded = true
    @State private var hasExpandedInitialCustomer = false
    /// The grid row the user marked (click, ↑/↓), so it stays visible while
    /// they type its numbers into Forefront in another window.
    @State private var markedLineID: String?
    @FocusState private var gridFocused: Bool
    @State private var showZeroRows = false
    @AppStorage(SettingsKey.reportRounding) private var roundingRaw: String = ReportRounding.nearest.rawValue

    private let calendar = Calendar.weekStartingMonday()

    private var week: DateInterval {
        DateInterval(start: weekStart, end: calendar.date(byAdding: .day, value: 7, to: weekStart) ?? weekStart)
    }

    private var days: [Date] {
        calendar.days(in: week)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if let report {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 22) {
                            // A failed refresh keeps the last good report on screen
                            // but must say so — the numbers may be stale.
                            if loadError != nil { loadErrorBanner }
                            calendarBanner
                            heroRow(report) {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    notAttributedExpanded = true
                                    proxy.scrollTo(Self.notAttributedAnchor, anchor: .top)
                                }
                            }
                            projectGridPanel(report)
                        }
                        .padding(28)
                    }
                }
            } else if loadError != nil {
                Spacer()
                loadErrorBanner.frame(maxWidth: 520).frame(maxWidth: .infinity)
                Spacer()
            } else {
                Spacer()
                ProgressView().frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .onAppear { reload(immediate: true) }
        .onDisappear { reloadTask?.cancel() }
        .onChange(of: weekStart) { _, _ in
            markedLineID = nil
            reload(immediate: true)
        }
        .onChange(of: roundingRaw) { _, _ in reload(immediate: true) }
        .onChange(of: state.sampleCount) { _, _ in reload(immediate: false) }
        .onChange(of: state.calendarSync.lastSyncedAt) { _, _ in reload(immediate: true) }
        .onChange(of: state.commandCenterLastSyncAt) { _, _ in reload(immediate: true) }
    }

    /// Load failure with a retry; without it a failed load was an endless spinner.
    private var loadErrorBanner: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text("Couldn't load the report").font(.system(size: 14, weight: .semibold))
                Text(loadError ?? "").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button("Retry") { reload(immediate: true) }
        }
        .padding(14)
        .glassCard(radius: 14)
    }

    /// Hands Review the week on screen, so "Review unattributed" lands on the
    /// week whose number the user is looking at rather than Review's own default.
    private func openReviewForThisWeek(landing: ReviewLanding? = nil) {
        state.reviewTargetLanding = landing
        state.reviewTargetWeekStart = weekStart
        state.selectedSection = .review
    }

    /// Where a Not attributed line's time is listed in Review: app-only time
    /// under All, short items behind the threshold toggle, hidden time under
    /// Ignored.
    private func reviewLanding(for line: NotAttributedLine) -> ReviewLanding {
        switch line.kind {
        case .open: ReviewLanding(filter: .open)
        case .app, .otherApps: ReviewLanding(filter: .all)
        case .short: ReviewLanding(filter: .open, showShort: true)
        case .hidden: ReviewLanding(filter: .ignored)
        }
    }

    // MARK: - Header

    @ViewBuilder
    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Week \(weekNumber)")
                    .font(.system(size: 24, weight: .bold))
                Text(weekSubtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("Round", selection: $roundingRaw) {
                ForEach(ReportRounding.allCases) { Text($0.label).tag($0.rawValue) }
            }
            .fixedSize()
            .help("How each cell rounds to a quarter hour. Day totals always keep their true sum.")
            if report != nil {
                reportedButton
                Button {
                    if let report { copyTSV(report) }
                } label: {
                    Label(copied ? "Copied!" : "Copy for Forefront", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .help("Copy the grid as TSV (⇧⌘C)")
            }
            DateNavigator(
                title: isCurrentWeek ? "This week" : weekTitle,
                nowLabel: "This week",
                prevHelp: "Previous week (⌘←)",
                nextHelp: "Next week (⌘→)",
                titleMinWidth: 150,
                nextDisabled: weekStart >= calendar.currentWeekInterval().start,
                nowDisabled: isCurrentWeek,
                prevShortcut: KeyboardShortcut(.leftArrow, modifiers: .command),
                nextShortcut: KeyboardShortcut(.rightArrow, modifiers: .command),
                onPrev: { weekStart = calendar.date(byAdding: .day, value: -7, to: weekStart) ?? weekStart },
                onNext: { weekStart = calendar.date(byAdding: .day, value: 7, to: weekStart) ?? weekStart },
                onNow: { weekStart = calendar.currentWeekInterval().start }
            )
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 14)
    }

    private var isCurrentWeek: Bool { weekStart == calendar.currentWeekInterval().start }
    private var weekNumber: Int { calendar.component(.weekOfYear, from: weekStart) }
    private var rounding: ReportRounding { ReportRounding(rawValue: roundingRaw) ?? .nearest }

    private var weekTitle: String {
        let endDate = calendar.date(byAdding: .day, value: 6, to: weekStart) ?? weekStart
        return "\(DateFormatting.dayMonth.string(from: weekStart)) – \(DateFormatting.dayMonth.string(from: endDate)) \(DateFormatting.year.string(from: weekStart))"
    }

    /// "Mon 14 Sep – Sun 20 Sep 2026 · through today" for the running week.
    private var weekSubtitle: String {
        let endDate = calendar.date(byAdding: .day, value: 6, to: weekStart) ?? weekStart
        let range = "\(DateFormatting.weekdayDayShortMonth.string(from: weekStart)) – \(DateFormatting.weekdayDayShortMonth.string(from: endDate)) \(DateFormatting.year.string(from: weekStart))"
        return isCurrentWeek ? range + " · through today" : range
    }

    /// Remember the week's total so a later sync that changes it is flagged
    /// instead of silently rewriting a figure already filed.
    @ViewBuilder
    private var reportedButton: some View {
        if let reported {
            Button {
                run { try state.database.clearReported(weekStart: weekStart) }
            } label: {
                Label("Reported", systemImage: "checkmark.seal.fill")
            }
            .buttonStyle(.bordered).tint(TM.positive)
            .help("Reported \(hLabel(reported.totalHours)) on \(reported.reportedAt.formatted(date: .abbreviated, time: .shortened)). Click to unmark.")
        } else {
            Button("Mark reported") {
                if let report { run { try state.database.markReported(weekStart: weekStart, totalHours: report.grandTotal) } }
            }
            .buttonStyle(.bordered)
            .help("Remember this week's total, so a later sync that changes it is flagged here.")
        }
    }

    /// A stale or signed-out calendar silently drops meetings from the grid.
    @ViewBuilder
    private var calendarBanner: some View {
        let st = state.health.status(.calendar)
        if st.level == .warn || st.level == .fail {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("Calendar: \(st.detail). Meetings may be missing from this week.")
                    .font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if st.level == .fail {
                    Button("Sign in") { state.showSignIn = true }.controlSize(.small)
                } else {
                    Button("Sync now") { Task { await state.calendarSync.syncNow(); state.health.probe() } }.controlSize(.small)
                }
            }
            .padding(12)
            .background(Color.orange.opacity(0.10), in: .rect(cornerRadius: 12))
        }
    }

    // MARK: - Hero

    /// Captured is everything the app recorded this week; Attributed is the
    /// part with a customer, the figure copied to Forefront. The bar splits
    /// the captured week into the attributed part and the Not attributed lines.
    @ViewBuilder
    private func heroRow(_ report: WeeklyReport, showNotAttributed: @escaping () -> Void) -> some View {
        let grand = report.grandTotal
        let captured = report.capturedTotal
        let share = captured > 0 ? Int((grand / captured * 100).rounded()) : 100
        let assignable = notAttributed.filter { !$0.isHidden }.reduce(0) { $0 + $1.totalHours }
        let parallel = report.doubleBookedHours

        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text(isCurrentWeek ? "CAPTURED THIS WEEK" : "CAPTURED")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(gridNum(captured))
                        .font(.system(size: 44, weight: .heavy, design: .rounded))
                    Text("h").font(.system(size: 22, weight: .bold)).foregroundStyle(.tertiary)
                }
                Text("\(oneDecimal(report.keyboardHours)) h at the keyboard · \(oneDecimal(report.meetingHours)) h in meetings")
                    .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.secondary)
                    .help("Everything the app recorded this week, with a customer or without one. Keyboard time counts every minute once; meetings count their booked time.")
                if parallel >= 0.05 {
                    Text("\(oneDecimal(parallel)) h double-booked")
                        .font(.caption).foregroundStyle(.secondary)
                        .help("Two meetings at once bill twice until you pick the one you were in, in Review.")
                }
                Text("Same point last week: \(oneDecimal(lastWeekTotal)) h")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(22)
            .frame(width: 270, alignment: .leading)
            .glassCard()

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Attributed").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Text("\(gridNum(grand)) h · \(share)% of captured").font(.system(size: 15, weight: .bold)).monospacedDigit()
                }
                capturedBar(attributed: grand, captured: captured)
                capturedLegend(attributed: grand)
                HStack(spacing: 12) {
                    if backlogCount > 0 {
                        Text("\(gridNum(backlogHours)) h open · \(backlogCount) item\(backlogCount == 1 ? "" : "s")")
                            .font(.system(size: 13, weight: .semibold))
                        Button {
                            openReviewForThisWeek()
                        } label: {
                            Label("Review week \(weekNumber)", systemImage: "sparkles")
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                    } else {
                        Label("Nothing open in Review", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(TM.positive).font(.system(size: 13, weight: .semibold))
                        if assignable >= 0.25 {
                            Text("\(gridNum(assignable)) h without a customer can still be assigned")
                                .font(.system(size: 13)).foregroundStyle(.secondary)
                        }
                    }
                    if report.notAttributedTotal > 0 {
                        Button("See what's missing", action: showNotAttributed)
                            .buttonStyle(.link).font(.system(size: 13, weight: .semibold))
                    }
                    Spacer()
                }
                if let reported { reportedStatus(reported, current: grand) }
                Text("\(rounding.label); day totals keep their true sum. Hover a cell for its raw value.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()
        }
    }

    /// The captured week as one bar: attributed, then each Not attributed
    /// line, hidden time last and hatched.
    private func capturedBar(attributed: Double, captured: Double) -> some View {
        GeometryReader { geo in
            let gaps = CGFloat(notAttributed.count) * 2
            let width = max(0, geo.size.width - gaps)
            HStack(spacing: 2) {
                if attributed > 0 {
                    Rectangle().fill(TM.accent)
                        .frame(width: captured > 0 ? width * attributed / captured : width)
                }
                ForEach(Array(notAttributed.enumerated()), id: \.element.id) { i, line in
                    notAttributedSwatch(line, index: i)
                        .frame(width: captured > 0 ? width * line.totalHours / captured : 0)
                }
                Spacer(minLength: 0)
            }
            .background(Color.secondary.opacity(0.18))
            .clipShape(Capsule())
        }
        .frame(height: 10)
        .accessibilityElement()
        .accessibilityLabel("Of \(gridNum(captured)) hours captured: \(gridNum(attributed)) attributed"
                            + notAttributed.map { ", \(gridNum($0.totalHours)) \($0.label)" }.joined())
    }

    private func capturedLegend(attributed: Double) -> some View {
        FlowLayout(spacing: 16, lineSpacing: 6) {
            legendItem(Rectangle().fill(TM.accent), "Attributed \(gridNum(attributed))")
            ForEach(Array(notAttributed.enumerated()), id: \.element.id) { i, line in
                legendItem(notAttributedSwatch(line, index: i), "\(line.label) \(gridNum(line.totalHours))")
            }
        }
    }

    private func legendItem(_ swatch: some View, _ text: String) -> some View {
        HStack(spacing: 6) {
            swatch.frame(width: 10, height: 10).clipShape(.rect(cornerRadius: 3))
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    /// Open items in a soft accent, app-only and short time in greys that
    /// step down in lightness, hidden time hatched.
    @ViewBuilder
    private func notAttributedSwatch(_ line: NotAttributedLine, index: Int) -> some View {
        switch line.kind {
        case .hidden: HatchFill()
        case .open: Rectangle().fill(TM.accent.opacity(0.45))
        default: Rectangle().fill(Color.secondary.opacity(max(0.25, 0.75 - Double(index) * 0.12)))
        }
    }

    private func reportedStatus(_ r: ReportedWeek, current: Double) -> some View {
        let changed = abs(current - r.totalHours) >= 0.01
        let when = r.reportedAt.formatted(date: .abbreviated, time: .shortened)
        return Label(changed ? "Reported \(hLabel(r.totalHours)) on \(when) — now \(hLabel(current))"
                             : "Reported \(hLabel(r.totalHours)) on \(when)",
                     systemImage: changed ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
            .font(.caption).foregroundStyle(changed ? Color.orange : TM.positive)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Hours by customer, project & day

    private static let nameWidth: CGFloat = 240
    private static let dayWidth: CGFloat = 56
    private static let totalWidth: CGFloat = 60
    private static let columnSpacing: CGFloat = 10

    /// One visible line of the grid, in display order — the order ↑/↓ walk.
    private enum GridLine: Identifiable {
        case customer(GridGroup, projectCount: Int)
        case project(GridGroup, GridProject)

        // Prefixed: a project-less row's id is its customer's id.
        var id: String {
            switch self {
            case .customer(let g, _): "c:" + g.id
            case .project(_, let p): "p:" + p.id
            }
        }

        var isCustomer: Bool {
            if case .customer = self { return true }
            return false
        }
    }

    /// Rows that round to 0 h all week say nothing, so they're hidden unless
    /// asked for. `zeroCount` counts them either way, for the footer toggle.
    private func gridLines(_ groups: [GridGroup]) -> (lines: [GridLine], zeroCount: Int) {
        var lines: [GridLine] = []
        var zeroCount = 0
        for g in groups {
            if g.total == 0 {
                zeroCount += 1   // its projects are all 0 too; count it once
                if !showZeroRows { continue }
            } else {
                zeroCount += g.projects.count { $0.total == 0 }
            }
            let projects = showZeroRows ? g.projects : g.projects.filter { $0.total > 0 }
            lines.append(.customer(g, projectCount: projects.count))
            if expandedCustomerID == g.id { lines += projects.map { .project(g, $0) } }
        }
        return (lines, zeroCount)
    }

    /// The one table: collapsible customer rows with their projects, one
    /// column per weekday (with that day's open backlog linking into Review),
    /// each row's share of the captured week, then Attributed, the Not
    /// attributed lane and Captured. Rows are striped and one can be marked
    /// (click, ↑/↓), so the eye keeps its row while typing the numbers into
    /// Forefront in another window. Its on-screen twin is the TSV that "Copy
    /// for Forefront" produces, which holds the attributed rows only.
    @ViewBuilder
    private func projectGridPanel(_ report: WeeklyReport) -> some View {
        let (lines, zeroCount) = gridLines(gridGroups)
        let captured = report.capturedTotal

        VStack(alignment: .leading, spacing: 0) {
            if gridGroups.isEmpty && notAttributed.isEmpty && backlogCount == 0 {
                Text("Nothing tracked this week yet.")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .padding(22)
            } else {
                VStack(spacing: 0) {
                    gridHeader
                    Divider().padding(.bottom, 6)

                    ForEach(Array(lines.enumerated()), id: \.element.id) { i, line in
                        lineRow(line, striped: i % 2 == 1, captured: captured)
                            .padding(.top, i > 0 && line.isCustomer ? 6 : 0)
                    }

                    Divider().padding(.top, 9)

                    summaryRow("Attributed", report.dayTotals, total: report.grandTotal, weight: .bold,
                               note: captured > 0 ? "\(Int((report.grandTotal / captured * 100).rounded()))% · what you copy to Forefront" : nil)

                    if !notAttributed.isEmpty {
                        notAttributedLane(report, captured: captured)
                    }

                    Divider().padding(.top, 9)

                    summaryRow("Captured", report.capturedPerDay, total: captured, weight: .heavy,
                               note: "\(oneDecimal(report.keyboardHours)) h keyboard · \(oneDecimal(report.meetingHours)) h meetings")
                }
                .padding(.horizontal, 12).padding(.top, 18).padding(.bottom, 10)
                .focusable()
                .focused($gridFocused)
                .focusEffectDisabled()
                .onKeyPress(.downArrow) { moveMark(1, in: lines) }
                .onKeyPress(.upArrow) { moveMark(-1, in: lines) }
                .onKeyPress(.escape) {
                    guard markedLineID != nil else { return .ignored }
                    markedLineID = nil
                    return .handled
                }

                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("Click a row to mark it; ↑ ↓ move the mark. Double-click a cell to open that day in My day. Hover a customer for what contributed.")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if zeroCount > 0 {
                        Button(showZeroRows ? "Hide rows at 0 h"
                                            : "\(zeroCount) row\(zeroCount == 1 ? "" : "s") at 0 h hidden · Show") {
                            showZeroRows.toggle()
                        }
                        .buttonStyle(.link)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 22).padding(.bottom, 16)
            }
        }
        .glassCard()
    }

    private var gridHeader: some View {
        HStack(alignment: .top, spacing: Self.columnSpacing) {
            Text("CUSTOMER · PROJECT")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                .frame(width: Self.nameWidth, alignment: .leading)
            ForEach(Array(days.enumerated()), id: \.offset) { i, day in
                VStack(spacing: 2) {
                    Text(DateFormatting.weekdayShort.string(from: day))
                        .font(.system(size: 11, weight: .semibold))
                    Text(dayNumber(day))
                        .font(.system(size: 9)).foregroundStyle(.secondary)
                    if openHoursPerDay[i] > 0 {
                        Button {
                            state.reviewTargetDay = day
                            state.selectedSection = .review
                        } label: {
                            Text("\(gridNum(openHoursPerDay[i])) open")
                                .font(.system(size: 9, weight: .semibold)).foregroundStyle(TM.accent)
                        }
                        .buttonStyle(.plain)
                        .help("\(openCountPerDay[i]) open item\(openCountPerDay[i] == 1 ? "" : "s") — open Review on this day")
                    }
                }
                .frame(width: Self.dayWidth)
            }
            Text("TOTAL")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                .frame(width: Self.totalWidth, alignment: .trailing)
            Text("SHARE OF CAPTURED")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.leading, 14)
                .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private func lineRow(_ line: GridLine, striped: Bool, captured: Double) -> some View {
        let marked = markedLineID == line.id
        let (group, perDay, raw, total, isCustomer): (GridGroup, [Double], [Double]?, Double, Bool) = switch line {
        case .customer(let g, _): (g, g.perDay, nil, g.total, true)
        case .project(let g, let p): (g, p.perDay, p.rawPerDay, p.total, false)
        }

        HStack(spacing: Self.columnSpacing) {
            lineName(line)
                .frame(width: Self.nameWidth, alignment: .leading)
            ForEach(0..<7, id: \.self) { i in
                dayCell(perDay[i], raw: raw.flatMap { $0.indices.contains(i) ? $0[i] : nil },
                        day: days[i], weight: isCustomer ? .semibold : .regular)
            }
            Text(gridNum(total))
                .font(.system(size: isCustomer ? 13 : 12.5, weight: isCustomer ? .bold : .semibold)).monospacedDigit()
                .frame(width: Self.totalWidth, alignment: .trailing)
            shareBar(captured > 0 ? total / captured : 0,
                     color: isCustomer ? group.color : group.color.opacity(0.55),
                     height: isCustomer ? 6 : 4)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, isCustomer ? 8 : 5)
        .background(marked ? TM.accent.opacity(0.32) : striped ? Color.primary.opacity(0.045) : .clear,
                    in: .rect(cornerRadius: 6))
        .contentShape(Rectangle())
        // Simultaneous, so the chevron and a cell's double-click still work.
        .simultaneousGesture(TapGesture().onEnded { mark(line) })
        .help(lineHelp(line))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(marked ? .isSelected : [])
        .accessibilityAction(named: "Mark row") { mark(line) }
    }

    @ViewBuilder
    private func lineName(_ line: GridLine) -> some View {
        switch line {
        case .customer(let g, let projectCount):
            let isOpen = expandedCustomerID == g.id
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { expandedCustomerID = isOpen ? nil : g.id }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(g.name), \(gridNum(g.total)) hours, \(isOpen ? "expanded" : "collapsed")")
                ColorDot(color: g.color, size: 11, square: true)
                Text(g.name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                Text("\(projectCount) project\(projectCount == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let agents = agentHours(customerID: g.id), agents >= 0.05 {
                    Text("agents \(oneDecimal(agents)) h")
                        .font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                        .help("Agent activity for \(g.name) this week, by the hook measure. Context only: it bills nothing.")
                }
            }
        case .project(_, let p):
            Text(p.name)
                .font(.system(size: 12.5)).foregroundStyle(markedLineID == line.id ? .primary : .secondary)
                .lineLimit(1).truncationMode(.tail)
                .padding(.leading, 24)
        }
    }

    private func lineHelp(_ line: GridLine) -> String {
        switch line {
        case .customer(let g, _): report.map { contributorsHelp(for: g, in: $0) } ?? g.name
        case .project(let g, let p):
            "\(g.name) · \(p.name)" + ((report?.agentHoursByRowID[p.id]).map { $0 >= 0.05 ? " · agents \(oneDecimal($0)) h, not billed" : "" } ?? "")
        }
    }

    /// Agent activity across a customer's rows: context beside its billed hours.
    private func agentHours(customerID: String) -> Double? {
        guard let report else { return nil }
        let total = report.agentHoursByRowID
            .filter { $0.key == customerID || $0.key.hasPrefix(customerID + "/") }
            .values.reduce(0, +)
        return total > 0 ? total : nil
    }

    private func mark(_ line: GridLine) {
        markedLineID = line.id
        gridFocused = true
    }

    private func moveMark(_ step: Int, in lines: [GridLine]) -> KeyPress.Result {
        guard !lines.isEmpty else { return .ignored }
        let ids = lines.map(\.id)
        if let current = markedLineID, let i = ids.firstIndex(of: current) {
            markedLineID = ids[min(max(i + step, 0), ids.count - 1)]
        } else {
            markedLineID = step > 0 ? ids.first : ids.last
        }
        return .handled
    }

    /// The row's slice of the captured week, as a bar and a percentage.
    private func shareBar(_ fraction: Double, color: Color, height: CGFloat) -> some View {
        let pct = fraction * 100
        return HStack(spacing: 10) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.15))
                    Capsule().fill(color).frame(width: geo.size.width * min(1, max(0, fraction)))
                }
            }
            .frame(height: height)
            Text(pct > 0 && pct < 0.5 ? "<1%" : "\(Int(pct.rounded()))%")
                .font(.system(size: 11.5)).foregroundStyle(.secondary).monospacedDigit()
                .frame(width: 36, alignment: .trailing)
        }
        .padding(.leading, 14)
        .frame(minWidth: 120, maxWidth: .infinity)
    }

    /// Keeps summary rows aligned with the share column they leave empty.
    private var shareSpacer: some View {
        Color.clear.frame(minWidth: 120, maxWidth: .infinity, maxHeight: 1)
    }

    @ViewBuilder
    private func summaryRow(_ label: String, _ perDay: [Double], total: Double, weight: Font.Weight,
                            note: String? = nil) -> some View {
        HStack(spacing: Self.columnSpacing) {
            Text(label).font(.system(size: 13, weight: weight))
                .frame(width: Self.nameWidth, alignment: .leading)
            ForEach(Array(perDay.enumerated()), id: \.offset) { _, h in
                Text(h > 0 ? gridNum(h) : "·")
                    .font(.system(size: 12.5, weight: weight))
                    .foregroundStyle(h > 0 ? Color.primary : Color(.quaternaryLabelColor))
                    .monospacedDigit()
                    .frame(width: Self.dayWidth, alignment: .trailing)
            }
            Text(gridNum(total))
                .font(.system(size: 13, weight: weight)).monospacedDigit()
                .frame(width: Self.totalWidth, alignment: .trailing)
            if let note {
                Text(note).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    .padding(.leading, 14)
                    .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
            } else {
                shareSpacer
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
    }

    static let notAttributedAnchor = "notAttributed"

    /// Captured time with no customer: a collapsible header row, then what
    /// can still be assigned (open items, app-only time, short items) and
    /// what the user hid. None of it is copied to Forefront; assigning a
    /// line's time moves it up into its customer.
    @ViewBuilder
    private func notAttributedLane(_ report: WeeklyReport, captured: Double) -> some View {
        let assignable = notAttributed.filter { !$0.isHidden }
        let hidden = notAttributed.filter(\.isHidden)
        let total = report.notAttributedTotal

        VStack(spacing: 0) {
            HStack(spacing: Self.columnSpacing) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { notAttributedExpanded.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(notAttributedExpanded ? 90 : 0))
                            .frame(width: 16, height: 16)
                        HatchFill().frame(width: 11, height: 11).clipShape(.rect(cornerRadius: 3))
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Not attributed").font(.system(size: 13.5, weight: .semibold))
                            Text("Captured, never copied to Forefront")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(width: Self.nameWidth, alignment: .leading)
                .accessibilityLabel("Not attributed, \(gridNum(total)) hours, \(notAttributedExpanded ? "expanded" : "collapsed")")
                ForEach(0..<7, id: \.self) { i in
                    dayCell(report.notAttributedPerDay[i], raw: nil, day: days[i], weight: .semibold, muted: true)
                }
                Text(gridNum(total))
                    .font(.system(size: 13, weight: .bold)).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: Self.totalWidth, alignment: .trailing)
                shareBar(captured > 0 ? total / captured : 0, color: Color.secondary.opacity(0.6), height: 6)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 6))
            .id(Self.notAttributedAnchor)

            if notAttributedExpanded {
                if !assignable.isEmpty {
                    laneSubheader("CAN STILL BE ASSIGNED · \(gridNum(assignable.reduce(0) { $0 + $1.totalHours })) H")
                    ForEach(Array(assignable.enumerated()), id: \.element.id) { i, line in
                        notAttributedRow(line, swatchIndex: notAttributed.firstIndex(of: line) ?? i,
                                         striped: i % 2 == 1, captured: captured)
                    }
                }
                if !hidden.isEmpty {
                    laneSubheader("HIDDEN BY YOU · \(gridNum(hidden.reduce(0) { $0 + $1.totalHours })) H")
                    ForEach(hidden) { line in
                        notAttributedRow(line, swatchIndex: notAttributed.firstIndex(of: line) ?? 0,
                                         striped: false, captured: captured)
                    }
                }
            }
        }
        .padding(.top, 10)
    }

    private func laneSubheader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.leading, 44)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.top, 10).padding(.bottom, 4)
    }

    private func notAttributedRow(_ line: NotAttributedLine, swatchIndex: Int, striped: Bool, captured: Double) -> some View {
        HStack(spacing: Self.columnSpacing) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    notAttributedSwatch(line, index: swatchIndex)
                        .frame(width: 9, height: 9).clipShape(.rect(cornerRadius: 2.5))
                    Text(line.label).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    Button("Review") { openReviewForThisWeek(landing: reviewLanding(for: line)) }
                        .buttonStyle(.link).font(.system(size: 11.5))
                        .help(line.isHidden ? "Review's Ignored filter restores hidden apps, sites and repos; hidden pages are under Settings › Ignored"
                                            : "Assign this time in Review")
                }
                Text(line.detail)
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail)
            }
            .padding(.leading, 24)
            .frame(width: Self.nameWidth, alignment: .leading)
            .help(line.detail)
            ForEach(0..<7, id: \.self) { i in
                dayCell(line.perDayHours[i], raw: line.rawPerDayHours[i], day: days[i], weight: .regular, muted: true)
            }
            Text(gridNum(line.totalHours))
                .font(.system(size: 12.5, weight: .semibold)).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: Self.totalWidth, alignment: .trailing)
            shareBar(captured > 0 ? line.totalHours / captured : 0,
                     color: line.isHidden ? Color.secondary.opacity(0.3) : Color.secondary.opacity(0.55), height: 4)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(striped ? Color.primary.opacity(0.045) : .clear, in: .rect(cornerRadius: 6))
    }

    /// A cell: a click marks its row (the row's gesture), a double-click or the
    /// context menu opens that day in My day; hover shows the raw value.
    private func dayCell(_ h: Double, raw: Double?, day: Date, weight: Font.Weight, muted: Bool = false) -> some View {
        Group {
            if h > 0 {
                Text(gridNum(h)).font(.system(size: 12.5, weight: weight)).monospacedDigit()
                    .foregroundStyle(muted ? Color.secondary : Color.primary)
            } else {
                Text("·").font(.system(size: 12.5)).foregroundStyle(Color(.quaternaryLabelColor))
            }
        }
        .frame(width: Self.dayWidth, alignment: .trailing)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { openInMyDay(day) }
        .contextMenu { Button("Open in My day") { openInMyDay(day) } }
        .help(raw.map { String(format: "%.2f h before rounding — double-click to open this day in My day", $0) }
              ?? "Double-click to open this day in My day")
    }

    private func openInMyDay(_ day: Date) {
        state.timelineTargetDay = day
        state.selectedSection = .timeline
    }

    private func dayNumber(_ day: Date) -> String {
        String(calendar.component(.day, from: day))
    }

    /// What made up a customer's week: the top contributors across its rows.
    private func contributorsHelp(for g: GridGroup, in report: WeeklyReport) -> String {
        var seconds: [String: Double] = [:]
        for p in g.projects {
            for c in report.breakdownsByRowID[p.id]?.topContributors ?? [] {
                seconds[c.label, default: 0] += c.seconds
            }
        }
        let top = seconds.sorted { $0.value > $1.value }.prefix(6)
            .map { "\($0.key) \(hLabel($0.value / 3600))" }
        return top.isEmpty ? g.name : "\(g.name): " + top.joined(separator: " · ")
    }

    // MARK: - Derived per-(customer, project) grid

    struct GridProject: Identifiable {
        let id: String          // the report row id (customerID or customerID/projectID)
        let name: String
        let perDay: [Double]    // 7 entries, Mon..Sun, rounded
        let rawPerDay: [Double] // the same before rounding, for hover
        var total: Double { perDay.reduce(0, +) }
    }

    struct GridGroup: Identifiable {
        let id: String          // customerID
        let name: String
        let color: Color
        var perDay: [Double]    // 7 entries, customer subtotal
        var projects: [GridProject]
        var total: Double { perDay.reduce(0, +) }
    }

    /// Group the report's `(customer, project)` rows by customer, preserving each
    /// row's per-day hours so the grid can show a project's daily breakdown.
    /// Mirrors `computeCustomerSummaries`' grouping but keeps the day dimension.
    private func computeGridGroups(_ report: WeeklyReport) -> [GridGroup] {
        let customersByID = Dictionary(uniqueKeysWithValues: customers.map { ($0.id, $0) })
        let projectsByID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        var perDay: [String: [Double]] = [:]
        var projectsByCustomer: [String: [GridProject]] = [:]
        var name: [String: String] = [:]
        var color: [String: Color] = [:]
        var order: [String] = []

        for row in report.rows {
            let parts = row.id.split(separator: "/", maxSplits: 1).map(String.init)
            let cid = parts[0]
            let projectID = parts.count > 1 ? parts[1] : nil
            if perDay[cid] == nil {
                let cust = customersByID[cid]
                name[cid] = cust?.name ?? row.label.components(separatedBy: " · ").first ?? cid
                color[cid] = Color(hex: cust?.displayColor ?? row.color) ?? .blue
                perDay[cid] = Array(repeating: 0, count: 7)
                projectsByCustomer[cid] = []
                order.append(cid)
            }
            for d in 0..<7 { perDay[cid]![d] += row.perDayHours[d] }
            // The report labels rows "Customer · Project" from every project it
            // knows, archived ones included, so a retired project keeps its name.
            let labelledProject = row.label.components(separatedBy: " · ").dropFirst().joined(separator: " · ")
            let projName = projectID.flatMap { projectsByID[$0]?.name }
                ?? (labelledProject.isEmpty ? "No project" : labelledProject)
            projectsByCustomer[cid]!.append(GridProject(id: row.id, name: projName, perDay: row.perDayHours, rawPerDay: row.rawPerDayHours))
        }

        return order.map { cid in
            GridGroup(
                id: cid,
                name: name[cid] ?? cid,
                color: color[cid] ?? .blue,
                perDay: perDay[cid] ?? Array(repeating: 0, count: 7),
                projects: (projectsByCustomer[cid] ?? []).sorted { $0.total > $1.total }
            )
        }
        .sorted { $0.total > $1.total }
    }

    // MARK: - Formatting

    private func oneDecimal(_ h: Double) -> String { String(format: "%.1f", h) }

    /// Compact bare number for grid cells/totals: "2", "1.5", "2.25". Values are
    /// already quarter-rounded upstream (`WeeklyReport.roundedQuarter`), so this
    /// only trims trailing zeros — no "h" suffix, unlike `hLabel`.
    private func gridNum(_ h: Double) -> String {
        let r = (h * 4).rounded() / 4
        if r <= 0 { return "0" }
        var s = String(format: "%.2f", r)
        while s.contains(".") && (s.hasSuffix("0") || s.hasSuffix(".")) { s.removeLast() }
        return s
    }

    /// Compact hours label: trims a trailing ".0" (e.g. "12h", "12.5h").
    private func hLabel(_ h: Double) -> String {
        let r = (h * 10).rounded() / 10
        if r == r.rounded() { return String(format: "%.0fh", r) }
        return String(format: "%.1fh", r)
    }

    // MARK: - Reload

    /// Schedule a reload. `immediate` reloads run as soon as possible (week
    /// navigation, calendar sync). Non-immediate reloads are debounced so the
    /// 15s sample-count tick doesn't re-query and re-dedup the entire week
    /// every time a single sample lands.
    private func reload(immediate: Bool) {
        let currentWeek = calendar.currentWeekInterval().start
        if currentWeek != lastKnownCurrentWeekStart {
            if weekStart == lastKnownCurrentWeekStart {
                weekStart = currentWeek
            }
            lastKnownCurrentWeekStart = currentWeek
        }

        reloadTask?.cancel()
        let database = state.database
        let weekValue = week
        let prevWeek = DateInterval(
            start: calendar.date(byAdding: .day, value: -7, to: weekStart) ?? weekStart,
            end: weekStart
        )
        let sampleInterval = AppSettings.sampleIntervalSeconds
        let idleThresholdMinutes = AppSettings.claudeIdleThresholdMinutes
        let reviewMinMinutes = AppSettings.reviewMinMinutes
        let rounding = self.rounding
        let weekDays = self.days
        // Like-for-like: on the running week compare last week through the
        // same weekday, not a full week against a partial one.
        let todayIndex = isCurrentWeek ? min(6, max(0, calendar.dateComponents([.day], from: weekStart, to: Date()).day ?? 6)) : 6
        let debounceNs: UInt64 = immediate ? 0 : 1_500_000_000

        reloadTask = Task { @MainActor in
            if debounceNs > 0 {
                try? await Task.sleep(nanoseconds: debounceNs)
                if Task.isCancelled { return }
            }
            do {
                let computed = try await Task.detached(priority: .userInitiated) { () -> ReloadPayload in
                    let matcher = try RuleMatcher.load(from: database)

                    func computeWeek(_ interval: DateInterval) throws -> WeeklyReport {
                        try WeeklyReport.load(from: database, week: interval, matcher: matcher,
                                              sampleIntervalSeconds: sampleInterval, rounding: rounding)
                    }

                    let report = try computeWeek(weekValue)
                    let prev = try computeWeek(prevWeek)
                    let notAttributed = report.notAttributedLines(hidden: try database.allHiddenSignals(),
                                                                  reviewMinMinutes: reviewMinMinutes)
                    let customers = try database.allCustomersIncludingArchived()   // retired projects keep their names
                    let projects = try database.allProjectsIncludingArchived()
                    // Actionable review backlog for this week — same pool the
                    // Review screen surfaces, so the hero stays in lockstep.
                    let backlog = try ReviewQueue.build(
                        database: database,
                        interval: weekValue,
                        sampleIntervalSeconds: sampleInterval,
                        idleThresholdSeconds: TimeInterval(idleThresholdMinutes * 60),
                        minMinutes: reviewMinMinutes
                    )
                    var openCount = Array(repeating: 0, count: 7)
                    var openHours = Array(repeating: 0.0, count: 7)
                    for (i, day) in weekDays.enumerated() {
                        let dayInterval = DateInterval(start: day, end: Calendar.weekStartingMonday().date(byAdding: .day, value: 1, to: day) ?? day)
                        let units = try ReviewQueue.build(
                            database: database, interval: dayInterval,
                            sampleIntervalSeconds: sampleInterval,
                            idleThresholdSeconds: TimeInterval(idleThresholdMinutes * 60),
                            minMinutes: reviewMinMinutes)
                        openCount[i] = units.count
                        openHours[i] = rounding.round(units.reduce(0) { $0 + $1.totalSeconds } / 3600.0)
                    }
                    return ReloadPayload(report: report,
                                         lastWeekTotal: prev.capturedPerDay.prefix(todayIndex + 1).reduce(0, +),
                                         notAttributed: notAttributed,
                                         customers: customers, projects: projects,
                                         backlogCount: backlog.count,
                                         backlogHours: backlog.reduce(0) { $0 + $1.totalSeconds } / 3600.0,
                                         openCountPerDay: openCount, openHoursPerDay: openHours,
                                         reported: try database.reportedWeek(start: weekValue.start))
                }.value
                if Task.isCancelled { return }
                self.report = computed.report
                self.lastWeekTotal = computed.lastWeekTotal
                self.notAttributed = computed.notAttributed
                self.customers = computed.customers
                self.projects = computed.projects
                self.backlogCount = computed.backlogCount
                self.backlogHours = computed.backlogHours
                self.openCountPerDay = computed.openCountPerDay
                self.openHoursPerDay = computed.openHoursPerDay
                self.reported = computed.reported
                self.gridGroups = computeGridGroups(computed.report)
                // Open the largest customer once; after that a collapse sticks.
                if let first = gridGroups.first,
                   !hasExpandedInitialCustomer || expandedCustomerID.map({ id in !gridGroups.contains { $0.id == id } }) == true {
                    expandedCustomerID = first.id
                    hasExpandedInitialCustomer = true
                }
                self.loadError = nil
            } catch {
                if Task.isCancelled { return }
                self.loadError = error.localizedDescription
            }
        }
    }

    /// Run a small write, then refresh; errors show in the banner.
    private func run(_ body: () throws -> Void) {
        do { try body(); reload(immediate: true) } catch { loadError = error.localizedDescription }
    }

    private func copyTSV(_ report: WeeklyReport) {
        let tsv = report.tsv(weekDays: days)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(tsv, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copied = false
        }
    }
}

private struct ReloadPayload {
    let report: WeeklyReport
    let lastWeekTotal: Double
    let notAttributed: [NotAttributedLine]
    let customers: [Customer]
    let projects: [Project]
    let backlogCount: Int
    let backlogHours: Double
    let openCountPerDay: [Int]
    let openHoursPerDay: [Double]
    let reported: ReportedWeek?
}

/// Diagonal stripes: time the user hid, shown but set apart.
private struct HatchFill: View {
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color.secondary.opacity(0.12)))
            var stripes = Path()
            var x = -size.height
            while x < size.width {
                stripes.move(to: CGPoint(x: x, y: size.height))
                stripes.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += 4
            }
            ctx.stroke(stripes, with: .color(Color.secondary.opacity(0.6)), lineWidth: 1.2)
        }
    }
}

/// Lays children out left to right, wrapping to a new line when full.
private struct FlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.indices {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if !row.indices.isEmpty && needed > width {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(i)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
