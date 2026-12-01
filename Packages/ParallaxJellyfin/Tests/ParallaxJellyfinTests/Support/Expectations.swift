import ParallaxCore
import Testing

/// Expects `body` to throw `expected`. `AppError` is not `Equatable`, so two errors are the same
/// when their diagnostic descriptions are.
func expectAppError<T>(
    _ expected: AppError,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ body: () async throws -> T
) async {
    do {
        _ = try await body()
        Issue.record("expected \(expected.diagnosticDescription), nothing was thrown", sourceLocation: sourceLocation)
    } catch let error as AppError {
        #expect(error.diagnosticDescription == expected.diagnosticDescription, sourceLocation: sourceLocation)
    } catch {
        Issue.record("expected \(expected.diagnosticDescription), got \(error)", sourceLocation: sourceLocation)
    }
}
