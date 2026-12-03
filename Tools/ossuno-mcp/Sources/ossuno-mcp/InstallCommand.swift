import Foundation
import TOMLDecoder

/// `ossuno-mcp install` / `ossuno-mcp uninstall` — one-command registration
/// into local MCP clients (Claude Desktop, Claude Code, Cursor, Trae,
/// Windsurf, Codex). JSON configs are merged in place (never clobbered,
/// a .bak copy is kept); Codex uses TOML section upsert.
enum InstallCommand {
    struct Client: Sendable {
        let id: String
        let displayName: String
        /// Config file (nil for CLI-managed clients like Claude Code).
        let configURL: URL?
        /// "json" (mcpServers merge) or "toml" ([mcp_servers.ossuno] upsert).
        let format: String
        /// How to detect that this client is installed on this machine.
        let detect: @Sendable () -> Bool
    }

    static let serverKey = "ossuno"

    static var clients: [Client] {
        // OSSUNO_MCP_HOME lets tests/sandboxes redirect every config path;
        // normal users never set it and getpwuid home is used.
        let home: URL
        if let override = ProcessInfo.processInfo.environment["OSSUNO_MCP_HOME"], !override.isEmpty {
            home = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            home = FileManager.default.homeDirectoryForCurrentUser
        }
        let appSupport = home.appendingPathComponent(
            "Library/Application Support", isDirectory: true)
        @Sendable func exists(_ path: String) -> Bool {
            FileManager.default.fileExists(atPath: path)
        }
        return [
            Client(
                id: "claude-desktop",
                displayName: "Claude Desktop",
                configURL: appSupport.appendingPathComponent("Claude/claude_desktop_config.json"),
                format: "json",
                detect: { exists(appSupport.appendingPathComponent("Claude").path) }
            ),
            Client(
                id: "cursor",
                displayName: "Cursor",
                configURL: home.appendingPathComponent(".cursor/mcp.json"),
                format: "json",
                detect: { exists(home.appendingPathComponent(".cursor").path) }
            ),
            Client(
                id: "trae",
                displayName: "Trae",
                configURL: appSupport.appendingPathComponent("Trae/User/settings/mcp.json"),
                format: "json",
                detect: { exists(appSupport.appendingPathComponent("Trae").path) }
            ),
            Client(
                id: "windsurf",
                displayName: "Windsurf",
                configURL: home.appendingPathComponent(".windsurf/mcp.json"),
                format: "json",
                detect: { exists(home.appendingPathComponent(".windsurf").path) }
            ),
            Client(
                id: "codex",
                displayName: "Codex",
                configURL: home.appendingPathComponent(".codex/config.toml"),
                format: "toml",
                detect: { exists(home.appendingPathComponent(".codex").path) }
            ),
        ]
    }

    // MARK: - Entry point

