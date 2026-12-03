import Foundation

struct OSSObjectTag: Equatable, Hashable, Sendable {
    var key: String
    var value: String
}

struct OSSObjectProperties: Equatable, Sendable {
    var contentType: String
    var cacheControl: String
    var contentDisposition: String
    var contentLanguage: String = ""
    var expires: String = ""
    var userMetadata: [String: String]
}

struct EditableProperty: Identifiable, Equatable, Sendable {
    var id = UUID()
    var key: String
    var value: String
}

struct ObjectPropertiesDraft: Equatable, Sendable {
    var contentType: String
    var cacheControl: String
    var contentDisposition: String
    var metadata: [EditableProperty]
    var tags: [EditableProperty]

    static let empty = ObjectPropertiesDraft(
        contentType: "",
        cacheControl: "",
        contentDisposition: "",
        metadata: [],
        tags: []
    )

    var validationErrors: [String] {
        var errors: [String] = []
        for value in [contentType, cacheControl, contentDisposition] where Self.hasNewline(value) {
            errors.append("HTTP 属性不能包含换行")
        }
        errors.append(contentsOf: Self.validateMetadata(metadata))
        if tags.count > 10 { errors.append("最多可添加 10 个标签") }
        if Set(tags.map(\.key)).count != tags.count { errors.append("标签键不能重复") }
        if !objectTags.allSatisfy(\.isValidForOSS) { errors.append("标签键或值的字符或长度无效") }
        return Array(Set(errors)).sorted()
    }

    var isValid: Bool { validationErrors.isEmpty }

    var properties: OSSObjectProperties {
        var userMetadata: [String: String] = [:]
        for row in metadata {
            userMetadata[row.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] = row.value
        }
        return OSSObjectProperties(
            contentType: contentType,
            cacheControl: cacheControl,
            contentDisposition: contentDisposition,
            userMetadata: userMetadata
        )
    }

    var objectTags: [OSSObjectTag] {
        tags.map {
            OSSObjectTag(
                key: $0.key,
                value: $0.value
            )
        }
    }

    private static func validateMetadata(_ rows: [EditableProperty]) -> [String] {
        var errors: [String] = []
        let keys = rows.map { $0.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        if keys.contains(where: \.isEmpty) { errors.append("元数据键不能为空") }
        if Set(keys).count != keys.count { errors.append("元数据键不能重复") }
        if rows.contains(where: { hasNewline($0.key) || hasNewline($0.value) }) {
            errors.append("元数据不能包含换行")
        }
        return errors
    }

    private static func hasNewline(_ value: String) -> Bool {
        value.contains("\r") || value.contains("\n")
    }
}
