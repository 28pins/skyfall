import Foundation

// ---------------------------------------------------------------------------
// ShellAccess: what runs commands, and which commands are never typed
//
// Both are nets for mistakes, not a sandbox: a shell has endless ways to
// write the same command. What keeps a coding agent out of a shell is that it
// may not work in terminals, and that in an editor the person clicks for each
// of its steps.
// ---------------------------------------------------------------------------

/// Editors that run code: most have a terminal in their window, the others
/// run what is written in them.
private let editorBundleIds: Set<String> = [
    "com.apple.dt.xcode", "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.vscodium",
    "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "com.google.antigravity", "dev.kiro.desktop",
    "dev.zed.zed", "dev.zed.zed-preview", "com.google.android.studio", "com.panic.nova",
    "com.rstudio.desktop", "org.rstudio.rstudio", "com.rstudio.positron", "org.gnu.emacs", "org.vim.macvim",
]
/// For copies whose identifier is another one. Whole names only: "Code" and
/// "Cursor" are part of many others.
private let editorNames: Set<String> = [
    "xcode", "code", "code - insiders", "visual studio code", "visual studio code - insiders", "vscodium",
    "cursor", "windsurf", "antigravity", "kiro", "trae", "zed", "zed preview", "android studio", "nova",
    "rstudio", "positron", "emacs", "macvim", "intellij idea", "intellij idea ce", "pycharm", "pycharm ce",
    "webstorm", "goland", "clion", "rider", "rubymine", "phpstorm", "rustrover", "datagrip", "dataspell", "fleet",
]

/// True for an editor through which text becomes a running program. An agent
/// may work there while the person watches: every step waits for a click.
public func runsCode(name: String?, bundleId: String?) -> Bool {
    let id = bundleId?.lowercased() ?? ""
    return editorBundleIds.contains(id) || id.hasPrefix("com.jetbrains.")
        || editorNames.contains(name?.trimmingCharacters(in: .whitespaces).lowercased() ?? "")
}

/// Shell text Skyfall will not type, even after a confirmation.
public func isDeniedTypedText(_ text: String) -> Bool {
    // One spelling: a continued line is one line, and any run of blanks is one.
    let shell = text.lowercased()
        .replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\\\n", with: " ")
        .replacingOccurrences(of: "[^\\S\\n]+", with: " ", options: .regularExpression)
    let needles = ["sudo ", "rm -rf", "rm -fr", ":(){", ":() {", "mkfs", "dd if="]
    if needles.contains(where: { shell.contains($0) }) { return true }
    return forcesRecursiveRemoval(shell) || findsAndDeletes(shell) || erasesDisk(shell)
        || runsDownload(shell) || runsSavedDownload(shell) || runsDecoded(shell)
        || shell.contains("osascript") && shell.contains("do shell script")
}

/// `find … -delete` and `find … -exec rm`: everything below a folder, without
/// a question. `-ok` asks for each file.
private func findsAndDeletes(_ shell: String) -> Bool {
    let oneLine = shell.replacingOccurrences(of: "\\;", with: " ").replacingOccurrences(of: "$(", with: "\n")
        .replacingOccurrences(of: ")", with: " ")
    return commands(in: oneLine).contains { words in
        guard commandName(words[0]) == "find" else { return false }
        return words.contains("-delete") || zip(words, words.dropFirst()).contains {
            ["-exec", "-execdir"].contains($0) && commandName($1) == "rm"
        }
    }
}

/// The parts of `diskutil` that empty a disk or a volume.
private func erasesDisk(_ shell: String) -> Bool {
    let verbs = "erasedisk|erasevolume|reformat|zerodisk|randomdisk|secureerase|partitiondisk"
        + "|(apfs|ap) (deletecontainer|deletevolume|deletevolumegroup|erasevolume)"
    return shell.range(of: "\\bdiskutil (quiet )?(\(verbs))\\b", options: .regularExpression) != nil
}

/// The commands of a script as words, without what only leads up to one:
/// "env X=1 bash y" is `bash y`.
private func commands(in shell: String) -> [[String]] {
    shell.split(whereSeparator: { ";|&\n`".contains($0) }).compactMap { command in
        let words = command.split(separator: " ").map(String.init)
            .drop { ["env", "command", "exec", "nohup", "time", "then", "do", "(", "{"].contains($0) || $0.contains("=") }
        return words.isEmpty ? nil : Array(words)
    }
}

/// `rm` with both flags, however they are written: `-r -f`, `-Rfv`,
/// `--recursive --force`, before or after the path.
private func forcesRecursiveRemoval(_ shell: String) -> Bool {
    shell.split(whereSeparator: { ";|&\n()`".contains($0) }).contains { command in
        let words = command.split(separator: " ").map(String.init)
        guard let rm = words.firstIndex(where: { commandName($0) == "rm" }) else { return false }
        // After `--` everything is a path.
        let flags = words[(rm + 1)...].prefix { $0 != "--" }.filter { $0.hasPrefix("-") }
        func has(_ letter: Character, _ long: String) -> Bool {
            flags.contains { $0 == long || !$0.hasPrefix("--") && $0.contains(letter) }
        }
        return has("r", "--recursive") && has("f", "--force")
    }
}

/// What runs a program it is given on its input.
private let interpreters: Set<String> = [
    "sh", "bash", "zsh", "dash", "ksh", "fish", "python", "python3", "perl", "ruby", "node", "osascript",
]