    static func run(arguments: [String], uninstalling: Bool) async -> Int32 {
        var requested: [String] = []
        var dryRun = false
        var index = 0
        while index < arguments.count {
            switch arguments[index] {
            case "--client":
                index += 1
                guard index < arguments.count, !arguments[index].isEmpty else {
                    fail(
                        "用法：ossuno-mcp \(uninstalling ? "uninstall" : "install") --client <\(clientIDs())>"
                    )
                    return 64
                }
                requested.append(arguments[index])
            case "--all":
                requested = supportedClientIDs
            case "--dry-run":
                dryRun = true
            case "--help", "-h":
                printHelp(uninstalling: uninstalling)
                return 0
            default:
                fail("未知参数：\(arguments[index])")
                printHelp(uninstalling: uninstalling)
                return 64
            }
            index += 1
        }

        for id in requested where !supportedClientIDs.contains(id) {
            fail("未知客户端「\(id)」。可选：\(clientIDs())")
            return 64
        }

        // Auto-detect when nothing requested. Claude Code is CLI-managed and
        // always attempted when its CLI is on PATH.
        let targets: [Client]
        if requested.isEmpty {
            targets = clients.filter { $0.detect() }
        } else {
            targets = clients.filter { requested.contains($0.id) }
        }

        let binaryPath: String
        if uninstalling {
            binaryPath = ""  // not needed for removal
        } else {
            guard let resolved = currentBinaryPath() else {
                fail("无法定位 ossuno-mcp 可执行文件（argv0=\(CommandLine.arguments.first ?? "")）。请用绝对路径运行。")
                return 1
            }
            binaryPath = resolved
        }

        // How clients should invoke us. When launched through the npm
        // launcher, OSSUNO_MCP_INSTALLED_VIA tells us which stable command
        // to register instead of an ephemeral npm-cache path.
        let launch: LaunchMode
        if let via = ProcessInfo.processInfo.environment["OSSUNO_MCP_INSTALLED_VIA"], !uninstalling {
            launch = via == "npx" ? .npx : .globalCommand
        } else {
            launch = .directBinary(binaryPath)
        }

        guard !targets.isEmpty || !requested.isEmpty || isClaudeCodeInstalled() else {
            print("未检测到已安装的 MCP 客户端（Claude Desktop / Cursor / Trae / Windsurf / Codex）。")
            print("可运行 `ossuno-mcp install --client <id>` 强制写入指定客户端的配置文件。")
            return 0
        }

        var failures = 0

        // Claude Code via its own CLI (keeps ~/.claude.json internals consistent).
        let wantClaudeCode =
            requested.isEmpty ? isClaudeCodeInstalled() : requested.contains("claude-code")
        if wantClaudeCode {
            if dryRun {
                let command = (["claude"] + (
                    uninstalling
                        ? ["mcp", "remove", serverKey, "-s", "user"]
                        : ["mcp", "add", "--scope", "user", serverKey, "--"] + launch.commandWords
                )).map(shellQuoted).joined(separator: " ")
                print("[dry-run] Claude Code → \(command)")
            } else if isClaudeCodeInstalled() {
                let ok =
                    uninstalling
                    ? runCLIClaudeCode(["mcp", "remove", serverKey, "-s", "user"])
                    : runCLIClaudeCode(
                        ["mcp", "add", "--scope", "user", serverKey, "--"] + launch.commandWords)
                if ok {
                    print("✓ Claude Code 已\(uninstalling ? "移除" : "注册")（scope: user）")
                } else {
                    failures += 1
                }
            } else if !requested.isEmpty {
                fail("未找到 claude 命令，无法配置 Claude Code。")
                failures += 1
            }
        }

        for client in targets {
            guard let url = client.configURL else { continue }
            do {
                if dryRun {
                    let preview = try buildNewContent(
                        for: client, url: url, launch: launch, uninstalling: uninstalling)
                    print("[dry-run] \(client.displayName) → \(url.path)")
                    print(preview.isEmpty ? "（文件不存在，将新建）" : preview)
                    continue
                }
                try apply(client, url: url, launch: launch, uninstalling: uninstalling)
                print("✓ \(client.displayName) 已\(uninstalling ? "移除" : "注册")：\(url.path)")
            } catch {
                fail(
                    "\(client.displayName) \(uninstalling ? "移除" : "注册")失败：\(error.localizedDescription)"
                )
                failures += 1
            }
        }

        if !dryRun && failures == 0 {
            if !uninstalling {
                printNextSteps(binaryPath: binaryPath)
            } else {
                print("完成。如有客户端正在运行，重启后生效。")
            }
        }
        return failures == 0 ? 0 : 1
    }

    static var supportedClientIDs: [String] {
        clients.map(\.id) + ["claude-code"]
    }

    private static func clientIDs() -> String {
        supportedClientIDs.joined(separator: "|")
    }

    private static func printHelp(uninstalling: Bool) {
        print(
            """
            ossuno-mcp \(uninstalling ? "uninstall" : "install") — 把 ossuno-mcp \(uninstalling ? "从" : "注册到")本机 MCP 客户端

            用法：
              ossuno-mcp \(uninstalling ? "uninstall" : "install")                    自动检测已安装的客户端并\(uninstalling ? "移除" : "注册")
              ossuno-mcp \(uninstalling ? "uninstall" : "install") --client cursor   只处理指定客户端（可重复传）
              ossuno-mcp \(uninstalling ? "uninstall" : "install") --all             处理全部支持的客户端
              ossuno-mcp \(uninstalling ? "uninstall" : "install") --dry-run         只预览将要写入的内容

            支持的客户端：claude-desktop、claude-code、cursor、trae、windsurf、codex
            JSON 配置采用合并写入并保留 .bak 备份，不影响其他 MCP 服务器。
            """)
    }

