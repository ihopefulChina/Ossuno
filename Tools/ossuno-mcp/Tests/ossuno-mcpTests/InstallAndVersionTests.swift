import XCTest
import TOMLDecoder
@testable import ossuno_mcp

final class InstallAndVersionTests: XCTestCase, @unchecked Sendable {
    func testAllSupportedClientsIncludesClaudeCode() {
        XCTAssertTrue(InstallCommand.supportedClientIDs.contains("claude-code"))
        XCTAssertTrue(InstallCommand.supportedClientIDs.contains("trae"))
        XCTAssertEqual(Set(InstallCommand.supportedClientIDs).count, InstallCommand.supportedClientIDs.count)
    }

    func testVersionHasSingleRuntimeSource() {
        XCTAssertEqual(OssunoMCPVersion.banner, "ossuno-mcp \(OssunoMCPVersion.current)")
        XCTAssertFalse(OssunoMCPVersion.current.isEmpty)
    }

    func testJSONReinstallPreservesExistingEnv() throws {
        let root: [String: Any] = [
            "mcpServers": [
                "ossuno": [
                    "command": "npx",
                    "args": ["-y", "ossuno-mcp"],
                    "env": [
                        "OSSUNO_MCP_ALLOWED_ROOTS": "/Users/me/projects",
                        "OSSUNO_MCP_DEFAULT_BUCKET": "prod",
                    ],
                ]
            ]
        ]
        let json = try InstallCommand.encodedJSONForTesting(
            root: root,
            launch: .npx,
            uninstalling: false
        )
        let parsed = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        )
        let servers = try XCTUnwrap(parsed["mcpServers"] as? [String: Any])
        let ossuno = try XCTUnwrap(servers["ossuno"] as? [String: Any])
        let env = try XCTUnwrap(ossuno["env"] as? [String: Any])
        XCTAssertEqual(env["OSSUNO_MCP_ALLOWED_ROOTS"] as? String, "/Users/me/projects")
        XCTAssertEqual(env["OSSUNO_MCP_DEFAULT_BUCKET"] as? String, "prod")
        XCTAssertEqual(ossuno["command"] as? String, "npx")
    }

    func testDottedAndInlineServersCanBeUpdatedAndRemoved() throws {
        let sources = [
            #"mcp_servers.ossuno.command = "old""#,
            "[mcp_servers]\nossuno.command = \"old\"",
            "[mcp_servers]\nossuno = { command = \"old\" }",
            #"mcp_servers = { ossuno = { command = "old" }, other = { args = ["a,b", "}"] } }"#
        ]
        for source in sources {
            let updated = try InstallCommand.upsertTOMLSection(
                source, section: "mcp_servers.ossuno", body: LaunchMode.npx.tomlLines, removing: false)
            let table = try TOMLTable(source: updated).table(forKey: "mcp_servers")
            XCTAssertEqual(try table.table(forKey: "ossuno").string(forKey: "command"), "npx")
            for input in [source, updated] {
                let removed = try InstallCommand.upsertTOMLSection(
                    input, section: "mcp_servers.ossuno", body: [], removing: true)
                let servers = try? TOMLTable(source: removed).table(forKey: "mcp_servers")
                XCTAssertNotEqual(servers?.contains(key: "ossuno"), true)
                if source.contains("other") {
                    XCTAssertEqual(try servers?.table(forKey: "other").array(forKey: "args").string(atIndex: 1), "}")
                }
            }
        }
    }

    func testInlineSiblingArrayCommentsWithLFAndCRLF() throws {
        for newline in ["\n", "\r\n"] {
            let source = [
                "mcp_servers = { other = { args = [",
                #"  "first", # punctuation , }"#,
                #"  "second"] }, ossuno = { command = "old" } }"#
            ].joined(separator: newline) + newline
            for removing in [false, true] {
                let result = try InstallCommand.upsertTOMLSection(
                    source, section: "mcp_servers.ossuno", body: LaunchMode.npx.tomlLines, removing: removing)
                let servers = try TOMLTable(source: result).table(forKey: "mcp_servers")
                let args = try servers.table(forKey: "other").array(forKey: "args")
                XCTAssertEqual(try args.string(atIndex: 0), "first")
                XCTAssertEqual(try args.string(atIndex: 1), "second")
                XCTAssertEqual(servers.contains(key: "ossuno"), !removing)
            }
        }
    }

    func testInstallPreservesImplicitParentAndNestedInlineOptions() throws {
        let implicitParent = "[mcp_servers.ossuno.env]\nTOKEN = \"keep\""
        let inline = #"mcp_servers = { ossuno = { env = { TOKEN = "keep" }, args = ["old"], command = "old" }, sibling = { command = "other" } }"#
        for input in [implicitParent, inline] {
            let updated = try InstallCommand.upsertTOMLSection(
                input, section: "mcp_servers.ossuno", body: LaunchMode.globalCommand.tomlLines, removing: false)
            let servers = try TOMLTable(source: updated).table(forKey: "mcp_servers")
            let entry = try servers.table(forKey: "ossuno")
            XCTAssertEqual(try entry.table(forKey: "env").string(forKey: "TOKEN"), "keep")
            XCTAssertFalse(entry.contains(key: "args"))
            if input == inline {
                XCTAssertEqual(try servers.table(forKey: "sibling").string(forKey: "command"), "other")
            }
        }
    }

    func testTOMLReinstallPreservesEnvAndFollowingTables() throws {
        let source = """
        [mcp_servers.ossuno] # ossuno
        command = "npx"
        args = ["-y", "ossuno-mcp"]
        env = { OSSUNO_MCP_DEFAULT_BUCKET = "prod" }

        [mcp_servers.github] # github
        command = "github-mcp"
        """
        let result = try InstallCommand.upsertTOMLSection(
            source,
            section: "mcp_servers.ossuno",
            body: [
                "command = \"npx\"",
                "args = [\"-y\", \"ossuno-mcp\"]",
            ],
            removing: false
        )
        XCTAssertTrue(result.contains("env = { OSSUNO_MCP_DEFAULT_BUCKET = \"prod\" }"))
        XCTAssertTrue(result.contains("[mcp_servers.github]"))
        XCTAssertTrue(result.contains("command = \"github-mcp\""))
        XCTAssertEqual(InstallCommand.tomlTableName("[mcp_servers.github] # github"), "mcp_servers.github")
    }

    func testInstallAndRemoveMultilineSections() throws {
        let original = """
        [general]
        notes = '''
        [mcp_servers.ossuno]
        '''
        [mcp_servers.ossuno] # keep comment
        args = [
          "old", # ] inside comment
          "another",
        ]
        note = '''
        [other]
        command = "unrelated"
        '''
        [mcp_servers.ossuno.env]
        KEEP = "yes"
        [[plugins]]
        name = "keep"
        """
        let updated = try InstallCommand.upsertTOMLSection(
            original, section: "mcp_servers.ossuno", body: ["command = \"new\""], removing: false)
        XCTAssertTrue(updated.contains("command = \"new\""))
        XCTAssertTrue(updated.contains("command = \"unrelated\""))
        XCTAssertTrue(updated.contains("KEEP = \"yes\""))
        XCTAssertFalse(updated.contains("\"another\""))
        let removed = try InstallCommand.upsertTOMLSection(
            updated, section: "mcp_servers.ossuno", body: [], removing: true)
        XCTAssertFalse(removed.contains("KEEP ="))
        XCTAssertTrue(removed.contains("[[plugins]]"))
        XCTAssertTrue(removed.contains("notes = '''\n[mcp_servers.ossuno]\n'''"))
        XCTAssertThrowsError(try InstallCommand.upsertTOMLSection(
            "[mcp_servers.ossuno]\nargs = [", section: "mcp_servers.ossuno", body: [], removing: false))
    }

    func testTOMLReinstallRecognizesQuotedTableAndManagedKeys() throws {
        let source = """
        [mcp_servers."ossuno"] # quoted spelling is the same TOML table
        "command" = "old-command"
        'args' = ["old"]
        "env" = { OSSUNO_MCP_DEFAULT_BUCKET = "prod" }
        " command " = "must-stay"

        [mcp_servers.github]
        command = "github-mcp"
        """

        let result = try InstallCommand.upsertTOMLSection(
            source,
            section: "mcp_servers.ossuno",
            body: [
                "command = \"npx\"",
                "args = [\"-y\", \"ossuno-mcp\"]",
            ],
            removing: false
        )

        XCTAssertEqual(result.components(separatedBy: "[mcp_servers.\"ossuno\"]").count - 1, 1)
        XCTAssertFalse(result.contains("old-command"))
        XCTAssertFalse(result.contains("'args'"))
        XCTAssertTrue(result.contains("\"env\" = { OSSUNO_MCP_DEFAULT_BUCKET = \"prod\" }"))
        XCTAssertTrue(result.contains("\" command \" = \"must-stay\""))
        XCTAssertTrue(result.contains("[mcp_servers.github]"))
        XCTAssertEqual(InstallCommand.tomlTableName("[mcp_servers.\"ossuno\"] # note"), "mcp_servers.ossuno")
    }
}
