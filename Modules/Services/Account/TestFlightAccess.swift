import Foundation

enum TestFlightAccessServiceError: Error {
    case invalidResponse
}

struct TestFlightAccessResult {
    let alreadySubmitted: Bool
    let status: String
}

/// Single entry point for submitting a TestFlight access request. Goes through
/// the active account backend, so the callable protocol and its idempotency
/// stay server-side on both routes.
enum TestFlightAccessService {
    @MainActor
    static func requestAccess(email: String) async throws -> TestFlightAccessResult {
        try await AccountBackendRouter.shared.current.requestTestFlightAccess(email: email)
    }
}
