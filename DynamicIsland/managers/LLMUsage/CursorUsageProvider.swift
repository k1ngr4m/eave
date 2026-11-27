import Foundation

/// What the Cursor card needs from the quota endpoints. A protocol so tests
/// can supply a reading without touching the signed-in session's credentials.
protocol CursorQuotaFetching {
    func fetchLimits() async -> CursorQuotaLimits
}

extension CursorQuotaClient: CursorQuotaFetching {}

struct CursorUsageProvider: UsageProvider {
    let id: ProviderID = .cursor
    let root: URL
    let quotaClient: any CursorQuotaFetching

    init(root: URL = CursorTranscriptReader.defaultRoot,
         session: URLSession = URLSession(configuration: .ephemeral),
         quotaClient: (any CursorQuotaFetching)? = nil) {
        self.root = root
        self.quotaClient = quotaClient ?? CursorQuotaClient(session: session)
    }

    func fetchSnapshot(now: Date) async throws -> UsageSnapshot {
        let quota = await quotaClient.fetchLimits()
        // Quota needs a signed-in session; the local transcripts do not. Either
        // one alone is enough to show the card.
        let hasLogs = FileManager.default.fileExists(atPath: root.path)
        guard !quota.isEmpty || hasLogs else {
            throw UsageError.notConfigured("Cursor quota unavailable")
        }
        var snapshot = hasLogs
            ? CursorTranscriptReader.aggregate(files: CursorTranscriptReader.transcriptFiles(under: root), now: now)
            : UsageSnapshot()
        if let limit = quota.cursorModels { snapshot.sessionLimit = limit }
        if let limit = quota.otherModels { snapshot.weekLimit = limit }
        if !hasLogs { snapshot.lastUpdated = now }
        return snapshot
    }
}
