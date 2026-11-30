import Foundation

/// Where captured time with no customer came from, keyed the way
/// `ReviewQueue.rows` lists it: by repo, agent session, site, app, meeting
/// (a series counts once) or Cells call. Ignored-repo time is its own kind.
enum NotAttributedSignal: Hashable {
    case repo(String)
    case agentSession(String)
    case host(String, path: String?)
    /// Bundle id; empty when the sample had none.
    case app(String)
    /// "series:<seriesMasterID>" or "event:<id>".
    case meeting(String)
    case cellsCall(String)
    case ignoredRepo(String)
}

/// One line of the report's Not attributed lane.
struct NotAttributedLine: Identifiable, Equatable {
    enum Kind: Equatable {
        /// Review items at or above the review threshold.
        case open
        /// App-only time in one app: an editor or browser can't be pinned to
        /// one customer, so Review never counts it as open.
        case app(bundleID: String)
        /// The smaller app-only apps together.
        case otherApps
        /// Review items under the threshold, which Review folds away.
        case short
        /// Apps, sites and repos the user hid or ignored.
        case hidden
    }

    let kind: Kind
    let label: String
    let detail: String
    /// 7 entries, Mon..Sun, rounded so each day sums to `notAttributedPerDay`.
    let perDayHours: [Double]
    let rawPerDayHours: [Double]

    var id: String {
        switch kind {
        case .open: "open"
        case .app(let bundleID): "app:" + bundleID
        case .otherApps: "other-apps"
        case .short: "short"
        case .hidden: "hidden"
        }
    }
    var totalHours: Double { perDayHours.reduce(0, +) }
    var isHidden: Bool { kind == .hidden }
}

extension WeeklyReport {
    /// An app gets its own line from this much time in the week.
    static let notAttributedAppLineSeconds: Double = 3600
    static let notAttributedMaxAppLines = 3

