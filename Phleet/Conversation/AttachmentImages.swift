import Foundation
import Observation
import UIKit

/// The bytes of the attachments in one thread, read when a row that shows one comes on screen.
///
/// In memory only, and only the most recent few: an attachment is read again from the server when it
/// is needed again. An image this phone has just sent is kept from the upload, so its own row
/// shows it without a download.
@MainActor
@Observable
final class AttachmentImages {

    enum State: Equatable, Sendable {
        case loading
        case loaded(Data)
        /// A transient read failure.
        case failed
        /// The server says the bytes are no longer available.
        case gone
    }

    /// Keep the most recent entries, within a separate byte budget for larger files.
    nonisolated static let limit = 24
    private static let byteBudget = 24 * 1024 * 1024
    private static let maxAttachmentBytes = 8 * 1024 * 1024

    // A decoded thumbnail can outlive the original bytes. Opening it reloads those on demand.
    private let thumbnails: NSCache<NSString, UIImage>
    private let fetch: (String) async throws -> Data

    private(set) var states: [String: State] = [:]
    private var order: [String] = []
    private var expired: Set<String> = []

    init(thumbnails: NSCache<NSString, UIImage> = NSCache(), fetch: @escaping (String) async throws -> Data) {
        self.thumbnails = thumbnails
        self.fetch = fetch
        thumbnails.countLimit = Self.limit
        thumbnails.totalCostLimit = Self.byteBudget
    }

    func thumbnail(for id: String, pixels: Int) -> UIImage? {
        guard !expired.contains(id) else { return nil }
        return thumbnails.object(forKey: "\(pixels):\(id)" as NSString)
    }

    func storeThumbnail(_ image: UIImage, for id: String, pixels: Int) {
        guard !expired.contains(id), let cg = image.cgImage else { return }
        let cost = cg.bytesPerRow * cg.height
        guard cost <= Self.byteBudget else { return }
        thumbnails.setObject(image, forKey: "\(pixels):\(id)" as NSString, cost: cost)
    }

    func state(for attachmentId: String) -> State? {
        expired.contains(attachmentId) ? .gone : states[attachmentId]
    }

    func data(for attachmentId: String) -> Data? {
        if case .loaded(let data)? = states[attachmentId] { return data }
        return nil
    }

    /// Keeps bytes this phone already holds, under the identifier the server gave them.
    func store(_ data: Data, for attachmentId: String) {
        guard !expired.contains(attachmentId) else { return }
        set(.loaded(data), for: attachmentId)
    }

    /// Reads one attachment, unless it is here or on its way. A failed read is tried again the next
    /// time it is asked for.
    func load(_ attachmentId: String) async {
        switch state(for: attachmentId) {
        case .loaded?, .loading?, .gone?:
            return
        case .failed?, nil:
            break
        }
        set(.loading, for: attachmentId)
        do {
            let data = try await fetch(attachmentId)
            guard !Task.isCancelled else {
                set(.failed, for: attachmentId)
                return
            }
            set(data.count <= Self.maxAttachmentBytes ? .loaded(data) : .failed, for: attachmentId)
        } catch let error as FleetAPIError {
            switch error {
            case .refused(_, 410, _), .unexpectedStatus(410):
                // Expiration belongs to the thread, not the bounded byte cache.
                expired.insert(attachmentId)
                states[attachmentId] = nil
                order.removeAll { $0 == attachmentId }
            default:
                set(.failed, for: attachmentId)
            }
        } catch {
            set(.failed, for: attachmentId)
        }
    }

    private func set(_ state: State, for attachmentId: String) {
        order.removeAll { $0 == attachmentId }
        order.append(attachmentId)
        states[attachmentId] = state
        var bytes = order.reduce(0) { $0 + (data(for: $1)?.count ?? 0) }
        while order.count > Self.limit || bytes > Self.byteBudget {
            // An in-flight read is still serving its row.
            guard let index = order.firstIndex(where: { $0 != attachmentId && states[$0] != .loading }) else { break }
            let evicted = order.remove(at: index)
            bytes -= data(for: evicted)?.count ?? 0
            states[evicted] = nil
        }
    }
}
