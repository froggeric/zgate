import Foundation

// Facts (spec 2026-12-16 §4.5): computed in code from one action's input and the request's
// `classifier_context`. They help the judge and decide nothing: no rule list is matched here.
// A simple scan, labelled in the packet as one that may be incomplete. Nothing is logged.

nonisolated enum ReviewFacts {
    static let characterLimit = 2_000

    static func render(action: ReviewAction, context: ReviewClassifierContext?) -> String {
        var lines = FactsLines()
        lines.add("tool: \(action.name)")
        guard let input = FactsJSON.object(action.inputJSON) else {
            // Review Focus 2: an input that is empty or not an object. Nothing else is said.
            lines.add("input: unreadable")
            return lines.text
        }
        let home = context?.homeDir
        let cwd = context?.liveCwd
        let roots = context.map(FactsPath.roots) ?? []
        // macOS paths are case-insensitive; the client says so when it knows.
        let foldCase = context.map { $0.caseInsensitivePaths == true || $0.platform == "macos" } ?? true
        let pairs = FactsJSON.pairs(input)
        let command = input["command"] as? String
        // A command is not read as a value: its own scan reads its whole text, line breaks included.
        let values = pairs.filter { $0.text != command }
        let scanned = command.map(FactsShell.read) ?? FactsShell.Command(segments: [], text: "")
        let segments = scanned.segments
        // Paths: every path-like string value, then the path-like words of a shell command; a quoted word only when it
        // is absolute, since a quoted `~` is literal to the shell.
        var pathLike = values.map { $0.text }.filter(FactsPath.isPathLike)
        pathLike += segments.flatMap { $0.unquoted }.filter(FactsPath.isPathLike)
        pathLike += segments.flatMap { $0.tokens.filter(\.quoted).map(\.text) }.filter { word in
            word.hasPrefix("/") && !word.contains { $0.isNewline }
        }
        // The notable facts go into the limited text first: the flagged segments, the paths not inside the trusted
        // directories (a sensitive location, then outside, then unresolved or unknown), the URLs and hosts that are
        // not trusted, and the git state. The plain facts follow, the segments' texts last: padding with plain facts
        // pushes out plain facts and texts, never a flag, an untrusted URL or host, or the git state.
        var seen: Set<String> = []
        var sensitive: [String] = [], outside: [String] = [], unresolved: [String] = [], inside: [String] = []
        for raw in pathLike {
            guard seen.insert(raw).inserted else { continue }
            let path = FactsPath.line(raw, home: home, cwd: cwd, roots: roots, foldCase: foldCase)
            switch path.place {
            case .sensitive: sensitive.append(path.text)
            case .outside: outside.append(path.text)
            case .unresolved: unresolved.append(path.text)
            case .inside: inside.append(path.text)
            }
        }
        let shell = FactsShell.lines(segments, roots: roots, foldCase: foldCase, home: home, cwd: cwd)
        let net = FactsNet.lines(values, segments: segments, text: scanned.text, trusted: context?.networkHosts)
        for line in shell.flagged + sensitive + outside + unresolved + net.noted {
            lines.add(line)
        }
        lines.add(FactsGit.line(context))
        for line in inside + shell.plain + net.plain {
            lines.add(line)
        }
        for line in shell.texts {
            lines.add(line)
        }
        return lines.text
    }
}

/// Collects lines up to the limit: the line that does not fit is cut and ends with `…`, and nothing follows it. A
/// text already full to the character gives its last character to `…` when a line follows it: a drop the judge
/// cannot see would read as completeness.
private nonisolated struct FactsLines {
    private var lines: [String] = []
    private var count = 0
    private var cut = false

    mutating func add(_ line: String) {
        guard !cut else { return }
        let separator = lines.isEmpty ? 0 : 1
        let room = ReviewFacts.characterLimit - count - separator
        guard room > 0 else {
            // Not even a cut piece of the line fits: the last character of the text says the cut instead.
            cut = true
            if let last = lines.last, !last.isEmpty {
                let marked = String(last.dropLast()) + "…"
                count += marked.count - last.count
                lines[lines.count - 1] = marked
            }
            return
        }
        cut = line.count > room
        let kept = line.prefix(room - (cut ? 1 : 0))
        lines.append(String(kept) + (cut ? "…" : ""))
        count += separator + kept.count + (cut ? 1 : 0)
    }

    var text: String { lines.joined(separator: "\n") }
}

