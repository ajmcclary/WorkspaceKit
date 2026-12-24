import WorkspaceIgnore
import XCTest

/// Runs the README's "Nested ignore files" example through the public API
/// only. The evaluator expectations were checked with
/// `git check-ignore --no-index` on the same tree.
final class NestedIgnoreExampleTests: XCTestCase {

	private func makeRules(rootIgnore: String) -> (root: IgnoreRules, cache: IgnoreRules) {
		let root = IgnoreRules()
		root.addIgnoreFile(content: rootIgnore, priority: 1)

		let cache = root.clone()
		cache.addIgnoreFile(content: "!keep.txt", priority: 2, directoryPath: "cache")
		return (root, cache)
	}

	private func isIgnored(_ path: String, isDirectory: Bool = false, rootIgnore: String) async throws -> Bool {
		let (root, cache) = makeRules(rootIgnore: rootIgnore)
		let evaluator = HierarchicalIgnoreEvaluator(
			rulesProvider: CachedRulesProvider(cache: ["cache": cache], rootRules: root)
		)
		return try await evaluator.isIgnored(relativePath: path, isDirectory: isDirectory)
	}

	func testExcludingTheDirectoryBlocksTheNestedException() async throws {
		let rootIgnore = "/cache/\n/logs/"
		let directory = try await isIgnored("cache", isDirectory: true, rootIgnore: rootIgnore)
		XCTAssertTrue(directory)
		let keep = try await isIgnored("cache/keep.txt", rootIgnore: rootIgnore)
		XCTAssertTrue(keep, "cache is excluded, so cache/.gitignore is not consulted")
		let drop = try await isIgnored("cache/drop.txt", rootIgnore: rootIgnore)
		XCTAssertTrue(drop)
		let sibling = try await isIgnored("logs/keep.txt", rootIgnore: rootIgnore)
		XCTAssertTrue(sibling)
	}

	func testExcludingTheContentsAllowsTheNestedException() async throws {
		let rootIgnore = "/cache/*\n/logs/*"
		let directory = try await isIgnored("cache", isDirectory: true, rootIgnore: rootIgnore)
		XCTAssertFalse(directory, "only the contents are excluded")
		let keep = try await isIgnored("cache/keep.txt", rootIgnore: rootIgnore)
		XCTAssertFalse(keep)
		let drop = try await isIgnored("cache/drop.txt", rootIgnore: rootIgnore)
		XCTAssertTrue(drop)
		let sibling = try await isIgnored("logs/keep.txt", rootIgnore: rootIgnore)
		XCTAssertTrue(sibling, "the exception is scoped to cache/")
	}

	/// A top-down walk must stop at `cache`, because a query for the file
	/// alone sees only the nested negation.
	func testLayeredRulesLeaveParentExclusionToTheCaller() {
		let (_, cache) = makeRules(rootIgnore: "/cache/\n/logs/")
		XCTAssertTrue(cache.isIgnored(relativePath: "cache", isDirectory: true))
		XCTAssertFalse(cache.isIgnored(relativePath: "cache/keep.txt", isDirectory: false))
		XCTAssertTrue(cache.isIgnored(relativePath: "logs/keep.txt", isDirectory: false), "the nested layer does not reach logs/")
	}
}
