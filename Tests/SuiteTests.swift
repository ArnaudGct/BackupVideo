#if canImport(Testing)
import Testing

@Test func backupAndRestore() async throws {
    try await ReliabilityHarness.main()
}
#else
import XCTest

final class BackupVideoTests: XCTestCase {
    func testBackupAndRestore() async throws {
        try await ReliabilityHarness.main()
    }
}
#endif
