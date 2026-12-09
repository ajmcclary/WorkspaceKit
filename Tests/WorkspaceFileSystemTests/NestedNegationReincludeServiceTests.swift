import XCTest
@testable import WorkspaceFileSystem
@testable import WorkspaceIgnore

/// A nested `!vendor` re-includes `app/vendor` that the root's `vendor`
/// excludes, in the scan and for file events (Git agrees; see
/// `NestedNegationReincludeTests`).
final class NestedNegationReincludeServiceTests: XCTestCase {
	private func makeService(fs: SpyFS) async throws -> FileSystemService {
		fs.addFolder("/repo")
		let service = try await FileSystemService(
			path: "/repo",
			respectGitignore: true,
			respectRepoIgnore: true,
			respectCursorignore: true,
			skipSymlinks: true,
			enableHierarchicalIgnores: true,
			testVisitedPaths: [],
			testVisitedItems: [:],
			testIgnoreRules: nil,
			isTestMode: true,
			fileManagerOverride: fs
		)
		await service.updateEnableHierarchicalIgnores(true)
		return service
	}

	private func created(_ path: String) -> (absolutePath: String, flags: FSEventStreamEventFlags, eventId: FSEventStreamEventId) {
		(path, FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemIsFile), 1)
	}

	func testNestedNegationReincludesVendorForEvents() async throws {
		try await assertEventsReincludeVendor(root: "vendor/\n", app: "!vendor/\n")
		try await assertEventsReincludeVendor(root: "vendor\n", app: "!vendor\n")
	}

	private func assertEventsReincludeVendor(root: String, app: String) async throws {
		let fs = SpyFS()
		fs.addFolder("/repo/app")
		fs.addFolder("/repo/app/vendor")
		fs.addFolder("/repo/b")
		fs.addFolder("/repo/b/vendor")
		fs.addFile("/repo/app/vendor/a.txt")
		fs.addFile("/repo/b/vendor/c.txt")
		fs.writeGitignore(at: "/repo", root)
		fs.writeGitignore(at: "/repo/app", app)
		let service = try await makeService(fs: fs)

		let deltas = await service.simulateFSEvents([
			created("/repo/app/vendor/a.txt"),
			created("/repo/b/vendor/c.txt"),
		])
		let reported = Set(deltas.map(FileSystemDeltaPreparation.rawRelativePath(for:)))
		XCTAssertTrue(reported.contains("app/vendor/a.txt"), "\(reported)")
		XCTAssertFalse(reported.contains("b/vendor/c.txt"))
	}

	func testNestedNegationReincludesVendorInScan() async throws {
		try await assertScanReincludesVendor(root: "vendor/\n", app: "!vendor/\n")
		try await assertScanReincludesVendor(root: "vendor\n", app: "!vendor\n")
	}

	private func assertScanReincludesVendor(root: String, app: String) async throws {
		let fs = SpyFS()
		fs.addFolder("/repo/app")
		fs.addFolder("/repo/app/vendor")
		fs.addFolder("/repo/b")
		fs.addFolder("/repo/b/vendor")
		fs.addFile("/repo/app/vendor/a.txt")
		fs.addFile("/repo/b/vendor/c.txt")
		fs.writeGitignore(at: "/repo", root)
		fs.writeGitignore(at: "/repo/app", app)
		let service = try await makeService(fs: fs)

		var files: [String] = []
		for try await event in await service.loadContentsInChunks(of: URL(fileURLWithPath: "/repo"), chunkSize: 50) {
			if case .preparedItems(let chunk) = event { files += chunk.files.map(\.relativePath) }
		}
		XCTAssertTrue(files.contains("app/vendor/a.txt"), "\(files)")
		XCTAssertFalse(files.contains("b/vendor/c.txt"))
		let prefix = await service.testIsIgnoredPrefixCheck(relativePath: "app/vendor/a.txt")
		XCTAssertFalse(prefix)
	}
}
