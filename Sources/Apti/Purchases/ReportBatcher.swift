import CryptoKit
import Foundation

/// A transactions report waiting on disk to be sent. Written before the first
/// try, so a report survives the app being closed.
struct OutboxReport: Codable, Sendable, Equatable, Identifiable {
    let id: UUID
    let profileId: String
    let source: RequestSource
    let environment: WireEnvironment
    let items: [ReportItem]
    let idempotencyKey: String
    let createdAt: Date
}

/// How a report's `Idempotency-Key` is made.
enum ReportKeyStyle: Sendable {
    /// `tx-<profile id>-<transaction id>`: one key per purchase, in every retry.
    case purchase
    /// `restore-<profile id>-<restore id>-<batch>`: a new key per restore, so each records its claim.
    case restore(UUID)
    /// `snap-<sha256 of profile id, source and the batch's sorted ids>`: a batch
    /// built again from the same transactions gets the same key.
    case snapshot
}

/// Splits report items into requests the server takes: one environment per
/// request, sorted by transaction id, at most 200 positions and 1 MB of body.
enum ReportBatcher {
    static let maxItems = 200
    static let maxBodyBytes = 1_000_000

    static func reports(
        for items: [ReportItem],
        source: RequestSource,
        profileId: String,
        keyStyle: ReportKeyStyle,
        now: Date,
        makeUUID: () -> UUID
    ) -> [OutboxReport] {
        var reports: [OutboxReport] = []
        var batchIndex = 0
        for environment in [WireEnvironment.production, .sandbox] {
            let group = items.filter { $0.environment == environment }.sorted(by: isOrderedBefore)
            for batch in chunks(group) {
                reports.append(OutboxReport(
                    id: makeUUID(),
                    profileId: profileId,
                    source: source,
                    environment: environment,
                    items: batch,
                    idempotencyKey: key(keyStyle, profileId: profileId, source: source, batch: batch, index: batchIndex),
                    createdAt: now
                ))
                batchIndex += 1
            }
        }
        return reports
    }

    /// The snapshot key of `batch`; also used when a snapshot batch is split again.
    static func snapshotKey(profileId: String, source: RequestSource, batch: [ReportItem]) -> String {
        let ids = batch.map(\.transactionId).joined(separator: ",")
        let digest = SHA256.hash(data: Data("\(profileId)|\(source.rawValue)|\(ids)".utf8))
        return "snap-" + digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Transaction ids compare as numbers when both are numbers, else as strings.
    static func isOrderedBefore(_ lhs: ReportItem, _ rhs: ReportItem) -> Bool {
        if let left = UInt64(lhs.transactionId), let right = UInt64(rhs.transactionId) {
            return left < right
        }
        return lhs.transactionId < rhs.transactionId
    }
}

private extension ReportBatcher {
    /// Fixed JSON around the positions, and around each JWS.
    static let envelopeBytes = 64
    static let perItemBytes = 12

    static func chunks(_ items: [ReportItem]) -> [[ReportItem]] {
        var chunks: [[ReportItem]] = []
        var current: [ReportItem] = []
        var size = envelopeBytes
        for item in items {
            let itemSize = item.jws.utf8.count + perItemBytes
            if !current.isEmpty, current.count == maxItems || size + itemSize > maxBodyBytes {
                chunks.append(current)
                current = []
                size = envelopeBytes
            }
            current.append(item)
            size += itemSize
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    static func key(_ style: ReportKeyStyle, profileId: String, source: RequestSource, batch: [ReportItem], index: Int) -> String {
        switch style {
        case .purchase:
            return "tx-\(profileId)-\(batch.first?.transactionId ?? "")"
        case .restore(let restoreId):
            return "restore-\(profileId)-\(restoreId.uuidString.lowercased())-\(index)"
        case .snapshot:
            return snapshotKey(profileId: profileId, source: source, batch: batch)
        }
    }
}