    /// The Not attributed lane: open Review items, app-only time by app,
    /// items under the review threshold, and hidden time — the same split
    /// Review makes, so each line says where to deal with it. Lines are in
    /// display order (hidden last) and their days sum to `notAttributedPerDay`.
    func notAttributedLines(hidden: [HiddenSignal], reviewMinMinutes: Int) -> [NotAttributedLine] {
        let hiddenApps = Set(hidden.filter { $0.kind == .appBundleID }.map(\.value))
        let hiddenHosts = Set(hidden.filter { $0.kind == .urlHost }.map(\.value))
        let hiddenPaths = Set(hidden.filter { $0.kind == .urlPath }.map(\.value))
        let minSeconds = Double(max(0, reviewMinMinutes)) * 60

        enum Unit: Hashable { case repo(String), session(String), host(String), meeting(String), call(String) }
        var units: [Unit: [Double]] = [:]
        var unitSeconds: [Unit: Double] = [:]   // unrounded, as Review measures it
        var apps: [String: [Double]] = [:]
        var hiddenByName: [String: [Double]] = [:]
        func add(_ perDay: [Double], to target: inout [Double]?) {
            var t = target ?? Array(repeating: 0, count: 7)
            for d in 0..<7 { t[d] += perDay[d] }
            target = t
        }
        func addUnit(_ unit: Unit, _ signal: NotAttributedSignal, _ perDay: [Double]) {
            add(perDay, to: &units[unit])
            unitSeconds[unit, default: 0] += notAttributedSignalSeconds[signal] ?? perDay.reduce(0, +)
        }
        for (signal, perDay) in notAttributedSignals {
            switch signal {
            case .repo(let slug): addUnit(.repo(slug), signal, perDay)
            case .agentSession(let id): addUnit(.session(id), signal, perDay)
            case .meeting(let key): addUnit(.meeting(key), signal, perDay)
            case .cellsCall(let id): addUnit(.call(id), signal, perDay)
            case .host(let host, let path):
                if hiddenHosts.contains(host) { add(perDay, to: &hiddenByName[host]) }
                else if let path, hiddenPaths.contains(path) { add(perDay, to: &hiddenByName[path]) }
                else { addUnit(.host(host), signal, perDay) }
            case .app(let bundle):
                if hiddenApps.contains(bundle) { add(perDay, to: &hiddenByName[appName(bundle)]) }
                else { add(perDay, to: &apps[bundle]) }
            case .ignoredRepo(let slug): add(perDay, to: &hiddenByName[slug.isEmpty ? "Ignored repo" : slug])
            }
        }

        func sum(_ arrays: [[Double]]) -> [Double] {
            arrays.reduce(into: Array(repeating: 0.0, count: 7)) { acc, a in for d in 0..<7 { acc[d] += a[d] } }
        }
        func total(_ a: [Double]) -> Double { a.reduce(0, +) }
        func items(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
        /// "Chrome 1.3 · Outlook 1.1 · 3 more", largest first.
        func names(_ byName: [(String, [Double])], limit: Int) -> String {
            let sorted = byName.sorted { total($0.1) != total($1.1) ? total($0.1) > total($1.1) : $0.0 < $1.0 }
            var parts = sorted.prefix(limit).map { "\($0.0) \(String(format: "%.1f", total($0.1) / 3600))" }
            if sorted.count > limit { parts.append("\(sorted.count - limit) more") }
            return parts.joined(separator: " · ")
        }

        var raw: [(kind: NotAttributedLine.Kind, label: String, detail: String, seconds: [Double])] = []
        let open = units.filter { (unitSeconds[$0.key] ?? 0) >= minSeconds }
        let short = units.filter { (unitSeconds[$0.key] ?? 0) < minSeconds }
        if !open.isEmpty {
            raw.append((.open, "Open in Review", items(open.count, "item") + " waiting for a customer", sum(Array(open.values))))
        }
        let appsBySize = apps.sorted { total($0.value) != total($1.value) ? total($0.value) > total($1.value) : $0.key < $1.key }
        var own = appsBySize.enumerated()
            .filter { $0.offset < Self.notAttributedMaxAppLines && total($0.element.value) >= Self.notAttributedAppLineSeconds }
            .map(\.element)
        var rest = appsBySize.filter { app in !own.contains { $0.key == app.key } }
        if rest.count == 1 { own += rest; rest = [] }   // one leftover app keeps its own name
        for (bundle, seconds) in own {
            raw.append((.app(bundleID: bundle), appName(bundle), "No repo, site, session or chat", seconds))
        }
        if !rest.isEmpty {
            raw.append((.otherApps, "Other apps", names(rest.map { (appName($0.key), $0.value) }, limit: 3),
                        sum(rest.map(\.value))))
        }
        if !short.isEmpty {
            raw.append((.short, "Under \(reviewMinMinutes) min", items(short.count, "short item") + " Review folds away",
                        sum(Array(short.values))))
        }
        if !hiddenByName.isEmpty {
            raw.append((.hidden, "Hidden apps & sites", names(hiddenByName.map { ($0.key, $0.value) }, limit: 5),
                        sum(Array(hiddenByName.values))))
        }
        raw.removeAll { total($0.seconds) <= 0 }

        let hours = raw.map { $0.seconds.map { $0 / 3600 } }
        let rounded = Self.roundKeepingDayTotals(hours, rounding: rounding, dayTotals: notAttributedPerDay)
        return raw.indices.map { i in
            NotAttributedLine(kind: raw[i].kind, label: raw[i].label, detail: raw[i].detail,
                              perDayHours: rounded[i], rawPerDayHours: hours[i])
        }
    }

    private func appName(_ bundle: String) -> String {
        if bundle.isEmpty { return "Unknown app" }
        // The Codex app reports its process name as "ChatGPT".
        if bundle == CodexThreads.bundleID { return "Codex" }
        return appNames[bundle] ?? bundle
    }
}
