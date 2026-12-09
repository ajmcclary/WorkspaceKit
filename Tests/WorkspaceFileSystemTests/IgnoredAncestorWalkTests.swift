import XCTest
@testable import WorkspaceFileSystem
@testable import WorkspaceIgnore

/// An event under an ignored directory must be dropped without listing that
/// directory or any directory beneath it (issue #2).
final class IgnoredAncestorWalkTests: XCTestCase {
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

	private func event(_ path: String, _ flag: Int) -> (absolutePath: String, flags: FSEventStreamEventFlags, eventId: FSEventStreamEventId) {
		(path, FSEventStreamEventFlags(flag), 1)
	}

	func testEventsUnderIgnoredAncestorEnumerateNoDirectory() async throws {
		let fs = SpyFS()
		fs.addFolder("/repo")
		fs.addFolder("/repo/node_modules")
		fs.addFolder("/repo/node_modules/package1")
		fs.addFolder("/repo/node_modules/package1/lib")
		fs.addFolder("/repo/node_modules/package1/lib/src")
		fs.writeGitignore(at: "/repo", "node_modules/\n")

		let service = try await makeService(fs: fs)

		let events = (0..<1000).map { _ in
			event("/repo/node_modules/package1/lib/src/file.js", kFSEventStreamEventFlagItemModified)
		}
		fs.resetSpyData()
		let deltas = await service.simulateFSEvents(events)

		XCTAssertTrue(deltas.isEmpty, "Events under an ignored directory are filtered")
		XCTAssertEqual(
			fs.enumeratedDirsSnapshot(), [],
			"No directory is listed for an event under an ignored ancestor"
		)
	}

	private func paths(_ deltas: [FileSystemDelta]) -> Set<String> {
		Set(deltas.map(FileSystemDeltaPreparation.rawRelativePath(for:)))
	}

	func testCreatedFileUnderIgnoredAncestorListsNothingAndIsDropped() async throws {
		let fs = SpyFS()
		fs.addFolder("/repo/build")
		fs.addFolder("/repo/build/out")
		fs.addFolder("/repo/build/out/deep")
		fs.addFile("/repo/build/out/deep/a.o")
		fs.writeGitignore(at: "/repo", "build/\n")
		let service = try await makeService(fs: fs)

		fs.resetSpyData()
		let deltas = await service.simulateFSEvents([
			event("/repo/build/out/deep/a.o", kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemIsFile)
		])

		XCTAssertTrue(deltas.isEmpty)
		XCTAssertEqual(fs.enumeratedDirsSnapshot(), [])
	}

	func testReincludedFileInsideIgnoredTreeIsStillReported() async throws {
		let fs = SpyFS()
		fs.addFolder("/repo/logs")
		fs.addFolder("/repo/logs/a")
		fs.addFolder("/repo/logs/a/b")
		fs.addFile("/repo/logs/a/b/keep.txt")
		fs.addFile("/repo/logs/a/b/drop.txt")
		fs.writeGitignore(at: "/repo", "logs/**\n!logs/**/keep.txt\n")
		let service = try await makeService(fs: fs)

		let deltas = await service.simulateFSEvents([
			event("/repo/logs/a/b/keep.txt", kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemIsFile),
			event("/repo/logs/a/b/drop.txt", kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemIsFile),
		])

		let reported = paths(deltas)
		XCTAssertTrue(reported.contains("logs/a/b/keep.txt"), "A negation still re-includes a file in an ignored tree")
		XCTAssertFalse(reported.contains("logs/a/b/drop.txt"))
	}

	func testEventInVisibleDirectoryIsUnchanged() async throws {
		let fs = SpyFS()
		fs.addFolder("/repo/node_modules")
		fs.addFolder("/repo/src")
		fs.addFolder("/repo/src/lib")
		fs.addFile("/repo/src/lib/main.swift")
		fs.writeGitignore(at: "/repo", "node_modules/\n")
		let service = try await makeService(fs: fs)

		let deltas = await service.simulateFSEvents([
			event("/repo/src/lib/main.swift", kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemIsFile)
		])

		XCTAssertTrue(paths(deltas).contains("src/lib/main.swift"))
		XCTAssertFalse(fs.enumeratedDirsSnapshot().contains { $0.hasPrefix("/repo/node_modules") })
	}
}