/// A download that is run without being looked at: `curl … | bash`,
/// `bash <(curl …)`, `sh -c "$(curl …)"`, `eval "$(wget …)"`.
private func runsDownload(_ shell: String) -> Bool {
    func matches(_ pattern: String) -> Bool { shell.range(of: pattern, options: .regularExpression) != nil }
    let names = interpreters.sorted().joined(separator: "|")
    if matches("(^|[\\s;|&(/])(\(names)|eval|source|\\.) [^\\n;|]*(<\\(|\\$\\(|`) ?(\\S*/)?(curl|wget)\\b") { return true }
    // A pipe at the end of a line goes on in the next one.
    let joined = shell.replacingOccurrences(of: "\\| ?\\n\\s*", with: "| ", options: .regularExpression)
        .replacingOccurrences(of: "||", with: "\n").replacingOccurrences(of: "&&", with: "\n")
    return joined.split(whereSeparator: { "\n;".contains($0) }).contains { line in
        let parts = line.split(separator: "|")
        guard let from = parts.firstIndex(where: { part in
            part.split(separator: " ").contains { ["curl", "wget"].contains(commandName(String($0))) }
        }) else { return false }
        return parts[(from + 1)...].contains { part in
            // "|& bash", "| env X=1 bash", "| /bin/bash"
            let words = part.split(whereSeparator: { " &)\"'`".contains($0) }).map(String.init)
            let first = words.first { !["env", "command", "exec", "nohup"].contains($0) && !$0.contains("=") }
            return first.map { interpreters.contains(commandName($0)) } ?? false
        }
    }
}

/// A download that is saved and then run: `curl … -o x && sh x`,
/// `wget …/x.sh; chmod +x x.sh; ./x.sh`.
private func runsSavedDownload(_ shell: String) -> Bool {
    /// "x.sh" for `./x.sh`, `"/tmp/x.sh"` and `https://a.b/x.sh?c=d`.
    func fileName(_ word: String) -> String {
        let path = word.trimmingCharacters(in: CharacterSet(charactersIn: "\"'()"))
        return String((path.split(separator: "?").first ?? "").split(separator: "/").last ?? "")
    }
    var saved: Set<String> = []
    // "2>&1" and "&>" are no end of a command.
    let plain = shell.replacingOccurrences(of: "[0-9]?>&[0-9]", with: " ", options: .regularExpression)
        .replacingOccurrences(of: "&>", with: ">")
        .replacingOccurrences(of: "[0-9]?>+ ?", with: " > ", options: .regularExpression)
    for words in commands(in: plain) {
        let name = commandName(words[0])
        if ["curl", "wget"].contains(name) {
            let toFile = name == "curl" ? ["-o", "--output"] : ["-o", "--output-document"]
            for (index, word) in words.enumerated().dropFirst() {
                let next = index + 1 < words.count ? words[index + 1] : ""
                // Lowercased, `-O` is `-o`: what follows is a file or the address.
                if word == ">" || toFile.contains(word) || word.hasPrefix("-") && !word.hasPrefix("--") && word.hasSuffix("o") {
                    saved.insert(fileName(next))
                } else if let equals = word.firstIndex(of: "="), toFile.contains(String(word[..<equals])) {
                    saved.insert(fileName(String(word[word.index(after: equals)...])))
                } else if word.contains("://"), name == "wget" || words.contains("--remote-name") {
                    saved.insert(fileName(word))
                }
            }
            saved.remove("")
        } else if !saved.isEmpty {
            // `./x`, or the first thing `bash -e x` or `bash < x` is given that is no flag.
            if words[0].contains("/"), saved.contains(fileName(words[0])) { return true }
            if interpreters.union(["source", "."]).contains(name.isEmpty ? words[0] : name),
               let script = words.dropFirst().first(where: { !$0.hasPrefix("-") && $0 != "<" }), saved.contains(fileName(script)) {
                return true
            }
        }
    }
    return false
}

/// Hidden text that is decoded and run: `echo … | base64 -d | sh`,
/// `bash -c "$(base64 -d <<< …)"`. Shells only: what goes to Python this way
/// is mostly data (`| python3 -m json.tool`).
private func runsDecoded(_ shell: String) -> Bool {
    guard shell.contains("base64") else { return false }
    let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "fish"]
    /// Split and compared word by word: a pattern for this takes seconds on a long text.
    func decodes(_ text: Substring) -> Bool {
        text.split(whereSeparator: { "|&(`".contains($0) }).contains { command in
            let words = command.split(whereSeparator: { " )\"'`".contains($0) }).map(String.init)
            guard let base64 = words.firstIndex(where: { commandName($0) == "base64" }) else { return false }
            return words[base64...].contains { ["-d", "--decode"].contains($0) }
        }
    }
    let joined = shell.replacingOccurrences(of: "\\| ?\\n\\s*", with: "| ", options: .regularExpression)
        .replacingOccurrences(of: "||", with: "\n").replacingOccurrences(of: "&&", with: "\n")
    return joined.split(whereSeparator: { "\n;".contains($0) }).contains { line in
        guard line.contains("base64") else { return false }
        let parts = line.split(separator: "|")
        if let from = parts.firstIndex(where: decodes), parts[(from + 1)...].contains(where: { part in
            commands(in: String(part)).first.map { shells.contains(commandName($0[0].filter { !")".contains($0) })) } ?? false
        }) { return true }
        // What stands before the first `$(`, `<(` or backquote is given its output.
        guard let opening = ["$(", "<(", "`"].compactMap({ line.range(of: $0)?.lowerBound }).min(),
              let name = commands(in: String(line[..<opening])).last?.first else { return false }
        return (shells.union(["eval", "source"]).contains(commandName(name)) || name == ".") && decodes(line[opening...])
    }
}

/// "rm" for `/bin/rm` and `\rm`.
private func commandName(_ word: String) -> String {
    String(word.split(whereSeparator: { "/\\\"'".contains($0) }).last ?? "")
}
