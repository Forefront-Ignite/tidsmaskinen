import Foundation
import GRDB

struct AppDatabase {
    let dbQueue: DatabaseQueue

    static func shared() throws -> AppDatabase {
        let url = try Self.databaseURL()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var config = Configuration()
        config.foreignKeysEnabled = true
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA journal_mode = WAL;")
        }
        let queue = try DatabaseQueue(path: url.path, configuration: config)
        let db = AppDatabase(dbQueue: queue)
        try db.migrate()
        return db
    }

#if DEBUG
    /// A fully-migrated in-memory database for unit tests. No file is created.
    static func inMemoryForTesting() throws -> AppDatabase {
        var config = Configuration()
        config.foreignKeysEnabled = true
        let queue = try DatabaseQueue(configuration: config)
        let db = AppDatabase(dbQueue: queue)
        try db.migrate()
        return db
    }
#endif

    static func databaseURL() throws -> URL {
        try AppPaths.supportDirectory().appendingPathComponent("db.sqlite")
    }

    private func migrate() throws {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_activity_samples") { db in
            try db.create(table: "activity_samples") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("capturedAt", .datetime).notNull().indexed()
                t.column("appBundleID", .text)
                t.column("appName", .text)
                t.column("windowTitle", .text)
                t.column("chromeURL", .text)
                t.column("chromeHost", .text)
                t.column("gitRepoPath", .text)
                t.column("gitRemoteURL", .text)
                t.column("isIdle", .boolean).notNull().defaults(to: false)
            }
        }
        migrator.registerMigration("v2_customers_and_rules") { db in
            try db.create(table: "customers") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull().unique()
                t.column("color", .text)
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "rules") { t in
                t.primaryKey("id", .text)
                t.column("customerID", .text).notNull()
                    .references("customers", onDelete: .cascade)
                t.column("kind", .text).notNull()
                t.column("pattern", .text).notNull()
                t.column("priority", .integer).notNull().defaults(to: 0)
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(index: "idx_rules_kind", on: "rules", columns: ["kind"])
            try db.create(index: "idx_rules_customerID", on: "rules", columns: ["customerID"])
        }
        migrator.registerMigration("v3_projects") { db in
            try db.create(table: "projects") { t in
                t.primaryKey("id", .text)
                t.column("customerID", .text).notNull()
                    .references("customers", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("color", .text)
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(index: "idx_projects_customerID", on: "projects", columns: ["customerID"])
            try db.alter(table: "rules") { t in
                t.add(column: "projectID", .text)
            }
            try db.create(index: "idx_rules_projectID", on: "rules", columns: ["projectID"])
        }
        migrator.registerMigration("v4_calendar_events") { db in
            try db.create(table: "calendar_events") { t in
                t.primaryKey("id", .text)
                t.column("iCalUID", .text)
                t.column("subject", .text).notNull().defaults(to: "")
                t.column("bodyPreview", .text)
                t.column("startAt", .datetime).notNull()
                t.column("endAt", .datetime).notNull()
                t.column("isAllDay", .boolean).notNull().defaults(to: false)
                t.column("organizerEmail", .text)
                t.column("organizerName", .text)
                t.column("rsvpStatus", .text).notNull().defaults(to: "none")
                t.column("isOnlineMeeting", .boolean).notNull().defaults(to: false)
                t.column("onlineMeetingProvider", .text)
                t.column("attendeeDomainsCSV", .text)
                t.column("location", .text)
                t.column("verifiedAttended", .boolean).notNull().defaults(to: false)
                t.column("customerID", .text)
                t.column("projectID", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(index: "idx_calendar_events_startAt", on: "calendar_events", columns: ["startAt"])
        }
        migrator.registerMigration("v5_claude_sessions") { db in
            try db.create(table: "claude_sessions") { t in
                t.primaryKey("id", .text)
                t.column("cwd", .text)
                t.column("transcriptPath", .text)
                t.column("gitRepoPath", .text)
                t.column("gitRemoteURL", .text)
                t.column("startedAt", .datetime).notNull()
                t.column("endedAt", .datetime)
                t.column("promptCount", .integer).notNull().defaults(to: 0)
                t.column("customerID", .text)
                t.column("projectID", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(index: "idx_claude_sessions_startedAt", on: "claude_sessions", columns: ["startedAt"])
        }
        migrator.registerMigration("v6_claude_session_activity") { db in
            try db.alter(table: "claude_sessions") { t in
                t.add(column: "lastActivityAt", .datetime)
                t.add(column: "activeSeconds", .double).notNull().defaults(to: 0)
            }
        }
        migrator.registerMigration("v7_sample_overrides") { db in
            try db.alter(table: "activity_samples") { t in
                t.add(column: "customerID", .text)
                t.add(column: "projectID", .text)
            }
        }
        migrator.registerMigration("v8_mic_sessions") { db in
            try db.create(table: "mic_sessions") { t in
                t.primaryKey("id", .text)
                t.column("startedAt", .datetime).notNull()
                t.column("endedAt", .datetime)
                t.column("voipAppsCSV", .text)
                t.column("participant", .text)
                t.column("customerID", .text)
                t.column("projectID", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(index: "idx_mic_sessions_startedAt", on: "mic_sessions", columns: ["startedAt"])
        }
        migrator.registerMigration("v9_hidden_signals") { db in
            try db.create(table: "hidden_signals") { t in
                t.primaryKey("id", .text)
                t.column("kind", .text).notNull()
                t.column("value", .text).notNull()
                t.column("hiddenAt", .datetime).notNull()
                t.uniqueKey(["kind", "value"])
            }
            try db.create(index: "idx_hidden_signals_kind", on: "hidden_signals", columns: ["kind"])
        }
        migrator.registerMigration("v10_claude_active_deltas") { db in
            try db.create(table: "claude_active_deltas") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("sessionID", .text).notNull()
                t.column("occurredAt", .datetime).notNull()
                t.column("gainedSeconds", .double).notNull()
            }
            try db.create(index: "idx_claude_active_deltas_occurredAt",
                          on: "claude_active_deltas", columns: ["occurredAt"])
            try db.create(index: "idx_claude_active_deltas_sessionID",
                          on: "claude_active_deltas", columns: ["sessionID"])
        }
        // Adds externalSource/externalID/externalSyncedAt for Command Center sync,
        // and rebuilds `customers` to drop the inline UNIQUE(name) constraint —
        // CC clients can legitimately share names with local customers, and a
        // declared UNIQUE in the table body cannot be dropped via ALTER TABLE.
        migrator.registerMigration("v11_external_source") { db in
            // ---- customers: rebuild to drop UNIQUE(name) + add external columns
            try db.create(table: "customers_new") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("color", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("externalSource", .text)
                t.column("externalID", .text)
                t.column("externalSyncedAt", .datetime)
            }
            try db.execute(sql: """
                INSERT INTO customers_new (id, name, color, createdAt)
                SELECT id, name, color, createdAt FROM customers
                """)
            try db.drop(table: "customers")
            try db.rename(table: "customers_new", to: "customers")
            try db.execute(sql: """
                CREATE UNIQUE INDEX idx_customers_external
                ON customers(externalSource, externalID)
                WHERE externalSource IS NOT NULL
                """)

            // ---- projects: nullable columns can be added in place
            try db.alter(table: "projects") { t in
                t.add(column: "externalSource", .text)
                t.add(column: "externalID", .text)
                t.add(column: "externalSyncedAt", .datetime)
                t.add(column: "engagementType", .text)
                t.add(column: "externalColor", .text)
            }
            try db.execute(sql: """
                CREATE UNIQUE INDEX idx_projects_external
                ON projects(externalSource, externalID)
                WHERE externalSource IS NOT NULL
                """)
        }
        // Series-aware meeting attribution. Drops the old auto-by-attendee-domain
        // path in favour of explicit per-event / per-series attribution + ignore.
        migrator.registerMigration("v12_meeting_series_and_ignore") { db in
            try db.alter(table: "calendar_events") { t in
                t.add(column: "eventType", .text)
                t.add(column: "seriesMasterID", .text)
                t.add(column: "isIgnored", .boolean).notNull().defaults(to: false)
            }
            try db.create(
                index: "idx_calendar_events_seriesMasterID",
                on: "calendar_events",
                columns: ["seriesMasterID"]
            )
            try db.create(table: "meeting_series_attributions") { t in
                t.primaryKey("seriesMasterID", .text)
                t.column("customerID", .text)
                t.column("projectID", .text)
                t.column("isIgnored", .boolean).notNull().defaults(to: false)
                t.column("updatedAt", .datetime).notNull()
            }
            // Remove rows from the discontinued .emailDomain rule kind.
            try db.execute(sql: "DELETE FROM rules WHERE kind = 'emailDomain'")
        }
        migrator.registerMigration("v13_mic_session_slack_channel") { db in
            try db.alter(table: "mic_sessions") { t in
                t.add(column: "slackChannel", .text)
            }
            // Backfill existing Slack mic sessions from the window titles we
            // already captured during them, so historical huddles can be
            // auto-attributed by a slackChannel rule right away.
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, startedAt, endedAt FROM mic_sessions
                WHERE voipAppsCSV LIKE '%slack%'
                """)
            for row in rows {
                let id: String = row["id"]
                let start: Date = row["startedAt"]
                let end: Date = row["endedAt"] ?? start
                let titles = try String.fetchAll(db, sql: """
                    SELECT windowTitle FROM activity_samples
                    WHERE appBundleID LIKE '%slack%' AND windowTitle IS NOT NULL
                      AND capturedAt >= ? AND capturedAt <= ?
                    """, arguments: [start, end])
                if let channel = MicSession.bestSlackChannel(fromTitles: titles) {
                    try db.execute(
                        sql: "UPDATE mic_sessions SET slackChannel = ? WHERE id = ?",
                        arguments: [channel, id])
                }
            }
        }
        migrator.registerMigration("v14_clear_misattributed_participants") { db in
            // `participant` is only ever inferred from Teams window titles, so a
            // participant on a session where Teams never held the mic is
            // cross-contamination from foreground Teams activity during a Slack
            // huddle (old, ungated inference). Clear those; the Slack channel
            // (if any) then surfaces as the row title instead.
            try db.execute(sql: """
                UPDATE mic_sessions
                SET participant = NULL
                WHERE participant IS NOT NULL
                  AND (voipAppsCSV IS NULL OR voipAppsCSV NOT LIKE '%teams%')
                """)
        }
        migrator.registerMigration("v15_recompute_slack_channel_huddle_only") { db in
            // v13 backfilled slackChannel by also falling back to the most-viewed
            // channel-navigation window, which mislabeled DM huddles (and other
            // non-channel mic activity) with whatever channel was glanced at —
            // e.g. a 1:1 huddle tagged "feed". Recompute every Slack session with
            // the stricter `bestSlackChannel` (Huddle:<channel> titles only),
            // nulling the ones that were never channel huddles.
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, startedAt, endedAt FROM mic_sessions
                WHERE voipAppsCSV LIKE '%slack%'
                """)
            for row in rows {
                let id: String = row["id"]
                let start: Date = row["startedAt"]
                let end: Date = row["endedAt"] ?? start
                let titles = try String.fetchAll(db, sql: """
                    SELECT windowTitle FROM activity_samples
                    WHERE appBundleID LIKE '%slack%' AND windowTitle IS NOT NULL
                      AND capturedAt >= ? AND capturedAt <= ?
                    """, arguments: [start, end])
                let channel = MicSession.bestSlackChannel(fromTitles: titles)
                try db.execute(
                    sql: "UPDATE mic_sessions SET slackChannel = ? WHERE id = ?",
                    arguments: [channel, id])
            }
        }
        migrator.registerMigration("v16_backfill_slack_dm_huddle_participant") { db in
            // Name 1:1 Slack huddles after the other person, from the captured
            // "Huddle: @Name" titles. Only pure-Slack sessions with no
            // participant and no channel huddle (slackChannel) — Teams sessions
            // keep their meeting subject, channel huddles keep their channel,
            // and v14 already cleared the old misattributed participants.
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, startedAt, endedAt FROM mic_sessions
                WHERE voipAppsCSV LIKE '%slack%' AND voipAppsCSV NOT LIKE '%teams%'
                  AND participant IS NULL AND slackChannel IS NULL
                """)
            for row in rows {
                let id: String = row["id"]
                let start: Date = row["startedAt"]
                let end: Date = row["endedAt"] ?? start
                let titles = try String.fetchAll(db, sql: """
                    SELECT windowTitle FROM activity_samples
                    WHERE appBundleID LIKE '%slack%' AND windowTitle IS NOT NULL
                      AND capturedAt >= ? AND capturedAt <= ?
                    """, arguments: [start, end])
                if let person = MicSession.bestSlackHuddlePerson(fromTitles: titles) {
                    try db.execute(
                        sql: "UPDATE mic_sessions SET participant = ? WHERE id = ?",
                        arguments: [person, id])
                }
            }
        }
        migrator.registerMigration("v17_backfill_worktree_remotes") { db in
            // gitOriginURL used to fail on git worktrees (`.git` is a file), so
            // worktree work captured a repo path but no remote and couldn't be
            // attributed by gitRepoSlug rules. Now that the resolver follows the
            // worktree → commondir → config chain, recompute the remote for rows
            // that have a repo path, no remote, and whose worktree still exists
            // on disk. Recovers the lost (often large) chunks of attributed time.
            let sessions = try Row.fetchAll(db, sql: """
                SELECT id, gitRepoPath FROM claude_sessions
                WHERE gitRepoPath IS NOT NULL AND gitRemoteURL IS NULL
                """)
            for row in sessions {
                let id: String = row["id"]
                let repoPath: String = row["gitRepoPath"]
                if let url = Probes.gitOriginURL(repoRoot: repoPath) {
                    try db.execute(
                        sql: "UPDATE claude_sessions SET gitRemoteURL = ? WHERE id = ?",
                        arguments: [url, id])
                }
            }
            // Samples share repo paths heavily — resolve each distinct path once.
            let paths = try String.fetchAll(db, sql: """
                SELECT DISTINCT gitRepoPath FROM activity_samples
                WHERE gitRepoPath IS NOT NULL AND gitRemoteURL IS NULL
                """)
            for repoPath in paths {
                if let url = Probes.gitOriginURL(repoRoot: repoPath) {
                    try db.execute(
                        sql: "UPDATE activity_samples SET gitRemoteURL = ? WHERE gitRepoPath = ? AND gitRemoteURL IS NULL",
                        arguments: [url, repoPath])
                }
            }
        }

        migrator.registerMigration("v18_rule_validity_window") { db in
            // Temporary attribution: a rule can be bounded to a time window so
            // "this week portal.azure.com was customer X" auto-attributes the
            // rest of that period without permanently mapping the signal.
            // Both nil = a permanent rule (the default).
            try db.alter(table: "rules") { t in
                t.add(column: "validFrom", .datetime)
                t.add(column: "validTo", .datetime)
            }
        }

        migrator.registerMigration("v19_strip_channel_hash_prefix") { db in
            // Slack's window titles include a literal "#" for *private*
            // channel huddles (public ones are bare), so private-channel
            // sessions stored "#channel" while everything else stored
            // "channel" — rendering as "##channel" in the UI and splitting
            // rule matching across two formats. parseSlackChannel now strips
            // the "#"; normalize the rows and slackChannel rule patterns it
            // already produced.
            try db.execute(sql: """
                UPDATE mic_sessions SET slackChannel = substr(slackChannel, 2)
                WHERE slackChannel LIKE '#%'
                """)
            try db.execute(sql: """
                UPDATE rules SET pattern = substr(pattern, 2)
                WHERE kind = 'slackChannel' AND pattern LIKE '#%'
                """)
        }

        migrator.registerMigration("v20_mic_session_ignore") { db in
            // Standalone calls/huddles can be ignored like calendar events:
            // hidden from Review, never counted in the weekly report.
            try db.alter(table: "mic_sessions") { t in
                t.add(column: "isIgnored", .boolean).notNull().defaults(to: false)
            }
        }
        migrator.registerMigration("v21_backfill_new_format_slack_huddles") { db in
            // Slack stopped prefixing huddle windows with "Huddle:" in Aug 2026
            // (now plain `<name> - <workspace> - Slack`), so every huddle since
            // landed with no channel and no participant — unlabeled in the Calls
            // tab and un-auto-attributable by slackChannel rules. Re-parse those
            // sessions with the format-agnostic parser. Only rows that got
            // nothing are touched; correctly-labeled history is left alone.
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, startedAt, endedAt FROM mic_sessions
                WHERE voipAppsCSV LIKE '%slack%' AND voipAppsCSV NOT LIKE '%teams%'
                  AND participant IS NULL AND slackChannel IS NULL
                """)
            for row in rows {
                let id: String = row["id"]
                let start: Date = row["startedAt"]
                let end: Date = row["endedAt"] ?? start
                let titles = try String.fetchAll(db, sql: """
                    SELECT windowTitle FROM activity_samples
                    WHERE appBundleID LIKE '%slack%' AND windowTitle IS NOT NULL
                      AND capturedAt >= ? AND capturedAt <= ?
                    """, arguments: [start, end])
                if let channel = MicSession.bestSlackChannel(fromTitles: titles) {
                    try db.execute(
                        sql: "UPDATE mic_sessions SET slackChannel = ? WHERE id = ?",
                        arguments: [channel, id])
                } else if let person = MicSession.bestSlackHuddlePerson(fromTitles: titles) {
                    try db.execute(
                        sql: "UPDATE mic_sessions SET participant = ? WHERE id = ?",
                        arguments: [person, id])
                }
            }
        }

        migrator.registerMigration("v22_coding_agent_provider") { db in
            try db.alter(table: "claude_sessions") { t in
                t.add(column: "provider", .text).notNull().defaults(to: "claude")
            }
        }

        migrator.registerMigration("v23_reported_weeks") { db in
            try db.create(table: "reported_weeks") { t in
                t.column("weekStart", .datetime).primaryKey()
                t.column("reportedAt", .datetime).notNull()
                t.column("totalHours", .double).notNull()
            }
        }

        // Which Claude Code session was in front, copied from Claude desktop's
        // own log before it rotates away, and the agent session each sample
        // belongs to (Claude via that history, Codex via its window title).
        migrator.registerMigration("v24_agent_focus") { db in
            try db.create(table: "claude_focus_events") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("occurredAt", .datetime).notNull().indexed()
                t.column("seq", .integer).notNull()
                t.column("kind", .text).notNull()
                t.column("localSessionID", .text)
                t.column("cliSessionID", .text)
                t.uniqueKey(["occurredAt", "seq"])
            }
            try db.alter(table: "activity_samples") { t in
                t.add(column: "agentSessionID", .text)
            }
        }

        // Which meeting the user was in when two they accepted overlap.
        migrator.registerMigration("v25_meeting_overlap_choices") { db in
            try db.create(table: "meeting_overlap_choices") { t in
                t.column("eventID", .text).notNull()
                t.column("otherEventID", .text).notNull()
                t.column("winnerEventID", .text)
                t.primaryKey(["eventID", "otherEventID"])
            }
        }

        // Cells: the person's chats with their Command Center links, their own
        // calls with when they joined and left, and the chat open on each sample.
        migrator.registerMigration("v26_cells") { db in
            try db.create(table: "cells_chats") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("externalOf", .text)
                t.column("ccCustomerID", .text)
                t.column("ccProjectID", .text)
                t.column("ccProjectName", .text)
                t.column("syncedAt", .datetime).notNull()
            }
            try db.create(table: "cells_calls") { t in
                t.primaryKey("id", .text)
                t.column("chatID", .text).notNull()
                t.column("startedAt", .datetime).notNull().indexed()
                t.column("endedAt", .datetime)
                t.column("isLive", .boolean).notNull().defaults(to: false)
                t.column("staysJSON", .text).notNull().defaults(to: "[]")
                t.column("customerID", .text)
                t.column("projectID", .text)
                t.column("isIgnored", .boolean).notNull().defaults(to: false)
                t.column("syncedAt", .datetime).notNull()
                t.column("ccCustomerID", .text)
                t.column("ccProjectID", .text)
            }
            try db.alter(table: "activity_samples") { t in
                t.add(column: "cellsChatID", .text)
            }
        }

        try migrator.migrate(dbQueue)
    }

    // MARK: - Cells

    /// Stores chats as Cells shows them now. Chats no longer listed stay
    /// with their last known link, so earlier time in them keeps its customer.
    func upsertCellsChats(_ chats: [CellsChat]) throws {
        try dbQueue.write { db in
            for chat in chats { try chat.upsert(db) }
        }
    }

    func allCellsChats() throws -> [CellsChat] {
        try dbQueue.read { db in try CellsChat.fetchAll(db) }
    }

    /// Stores calls as Cells reports them, keeping each one's pin and ignore.
    func upsertCellsCalls(_ calls: [CellsCall]) throws {
        guard !calls.isEmpty else { return }
        try dbQueue.write { db in
            for c in calls {
                try db.execute(sql: """
                    INSERT INTO cells_calls (id, chatID, startedAt, endedAt, isLive, staysJSON, syncedAt, ccCustomerID, ccProjectID)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET chatID = excluded.chatID, startedAt = excluded.startedAt,
                        endedAt = excluded.endedAt, isLive = excluded.isLive, staysJSON = excluded.staysJSON,
                        syncedAt = excluded.syncedAt,
                        ccCustomerID = coalesce(cells_calls.ccCustomerID, excluded.ccCustomerID),
                        ccProjectID = coalesce(cells_calls.ccProjectID, excluded.ccProjectID)
                    """, arguments: [c.id, c.chatID, c.startedAt, c.endedAt, c.isLive, c.staysJSON, c.syncedAt,
                                     c.ccCustomerID, c.ccProjectID])
            }
        }
    }

    /// Ends calls stored as live that a complete history scan back to
    /// `startedSince` no longer lists, at the last time they were seen.
    func closeCellsCalls(startedSince: Date, notIn ids: Set<String>) throws {
        try dbQueue.write { db in
            let live = try CellsCall.fetchAll(db, sql: "SELECT * FROM cells_calls WHERE isLive = 1 AND startedAt >= ?",
                                              arguments: [startedSince])
            for call in live where !ids.contains(call.id) {
                try db.execute(sql: "UPDATE cells_calls SET isLive = 0, endedAt = coalesce(endedAt, syncedAt) WHERE id = ?",
                               arguments: [call.id])
            }
        }
    }

    func latestCellsCallStart() throws -> Date? {
        try dbQueue.read { db in
            try Date.fetchOne(db, sql: "SELECT max(startedAt) FROM cells_calls")
        }
    }

    /// Calls that overlap `interval` (a live call has no end yet).
    func cellsCalls(in interval: DateInterval) throws -> [CellsCall] {
        try dbQueue.read { db in
            try CellsCall.fetchAll(db, sql: """
                SELECT * FROM cells_calls
                WHERE startedAt < ? AND (endedAt IS NULL OR endedAt > ?)
                ORDER BY startedAt
                """, arguments: [interval.end, interval.start])
        }
    }

    func setCellsCallAttribution(id: String, customerID: String?, projectID: String?) throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE cells_calls SET customerID = ?, projectID = ? WHERE id = ?",
                           arguments: [customerID, projectID, id])
        }
    }

    func setCellsCallIgnored(id: String, isIgnored: Bool) throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE cells_calls SET isIgnored = ? WHERE id = ?", arguments: [isIgnored, id])
        }
    }

    // MARK: - Double bookings

    func meetingOverlapChoices() throws -> [MeetingOverlapChoice] {
        try dbQueue.read { db in try MeetingOverlapChoice.fetchAll(db) }
    }

    /// Records which meeting the user was in (nil: both), or with
    /// `clear` forgets the answer so the overlap is open again.
    func setMeetingOverlapChoice(_ choice: MeetingOverlapChoice, clear: Bool = false) throws {
        try dbQueue.write { db in
            if clear {
                _ = try MeetingOverlapChoice.deleteOne(db, key: ["eventID": choice.eventID, "otherEventID": choice.otherEventID])
            } else {
                try choice.upsert(db)
            }
        }
    }

    // MARK: - Agent focus

    /// Stores focus lines; lines already stored (same second and order) are skipped.
    func insertClaudeFocusEvents(_ events: [ClaudeFocusEvent]) throws {
        guard !events.isEmpty else { return }
        try dbQueue.write { db in
            for e in events {
                try db.execute(sql: """
                    INSERT INTO claude_focus_events (occurredAt, seq, kind, localSessionID, cliSessionID)
                    VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT(occurredAt, seq) DO UPDATE SET
                        cliSessionID = coalesce(claude_focus_events.cliSessionID, excluded.cliSessionID)
                    """, arguments: [e.occurredAt, e.seq, e.kind.rawValue, e.localSessionID, e.cliSessionID])
            }
        }
    }

    func allClaudeFocusEvents() throws -> [ClaudeFocusEvent] {
        try dbQueue.read { db in
            try ClaudeFocusEvent.fetchAll(db, sql: """
                SELECT occurredAt, seq, kind, localSessionID, cliSessionID
                FROM claude_focus_events ORDER BY occurredAt, seq
                """)
        }
    }

    func latestClaudeFocusEvent() throws -> ClaudeFocusEvent? {
        try dbQueue.read { db in
            try ClaudeFocusEvent.fetchOne(db, sql: """
                SELECT occurredAt, seq, kind, localSessionID, cliSessionID
                FROM claude_focus_events ORDER BY occurredAt DESC, seq DESC LIMIT 1
                """)
        }
    }

    /// Active samples of one app that have no agent session yet.
    func samplesWithoutAgentSession(bundleID: String, since: Date?) throws -> [ActivitySample] {
        try dbQueue.read { db in
            var request = ActivitySample
                .filter(ActivitySample.Columns.appBundleID == bundleID
                        && ActivitySample.Columns.isIdle == false
                        && ActivitySample.Columns.agentSessionID == nil)
            if let since { request = request.filter(ActivitySample.Columns.capturedAt >= since) }
            return try request.fetchAll(db)
        }
    }

    func setAgentSessions(_ updates: [(sampleID: Int64, sessionID: String)]) throws {
        guard !updates.isEmpty else { return }
        try dbQueue.write { db in
            for u in updates {
                try db.execute(sql: "UPDATE activity_samples SET agentSessionID = ? WHERE id = ? AND agentSessionID IS NULL",
                               arguments: [u.sessionID, u.sampleID])
            }
        }
    }

    /// Every agent session, by id, for attributing samples through their session.
    func sessionsByID(_ ids: Set<String>) throws -> [String: ClaudeSession] {
        guard !ids.isEmpty else { return [:] }
        return try dbQueue.read { db in
            let rows = try ClaudeSession.filter(ids.contains(ClaudeSession.Columns.id)).fetchAll(db)
            return Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        }
    }

    func insert(_ sample: ActivitySample) throws -> ActivitySample {
        try dbQueue.write { db in
            var s = sample
            try s.insert(db)
            return s
        }
    }

    func recentSamples(limit: Int = 200) throws -> [ActivitySample] {
        try dbQueue.read { db in
            try ActivitySample
                .order(ActivitySample.Columns.capturedAt.desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    func sampleCount() throws -> Int {
        try dbQueue.read { db in
            try ActivitySample.fetchCount(db)
        }
    }

    /// Sets the manual attribution override on a range of sample IDs.
    /// Pass nil to clear.
    func setSampleAttribution(sampleIDs: [Int64], customerID: String?, projectID: String?) throws {
        guard !sampleIDs.isEmpty else { return }
        _ = try dbQueue.write { db in
            try ActivitySample
                .filter(sampleIDs.contains(ActivitySample.Columns.id))
                .updateAll(db,
                           ActivitySample.Columns.customerID.set(to: customerID),
                           ActivitySample.Columns.projectID.set(to: projectID))
        }
    }

    func setCalendarEventAttribution(eventID: String, customerID: String?, projectID: String?) throws {
        try setCalendarEventAttribution(eventIDs: [eventID], customerID: customerID, projectID: projectID)
    }

    func setCalendarEventAttribution(eventIDs: [String], customerID: String?, projectID: String?) throws {
        _ = try dbQueue.write { db in
            try CalendarEvent
                .filter(eventIDs.contains(CalendarEvent.Columns.id))
                .updateAll(db,
                           CalendarEvent.Columns.customerID.set(to: customerID),
                           CalendarEvent.Columns.projectID.set(to: projectID))
        }
    }

    func setClaudeSessionAttribution(sessionID: String, customerID: String?, projectID: String?) throws {
        try setClaudeSessionAttribution(sessionIDs: [sessionID], customerID: customerID, projectID: projectID)
    }

    /// Several sessions at once (an agenda group), in one transaction.
    func setClaudeSessionAttribution(sessionIDs: [String], customerID: String?, projectID: String?) throws {
        _ = try dbQueue.write { db in
            try ClaudeSession
                .filter(sessionIDs.contains(ClaudeSession.Columns.id))
                .updateAll(db,
                           ClaudeSession.Columns.customerID.set(to: customerID),
                           ClaudeSession.Columns.projectID.set(to: projectID))
        }
    }

    func samples(in interval: DateInterval) throws -> [ActivitySample] {
        try dbQueue.read { db in
            try ActivitySample
                .filter(ActivitySample.Columns.capturedAt >= interval.start
                        && ActivitySample.Columns.capturedAt < interval.end)
                .order(ActivitySample.Columns.capturedAt.asc)
                .fetchAll(db)
        }
    }

    // MARK: - Customers

    /// Active customers (locals + non-archived externals). Use this in pickers.
    func allCustomers() throws -> [Customer] {
        try dbQueue.read { db in
            try Customer
                .filter(Customer.Columns.externalSource == nil
                        || Customer.Columns.externalSource == ExternalSource.commandCenter.rawValue)
                .order(Customer.Columns.name.asc)
                .fetchAll(db)
        }
    }

    /// Every customer row regardless of archive status. Use for reporting,
    /// where historical attributions to a now-archived customer must still resolve.
    func allCustomersIncludingArchived() throws -> [Customer] {
        try dbQueue.read { db in
            try Customer.order(Customer.Columns.name.asc).fetchAll(db)
        }
    }

    func upsert(_ customer: Customer) throws {
        try dbQueue.write { db in
            var c = customer
            try c.upsert(db)
        }
    }

    func deleteCustomer(id: String) throws {
        _ = try dbQueue.write { db in
            try Customer.deleteOne(db, key: id)
        }
    }

    func customer(externalSource: ExternalSource, externalID: String) throws -> Customer? {
        let sources = externalSource == .commandCenter ? [externalSource.rawValue, ExternalSource.commandCenterArchived.rawValue] : [externalSource.rawValue]
        return try dbQueue.read { db in
            // Earlier syncs could create a fresh active row beside an archived
            // one for the same external ID. Prefer the active row so the sync
            // never resurrects the archived twin next to it.
            let rows = try Customer
                .filter(sources.contains(Customer.Columns.externalSource)
                        && Customer.Columns.externalID == externalID)
                .fetchAll(db)
            return rows.first { $0.externalSource == externalSource.rawValue } ?? rows.first
        }
    }

    /// Customers that came from `source` and are not in `keepingExternalIDs` get
    /// flipped to the archived flavor. Returns the count archived.
    @discardableResult
    func archiveMissingCustomers(source: ExternalSource, keepingExternalIDs: Set<String>) throws -> Int {
        try dbQueue.write { db in
            try Customer
                .filter(Customer.Columns.externalSource == source.rawValue
                        && !keepingExternalIDs.contains(Customer.Columns.externalID))
                .updateAll(db, Customer.Columns.externalSource.set(to: ExternalSource.commandCenterArchived.rawValue))
        }
    }

    // MARK: - Rules

    // MARK: - Reported weeks

    func reportedWeek(start: Date) throws -> ReportedWeek? {
        try dbQueue.read { db in try ReportedWeek.fetchOne(db, key: ["weekStart": start]) }
    }

    func markReported(weekStart: Date, totalHours: Double) throws {
        try dbQueue.write { db in
            try ReportedWeek(weekStart: weekStart, reportedAt: Date(), totalHours: totalHours).save(db)
        }
    }

    func clearReported(weekStart: Date) throws {
        try dbQueue.write { db in _ = try ReportedWeek.deleteOne(db, key: ["weekStart": weekStart]) }
    }

    /// Rules of the kinds this version knows. Rows of retired kinds
    /// (`Rule.Kind.retiredRawValues`) stay stored but are never decoded.
    func allRules() throws -> [Rule] {
        try dbQueue.read { db in
            try Rule.filter(Rule.Kind.activeRawValues.contains(Rule.Columns.kind))
                .order(Rule.Columns.priority.desc).fetchAll(db)
        }
    }

    func rules(forCustomer customerID: String) throws -> [Rule] {
        try dbQueue.read { db in
            try Rule
                .filter(Rule.Columns.customerID == customerID
                        && Rule.Kind.activeRawValues.contains(Rule.Columns.kind))
                .order(Rule.Columns.priority.desc, Rule.Columns.kind.asc)
                .fetchAll(db)
        }
    }

    func upsert(_ rule: Rule) throws {
        try dbQueue.write { db in
            var r = rule
            try r.upsert(db)
        }
    }

    func deleteRule(id: String) throws {
        _ = try dbQueue.write { db in
            try Rule.deleteOne(db, key: id)
        }
    }

    /// Upsert a rule, replacing only an existing rule with the SAME signal AND
    /// the SAME validity window. This lets layered rules for one signal coexist
    /// — e.g. a permanent "always" rule, a "this week" override, and a "today"
    /// override — so creating one scoped rule never destroys the others. The
    /// matcher then picks the most precise applicable rule per timestamp.
    /// Make-permanent in one transaction: the bounded rules go and the
    /// permanent one lands together, or neither does.
    func replaceRules(deleting ids: [String], with rule: Rule) throws {
        try dbQueue.write { db in
            _ = try Rule.filter(ids.contains(Rule.Columns.id)).deleteAll(db)
            try upsertReplacingWindow(rule, in: db)
        }
    }

    func upsertReplacingWindow(_ rule: Rule) throws {
        try dbQueue.write { db in
            try upsertReplacingWindow(rule, in: db)
        }
    }

    private func upsertReplacingWindow(_ rule: Rule, in db: Database) throws {
        let sameWindow = try Rule
            .filter(Rule.Columns.kind == rule.kind.rawValue
                    && Rule.Columns.pattern == rule.pattern)
            .fetchAll(db)
            .filter { $0.validFrom == rule.validFrom && $0.validTo == rule.validTo }
        for existing in sameWindow {
            _ = try Rule.deleteOne(db, key: existing.id)
        }
        var r = rule
        try r.upsert(db)
    }

    // MARK: - Projects

    /// Active projects only. Includes locals + non-archived externals.
    func allProjects() throws -> [Project] {
        try dbQueue.read { db in
            try Project
                .filter(Project.Columns.externalSource == nil
                        || Project.Columns.externalSource == ExternalSource.commandCenter.rawValue)
                .order(Project.Columns.name.asc)
                .fetchAll(db)
        }
    }

    func allProjectsIncludingArchived() throws -> [Project] {
        try dbQueue.read { db in
            try Project.order(Project.Columns.name.asc).fetchAll(db)
        }
    }

    func projects(forCustomer customerID: String) throws -> [Project] {
        try dbQueue.read { db in
            try Project
                .filter(Project.Columns.customerID == customerID
                        && (Project.Columns.externalSource == nil
                            || Project.Columns.externalSource == ExternalSource.commandCenter.rawValue))
                .order(Project.Columns.name.asc)
                .fetchAll(db)
        }
    }

    func upsert(_ project: Project) throws {
        try dbQueue.write { db in
            var p = project
            try p.upsert(db)
        }
    }

    func deleteProject(id: String) throws {
        _ = try dbQueue.write { db in
            try Project.deleteOne(db, key: id)
        }
    }

    func project(externalSource: ExternalSource, externalID: String) throws -> Project? {
        let sources = externalSource == .commandCenter ? [externalSource.rawValue, ExternalSource.commandCenterArchived.rawValue] : [externalSource.rawValue]
        return try dbQueue.read { db in
            // See `customer(externalSource:externalID:)`: prefer an active row
            // over an archived twin left behind by an earlier sync.
            let rows = try Project
                .filter(sources.contains(Project.Columns.externalSource)
                        && Project.Columns.externalID == externalID)
                .fetchAll(db)
            return rows.first { $0.externalSource == externalSource.rawValue } ?? rows.first
        }
    }

    @discardableResult
    func archiveMissingProjects(source: ExternalSource, keepingExternalIDs: Set<String>) throws -> Int {
        try dbQueue.write { db in
            try Project
                .filter(Project.Columns.externalSource == source.rawValue
                        && !keepingExternalIDs.contains(Project.Columns.externalID))
                .updateAll(db, Project.Columns.externalSource.set(to: ExternalSource.commandCenterArchived.rawValue))
        }
    }

    /// Tables whose `customerID` / `projectID` hold a local customer or project id.
    private static let customerReferenceTables = [
        "activity_samples", "calendar_events", "cells_calls", "claude_sessions",
        "meeting_series_attributions", "mic_sessions", "projects", "rules",
    ]
    private static let projectReferenceTables = customerReferenceTables.filter { $0 != "projects" }

    /// Earlier syncs could leave an archived Command Center row beside an active
    /// one for the same external id. Archiving the active one then hit the unique
    /// index on (externalSource, externalID), and every sync failed from then on.
    /// This folds each archived twin into its active row: everything that pointed
    /// at the twin now points at the active row, and the twin is deleted. A
    /// project's references also take its customer, so they stay consistent.
    /// Returns the number of twins merged.
    @discardableResult
    func mergeCommandCenterTwins() throws -> Int {
        try dbQueue.write { db in
            let arguments: StatementArguments = [
                ExternalSource.commandCenter.rawValue, ExternalSource.commandCenterArchived.rawValue,
            ]
            var merged = 0
            // Customers first, so a project moved here lands under the customer that stays.
            let customerTwins = try Row.fetchAll(db, sql: """
                SELECT twin.id AS twin, kept.id AS kept FROM customers twin
                JOIN customers kept ON kept.externalID = twin.externalID AND kept.externalSource = ?
                WHERE twin.externalSource = ?
                """, arguments: arguments)
            for row in customerTwins {
                let twin: String = row["twin"], kept: String = row["kept"]
                for table in Self.customerReferenceTables {
                    try db.execute(sql: "UPDATE \(table) SET customerID = ? WHERE customerID = ?",
                                   arguments: [kept, twin])
                }
                try db.execute(sql: "DELETE FROM customers WHERE id = ?", arguments: [twin])
                merged += 1
            }
            let projectTwins = try Row.fetchAll(db, sql: """
                SELECT twin.id AS twin, kept.id AS kept, kept.customerID AS customer FROM projects twin
                JOIN projects kept ON kept.externalID = twin.externalID AND kept.externalSource = ?
                WHERE twin.externalSource = ?
                """, arguments: arguments)
            for row in projectTwins {
                let twin: String = row["twin"], kept: String = row["kept"], customer: String = row["customer"]
                for table in Self.projectReferenceTables {
                    try db.execute(sql: "UPDATE \(table) SET projectID = ?, customerID = ? WHERE projectID = ?",
                                   arguments: [kept, customer, twin])
                }
                try db.execute(sql: "DELETE FROM projects WHERE id = ?", arguments: [twin])
                merged += 1
            }
            return merged
        }
    }

    func externalCustomerCount(source: ExternalSource) throws -> Int {
        try dbQueue.read { db in
            try Customer
                .filter(Customer.Columns.externalSource == source.rawValue)
                .fetchCount(db)
        }
    }

    func externalProjectCount(source: ExternalSource) throws -> Int {
        try dbQueue.read { db in
            try Project
                .filter(Project.Columns.externalSource == source.rawValue)
                .fetchCount(db)
        }
    }

    // MARK: - Hidden signals

    func allHiddenSignals() throws -> [HiddenSignal] {
        try dbQueue.read { db in
            try HiddenSignal.order(HiddenSignal.Columns.hiddenAt.desc).fetchAll(db)
        }
    }

    /// What a rule pattern matches in the recent past — the preview shown while
    /// editing a rule. Samples are grouped by their signal column first so the
    /// glob runs once per distinct value, not once per sample.
    struct RuleMatchCount: Equatable {
        var sampleSeconds: Double = 0
        var isEmpty: Bool { sampleSeconds == 0 }
    }

    func ruleMatchCount(kind: Rule.Kind, pattern: String, since: Date,
                        sampleIntervalSeconds: Int) throws -> RuleMatchCount {
        try dbQueue.read { db in
            var out = RuleMatchCount()
            let secs = Double(sampleIntervalSeconds)
            let base = ActivitySample.Columns.capturedAt >= since && ActivitySample.Columns.isIdle == false
            func tally(_ column: Column, where extra: SQLExpression? = nil, value: (String) -> String?) throws {
                var request = ActivitySample.filter(base && column != nil)
                if let extra { request = request.filter(extra) }
                let rows = try request.select(column, count(Column("id")), as: Row.self).group(column).fetchAll(db)
                for row in rows {
                    guard let raw: String = row[0], let n: Int = row[1], let v = value(raw),
                          RuleMatcher.matches(kind: kind, pattern: pattern, value: v) else { continue }
                    out.sampleSeconds += Double(n) * secs
                }
            }
            switch kind {
            case .gitRepoSlug:   try tally(Column("gitRemoteURL")) { RuleMatcher.gitSlug(fromRemote: $0) }
            case .gitRemoteHost: try tally(Column("gitRemoteURL")) { RuleMatcher.gitHost(fromRemote: $0) }
            case .urlHost:       try tally(Column("chromeHost")) { $0 }
            case .urlPath:       try tally(Column("chromeURL")) { RuleMatcher.normalizedURL($0) }
            case .appBundleID:   try tally(Column("appBundleID")) { $0 }
            }
            return out
        }
    }

    /// Ignore a repo, app, browser host or URL path. No-op if already hidden.
    func hideSignal(kind: HiddenSignal.Kind, value: String) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try dbQueue.write { db in
            let existing = try HiddenSignal
                .filter(HiddenSignal.Columns.kind == kind.rawValue)
                .fetchAll(db)
            if existing.contains(where: { $0.matches(kind: kind, value: trimmed) }) { return }
            var record = HiddenSignal(
                id: UUID().uuidString,
                kind: kind,
                value: trimmed,
                hiddenAt: Date()
            )
            try record.insert(db)
        }
    }

    func unhide(id: String) throws {
        _ = try dbQueue.write { db in
            try HiddenSignal.deleteOne(db, key: id)
        }
    }

    // MARK: - Calendar events

    func upsertEvents(_ events: [CalendarEvent]) throws {
        try dbQueue.write { db in
            for event in events {
                var e = event
                try e.upsert(db)
            }
        }
    }

    func calendarEvents(ids: [String]) throws -> [CalendarEvent] {
        try dbQueue.read { db in
            try CalendarEvent
                .filter(ids.contains(CalendarEvent.Columns.id))
                .fetchAll(db)
        }
    }

    func calendarEvents(in interval: DateInterval, includeFiltered: Bool = false) throws -> [CalendarEvent] {
        try dbQueue.read { db in
            try CalendarEvent
                .filter(CalendarEvent.Columns.endAt > interval.start
                        && CalendarEvent.Columns.startAt < interval.end)
                .order(CalendarEvent.Columns.startAt.asc)
                .fetchAll(db)
                .filter { includeFiltered || AppSettings.meetingRSVPFilter.includes($0.rsvpStatus) }
        }
    }

    /// Rows visible under the current RSVP filter. Excluded RSVP states stay
    /// stored (so their assignments survive filter changes) but are hidden.
    private func visibleCalendarEvents() -> QueryInterfaceRequest<CalendarEvent> {
        guard let statuses = AppSettings.meetingRSVPFilter.includedStatuses else {
            return CalendarEvent.all()
        }
        return CalendarEvent.filter(statuses.contains(CalendarEvent.Columns.rsvpStatus))
    }

    func recentCalendarEvents(limit: Int = 50) throws -> [CalendarEvent] {
        try dbQueue.read { db in
            try visibleCalendarEvents()
                .order(CalendarEvent.Columns.startAt.desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    /// Counts the meetings visible under the current RSVP filter, matching
    /// `recentCalendarEvents`.
    func calendarEventCount() throws -> Int {
        try dbQueue.read { db in
            try visibleCalendarEvents().fetchCount(db)
        }
    }

    // MARK: - Claude sessions

    func upsertSession(_ session: ClaudeSession) throws {
        try dbQueue.write { db in
            var s = session
            try s.upsert(db)
        }
    }

    /// Inserts `session` unless a row with its id exists; never replaces one.
    func insertSessionIfAbsent(_ session: ClaudeSession) throws {
        try dbQueue.write { db in
            var s = session
            try s.insert(db, onConflict: .ignore)
        }
    }

    func allSessions() throws -> [ClaudeSession] {
        try dbQueue.read { db in try ClaudeSession.fetchAll(db) }
    }

    func session(id: String) throws -> ClaudeSession? {
        try dbQueue.read { db in
            try ClaudeSession.fetchOne(db, key: id)
        }
    }

    func recentSessions(limit: Int = 50) throws -> [ClaudeSession] {
        try dbQueue.read { db in
            try ClaudeSession
                .order(ClaudeSession.Columns.startedAt.desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    func sessionCount() throws -> Int {
        try dbQueue.read { db in
            try ClaudeSession.fetchCount(db)
        }
    }

    func sessions(in interval: DateInterval) throws -> [ClaudeSession] {
        try dbQueue.read { db in
            try ClaudeSession
                .filter(ClaudeSession.Columns.startedAt < interval.end
                        && (ClaudeSession.Columns.endedAt == nil
                            || ClaudeSession.Columns.endedAt > interval.start))
                .order(ClaudeSession.Columns.startedAt.asc)
                .fetchAll(db)
        }
    }

    func openSessions() throws -> [ClaudeSession] {
        try dbQueue.read { db in
            try ClaudeSession
                .filter(ClaudeSession.Columns.endedAt == nil)
                .fetchAll(db)
        }
    }

    struct ClaudeActiveDelta: Codable, FetchableRecord {
        var sessionID: String
        var occurredAt: Date
        var gainedSeconds: Double
    }

    func insertClaudeActiveDelta(sessionID: String, occurredAt: Date, gainedSeconds: Double) throws {
        try dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO claude_active_deltas (sessionID, occurredAt, gainedSeconds)
                VALUES (?, ?, ?)
                """, arguments: [sessionID, occurredAt, gainedSeconds])
        }
    }

    /// All activity slices for sessions overlapping this period. Consumers
    /// clip the slices to their display/report interval. Keeping out-of-period
    /// deltas distinguishes a quiet modern session from a legacy session with
    /// no deltas, and retains slices that straddle a day/week boundary.
    func claudeActiveDeltas(in interval: DateInterval) throws -> [ClaudeActiveDelta] {
        try dbQueue.read { db in
            try ClaudeActiveDelta.fetchAll(db, sql: """
                SELECT d.sessionID, d.occurredAt, d.gainedSeconds
                FROM claude_active_deltas d JOIN claude_sessions s ON s.id = d.sessionID
                WHERE s.startedAt < ? AND (s.endedAt IS NULL OR s.endedAt > ?)
                ORDER BY d.occurredAt
                """, arguments: [interval.end, interval.start])
        }
    }

    /// Agent activity clipped to the requested period. Delta-backed sessions
    /// use actual activity slices; legacy sessions retain the report's fallback
    /// of placing their amortized activity at the session start.
    func sessionActiveSeconds(in interval: DateInterval, idleThresholdSeconds: TimeInterval) throws -> [String: Double] {
        let sessions = try self.sessions(in: interval)
        guard !sessions.isEmpty else { return [:] }
        let deltas = try claudeActiveDeltas(in: interval)
        let bySession = Dictionary(grouping: deltas, by: \.sessionID)
        var seconds: [String: Double] = [:]
        for session in sessions {
            if let activity = bySession[session.id] {
                seconds[session.id] = activity.reduce(0.0) { total, delta in
                    let start = max(interval.start, delta.occurredAt.addingTimeInterval(-max(0, delta.gainedSeconds)))
                    let end = min(interval.end, delta.occurredAt)
                    return total + max(0, end.timeIntervalSince(start))
                }
            } else {
                let end = session.startedAt.addingTimeInterval(session.amortizedActiveSeconds(idleThresholdSeconds: idleThresholdSeconds))
                seconds[session.id] = max(0, min(end, interval.end).timeIntervalSince(max(session.startedAt, interval.start)))
            }
        }
        return seconds
    }

    /// Per-repository agent activity within the requested period.
    func sessionRepoAggregates(in interval: DateInterval, idleThresholdSeconds: TimeInterval) throws -> [SignalAggregate] {
        let seconds = try sessionActiveSeconds(in: interval, idleThresholdSeconds: idleThresholdSeconds)
        var totals: [String: Double] = [:]
        for session in try self.sessions(in: interval) {
            guard let url = session.gitRemoteURL,
                  let slug = RuleMatcher.gitSlug(fromRemote: url),
                  let active = seconds[session.id], active > 0 else { continue }
            totals[slug, default: 0] += active
        }
        return totals.map { SignalAggregate(kind: .gitRepoSlug, value: $0.key, totalSeconds: $0.value) }
    }

    func deleteCalendarEvent(id: String) throws {
        _ = try dbQueue.write { db in
            try CalendarEvent.deleteOne(db, key: id)
        }
    }

    // MARK: - Meeting attribution

    func setCalendarEventIgnored(eventID: String, isIgnored: Bool) throws {
        _ = try dbQueue.write { db in
            try CalendarEvent
                .filter(CalendarEvent.Columns.id == eventID)
                .updateAll(db, CalendarEvent.Columns.isIgnored.set(to: isIgnored))
        }
    }

    func allMeetingSeriesAttributions() throws -> [MeetingSeriesAttribution] {
        try dbQueue.read { db in
            try MeetingSeriesAttribution.fetchAll(db)
        }
    }

    func meetingSeriesAttribution(seriesID: String) throws -> MeetingSeriesAttribution? {
        try dbQueue.read { db in
            try MeetingSeriesAttribution.fetchOne(db, key: seriesID)
        }
    }

    /// Upsert (or delete-if-empty) the row for a series.
    /// Passing `customerID = nil`, `projectID = nil`, and `isIgnored = false`
    /// deletes the row — i.e. the series falls back to "unattributed".
    func setMeetingSeriesAttribution(seriesID: String,
                                     customerID: String?,
                                     projectID: String?,
                                     isIgnored: Bool) throws {
        try dbQueue.write { db in
            if customerID == nil && projectID == nil && !isIgnored {
                try MeetingSeriesAttribution.deleteOne(db, key: seriesID)
                return
            }
            var record = MeetingSeriesAttribution(
                seriesMasterID: seriesID,
                customerID: customerID,
                projectID: projectID,
                isIgnored: isIgnored,
                updatedAt: Date()
            )
            try record.upsert(db)
        }
    }

    /// Aggregates suitable for the Discover "Recurring series" list.
    struct MeetingSeriesAggregate: Identifiable, Hashable {
        let seriesMasterID: String
        let sampleSubject: String
        let occurrenceCount: Int
        let totalSeconds: Double
        let firstStartAt: Date
        let lastStartAt: Date
        var id: String { seriesMasterID }
    }

    /// The Discover meeting lists use overlap semantics and totals clipped via
    /// `CalendarEvent.seconds(within:)`, like Review and the report, so a
    /// meeting crossing a day boundary agrees with them on both sides.
    private static func overlapping(_ interval: DateInterval) -> SQLExpression {
        CalendarEvent.Columns.endAt > interval.start && CalendarEvent.Columns.startAt < interval.end
    }

    /// Series with at least one occurrence overlapping the interval, ignoring
    /// per-event `isIgnored` flags (we leave it to the caller to filter out
    /// ignored series via `meetingSeriesAttribution`).
    func meetingSeriesAggregates(in interval: DateInterval) throws -> [MeetingSeriesAggregate] {
        try dbQueue.read { db in
            let events = try CalendarEvent
                .filter(Self.overlapping(interval) && CalendarEvent.Columns.seriesMasterID != nil)
                .order(CalendarEvent.Columns.startAt.asc)
                .fetchAll(db)
                .filter { AppSettings.meetingRSVPFilter.includes($0.rsvpStatus) }

            var byID: [String: [CalendarEvent]] = [:]
            for e in events {
                guard let sid = e.seriesMasterID else { continue }
                byID[sid, default: []].append(e)
            }
            return byID.compactMap { (sid, group) -> MeetingSeriesAggregate? in
                guard let first = group.first, let last = group.last else { return nil }
                // Pick the most-frequent subject so a series that gets renamed
                // on one occurrence still surfaces under its canonical name.
                var counts: [String: Int] = [:]
                for e in group { counts[e.subject, default: 0] += 1 }
                let subject = counts.max { $0.value < $1.value }?.key ?? first.subject
                let total = group.reduce(0.0) { $0 + $1.seconds(within: interval) }
                return MeetingSeriesAggregate(
                    seriesMasterID: sid,
                    sampleSubject: subject.isEmpty ? "(no subject)" : subject,
                    occurrenceCount: group.count,
                    totalSeconds: total,
                    firstStartAt: first.startAt,
                    lastStartAt: last.startAt
                )
            }
            .sorted { $0.totalSeconds > $1.totalSeconds }
        }
    }

    /// One-off meetings: events that are not part of a series. Ignored events
    /// are filtered out at the database level — Discover surfaces them under
    /// the Ignored list instead. Rows keep their real bounds (the row shows
    /// the true start time); callers clip the displayed duration.
    func oneOffMeetingAggregates(in interval: DateInterval) throws -> [CalendarEvent] {
        try dbQueue.read { db in
            try CalendarEvent
                .filter(Self.overlapping(interval)
                        && CalendarEvent.Columns.seriesMasterID == nil
                        && CalendarEvent.Columns.isIgnored == false)
                .order(CalendarEvent.Columns.startAt.desc)
                .fetchAll(db)
                .filter { AppSettings.meetingRSVPFilter.includes($0.rsvpStatus) }
        }
    }

    /// Ignored items in the range — both per-event ignores and series-level
    /// ignores. Series rows are exposed as their seriesMasterID; the caller
    /// joins to `meetingSeriesAggregates` for a friendly label.
    struct IgnoredMeetingAggregate: Identifiable, Hashable {
        enum Scope: Hashable { case event, series }
        let scope: Scope
        let id: String              // event id or seriesMasterID
        let label: String           // event subject or series subject
        let totalSeconds: Double    // event duration or sum of in-range occurrences
        let occurrenceCount: Int?   // series only
    }

    func ignoredMeetingAggregates(in interval: DateInterval) throws -> [IgnoredMeetingAggregate] {
        try dbQueue.read { db in
            // Per-event ignores within range.
            let ignoredEvents = try CalendarEvent
                .filter(Self.overlapping(interval) && CalendarEvent.Columns.isIgnored == true)
                .order(CalendarEvent.Columns.startAt.desc)
                .fetchAll(db)
                .filter { AppSettings.meetingRSVPFilter.includes($0.rsvpStatus) }

            var rows: [IgnoredMeetingAggregate] = ignoredEvents.map { e in
                IgnoredMeetingAggregate(
                    scope: .event,
                    id: e.id,
                    label: e.subject.isEmpty ? "(no subject)" : e.subject,
                    totalSeconds: e.seconds(within: interval),
                    occurrenceCount: nil
                )
            }

            // Series ignores: every series that has a stored attribution row
            // with isIgnored=true. We still surface them even when no
            // occurrence falls in range — the user can un-ignore from there.
            let ignoredSeries = try MeetingSeriesAttribution
                .filter(MeetingSeriesAttribution.Columns.isIgnored == true)
                .fetchAll(db)

            for series in ignoredSeries {
                let occurrences = try CalendarEvent
                    .filter(CalendarEvent.Columns.seriesMasterID == series.seriesMasterID
                            && Self.overlapping(interval))
                    .fetchAll(db)
                    .filter { AppSettings.meetingRSVPFilter.includes($0.rsvpStatus) }
                let firstSubject = occurrences.first?.subject ?? ""
                let label = firstSubject.isEmpty ? "(no subject)" : firstSubject
                let total = occurrences.reduce(0.0) { $0 + $1.seconds(within: interval) }
                rows.append(IgnoredMeetingAggregate(
                    scope: .series,
                    id: series.seriesMasterID,
                    label: label,
                    totalSeconds: total,
                    occurrenceCount: occurrences.count
                ))
            }
            return rows
        }
    }

    // MARK: - Local entity creation

    /// Color palette used for newly-created local customers. Picked round-robin
    /// from the count of existing customers so the first few are visually distinct.
    private static let localCustomerPalette = [
        "#3B82F6", "#10B981", "#F59E0B", "#EF4444",
        "#8B5CF6", "#EC4899", "#14B8A6"
    ]

    func createLocalCustomer(name: String) throws -> Customer {
        let count = try dbQueue.read { db in try Customer.fetchCount(db) }
        let color = Self.localCustomerPalette[count % Self.localCustomerPalette.count]
        let c = Customer(id: UUID().uuidString, name: name, color: color, createdAt: Date())
        try upsert(c)
        return c
    }

    func createLocalProject(customerID: String, name: String) throws -> Project {
        let p = Project(id: UUID().uuidString, customerID: customerID, name: name, color: nil, createdAt: Date())
        try upsert(p)
        return p
    }

    // MARK: - Aggregations for Discover

    struct SignalAggregate: Identifiable, Hashable {
        enum Kind: String, Hashable { case gitRepoSlug, urlHost, urlPath, appBundleID }
        let kind: Kind
        let value: String      // raw value (e.g. owner/repo, host, bundle id, attendee domain)
        let totalSeconds: Double
        var id: String { "\(kind.rawValue):\(value)" }
    }

    /// Aggregates non-idle activity by (signal kind, value) over the date range.
    func signalAggregates(in interval: DateInterval, sampleIntervalSeconds: Int) throws -> [SignalAggregate] {
        try dbQueue.read { db in
            let startISO = ActivitySample.Columns.capturedAt
            let secs = Double(sampleIntervalSeconds)

            let baseFilter = startISO >= interval.start
                && startISO < interval.end
                && ActivitySample.Columns.isIdle == false

            // Git: aggregate by gitRemoteURL (we'll convert to slug after fetch).
            let gitRows: [(String, Int)] = try ActivitySample
                .filter(baseFilter && Column("gitRemoteURL") != nil)
                .select(Column("gitRemoteURL"), count(Column("id")), as: Row.self)
                .group(Column("gitRemoteURL"))
                .fetchAll(db)
                .compactMap { row in
                    guard let url: String = row[0], let n: Int = row[1] else { return nil }
                    return (url, n)
                }
            let gitItems: [SignalAggregate] = gitRows.compactMap { (url, count) in
                guard let slug = RuleMatcher.gitSlug(fromRemote: url) else { return nil }
                return SignalAggregate(kind: .gitRepoSlug, value: slug,
                                       totalSeconds: Double(count) * secs)
            }
            // Merge duplicates that resolved to the same slug.
            let mergedGit = Dictionary(grouping: gitItems, by: { $0.value })
                .map { (slug, group) in
                    SignalAggregate(kind: .gitRepoSlug, value: slug,
                                    totalSeconds: group.reduce(0) { $0 + $1.totalSeconds })
                }

            // URL hosts.
            let hostRows: [(String, Int)] = try ActivitySample
                .filter(baseFilter && Column("chromeHost") != nil)
                .select(Column("chromeHost"), count(Column("id")), as: Row.self)
                .group(Column("chromeHost"))
                .fetchAll(db)
                .compactMap { row in
                    guard let host: String = row[0], let n: Int = row[1] else { return nil }
                    return (host, n)
                }
            let hostItems = hostRows.map {
                SignalAggregate(kind: .urlHost, value: $0.0, totalSeconds: Double($0.1) * secs)
            }

            // Apps.
            let appRows: [(String, Int)] = try ActivitySample
                .filter(baseFilter && Column("appBundleID") != nil)
                .select(Column("appBundleID"), count(Column("id")), as: Row.self)
                .group(Column("appBundleID"))
                .fetchAll(db)
                .compactMap { row in
                    guard let id: String = row[0], let n: Int = row[1] else { return nil }
                    return (id, n)
                }
            let appItems = appRows.map {
                SignalAggregate(kind: .appBundleID, value: $0.0, totalSeconds: Double($0.1) * secs)
            }

            return (mergedGit + hostItems + appItems).sorted { $0.totalSeconds > $1.totalSeconds }
        }
    }

    /// URL-path breakdown for a single browser host over an interval. Aggregates
    /// chromeURL by `host[/seg1[/seg2]]` so e.g. github.com surfaces one row per
    /// `owner/repo`. Returned sorted descending; truncated to `limit`.
    func urlPathAggregates(forHost host: String,
                           in interval: DateInterval,
                           sampleIntervalSeconds: Int,
                           segments: Int = 2,
                           limit: Int = 8) throws -> [SignalAggregate] {
        try dbQueue.read { db in
            let startISO = ActivitySample.Columns.capturedAt
            let secs = Double(sampleIntervalSeconds)
            let urls: [String] = try ActivitySample
                .filter(startISO >= interval.start
                        && startISO < interval.end
                        && ActivitySample.Columns.isIdle == false
                        && Column("chromeHost") == host
                        && Column("chromeURL") != nil)
                .select(Column("chromeURL"), as: String.self)
                .fetchAll(db)
            var counts: [String: Int] = [:]
            for url in urls {
                guard let prefix = RuleMatcher.urlPathPrefix(url, segments: segments) else { continue }
                counts[prefix, default: 0] += 1
            }
            let aggregates = counts.map {
                SignalAggregate(kind: .urlPath, value: $0.key, totalSeconds: Double($0.value) * secs)
            }
            return Array(aggregates.sorted { $0.totalSeconds > $1.totalSeconds }.prefix(limit))
        }
    }
}
