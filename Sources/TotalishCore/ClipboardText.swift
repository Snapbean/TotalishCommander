import Foundation

/// The text "Copy Name" and "Copy Full Path" put on the clipboard: one file per line, in the order given,
/// with no line break after the last one (a single file is just its name or path, as from Finder).
public enum ClipboardText {
    /// The files' names, without their folders.
    public static func names(of files: [URL]) -> String {
        files.map(\.lastPathComponent).joined(separator: "\n")
    }

    /// The files' full paths as the app writes them: "/Users/mira/a.txt" on this Mac, "workserver:/home/mira/a.txt"
    /// on a remote machine. A file inside an archive is the archive's path followed by the path inside it,
    /// "/Users/mira/a.zip/docs/b.txt".
    public static func paths(of files: [URL]) -> String {
        files.map(\.displayPath).joined(separator: "\n")
    }
}