    private static func fail(_ message: String) {
        FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    }

    private static func shellQuoted(_ value: String) -> String {
        guard !value.isEmpty,
              value.allSatisfy({ $0.isLetter || $0.isNumber || "-._/:".contains($0) }) else {
            return "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
        }
        return value
    }

    // MARK: - Binary path resolution

    private static func currentBinaryPath() -> String? {
        // Bundle resolves the real executable even when argv[0] came from a
        // PATH lookup (for example simply `ossuno-mcp`).
        if let bundled = Bundle.main.executableURL?.resolvingSymlinksInPath(),
           FileManager.default.isExecutableFile(atPath: bundled.path) {
            return bundled.path
        }
        let argv0 = CommandLine.arguments.first ?? ""
        var url: URL
        if argv0.hasPrefix("/") {
            url = URL(fileURLWithPath: argv0)
        } else {
            let cwd = FileManager.default.currentDirectoryPath
            url = URL(fileURLWithPath: cwd).appendingPathComponent(argv0)
        }
        let resolved = url.resolvingSymlinksInPath()
        guard FileManager.default.isExecutableFile(atPath: resolved.path) else {
            return nil
        }
        return resolved.path
    }

    private static func isClaudeCodeInstalled() -> Bool {
        runProcess("/usr/bin/env", ["which", "claude"], printOutput: false)?.0 == 0
    }

