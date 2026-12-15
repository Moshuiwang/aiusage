import Foundation
import AIUsageMenuBarCore

/// Shared by successive visits to the popover, never written to disk.
@MainActor
final class PlanValueCache {
    private var owner: MenuBarRuntimeConfig?
    private var entry: (date: Date, response: PlanValueResponse)?
    private var request: Task<PlanValueResponse, Error>?
    private var generation = 0

    func invalidate() {
        generation += 1
        request?.cancel()
        request = nil
        entry = nil
        owner = nil
    }

    func snapshot(for config: MenuBarRuntimeConfig?, at now: Date) -> PlanValueResponse? {
        guard config == owner, let entry,
              (0..<86400).contains(now.timeIntervalSince(entry.date)) else { return nil }
        return entry.response
    }

    func load(for config: MenuBarRuntimeConfig, at now: Date,
              fetch: @escaping @MainActor () async throws -> PlanValueResponse) async throws -> PlanValueResponse {
        if config != owner { invalidate(); owner = config }
        if let entry, (0..<300).contains(now.timeIntervalSince(entry.date)),
           [0.0, 8 * 3600.0].allSatisfy({ offset in
               floor((now.timeIntervalSince1970 + offset) / 86400) ==
               floor((entry.date.timeIntervalSince1970 + offset) / 86400)
           }) {
            return entry.response
        }
        let version = generation
        if let request {
            let result = try await request.value
            guard version == generation else { throw CancellationError() }
            return result
        }
        let task = Task { try await fetch() }
        request = task
        defer { if version == generation { request = nil } }
        do {
            let response = try await task.value
            guard version == generation else { throw CancellationError() }
            entry = (now, response)
            return response
        } catch {
            if version == generation, Self.denied(error) { invalidate() }
            throw error
        }
    }

    static func denied(_ error: Error) -> Bool {
        guard case MobileSummaryClientError.statusCode(let code) = error else { return false }
        return code == 401 || code == 403
    }
}
