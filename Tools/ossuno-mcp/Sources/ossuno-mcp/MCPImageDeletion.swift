import CryptoKit
import Foundation
import MCP

/// One instance per stdio server. Nothing is persisted or shared across connections.
actor MCPImageDeletion {
    static let instructions = """
        delete_object / delete_objects 只删除图片。显式指定 bucket 和精确 key 或 keys，不接受目录或通配符。\
        先仅传目标预览，向用户展示清单编号、原始 Key、数量和能否恢复。有 encoded_key 时一并展示，但只用原始 Key 调用。\
        用户明确同意后，原样传回目标、confirm=true 和 \
        confirmation_token，永久删除另需 allow_permanent=true。由用户本人在 Mac 上确认，禁止代点或自动重试。
        """

    static let tools: [Tool] = [false, true].map { batch in
        let target = batch ? "keys" : "key"
        let key: Value = ["type": "string", "minLength": 1, "description": "原始图片 Key，含完整路径"]
        let keys: Value = [
            "type": "array", "items": key, "minItems": 1, "maxItems": .int(ImageDeleteRequest.limit),
            "uniqueItems": true, "description": "同一 Bucket 内的完整图片 Key 列表，按顺序确认",
        ]
        let properties: [String: Value] = [
            "bucket": ["type": "string", "description": "必填，不使用默认 Bucket"],
            target: batch ? keys : key,
            "confirm": ["type": "boolean", "default": false, "description": "默认仅预览。用户明确同意后才传 true"],
            "confirmation_token": ["type": "string", "description": "同一会话内预览返回的 5 分钟一次性令牌"],
            "allow_permanent": ["type": "boolean", "default": false, "description": "仅在用户明确同意不可恢复的永久删除时传 true"],
        ]
        return Tool(
            name: batch ? "delete_objects" : "delete_object",
            description: (batch ? "批量删除最多 \(ImageDeleteRequest.limit) 张图片，逐项报告，遇错停止。" : "删除单张图片。") + instructions,
            inputSchema: [
                "type": "object", "properties": .object(properties), "additionalProperties": false,
                "required": ["bucket", .string(target)],
            ],
            annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: false)
        )
    }

    private struct Plan {
        let request: ImageDeleteRequest
        let profile: SHA256.Digest
        let versioned: Bool
        let images: [DeleteImageSnapshot]
        let expires: ContinuousClock.Instant
        var requestID: Value?

        var warning: String {
            versioned ? "将创建删除标记，保留历史版本。" : "未启用版本控制，将永久删除，无法恢复。"
        }

        func matches(_ other: ImageDeleteRequest, profile: SHA256.Digest) -> Bool {
            self.profile == profile && request.bucket == other.bucket && request.tool == other.tool
                && request.keys.elementsEqual(other.keys) { $0.utf8.elementsEqual($1.utf8) }
        }
    }

    private var pending: [String: Plan] = [:]
    private var active: (id: Value?, task: Task<[String: Value], Error>)?
    private var closed = false
    private var deleting: Set<Data> = []
    private var uploading: [Data: Int] = [:]
    private let now: @Sendable () -> ContinuousClock.Instant
    private let approve: @Sendable (String, String) async -> Bool

    init(
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        approve: @escaping @Sendable (String, String) async -> Bool = MCPImageDeletion.askUser
    ) {
        self.now = now
        self.approve = approve
    }

    // Match the SDK's envelope decoder. An unknown top-level extension need
    // not be representable as MCP.Value for the cancellation to be valid.
    private struct Envelope: Decodable {
        let jsonrpc: String
        let method: String
        let id: Value?
        let params: Value?
    }

    // The SDK waits for a JSON-RPC batch to finish before reading the next
    // message. Observe cancellation at the transport, before dispatch, so a
    // blocked batch cannot hide a cancellation or EOF from a pending write.
    func observeFrame(_ data: Data) {
        guard !pending.isEmpty || active != nil else { return }
        let decoder = JSONDecoder()
        let messages: [Envelope]
        if let single = try? decoder.decode(Envelope.self, from: data) {
            messages = [single]
        } else if let batch = try? decoder.decode([Envelope].self, from: data) {
            messages = batch
        } else {
            return
        }
        for message in messages where message.jsonrpc == "2.0" {
            guard let params = message.params?.objectValue else { continue }
            if message.method == CancelledNotification.name, let id = params["requestId"] {
                pending = pending.filter { $0.value.requestID != id }
                if active?.id == id { active?.task.cancel() }
            } else if message.method == CallTool.name,
                      params["name"] == "delete_object" || params["name"] == "delete_objects",
                      let args = params["arguments"]?.objectValue, args["confirm"] == true,
                      let token = args["confirmation_token"]?.stringValue, let id = message.id {
                // A token can belong to only one request, including queued requests.
                if pending[token]?.requestID != nil {
                    pending[token] = nil
                } else {
                    pending[token]?.requestID = id
                }
            }
        }
    }

    func inputClosed() {
        closed = true
        pending.removeAll()
        active?.task.cancel()
    }

    // Serialize conflicting writes from this connection. Other processes can
    // still write between HEAD and DELETE because OSS has no atomic key guard.
    func withUpload<T: Sendable>(
        bucket: String, key: String, _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        let target = Data("\(bucket)/\(key)".utf8)
        guard !deleting.contains(target) else {
            throw ImageDeletionError("同名图片正在确认删除或删除中，已拒绝上传。")
        }
        uploading[target, default: 0] += 1
        defer {
            uploading[target, default: 0] -= 1
            if uploading[target] == 0 { uploading[target] = nil }
        }
        return try await operation()
    }

    func run(_ request: ImageDeleteRequest, client: MCPOSSClient) async throws -> [String: Value] {
        guard !closed else { throw CancellationError() }
        guard OSSEndpoint.parse(client.profile.apiEndpoint).scheme == "https" else {
            throw ImageDeletionError("删除图片需要 HTTPS Endpoint。")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let profile = SHA256.hash(data: try encoder.encode(client.profile))
        pending = pending.filter { $0.value.expires > now() }
        guard let token = request.token else {
            return try await preview(request, profile: profile, client: client)
        }

        // Consume before the first suspension point, including cancellation and failures.
        guard let plan = pending.removeValue(forKey: token), plan.matches(request, profile: profile),
              plan.requestID != nil || Server.currentHandlerContext == nil else {
            throw ImageDeletionError("令牌无效、已过期或账号与目标不匹配，请重新预览。")
        }
        guard request.allowPermanent == !plan.versioned else {
            throw ImageDeletionError(plan.versioned ? "版本控制已开启，禁止授权永久删除。" :
                "未启用版本控制。需重新预览并明确授权永久删除，才可传 allow_permanent=true。")
        }
        let targets = Set(request.keys.map { Data("\(request.bucket)/\($0)".utf8) })
        guard deleting.isEmpty, targets.isDisjoint(with: uploading.keys) else {
            throw ImageDeletionError("已有删除操作或同名上传正在进行，请稍后重新预览。")
        }
        deleting = targets
        defer {
            active = nil
            deleting.removeAll()
        }
        try Task.checkCancellation()
        let task = Task {
            try await self.confirmAndExecute(plan, previewID: String(token.prefix(8)), client: client)
        }
        active = (plan.requestID, task)
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func confirmAndExecute(
        _ plan: Plan, previewID: String, client: MCPOSSClient
    ) async throws -> [String: Value] {
        let request = plan.request
        let action = plan.versioned ? "删除" : "永久删除"
        let title = "Ossuno · \(action) \(plan.images.count) 张 OSS 图片？"
        let message = """
            Bucket  \(request.bucket)
            \(plan.warning)
            清单 \(previewID) · 请核对全部路径

            \(plan.images.map(\.confirmationLabel).joined(separator: "\n"))
            """
        try Task.checkCancellation()
        guard await approve(title, message) else {
            throw ImageDeletionError("Mac 上未确认、已取消或超时，未删除任何图片。")
        }
        try Task.checkCancellation()
        return await execute(plan, client: client)
    }

    private func preview(
        _ request: ImageDeleteRequest, profile: SHA256.Digest, client: MCPOSSClient
    ) async throws -> [String: Value] {
        let versioned = try await checkVersioning(client, bucket: request.bucket)
        var images: [DeleteImageSnapshot] = []
        for key in request.keys {
            try Task.checkCancellation()
            do {
                images.append(try await client.imageForDeletion(bucket: request.bucket, key: key, versioned: versioned))
            } catch {
                throw ImageDeletionError("第 \(images.count + 1) 张图片预检失败，未删除任何对象。\(Self.reason(error))")
            }
        }
        let token = UUID().uuidString
        let plan = Plan(request: request, profile: profile, versioned: versioned, images: images,
                        expires: now() + .seconds(300))
        if pending.count >= 16, let oldest = pending.min(by: { $0.value.expires < $1.value.expires }) {
            pending[oldest.key] = nil
        }
        pending[token] = plan
        return [
            "status": "preview", "bucket": .string(request.bucket), "count": .int(images.count),
            "versioning": versioned ? "Enabled" : "Unconfigured", "permanent": .bool(!versioned),
            "warning": .string(plan.warning + " 请暂停对相同 Key 的写入，复核和删除之间可能发生并发修改。"),
            "items": .array(images.map(\.preview)), "confirmation_token": .string(token),
            "expires_in_seconds": 300, "preview_id": .string(String(token.prefix(8))),
        ]
    }

    private func checkVersioning(_ client: MCPOSSClient, bucket: String) async throws -> Bool {
        let status: OSSBucketVersioningStatus
        do {
            status = try await client.bucketVersioningStatus(bucket: bucket, forDeletion: true)
        } catch {
            throw ImageDeletionError("无法确认版本控制状态，已拒绝删除。请检查 oss:GetBucketVersioning 权限和响应。")
        }
        switch status {
        case .enabled: return true
        case .unconfigured: return false
        case .suspended: throw ImageDeletionError("Bucket 版本控制已暂停，可能丢失历史版本，已拒绝删除。")
        }
    }

    private func execute(_ plan: Plan, client: MCPOSSClient) async -> [String: Value] {
        let bucket = plan.request.bucket
        var rows = plan.images.map { ["key": Value.string($0.key), "status": Value.string("skipped")] }
        var index = 0
        var sent = false
        var deleted = 0

        func recheck(_ image: DeleteImageSnapshot) async throws {
            try Task.checkCancellation()
            let current = try await client.imageForDeletion(bucket: bucket, key: image.key, versioned: plan.versioned)
            guard current == image else { throw ImageDeletionError("图片在预览后已变化，已停止。") }
        }

        do {
            // Check the rest of the batch before the first write. Each object is
            // checked again just before its own DELETE, including the first one.
            for i in plan.images.indices.dropFirst() {
                index = i
                try await recheck(plan.images[i])
            }
            for (i, image) in plan.images.enumerated() {
                index = i
                try await recheck(image)
                guard try await checkVersioning(client, bucket: bucket) == plan.versioned else {
                    throw ImageDeletionError("Bucket 版本控制状态已变化，已停止。")
                }
                try Task.checkCancellation()
                guard now() < plan.expires else { throw ImageDeletionError("确认已过期，请重新预览。") }
                sent = true
                let marker = try await client.deleteImage(bucket: bucket, key: image.key, versioned: plan.versioned)
                sent = false
                rows[i]["status"] = "deleted"
                if let marker { rows[i]["delete_marker_version_id"] = .string(marker) }
                deleted += 1
            }
        } catch {
            let status = (error as? OSSServiceError)?.statusCode ?? 0
            let uncertain = sent && (!(400...499).contains(status) || status == 408)
            rows[index]["status"] = uncertain ? "unknown" : "failed"
            rows[index]["reason"] = uncertain ? "删除结果不确定，请先核对 OSS，切勿自动重试。" : .string(Self.reason(error))
        }
        return [
            "status": deleted == rows.count ? "complete" : "stopped", "bucket": .string(bucket),
            "permanent": .bool(!plan.versioned), "deleted_count": .int(deleted),
            "count": .int(rows.count), "items": .array(rows.map(Value.object)),
        ]
    }

    private static func reason(_ error: Error) -> String {
        if let error = error as? ImageDeletionError { return error.message }
        if let error = error as? OSSServiceError, error.statusCode > 0 {
            return "OSS 请求失败（HTTP \(error.statusCode)），请检查对象及访问权限。"
        }
        return "请求取消或网络异常，已停止。"
    }

    // A tool caller can echo a token by itself. Require a separate local decision
    // with Cancel as the default. No GUI, timeout or dismissal all fail closed.
    private static func askUser(title: String, message: String) async -> Bool {
        guard !Task.isCancelled, let alert = DeleteAlert(title: title, message: message) else { return false }
        return await alert.confirmed()
    }
}

// A single immutable notification handle. Only the worker awaits its response,
// and the cancellation handler can dismiss it without waiting for the timeout.
private final class DeleteAlert: @unchecked Sendable {
    private let alert: CFUserNotification

    init?(title: String, message: String) {
        let options: [String: String] = [
            kCFUserNotificationAlertHeaderKey as String: title,
            kCFUserNotificationAlertMessageKey as String: message,
            kCFUserNotificationDefaultButtonTitleKey as String: "取消",
            kCFUserNotificationAlternateButtonTitleKey as String: "确认删除",
        ]
        var error: Int32 = 0
        guard let notice = CFUserNotificationCreate(nil, 45, kCFUserNotificationCautionAlertLevel,
                                                     &error, options as CFDictionary), error == 0 else { return nil }
        alert = notice
    }

    func confirmed() async -> Bool {
        await withTaskCancellationHandler {
            guard !Task.isCancelled else { return false }
            return await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async { [self] in
                    var response: CFOptionFlags = 0
                    let result = CFUserNotificationReceiveResponse(alert, 45, &response)
                    continuation.resume(returning: result == 0 && response == kCFUserNotificationAlternateResponse)
                }
            }
        } onCancel: {
            CFUserNotificationCancel(self.alert)
        }
    }
}