    /// Returns true on success. Prints claude CLI output on failure for diagnosis.
    private static func runCLIClaudeCode(_ arguments: [String]) -> Bool {
        guard
            let (code, output) = runProcess(
                "/usr/bin/env", ["claude"] + arguments, printOutput: false)
        else {
            fail("无法启动 claude 命令。")
            return false
        }
        if code != 0, !output.isEmpty {
            fail("claude CLI 输出：\(output.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return code == 0
    }

    @discardableResult
    private static func runProcess(_ executable: String, _ arguments: [String], printOutput: Bool)
        -> (Int32, String)?
    {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        // Drain one combined stream while the process runs. Two independent
        // pipes with only stdout being read can deadlock when stderr fills.
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(data: data, encoding: .utf8) ?? ""
        if printOutput { print(output) }
        return (process.terminationStatus, output)
    }

    // MARK: - Config writing

    private static func apply(_ client: Client, url: URL, launch: LaunchMode, uninstalling: Bool)
        throws
    {
        let newContent = try buildNewContent(
            for: client, url: url, launch: launch, uninstalling: uninstalling)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Keep a .bak copy of the previous version before touching the file.
        // Write via Data (atomic replace) instead of remove+copy so an
        // existing .bak never breaks the run.
        if FileManager.default.fileExists(atPath: url.path) {
            let existing = try Data(contentsOf: url)
            try existing.write(to: URL(fileURLWithPath: url.path + ".bak"), options: .atomic)
        }
        try newContent.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func buildNewContent(
        for client: Client, url: URL, launch: LaunchMode, uninstalling: Bool
    ) throws -> String {
        switch client.format {
        case "json":
            return try mergeJSON(url: url, launch: launch, uninstalling: uninstalling)
        case "toml":
            let existing: String
            if FileManager.default.fileExists(atPath: url.path) {
                existing = try String(contentsOf: url, encoding: .utf8)
            } else {
                existing = ""
            }
            return try upsertTOMLSection(
                existing, section: "mcp_servers.\(serverKey)", body: launch.tomlLines,
                removing: uninstalling)
        default:
            throw InstallError.unsupportedFormat(client.format)
        }
    }

    private static func mergeJSON(url: URL, launch: LaunchMode, uninstalling: Bool) throws -> String
    {
        var root: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            if data.isEmpty { return try encodedJSON(root: root, launch: launch, uninstalling: uninstalling) }
            guard let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                throw InstallError.invalidJSON(url.path)
            }
            root = existing
        }
        return try encodedJSON(root: root, launch: launch, uninstalling: uninstalling)
    }

    private static func encodedJSON(
        root originalRoot: [String: Any],
        launch: LaunchMode,
        uninstalling: Bool
    ) throws -> String {
        var root = originalRoot
        let servers: [String: Any]
        if let existing = root["mcpServers"] {
            guard let dictionary = existing as? [String: Any] else {
                throw InstallError.invalidMCPServers
            }
            servers = dictionary
        } else {
            servers = [:]
        }
        var updatedServers = servers
        if uninstalling {
            updatedServers.removeValue(forKey: serverKey)
        } else {
            var entry = launch.jsonEntry
            if let existing = servers[serverKey] as? [String: Any] {
                for (key, value) in existing where key != "command" && key != "args" {
                    entry[key] = value
                }
            }
            updatedServers[serverKey] = entry
        }
        if updatedServers.isEmpty {
            root.removeValue(forKey: "mcpServers")
        } else {
            root["mcpServers"] = updatedServers
        }
        let data = try JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    /// Walk complete TOML statements so a multiline string or nested array can
    /// contain header-like text without changing the active table.
    static func upsertTOMLSection(
        _ source: String, section: String, body: [String], removing: Bool
    ) throws -> String {
        let original = try TOMLTable(source: source)
        let lines = source.components(separatedBy: "\n")
        guard let target = tomlDottedKey(section), let server = target.last else { throw InstallError.invalidTOML }
        func hasServer(in root: TOMLTable) throws -> Bool {
            var parent = root
            for key in target.dropLast() {
                guard parent.contains(key: key) else { return false }
                parent = try parent.table(forKey: key)
            }
            return parent.contains(key: server)
        }
        if removing, try !hasServer(in: original) { return source }
        var output: [String] = []
        var currentTable: [String] = []
        var omitTable = false
        var replaced = false

        func rewriteAssignment(_ statement: String) throws {
            guard let equals = firstUnquoted("=", in: statement),
                  let relative = tomlDottedKey(String(statement[..<equals])) else { throw InstallError.invalidTOML }
            let path = currentTable + relative
            guard path.starts(with: target) || target.starts(with: path) else {
                output.append(statement)
                return
            }
            if removing && path.starts(with: target) { return }
            if !removing, target.starts(with: currentTable), path.starts(with: target), !replaced {
                let prefix = target.dropFirst(currentTable.count).map(tomlString).joined(separator: ".")
                output += body.map { prefix.isEmpty ? $0 : prefix + "." + $0 }
                replaced = true
            }
            if path == target + ["command"] || path == target + ["args"] { return }
            if target.starts(with: path) {
                // Expand only the inline table crossing the managed path. Keep
                // sibling values (including arrays and quoted strings) verbatim.
                let value = statement[statement.index(after: equals)...]
                let prefix = relative.map(tomlString).joined(separator: ".")
                for field in try inlineFields(value) {
                    try rewriteAssignment(prefix + "." + field)
                }
            } else {
                output.append(statement)
            }
        }

        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("[") {
                let isArray = trimmed.hasPrefix("[[")
                let header = isArray ? String(trimmed.dropFirst()) : trimmed
                guard let path = tomlTablePath(header, array: isArray) else { throw InstallError.invalidTOML }
                currentTable = path
                omitTable = removing && path.starts(with: target)
                if path == target {
                    guard !isArray, !replaced else { throw InstallError.invalidTOML }
                    replaced = true
                    if !removing {
                        output.append(line)
                        output.append(contentsOf: body)
                    }
                } else if !omitTable {
                    output.append(line)
                }
                index += 1
                continue
            }

            let start = index
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                index += 1
                if !omitTable { output.append(line) }
                continue
            }
            guard let equals = firstUnquoted("=", in: line) else { throw InstallError.invalidTOML }
            var value = TOMLValueState()
            try value.consume(String(line[line.index(after: equals)...]))
            index += 1
            while !value.finished {
                guard index < lines.count else { throw InstallError.invalidTOML }
                try value.consume(lines[index])
                index += 1
            }
            if !omitTable {
                try rewriteAssignment(lines[start..<index].joined(separator: "\n"))
            }
        }
        if !replaced && !removing {
            while output.last == "" { output.removeLast() }
            if !output.isEmpty { output.append("") }
            output.append("[\(section)]")
            output.append(contentsOf: body)
        }
        while output.last == "" { output.removeLast() }
        let updated = output.joined(separator: "\n") + "\n"
        let parsed = try TOMLTable(source: updated)
        guard try hasServer(in: parsed) == !removing else { throw InstallError.invalidTOML }
        if !removing {
            var entry = parsed
            for key in target { entry = try entry.table(forKey: key) }
            let expected = try TOMLTable(source: body.joined(separator: "\n"))
            guard try entry.string(forKey: "command") == expected.string(forKey: "command"),
                  entry.contains(key: "args") == expected.contains(key: "args") else { throw InstallError.invalidTOML }
            if expected.contains(key: "args") {
                func arguments(_ table: TOMLTable) throws -> [String] {
                    let array = try table.array(forKey: "args")
                    return try (0..<array.count).map { try array.string(atIndex: $0) }
                }
                guard try arguments(entry) == arguments(expected) else { throw InstallError.invalidTOML }
            }
        }
        return updated
    }

