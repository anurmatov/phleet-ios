import Observation

@MainActor
@Observable
final class ActivityModel {
    private let client: ActivityReading
    private var generation = 0
    private var readEpoch = 0
    private var reading: [Int64: Int] = [:]
    private(set) var state = ActivityFeedState(query: ActivityQuery())
    private(set) var details: [Int64: ActivityDetail] = [:]
    private(set) var expanded: Set<Int64> = []
    private(set) var detailFailures: Set<Int64> = []
    private(set) var refreshing = true
    private(set) var loadingMore = false
    private(set) var failed = false

    init(client: ActivityReading) { self.client = client }

    func follow(_ query: ActivityQuery) async {
        generation += 1
        let visit = generation
        if state.query != query {
            state = ActivityFeedState(query: query)
            details = [:]
            expanded = []
        }
        var retry = 1
        while current(visit) {
            refreshing = true
            readEpoch += 1
            do {
                let socket = try await client.open()
                defer { socket.close() }
                try await reconcile(query, visit: visit)
                guard current(visit) else { return }
                failed = false
                refreshing = false

                // The receive pump buffers frames while REST reads the replacement snapshot and
                // expanded cards. Apply only newer revisions after those reads.
                for try await card in socket.frames {
                    guard current(visit) else { return }
                    retry = 1
                    state.apply(card)
                    updateOpenRuns(with: card)
                    if expanded.contains(card.id), card.rev > (details[card.id]?.item?.rev ?? -1) {
                        await loadDetail(card.id)
                    }
                }
            } catch ActivityAccessError.notOwner {
                if current(visit) { clearRestrictedFeed() }
                return
            } catch {
                // Transport failure: retain what was read, but no longer present it as live.
            }
            guard current(visit) else { return }
            failed = true
            refreshing = false
            try? await Task.sleep(for: .seconds(retry))
            retry = min(30, retry * 2)
        }
    }

    private func reconcile(_ query: ActivityQuery, visit: Int) async throws {
        var active: [ActivityItem] = []
        var activeCursor: Int64?
        repeat {
            let page = try await client.page(ActivityQuery(filter: .active, agent: query.agent), before: activeCursor)
            try Task.checkCancellation()
            active += page.items
            activeCursor = page.nextBefore
        } while activeCursor != nil

        var feed: [ActivityItem] = []
        var cursor: Int64?
        if query.filter != .active {
            let oldest = state.oldestLoadedID
            repeat {
                let page = try await client.page(query, before: cursor)
                try Task.checkCancellation()
                feed += page.items
                cursor = page.nextBefore
            } while feed.count < 500 && cursor.map { next in
                oldest.map { next > $0 } ?? false
            } == true
        }
        var snapshot = ActivityFeedState(query: query)
        snapshot.replace(active: active, feed: feed, nextBefore: cursor)

        var updated: [Int64: ActivityDetail] = [:]
        var errors: Set<Int64> = []
        for id in expanded {
            do {
                let detail = try await readDetail(id, prior: details[id])
                updated[id] = detail
                if let item = detail.item { snapshot.apply(item) }
            } catch ActivityAccessError.notOwner {
                throw ActivityAccessError.notOwner
            } catch {
                updated[id] = details[id]
                errors.insert(id)
            }
        }
        guard current(visit) else { return }
        state = snapshot
        details = updated
        detailFailures = errors
    }

    func loadMore() async {
        guard !refreshing, !loadingMore, let before = state.nextBefore else { return }
        let visit = generation
        let epoch = readEpoch
        let query = state.query
        loadingMore = true
        defer { loadingMore = false }
        do {
            let page = try await client.page(query, before: before)
            guard current(visit), epoch == readEpoch, !refreshing, state.nextBefore == before else { return }
            state.append(page)
        } catch ActivityAccessError.notOwner {
            if current(visit) { clearRestrictedFeed() }
        } catch {
            if current(visit) { failed = true }
        }
    }

    func setExpanded(_ id: Int64, _ value: Bool) async {
        guard !refreshing else { return }
        if value {
            expanded.insert(id)
            await loadDetail(id)
        } else {
            expanded.remove(id)
            details.removeValue(forKey: id)
            detailFailures.remove(id)
        }
    }

    private func loadDetail(_ id: Int64) async {
        let visit = generation
        let epoch = readEpoch
        guard reading[id] != epoch else { return }
        reading[id] = epoch
        defer {
            if reading[id] == epoch { reading.removeValue(forKey: id) }
        }
        do {
            for _ in 0..<2 {
                let detail = try await readDetail(id, prior: details[id])
                guard current(visit), epoch == readEpoch, expanded.contains(id), !refreshing else { return }
                details[id] = detail
                detailFailures.remove(id)
                if let item = detail.item { state.apply(item) }
                if (state.cards[id]?.rev ?? -1) <= (detail.item?.rev ?? -1) { break }
            }
        } catch ActivityAccessError.notOwner {
            if current(visit), epoch == readEpoch { clearRestrictedFeed() }
        } catch {
            if current(visit), epoch == readEpoch, expanded.contains(id) { detailFailures.insert(id) }
        }
    }

    private func readDetail(_ id: Int64, prior: ActivityDetail?) async throws -> ActivityDetail {
        var detail = prior ?? ActivityDetail()
        var after = detail.steps.last?.seq ?? -1
        while true {
            let page = try await client.steps(id, after: after)
            try Task.checkCancellation()
            detail.apply(page)
            guard let next = page.nextAfter, next > after else { return detail }
            after = next
        }
    }

    private func updateOpenRuns(with card: ActivityItem) {
        guard card.kind == "turn", let runId = card.runId, let namespace = card.namespace else { return }
        for id in expanded {
            guard let run = state.cards[id], run.kind == "run",
                  run.runId == runId, run.namespace == namespace else { continue }
            details[id]?.applyTurn(card)
        }
    }

    private func clearRestrictedFeed() {
        generation += 1
        state = ActivityFeedState(query: state.query)
        details = [:]
        expanded = []
        failed = true
        refreshing = false
    }

    private func current(_ visit: Int) -> Bool { generation == visit && !Task.isCancelled }
}
