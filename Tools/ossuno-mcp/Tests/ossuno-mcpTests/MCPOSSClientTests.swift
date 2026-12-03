import Foundation
import XCTest
@testable import ossuno_mcp

private final class RequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URLRequest] = []

    func append(_ request: URLRequest) {
        lock.lock()
        storage.append(request)
        lock.unlock()
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var storedHandler: Handler?

    static func setHandler(_ handler: @escaping Handler) {
        lock.lock()
        storedHandler = handler
        lock.unlock()
    }

    static func clearHandler() {
        lock.lock()
        storedHandler = nil
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let handler = Self.storedHandler
        Self.lock.unlock()
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class MCPOSSClientTests: XCTestCase, @unchecked Sendable {
    private func makeClient() -> MCPOSSClient {
        let profile = MCPOSSProfile(
            name: "test",
            region: "cn-hangzhou",
            accessKeyId: "id",
            accessKeySecret: "secret",
            endpoint: "http://oss.example.test:9000"
        )
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        return MCPOSSClient(profile: profile, configuration: configuration)
    }

    override func tearDown() {
        MockURLProtocol.clearHandler()
        super.tearDown()
    }

    func testListBucketsFollowsNextMarker() async throws {
        MockURLProtocol.setHandler { request in
            let first = request.url?.query == nil
            if !first { XCTAssertEqual(request.url?.query, "marker=a") }
            let next = first ? "<NextMarker>a</NextMarker>" : ""
            let xml = "<ListAllMyBucketsResult><Buckets><Bucket><Name>\(first ? "a" : "b")</Name></Bucket></Buckets>"
                + "<IsTruncated>\(first)</IsTruncated>\(next)</ListAllMyBucketsResult>"
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(xml.utf8))
        }
        let buckets = try await makeClient().listBuckets()
        XCTAssertEqual(buckets.map(\.name), ["a", "b"])
    }

    func testListObjectsSendsContinuationToken() async throws {
        let recorder = RequestRecorder()
        MockURLProtocol.setHandler { request in
            recorder.append(request)
            let xml = """
                <ListBucketResult>
                  <IsTruncated>true</IsTruncated>
                  <NextContinuationToken>next-page</NextContinuationToken>
                </ListBucketResult>
                """
            return (
                HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil
                )!,
                Data(xml.utf8)
            )
        }

        let listing = try await makeClient().listObjects(
            bucket: "bucket", maxKeys: 20, token: "current page/+="
        )
        XCTAssertEqual(listing.nextToken, "next-page")
        let components = URLComponents(url: try XCTUnwrap(recorder.requests.first?.url), resolvingAgainstBaseURL: false)
        XCTAssertEqual(
            components?.queryItems?.first(where: { $0.name == "continuation-token" })?.value,
            "current page/+="
        )
    }

    func testUploadDefaultsToRemoteOverwriteProtection() async throws {
        let recorder = RequestRecorder()
        MockURLProtocol.setHandler { request in
            recorder.append(request)
            if request.url?.query == "versioning" {
                return (
                    HTTPURLResponse(
                        url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                        headerFields: nil
                    )!,
                    Data("<VersioningConfiguration/>".utf8)
                )
            }
            let status = request.httpMethod == "HEAD" ? 404 : 200
            let body = request.httpMethod == "HEAD"
                ? Data("<Error><Code>NoSuchKey</Code></Error>".utf8)
                : Data()
            return (
                HTTPURLResponse(
                    url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                    headerFields: request.httpMethod == "PUT" ? ["ETag": "\"etag\""] : nil
                )!,
                body
            )
        }
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("ossuno-mcp-upload-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let result = try await makeClient().uploadFile(
            bucket: "bucket", key: "asset.txt", fileURL: file, contentType: "text/plain"
        )
        XCTAssertEqual(result.etag, "etag")
        XCTAssertEqual(recorder.requests.map(\.httpMethod), ["GET", "HEAD", "PUT"])
        XCTAssertEqual(recorder.requests.first?.url?.query, "versioning")
        XCTAssertEqual(recorder.requests.last?.value(forHTTPHeaderField: "x-oss-forbid-overwrite"), "true")
    }

    func testExplicitOverwriteSkipsAbsenceCheckAndForbidHeader() async throws {
        let recorder = RequestRecorder()
        MockURLProtocol.setHandler { request in
            recorder.append(request)
            let body = request.url?.query == "versioning"
                ? Data("<VersioningConfiguration/>".utf8)
                : Data()
            return (
                HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: ["ETag": "\"updated\""]
                )!,
                body
            )
        }
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("ossuno-mcp-overwrite-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        _ = try await makeClient().uploadFile(
            bucket: "bucket", key: "asset.txt", fileURL: file,
            contentType: "text/plain", overwrite: true
        )
        XCTAssertEqual(recorder.requests.count, 1)
        XCTAssertEqual(recorder.requests[0].httpMethod, "PUT")
        XCTAssertNil(recorder.requests[0].value(forHTTPHeaderField: "x-oss-forbid-overwrite"))
    }

    func testDefaultUploadStopsWhenRemoteObjectExists() async throws {
        let recorder = RequestRecorder()
        MockURLProtocol.setHandler { request in
            recorder.append(request)
            let body = request.url?.query == "versioning"
                ? Data("<VersioningConfiguration/>".utf8)
                : Data()
            return (
                HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: nil
                )!,
                body
            )
        }
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("ossuno-mcp-conflict-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        do {
            _ = try await makeClient().uploadFile(
                bucket: "bucket", key: "asset.txt", fileURL: file, contentType: "text/plain"
            )
            XCTFail("expected existing-object protection")
        } catch let error as OSSServiceError {
            XCTAssertEqual(error.code, "ObjectAlreadyExists")
        }
        XCTAssertEqual(recorder.requests.map(\.httpMethod), ["GET", "HEAD"])
    }

    func testSuspendedVersioningFailsClosedBeforeHeadOrPut() async throws {
        let recorder = RequestRecorder()
        MockURLProtocol.setHandler { request in
            recorder.append(request)
            return (
                HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: nil
                )!,
                Data("<VersioningConfiguration><Status>Suspended</Status></VersioningConfiguration>".utf8)
            )
        }
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("ossuno-mcp-suspended-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        do {
            _ = try await makeClient().uploadFile(
                bucket: "bucket", key: "asset.txt", fileURL: file, contentType: "text/plain"
            )
            XCTFail("expected suspended-versioning rejection")
        } catch let error as OSSServiceError {
            XCTAssertEqual(error.code, "BucketVersioningUnsafe")
        }
        XCTAssertEqual(recorder.requests.map(\.httpMethod), ["GET"])
        XCTAssertEqual(recorder.requests.first?.url?.query, "versioning")
    }

    func testEnabledVersioningAlsoFailsClosedBeforeHeadOrPut() async throws {
        let recorder = RequestRecorder()
        MockURLProtocol.setHandler { request in
            recorder.append(request)
            return (
                HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: nil
                )!,
                Data("<VersioningConfiguration><Status>Enabled</Status></VersioningConfiguration>".utf8)
            )
        }
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("ossuno-mcp-enabled-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        do {
            _ = try await makeClient().uploadFile(
                bucket: "bucket", key: "asset.txt", fileURL: file, contentType: "text/plain"
            )
            XCTFail("expected enabled-versioning rejection")
        } catch let error as OSSServiceError {
            XCTAssertEqual(error.code, "BucketVersioningUnsafe")
        }
        XCTAssertEqual(recorder.requests.map(\.httpMethod), ["GET"])
        XCTAssertEqual(recorder.requests.first?.url?.query, "versioning")
    }

    func testVersioningQueryFailureFailsClosedBeforeHeadOrPut() async throws {
        let recorder = RequestRecorder()
        MockURLProtocol.setHandler { request in
            recorder.append(request)
            return (
                HTTPURLResponse(
                    url: request.url!, statusCode: 403, httpVersion: "HTTP/1.1",
                    headerFields: nil
                )!,
                Data("<Error><Code>AccessDenied</Code><Message>denied</Message></Error>".utf8)
            )
        }
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("ossuno-mcp-versioning-denied-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        do {
            _ = try await makeClient().uploadFile(
                bucket: "bucket", key: "asset.txt", fileURL: file, contentType: "text/plain"
            )
            XCTFail("expected versioning-query rejection")
        } catch let error as OSSServiceError {
            XCTAssertEqual(error.code, "VersioningStatusUnavailable")
            XCTAssertEqual(error.statusCode, 403)
        }
        XCTAssertEqual(recorder.requests.map(\.httpMethod), ["GET"])
        XCTAssertEqual(recorder.requests.first?.url?.query, "versioning")
    }

    func testUnknownVersioningResponseFailsClosedBeforeHeadOrPut() async throws {
        let recorder = RequestRecorder()
        MockURLProtocol.setHandler { request in
            recorder.append(request)
            return (
                HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: nil
                )!,
                Data("<VersioningConfiguration><Status>Future</Status></VersioningConfiguration>".utf8)
            )
        }
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("ossuno-mcp-versioning-unknown-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        do {
            _ = try await makeClient().uploadFile(
                bucket: "bucket", key: "asset.txt", fileURL: file, contentType: "text/plain"
            )
            XCTFail("expected unknown-versioning rejection")
        } catch let error as OSSServiceError {
            XCTAssertEqual(error.code, "VersioningStatusUnavailable")
        }
        XCTAssertEqual(recorder.requests.map(\.httpMethod), ["GET"])
    }

    func testCreateOnlyMultipartCommitsWithGuardAndReturnsObjectETag() async throws {
        try await checkMultipart(createOnly: true, changesVersioning: false)
    }

    func testCreateOnlyMultipartAbortsIfVersioningChanges() async throws {
        try await checkMultipart(createOnly: true, changesVersioning: true)
    }

    func testMultipartSizingAtOSSPartCountLimit() throws {
        let boundary = MCPOSSClient.partSize * 10_000
        XCTAssertEqual(try MCPOSSClient.multipartPartSize(for: boundary), MCPOSSClient.partSize)
        for size in [boundary + 1, 5 * 1024 * 1024 * 1024 * 10_000] as [Int64] {
            let partSize = try MCPOSSClient.multipartPartSize(for: size)
            XCTAssertLessThanOrEqual(1 + (size - 1) / partSize, 10_000)
        }
        XCTAssertThrowsError(try MCPOSSClient.multipartPartSize(for: .max))
    }

    func testAdaptiveUploadStreamsOneLargePartThenAbortsOnTruncatedSource() async throws {
        let root = FileManager.default.temporaryDirectory
        try XCTSkipUnless(try root.resourceValues(forKeys: [.volumeSupportsSparseFilesKey]).volumeSupportsSparseFiles == true)
        let file = root.appending(path: UUID().uuidString)
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let partBytes: UInt64 = 33 * 1024 * 1024
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: partBytes * 10_000)
        try handle.close()

        let recorder = RequestRecorder()
        MockURLProtocol.setHandler { request in
            recorder.append(request)
            var data = Data()
            if request.httpMethod == "POST" {
                // Preserve exactly the first adaptive part. An 8 MiB loop
                // would send four PUTs before discovering the truncation.
                let writer = try FileHandle(forWritingTo: file)
                try writer.truncate(atOffset: partBytes)
                try writer.close()
                data = Data("<InitiateMultipartUploadResult><UploadId>large</UploadId></InitiateMultipartUploadResult>".utf8)
            }
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                    headerFields: ["ETag": "part"])!, data)
        }
        do {
            _ = try await makeClient().uploadFile(bucket: "bucket", key: "large", fileURL: file,
                                                  contentType: nil, overwrite: true)
            XCTFail("Expected truncated input to abort")
        } catch let error as OSSServiceError {
            XCTAssertEqual(error.code, "SourceFileChanged")
        }
        XCTAssertEqual(recorder.requests.map(\.httpMethod), ["POST", "PUT", "DELETE"])
    }

    func testLargeUploadUsesMultipart() async throws {
        try await checkMultipart(createOnly: false, changesVersioning: false)
    }

    private func checkMultipart(createOnly: Bool, changesVersioning: Bool) async throws {
        let recorder = RequestRecorder()
        MockURLProtocol.setHandler { request in
            recorder.append(request)
            let query = request.url?.query ?? ""
            if query == "versioning" || request.httpMethod == "HEAD" {
                let changed = changesVersioning && recorder.requests.filter { $0.url?.query == "versioning" }.count == 2
                let xml = changed ? "<VersioningConfiguration><Status>Enabled</Status></VersioningConfiguration>"
                                  : "<VersioningConfiguration/>"
                let response = HTTPURLResponse(url: request.url!, statusCode: request.httpMethod == "HEAD" ? 404 : 200,
                                               httpVersion: nil, headerFields: nil)!
                return (response, Data(xml.utf8))
            }
            if query.contains("uploads") {
                return (
                    HTTPURLResponse(
                        url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                        headerFields: nil
                    )!,
                    Data("<InitiateMultipartUploadResult><UploadId>u-large</UploadId></InitiateMultipartUploadResult>".utf8)
                )
            }
            if query.contains("partNumber=") {
                return (
                    HTTPURLResponse(
                        url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                        headerFields: ["ETag": "\"part-\(query)\""]
                    )!,
                    Data()
                )
            }
            if query == "uploadId=u-large" {
                return (
                    HTTPURLResponse(
                        url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                        headerFields: createOnly ? nil : ["ETag": "\"complete\""]
                    )!,
                    createOnly ? Data("<CompleteMultipartUploadResult><ETag>&quot;complete&quot;</ETag></CompleteMultipartUploadResult>".utf8) : Data()
                )
            }
            return (
                HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: nil
                )!,
                Data()
            )
        }
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("ossuno-mcp-multipart-\(UUID().uuidString).bin")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(MCPOSSClient.multipartThreshold + 1))
        try handle.close()
        defer { try? FileManager.default.removeItem(at: file) }

        if changesVersioning {
            do {
                _ = try await makeClient().uploadFile(bucket: "bucket", key: "large.bin", fileURL: file,
                                                      contentType: "application/octet-stream")
                XCTFail("Expected versioning change to abort the upload")
            } catch let error as OSSServiceError {
                XCTAssertEqual(error.code, "BucketVersioningUnsafe")
            }
            XCTAssertEqual(recorder.requests.last?.httpMethod, "DELETE")
            XCTAssertFalse(recorder.requests.contains { $0.httpMethod == "POST" && $0.url?.query == "uploadId=u-large" })
            return
        }
        let result = try await makeClient().uploadFile(bucket: "bucket", key: "large.bin", fileURL: file,
                                                       contentType: "application/octet-stream", overwrite: !createOnly)
        XCTAssertEqual(result.etag, "complete")
        XCTAssertEqual(result.size, MCPOSSClient.multipartThreshold + 1)
        XCTAssertEqual(recorder.requests.map(\.httpMethod), createOnly ? ["GET", "HEAD", "POST", "PUT", "PUT", "GET", "POST"] : ["POST", "PUT", "PUT", "POST"])
        XCTAssertEqual(recorder.requests.last?.value(forHTTPHeaderField: "x-oss-forbid-overwrite"), createOnly ? "true" : nil)
        XCTAssertEqual(recorder.requests.last?.url?.query, "uploadId=u-large")
    }

    func testDownloadStreamsThenPublishesDestination() async throws {
        MockURLProtocol.setHandler { request in
            (
                HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: nil
                )!,
                Data("downloaded".utf8)
            )
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ossuno-mcp-download-\(UUID().uuidString)", isDirectory: true)
        let destination = directory.appendingPathComponent("nested/object.txt")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = try MCPPathPolicy(paths: [directory.path]).prepareDownloadPath(destination.path)

        let result = try await makeClient().downloadFile(
            bucket: "bucket", key: "object.txt", to: target
        )
        XCTAssertEqual(result.size, 10)
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "downloaded")
        let leftovers = try FileManager.default.contentsOfDirectory(
            at: destination.deletingLastPathComponent(),
            includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.contains(".ossuno-mcp-") }
        XCTAssertTrue(leftovers.isEmpty)
    }

    func testRedirectResponseIsRejected() async throws {
        MockURLProtocol.setHandler { request in
            (
                HTTPURLResponse(
                    url: request.url!, statusCode: 307, httpVersion: "HTTP/1.1",
                    headerFields: ["Location": "https://evil.example/steal"]
                )!,
                Data()
            )
        }
        do {
            _ = try await makeClient().listBuckets()
            XCTFail("expected redirect rejection")
        } catch let error as OSSServiceError {
            XCTAssertEqual(error.code, "RedirectRejected")
            XCTAssertEqual(error.statusCode, 307)
        }
    }
}