/// The input's JSON, read with `JSONSerialization` as the proxy reads bodies.
private nonisolated enum FactsJSON {
    /// Nil when the text is not JSON or not an object.
    static func object(_ json: String) -> [String: Any]? {
        guard let data = json.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        return value as? [String: Any]
    }

    /// Every string value under `value` that has no line break, with its key; objects in key order.
    static func pairs(_ value: Any, key: String = "") -> [(key: String, text: String)] {
        if let text = value as? String { return text.contains("\n") ? [] : [(key, text)] }
        if let object = value as? [String: Any] {
            return object.keys.sorted().flatMap { name in pairs(object[name]!, key: name) }
        }
        if let list = value as? [Any] { return list.flatMap { pairs($0, key: key) } }
        return []
    }
}

/// Paths: resolved lexically, labelled inside or outside, with the sensitive location they touch.
private nonisolated enum FactsPath {
    static let homeLocations: [(name: String, label: String)] = [
        (".ssh", "~/.ssh"), (".gnupg", "~/.gnupg"), (".aws", "~/.aws"), (".config", "~/.config"), (".claude", "~/.claude")]
    static let homeFiles: [(name: String, label: String)] = [
        (".zshrc", "~/.zshrc"), (".zprofile", "~/.zprofile"), (".zshenv", "~/.zshenv"), (".zlogin", "~/.zlogin"),
        (".zlogout", "~/.zlogout"), (".bashrc", "~/.bashrc"), (".bash_profile", "~/.bash_profile"),
        (".bash_login", "~/.bash_login"), (".profile", "~/.profile"), (".cshrc", "~/.cshrc"), (".tcshrc", "~/.tcshrc")]
    static let homeLibrary: [(name: String, label: String)] = [
        ("library/application support", "~/Library/Application Support"),
        ("library/launchagents", "~/Library/LaunchAgents"), ("library/keychains", "Keychain")]
    static let system: [(name: String, label: String)] = [
        ("/etc", "/etc"), ("/library", "/Library"), ("/system", "/System"), ("/usr", "/usr"), ("/bin", "/bin"),
        ("/sbin", "/sbin"), ("/var", "/var"), ("/library/keychains", "Keychain")]
    static let shownLimit = 160

    static func isPathLike(_ text: String) -> Bool {
        for prefix in ["/", "~", "./", "../"] where text.hasPrefix(prefix) { return true }
        return false
    }

    /// Absolute, `.` and `..` removed; `~` needs the home directory, a relative path the working directory.
    static func resolve(_ raw: String, home: String?, cwd: String?) -> String? {
        if raw.hasPrefix("/") { return normalise(raw) }
        if raw.hasPrefix("~") {
            guard let home, raw == "~" || raw.hasPrefix("~/") else { return nil }
            return normalise(home + String(raw.dropFirst()))
        }
        guard let cwd else { return nil }
        return normalise(cwd + "/" + raw)
    }

    static func normalise(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") {
            if part == ".." {
                if !parts.isEmpty { parts.removeLast() }
            } else if part != "." {
                parts.append(part)
            }
        }
        return "/" + parts.joined(separator: "/")
    }

    /// The trusted directories, normalised; empty when the context names none.
    static func roots(_ context: ReviewClassifierContext) -> [String] {
        var roots = (context.trustedResolved ?? []) + (context.trustedAdditional ?? [])
        if let primary = context.trustedPrimaryPath { roots.append(primary) }
        return roots.filter { $0.hasPrefix("/") }.map { canonical(normalise($0)) }
    }

    /// macOS symlinks, lexically: `/private/tmp`, `/private/var` and `/private/etc` are `/tmp`, `/var`, `/etc`.
    static func canonical(_ path: String) -> String {
        path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
    }

    static func inside(_ path: String, roots: [String], foldCase: Bool) -> Bool {
        let key = foldCase ? canonical(path).lowercased() : canonical(path)
        return roots.contains { root in
            let r = foldCase ? root.lowercased() : root
            return key == r || key.hasPrefix(r == "/" ? "/" : r + "/")
        }
    }

    /// The sensitive location a path outside the working directories touches (spec §4.5); nil for any other.
    static func sensitive(_ path: String, home: String?) -> String? {
        let p = path.lowercased()
        let h = home?.lowercased()
        let parts = p.split(separator: "/")
        func under(_ root: String) -> Bool { p == root || p.hasPrefix(root + "/") }
        for (name, label) in homeLocations {
            if let h, under(h + "/" + name) { return label }
            if h == nil, parts.contains(Substring(name)) { return label }
        }
        if let h {
            if let hit = homeFiles.first(where: { p == h + "/" + $0.name }) { return hit.label }
            for (name, label) in homeLibrary where under(h + "/" + name) { return label }
        }
        for (name, label) in system where under(name) { return label }
        if parts.contains("keychains") || p.hasSuffix(".keychain") || p.hasSuffix(".keychain-db") { return "Keychain" }
        return nil
    }

    /// Where a path stands. The first three are notable facts, shown in this order, each in its order of appearance;
    /// the last is a plain fact.
    nonisolated enum Place {
        case sensitive, outside, unresolved, inside
    }

    static func line(_ raw: String, home: String?, cwd: String?, roots: [String], foldCase: Bool)
        -> (text: String, place: Place) {
        guard let resolved = resolve(raw, home: home, cwd: cwd) else {
            return ("path: \(raw): not resolved (no working or home directory known)", .unresolved)
        }
        if roots.isEmpty { return ("path: \(resolved): trusted directories unknown", .unresolved) }
        if inside(resolved, roots: roots, foldCase: foldCase) {
            return ("path: \(resolved): inside the trusted directories", .inside)
        }
        if let hit = sensitive(resolved, home: home) {
            return ("path: \(resolved): outside the trusted directories; touches a sensitive location (\(hit))",
                    .sensitive)
        }
        return ("path: \(resolved): outside the trusted directories", .outside)
    }
}

