import Foundation

/// The drag carries immutable identities, never file URLs or authorization data.
struct QueueDrag: Codable {
    let queueID: UUID
    let order: [String]
    let moving: Set<String>

    func offsets(to destination: Int) -> IndexSet? {
        guard !moving.isEmpty, moving.isSubset(of: Set(order)), Set(order).count == order.count,
              destination >= 0, destination <= order.count else { return nil }
        return IndexSet(order.indices.filter { moving.contains(order[$0]) })
    }

    func encoded() throws -> Data { try JSONEncoder().encode(self) }
    static func decode(_ data: Data) throws -> Self { try JSONDecoder().decode(Self.self, from: data) }
}
