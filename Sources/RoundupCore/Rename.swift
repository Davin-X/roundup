/// The window's New name field: empty keeps names, text with `{` is a template, plain text gets `-{n}`.
public func template(forNewName text: String) -> String? {
    text.isEmpty ? nil : text.contains("{") ? text : text + "-{n}"
}

func checkTemplate(_ template: String) throws {
    guard template.contains("{name}") || template.contains("{n}") else { throw RoundupError.badTemplate(template) }
}

/// Renders `template` for `name`, the `n`th of `count` files going to one destination.
func render(_ template: String, name: String, n: Int, count: Int) -> String {
    let (base, ext) = splitName(name)
    let number = String(n)
    let padded = String(repeating: "0", count: String(count).count - number.count) + number
    let tokens = ["{name}": base, "{ext}": ext, "{n}": padded]
    // One pass, so a `{n}` inside an original name is never replaced.
    var out = ""
    var rest = Substring(template)
    outer: while !rest.isEmpty {
        for (token, value) in tokens where rest.hasPrefix(token) {
            out += value
            rest = rest.dropFirst(token.count)
            continue outer
        }
        out.append(rest.removeFirst())
    }
    return template.contains("{ext}") ? out : out + ext
}

/// The name typed for `original`, which always keeps its extension. Empty gives the original back; nil is not a usable name.
public func newName(_ original: String, typed: String) -> String? {
    let ext = splitName(original).ext
    var base = typed.trimmingCharacters(in: .whitespaces)
    if !ext.isEmpty, base.lowercased().hasSuffix(ext.lowercased()) {
        base = String(base.dropLast(ext.count)).trimmingCharacters(in: .whitespaces)
    }
    if base.isEmpty { return original }
    do { try checkName(base + ext, source: original) } catch { return nil }
    return base + ext
}

/// A generated name must be usable as one file name.
func checkName(_ name: String, source: String) throws {
    guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0"), name.utf8.count <= 255 else {
        throw RoundupError.badName(source: source, name: name)
    }
}
