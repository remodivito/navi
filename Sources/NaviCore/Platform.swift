import Foundation

/// Which computer Navi runs on, for words that differ: what Claude is told
/// and what the user reads. Behaviour differences belong in the shells.
public enum Platform: Sendable, Equatable {
    case mac, windows

    public static var current: Platform {
        #if os(Windows)
        .windows
        #else
        .mac
        #endif
    }

    /// What the user's computer is called: "Mac" or "PC".
    public var computer: String { self == .mac ? "Mac" : "PC" }

    /// The longest command line a program can be started with, in characters, with room to
    /// spare: Windows caps it at 32,767; a Mac's limit is a megabyte, never near.
    public var commandLineLimit: Int { self == .windows ? 30_000 : Int.max }
}
