import Foundation

/// Metadata only. No thumbnails, decoded images, or wallpaper files live in this queue.
nonisolated struct WallpaperPhotoCandidate: Equatable, Sendable {
    let identifier: String
    let modificationDate: Date?
    let orientation: WallpaperOrientation
    let isScreenshot: Bool

    func skipLogMessage(reason: String) -> String {
        "Skipping Photos asset \(identifier) for wallpaper (\(reason))."
    }
}

// The app target defaults to MainActor; providers use their own actors for Photos/Vision work.
nonisolated protocol WallpaperCandidateProviding: Sendable {
    func candidates(limit: Int, excluding: Set<String>) async -> [WallpaperPhotoCandidate]
    func isUtility(_ candidate: WallpaperPhotoCandidate) async -> Bool?
    func currentCandidates(_ candidates: [WallpaperPhotoCandidate]) async -> [WallpaperPhotoCandidate]
}

@MainActor
final class EligiblePhotoQueue {
    static let capacity = 10
    static let searchLimit = 100
    private let source: any WallpaperCandidateProviding
    private let log: (String) -> Void
    private(set) var ready: [WallpaperPhotoCandidate] = []
    private var refill: Task<Void, Never>?
    private var generation = UUID()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    // Failures are not persisted or retried in this session, unless the asset is edited.
    private var failedVersions: [String: WallpaperPhotoCandidate] = [:]

    init(source: any WallpaperCandidateProviding, log: @escaping (String) -> Void = { debugLog($0) }) {
        self.source = source
        self.log = log
    }

    func invalidate() {
        generation = UUID()
        refill?.cancel()
        refill = nil
        ready.removeAll()
        wakeWaiters()
    }

    func prewarm() {
        guard refill == nil, ready.count < Self.capacity else { return }
        let token = generation
        refill = Task { [weak self] in
            guard let self else { return }
            await search(excluding: Set(ready.map(\.identifier))) { candidate in
                self.ready.append(candidate)
                self.wakeWaiters()
                return self.ready.count < Self.capacity
            }
            guard generation == token else { return }
            refill = nil
            wakeWaiters()
        }
    }

    func take(for orientations: [WallpaperOrientation]) async -> [WallpaperPhotoCandidate] {
        guard !orientations.isEmpty, !Task.isCancelled else { return [] }
        let token = generation
        if ready.isEmpty {
            prewarm()
            // Wake as soon as the first eligible reference is ready, not after filling all ten.
            await withCheckedContinuation { waiters.append($0) }
        }
        guard !Task.isCancelled, token == generation else { return [] }
        let snapshot = ready
        let current = await source.currentCandidates(snapshot)
        guard !Task.isCancelled, token == generation else { return [] }
        let valid = Set(current.map(\.identifier))
        ready.removeAll { snapshot.contains($0) && !valid.contains($0.identifier) }
        let selected = Self.select(for: orientations, from: &ready, valid: valid)
        if !selected.isEmpty { prewarm() }
        return selected
    }

    /// Manual changes with no schedule search only for the displays in this request.
    func selectOnDemand(for orientations: [WallpaperOrientation]) async -> [WallpaperPhotoCandidate] {
        guard !orientations.isEmpty else { return [] }
        let limit = min(orientations.count, Self.capacity)
        var candidates: [WallpaperPhotoCandidate] = []
        await search(excluding: []) { candidate in
            candidates.append(candidate)
            return candidates.count < limit
        }
        guard !Task.isCancelled, !candidates.isEmpty else { return [] }
        let current = await source.currentCandidates(candidates)
        guard !Task.isCancelled else { return [] }
        return Self.select(for: orientations, from: &candidates, valid: Set(current.map(\.identifier)))
    }

    private func search(excluding: Set<String>, accept: (WallpaperPhotoCandidate) -> Bool) async {
        guard !Task.isCancelled else { return }
        let deadline = Date().addingTimeInterval(20)
        let candidates = await source.candidates(limit: Self.searchLimit, excluding: excluding)
        for candidate in candidates {
            guard !Task.isCancelled, Date() < deadline else { return }
            if candidate.isScreenshot {
                log(candidate.skipLogMessage(reason: "screenshot"))
                continue
            }
            guard failedVersions[candidate.identifier] != candidate else { continue }
            let utility = await source.isUtility(candidate)
            guard !Task.isCancelled else { return }
            switch utility {
            case true?:
                log(candidate.skipLogMessage(reason: "Vision classified it as a utility image"))
            case false?:
                guard accept(candidate) else { return }
            case nil:
                failedVersions[candidate.identifier] = candidate
            }
        }
    }

    private static func select(for orientations: [WallpaperOrientation], from candidates: inout [WallpaperPhotoCandidate],
                               valid: Set<String>) -> [WallpaperPhotoCandidate] {
        var selected: [WallpaperPhotoCandidate] = []
        for orientation in orientations {
            let available = candidates.indices.filter { valid.contains(candidates[$0].identifier) }
            if let fallbackIndex = available.first {
                let index = available.first { orientation == .square || candidates[$0].orientation == orientation } ?? fallbackIndex
                selected.append(candidates.remove(at: index))
            } else if let fallback = selected.first {
                // A small eligible library can still serve every display.
                selected.append(fallback)
            }
        }
        return selected
    }

    private func wakeWaiters() {
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }
}
