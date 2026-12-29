import Foundation
import os
import MCP
import XCTest
@testable import ossuno_mcp

final class MCPImageDeletionTests: XCTestCase, @unchecked Sendable {
    private let requests = RequestRecorder()
    private let service = MCPImageDeletion(approve: { _, _ in true })
    private let single: [String: Value] = ["bucket": "test-bucket", "key": "图片/café 1.jpg"]
    private let batch: [String: Value] = ["bucket": "test-bucket", "keys": ["a.jpg", "b.jpg", "c.jpg"]]

    override func tearDown() {
        MockURLProtocol.clearHandler()
        super.tearDown()
    }

    private func call(
        _ arguments: [String: Value],
        service: MCPImageDeletion? = nil,
        account: String = "test-id"
    ) async -> CallTool.Result {
        let name = arguments["keys"] == nil ? "delete_object" : "delete_objects"
        let params = CallTool.Parameters(name: name, arguments: arguments)
        return await MCPServerCommand.handleCall(params, deletions: service ?? self.service) {
            let profile = MCPOSSProfile(name: "test", region: "cn-hangzhou", accessKeyId: account,
                                        accessKeySecret: "test-secret")
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [MockURLProtocol.self]
            return MCPOSSClient(profile: profile, configuration: config)
        }
    }

    private func confirmed(_ preview: CallTool.Result, _ arguments: [String: Value]) throws -> [String: Value] {
        guard case .object(let payload) = preview.structuredContent,
              payload["status"] == "preview", case .string(let token) = payload["confirmation_token"] else {
            throw MissingArgumentError("missing preview \(preview.content)")
        }
        var args = arguments
        args["confirmation_token"] = .string(token)
        args["confirm"] = true
        return args
    }

    private func statuses(_ result: CallTool.Result) -> [String] {
        guard case .object(let payload) = result.structuredContent, case .array(let items) = payload["items"] else {
            XCTFail("Missing items: \(result.content)")
            return []
        }
        return items.compactMap { item in
            guard case .object(let row) = item else { return nil }
            return row["status"]?.mcpString
        }
    }

    private var deletes: [URLRequest] { requests.requests.filter { $0.httpMethod == "DELETE" } }

