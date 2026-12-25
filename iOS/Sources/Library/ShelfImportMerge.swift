import Foundation
import SonoKeepCore

/// A Discogs file read a second time. Its copies are already on the shelf, and somebody may have graded them, written
/// notes or linked songs by hand since. All of that stays: the file only fills what is still empty.
struct ShelfImportMerge {
    /// The copies to save: new ones, and those of the shelf that got something from the file.
    private(set) var editions: [PhysicalEdition] = []
    private(set) var linksByEditionID: [UUID: [PhysicalEditionLink]] = [:]
    private(set) var newCount = 0
    private(set) var newLinkedCount = 0
    private(set) var knownCount = 0

    init(imported: DiscogsCollectionImportResult, shelf: [PhysicalEdition], links: [UUID: [PhysicalEditionLink]]) {
        let known = Dictionary(shelf.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let found = Dictionary(grouping: imported.links, by: \.editionID)
        for edition in imported.editions {
            let newLinks = found[edition.id] ?? []
            guard let kept = known[edition.id] else {
                newCount += 1
                if !newLinks.isEmpty { newLinkedCount += 1 }
                editions.append(edition)
                linksByEditionID[edition.id] = newLinks
                continue
            }
            knownCount += 1
            let keptLinks = links[edition.id] ?? []
            var next = Self.filled(kept, from: edition)
            let takesLinks = kept.albumKey == nil && keptLinks.isEmpty && !newLinks.isEmpty
            if takesLinks { next.albumKey = edition.albumKey }
            guard next != kept else { continue }
            next.updatedAt = edition.updatedAt
            editions.append(next)
            linksByEditionID[edition.id] = takesLinks ? newLinks : keptLinks
        }
    }

    private static func filled(_ kept: PhysicalEdition, from file: PhysicalEdition) -> PhysicalEdition {
        var next = kept
        next.discogsReleaseID = kept.discogsReleaseID ?? file.discogsReleaseID
        next.formatDescription = kept.formatDescription ?? file.formatDescription
        next.label = kept.label ?? file.label
        next.catalogNumber = kept.catalogNumber ?? file.catalogNumber
        next.barcode = kept.barcode ?? file.barcode
        next.country = kept.country ?? file.country
        next.releaseYear = kept.releaseYear ?? file.releaseYear
        if kept.matrixRunout.isEmpty { next.matrixRunout = file.matrixRunout }
        next.mediaGrade = kept.mediaGrade ?? file.mediaGrade
        next.sleeveGrade = kept.sleeveGrade ?? file.sleeveGrade
        next.acquiredOn = kept.acquiredOn ?? file.acquiredOn
        next.storageLocation = kept.storageLocation ?? file.storageLocation
        next.notes = kept.notes ?? file.notes
        next.rating = kept.rating ?? file.rating
        next.collectionFolder = kept.collectionFolder ?? file.collectionFolder
        return next
    }
}
