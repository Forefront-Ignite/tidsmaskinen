import XCTest
@testable import Tidsmaskinen

/// `/planning/clients?status=active` only returns active clients, but
/// `/planning/engagements` returns every engagement regardless of status —
/// including preliminary (`planned`) deals that may hang off a client the
/// active-only client list never mentioned. Those engagements used to be
/// dropped as orphans; they are now adopted via the engagement's `clientName`.
@MainActor
final class CommandCenterSyncTests: XCTestCase {
    private func project(
        id: String,
        name: String,
        clientId: String?,
        clientName: String?,
        status: String = "planned"
    ) -> CommandCenter.Project {
        CommandCenter.Project(
            id: id,
            name: name,
            clientId: clientId,
            clientName: clientName,
            engagementType: "project_fixed",
            status: status,
            color: nil
        )
    }

    func testAdoptsClientMissingFromActiveClientList() async throws {
        let db = try AppDatabase.inMemoryForTesting()
        let sync = CommandCenterSync(database: db, client: CommandCenterClient())

        let result = try await sync.reconcile(
            clients: [],  // Ambea is not `status=active` upstream
            projects: [project(id: "e1", name: "Årshjulet/Stödhjulet", clientId: "c1", clientName: "Ambea")]
        )

        XCTAssertEqual(result.projectsImported, 1)
        XCTAssertEqual(try db.allCustomers().map(\.name), ["Ambea"])
        XCTAssertEqual(try db.allProjects().map(\.name), ["Årshjulet/Stödhjulet"])
    }

    /// The adopted customer must survive the archive pass that runs in the same
    /// sync — it is absent from the fetched client list by definition.
    func testAdoptedClientIsNotArchivedBySameSync() async throws {
        let db = try AppDatabase.inMemoryForTesting()
        let sync = CommandCenterSync(database: db, client: CommandCenterClient())
        let engagements = [project(id: "e1", name: "Årshjulet/Stödhjulet", clientId: "c1", clientName: "Ambea")]

        _ = try await sync.reconcile(clients: [], projects: engagements)
        let second = try await sync.reconcile(clients: [], projects: engagements)

        XCTAssertEqual(second.clientsArchived, 0)
        XCTAssertEqual(second.projectsArchived, 0)
        XCTAssertEqual(try db.allCustomers().count, 1)
        XCTAssertEqual(try db.allProjects().count, 1)
    }

    /// The reported bug: CC labels a `planned` engagement "Preliminär"; it used
    /// to be filtered out of the fetch entirely. Closed work still archives.
    func testPreliminaryEngagementSyncsAndClosedOneArchives() async throws {
        let db = try AppDatabase.inMemoryForTesting()
        let sync = CommandCenterSync(database: db, client: CommandCenterClient())
        let ambea = CommandCenter.Client(id: "c1", name: "Ambea", status: "active")

        let result = try await sync.reconcile(
            clients: [ambea],
            projects: [
                project(id: "e1", name: "Årshjulet/Stödhjulet", clientId: "c1", clientName: "Ambea", status: "planned"),
                project(id: "e2", name: "Robot api", clientId: "c1", clientName: "Ambea", status: "active"),
                project(id: "e3", name: "Vardaga app", clientId: "c1", clientName: "Ambea", status: "closed"),
            ]
        )

        XCTAssertEqual(result.projectsImported, 2)
        XCTAssertEqual(try db.allProjects().map(\.name).sorted(), ["Robot api", "Årshjulet/Stödhjulet"])
        XCTAssertFalse(try db.allProjectsIncludingArchived().contains { $0.name == "Vardaga app" && $0.externalSource == ExternalSource.commandCenter.rawValue })
    }

    /// No client at all is still unattributable — nothing sane to hang it off.
    func testEngagementWithoutClientIsStillSkipped() async throws {
        let db = try AppDatabase.inMemoryForTesting()
        let sync = CommandCenterSync(database: db, client: CommandCenterClient())

        let result = try await sync.reconcile(
            clients: [],
            projects: [project(id: "e1", name: "Orphan", clientId: nil, clientName: nil)]
        )

        XCTAssertEqual(result.projectsImported, 0)
        XCTAssertTrue(try db.allProjects().isEmpty)
    }
    func testArchivedRowsReappearWithOriginalIDs() async throws {
        let db = try AppDatabase.inMemoryForTesting()
        let sync = CommandCenterSync(database: db, client: CommandCenterClient())
        let clients = [CommandCenter.Client(id: "c1", name: "Client", status: "active")]
        let projects = [project(id: "e1", name: "Project", clientId: "c1", clientName: "Client")]
        _ = try await sync.reconcile(clients: clients, projects: projects)
        let customerID = try XCTUnwrap(db.allCustomers().first?.id)
        let projectID = try XCTUnwrap(db.allProjects().first?.id)
        _ = try await sync.reconcile(clients: [], projects: [])
        XCTAssertTrue(try db.allCustomers().isEmpty)
        XCTAssertTrue(try db.allProjects().isEmpty)

        _ = try await sync.reconcile(clients: clients, projects: projects)
        XCTAssertEqual(try db.allCustomers().map(\.id), [customerID])
        XCTAssertEqual(try db.allProjects().map(\.id), [projectID])
        XCTAssertEqual(try db.allCustomersIncludingArchived().count, 1)
        XCTAssertEqual(try db.allProjectsIncludingArchived().count, 1)
    }

