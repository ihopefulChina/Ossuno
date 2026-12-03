import Foundation
import Testing
@testable import Ossuno

struct RealOSSSmokeTests {
    private let prefix = "ossuno-smoke/\(UUID().uuidString)/"

    @Test(.enabled(
        if: ProcessInfo.processInfo.environment["REAL_OSS_SMOKE"] == "1",
        "Requires an explicitly selected version-enabled OSS smoke bucket"
    ))
    func uploadListDownloadRenameAndCleanUp() async throws {
        guard let bucketName = ProcessInfo.processInfo.environment["OSSUNO_SMOKE_BUCKET"], !bucketName.isEmpty else {
            throw SmokeFailure.noBucket
        }
        let accounts = AccountStore.load().accounts
        guard let account = accounts.first else { throw SmokeFailure.noSavedAccount }
        let credentials = try AccountStore.credentials(for: account)
        let service = OSSClient(
            credentials: credentials,
            region: account.regionID,
            endpointHost: account.apiHost(for: nil),
            bucket: nil
        )
        let buckets = try await service.listBuckets()
        guard let bucket = buckets.first(where: { $0.name == bucketName }) else { throw SmokeFailure.noBucket }
        let client = service.scoped(to: bucket, account: account)
        guard try await client.bucketVersioningStatus() == .enabled else { throw SmokeFailure.versioningRequired }
        guard try await client.versionsInSmallPrefix(prefix).isEmpty else { throw SmokeFailure.prefixNotEmpty }

        let smallKey = checkedKey("small.txt")
        let largeKey = checkedKey("multipart/large.bin")
        let specialKey = checkedKey("special/空 格+?#.txt")
        let renamedKey = checkedKey("renamed/small-renamed.txt")
        let copiedKey = checkedKey("copied/small-renamed.txt")
        let movedKey = checkedKey("moved/small-renamed.txt")
        let folderRenamedKey = checkedKey("folder-renamed/small-renamed.txt")
        let cleanupKeys = [
            smallKey, largeKey, specialKey, renamedKey,
            copiedKey, movedKey, folderRenamedKey
        ]
        let smallData = Data("Ossuno 1.0.0 real OSS smoke\n".utf8)
        let specialData = Data("路径与签名 smoke ✓\n".utf8)

        let localRoot = FileManager.default.temporaryDirectory
            .appending(path: "ossuno-v100-oss-smoke-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: localRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: localRoot) }
        let largeURL = localRoot.appending(path: "large.bin")
        try Data(repeating: 0xA5, count: Int(OSSClient.multipartThreshold + 257)).write(to: largeURL)

        do {
            try await client.putData(key: smallKey, data: smallData, contentType: "text/plain", acl: .private, allowVersionedCreate: true)
            try await client.putObject(
                key: largeKey,
                fileURL: largeURL,
                contentType: "application/octet-stream",
                acl: .private,
                allowVersionedCreate: true
            )
            try await client.putData(key: specialKey, data: specialData, contentType: "text/plain", acl: .private, allowVersionedCreate: true)

            let listing = try await client.listAllObjects(prefix: prefix)
            guard !listing.truncated else { throw SmokeFailure.incompleteListing }
            #expect(Set(listing.objects.map(\.key)) == Set([smallKey, largeKey, specialKey]))

            #expect(try await client.objectData(key: smallKey) == smallData)
            let downloadURL = localRoot.appending(path: "special-download.txt")
            try await client.download(key: specialKey, to: downloadURL, within: localRoot)
            #expect(try Data(contentsOf: downloadURL) == specialData)

            try await client.renameObject(from: smallKey, to: renamedKey, overwrite: false)
            #expect(!(try await client.objectExists(key: smallKey)))
            #expect(try await client.objectData(key: renamedKey) == smallData)

            try await client.copyPrefix(
                from: checkedKey("renamed/"),
                to: checkedKey("copied/")
            )
            #expect(try await client.objectData(key: copiedKey) == smallData)
            #expect(try await client.objectData(key: renamedKey) == smallData)

            try await client.movePrefix(
                from: checkedKey("copied/"),
                to: checkedKey("moved/")
            )
            #expect(!(try await client.objectExists(key: copiedKey)))
            #expect(try await client.objectData(key: movedKey) == smallData)

            try await client.movePrefix(
                from: checkedKey("moved/"),
                to: checkedKey("folder-renamed/")
            )
            #expect(!(try await client.objectExists(key: movedKey)))
            #expect(try await client.objectData(key: folderRenamedKey) == smallData)

            let signedURL = try #require(client.presignedURL(key: renamedKey))
            #expect(signedURL.scheme == "https")
            #expect(signedURL.path(percentEncoded: false).hasSuffix("/\(renamedKey)"))
        } catch {
            try await clean(client: client, keys: cleanupKeys)
            throw error
        }
        try await clean(client: client, keys: cleanupKeys)
    }

    private func checkedKey(_ suffix: String) -> String {
        let key = prefix + suffix
        precondition(key.hasPrefix(prefix) && key != prefix)
        return key
    }

    private func clean(client: OSSClient, keys: [String]) async throws {
        let versions = try await client.versionsInSmallPrefix(prefix)
        guard versions.allSatisfy({ keys.contains($0.key) }) else { throw SmokeFailure.cleanupFailed(prefix) }
        for (key, versionID) in versions {
            _ = try await client.deleteObject(key: key, versionID: versionID)
        }
        guard try await client.versionsInSmallPrefix(prefix).isEmpty else { throw SmokeFailure.cleanupFailed(prefix) }
    }
}

private enum SmokeFailure: LocalizedError {
    case noSavedAccount
    case noBucket
    case prefixNotEmpty
    case incompleteListing
    case versioningRequired
    case cleanupFailed(String)

    var errorDescription: String? {
        switch self {
        case .noSavedAccount: "没有找到本机已保存的 Ossuno 账号"
        case .noBucket: "请指定当前测试账号可访问的 OSSUNO_SMOKE_BUCKET"
        case .prefixNotEmpty: "冒烟测试前缀不是空的，已拒绝写入"
        case .incompleteListing: "冒烟测试前缀列表不完整，已停止"
        case .versioningRequired: "冒烟测试要求目标 Bucket 已开启版本控制"
        case .cleanupFailed(let prefix): "请检查冒烟测试前缀 \(prefix) 的对象版本"
        }
    }
}
