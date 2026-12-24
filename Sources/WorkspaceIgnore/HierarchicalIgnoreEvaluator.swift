import Foundation

/// Evaluates paths against a hierarchy of ignore rules, checking each prefix
/// to ensure parent directories that are ignored also ignore their children.
///
/// Use this to test a single path. For each prefix it asks the provider for the
/// rules of the directory containing that prefix. Once a directory is ignored,
/// ignore files inside it are not consulted, so a parent's `/cache/` cannot be
/// undone by `cache/.gitignore`, while `/cache/*` leaves `cache` itself open
/// and lets that file re-include direct children.
///
/// Negations already in the rules that excluded the directory still apply to
/// paths below it. Git is stricter: it never re-includes a path whose parent
/// directory is excluded.
///
/// `@unchecked Sendable`, with the following invariant:
///
/// - The evaluator contributes **no mutable state of its own**. It has exactly
///   one stored property, `let rulesProvider`, and both `isIgnored` overloads
///   operate entirely on locals (`pathSoFar`, `lastOutcome`, `lockedRules`).
///   There is nothing here for two callers to race on.
/// - Its concurrency safety therefore reduces *entirely* to the injected
///   `RulesProvider`, and calling `rulesForDirectory` concurrently is part of
///   that protocol's contract. All in-tree providers honour it:
///   `CachedRulesProvider` reads only immutable `let` state,
///   `FileSystemService.FileSystemRulesProvider` forwards to a
///   `FileSystemService` actor, and the test `MockRulesProvider` is an actor.
///
/// The conformance is `@unchecked` rather than checked because
/// `HierarchicalIgnoreEvaluator.RulesProvider` is public API with existing
/// conformers; refining it with `Sendable` would be a source break for them.
///
/// Cross-concurrency coverage: `HierarchicalIgnoreEvaluatorTests
/// .testConcurrentAccess` drives 100 concurrent `isIgnored` calls through a
/// single shared evaluator instance.
public final class HierarchicalIgnoreEvaluator: @unchecked Sendable {
    
    /// A provider of ignore rules for a given directory path
    public protocol RulesProvider {
        /// Get the effective ignore rules for a directory
        ///
        /// Return the whole chain: the parent directory's rules plus a layer for
        /// each ignore file in this directory. If it has none, return the
        /// parent's rules. The evaluator does not merge anything itself. May be
        /// called concurrently.
        /// - Parameters:
        ///   - directoryPath: The relative path to the directory (empty string for root)
        /// - Returns: The ignore rules that apply at this directory level
        /// - Throws: Any error; the evaluator rethrows it to its caller.
        func rulesForDirectory(_ directoryPath: String) async throws -> IgnoreRules
    }
    
    private let rulesProvider: RulesProvider
    
    /// Creates an evaluator that keeps a strong reference to `rulesProvider`.
    /// Nothing is cached between queries, so caching is up to the provider.
    public init(rulesProvider: RulesProvider) {
        self.rulesProvider = rulesProvider
    }
    
    /// Check if a path is ignored, considering all parent directories
    /// - Parameters:
    ///   - relativePath: The path to check, relative to the root
    ///   - isDirectory: Whether the final component is a directory
    /// - Returns: true if the path is ignored, or a parent directory is and no
    ///   negation re-includes the path. An empty path is never ignored.
    /// - Throws: Any error from the rules provider.
    public func isIgnored(relativePath: String, isDirectory: Bool) async throws -> Bool {
        let components = relativePath.split(separator: "/").map(String.init)
        return try await isIgnored(components: components, isDirectory: isDirectory)
    }
    
