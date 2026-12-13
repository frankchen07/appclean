import Foundation

/// The only way anything leaves its original location. Implementations must move to Trash, never delete.
public protocol Trasher: Sendable {
    /// Returns where the item landed in the Trash, when the system reports it.
    func trash(_ url: URL) throws -> URL?
}

public struct FileManagerTrasher: Trasher {
    public init() {}

    public func trash(_ url: URL) throws -> URL? {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return resulting as URL?
    }
}
