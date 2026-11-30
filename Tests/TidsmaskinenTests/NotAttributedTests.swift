import XCTest
@testable import Tidsmaskinen

/// Captured = attributed + not attributed, and the Not attributed lane splits
/// the rest the way Review treats it: open items, app-only time, short items,
/// hidden time.
@MainActor
final class NotAttributedTests: XCTestCase {
    private let cal = Calendar.weekStartingMonday()

    private func at(_ h: Int, _ mi: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 11, day: 18, hour: h, minute: mi))!
    }

    private var week: DateInterval { cal.currentWeekInterval(reference: at(12)) }
    private var wednesday: Int { 2 }

    private func samples(from: Date, minutes: Int, app: String = "com.example.editor", name: String? = "Editor",
                         customer: String? = nil, remote: String? = nil,
                         host: String? = nil, url: String? = nil) -> [ActivitySample] {
        (0..<(minutes * 4)).map { i in
            ActivitySample(id: nil, capturedAt: from.addingTimeInterval(Double(i) * 15), appBundleID: app,
                           appName: name, windowTitle: nil, chromeURL: url, chromeHost: host,
                           gitRepoPath: nil, gitRemoteURL: remote, isIdle: false,
                           customerID: customer, projectID: nil)
        }
    }

    private func meeting(_ id: String, _ from: Date, _ to: Date, customer: String? = nil) -> CalendarEvent {
        CalendarEvent(id: id, iCalUID: nil, subject: id, bodyPreview: nil,
                      startAt: from, endAt: to, isAllDay: false,
                      organizerEmail: nil, organizerName: nil, rsvpStatus: "accepted",
                      isOnlineMeeting: false, onlineMeetingProvider: nil, attendeeDomainsCSV: nil,
                      location: nil, verifiedAttended: false, customerID: customer, projectID: nil,
                      eventType: "singleInstance", seriesMasterID: nil, isIgnored: false,
                      createdAt: Date(), updatedAt: Date())
    }

    private func hidden(_ kind: HiddenSignal.Kind, _ value: String) -> HiddenSignal {
        HiddenSignal(id: UUID().uuidString, kind: kind, value: value, hiddenAt: Date())
    }

    private func matcher(hidden: [HiddenSignal] = []) -> RuleMatcher {
        RuleMatcher.make(customers: [Customer(id: "A", name: "A", color: nil, createdAt: Date())],
                         projects: [], rules: [], hiddenSignals: hidden)
    }

    private func dayTotals(_ lines: [NotAttributedLine]) -> [Double] {
        lines.reduce(into: Array(repeating: 0.0, count: 7)) { acc, l in for d in 0..<7 { acc[d] += l.perDayHours[d] } }
    }

    func testCapturedIsAttributedPlusEverythingWithoutACustomer() {
        let slack = hidden(.appBundleID, "com.tinyspeck.slackmacgap")
        let work = samples(from: at(9), minutes: 60, customer: "A")
            + samples(from: at(10), minutes: 60)                                              // app-only
            + samples(from: at(11), minutes: 5, remote: "git@github.com:Acme/tiny.git")        // short
            + samples(from: at(11, 5), minutes: 30, remote: "git@github.com:Acme/big.git")     // open
            + samples(from: at(11, 35), minutes: 20, app: "com.tinyspeck.slackmacgap", name: "Slack")  // hidden
        let r = WeeklyReport.compute(week: week, samples: work, events: [meeting("Sync", at(12), at(13))],
                                     matcher: matcher(hidden: [slack]), sampleIntervalSeconds: 15)

        XCTAssertEqual(r.grandTotal, 1.0, accuracy: 0.001)
        // 1 + 5/60 + 0.5 + 1/3 + 1 meeting = 2.92 → 3 h on the day.
        XCTAssertEqual(r.notAttributedPerDay[wednesday], 3.0, accuracy: 0.001)
        XCTAssertEqual(r.capturedTotal, 4.0, accuracy: 0.001)
        XCTAssertEqual(r.capturedPerDay[wednesday], r.dayTotals[wednesday] + r.notAttributedPerDay[wednesday])
        XCTAssertEqual(r.keyboardHours, 1 + 1 + 5.0 / 60 + 0.5 + 20.0 / 60, accuracy: 0.001)
        XCTAssertEqual(r.meetingHours, 1.0, accuracy: 0.001)

        let lines = r.notAttributedLines(hidden: [slack], reviewMinMinutes: 10)
        XCTAssertEqual(lines.map(\.kind), [.open, .app(bundleID: "com.example.editor"), .short, .hidden])
        XCTAssertEqual(lines[0].rawPerDayHours.reduce(0, +), 1.5, accuracy: 0.001)   // big repo + the meeting
        XCTAssertEqual(lines[0].detail, "2 items waiting for a customer")
        XCTAssertEqual(lines[1].label, "Editor")
        XCTAssertEqual(lines[2].rawPerDayHours.reduce(0, +), 5.0 / 60, accuracy: 0.001)
        XCTAssertEqual(lines[3].detail, "Slack 0.3")
        // The lane's cells add up to its day totals, which Captured sums.
        XCTAssertEqual(dayTotals(lines), r.notAttributedPerDay)
    }

    func testWithoutAThresholdNothingIsShort() {
        let work = samples(from: at(11), minutes: 5, remote: "git@github.com:Acme/tiny.git")
        let r = WeeklyReport.compute(week: week, samples: work, matcher: matcher(), sampleIntervalSeconds: 15)
        XCTAssertEqual(r.notAttributedLines(hidden: [], reviewMinMinutes: 0).map(\.kind), [.open])
    }

    func testIgnoredRepoTimeIsCapturedButNeverBilled() {
        let ignored = hidden(.gitRepoSlug, "Personal/private")
        let work = samples(from: at(9), minutes: 30, remote: "git@github.com:Personal/private.git")
        let r = WeeklyReport.compute(week: week, samples: work, matcher: matcher(hidden: [ignored]),
                                     sampleIntervalSeconds: 15)
        XCTAssertEqual(r.grandTotal, 0)
        XCTAssertEqual(r.unattributedTotal, 0)
        XCTAssertEqual(r.activeHours, 0)
        XCTAssertEqual(r.capturedTotal, 0.5, accuracy: 0.001)
        let lines = r.notAttributedLines(hidden: [ignored], reviewMinMinutes: 10)
        XCTAssertEqual(lines.map(\.kind), [.hidden])
        XCTAssertEqual(lines[0].detail, "Personal/private 0.5")
    }

    func testHiddenSitesAndPathsAreHiddenAndOtherSitesAreReviewItems() {
        let hiddenHost = hidden(.urlHost, "news.example.com")
        let work = samples(from: at(9), minutes: 30, app: "com.google.Chrome", name: "Chrome",
                           host: "news.example.com", url: "https://news.example.com/today")
            + samples(from: at(9, 30), minutes: 30, app: "com.google.Chrome", name: "Chrome",
                      host: "docs.example.com", url: "https://docs.example.com/private/notes")
            + samples(from: at(10), minutes: 30, app: "com.google.Chrome", name: "Chrome",
                      host: "docs.example.com", url: "https://docs.example.com/team/plan")
        let r = WeeklyReport.compute(week: week, samples: work, matcher: matcher(), sampleIntervalSeconds: 15)
        guard let path = RuleMatcher.urlPathPrefix("https://docs.example.com/private/notes") else {
            return XCTFail("no path prefix")
        }
        let lines = r.notAttributedLines(hidden: [hiddenHost, hidden(.urlPath, path)], reviewMinMinutes: 10)
        XCTAssertEqual(lines.map(\.kind), [.open, .hidden])
        XCTAssertEqual(lines[0].rawPerDayHours.reduce(0, +), 0.5, accuracy: 0.001)
        XCTAssertEqual(lines[1].rawPerDayHours.reduce(0, +), 1.0, accuracy: 0.001)
    }

    func testSmallAppsShareOneLineUnlessOnlyOneIsLeft() {
        let three = samples(from: at(9), minutes: 90, app: "com.big", name: "Big")
            + samples(from: at(10, 30), minutes: 20, app: "com.mid", name: "Mid")
            + samples(from: at(10, 50), minutes: 10, app: "com.small", name: "Small")
        let r = WeeklyReport.compute(week: week, samples: three, matcher: matcher(), sampleIntervalSeconds: 15)
        let lines = r.notAttributedLines(hidden: [], reviewMinMinutes: 10)
        XCTAssertEqual(lines.map(\.kind), [.app(bundleID: "com.big"), .otherApps])
        XCTAssertEqual(lines[1].detail, "Mid 0.3 · Small 0.2")
        XCTAssertEqual(dayTotals(lines), r.notAttributedPerDay)

        let two = samples(from: at(9), minutes: 90, app: "com.big", name: "Big")
            + samples(from: at(10, 30), minutes: 20, app: "com.mid", name: "Mid")
        let r2 = WeeklyReport.compute(week: week, samples: two, matcher: matcher(), sampleIntervalSeconds: 15)
        XCTAssertEqual(r2.notAttributedLines(hidden: [], reviewMinMinutes: 10).map(\.label), ["Big", "Mid"])
    }

    /// 7 attributed and 7 unattributed minutes are 0.25 h captured, not 0 + 0,
    /// and assigning the rest can't change the captured figure.
    func testCapturedIsRoundedOncePerDay() {
        let split = samples(from: at(9), minutes: 7, customer: "A") + samples(from: at(9, 7), minutes: 7)
        let r = WeeklyReport.compute(week: week, samples: split, matcher: matcher(), sampleIntervalSeconds: 15)
        XCTAssertEqual(r.grandTotal, 0)
        XCTAssertEqual(r.capturedTotal, 0.25, accuracy: 0.001)
        XCTAssertEqual(dayTotals(r.notAttributedLines(hidden: [], reviewMinMinutes: 10)), r.notAttributedPerDay)

        let assigned = samples(from: at(9), minutes: 14, customer: "A")
        let after = WeeklyReport.compute(week: week, samples: assigned, matcher: matcher(), sampleIntervalSeconds: 15)
        XCTAssertEqual(after.capturedTotal, r.capturedTotal)
    }

    func testDoubleBookedIsMeetingOverlapOnly() {
        let keyboard = WeeklyReport.compute(week: week, samples: samples(from: at(9), minutes: 10, customer: "A"),
                                            matcher: matcher(), sampleIntervalSeconds: 15)
        XCTAssertEqual(keyboard.doubleBookedHours, 0)

        let overlap = WeeklyReport.compute(week: week, samples: [],
                                           events: [meeting("a", at(10), at(11)), meeting("b", at(10, 30), at(11, 30))],
                                           matcher: matcher(), sampleIntervalSeconds: 15)
        XCTAssertEqual(overlap.meetingHours, 2.0, accuracy: 0.001)
        XCTAssertEqual(overlap.doubleBookedHours, 0.5, accuracy: 0.001)
    }

    func testAttributedTimeIsNeverInTheLane() {
        let r = WeeklyReport.compute(week: week, samples: samples(from: at(9), minutes: 60, customer: "A"),
                                     events: [meeting("Customer call", at(10), at(11), customer: "A")],
                                     matcher: matcher(), sampleIntervalSeconds: 15)
        XCTAssertEqual(r.capturedTotal, r.grandTotal)
        XCTAssertTrue(r.notAttributedLines(hidden: [], reviewMinMinutes: 10).isEmpty)
    }
}
