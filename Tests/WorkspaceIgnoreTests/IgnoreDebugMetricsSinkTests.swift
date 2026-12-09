import XCTest
@testable import WorkspaceIgnore

#if DEBUG
/// `IgnoreDebugMetricsRecorder.withRecording(into:_:)` turns metrics on for one
/// piece of work, with no environment variable and nothing process-wide.
final class IgnoreDebugMetricsSinkTests: XCTestCase {
	func testDebugMetricsCaptureCompilationMatchingAndTraversalHints() {
		let sink = IgnoreDebugMetricsSink()
		IgnoreDebugMetricsRecorder.withRecording(into: sink) {
			let content = [
				"/ignored/",
				"!ignored/keep.txt",
				"temp-*/",
				"!temp-*/important.txt",
				"logs/**",
				"!logs/**/keep.txt",
				"!**/global-keep.txt",
				"!basename.log"
			].joined(separator: "\n")
			let compiled = GitignoreCompiler.compile(content: content)

			XCTAssertEqual(compiled.outcome(for: "temp-123/important.txt", isDirectory: false), .allow)
			XCTAssertEqual(compiled.outcome(for: "logs", isDirectory: true), .ignore)
			XCTAssertTrue(compiled.requiresTraversal(for: "ignored"))
			XCTAssertTrue(compiled.requiresTraversal(for: "temp-123"))
			XCTAssertTrue(compiled.requiresTraversal(for: "logs/a/b"))
			XCTAssertTrue(compiled.requiresTraversal(for: "anything/deep"))
		}

		let metrics = sink.snapshot()
		XCTAssertEqual(metrics.compileCallCount, 1)
		XCTAssertEqual(metrics.compileRawLineCount, 8)
		XCTAssertGreaterThanOrEqual(metrics.compilePatternCount, 8)
		XCTAssertGreaterThanOrEqual(metrics.compileNegationPatternCount, 5)
		XCTAssertGreaterThanOrEqual(metrics.compileTraversalExactPrefixCount, 2)
		XCTAssertGreaterThanOrEqual(metrics.compileTraversalPatternHintCount, 3)
		XCTAssertGreaterThanOrEqual(metrics.compileTraversalBroadPatternHintCount, 1)
		XCTAssertGreaterThanOrEqual(metrics.compileBasenameOnlyNegationCount, 1)
		XCTAssertGreaterThanOrEqual(metrics.outcomeEvaluationCount, 2)
		XCTAssertGreaterThan(metrics.patternMatchAttemptCount, 0)
		XCTAssertGreaterThan(metrics.patternVisitCount, 0)
		XCTAssertGreaterThanOrEqual(metrics.maxPatternVisitsPerOutcome, metrics.maxPatternAttemptsPerOutcome)
		XCTAssertEqual(
			metrics.outcomeZeroAttemptCount
				+ metrics.outcomeOneAttemptCount
				+ metrics.outcomeTwoToFourAttemptCount
				+ metrics.outcomeFiveToEightAttemptCount
				+ metrics.outcomeNineToSixteenAttemptCount
				+ metrics.outcomeSeventeenToThirtyTwoAttemptCount
				+ metrics.outcomeThirtyThreeToSixtyFourAttemptCount
				+ metrics.outcomeSixtyFivePlusAttemptCount,
			metrics.outcomeEvaluationCount
		)
		XCTAssertGreaterThan(metrics.trailingDoubleStarBaseCheckCount, 0)
		XCTAssertGreaterThanOrEqual(metrics.traversalRequiresCheckCount, 4)
		XCTAssertGreaterThan(metrics.traversalExactPrefixHitCount, 0)
		XCTAssertGreaterThan(metrics.traversalPatternCheckCount, 0)
		XCTAssertGreaterThan(metrics.traversalPatternHitCount, 0)
	}

	func testDebugMetricsCapturePrefilterSkipsAndAttemptHistogram() {
		let sink = IgnoreDebugMetricsSink()
		IgnoreDebugMetricsRecorder.withRecording(into: sink) {
			let compiled = GitignoreCompiler.compile(content: """
			node_modules
			build/
			/src/cache
			*.log
			!important.log
			dist
			coverage/
			""")

			XCTAssertEqual(compiled.outcome(for: "src/app/main.swift", isDirectory: false), .noMatch)
			XCTAssertEqual(compiled.outcome(for: "logs/debug.log", isDirectory: false), .ignore)
		}

		let metrics = sink.snapshot()
		XCTAssertGreaterThanOrEqual(metrics.outcomeEvaluationCount, 2)
		XCTAssertGreaterThan(metrics.patternVisitCount, 0)
		XCTAssertGreaterThan(metrics.patternPrefilterCheckCount, 0)
		XCTAssertGreaterThan(metrics.patternPrefilterSkipCount, 0)
		XCTAssertGreaterThan(metrics.patternPrefilterPassCount, 0)
		XCTAssertLessThan(metrics.patternMatchAttemptCount, metrics.patternVisitCount)
		XCTAssertGreaterThan(metrics.outcomeZeroAttemptCount, 0)
		XCTAssertGreaterThan(metrics.maxPatternVisitsPerOutcome, metrics.maxPatternAttemptsPerOutcome)
	}

	func testRecordingIsOffOutsideTheScope() {
		let sink = IgnoreDebugMetricsSink()
		IgnoreDebugMetricsRecorder.withRecording(into: sink) {
			XCTAssertTrue(IgnoreDebugMetricsRecorder.isRecordingEnabled)
			_ = GitignoreCompiler.compile(content: "*.log")
		}
		XCTAssertEqual(IgnoreDebugMetricsRecorder.isRecordingEnabled, IgnoreDebugMetricsRecorder.isGloballyEnabled)

		// Work after the scope ends is not recorded into the sink.
		_ = GitignoreCompiler.compile(content: "*.tmp\n*.bak")
		XCTAssertEqual(sink.snapshot().compileCallCount, 1)
		XCTAssertEqual(sink.snapshot().compileRawLineCount, 1)
	}

	func testConcurrentScopesDoNotSeeEachOthersWork() async {
		let small = IgnoreDebugMetricsSink()
		let large = IgnoreDebugMetricsSink()

		await withTaskGroup(of: Void.self) { group in
			group.addTask {
				await IgnoreDebugMetricsRecorder.withRecording(into: small) {
					for _ in 0..<5 {
						_ = GitignoreCompiler.compile(content: "*.log")
						await Task.yield()
					}
				}
			}
			group.addTask {
				await IgnoreDebugMetricsRecorder.withRecording(into: large) {
					for _ in 0..<50 {
						_ = GitignoreCompiler.compile(content: "*.log\nbuild/")
						await Task.yield()
					}
				}
			}
			// A sibling task with no sink must not reach either one.
			group.addTask {
				for _ in 0..<20 {
					_ = GitignoreCompiler.compile(content: "a\nb\nc")
					await Task.yield()
				}
			}
		}

		XCTAssertEqual(small.snapshot().compileCallCount, 5)
		XCTAssertEqual(small.snapshot().compileRawLineCount, 5)
		XCTAssertEqual(large.snapshot().compileCallCount, 50)
		XCTAssertEqual(large.snapshot().compileRawLineCount, 100)
	}
}
#endif