    /// The optional override sees all requests through the current one.
    private func stub(
        version: String = "Enabled",
        override: @escaping @Sendable ([URLRequest]) throws -> (Int, [String: String], String)? = { _ in nil }
    ) {
        MockURLProtocol.setHandler { [requests] request in
            requests.append(request)
            let (code, headers, body): (Int, [String: String], String)
            if let response = try override(requests.requests) {
                (code, headers, body) = response
            } else if request.httpMethod == "GET" {
                XCTAssertEqual(request.url?.query, "versioning")
                let status = version.isEmpty ? "" : "<Status>\(version)</Status>"
                (code, headers, body) = (200, [:], "<VersioningConfiguration>\(status)</VersioningConfiguration>")
            } else if request.httpMethod == "HEAD" {
                var fields = Self.metadata
                if version.isEmpty { fields["x-oss-version-id"] = nil }
                (code, headers, body) = (200, fields, "")
            } else {
                XCTAssertEqual(request.httpMethod, "DELETE")
                XCTAssertNil(request.url?.query)
                XCTAssertNotNil(request.value(forHTTPHeaderField: "Authorization"))
                let receipt = ["x-oss-delete-marker": "true", "x-oss-version-id": "marker-id"]
                (code, headers, body) = (204, version.isEmpty ? [:] : receipt, "")
            }
            return (HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: headers)!,
                    Data(body.utf8))
        }
    }

    private static let metadata = [
        "Content-Type": "image/jpeg", "Content-Length": "123", "ETag": "\"abc\"",
        "Last-Modified": "Tue, 30 Mar 2021 06:07:48 GMT", "x-oss-version-id": "old-version",
        "x-oss-object-type": "Normal",
    ]

    func testSinglePreviewAndOneTimeConfirmedDelete() async throws {
        stub()
        let preview = await call(single)
        let args = try confirmed(preview, single)
        XCTAssertEqual(requests.requests.map(\.httpMethod), ["GET", "HEAD"])
        let result = await call(args)
        XCTAssertNotEqual(result.isError, true)
        XCTAssertEqual(statuses(result), ["deleted"])
        XCTAssertEqual(deletes.first?.url?.host, "test-bucket.oss-cn-hangzhou.aliyuncs.com")
        XCTAssertEqual(deletes.first?.url?.path(percentEncoded: false), "/图片/café 1.jpg")
        guard case .object(let payload) = result.structuredContent, case .array(let rows) = payload["items"],
              case .object(let row) = rows.first else { return XCTFail() }
        XCTAssertEqual(row["delete_marker_version_id"], "marker-id")
        let replay = await call(args)
        XCTAssertEqual(replay.isError, true)
        XCTAssertEqual(deletes.count, 1)
    }

    func testRejectsAmbiguousInputsBeforeNetwork() async {
        stub()
        var invalid: [[String: Value]] = [
            ["key": "a.jpg"], ["bucket": "bad/host", "key": "a.jpg"], ["bucket": "test-bucket", "keys": []],
            ["bucket": "test-bucket", "keys": ["a.jpg", "a.jpg"]],
            ["bucket": "test-bucket", "keys": ["a.jpg", 4]],
            ["bucket": "test-bucket", "keys": .array((0...20).map { .string("\($0).jpg") })],
        ]
        for key in ["", "a/", "*", "a/*.jpg", "a/../b.jpg", "./b.jpg", "a//b.jpg", "/b.jpg", " a.jpg",
                    "a.jpg ", "b.exe", "b\\.jpg", "a\nb.jpg", "a\u{202e}.jpg", "a.jpg?versionId=v",
                    "https://example.test/b.jpg", "a.jpg.exe", "a%2fb.jpg",
                    "../\u{301}b.jpg", "/\u{301}b.jpg", "a/\u{301}../b.jpg",
                    "p\u{034F}ic.jpg", "p\u{FE0F}ic.jpg", "p\u{E01EF}ic.jpg", "p\u{200D}ic.jpg"] {
            invalid.append(["bucket": "test-bucket", "key": .string(key)])
            invalid.append(["bucket": "test-bucket", "keys": ["pic.jpg", .string(key)]])
        }
        for option: [String: Value] in [
            ["confirm": true], ["confirm": "true"], ["confirm": 1], ["allow_permanent": true],
            ["confirmation_token": "token"], ["confirm": true, "confirmation_token": "fake"],
            ["prefix": "x"], ["version_id": "version"], ["dry_run": false],
        ] {
            invalid.append(single.merging(option) { _, new in new })
        }
        for args in invalid {
            let result = await call(args)
            XCTAssertEqual(result.isError, true, "\(args)")
        }
        XCTAssertTrue(requests.requests.isEmpty)
    }

    func testListingCannotTurnUnsafeKeysIntoAnotherDeletableImage() async throws {
        let xml = """
            <ListBucketResult>
              <Contents><Key>pic.jpg&#x2028;</Key><Size>88</Size></Contents>
              <Contents><Key>pic.jpg</Key><Size>21</Size></Contents>
              <Contents><Key>&#10;pic.jpg</Key><Size>42</Size></Contents>
              <Contents><Key>p&#x34f;ic.jpg</Key><Size>54</Size></Contents>
            </ListBucketResult>
            """
        stub { seen in
            guard seen.last?.url?.query?.contains("list-type=2") == true else { return nil }
            return (200, [:], xml)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = MCPOSSClient(profile: .init(name: "test", region: "test", accessKeyId: "id",
                                                 accessKeySecret: "secret"), configuration: config)
        let result = await MCPServerCommand.handleCall(
            .init(name: "list_objects", arguments: ["bucket": "test-bucket"]), deletions: service
        ) { client }
        guard case .text(let text, _, _) = result.content.first else { return XCTFail() }
        let value = try JSONDecoder().decode(Value.self, from: Data(text.utf8))
        let objects = try XCTUnwrap(value.objectValue?["objects"]?.arrayValue)
        let keys = objects.compactMap { $0.objectValue?["key"]?.stringValue }
        XCTAssertEqual(keys, ["pic.jpg\u{2028}", "pic.jpg", "\npic.jpg", "p\u{034f}ic.jpg"])
        for (index, key) in keys.enumerated() where index != 1 {
            let response = await call(["bucket": "test-bucket", "key": .string(key)])
            XCTAssertEqual(response.isError, true)
        }
        XCTAssertEqual(requests.requests.count, 1)
        let preview = await call(["bucket": "test-bucket", "key": "pic.jpg"])
        XCTAssertEqual(preview.structuredContent?.objectValue?["status"], "preview")
        XCTAssertTrue(deletes.isEmpty)
    }

    func testConfirmationBoundToExactScopeProfileToolAndBytes() async throws {
        stub()
        for mutation: [String: Value] in [
            ["bucket": "other-bucket"], ["key": "图片/cafe\u{301} 1.jpg"],
            ["key": "other.jpg"], ["keys": ["图片/café 1.jpg"]], [:],
        ] {
            var args = try confirmed(await call(single), single)
            if mutation["keys"] != nil { args["key"] = nil }
            args.merge(mutation) { _, new in new }
            let result = await call(args, account: mutation.isEmpty ? "different" : "test-id")
            XCTAssertEqual(result.isError, true)
        }
        var args = try confirmed(await call(batch), batch)
        args["keys"] = ["c.jpg", "b.jpg", "a.jpg"]
        let result = await call(args)
        XCTAssertEqual(result.isError, true)
        XCTAssertTrue(deletes.isEmpty)
    }

    func testNonCanonicalKeyIsDistinguishableAndNeverNormalized() async throws {
        let key = "cafe\u{301}.jpg"
        let encoded = "cafe%CC%81.jpg"
        let service = MCPImageDeletion(approve: { _, message in
            XCTAssertTrue(message.contains(encoded))
            return true
        })
        stub()
        let target: [String: Value] = ["bucket": "test-bucket", "key": .string(key)]
        let preview = await call(target, service: service)
        let item = preview.structuredContent?.objectValue?["items"]?.arrayValue?.first?.objectValue
        XCTAssertEqual(item?["encoded_key"], .string(encoded))
        let result = await call(try confirmed(preview, target), service: service)
        XCTAssertEqual(statuses(result), ["deleted"])
        XCTAssertEqual(deletes.first?.url?.path(percentEncoded: true), "/" + encoded)
    }

    func testPermanentRequiresSeparateOptInAndLocalApproval() async throws {
        stub(version: "")
        var args = try confirmed(await call(single), single)
        let blocked = await call(args)
        XCTAssertEqual(blocked.isError, true)
        XCTAssertTrue(deletes.isEmpty)
        let deny = MCPImageDeletion(approve: { _, _ in false })
        args = try confirmed(await call(single, service: deny), single)
        args["allow_permanent"] = true
        let cancelled = await call(args, service: deny)
        XCTAssertEqual(cancelled.isError, true)
        XCTAssertTrue(deletes.isEmpty)
        args = try confirmed(await call(single), single)
        args["allow_permanent"] = true
        let result = await call(args)
        XCTAssertEqual(statuses(result), ["deleted"])
        XCTAssertEqual(deletes.count, 1)
    }

    func testExpiredPlansAndTokensFromAnotherSessionFailClosed() async throws {
        let time = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        let expiring = MCPImageDeletion(now: { time.withLock { $0 } }, approve: { _, _ in
            XCTFail("An expired plan must not open a dialog")
            return true
        })
        stub()
        let args = try confirmed(await call(single, service: expiring), single)
        let other = await call(args)
        XCTAssertEqual(other.isError, true)
        time.withLock { $0 += .seconds(301) }
        let result = await call(args, service: expiring)
        XCTAssertEqual(result.isError, true)
        XCTAssertEqual(requests.requests.map(\.httpMethod), ["GET", "HEAD"])
    }

    func testConcurrentConfirmationsCanOnlyExecuteOnce() async throws {
        stub()
        let args = try confirmed(await call(single), single)
        async let first = call(args)
        async let second = call(args)
        let results = await [first, second]
        XCTAssertEqual(results.filter { $0.isError == true }.count, 1)
        XCTAssertEqual(deletes.count, 1)
    }

    private func confirmationMessage(_ args: [String: Value], id: Value) -> Value {
        let name: Value = args["keys"] == nil ? "delete_object" : "delete_objects"
        return ["jsonrpc": "2.0", "method": "tools/call", "id": id,
                "params": ["name": name, "arguments": .object(args)]]
    }

    func testSameFrameCancellationInvalidatesOnlyItsOwnConfirmation() async throws {
        stub()
        let args = try confirmed(await call(batch), batch)
        let other = try confirmed(await call(single), single)
        let cancellation: Value = ["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": 9]]
        let frame: [Value] = [confirmationMessage(args, id: 9), cancellation, confirmationMessage(other, id: "9")]
        await service.observeFrame(try JSONEncoder().encode(frame))
        let cancelled = await call(args)
        XCTAssertEqual(cancelled.isError, true)
        XCTAssertTrue(deletes.isEmpty)
        let result = await call(other)
        XCTAssertEqual(statuses(result), ["deleted"])
        XCTAssertEqual(deletes.count, 1)
    }

    func testCancellationWithIgnoredTopLevelExtensionStillStopsQueuedRequest() async throws {
        stub()
        let args = try confirmed(await call(batch), batch)
        await service.observeFrame(try JSONEncoder().encode([confirmationMessage(args, id: 9)]))
        let data = Data(#"{"jsonrpc":"2.0","extra":1e9999,"method":"notifications/cancelled","params":{"requestId":9}}"#.utf8)
        let notification = try JSONDecoder().decode(Message<CancelledNotification>.self, from: data)
        XCTAssertEqual(notification.params.requestId, 9)
        await service.observeFrame(data)
        let result = await call(args)
        XCTAssertEqual(result.isError, true)
        XCTAssertTrue(deletes.isEmpty)
    }

    func testCancellationAndEOFWhileBatchAwaitsApprovalStopAllWrites() async throws {
        stub()
        for arguments in [single, batch] {
            for eof in [false, true] {
                let (started, notify) = AsyncStream<Void>.makeStream()
                let (resume, release) = AsyncStream<Void>.makeStream()
                let guarded = MCPImageDeletion(approve: { _, _ in
                    notify.yield()
                    notify.finish()
                    for await _ in resume { break }
                    return true
                })
                let args = try confirmed(await call(arguments, service: guarded), arguments)
                await guarded.observeFrame(try JSONEncoder().encode([confirmationMessage(args, id: "confirm-1")]))
                let task = Task {
                    defer { notify.finish() }
                    return await self.call(args, service: guarded)
                }
                for await _ in started { break }
                if eof {
                    await guarded.inputClosed()
                } else {
                    let notice = #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":"confirm-1"}}"#
                    await guarded.observeFrame(Data(notice.utf8))
                }
                release.finish()
                let result = await task.value
                XCTAssertEqual(result.isError, true)
                XCTAssertTrue(deletes.isEmpty)
            }
        }
    }

    func testOverlappingUploadOnlyBlocksMatchingDeletion() async throws {
        stub()
        let args = try confirmed(await call(batch), batch)
        let blocked = try await service.withUpload(bucket: "test-bucket", key: "b.jpg") {
            await self.call(args)
        }
        XCTAssertEqual(blocked.isError, true)
        XCTAssertTrue(deletes.isEmpty)
        let next = try confirmed(await call(batch), batch)
        let result = try await service.withUpload(bucket: "test-bucket", key: "different.jpg") {
            await self.call(next)
        }
        XCTAssertEqual(statuses(result), ["deleted", "deleted", "deleted"])
    }

    func testDeniedVersioningOrMissingImageCannotBeConfirmed() async {
        for method in ["GET", "HEAD"] {
            stub { seen in
                guard seen.last?.httpMethod == method else { return nil }
                return (method == "GET" ? 403 : 404, [:], "")
            }
            let result = await call(batch)
            XCTAssertEqual(result.isError, true)
            XCTAssertNil(result.structuredContent)
        }
        XCTAssertTrue(deletes.isEmpty)
    }

    func testCancellationAndExpiryDuringConfirmationPreventWrites() async throws {
        stub()
        let time = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        let expiring = MCPImageDeletion(now: { time.withLock { $0 } }, approve: { _, _ in
            time.withLock { $0 += .seconds(301) }
            return true
        })
        let cancelling = MCPImageDeletion(approve: { _, _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return true
        })
        for service in [expiring, cancelling] {
            let args = try confirmed(await call(single, service: service), single)
            let result = await Task { await self.call(args, service: service) }.value
            XCTAssertEqual(result.isError, true)
            XCTAssertTrue(deletes.isEmpty)
        }
    }

    func testBatchCompletesInOrderWithOneDialog() async throws {
        stub()
        let approvals = OSAllocatedUnfairLock(initialState: 0)
        let approve = MCPImageDeletion(approve: { title, message in
            approvals.withLock { $0 += 1 }
            XCTAssertTrue(title.contains("3 张"))
            XCTAssertTrue(message.contains("test-bucket"))
            XCTAssertTrue(message.contains("a.jpg\nb.jpg\nc.jpg"))
            return true
        })
        let args = try confirmed(await call(batch, service: approve), batch)
        let result = await call(args, service: approve)
        XCTAssertEqual(approvals.withLock { $0 }, 1)
        XCTAssertEqual(statuses(result), ["deleted", "deleted", "deleted"])
        XCTAssertEqual(deletes.map { $0.url?.lastPathComponent }, ["a.jpg", "b.jpg", "c.jpg"])
    }

    func testVersioningChangeBeforeSecondWriteStopsBatch() async throws {
        stub { seen in
            guard seen.last?.httpMethod == "GET", seen.contains(where: { $0.httpMethod == "DELETE" }) else {
                return nil
            }
            return (200, [:], "<VersioningConfiguration><Status>Suspended</Status></VersioningConfiguration>")
        }
        let args = try confirmed(await call(batch), batch)
        let result = await call(args)
        XCTAssertEqual(statuses(result), ["deleted", "failed", "skipped"])
        XCTAssertEqual(deletes.count, 1)
    }

    func testReplacementAfterBatchRecheckStopsBeforeDeletingReplacement() async throws {
        stub { seen in
            guard seen.last?.url?.lastPathComponent == "b.jpg", seen.last?.httpMethod == "HEAD",
                  seen.contains(where: { $0.httpMethod == "DELETE" }) else { return nil }
            var fields = Self.metadata
            fields["ETag"] = "\"changed\""
            return (200, fields, "")
        }
        let args = try confirmed(await call(batch), batch)
        let result = await call(args)
        XCTAssertEqual(statuses(result), ["deleted", "failed", "skipped"])
        XCTAssertEqual(deletes.count, 1)
    }

    func testUnsafeBucketOrInvalidMetadataDoesNotIssueAToken() async {
        let badResponses = ["<Status>Suspended</Status>", "<Status/>", "<Status>  </Status>",
                            "<Status>Unknown</Status>", "<Other/>", "<Status>Enabled</Status><Status>Suspended</Status>"]
        for xml in badResponses {
            stub { _ in (200, [:], "<VersioningConfiguration>\(xml)</VersioningConfiguration>") }
            let result = await call(single)
            XCTAssertEqual(result.isError, true, xml)
        }
        for key in ["Content-Type", "Content-Length", "ETag", "Last-Modified", "x-oss-version-id", "x-oss-object-type"] {
            stub { seen in
                guard seen.last?.httpMethod == "HEAD" else { return nil }
                var fields = Self.metadata
                fields[key] = key == "Content-Type" ? "text/plain" : key == "x-oss-object-type" ? "Symlink" : nil
                return (200, fields, "")
            }
            let result = await call(single)
            XCTAssertEqual(result.isError, true, key)
        }
        XCTAssertTrue(deletes.isEmpty)
    }

    func testBatchPreflightChecksEvenLastKeyBeforeDeletingAny() async throws {
        stub()
        let args = try confirmed(await call(batch), batch)
        stub { seen in
            guard seen.last?.url?.lastPathComponent == "c.jpg" else { return nil }
            var fields = Self.metadata
            fields["x-oss-version-id"] = "changed"
            return (200, fields, "")
        }
        let result = await call(args)
        XCTAssertEqual(result.isError, true)
        XCTAssertEqual(statuses(result), ["skipped", "skipped", "failed"])
        XCTAssertTrue(deletes.isEmpty)
    }

    func testBatchReportsUnknownOrFailureAndStopsWithoutRetry() async throws {
        for code in [403, 503, 204, 0] {
            stub { seen in
                guard let request = seen.last, request.httpMethod == "DELETE",
                      request.url?.lastPathComponent == "b.jpg" else { return nil }
                if code == 0 { throw URLError(.timedOut) }
                return (code, [:], "")
            }
            let args = try confirmed(await call(batch), batch)
            let count = deletes.count
            let result = await call(args)
            XCTAssertEqual(result.isError, true)
            XCTAssertEqual(statuses(result), ["deleted", code == 403 ? "failed" : "unknown", "skipped"])
            XCTAssertEqual(deletes.count, count + 2)
        }
    }

    func testAmbiguousDeleteMarkerStopsBatchWithoutRetry() async throws {
        for version in ["null", " NULL ", "null, abc", "a,b", "abc def", "123\tabc", " "] {
            stub { seen in
                guard seen.last?.httpMethod == "DELETE" else { return nil }
                return (204, ["x-oss-delete-marker": "true", "x-oss-version-id": version], "")
            }
            let args = try confirmed(await call(batch), batch)
            let before = deletes.count
            let result = await call(args)
            XCTAssertEqual(result.isError, true)
            XCTAssertEqual(statuses(result), ["unknown", "skipped", "skipped"], version)
            XCTAssertEqual(deletes.count, before + 1)
        }
    }

    func testHeadVersionIsOpaqueButMustBeASingleValue() async throws {
        for version in ["a, b", " a ", "v 1", "NULL", "null", "CAEQ+/=-._"] {
            stub { seen in
                guard seen.last?.httpMethod == "HEAD" else { return nil }
                var fields = Self.metadata
                fields["x-oss-version-id"] = version
                return (200, fields, "")
            }
            let preview = await call(single)
            if version == "null" || version == "CAEQ+/=-._" {
                let args = try confirmed(preview, single)
                let result = await call(args)
                XCTAssertEqual(statuses(result), ["deleted"])
            } else {
                XCTAssertEqual(preview.isError, true, version)
            }
        }
        XCTAssertEqual(deletes.count, 2)
    }
}