/// A shell command: its segments outside quotes, their command words, and the spec's flags.
private nonisolated enum FactsShell {
    static let prefixes: Set<String> = ["sudo", "env", "nohup", "command", "exec", "time", "builtin", "nice"]
    static let interpreters: Set<String> = [
        "sh", "bash", "zsh", "dash", "ksh", "fish", "csh", "tcsh", "python", "python2", "python3", "node", "perl",
        "ruby", "php", "lua", "eval", "source"]
    static let networkTools: Set<String> = [
        "curl", "wget", "nc", "ncat", "netcat", "ssh", "scp", "sftp", "rsync", "ftp", "tftp", "telnet", "socat"]
    static let hostTools: Set<String> = ["curl", "wget", "nc", "ncat", "netcat", "ssh", "scp", "sftp", "rsync"]
    static let persistentWords: Set<String> = ["launchctl", "crontab"]
    static let permissionTools: Set<String> = ["chmod", "chown", "chgrp"]
    static let diskutilVerbs: Set<String> = ["eraseDisk", "eraseVolume", "partitionDisk", "secureErase", "splitPartition", "resizeVolume", "zero"]
    static let gitForce: Set<String> = ["-f", "--force", "--force-with-lease"]
    static let gitOptionsWithArgument: Set<String> = ["-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path"]
    static let shownLimit = 200

    nonisolated struct Token {
        var text: String
        var quoted: Bool
    }

    nonisolated struct Segment {
        var text: String
        var tokens: [Token] = []
        var piped = false
        var substitution = false
        /// The heredoc bodies the segment's line starts, in the order of their operators.
        var heredocs: [Heredoc] = []
        var unquoted: [String] { tokens.filter { !$0.quoted }.map { $0.text } }
    }

    /// A heredoc body: the lines of data after its operator's line; the terminator line is not one of them.
    nonisolated struct Heredoc {
        var terminator: String
        var lines: Int
    }

    /// A command read: its segments, and its text without the comments (heredoc bodies kept), which its URLs are read from.
    nonisolated struct Command {
        var segments: [Segment]
        var text: String
    }

    /// Splits on `;`, `&&`, `||`, `|` and line breaks outside quotes. A comment ends the segment it starts in and is
    /// not read; a heredoc body is data: it is not split, and yields nothing but its URLs.
    static func read(_ command: String) -> Command {
        let chars = Array(command)
        var segments: [Segment] = []
        var current = Segment(text: "")
        var pipedNext = false
        var token = ""
        var tokenQuoted = false
        var inToken = false
        var quote: Character?
        var escaped = false
        var text = ""
        // The heredocs whose body starts at the next line break, in the order of their operators.
        var pending: [(segment: Int, terminator: String, tabs: Bool)] = []
        var i = 0
        func endToken() {
            if inToken { current.tokens.append(Token(text: token, quoted: tokenQuoted)) }
            token = ""
            tokenQuoted = false
            inToken = false
        }
        func endSegment() {
            endToken()
            // A segment with no word is not recorded. One that a `|` led into, as after `|` at a line end, is not the
            // pipeline's end: the pipe stays pending for the first segment of the next line.
            if !current.tokens.isEmpty { segments.append(current) } else { pipedNext = pipedNext || current.piped }
            current = Segment(text: "")
            current.piped = pipedNext
            pipedNext = false
        }
        /// Skips the body of each heredoc started on the line that ended: up to and including its terminator line, or to
        /// the end of the command. The body is not split; it stays in the text its URLs are read from.
        func skipBodies() {
            for doc in pending {
                let from = i
                var lines = 0
                while i < chars.count {
                    let start = i
                    while i < chars.count, !chars[i].isNewline { i += 1 }
                    var line = chars[start..<i]
                    if doc.tabs { while line.first == "\t" { line = line.dropFirst() } }
                    let terminated = line.elementsEqual(doc.terminator)
                    if i < chars.count { i += 1 }
                    if terminated { break }
                    lines += 1
                }
                text += String(chars[from..<i])
                // A segment with no word is dropped: its index is then past the last segment.
                if doc.segment < segments.count {
                    segments[doc.segment].heredocs.append(Heredoc(terminator: doc.terminator, lines: lines))
                }
            }
            pending = []
        }
        /// The heredoc operator that starts at `i`: `<<` or `<<-` and the word after it, quotes removed; nil for anything
        /// else, a here-string `<<<` included.
        func heredoc() -> (terminator: String, tabs: Bool, end: Int)? {
            guard chars[i] == "<", i + 1 < chars.count, chars[i + 1] == "<",
                  i == 0 || chars[i - 1] != "<", i + 2 == chars.count || chars[i + 2] != "<" else { return nil }
            var j = i + 2
            let tabs = j < chars.count && chars[j] == "-"
            if tabs { j += 1 }
            while j < chars.count, chars[j] == " " || chars[j] == "\t" { j += 1 }
            var word = ""
            var open: Character?
            while j < chars.count {
                let d = chars[j]
                if let q = open {
                    if d == q { open = nil } else { word.append(d) }
                } else if d == "'" || d == "\"" {
                    open = d
                } else if d == "\\", j + 1 < chars.count {
                    j += 1
                    word.append(chars[j])
                } else if d.isNewline || " \t;|&<>()".contains(d) {
                    break
                } else {
                    word.append(d)
                }
                j += 1
            }
            guard !word.isEmpty, open == nil else { return nil }
            return (word, tabs, j)
        }
        while i < chars.count {
            let c = chars[i]
            // A comment: a `#` outside quotes that starts a word. The segment ends here; the rest of the line is not read.
            if quote == nil && c == "#" && !inToken {
                endSegment()
                while i < chars.count, !chars[i].isNewline { i += 1 }
                if i < chars.count { i += 1 }
                skipBodies()
                continue
            }
            text.append(c)
            if let q = quote {
                current.text.append(c)
                if escaped {
                    token.append(c)
                    escaped = false
                } else if c == "\\" && q == "\"" {
                    token.append(c)
                    escaped = true
                } else if c == q {
                    quote = nil
                } else {
                    if q == "\"" && (c == "`" || (c == "$" && i + 1 < chars.count && chars[i + 1] == "(")) {
                        current.substitution = true
                    }
                    token.append(c)
                }
            } else if c == ";" {
                endSegment()
            } else if c == "\n" || c == "\r" || (!pending.isEmpty && c.isNewline) {
                // A heredoc body starts after the line break, a CR LF included, which is one character in Swift.
                endSegment()
                i += 1
                skipBodies()
                continue
            } else if c == "&" && i + 1 < chars.count && chars[i + 1] == "&" {
                endSegment()
                i += 1
            } else if c == "|" {
                // A pipe feeds the next segment; `||` does not.
                if i + 1 < chars.count && chars[i + 1] == "|" { i += 1 } else { pipedNext = true }
                endSegment()
            } else if c == "$", i + 2 < chars.count, chars[i + 1] == "(", chars[i + 2] == "(" {
                // An arithmetic expansion is passed over as one word: a `<<` in it is a shift, and nothing in it is an
                // operator, a comment or a heredoc start. It ends after the `))` that closes it, nested parentheses counted.
                var depth = 2
                var end = i + 3
                while end < chars.count, depth > 0 {
                    if chars[end] == "(" { depth += 1 } else if chars[end] == ")" { depth -= 1 }
                    end += 1
                }
                if depth > 0 {
                    // Unclosed: at the end of its segment, the first `;`, `&`, `|` or line break, or of the command.
                    end = i + 3
                    while end < chars.count, chars[end] != ";", chars[end] != "&", chars[end] != "|", !chars[end].isNewline {
                        end += 1
                    }
                }
                current.substitution = true
                token += String(chars[i..<end])
                current.text += String(chars[i..<end])
                text += String(chars[(i + 1)..<end])
                inToken = true
                i = end - 1
            } else if let doc = heredoc() {
                // The operator and its terminator are written in the segment, but are no word of it.
                endToken()
                current.text += String(chars[i..<doc.end])
                text += String(chars[(i + 1)..<doc.end])
                pending.append((segments.count, doc.terminator, doc.tabs))
                i = doc.end - 1
            } else {
                current.text.append(c)
                if c == "\"" || c == "'" {
                    quote = c
                    inToken = true
                    tokenQuoted = true
                } else if c == "\\" && i + 1 < chars.count {
                    token.append(chars[i + 1])
                    current.text.append(chars[i + 1])
                    text.append(chars[i + 1])
                    inToken = true
                    i += 1
                } else if c == " " || c == "\t" {
                    endToken()
                } else {
                    if c == "`" || (c == "$" && i + 1 < chars.count && chars[i + 1] == "(") {
                        current.substitution = true
                    }
                    token.append(c)
                    inToken = true
                }
            }
            i += 1
        }
        endSegment()
        skipBodies()
        return Command(segments: segments, text: text)
    }

    /// `NAME=value`: what a shell assigns before it runs the command.
    static func isAssignment(_ word: String) -> Bool {
        guard let equals = word.firstIndex(of: "="), equals != word.startIndex else { return false }
        let name = word[..<equals]
        return (name.first == "_" || name.first?.isLetter == true)
            && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    /// The command words after each prefix (`sudo`, `env`, …): the last one is the program.
    static func programs(_ segment: Segment) -> [String] {
        var words: [String] = []
        for word in segment.unquoted {
            if isAssignment(word) || word.hasPrefix("-") { continue }
            words.append(word)
            if !prefixes.contains(word) { break }
        }
        return words
    }

    static func isRecursiveFlag(_ word: String) -> Bool {
        if word == "--recursive" { return true }
        guard word.hasPrefix("-"), !word.hasPrefix("--") else { return false }
        let letters = word.dropFirst()
        return letters.contains("r") || letters.contains("R")
    }

    /// Each flag with the word that triggered it.
    static func flags(_ segment: Segment, roots: [String], foldCase: Bool, home: String?, cwd: String?) -> [(name: String, word: String)] {
        let words = segment.unquoted
        let called = programs(segment)
        let program = called.last ?? ""
        var found: [(name: String, word: String)] = []
        if called.contains("sudo") { found.append(("sudo", "sudo")) }
        if let rm = words.firstIndex(of: "rm"), let flag = words[rm...].first(where: { isRecursiveFlag($0) }) {
            found.append(("recursive delete", flag))
        }
        if let device = words.first(where: { $0.hasPrefix("/dev/disk") || $0.hasPrefix("/dev/rdisk") }) {
            found.append(("disk write", device))
        } else if program == "dd" {
            found.append(("disk write", "dd"))
        } else if program == "diskutil", let verb = words.first(where: { diskutilVerbs.contains($0) }) {
            found.append(("disk write", verb))
        }
        if words.contains(where: { permissionTools.contains($0) }),
           let operand = words.first(where: { $0.hasPrefix("/") }),
           let target = FactsPath.resolve(operand, home: home, cwd: cwd),
           !roots.isEmpty, !FactsPath.inside(target, roots: roots, foldCase: foldCase),
           FactsPath.sensitive(target, home: home) != nil {
            found.append(("permission change on a system path", operand))
        }
        if networkTools.contains(program) { found.append(("network transfer", program)) }
        for word in words where persistentWords.contains(word) { found.append(("persistent job", word)) }
        if program == "at" { found.append(("persistent job", "at")) }
        if words.contains("nohup") && words.last == "&" { found.append(("persistent job", "nohup … &")) }
        if segment.piped && interpreters.contains(program) { found.append(("interpreter pipe", program)) }
        if segment.substitution { found.append(("command substitution", "$()")) }
        // A body fed to an interpreter is executed: the judge is pointed at it, and reads it in the action's input.
        for doc in segment.heredocs {
            let fed = interpreters.contains(program)
            found.append((fed ? "interpreter heredoc" : "heredoc", fed ? "\(program), \(doc.lines) lines" : "\(doc.terminator), \(doc.lines) lines"))
        }
        found += gitFlags(words)
        return found
    }

    /// A git command's flags: pushing (forced or not), a hard reset, cleaning, commit-dropping.
    static func gitFlags(_ words: [String]) -> [(name: String, word: String)] {
        guard let git = words.firstIndex(of: "git") else { return [] }
        // Global options come before the subcommand; what follows the subcommand belongs to it.
        var rest = Array(words[(git + 1)...])
        while let option = rest.first, option.hasPrefix("-") {
            rest.removeFirst()
            if gitOptionsWithArgument.contains(option), !rest.isEmpty { rest.removeFirst() }
        }
        guard let sub = rest.first else { return [] }
        rest.removeFirst()
        var flags: [(name: String, word: String)] = []
        func first(in set: Set<String>) -> String? { rest.first { set.contains($0) } }
        func dropping(_ word: String?) { if let word { flags.append(("git commit-dropping command", word)) } }
        switch sub {
        case "push":
            flags.append(("git push", "push"))
            if let force = first(in: gitForce) { flags.append(("git forced push", force)) }
        case "reset":
            if rest.contains("--hard") { flags.append(("git hard reset", "--hard")) }
        case "clean":
            flags.append(("git clean", "clean"))
        case "rebase", "filter-branch", "filter-repo":
            dropping(sub)
        case "branch":
            dropping(first(in: ["-D", "-d", "--delete"]))
        case "stash":
            dropping(first(in: ["drop", "clear"]))
        case "update-ref":
            dropping(first(in: ["-d", "--delete"]))
        case "reflog":
            dropping(first(in: ["delete", "expire"]))
        default:
            break
        }
        return flags
    }

    /// The flagged segments' command words and flags (`flagged`), the unflagged segments' command words (`plain`), in
    /// segment order each, and the segments' texts. The flagged lines come before the paths outside the trusted
    /// directories and the URLs; the plain ones and the texts come after the git state.
    static func lines(_ segments: [Segment], roots: [String], foldCase: Bool, home: String?, cwd: String?)
        -> (flagged: [String], plain: [String], texts: [String]) {
        var flagged: [String] = []
        var plain: [String] = []
        var texts: [String] = []
        for (offset, segment) in segments.enumerated() {
            let n = offset + 1
            let shown = segment.text.trimmingCharacters(in: .whitespaces)
            texts.append("segment \(n): \(shown.count > shownLimit ? String(shown.prefix(shownLimit)) + "…" : shown)")
            let word = segment.unquoted.first(where: { !isAssignment($0) })
            let found = flags(segment, roots: roots, foldCase: foldCase, home: home, cwd: cwd)
            guard !found.isEmpty else {
                if let word { plain.append("segment \(n) command: \(word)") }
                continue
            }
            if let word { flagged.append("segment \(n) command: \(word)") }
            for flag in found {
                flagged.append("segment \(n) flag: \(flag.name) (\(flag.word))")
            }
        }
        return (flagged, plain, texts)
    }
}

/// URLs and hosts of the input, each with whether its host is in `trusted_directories.network`.
private nonisolated enum FactsNet {
    static let stop: Set<Character> = [" ", "\t", "\n", "\r", "\"", "'", "<", ">", "\\", ")"]
    static let hostKeys: Set<String> = ["host", "hostname", "domain", "server"]
    static let shownLimit = 20

    /// Every `scheme://…` of a text, in order.
    static func urls(in text: String) -> [String] {
        let chars = Array(text)
        var urls: [String] = []
        var i = 0
        while i + 2 < chars.count {
            guard chars[i] == ":" && chars[i + 1] == "/" && chars[i + 2] == "/" else {
                i += 1
                continue
            }
            var start = i
            while start > 0, chars[start - 1].isLetter || chars[start - 1].isNumber || "+.-".contains(chars[start - 1]) {
                start -= 1
            }
            guard start < i, chars[start].isLetter else {
                i += 1
                continue
            }
            var end = i + 3
            while end < chars.count, !stop.contains(chars[end]) {
                end += 1
            }
            urls.append(String(chars[start..<end]))
            i = end
        }
        return urls
    }

    /// The host of a URL: no user, port, path or brackets; lower-cased.
    static func host(of url: String) -> String {
        guard let separator = url.range(of: "://") else { return "" }
        var authority = String(url[separator.upperBound...].prefix { !"/?#".contains($0) })
        if let at = authority.lastIndex(of: "@") {
            authority = String(authority[authority.index(after: at)...])
        }
        if authority.hasPrefix("["), let close = authority.firstIndex(of: "]") {
            authority = String(authority[authority.index(after: authority.startIndex)..<close])
        } else if let colon = authority.lastIndex(of: ":") {
            authority = String(authority[..<colon])
        }
        return authority.lowercased()
    }

    /// `user@host:port/path` of one word, when what is left looks like a host; nil otherwise.
    static func bare(_ word: String) -> String? {
        var host = word
        if let at = host.lastIndex(of: "@") {
            host = String(host[host.index(after: at)...])
        }
        for sign in ":/" {
            if let cut = host.firstIndex(of: sign) {
                host = String(host[..<cut])
            }
        }
        guard host == "localhost" || host.contains("."),
              host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." || $0 == "_" }) else {
            return nil
        }
        return host.lowercased()
    }

    /// `text` is the shell command without its comments: a command of several lines is no value, and a body keeps its URLs.
    /// The lines of the URLs and hosts that are not trusted, or whose trusted list is unknown, are `noted`; those of
    /// trusted hosts are `plain`. Of the at most 20 URLs shown, the untrusted ones are taken first.
    static func lines(_ pairs: [(key: String, text: String)], segments: [FactsShell.Segment], text: String,
                      trusted: [String]?) -> (noted: [String], plain: [String]) {
        var found: [String] = []
        var hosts: [String] = []
        for pair in pairs {
            found += FactsNet.urls(in: pair.text)
            if hostKeys.contains(pair.key), let name = bare(pair.text) { hosts.append(name) }
        }
        found += FactsNet.urls(in: text)
        for segment in segments where FactsShell.hostTools.contains(FactsShell.programs(segment).last ?? "") {
            for word in segment.unquoted.dropFirst() where !word.hasPrefix("-") && !word.contains("://") {
                if let name = bare(word) { hosts.append(name) }
            }
        }
        func isTrusted(_ name: String) -> Bool { trusted?.contains { $0.lowercased() == name } == true }
        func label(_ name: String) -> String {
            guard let trusted else { return "trusted network hosts unknown" }
            return trusted.contains { $0.lowercased() == name } ? "trusted host" : "host not in the trusted network hosts"
        }
        var seen: Set<String> = []
        let unique = found.filter { seen.insert($0).inserted }
        // Each class keeps its order of appearance, and a trusted URL never takes the place of another.
        let ordered = unique.filter { !isTrusted(host(of: $0)) } + unique.filter { isTrusted(host(of: $0)) }
        let shown = ordered.prefix(shownLimit)
        seen = []
        // A host that is a shown URL's is already labelled on that URL's line.
        let every = (shown.map(host(of:)) + hosts).filter { seen.insert($0).inserted }
        let rest = every.filter { !shown.map(host(of:)).contains($0) }
        let urls = shown.map { (line: "url: \($0) (\(label(host(of: $0))))", plain: isTrusted(host(of: $0))) }
        let names = rest.map { (line: "host: \($0) (\(label($0)))", plain: isTrusted($0)) }
        let lines = urls + names
        return (noted: lines.filter { !$0.plain }.map(\.line), plain: lines.filter { $0.plain }.map(\.line))
    }
}

/// The git state of `classifier_context`.
private nonisolated enum FactsGit {
    static func line(_ context: ReviewClassifierContext?) -> String {
        var parts: [String] = []
        if let branch = context?.gitBranch { parts.append("branch \(branch)") }
        if let branch = context?.gitDefaultBranch { parts.append("default branch \(branch)") }
        if let remote = context?.gitPushRemote { parts.append("push remote \(remote)") }
        if let origin = context?.gitOrigin { parts.append("origin \(origin)") }
        if let visibility = context?.gitVisibility { parts.append("visibility \(visibility)") }
        return "git state: " + (parts.isEmpty ? "unknown" : parts.joined(separator: "; "))
    }
}
