/// The window's groups. Any type in none of the lists is Other.
public enum Kind: String, CaseIterable, Sendable {
    case photos = "Photos"
    case videos = "Videos"
    case documents = "Documents"
    case audio = "Audio"
    case archives = "Archives & installers"
    case other = "Other"

    public var types: Set<String> {
        switch self {
        case .photos: ["jpg", "jpeg", "heic", "heif", "png", "gif", "tif", "tiff", "webp", "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2", "svg"]
        case .videos: ["mov", "mp4", "m4v", "avi", "mkv", "mts"]
        case .documents: ["pdf", "doc", "docx", "pages", "txt", "rtf", "md", "key", "ppt", "pptx", "numbers", "xls", "xlsx", "csv"]
        case .audio: ["mp3", "m4a", "wav", "aiff", "aif", "flac"]
        case .archives: ["zip", "rar", "7z", "tar", "gz", "tgz", "dmg", "pkg", "exe", "msi", "apk"]
        case .other: []
        }
    }

    public init(type: String) {
        self = Kind.allCases.first { $0.types.contains(type) } ?? .other
    }
}
