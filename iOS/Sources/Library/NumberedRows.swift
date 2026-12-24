import Foundation

/// The rows of a list with their numbers. `Array(items.enumerated())` copies every song each time the list is
/// looked at again, for example when another song starts. With 50,000 songs that costs several frames.
/// This one only keeps the list and looks a song up when its row is shown.
struct NumberedRows<Item: Identifiable>: RandomAccessCollection {
    struct Row: Identifiable {
        let index: Int
        fileprivate let items: [Item]

        var id: Item.ID { items[index].id }
        var item: Item { items[index] }
    }

    private let items: [Item]

    init(_ items: [Item]) { self.items = items }

    var startIndex: Int { 0 }
    var endIndex: Int { items.count }

    subscript(position: Int) -> Row { Row(index: position, items: items) }
}
