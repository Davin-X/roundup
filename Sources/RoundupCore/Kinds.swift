/// The window's groups. Any type in none of the lists is Other / unknown.
public enum Kind: String, CaseIterable, Sendable {
    case photos = "Images"
    case videos = "Videos"
    case documents = "Documents"
    case audio = "Audio"
    case codeData = "Code & data"
    case archives = "Archives"
    case installers = "Apps & installers"
    case other = "Other / unknown"

    public var types: Set<String> {
        switch self {
        case .photos: ["jpg", "jpeg", "jpe", "heic", "heif", "png", "gif", "tif", "tiff", "webp", "avif", "bmp", "jp2", "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2", "svg", "ico", "icns"]
        case .videos: ["mov", "mp4", "m4v", "avi", "mkv", "mts", "webm", "wmv", "mpg", "mpeg", "3gp", "flv"]
        case .documents: ["pdf", "doc", "docx", "pages", "txt", "rtf", "md", "key", "ppt", "pptx", "numbers", "xls", "xlsx", "csv"]
        case .audio: ["mp3", "m4a", "wav", "aiff", "aif", "flac", "aac", "ogg", "opus", "wma", "mid", "midi", "alac"]
        case .codeData: ["html", "htm", "css", "js", "mjs", "cjs", "jsx", "ts", "tsx", "json", "xml", "yaml", "yml", "toml", "ini", "cfg", "conf", "py", "ipynb", "sql", "db", "sqlite", "sqlite3", "sh", "bash", "zsh", "c", "h", "cc", "cpp", "hpp", "java", "kt", "swift", "go", "rs", "php", "rb", "pl", "r", "ps1", "bat", "cmd", "log", "terminal"]
        case .archives: ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst", "cab", "iso"]
        case .installers: ["dmg", "pkg", "mpkg", "exe", "msi", "apk", "deb", "rpm", "appimage", "ipa"]
        case .other: []
        }
    }

    public init(type: String) {
        self = Kind.allCases.first { $0.types.contains(type) } ?? .other
    }
}