    private static func inlineFields(_ value: Substring) throws -> [String] {
        var input = value.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        guard input.popFirst() == "{" else { throw InstallError.invalidTOML }
        var scanner = TOMLValueState()
        var fields: [String] = []
        var field = ""
        while let ch = input.first {
            if scanner.finished && (ch == "," || ch == "}") {
                let trimmed = field.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { fields.append(trimmed) }
                if ch == "}" { return fields }
                input.removeFirst()
                field = ""
            } else if scanner.quote == nil && ch == "#" {
                input = input.drop(while: { !$0.isNewline })
            } else {
                let before = input
                try scanner.consumeToken(&input)
                field += before[..<input.startIndex]
            }
        }
        throw InstallError.invalidTOML
    }

    private struct TOMLValueState {
        var closers: [Character] = []
        var quote: Character?
        var multiline = false
        var finished: Bool { closers.isEmpty && quote == nil }

        mutating func consume(_ line: String) throws {
            var chars = line[...]
            while !chars.isEmpty { try consumeToken(&chars) }
            if quote != nil && !multiline { throw InstallError.invalidTOML }
        }

        mutating func consumeToken(_ chars: inout Substring) throws {
            guard let ch = chars.popFirst() else { return }
            if let quote {
                if ch == "\\", quote == "\"" {
                    _ = chars.popFirst()
                } else if ch == quote {
                    if multiline {
                        guard chars.starts(with: String(repeating: quote, count: 2)) else { return }
                        chars = chars.dropFirst(2)
                        // One or two literal quotes can precede the closing delimiter.
                        for _ in 0..<2 where chars.first == quote { chars.removeFirst() }
                    }
                    self.quote = nil
                    multiline = false
                }
            } else if ch == "#" {
                chars = chars[chars.endIndex...]
            } else if ch == "\"" || ch == "'" {
                quote = ch
                multiline = chars.starts(with: String(repeating: ch, count: 2))
                if multiline { chars = chars.dropFirst(2) }
            } else if ch == "[" || ch == "{" {
                closers.append(ch == "[" ? "]" : "}")
            } else if ch == "]" || ch == "}" {
                guard closers.popLast() == ch else { throw InstallError.invalidTOML }
            }
        }
    }

    static func encodedJSONForTesting(
        root: [String: Any],
        launch: LaunchMode,
        uninstalling: Bool
    ) throws -> String {
        try encodedJSON(root: root, launch: launch, uninstalling: uninstalling)
    }

    /// Table header name, ignoring trailing comments (`[a.b] # note`).
    static func tomlTableName(_ line: String) -> String? {
        tomlTablePath(line)?.joined(separator: ".")
    }

