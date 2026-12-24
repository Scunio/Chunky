import XCTest

@MainActor
final class IncognitoReadingTests: XCTestCase {
    func testPolicyRecordsNothingInIncognito() {
        let policy = ProgressRecordingPolicy(isIncognito: true)
        XCTAssertFalse(policy.savesProgress)
        XCTAssertFalse(policy.pushesProgress)
        XCTAssertFalse(policy.followsRemoteProgress)
        XCTAssertFalse(policy.recordsStats)
        XCTAssertFalse(policy.remembersOpenComic)
        XCTAssertFalse(policy.asksForReview)
    }

    func testPolicyRecordsEverythingOtherwise() {
        let policy = ProgressRecordingPolicy(isIncognito: false)
        XCTAssertTrue(policy.savesProgress)
        XCTAssertTrue(policy.pushesProgress)
        XCTAssertTrue(policy.followsRemoteProgress)
        XCTAssertTrue(policy.recordsStats)
        XCTAssertTrue(policy.remembersOpenComic)
        XCTAssertTrue(policy.asksForReview)
    }

    func testIncognitoStartsOff() {
        XCTAssertFalse(IncognitoReading().isOn)
    }

    func testStatsFileIsUnchangedByAnIncognitoSession() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("ReadingStats.json")
        let suite = "IncognitoReadingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let stats = ReadingStats(fileURL: file, cloud: nil, defaults: defaults, deviceName: "Test")
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        func read(incognito: Bool, at date: Date) {
            let session = ReadingStatsSession(stats: stats, policy: ProgressRecordingPolicy(isIncognito: incognito))
            session.started(at: date)
            for page in 1...5 { session.pageRead(at: date.addingTimeInterval(Double(page) * 10)) }
            session.comicFinished(at: date.addingTimeInterval(60))
            session.ended(at: date.addingTimeInterval(70))
        }

        read(incognito: true, at: start)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))

        read(incognito: false, at: start)
        let before = try Data(contentsOf: file)
        read(incognito: true, at: start.addingTimeInterval(3600))
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertEqual(stats.local.totalPages, 5)
        XCTAssertEqual(stats.local.totalFinished, 1)
    }
}