    func testReturningEngagementReactivatesAndRenamesItsArchivedParent() async throws {
        let db = try AppDatabase.inMemoryForTesting()
        let sync = CommandCenterSync(database: db, client: CommandCenterClient())
        _ = try await sync.reconcile(clients: [], projects: [
            project(id: "e1", name: "Project", clientId: "c1", clientName: "Old name")
        ])
        let customerID = try XCTUnwrap(db.allCustomers().first?.id)
        _ = try await sync.reconcile(clients: [], projects: [])

        _ = try await sync.reconcile(clients: [], projects: [
            project(id: "e1", name: "Project", clientId: "c1", clientName: "New name")
        ])
        XCTAssertEqual(try db.allCustomers().map(\.id), [customerID])
        XCTAssertEqual(try db.allCustomers().map(\.name), ["New name"])
        XCTAssertEqual(try db.allProjects().count, 1)
    }

    /// The client feed is authoritative for a client's name. An engagement's
    /// joined clientName (often a shorter display name) must not overwrite it,
    /// or the name flips between the two on every sync pass.
    func testEngagementClientNameDoesNotOverrideClientFeed() async throws {
        let db = try AppDatabase.inMemoryForTesting()
        let sync = CommandCenterSync(database: db, client: CommandCenterClient())
        let clients = [CommandCenter.Client(id: "c1", name: "Ambea AB", status: "active")]
        let projects = [project(id: "e1", name: "Project", clientId: "c1", clientName: "Ambea")]
        _ = try await sync.reconcile(clients: clients, projects: projects)
        XCTAssertEqual(try db.allCustomers().map(\.name), ["Ambea AB"])
        let second = try await sync.reconcile(clients: clients, projects: projects)
        XCTAssertEqual(try db.allCustomers().map(\.name), ["Ambea AB"])
        XCTAssertEqual(second.clientsUpdated, 0)
    }

    /// Earlier syncs could leave an archived row *and* a newer active row for
    /// the same external ID. The lookup must keep using the active row rather
    /// than resurrecting the archived twin beside it.
    func testLookupPrefersActiveRowOverArchivedTwin() async throws {
        let db = try AppDatabase.inMemoryForTesting()
        let now = Date()
        try db.upsert(Customer(id: "old", name: "Client", color: nil, createdAt: now,
                               externalSource: ExternalSource.commandCenterArchived.rawValue,
                               externalID: "c1", externalSyncedAt: now))
        try db.upsert(Customer(id: "new", name: "Client", color: nil, createdAt: now,
                               externalSource: ExternalSource.commandCenter.rawValue,
                               externalID: "c1", externalSyncedAt: now))
        XCTAssertEqual(try db.customer(externalSource: .commandCenter, externalID: "c1")?.id, "new")

        let sync = CommandCenterSync(database: db, client: CommandCenterClient())
        _ = try await sync.reconcile(
            clients: [CommandCenter.Client(id: "c1", name: "Client", status: "active")],
            projects: []
        )
        XCTAssertEqual(try db.allCustomers().map(\.id), ["new"])
        // The sync folds the archived twin into the active row.
        XCTAssertEqual(try db.allCustomersIncludingArchived().map(\.id), ["new"])
    }