    private static func tomlTablePath(_ line: String, array: Bool = false) -> [String]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("[") else { return nil }
        var quote: Character?
        var escaped = false
        var closing: String.Index?
        var index = trimmed.index(after: trimmed.startIndex)
        while index < trimmed.endIndex {
            let character = trimmed[index]
            if let activeQuote = quote {
                if activeQuote == "\"", character == "\\", !escaped {
                    escaped = true
                } else if character == activeQuote, !escaped {
                    quote = nil
                } else {
                    escaped = false
                }
            } else if character == "\"" || character == "'" {
                quote = character
                escaped = false
            } else if character == "]" {
                closing = index
                break
            }
            index = trimmed.index(after: index)
        }
        guard quote == nil, let closing else { return nil }
        var tail = trimmed[trimmed.index(after: closing)...]
        if array {
            guard tail.popFirst() == "]" else { return nil }
        }
        let remainder = tail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard remainder.isEmpty || remainder.hasPrefix("#") else { return nil }
        return tomlDottedKey(String(trimmed[trimmed.index(after: trimmed.startIndex)..<closing]))
    }

    /// Normalizes TOML bare, basic-quoted and literal-quoted dotted keys to
    /// semantic path segments. Values remain byte-for-byte preserved.
    private static func tomlDottedKey(_ raw: String) -> [String]? {
        guard var table = try? TOMLTable(source: raw + " = true") else { return nil }
        var path: [String] = []
        while let key = table.keys.first {
            path.append(key)
            guard let child = try? table.table(forKey: key) else { break }
            table = child
        }
        return path
    }

    private static func firstUnquoted(_ needle: Character, in line: String) -> String.Index? {
        var quote: Character?
        var escaped = false
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if let activeQuote = quote {
                if activeQuote == "\"", character == "\\", !escaped {
                    escaped = true
                } else if character == activeQuote, !escaped {
                    quote = nil
                } else {
                    escaped = false
                }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == needle {
                return index
            } else if character == "#" {
                return nil
            }
            index = line.index(after: index)
        }
        return nil
    }

    fileprivate static func tomlString(_ value: String) -> String {
        let escaped =
            value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static func printNextSteps(binaryPath: String) {
        print(
            """
            下一步：
            1. 重启对应的 AI 客户端使配置生效。
            2. 首次调用时 macOS 可能弹钥匙串授权窗，点「始终允许」。
            3. 若尚未配置 OSS 凭证，运行：ossuno-mcp auth
            """)
        _ = binaryPath
    }
}

/// 客户端配置里应写入的调用方式。
enum LaunchMode {
    /// 绝对路径直跑（开发者：swift build 产物）。
    case directBinary(String)
    /// PATH 上的 `ossuno-mcp`（npm 全局安装）。
    case globalCommand
    /// `npx -y ossuno-mcp`（npx 缓存调用，路径不稳定故用命令形式）。
    case npx

    /// 命令行词组，如 ["npx", "-y", "ossuno-mcp"]。
    var commandWords: [String] {
        switch self {
        case .directBinary(let path): return [path]
        case .globalCommand: return ["ossuno-mcp"]
        case .npx: return ["npx", "-y", "ossuno-mcp"]
        }
    }

    /// JSON 客户端的 mcpServers 条目。
    var jsonEntry: [String: Any] {
        var entry: [String: Any] = ["command": commandWords[0]]
        if commandWords.count > 1 {
            entry["args"] = Array(commandWords.dropFirst())
        }
        return entry
    }

    /// Codex TOML 段内的属性行。
    var tomlLines: [String] {
        let quoted = commandWords.map { InstallCommand.tomlString($0) }
        if quoted.count == 1 {
            return ["command = \(quoted[0])"]
        }
        return [
            "command = \(quoted[0])",
            "args = [\(quoted.dropFirst().joined(separator: ", "))]",
        ]
    }
}

enum InstallError: LocalizedError {
    case invalidJSON(String)
    case invalidTOML
    case invalidMCPServers
    case unsupportedFormat(String)

    var errorDescription: String? {
        switch self {
        case .invalidTOML:
            return "配置文件中的 TOML 表或多行值格式无效，已保留原文件。"
        case .invalidJSON(let path):
            return "配置文件不是合法 JSON：\(path)（未修改原文件，请手动修复后重试）"
        case .invalidMCPServers:
            return "配置文件中的 mcpServers 必须是 JSON 对象；为避免覆盖现有内容，本次未修改。"
        case .unsupportedFormat(let format):
            return "不支持的配置格式：\(format)"
        }
    }
}
