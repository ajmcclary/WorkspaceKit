import XCTest
@testable import WorkspaceIgnore

/// A negation in a nested ignore file re-includes a directory that an
/// ancestor ignore file excluded. Expectations were checked with
/// `git check-ignore -v --no-index` and `git status --ignored`: with
/// `vendor/` (or `vendor`) in the root `.gitignore` and `!vendor/` (or
/// `!vendor`) in `app/.gitignore`, `app/vendor` and everything under it are
/// not ignored, and `b/vendor` is. The negation names the directory itself,
/// so Git's rule that nothing can be re-included below an excluded parent
/// directory does not come into play.
final class NestedNegationReincludeTests: XCTestCase {

	private struct StaticProvider: HierarchicalIgnoreEvaluator.RulesProvider {
		let rulesByDirectory: [String: IgnoreRules]
		func rulesForDirectory(_ directoryPath: String) async throws -> IgnoreRules {
			var path = directoryPath
			while true {
				if let rules = rulesByDirectory[path] { return rules }
				if path.isEmpty { return IgnoreRules() }
				path = (path as NSString).deletingLastPathComponent
			}
		}
	}

	/// Builds effective rules the way the file system service does: the
	/// nested directory's rules extend its parent's chain.
	private func evaluator(root: String, nested: [(String, String)]) -> HierarchicalIgnoreEvaluator {
		let rootRules = IgnoreRules()
		rootRules.addIgnoreFile(content: root, priority: 1)
		var map: [String: IgnoreRules] = ["": rootRules]
		for (index, (directory, content)) in nested.enumerated() {
			let rules = rootRules.clone()
			rules.addIgnoreFile(content: content, priority: index + 2, directoryPath: directory)
			map[directory] = rules
		}
		return HierarchicalIgnoreEvaluator(rulesProvider: StaticProvider(rulesByDirectory: map))
	}

	func testNestedNegationReincludesDirectoryExcludedByRoot() async throws {
		try await assertVendorReincluded(root: "vendor/\n", app: "!vendor/\n")
	}

	/// A slash-free pattern matches a basename at any depth, so the root's
	/// `vendor` matches the *ancestor* `vendor` of `app/vendor/a.txt`. The
	/// nested `!vendor` has to match that ancestor too, or the root rule wins
	/// for everything inside `app/vendor` (the bug this pins).
	func testSlashFreeNestedNegationReincludesDirectoryExcludedByRoot() async throws {
		try await assertVendorReincluded(root: "vendor\n", app: "!vendor\n")
	}

	private func assertVendorReincluded(root: String, app: String) async throws {
		let evaluator = evaluator(root: root, nested: [("app", app)])

		let appVendor = try await evaluator.isIgnored(relativePath: "app/vendor", isDirectory: true)
		XCTAssertFalse(appVendor, "app/.gitignore's negation re-includes app/vendor")
		let appVendorFile = try await evaluator.isIgnored(relativePath: "app/vendor/a.txt", isDirectory: false)
		XCTAssertFalse(appVendorFile)
		let appVendorDeep = try await evaluator.isIgnored(relativePath: "app/vendor/x/b.txt", isDirectory: false)
		XCTAssertFalse(appVendorDeep)

		let otherVendor = try await evaluator.isIgnored(relativePath: "b/vendor", isDirectory: true)
		XCTAssertTrue(otherVendor, "the negation is scoped to app/")
		let otherVendorFile = try await evaluator.isIgnored(relativePath: "b/vendor/c.txt", isDirectory: false)
		XCTAssertTrue(otherVendorFile)
	}
}