    /// The reported bug: with an archived twin beside an active row, archiving
    /// the active row (its engagement closed) violated the unique index on
    /// (externalSource, externalID), and every later sync failed. The sync now
    /// merges twins first, moving what pointed at the twin onto the kept row.
    func testTwinsMergeSoTheArchivePassNoLongerFails() async throws {
        let db = try AppDatabase.inMemoryForTesting()
        let now = Date()
        let cc = ExternalSource.commandCenter.rawValue
        let archived = ExternalSource.commandCenterArchived.rawValue
        try db.upsert(Customer(id: "c-old", name: "ICAx", color: nil, createdAt: now,
                               externalSource: archived, externalID: "c1", externalSyncedAt: now))
        try db.upsert(Customer(id: "c-new", name: "ICAx", color: nil, createdAt: now,
                               externalSource: cc, externalID: "c1", externalSyncedAt: now))
        try db.upsert(Project(id: "p-old", customerID: "c-old", name: "Playbook (old)", color: nil, createdAt: now,
                              externalSource: archived, externalID: "e1", externalSyncedAt: now))
        try db.upsert(Project(id: "p-new", customerID: "c-new", name: "Playbook", color: nil, createdAt: now,
                              externalSource: cc, externalID: "e1", externalSyncedAt: now))
        // References to the twins. rules.customerID cascades on delete, so a
        // rule left on the customer twin would be lost with it.
        try db.upsert(Rule(id: "r-customer", customerID: "c-old", projectID: nil, kind: .gitRepoSlug,
                           pattern: "icax/*", priority: 100, createdAt: now))
        try db.upsert(Rule(id: "r-project", customerID: "c-old", projectID: "p-old", kind: .urlHost,
                           pattern: "playbook.example", priority: 100, createdAt: now))
        try await db.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO meeting_series_attributions (seriesMasterID, customerID, projectID, isIgnored, updatedAt)
                VALUES ('series', 'c-old', 'p-old', 0, ?)
                """, arguments: [now])
        }

        // The engagement closed upstream, so the active project is archived.
        let sync = CommandCenterSync(database: db, client: CommandCenterClient())
        let result = try await sync.reconcile(
            clients: [CommandCenter.Client(id: "c1", name: "ICAx", status: "active")],
            projects: [project(id: "e1", name: "Playbook", clientId: "c1", clientName: "ICAx", status: "closed")]
        )

        XCTAssertEqual(result.projectsArchived, 1)
        XCTAssertEqual(try db.allCustomersIncludingArchived().map(\.id), ["c-new"])
        let projects = try db.allProjectsIncludingArchived()
        XCTAssertEqual(projects.map(\.id), ["p-new"])
        XCTAssertEqual(projects.first?.externalSource, archived)
        XCTAssertEqual(projects.first?.customerID, "c-new")
        let rules = Dictionary(uniqueKeysWithValues: try db.allRules().map { ($0.id, $0) })
        XCTAssertEqual(rules["r-customer"]?.customerID, "c-new")
        XCTAssertEqual(rules["r-project"]?.customerID, "c-new")
        XCTAssertEqual(rules["r-project"]?.projectID, "p-new")
        let series = try db.meetingSeriesAttribution(seriesID: "series")
        XCTAssertEqual(series?.customerID, "c-new")
        XCTAssertEqual(series?.projectID, "p-new")
    }

    /// A merged reference takes the project's customer as of this feed: when
    /// the same sync moves the project to another client, the reference must
    /// follow it rather than keep the customer it had before.
    func testMergedReferencesTakeTheCustomerFromThisFeed() async throws {
        let db = try AppDatabase.inMemoryForTesting()
        let now = Date()
        try db.upsert(Customer(id: "a", name: "A", color: nil, createdAt: now,
                               externalSource: ExternalSource.commandCenter.rawValue, externalID: "ca",
                               externalSyncedAt: now))
        try db.upsert(Project(id: "p-old", customerID: "a", name: "P", color: nil, createdAt: now,
                              externalSource: ExternalSource.commandCenterArchived.rawValue, externalID: "e1",
                              externalSyncedAt: now))
        try db.upsert(Project(id: "p-new", customerID: "a", name: "P", color: nil, createdAt: now,
                              externalSource: ExternalSource.commandCenter.rawValue, externalID: "e1",
                              externalSyncedAt: now))
        try db.upsert(Rule(id: "r", customerID: "a", projectID: "p-old", kind: .gitRepoSlug,
                           pattern: "p/*", priority: 100, createdAt: now))

        let sync = CommandCenterSync(database: db, client: CommandCenterClient())
        _ = try await sync.reconcile(
            clients: [CommandCenter.Client(id: "ca", name: "A", status: "active"),
                      CommandCenter.Client(id: "cb", name: "B", status: "active")],
            projects: [project(id: "e1", name: "P", clientId: "cb", clientName: "B")]
        )

        let b = try XCTUnwrap(try db.customer(externalSource: .commandCenter, externalID: "cb"))
        XCTAssertEqual(try db.allProjectsIncludingArchived().map(\.customerID), [b.id])
        let rule = try XCTUnwrap(try db.allRules().first)
        XCTAssertEqual(rule.projectID, "p-new")
        XCTAssertEqual(rule.customerID, b.id)
    }

}
