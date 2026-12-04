import Foundation

/// A lifecycle action the phone can apply to a Session.
///
/// These mirror the desktop sidebar's menu. Forking is separate because it
/// returns a new Session instead of changing the current one.
enum SessionAction: String, CaseIterable, Identifiable {
    case archive
    case unarchive
    case pin
    case unpin
    case fork

    var id: String { rawValue }

    /// The label shown in the menu.
    var title: String {
        switch self {
        case .archive: return "归档"
        case .unarchive: return "取消归档"
        case .pin: return "置顶"
        case .unpin: return "取消置顶"
        case .fork: return "分叉"
        }
    }

    /// The glyph beside the label.
    var glyph: String {
        switch self {
        case .archive: return "archivebox"
        case .unarchive: return "tray.and.arrow.up"
        case .pin: return "pin"
        case .unpin: return "pin.slash"
        case .fork: return "arrow.triangle.branch"
        }
    }

    /// Whether applying this action is destructive in practice.
    ///
    /// Archiving stops running work, so it is tinted like a warning even though
    /// nothing is deleted.
    var isDestructive: Bool {
        self == .archive
    }
}

/// What one action returned.
struct SessionActionResult: Decodable, Equatable {
    let ok: Bool?
    let archived: Bool?
    let pinned: Bool?
    /// Present for a fork: the new Session's identity.
    let sessionId: String?
}
