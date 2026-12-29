import Foundation
import MCP

struct ImageDeletionError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct ImageDeleteRequest: Sendable {
    static let limit = 20
    let tool: String
    let bucket: String
    let keys: [String]
    let token: String?
    let allowPermanent: Bool

    init?(_ params: CallTool.Parameters) throws {
        guard params.name == "delete_object" || params.name == "delete_objects" else { return nil }
        tool = params.name
        let batch = params.name == "delete_objects"
        let args = params.arguments ?? [:]
        let allowed = ["bucket", batch ? "keys" : "key", "confirm", "confirmation_token", "allow_permanent"]
        guard args.keys.allSatisfy(allowed.contains) else {
            throw MissingArgumentError("删除只接受精确图片 Key，不支持前缀、版本号或其他参数。")
        }
        guard let bucket = args["bucket"]?.mcpString,
              bucket.wholeMatch(of: /[a-z0-9][a-z0-9-]{1,61}[a-z0-9]/) != nil else {
            throw MissingArgumentError("必须显式指定有效的 bucket，删除不使用默认 Bucket。")
        }
        self.bucket = bucket
        if batch {
            guard case .array(let values) = args["keys"], (1...Self.limit).contains(values.count) else {
                throw MissingArgumentError("keys 必须包含 1 至 \(Self.limit) 个图片 Key。")
            }
            keys = try values.map { try Self.validKey($0) }
            guard Set(keys).count == keys.count else {
                throw MissingArgumentError("keys 含有重复或等价的图片 Key。")
            }
        } else {
            keys = [try Self.validKey(args["key"])]
        }
        guard case .bool(let confirm) = args["confirm"] ?? false,
              case .bool(let permanent) = args["allow_permanent"] ?? false else {
            throw MissingArgumentError("confirm 和 allow_permanent 必须是布尔值。")
        }
        allowPermanent = permanent
        if confirm {
            guard let raw = args["confirmation_token"]?.mcpString, UUID(uuidString: raw) != nil else {
                throw MissingArgumentError("请先预览并取得一次性 confirmation_token。")
            }
            token = raw
        } else {
            guard args["confirmation_token"] == nil, !permanent else {
                throw MissingArgumentError("预览时请勿传入令牌或授权永久删除。")
            }
            token = nil
        }
    }

    private static func validKey(_ value: Value?) throws -> String {
        guard case .string(let key) = value, (1...1023).contains(key.utf8.count),
              !key.unicodeScalars.contains(where: { $0.properties.isDefaultIgnorableCodePoint }),
              key.rangeOfCharacter(from: CharacterSet(charactersIn: "*?[]{}\\%#").union(.controlCharacters)
                .union(.newlines)) == nil,
              // A slash and a following combining mark can form a single Swift Character.
              key.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ part in
                  guard let first = part.first, let last = part.last else { return false }
                  return !CharacterSet.nonBaseCharacters.contains(first)
                      && !first.properties.isWhitespace && !last.properties.isWhitespace
                      && String(part) != "." && String(part) != ".."
              }),
              MCPHTTPSafety.imageTypes[(key as NSString).pathExtension.lowercased()] != nil else {
            throw MissingArgumentError("请提供完整的图片 Key。禁止目录、通配符、URL、转义路径及有歧义的字符。")
        }
        return key
    }
}

/// HEAD metadata is compared again after approval. OSS keys are opaque UTF-8 bytes.
struct DeleteImageSnapshot: Equatable, Sendable {
    let key: String
    let contentType: String
    let size: Int
    let etag: String
    let modified: String
    let versionID: String?
    let objectType: String?

    init(key: String, response: HTTPURLResponse, versioned: Bool) throws {
        func header(_ name: String) -> String? { response.value(forHTTPHeaderField: name) }
        let type = header("Content-Type")?.components(separatedBy: ";").first?
            .trimmingCharacters(in: .whitespaces).lowercased()
        let version = header("x-oss-version-id")
        let objectType = header("x-oss-object-type")
        guard response.statusCode == 200, header("x-oss-delete-marker") == nil,
              objectType == nil || ["Normal", "Multipart", "Appendable"].contains(objectType),
              let type, type == MCPHTTPSafety.imageTypes[(key as NSString).pathExtension.lowercased()] else {
            throw ImageDeletionError("对象类型不安全，或图片扩展名和 Content-Type 不匹配。")
        }
        guard let length = header("Content-Length"), let size = Int(length), size > 0,
              let etag = header("ETag"), !etag.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")).isEmpty,
              let modified = header("Last-Modified"), OSSSigner.rfc822Date(from: modified) != nil,
              versioned ? MCPHTTPSafety.validVersionID(version, allowNullVersion: true) : version == nil else {
            throw ImageDeletionError("图片的大小、ETag、修改时间或版本信息不完整。")
        }
        self.key = key
        contentType = type
        self.size = size
        self.etag = etag
        self.modified = modified
        versionID = version
        self.objectType = objectType
    }

    // Two OSS objects can share the same visible Unicode spelling. Show the
    // encoded path for decomposed names, without ever rewriting the actual Key.
    private var encodedKey: String? {
        guard !key.utf8.elementsEqual(key.precomposedStringWithCanonicalMapping.utf8) else { return nil }
        return OSSSigner.uriEncode(key, encodeSlash: false)
    }

    var confirmationLabel: String {
        guard let encodedKey else { return key }
        return "\(key)（原始编码 \(encodedKey)）"
    }

    var preview: Value {
        var item: [String: Value] = [
            "key": .string(key), "size": .int(size), "content_type": .string(contentType),
            "etag": .string(etag), "last_modified": .string(modified),
        ]
        if let versionID { item["version_id"] = .string(versionID) }
        if let encodedKey { item["encoded_key"] = .string(encodedKey) }
        return .object(item)
    }
}
