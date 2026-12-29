import Foundation

// Trimmed copy of Ossuno/OSS/OSSXML.swift — kept: parse, parseError,
// buckets, listing. Removed multipart/tag helpers the CLI never calls.

struct XMLNode: Sendable {
    var name: String
    var attributes: [String: String]
    var text: String
    var children: [XMLNode]

    func child(_ name: String) -> XMLNode? {
        children.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    func children(_ name: String) -> [XMLNode] {
        children.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    var string: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

enum OSSXML {
    static func parse(_ data: Data) throws -> XMLNode {
        let parser = TreeParser()
        let xml = XMLParser(data: data)
        xml.shouldResolveExternalEntities = false
        xml.delegate = parser
        guard xml.parse(), parser.errorMessage == nil, let root = parser.root else {
            throw OSSServiceError(statusCode: 0, code: "InvalidXML", message: parser.errorMessage ?? "无法解析响应", requestId: "")
        }
        return root
    }

    static func parseError(_ data: Data, status: Int) -> OSSServiceError {
        guard let root = try? parse(data) else {
            let snippet = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return OSSServiceError(statusCode: status, code: "HTTPError", message: snippet.isEmpty ? "请求失败（\(status)）" : snippet, requestId: "")
        }
        return OSSServiceError(
            statusCode: status,
            code: root.child("Code")?.string ?? "HTTPError",
            message: root.child("Message")?.string ?? "请求失败（\(status)）",
            requestId: root.child("RequestId")?.string ?? ""
        )
    }

    static func buckets(from data: Data) throws -> [OSSBucket] {
        try bucketPage(from: data).buckets
    }

    static func bucketPage(from data: Data) throws -> (buckets: [OSSBucket], nextMarker: String?) {
        let root = try parse(data)
        let list = root.child("Buckets") ?? root
        let buckets: [OSSBucket] = list.children("Bucket").compactMap { node in
            guard let name = node.child("Name")?.string, !name.isEmpty else { return nil }
            let location = node.child("Location")?.string ?? ""
            let region = node.child("Region")?.string ?? location.strippingOSSPrefix()
            return OSSBucket(
                name: name,
                regionID: region.strippingOSSPrefix(),
                location: location,
                extranetEndpoint: node.child("ExtranetEndpoint")?.string ?? "",
                createdAt: ISO8601DateParser.date(node.child("CreationDate")?.string)
            )
        }
        guard root.child("IsTruncated")?.string.lowercased() == "true" else { return (buckets, nil) }
        guard let marker = root.child("NextMarker")?.string, !marker.isEmpty else {
            throw OSSServiceError(statusCode: 0, code: "InvalidPagination", message: "Bucket 列表缺少下一页标记", requestId: "")
        }
        return (buckets, marker)
    }

    static func listing(from data: Data) throws -> ObjectListing {
        let root = try parse(data)
        // Never trim opaque identifiers. Even a trailing newline may distinguish
        // two real objects. Reject unsafe keys at deletion, not when listing.
        let folders = root.children("CommonPrefixes").compactMap { node -> OSSFolder? in
            guard let prefix = node.child("Prefix")?.text, !prefix.isEmpty else { return nil }
            return OSSFolder(prefix: prefix)
        }
        let objects = root.children("Contents").compactMap { node -> OSSObject? in
            guard let key = node.child("Key")?.text, !key.isEmpty else { return nil }
            return OSSObject(
                key: key,
                size: Int64(node.child("Size")?.string ?? "0") ?? 0,
                etag: (node.child("ETag")?.string ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\"")),
                lastModified: ISO8601DateParser.date(node.child("LastModified")?.string),
                storageClass: node.child("StorageClass")?.string ?? ""
            )
        }
        let truncated = (root.child("IsTruncated")?.string ?? "false").lowercased() == "true"
        return ObjectListing(
            folders: folders,
            objects: objects,
            isTruncated: truncated,
            nextToken: root.child("NextContinuationToken")?.text
        )
    }

    static func bucketVersioningStatus(from data: Data, forDeletion: Bool = false) throws -> OSSBucketVersioningStatus {
        let root = try parse(data)
        guard root.name.caseInsensitiveCompare("VersioningConfiguration") == .orderedSame else {
            throw OSSServiceError(
                statusCode: 200,
                code: "InvalidVersioningResponse",
                message: "Bucket 版本控制响应根节点无效：\(root.name)",
                requestId: ""
            )
        }
        // Only an empty configuration can authorize irreversible deletion.
        if forDeletion {
            let invalid = OSSServiceError(statusCode: 200, code: "InvalidVersioningResponse",
                                          message: "版本控制响应不明确，已拒绝删除。", requestId: "")
            let whitespace = CharacterSet(charactersIn: " \t\r\n")
            guard root.name == "VersioningConfiguration",
                  root.attributes.isEmpty || root.attributes == ["xmlns": "http://doc.oss-cn-hangzhou.aliyuncs.com"],
                  root.text.trimmingCharacters(in: whitespace).isEmpty else { throw invalid }
            guard let status = root.children.first else { return .unconfigured }
            guard root.children.count == 1, status.name == "Status", status.attributes.isEmpty,
                  status.children.isEmpty else { throw invalid }
            switch status.text.trimmingCharacters(in: whitespace) {
            case "Enabled": return .enabled
            case "Suspended": return .suspended
            default: throw invalid
            }
        }
        guard let rawStatus = root.child("Status")?.string, !rawStatus.isEmpty else {
            return .unconfigured
        }
        switch rawStatus.lowercased() {
        case "enabled": return .enabled
        case "suspended": return .suspended
        default:
            throw OSSServiceError(
                statusCode: 200,
                code: "InvalidVersioningStatus",
                message: "Bucket 返回了未知的版本控制状态：\(rawStatus)",
                requestId: ""
            )
        }
    }

    static func uploadId(from data: Data) throws -> String {
        let root = try parse(data)
        guard let id = root.child("UploadId")?.string, !id.isEmpty else {
            throw OSSServiceError(
                statusCode: 200,
                code: "MissingUploadId",
                message: "未返回分片上传 ID",
                requestId: ""
            )
        }
        return id
    }

    static func completeMultipartUploadXML(parts: [(number: Int, etag: String)]) -> Data {
        var xml = "<CompleteMultipartUpload>"
        for (number, etag) in parts.sorted(by: { $0.number < $1.number }) {
            xml += "<Part><PartNumber>\(number)</PartNumber><ETag>\"\(escape(etag))\"</ETag></Part>"
        }
        xml += "</CompleteMultipartUpload>"
        return Data(xml.utf8)
    }

    static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

enum ISO8601DateParser {
    private static let cache = ISO8601FormatterCache()

    static func date(_ string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        return cache.date(from: string)
    }
}

private final class ISO8601FormatterCache: @unchecked Sendable {
    private let lock = NSLock()
    private let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private let standard: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    func date(from string: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        if let date = fractional.date(from: string) { return date }
        return standard.date(from: string)
    }
}

private final class TreeParser: NSObject, XMLParserDelegate, @unchecked Sendable {
    var root: XMLNode?
    var errorMessage: String?
    private var stack: [XMLNode] = []

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        stack.append(XMLNode(name: elementName, attributes: attributes, text: "", children: []))
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard !stack.isEmpty else { return }
        stack[stack.count - 1].text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        self.parser(parser, foundCharacters: String(decoding: CDATABlock, as: UTF8.self))
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        guard let finished = stack.popLast() else { return }
        if stack.isEmpty {
            root = finished
        } else {
            stack[stack.count - 1].children.append(finished)
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        errorMessage = parseError.localizedDescription
    }
}
