import Foundation

extension String {
    /// This name as it is shown. Albums and artists without tags are grouped under English words, and the keys and links
    /// of the library are made of them, so they are translated only on screen.
    var shownName: String {
        switch self {
        case "Unknown Artist": String(localized: "Unknown Artist")
        case "Unknown Album": String(localized: "Unknown Album")
        case "Unknown Composer": String(localized: "Unknown Composer")
        case "Various Artists": String(localized: "Various Artists")
        default: self
        }
    }
}