    /// Check if a path is ignored, considering all parent directories
    /// - Parameters:
    ///   - components: Pre-split path components, starting at the root
    ///   - finalIsDirectory: Whether the final component is a directory
    /// - Returns: true if the path is ignored, or a parent directory is and no
    ///   negation re-includes the path. An empty array is never ignored.
    /// - Throws: Any error from the rules provider.
	public func isIgnored(components: [String], isDirectory finalIsDirectory: Bool) async throws -> Bool {
		guard !components.isEmpty else {
			return false
		}
		
		var pathSoFar = ""
		var lastOutcome: CompiledIgnoreRules.MatchOutcome?
		var lockedRules: IgnoreRules?
		
		for (index, component) in components.enumerated() {
			#if DEBUG
			IgnoreDebugMetricsRecorder.recordHierarchicalComponentEvaluation()
			#endif
			let isLastComponent = (index == components.count - 1)
			let isDirectory = isLastComponent ? finalIsDirectory : true
			pathSoFar = index == 0 ? component : "\(pathSoFar)/\(component)"
			let parentPath = index == 0 ? "" : components[0..<index].joined(separator: "/")
			
			let rules: IgnoreRules
			if let locked = lockedRules {
				#if DEBUG
				IgnoreDebugMetricsRecorder.recordHierarchicalLockedRulesReuse()
				#endif
				rules = locked
			} else {
				#if DEBUG
				IgnoreDebugMetricsRecorder.recordHierarchicalRulesLookup()
				#endif
				rules = try await rulesProvider.rulesForDirectory(parentPath)
			}
			
			let pathComps = pathSoFar.split(separator: "/")
			if let outcome = rules.matchOutcome(relativePathComponents: pathComps, isDirectory: isDirectory) {
				#if DEBUG
				IgnoreDebugMetricsRecorder.recordHierarchicalOutcomeMatch()
				#endif
				lastOutcome = outcome
				switch outcome {
				case .ignore:
					if lockedRules == nil {
						#if DEBUG
						IgnoreDebugMetricsRecorder.recordHierarchicalLock()
						#endif
						lockedRules = rules
					}
				case .allow:
					if lockedRules != nil {
						#if DEBUG
						IgnoreDebugMetricsRecorder.recordHierarchicalUnlock()
						#endif
					}
					lockedRules = nil
				case .noMatch:
					break
				}
			}
		}
		
		return lastOutcome == .ignore
	}
}

/// A simple rules provider that uses a cache and fallback
///
/// Directories are looked up by exact path. One that is missing from the cache
/// does *not* inherit from its nearest cached parent: it gets the fallback's
/// answer, or the root rules if there is no fallback. Supply an entry for every
/// directory below a nested ignore file that you will query, or a fallback that
/// works out the inherited rules.
public final class CachedRulesProvider: HierarchicalIgnoreEvaluator.RulesProvider {
    private let cache: [String: IgnoreRules]
    private let rootRules: IgnoreRules
    private let fallbackProvider: ((String) async throws -> IgnoreRules)?
    
    /// - Parameters:
    ///   - cache: Effective rules keyed by root-relative directory path. An
    ///     entry for the empty string takes precedence over `rootRules`.
    ///   - rootRules: The rules for the root directory.
    ///   - fallbackProvider: Called for each uncached directory other than the
    ///     root. Its results are not stored. It must be safe to call
    ///     concurrently if the evaluator is shared.
    public init(
        cache: [String: IgnoreRules],
        rootRules: IgnoreRules,
        fallbackProvider: ((String) async throws -> IgnoreRules)? = nil
    ) {
        self.cache = cache
        self.rootRules = rootRules
        self.fallbackProvider = fallbackProvider
    }
    
    public func rulesForDirectory(_ directoryPath: String) async throws -> IgnoreRules {
        // Check cache first
        if let cached = cache[directoryPath] {
			#if DEBUG
			IgnoreDebugMetricsRecorder.recordHierarchicalRulesCacheHit()
			#endif
            return cached
        }
        
        // Root directory uses root rules
        if directoryPath.isEmpty {
			#if DEBUG
			IgnoreDebugMetricsRecorder.recordHierarchicalRulesCacheHit()
			#endif
            return rootRules
        }

		#if DEBUG
		IgnoreDebugMetricsRecorder.recordHierarchicalRulesCacheMiss()
		#endif
        
        // Try fallback provider if available
        if let provider = fallbackProvider {
            return try await provider(directoryPath)
        }
        
        // Default to root rules if no specific rules found
        return rootRules
    }
}
