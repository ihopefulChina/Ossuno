import AppKit
import Foundation
import Testing
@testable import Ossuno

@MainActor
struct AppModelTests {
    @Test func ordinaryBannerUsesShortDisplayDurationWithoutAnAction() {
        let banner = BannerMessage(text: "已复制链接", isError: false)

        #expect(banner.action == nil)
        #expect(banner.displayDuration == .milliseconds(2_400))
    }

    @Test func undoBannerUsesLongDisplayDurationAndSemanticAction() {
        let banner = BannerMessage(
            text: "已重命名“封面.png”",
            isError: false,
            action: .undoCloudOperation
        )

        #expect(banner.action == .undoCloudOperation)
        #expect(banner.displayDuration == .milliseconds(5_500))
    }

    @Test func presentingUndoFeedbackPreservesTheSemanticAction() {
        let model = AppModel(kind: .settings, services: AppServices(accounts: []))

        model.present("已移动 2 项", action: .undoCloudOperation)

        #expect(model.banner?.text == "已移动 2 项")
        #expect(model.banner?.isError == false)
        #expect(model.banner?.action == .undoCloudOperation)
    }

    @Test func preferredBrowserViewPersists() {
        let defaults = Self.defaults()
        let first = AppSettings(defaults: defaults)

        first.preferredViewMode = .list

        #expect(AppSettings(defaults: defaults).preferredViewMode == .list)
    }

    @Test func browserDoesNotHideUnknownObjectTypesByDefault() {
        let defaults = Self.defaults()
        let settings = AppSettings(defaults: defaults)
        let browser = BrowserModel(defaults: defaults)
        browser.objects = [
            OSSObject(
                key: "database.dump",
                size: 1,
                etag: "dump",
                lastModified: nil,
                storageClass: "Standard"
            )
        ]

        #expect(!settings.imagesOnly)
        #expect(!browser.imagesOnly)
        #expect(browser.visibleObjects.map(\.key) == ["database.dump"])
    }

    @Test func materialFilterChoicePersists() {
        let defaults = Self.defaults()
        let settings = AppSettings(defaults: defaults)

        settings.imagesOnly = true
        #expect(AppSettings(defaults: defaults).imagesOnly)

        settings.imagesOnly = false
        #expect(!AppSettings(defaults: defaults).imagesOnly)
    }

    @Test func textEditingDetectionCoversFieldEditorsAndSecureFields() {
        let editor = NSTextView()
        let secureField = NSSecureTextField()
        let unrelated = NSView()

        #expect(BrowserKeyEvent.isEditingText(responder: editor, fieldEditor: editor))
        #expect(BrowserKeyEvent.isEditingText(responder: secureField, fieldEditor: editor))
        #expect(!BrowserKeyEvent.isEditingText(responder: unrelated, fieldEditor: editor))
    }

    @Test func browserShortcutsRespectTheFocusedResponderRegionAndNativeControls() {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1_000, height: 700),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 1_000, height: 700))
        window.contentView = root
        let browserRegion = CGRect(x: 250, y: 0, width: 750, height: 650)

        let sidebar = NSTableView(frame: CGRect(x: 0, y: 0, width: 240, height: 650))
        let browserTable = NSTableView(frame: CGRect(x: 280, y: 0, width: 700, height: 600))
        let browserButton = NSButton(frame: CGRect(x: 800, y: 610, width: 120, height: 28))
        root.addSubview(sidebar)
        root.addSubview(browserTable)
        root.addSubview(browserButton)

        #expect(!BrowserShortcutScope.shouldHandle(
            responder: sidebar,
            window: window,
            browserRegion: browserRegion
        ))
        #expect(BrowserShortcutScope.shouldHandle(
            responder: browserTable,
            window: window,
            browserRegion: browserRegion
        ))
        #expect(!BrowserShortcutScope.shouldHandle(
            responder: browserButton,
            window: window,
            browserRegion: browserRegion
        ))
    }

    @Test func editingAccountDraftKeepsThePersistedIdentityBeforeKeychainLoading() {
        let account = OSSAccount(
            id: UUID(),
            name: "Production",
            accessKeyId: "LTAI-existing",
            regionID: "cn-shanghai",
            endpointOverride: "https://oss.example.test",
            cdnDomain: "cdn.example.test",
            defaultACL: .private,
            prefixTemplate: "assets/{yyyy}/",
            useTransferAccelerate: true,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        let draft = AccountSheet.initialDraft(editing: account)

        #expect(draft.id == account.id)
        #expect(draft.name == account.name)
        #expect(draft.accessKeyId == account.accessKeyId)
        #expect(draft.regionID == account.regionID)
        #expect(draft.endpointOverride == account.endpointOverride)
        #expect(draft.cdnDomain == account.cdnDomain)
        #expect(draft.defaultACL == account.defaultACL)
        #expect(draft.prefixTemplate == account.prefixTemplate)
        #expect(draft.useTransferAccelerate == account.useTransferAccelerate)
        #expect(draft.createdAt == account.createdAt)
        #expect(draft.secret.isEmpty)
        #expect(draft.token.isEmpty)
    }

    @Test func newAccountDraftStillGetsANewIdentity() {
        let draft = AccountSheet.initialDraft(editing: nil)

        #expect(draft.name.isEmpty)
        #expect(draft.accessKeyId.isEmpty)
        #expect(draft.secret.isEmpty)
    }

    @Test func newWindowUsesPreferredBrowserView() {
        let defaults = Self.defaults()
        let settings = AppSettings(defaults: defaults)
        settings.preferredViewMode = .list
        let services = AppServices(accounts: [], settings: settings)

        let model = AppModel(services: services)

        #expect(model.browser.viewMode == .list)
    }

    @Test func informationIsAvailableOnlyInsideABucket() {
        let model = AppModel(kind: .settings, services: AppServices(accounts: []))

        #expect(!model.canShowInformation)

        let bucket = OSSBucket(
            name: "design-assets",
            regionID: "cn-hangzhou",
            location: "oss-cn-hangzhou",
            extranetEndpoint: "oss-cn-hangzhou.aliyuncs.com",
            createdAt: nil
        )
        model.buckets = [bucket]
        model.selectedBucketName = bucket.name

        #expect(model.canShowInformation)
    }

    @Test func applyingPreferredViewUpdatesEveryOpenWindow() {
        let defaults = Self.defaults()
        let services = AppServices(accounts: [], settings: AppSettings(defaults: defaults))
        let first = AppModel(services: services)
        let second = AppModel(services: services)
        let settings = AppModel(kind: .settings, services: services)

        settings.applyPreferredViewModeToAllSessions(.list)

        #expect(first.browser.viewMode == .list)
        #expect(second.browser.viewMode == .list)
        #expect(settings.settings.preferredViewMode == .list)
    }

    @Test func testingAnAccountDoesNotChangeTheCurrentSelection() async throws {
        let account = OSSAccount(
            id: UUID(),
            name: "Studio",
            accessKeyId: "test",
            regionID: "cn-hangzhou",
            endpointOverride: "",
            cdnDomain: "",
            defaultACL: .default,
            prefixTemplate: "",
            useTransferAccelerate: false,
            createdAt: .now
        )
        let transport = AccountTestTransport()
        let services = AppServices(accounts: [account])
        let model = AppModel(kind: .settings, services: services) { _, _ in
            OSSClient(
                credentials: OSSCredentials(
                    accessKeyId: "test",
                    accessKeySecret: "secret",
                    securityToken: nil
                ),
                region: "cn-hangzhou",
                endpointHost: "oss-cn-hangzhou.aliyuncs.com",
                bucket: nil,
                transport: transport,
                testingVersioningStatusOverride: .disabled
            )
        }
        model.selectedAccountID = nil

        let bucketCount = try await model.testAccount(account)

        #expect(bucketCount == 2)
        #expect(model.selectedAccountID == nil)
    }

    @Test func bucketSearchUsesTheSelectedAccountAndBucket() async {
        let account = Self.account()
        let bucket = Self.bucket()
        let transport = BrowserSearchTransport()
        let model = Self.model(account: account, bucket: bucket, transport: transport)
        model.browser.searchText = "hero"
        model.searchScope = .bucket

        await model.runBucketSearch()

        #expect(model.searchController.activeQuery?.accountID == account.id)
        #expect(model.searchController.activeQuery?.bucketName == bucket.name)
        #expect(model.searchController.results.map(\.key) == ["art/hero.png"])
    }

    @Test func openingSearchResultNavigatesToItsFolderAndSelectsIt() async {
        let account = Self.account()
        let bucket = Self.bucket()
        let transport = BrowserSearchTransport()
        let model = Self.model(account: account, bucket: bucket, transport: transport)
        let object = OSSObject(
            key: "art/hero.png",
            size: 42,
            etag: "hero",
            lastModified: nil,
            storageClass: "Standard"
        )

        await model.openSearchResult(object)

        #expect(model.browser.prefix == "art/")
        #expect(model.browser.selectedKeys == [object.key])
    }

    @Test func openingUnknownSearchResultTemporarilyRevealsItWithoutChangingTheFilter() async {
        let account = Self.account()
        let bucket = Self.bucket()
        let transport = BrowserSearchTransport()
        let model = Self.model(account: account, bucket: bucket, transport: transport)
        model.settings.imagesOnly = true
        model.browser.imagesOnly = true
        let object = OSSObject(
            key: "art/database.dump",
            size: 84,
            etag: "dump",
            lastModified: nil,
            storageClass: "Standard"
        )

        await model.openSearchResult(object)

        #expect(model.settings.imagesOnly)
        #expect(model.browser.imagesOnly)
        #expect(model.browser.transientlyRevealedKey == object.key)
        #expect(model.browser.visibleObjects.contains(where: { $0.key == object.key }))
        #expect(model.browser.selectedKeys == [object.key])

        model.browser.navigate(to: "elsewhere/")

        #expect(model.browser.transientlyRevealedKey == nil)
        #expect(!model.browser.visibleObjects.contains(where: { $0.key == object.key }))
    }

    @Test func changingBucketClearsBucketSearchResults() async {
        let account = Self.account()
        let bucket = Self.bucket()
        let transport = BrowserSearchTransport()
        let model = Self.model(account: account, bucket: bucket, transport: transport)
        model.browser.searchText = "hero"
        model.searchScope = .bucket
        await model.runBucketSearch()

        model.selectBucket(
            OSSBucket(
                name: "archive",
                regionID: bucket.regionID,
                location: bucket.location,
                extranetEndpoint: bucket.extranetEndpoint,
                createdAt: nil
            )
        )

        #expect(model.searchController.results.isEmpty)
        #expect(model.searchController.activeQuery == nil)
    }

    @Test func clickingTheSelectedBucketAtRootDoesNotResetNavigation() {
        let account = Self.account()
        let bucket = Self.bucket()
        let transport = BrowserSearchTransport()
        let model = Self.model(account: account, bucket: bucket, transport: transport)
        model.browser.prefix = ""
        model.browser.backStack = ["art/"]

        model.applySidebarSelection(.bucket(bucket.name))

        #expect(model.selectedBucketName == bucket.name)
        #expect(model.browser.prefix == "")
        #expect(model.browser.backStack == ["art/"])
    }

    @Test func clickingTheCurrentBucketFromASubfolderReturnsToRoot() {
        let account = Self.account()
        let bucket = Self.bucket()
        let transport = BrowserSearchTransport()
        let model = Self.model(account: account, bucket: bucket, transport: transport)
        model.browser.prefix = "art/"
        model.browser.backStack = [""]

        model.applySidebarSelection(.bucket(bucket.name))

        #expect(model.selectedBucketName == bucket.name)
        #expect(model.browser.prefix == "")
        #expect(model.browser.backStack.isEmpty)
    }

    @Test func copyURLsUsesTheOriginalObjectAddressWithoutSignedQuery() {
        let account = Self.account()
        let bucket = Self.bucket()
        let model = Self.model(account: account, bucket: bucket, transport: AccountTestTransport())
        model.browser.imagesOnly = false
        model.browser.objects = [
            OSSObject(key: "art/hero.png", size: 10, etag: "a", lastModified: nil, storageClass: "Standard")
        ]
        model.browser.replaceSelection(["art/hero.png"])

        #expect(account.prefersSignedLinks)

        model.copyURLs(style: .plain)
        let plain = NSPasteboard.general.string(forType: .string)
        #expect(plain == "https://design-assets.oss-cn-hangzhou.aliyuncs.com/art/hero.png")
        #expect(plain?.contains("?") != true)
        #expect(model.banner?.text == "已复制 1 条链接")

        model.copyURLs(style: .markdown)
        #expect(
            NSPasteboard.general.string(forType: .string)
                == "![hero.png](https://design-assets.oss-cn-hangzhou.aliyuncs.com/art/hero.png)"
        )
    }

    @Test func copySelectionMakesPasteAvailable() {
        let account = Self.account()
        let bucket = Self.bucket()
        let model = Self.model(account: account, bucket: bucket, transport: AccountTestTransport())
        model.browser.imagesOnly = false
        model.browser.objects = [
            OSSObject(key: "cover.png", size: 10, etag: "a", lastModified: nil, storageClass: "Standard")
        ]
        model.browser.replaceSelection(["cover.png"])

        #expect(model.canCopyCloudItems)

        model.copyCloudSelection()

        #expect(model.cloudClipboard?.objectKeys == ["cover.png"])
        #expect(model.cloudClipboard?.bucketName == bucket.name)
        #expect(model.banner?.text.contains("已复制") == true)
    }

    @Test func bucketSearchIsActiveOnlyForBucketScopeQueries() {
        let account = Self.account()
        let bucket = Self.bucket()
        let model = Self.model(account: account, bucket: bucket, transport: AccountTestTransport())

        model.searchScope = .folder
        model.browser.searchText = "hero"
        #expect(!model.isBucketSearchActive)

        model.searchScope = .bucket
        #expect(model.isBucketSearchActive)

        model.browser.searchText = "  "
        model.searchFilter = .all
        #expect(!model.isBucketSearchActive)

        model.searchFilter = .largeObjects
        #expect(model.isBucketSearchActive)
    }

    @Test func folderSearchTextStillShowsTheScopePicker() {
        let account = Self.account()
        let bucket = Self.bucket()
        let model = Self.model(account: account, bucket: bucket, transport: AccountTestTransport())

        #expect(!model.showsSearchChrome)

        model.browser.searchText = "hero"
        #expect(model.showsSearchChrome)
        #expect(!model.isBucketSearchActive)

        model.browser.searchText = ""
        model.searchScope = .bucket
        #expect(model.showsSearchChrome)
    }

    @Test func largeObjectSearchSelectionDrivesCopyAndDelete() async {
        let account = Self.account()
        let bucket = Self.bucket()
        let model = Self.model(account: account, bucket: bucket, transport: BrowserSearchTransport())
        model.searchScope = .bucket
        model.searchFilter = .all
        model.browser.searchText = "dump"
        await model.runBucketSearch()

        model.browser.replaceSelection(["unrelated-folder-item.png"])
        model.selectSearchKeys(["art/database.dump"])

        #expect(model.actionableSelectionKeys == ["art/database.dump"])
        #expect(model.actionableObjects.map(\.key) == ["art/database.dump"])
        #expect(model.canCopyCloudItems)

        let payload = model.cloudDragPayload(clickedKey: "art/database.dump")
        #expect(payload.objectKeys == ["art/database.dump"])
        #expect(payload.folderPrefixes.isEmpty)

        model.copyCloudSelection()
        #expect(model.cloudClipboard?.objectKeys == ["art/database.dump"])

        model.requestDeleteSelection()
        #expect(model.wantsDeleteConfirmation)
        #expect(model.deleteDialogTitle.contains("database.dump"))
    }

    @Test func searchContextMenuKeepsAMultiSelection() async {
        let account = Self.account()
        let bucket = Self.bucket()
        let model = Self.model(account: account, bucket: bucket, transport: BrowserSearchTransport())
        model.searchScope = .bucket
        model.browser.searchText = "art/"
        await model.runBucketSearch()

        model.selectSearchKeys(["art/hero.png", "art/database.dump"])
        model.selectForContextMenu("art/hero.png")

        #expect(model.searchSelectedKeys == ["art/hero.png", "art/database.dump"])
        #expect(model.menuActionKeys(clickedKey: "art/hero.png") == ["art/hero.png", "art/database.dump"])
        #expect(model.deleteMenuTitle(clickedKey: "art/hero.png") == "删除 2 项")
    }

    @Test func searchContextActionsTargetSearchHitsNotTheHiddenFolder() async {
        let account = Self.account()
        let bucket = Self.bucket()
        let model = Self.model(account: account, bucket: bucket, transport: BrowserSearchTransport())
        model.searchScope = .bucket
        model.browser.searchText = "dump"
        await model.runBucketSearch()
        model.selectSearchKeys(["art/database.dump"])

        #expect(model.object(forKey: "art/database.dump")?.size == 84)
        #expect(model.object(forKey: "cover.png") == nil)

        let actions = BrowserContextActions.live(
            model: model,
            kind: .bucketSearch,
            showFileImporter: {}
        )
        #expect(actions.tableItemIDs == ["art/database.dump"])
        #expect(actions.showsRevealInFolder)
        #expect(actions.usesSearchEmptyMenu)
        #expect(actions.viewMode == .list)
        #expect(actions.selectedKeys() == ["art/database.dump"])
    }

    @Test func inspectorObjectFollowsSearchSelectionNotTheHiddenFolder() async {
        let account = Self.account()
        let bucket = Self.bucket()
        let model = Self.model(account: account, bucket: bucket, transport: BrowserSearchTransport())
        model.searchScope = .bucket
        model.browser.searchText = "dump"
        await model.runBucketSearch()
        model.browser.imagesOnly = false
        model.browser.objects = [
            OSSObject(key: "cover.png", size: 10, etag: "a", lastModified: nil, storageClass: "Standard")
        ]
        model.browser.replaceSelection(["cover.png"])
        model.selectSearchKeys(["art/database.dump"])

        #expect(model.inspectorObject?.key == "art/database.dump")
        #expect(model.inspectorSurface == .object(model.inspectorObject!))
    }

    @Test func inspectorSurfaceUsesSearchSelectionInsteadOfTheHiddenFolder() async {
        let account = Self.account()
        let bucket = Self.bucket()
        let model = Self.model(account: account, bucket: bucket, transport: BrowserSearchTransport())
        model.searchScope = .bucket
        model.browser.searchText = "dump"
        await model.runBucketSearch()
        model.browser.imagesOnly = false
        model.browser.objects = [
            OSSObject(key: "cover.png", size: 10, etag: "a", lastModified: nil, storageClass: "Standard")
        ]
        model.browser.replaceSelection(["cover.png"])
        model.selectSearchKeys(["art/database.dump"])

        #expect(model.inspectorSurface == .object(model.searchSelectedObjects[0]))

        model.browser.searchText = "art/"
        await model.runBucketSearch()
        model.selectSearchKeys(["art/hero.png", "art/database.dump"])
        if case .multiple(let count, let folders, let objects) = model.inspectorSurface {
            #expect(count == 2)
            #expect(folders == 0)
            #expect(Set(objects.map(\.key)) == ["art/hero.png", "art/database.dump"])
        } else {
            Issue.record("expected a multi-selection inspector surface, got \(model.inspectorSurface)")
        }

        model.clearVisibleSelection()
        #expect(model.inspectorSurface == .searchEmpty)
    }

    @Test func inspectorSurfaceUsesTheSelectedFolderInsteadOfTheCurrentPrefix() {
        let account = Self.account()
        let bucket = Self.bucket()
        let model = Self.model(account: account, bucket: bucket, transport: AccountTestTransport())
        model.browser.imagesOnly = false
        model.browser.prefix = ""
        model.browser.folders = [OSSFolder(prefix: "art/")]
        model.browser.objects = [
            OSSObject(key: "cover.png", size: 10, etag: "a", lastModified: nil, storageClass: "Standard")
        ]
        model.browser.replaceSelection(["art/"])

        if case .folder(let prefix) = model.inspectorSurface {
            #expect(prefix == "art/")
        } else {
            Issue.record("expected a selected-folder inspector surface, got \(model.inspectorSurface)")
        }
    }

    @Test func openingFilesWithoutAWorkspacePromptsInsteadOfStayingSilent() {
        let model = AppModel(kind: .settings, services: AppServices(accounts: []))
        let url = URL(fileURLWithPath: "/tmp/cover.png")

        model.ingestIncoming([url])

        #expect(model.pendingOpenURLs == [url])
        #expect(model.banner?.isError == true)
        #expect(model.banner?.text.contains("存储空间") == true)
        #expect(model.showAccountSheet)
    }

    @Test func incomingFilesPreferAWindowThatAlreadyHasAWorkspace() {
        let account = Self.account()
        let bucket = Self.bucket()
        let services = AppServices(accounts: [account])
        let idle = AppModel(kind: .window, services: services) { _, _ in
            OSSClient(
                credentials: OSSCredentials(accessKeyId: "test", accessKeySecret: "secret", securityToken: nil),
                region: "cn-hangzhou",
                endpointHost: "oss-cn-hangzhou.aliyuncs.com",
                bucket: nil,
                transport: AccountTestTransport()
            )
        }
        let ready = AppModel(kind: .window, services: services) { _, _ in
            OSSClient(
                credentials: OSSCredentials(accessKeyId: "test", accessKeySecret: "secret", securityToken: nil),
                region: "cn-hangzhou",
                endpointHost: "oss-cn-hangzhou.aliyuncs.com",
                bucket: bucket.name,
                transport: AccountTestTransport()
            )
        }
        idle.selectedAccountID = account.id
        ready.selectedAccountID = account.id
        ready.buckets = [bucket]
        ready.selectedBucketName = bucket.name
        services.focused = idle

        let url = URL(fileURLWithPath: "/tmp/hero.png")
        services.routeIncoming([url])

        #expect(ready.pendingOpenURLs == [url])
        #expect(idle.pendingOpenURLs.isEmpty)
    }

    @Test func searchDeleteDialogKeepsPendingNamesAfterResultsClear() async {
        let account = Self.account()
        let bucket = Self.bucket()
        let model = Self.model(account: account, bucket: bucket, transport: BrowserSearchTransport())
        model.searchScope = .bucket
        model.browser.searchText = "dump"
        await model.runBucketSearch()
        model.selectSearchKeys(["art/database.dump"])
        model.requestDeleteSelection()

        model.searchController.clear()
        #expect(model.deleteDialogTitle.contains("database.dump"))
        #expect(model.deleteDialogMessage.contains("database.dump"))
    }

    @Test func confirmedSearchDeleteStillRunsAfterResultsAreCleared() async {
        let account = Self.account()
        let bucket = Self.bucket()
        let transport = RecordingDeleteTransport()
        let model = Self.model(account: account, bucket: bucket, transport: transport)
        model.searchScope = .bucket
        model.browser.searchText = "dump"
        await model.runBucketSearch()
        model.selectSearchKeys(["art/database.dump"])
        model.requestDeleteSelection()

        #expect(model.wantsDeleteConfirmation)
        model.searchController.clear()
        #expect(model.searchController.results.isEmpty)
        #expect(model.isBucketSearchActive)

        await model.deleteSelection()

        #expect(await transport.deletedKeys == ["art/database.dump"])
        #expect(model.banner?.text.contains("已删除") == true)
    }

    @Test func searchDownloadsKeepParentPrefixes() async {
        let account = Self.account()
        let bucket = Self.bucket()
        let model = Self.model(account: account, bucket: bucket, transport: BrowserSearchTransport())
        let first = OSSObject(
            key: "a/hero.png",
            size: 1,
            etag: "a",
            lastModified: nil,
            storageClass: "Standard"
        )
        let second = OSSObject(
            key: "b/hero.png",
            size: 1,
            etag: "b",
            lastModified: nil,
            storageClass: "Standard"
        )

        #expect(model.downloadRelativePath(for: first, preserveKeyPath: true) == "a/hero.png")
        #expect(model.downloadRelativePath(for: second, preserveKeyPath: true) == "b/hero.png")
        #expect(model.downloadRelativePath(for: first, preserveKeyPath: false) == "hero.png")
        let colon = OSSObject(
            key: "dir/file:name.png",
            size: 1,
            etag: "c",
            lastModified: nil,
            storageClass: "Standard"
        )
        #expect(model.downloadRelativePath(for: colon, preserveKeyPath: false) == "file-name.png")
        #expect(model.downloadRelativePath(for: colon, preserveKeyPath: true) == "dir/file-name.png")

        let dest = FileManager.default.temporaryDirectory
            .appending(path: "ossuno-search-download-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dest) }

        await model.startDownloads(
            objects: [first, second],
            folders: [],
            to: dest,
            preserveObjectKeyPath: true
        )

        let relative = Set(model.transfers.jobs.compactMap { job -> String? in
            guard let path = job.localURL?.standardizedFileURL.path else { return nil }
            let root = dest.standardizedFileURL.path + "/"
            guard path.hasPrefix(root) else { return nil }
            return String(path.dropFirst(root.count))
        })
        #expect(relative == ["a/hero.png", "b/hero.png"])
    }

    @Test func searchRenamePresentsAnErrorWhenTheFolderListingCannotRevealTheHit() async throws {
        let account = Self.account()
        let bucket = Self.bucket()
        let model = Self.model(
            account: account,
            bucket: bucket,
            transport: SearchThenEmptyFolderTransport()
        )
        model.searchScope = .bucket
        model.browser.searchText = "dump"
        await model.runBucketSearch()
        model.selectSearchKeys(["art/database.dump"])

        model.requestRename(key: "art/database.dump")
        try await Self.waitUntil {
            model.banner?.isError == true
                && model.banner?.text.contains("无法重命名") == true
        }

        #expect(model.browser.renameSession == nil)
        #expect(model.banner?.text.contains("打开所在文件夹") == true)
    }

    @Test func copyWithoutSelectionDoesNotCreateAClipboard() {
        let account = Self.account()
        let bucket = Self.bucket()
        let model = Self.model(account: account, bucket: bucket, transport: AccountTestTransport())
        model.browser.imagesOnly = false
        model.browser.objects = [
            OSSObject(key: "cover.png", size: 10, etag: "a", lastModified: nil, storageClass: "Standard")
        ]

        model.copyCloudSelection()

        #expect(model.cloudClipboard == nil)
        #expect(!model.canCopyCloudItems)
    }

    @Test func copyClickedKeyWorksWithoutAPriorSelection() {
        let account = Self.account()
        let bucket = Self.bucket()
        let model = Self.model(account: account, bucket: bucket, transport: AccountTestTransport())
        model.browser.imagesOnly = false
        model.browser.folders = [OSSFolder(prefix: "art/")]
        model.browser.objects = [
            OSSObject(key: "cover.png", size: 10, etag: "a", lastModified: nil, storageClass: "Standard")
        ]

        model.copyCloudSelection(clickedKey: "art/")

        #expect(model.cloudClipboard?.folderPrefixes == ["art/"])
        #expect(model.canPasteCloudItems)
        #expect(model.canPaste)
    }

    @Test func copyPasteInTheSameFolderKeepsBothNames() {
        #expect(
            CloudObjectOperation.copyDestination(
                source: "cover.png",
                destinationPrefix: "",
                isFolder: false,
                reserved: []
            ) == "cover 2.png"
        )
        #expect(
            CloudObjectOperation.copyDestination(
                source: "art/",
                destinationPrefix: "",
                isFolder: true,
                reserved: []
            ) == "art 2/"
        )
        #expect(
            CloudObjectOperation.copyDestination(
                source: "cover.png",
                destinationPrefix: "art/",
                isFolder: false,
                reserved: []
            ) == "art/cover.png"
        )
        #expect(
            CloudObjectOperation.copyDestination(
                source: "cover.png",
                destinationPrefix: "art/",
                isFolder: false,
                reserved: ["art/cover.png"]
            ) == "art/cover 2.png"
        )
    }

    @Test func cloudClipboardRoundTripsThroughPasteboard() {
        let payload = CloudDragPayload(
            accountID: UUID(),
            bucketName: "design-assets",
            sourceRegionID: "cn-hangzhou",
            objectKeys: ["cover.png"],
            folderPrefixes: ["art/"]
        )
        let board = NSPasteboard.withUniqueName()

        CloudClipboard.write(payload, mode: .move, to: board)

        #expect(CloudClipboard.read(from: board)?.payload == payload)
        #expect(CloudClipboard.read(from: board)?.mode == .move)
    }

    @Test func cutSelectionUsesMoveOnPaste() {
        let account = Self.account()
        let bucket = Self.bucket()
        let model = Self.model(account: account, bucket: bucket, transport: AccountTestTransport())
        model.browser.imagesOnly = false
        model.browser.objects = [
            OSSObject(key: "cover.png", size: 10, etag: "a", lastModified: nil, storageClass: "Standard")
        ]
        model.browser.replaceSelection(["cover.png"])

        model.cutCloudSelection()

        #expect(model.cloudClipboard?.objectKeys == ["cover.png"])
        #expect(model.cloudClipboardMode == .move)
        #expect(model.pasteMenuTitle == "移动到此处")
        #expect(model.banner?.text.contains("已剪切") == true)
    }

    @Test func replacingThePasteboardInvalidatesTheInMemoryCloudClipboard() {
        let account = Self.account()
        let bucket = Self.bucket()
        let model = Self.model(account: account, bucket: bucket, transport: AccountTestTransport())
        model.browser.imagesOnly = false
        model.browser.objects = [
            OSSObject(key: "cover.png", size: 10, etag: "a", lastModified: nil, storageClass: "Standard")
        ]
        model.browser.replaceSelection(["cover.png"])
        model.copyCloudSelection()
        #expect(model.canPasteCloudItems)

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("unrelated", forType: .string)

        #expect(model.cloudClipboard != nil)
        #expect(!model.canPasteCloudItems)
        #expect(model.resolvedClipboardItem == nil)
    }

    @Test func moveStaysInPlaceWhenPastingIntoTheSameFolder() {
        #expect(
            CloudObjectOperation.staysInPlace(
                objectKeys: ["cover.png"],
                folderPrefixes: [],
                destinationPrefix: ""
            )
        )
        #expect(
            !CloudObjectOperation.staysInPlace(
                objectKeys: ["cover.png"],
                folderPrefixes: [],
                destinationPrefix: "art/"
            )
        )
    }

    @Test func folderDeleteUsesClickedKeyEvenIfSelectionClears() {
        let account = Self.account()
        let bucket = Self.bucket()
        let model = Self.model(account: account, bucket: bucket, transport: AccountTestTransport())
        model.browser.imagesOnly = false
        model.browser.folders = [OSSFolder(prefix: "art/")]
        model.browser.replaceSelection(["art/"])

        model.requestDeleteSelection(keys: ["art/"])
        model.browser.clearSelection()

        #expect(model.wantsDeleteConfirmation)
        #expect(model.deleteDialogTitle.contains("art"))
    }

    @Test func organizingCloudBlocksDeleteConfirmation() {
        let account = Self.account()
        let bucket = Self.bucket()
        let transport = BrowserSearchTransport()
        let model = Self.model(account: account, bucket: bucket, transport: transport)
        model.browser.objects = [
            OSSObject(key: "a.txt", size: 1, etag: "a", lastModified: nil, storageClass: "Standard")
        ]
        model.browser.imagesOnly = false
        model.browser.replaceSelection(["a.txt"])
        #expect(model.beginOrganizingCloud(accountID: account.id, bucketName: bucket.name))
        defer { model.endOrganizingCloud() }

        model.requestDeleteSelection()

        #expect(model.wantsDeleteConfirmation == false)
        #expect(model.banner?.isError == true)
    }

    @Test func savingDoesNotResurrectAnAccountDeletedInAnotherWindow() throws {
        let account = Self.account()
        #expect(throws: AccountSaveError.accountDeleted) {
            try AppModel.mergingSavedAccount(account, into: [], isUpdatingExisting: true)
        }

        let created = try AppModel.mergingSavedAccount(
            account,
            into: [],
            isUpdatingExisting: false
        )
        #expect(created == [account])

        var updated = account
        updated.name = "Studio 2"
        let replaced = try AppModel.mergingSavedAccount(
            updated,
            into: [account],
            isUpdatingExisting: true
        )
        #expect(replaced == [updated])
    }

    @Test func organizingOneWindowBlocksTheSameBucketInAnotherWindow() {
        let account = Self.account()
        let bucket = Self.bucket()
        let services = AppServices(accounts: [account])
        let first = Self.windowModel(account: account, bucket: bucket, services: services)
        let second = Self.windowModel(account: account, bucket: bucket, services: services)

        #expect(first.beginOrganizingCloud(accountID: account.id, bucketName: bucket.name))
        #expect(!second.beginOrganizingCloud(accountID: account.id, bucketName: bucket.name))
        #expect(second.banner?.isError == true)
        first.endOrganizingCloud()
        #expect(second.beginOrganizingCloud(accountID: account.id, bucketName: bucket.name))
        second.endOrganizingCloud()
    }

    @Test func organizingScopeDoesNotFollowTheCurrentSelection() {
        let account = Self.account()
        let bucket = Self.bucket()
        var other = Self.bucket()
        other.name = "other-assets"
        let services = AppServices(accounts: [account])
        let model = Self.windowModel(account: account, bucket: bucket, services: services)
        model.buckets = [bucket, other]

        #expect(model.beginOrganizingCloud(accountID: account.id, bucketName: bucket.name))
        model.selectedBucketName = other.name

        #expect(model.isOrganizing(accountID: account.id, bucketName: bucket.name))
        #expect(!model.isOrganizing(accountID: account.id, bucketName: other.name))
        #expect(model.isBucketOrganizing(accountID: account.id, bucketName: bucket.name))
        #expect(!model.isBucketOrganizing(accountID: account.id, bucketName: other.name))
        model.endOrganizingCloud()
    }

    @Test func organizingOneWindowDisablesTheSameBucketInAnotherWindow() {
        let account = Self.account()
        let bucket = Self.bucket()
        let services = AppServices(accounts: [account])
        let first = Self.windowModel(account: account, bucket: bucket, services: services)
        let second = Self.windowModel(account: account, bucket: bucket, services: services)
        second.browser.objects = [
            OSSObject(key: "a.txt", size: 1, etag: "a", lastModified: nil, storageClass: "Standard")
        ]
        second.browser.imagesOnly = false
        second.browser.replaceSelection(["a.txt"])

        #expect(first.beginOrganizingCloud(accountID: account.id, bucketName: bucket.name))
        #expect(second.isSelectedBucketOrganizing)
        #expect(!second.canPaste)
        second.requestDeleteSelection()
        #expect(second.wantsDeleteConfirmation == false)
        #expect(second.banner?.isError == true)
        first.endOrganizingCloud()
        #expect(!second.isSelectedBucketOrganizing)
    }

    @Test func skippedOrganizeItemsAreNotCountedAsCompleted() {
        #expect(
            CloudObjectOperation.completedTopLevelItemCount(
                objectKeys: ["cover.png", "notes.txt"],
                folderPrefixes: ["photos/"],
                resolvedSourceKeys: ["cover.png", "photos/a.jpg"]
            ) == 2
        )
        #expect(
            CloudObjectOperation.completedTopLevelItemCount(
                objectKeys: ["cover.png"],
                folderPrefixes: ["photos/"],
                resolvedSourceKeys: ["photos/a.jpg", "photos/b.jpg"]
            ) == 1
        )
    }

    @Test func activeTransfersBlockOrganizingTheSameBucket() async throws {
        let account = Self.account()
        let bucket = Self.bucket()
        let engine = TransferEngine()
        let services = AppServices(accounts: [account], transfers: engine)
        let model = Self.windowModel(account: account, bucket: bucket, services: services)
        let source = FileManager.default.temporaryDirectory
            .appending(path: "ossuno-organize-lock-\(UUID().uuidString).txt")
        try Data("test data".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let transport = OrganizeLockUploadTransport()
        let client = OSSClient(
            credentials: OSSCredentials(
                accessKeyId: "test",
                accessKeySecret: "secret",
                securityToken: nil
            ),
            region: "cn-hangzhou",
            endpointHost: "oss-cn-hangzhou.aliyuncs.com",
            bucket: bucket.name,
            transport: transport,
            retryPolicy: OSSRetryPolicy(maxAttempts: 1, jitter: { 0 }),
            testingVersioningStatusOverride: .disabled
        )
        engine.enqueue(
            plan: TransferEngine.UploadPlan(
                items: [
                    TransferEngine.PlannedUpload(
                        sourceURL: source,
                        fileURL: source,
                        filename: source.lastPathComponent,
                        contentType: "text/plain",
                        size: 9,
                        objectKey: "lock.txt",
                        resource: TransferResource(),
                        failure: nil
                    )
                ],
                skipped: 0
            ),
            client: client,
            account: account,
            bucket: bucket,
            settings: model.settings
        )
        try await Self.waitUntil { engine.jobs.first?.status == .running }
        #expect(!model.beginOrganizingCloud(accountID: account.id, bucketName: bucket.name))
        #expect(model.banner?.text.contains("传输") == true)
        engine.cancel(try #require(engine.jobs.first?.id))
        try await Self.waitUntil { engine.jobs.first?.isActive == false }
    }

    @Test func quickLookRefusesOversizedObjectsWithoutDownloading() async {
        let account = Self.account()
        let bucket = Self.bucket()
        let model = Self.model(account: account, bucket: bucket, transport: AccountTestTransport())
        let object = OSSObject(
            key: "huge.bin",
            size: 81 * 1024 * 1024,
            etag: "huge",
            lastModified: nil,
            storageClass: "Standard"
        )

        await model.quickLook(object)

        #expect(model.banner?.isError == true)
        #expect(model.banner?.text.contains("太大") == true)
        #expect(model.previewItem == nil)
    }

    @Test func incompleteFolderListingNeverEnqueuesDownloads() async {
        let account = Self.account()
        let bucket = Self.bucket()
        let transport = TruncatedListTransport()
        let model = Self.model(account: account, bucket: bucket, transport: transport)
        let folder = OSSFolder(prefix: "huge/")
        let dest = FileManager.default.temporaryDirectory
            .appending(path: "ossuno-download-cap-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dest) }

        await model.startDownloads(objects: [], folders: [folder], to: dest)

        #expect(model.transfers.jobs.isEmpty)
        #expect(model.banner?.text.contains("没有完整列出") == true)
        #expect(model.banner?.isError == true)
    }

    @Test func mutatingTheBucketClearsStaleSearchResults() async {
        let account = Self.account()
        let bucket = Self.bucket()
        let transport = BrowserSearchTransport()
        let model = Self.model(account: account, bucket: bucket, transport: transport)
        model.browser.searchText = "hero"
        model.searchScope = .bucket
        await model.runBucketSearch()

        #expect(model.searchController.results.map(\.key) == ["art/hero.png"])

        model.noteBucketMutated()

        #expect(model.searchController.results.isEmpty)
        #expect(model.searchController.activeQuery == nil)
    }

    @Test func inlineRenameUndoNeverFallsThroughToCloudUndo() {
        #expect(WorkspaceUndo.resolve(isRenaming: true, fieldCanUndo: true) == .field)
        #expect(WorkspaceUndo.resolve(isRenaming: true, fieldCanUndo: false) == .cancelRename)
        #expect(WorkspaceUndo.resolve(isRenaming: false, fieldCanUndo: false) == .cloud)
    }

    @Test func quitPromptsWhenOrganizingOrTransferring() {
        #expect(!AppTermination.shouldConfirm(transferring: false, organizing: false))
        #expect(AppTermination.shouldConfirm(transferring: true, organizing: false))
        #expect(AppTermination.shouldConfirm(transferring: false, organizing: true))
        #expect(AppTermination.prompt(transferring: false, organizing: true).title == "还有云端整理未完成")
    }

    @Test func existingKeysFallsBackToHeadWhenAParentListingIsTruncated() async throws {
        let account = Self.account()
        let bucket = Self.bucket()
        let transport = ConflictProbeTransport()
        let model = Self.model(account: account, bucket: bucket, transport: transport)
        let keys = (1...101).map { "folder/file-\($0).txt" }

        let found = try await model.existingKeys(among: keys, client: model.makeClient()!)

        #expect(found == ["folder/file-1.txt"])
        #expect(await transport.headCount == 101)
        #expect(await transport.listCount == 1)
    }

    @Test func existingKeysPrefersHeadForModestBatches() async throws {
        let account = Self.account()
        let bucket = Self.bucket()
        let transport = ConflictProbeTransport()
        let model = Self.model(account: account, bucket: bucket, transport: transport)
        let keys = (1...50).map { "file-\($0).txt" }

        let found = try await model.existingKeys(among: keys, client: model.makeClient()!)

        #expect(found == ["file-1.txt"])
        #expect(await transport.headCount == 50)
        #expect(await transport.listCount == 0)
    }

    @Test func uploadOverwriteApprovalIsBoundToTheExactRemoteIdentity() async throws {
        for mutation in UploadIdentityMutation.allCases {
            let source = FileManager.default.temporaryDirectory
                .appending(path: "\(UUID().uuidString)-identity.txt")
            try Data("test data".utf8).write(to: source)
            defer { try? FileManager.default.removeItem(at: source) }

            let account = Self.account()
            let bucket = Self.bucket()
            let transport = UploadIdentityDriftTransport()
            let model = Self.model(
                account: account,
                bucket: bucket,
                transport: transport,
                versioningStatus: .enabled
            )
            model.settings.transferConflictPolicy = .ask

            model.upload(urls: [source], to: "", applyTemplate: false)
            try await Self.waitUntil { model.overwritePrompt != nil }
            let approvedIdentity = try #require(
                model.overwritePrompt?.overwriteDestinations.values.first
            )
            #expect(approvedIdentity == UploadIdentityDriftTransport.initialIdentity)

            await transport.apply(mutation)
            let changedIdentity = await transport.currentIdentity
            model.confirmOverwrite()
            try await Self.waitUntil {
                model.transfers.jobs.count == 1 && model.transfers.jobs.allSatisfy { !$0.isActive }
            }

            let job = try #require(model.transfers.jobs.first)
            #expect(job.status == .failed)
            #expect(job.errorMessage?.contains("目标对象在排队或传输期间发生变化") == true)
            #expect(await transport.putCount == 0)
            #expect(await transport.currentIdentity == changedIdentity)
        }
    }

    @Test func laterUploadWaitsForTheOverwritePrompt() async throws {
        let first = FileManager.default.temporaryDirectory
            .appending(path: "\(UUID().uuidString)-conflict.txt")
        let second = FileManager.default.temporaryDirectory
            .appending(path: "\(UUID().uuidString)-fresh.txt")
        try Data("first".utf8).write(to: first)
        try Data("second".utf8).write(to: second)
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }

        let account = Self.account()
        let bucket = Self.bucket()
        let transport = QueuedUploadTransport(existingLeaf: first.lastPathComponent)
        let model = Self.model(
            account: account,
            bucket: bucket,
            transport: transport,
            versioningStatus: .enabled
        )
        model.settings.transferConflictPolicy = .ask

        model.upload(urls: [first], to: "", applyTemplate: false)
        try await Self.waitUntil { model.overwritePrompt != nil }

        model.upload(urls: [second], to: "", applyTemplate: false)
        try await Task.sleep(for: .milliseconds(80))
        #expect(model.overwritePrompt != nil)
        #expect(model.transfers.jobs.isEmpty)

        model.confirmOverwrite()
        try await Self.waitUntil {
            model.overwritePrompt == nil
                && model.transfers.jobs.count == 2
                && model.transfers.jobs.allSatisfy { !$0.isActive }
        }
        #expect(await transport.putKeys.sorted() == [first.lastPathComponent, second.lastPathComponent].sorted())
    }

    @Test func unversionedBucketKeepsOverwriteDisabledButStillAllowsSkipping() async throws {
        let source = FileManager.default.temporaryDirectory
            .appending(path: "\(UUID().uuidString)-unversioned.txt")
        try Data("test data".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }

        let account = Self.account()
        let bucket = Self.bucket()
        let transport = UploadIdentityDriftTransport()
        let model = Self.model(account: account, bucket: bucket, transport: transport)
        model.settings.transferConflictPolicy = .ask

        model.upload(urls: [source], to: "", applyTemplate: false)
        try await Self.waitUntil { model.overwritePrompt != nil }

        #expect(model.overwritePrompt?.canOverwriteSafely == false)
        #expect(model.overwritePrompt?.message.contains("请先启用版本控制") == true)
        model.confirmOverwrite()
        #expect(model.overwritePrompt != nil)
        #expect(model.transfers.jobs.isEmpty)
        #expect(await transport.putCount == 0)

        model.skipOverwriteConflicts()
        try await Self.waitUntil { model.overwritePrompt == nil }
    }

    @Test func askPolicyPausesCloudCopyBeforeReplacingAnExistingObject() async {
        let account = Self.account()
        let bucket = Self.bucket()
        let transport = CloudConflictPromptTransport()
        let model = Self.model(account: account, bucket: bucket, transport: transport)
        model.settings.transferConflictPolicy = .ask
        let payload = CloudDragPayload(
            accountID: account.id,
            bucketName: bucket.name,
            sourceRegionID: bucket.regionID,
            objectKeys: ["source.txt"],
            folderPrefixes: []
        )

        let succeeded = await model.organizeCloud(payload, to: "archive/", mode: .copy)

        #expect(!succeeded)
        #expect(model.cloudConflictPrompt?.conflictKeys == ["archive/source.txt"])
        #expect(model.cloudConflictPrompt?.destinationAccountID == account.id)
        #expect(model.cloudConflictPrompt?.destinationBucketName == bucket.name)
        #expect(model.cloudConflictPrompt?.canReplaceSafely == false)
        #expect(await transport.methods == ["HEAD"])
    }

    @Test func bucketSwitchClearsActionableRowsEvenWhenListingFails() async throws {
        let model = Self.model(account: Self.account(), bucket: Self.bucket(), transport: DeniedTransport())
        var destination = Self.bucket()
        destination.name = "other"
        model.buckets.append(destination)
        model.browser.objects = [OSSObject(key: "old.txt", size: 2, etag: "", lastModified: nil, storageClass: "")]
        model.browser.selectAllVisible()
        model.selectBucket(destination)
        #expect(model.browser.visibleKeys.isEmpty)
        try await Self.waitUntil { model.browser.errorMessage != nil }
        model.selectAllVisible()
        #expect(model.actionableSelectionKeys.isEmpty)
    }

    @Test func favoriteSurvivesUnavailableBucketList() async throws {
        let account = Self.account()
        let store = FavoriteStore(defaults: Self.defaults())
        let favorite = FavoriteLocation(accountID: account.id, bucketName: "private", prefix: "photos/", name: "Photos")
        store.add(favorite)
        let model = AppModel(kind: .settings, services: AppServices(accounts: [account], favorites: store)) { _, _ in
            throw URLError(.notConnectedToInternet)
        }
        model.selectedAccountID = account.id
        model.openFavorite(favorite)
        try await Self.waitUntil { model.banner?.isError == true }
        #expect(store.items.contains { $0.id == favorite.id })
    }

    @Test func downloadKeepBothChecksNumberedFilesOnDisk() async throws {
        let model = Self.model(account: Self.account(), bucket: Self.bucket(), transport: DeniedTransport())
        let previousPolicy = model.settings.transferConflictPolicy
        defer { model.settings.transferConflictPolicy = previousPolicy }
        model.settings.transferConflictPolicy = .keepBoth
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for leaf in ["a.png", "a 2.png"] { try Data().write(to: root.appending(path: leaf)) }
        let object = OSSObject(key: "a.png", size: 10, etag: "a", lastModified: nil, storageClass: "")
        await model.startDownloads(objects: [object], folders: [], to: root)
        #expect(model.transfers.jobs.first?.localURL?.lastPathComponent == "a 3.png")
        try await Self.waitUntil { model.transfers.jobs.first?.isFinished == true }
    }

    @Test func photoImportBindsTheDestinationBeforeLoading() throws {
        let account = Self.account()
        let bucket = Self.bucket()
        let model = Self.model(account: account, bucket: bucket, transport: DeniedTransport())
        model.browser.prefix = "original/"
        let batch = try #require(model.photoImportBatch())
        model.browser.prefix = "other/"
        model.selectedBucketName = nil
        #expect(batch.account.id == account.id)
        #expect(batch.bucket.name == bucket.name && batch.client.bucket == bucket.name)
        #expect(batch.prefix == "original/" && !batch.applyTemplate)
    }

    @Test func newerBucketSelectionWinsOverDelayedFavorite() async throws {
        let transport = DelayedBucketTransport()
        let account = Self.account()
        let model = Self.model(account: account, bucket: Self.bucket(), transport: transport)
        model.openFavorite(.init(accountID: account.id, bucketName: "slow", prefix: "photos/", name: "Photos"))
        for _ in 0..<300 where !(await transport.waiting) { try await Task.sleep(for: .milliseconds(10)) }
        try #require(await transport.waiting)
        var other = Self.bucket()
        other.name = "later"
        model.buckets.append(other)
        model.selectBucket(other)
        await transport.finishList()
        try await Self.waitUntil { !model.isLoadingBuckets }
        #expect(model.selectedBucketName == "later")
        #expect(model.browser.prefix.isEmpty)
    }

    @Test func cloudReplaceReconfirmsAddedAndChangedDestinations() async throws {
        for crossBucket in [false, true] {
            for addObject in [false, true] {
                let account = Self.account()
                let bucket = Self.bucket()
                let transport = ChangingConflictTransport()
                let model = Self.model(account: account, bucket: bucket, transport: transport, versioningStatus: .enabled)
                let payload = CloudDragPayload(
                    accountID: account.id, bucketName: crossBucket ? "source" : bucket.name,
                    sourceRegionID: bucket.regionID, objectKeys: ["src/a", "src/b"], folderPrefixes: [])
                _ = await model.organizeCloud(payload, to: "", mode: .copy, conflictPolicy: .ask)
                let initial = try #require(model.cloudConflictPrompt)
                #expect(initial.conflictKeys == ["a"])
                await transport.change(addObject: addObject)
                model.resolveCloudConflicts(.replace)
                try await Self.waitUntil { model.cloudConflictPrompt != nil }
                let prompt = try #require(model.cloudConflictPrompt)
                #expect(prompt.conflictKeys == (addObject ? ["a", "b"] : ["a"]))
                #expect(prompt.identities != initial.identities)
                #expect(model.crossBucketPreflight == nil)
                #expect(await transport.writeCount == 0)
            }
        }
    }

    @Test func uploadKeepBothFindsAvailableNumberedKey() async throws {
        for policy in [TransferConflictPolicy.ask, .keepBoth] {
            let model = Self.model(account: Self.account(), bucket: Self.bucket(),
                                   transport: NumberedUploadTransport(), versioningStatus: .enabled)
            model.settings.transferConflictPolicy = policy
            let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let source = directory.appending(path: "a.txt")
            try Data("input".utf8).write(to: source)
            model.upload(urls: [source], to: "", applyTemplate: false)
            if policy == .ask {
                try await Self.waitUntil { model.overwritePrompt != nil }
                model.keepBothOverwriteConflicts()
            }
            try await Self.waitUntil { model.transfers.jobs.first?.isFinished == true }
            #expect(model.transfers.jobs.first?.objectKey == "a 3.txt")
            #expect(model.transfers.jobs.first?.status == .completed)
        }
    }

    @Test func downloadReservesNamesAccordingToVolumeCaseSensitivity() async throws {
        let model = Self.model(account: Self.account(), bucket: Self.bucket(), transport: DeniedTransport())
        model.settings.transferConflictPolicy = .keepBoth
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let objects = ["a.jpg", "A.jpg"].map { OSSObject(key: $0, size: 4, etag: "e", lastModified: nil, storageClass: "") }
        await model.startDownloads(objects: objects, folders: [], to: root)
        let sensitive = try root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames
        let names = model.transfers.jobs.compactMap { $0.localURL?.lastPathComponent }
        #expect(names == ["a.jpg", sensitive == true ? "A.jpg" : "A 2.jpg"])
        try await Self.waitUntil { model.transfers.jobs.allSatisfy(\.isFinished) }
    }

    @Test func preflightFailureKeepsOwnedPhotoForRetry() async throws {
        let transport = RecoveringPhotoTransport()
        let model = Self.model(account: Self.account(), bucket: Self.bucket(), transport: transport)
        let file = FileManager.default.temporaryDirectory.appending(path: "photo-\(UUID()).jpg")
        try Data("test".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var batch = try #require(model.photoImportBatch())
        batch.urls = [file]
        batch.ownedTemporaryURLs = [file]
        model.finishPhotoImport(batch)
        try await Self.waitUntil { model.banner?.isError == true }
        let job = try #require(model.transfers.jobs.first)
        #expect(job.status == .failed)
        #expect(model.transfers.canRetry(job.id))
        #expect(try Data(contentsOf: file) == Data("test".utf8))
        #expect(await transport.putCount == 0)
        await transport.allowRequests()
        model.transfers.retry(job.id)
        try await Self.waitUntil { model.transfers.jobs.last?.status == .completed }
        #expect(await transport.putCount == 1)
        model.transfers.clearFinished()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func concurrentWindowsReserveDistinctNumberedUploadKeys() async throws {
        let stub = PendingNumberedUpload()
        let account = Self.account()
        let bucket = Self.bucket()
        let services = AppServices(accounts: [account], settings: AppSettings(defaults: Self.defaults()))
        let model = Self.model(
            account: account, bucket: bucket, transport: stub, versioningStatus: .enabled, services: services)
        let second = Self.model(
            account: account, bucket: bucket, transport: stub, versioningStatus: .enabled, services: services)
        model.settings.concurrentUploads = 3
        model.settings.transferConflictPolicy = .keepBoth
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for group in ["one", "two"] {
            let dir = root.appending(path: group)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appending(path: "a.txt")
            try Data(group.utf8).write(to: file)
            (group == "one" ? model : second).upload(urls: [file], to: "", applyTemplate: false)
            if group == "one" {
                for _ in 0..<300 where !(await stub.isWaiting) { try await Task.sleep(for: .milliseconds(5)) }
                try #require(await stub.isWaiting)
            }
        }
        try await Self.waitUntil { model.transfers.jobs.count == 2 && model.transfers.jobs.last?.status == .completed }
        await stub.release()
        try await Self.waitUntil { model.transfers.jobs.allSatisfy { $0.status == .completed } }
        #expect(model.transfers.jobs.map(\.objectKey) == ["a 2.txt", "a 3.txt"])
        #expect(await stub.writes == ["a 2.txt", "a 3.txt"])
    }

    @Test func retryWaitsForTheSameUploadKeyWhileOtherKeysCanProceed() async throws {
        let account = Self.account()
        let bucket = Self.bucket()
        let transport = PendingNumberedUpload()
        let model = Self.model(account: account, bucket: bucket, transport: transport, versioningStatus: .enabled)
        let client = try #require(model.makeClient())
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "same.txt")
        let other = root.appending(path: "other.txt")
        try Data("first".utf8).write(to: source)
        try Data("other".utf8).write(to: other)
        let engine = model.transfers
        let failed = await TransferEngine.planUploads(
            urls: [source], prefix: "", template: "", applyTemplate: false,
            options: .init(imagesOnly: false, convertHEIC: false, ownedTemporaryURLs: [source]))
        engine.enqueue(
            plan: failed, client: client, account: account, bucket: bucket,
            settings: model.settings, preflightFailure: "Offline")
        let failedID = try #require(engine.jobs.first?.id)
        model.settings.concurrentUploads = 3
        await engine.enqueueUploads(
            urls: [source], client: client, account: account, bucket: bucket,
            prefix: "", settings: model.settings)
        for _ in 0..<300 where !(await transport.isWaiting) { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await transport.isWaiting)
        engine.retry(failedID)
        await engine.enqueueUploads(
            urls: [other], client: client, account: account, bucket: bucket,
            prefix: "", settings: model.settings)
        try await Self.waitUntil { engine.jobs.last?.status == .completed }
        #expect(await transport.writes == ["same.txt", "other.txt"])
        await transport.release()
        try await Self.waitUntil { engine.jobs.allSatisfy(\.isFinished) }
        #expect(engine.jobs.map(\.status) == [.failed, .completed, .failed, .completed])
        engine.clearFinished()
    }

    @Test func cloudConflictWithoutExactVersionDisablesReplacement() async throws {
        let account = Self.account()
        let bucket = Self.bucket()
        let stub = PendingNumberedUpload()
        let model = Self.model(account: account, bucket: bucket, transport: stub, versioningStatus: .enabled)
        let payload = CloudDragPayload(
            accountID: account.id, bucketName: "src", sourceRegionID: bucket.regionID,
            objectKeys: ["a.txt"], folderPrefixes: [])
        _ = await model.organizeCloud(payload, to: "", mode: .copy, conflictPolicy: .ask)
        let prompt = try #require(model.cloudConflictPrompt)
        #expect(prompt.identities["a.txt"]?.versionID == nil)
        #expect(!prompt.canReplaceSafely)
        model.resolveCloudConflicts(.replace)
        #expect(model.cloudConflictPrompt?.id == prompt.id)
        #expect(model.crossBucketPreflight == nil)
    }

    @Test func uploadReplaceRequiresAnImmutableVersionEvenOnEnabledBuckets() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appending(path: "a.txt")
        try Data("new".utf8).write(to: source)
        for version in [nil, "", "null", " NULL "] as [String?] {
            let transport = PendingNumberedUpload(existingVersion: version)
            let model = Self.model(
                account: Self.account(), bucket: Self.bucket(), transport: transport,
                versioningStatus: .enabled)
            model.settings.transferConflictPolicy = .replace
            model.upload(urls: [source], to: "", applyTemplate: false)
            try await Self.waitUntil { model.overwritePrompt != nil }
            #expect(model.overwritePrompt?.canOverwriteSafely == false)
            model.confirmOverwrite()
            #expect(model.transfers.jobs.isEmpty)
            #expect(await transport.writes.isEmpty)
            model.cancelOverwrite()
        }
    }

    @Test func missingFavoriteClearsRemovedBucketAndItsSelection() async throws {
        let account = Self.account()
        var removed = Self.bucket()
        removed.name = "removed"
        let model = Self.model(account: account, bucket: removed, transport: AccountTestTransport())
        model.browser.imagesOnly = false
        let old = OSSObject(key: "old.txt", size: 1, etag: "e", lastModified: nil, storageClass: "")
        model.browser.objects = [old]
        model.browser.replaceSelection([old.key])
        model.openFavorite(
            .init(accountID: account.id, bucketName: "obsolete", prefix: "photos/", name: "old favorite"))
        try await Self.waitUntil { model.banner?.isError == true }
        #expect(model.buckets.contains { $0.name == "website" })
        #expect(model.selectedBucket == nil)
        #expect(model.selectedBucketName == nil)
        #expect(model.browser.objects.isEmpty)
        #expect(model.actionableObjects.isEmpty)
    }

    @Test func keepBothSeparatesFilesFromDirectoryAliases() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = Self.model(account: Self.account(), bucket: Self.bucket(), transport: FolderFileDownloadTransport())
        model.settings.transferConflictPolicy = .keepBoth
        let objects = ["a", "A/b"].map { OSSObject(key: $0, size: 1, etag: "e", lastModified: nil, storageClass: "") }
        await model.startDownloads(objects: objects, folders: [], to: root, preserveObjectKeyPath: true)
        try await Self.waitUntil { model.transfers.jobs.count == 2 && model.transfers.jobs.allSatisfy(\.isFinished) }
        #expect(model.transfers.jobs.allSatisfy { $0.status == .completed })
        let urls = model.transfers.jobs.compactMap(\.localURL)
        #expect(urls.map(\.lastPathComponent) == ["a", "b"])
        let sensitive = try root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames
        #expect(urls[1].deletingLastPathComponent().lastPathComponent == (sensitive == true ? "A" : "A 2"))
        for url in urls { #expect(try Data(contentsOf: url) == Data("a".utf8)) }
    }

    @Test func keepBothRenamesAWholeDirectoryBlockedByAnExistingFile() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let existing = root.appending(path: "docs")
        try Data("original".utf8).write(to: existing)
        let keys = ["docs/x", "docs/y", "docs 2/z"]
        let model = Self.model(account: Self.account(), bucket: Self.bucket(), transport: FolderFileDownloadTransport())
        model.settings.transferConflictPolicy = .keepBoth
        let objects = keys.map { OSSObject(key: $0, size: 1, etag: "e", lastModified: nil, storageClass: "") }
        await model.startDownloads(objects: objects, folders: [], to: root, preserveObjectKeyPath: true)
        try await Self.waitUntil {
            model.transfers.jobs.count == keys.count && model.transfers.jobs.allSatisfy(\.isFinished)
        }
        #expect(model.transfers.jobs.allSatisfy { $0.status == .completed })
        #expect(try Data(contentsOf: existing) == Data("original".utf8))
        for path in ["docs 3/x", "docs 3/y", "docs 2/z"] {
            #expect(try Data(contentsOf: root.appending(path: path)) == Data("a".utf8))
        }
    }

    private static func defaults() -> UserDefaults {
        let suite = "Ossuno.AppModelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private static func waitUntil(
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for AppModel state")
    }

    private static func account() -> OSSAccount {
        OSSAccount(
            id: UUID(),
            name: "Studio",
            accessKeyId: "test",
            regionID: "cn-hangzhou",
            endpointOverride: "",
            cdnDomain: "",
            defaultACL: .default,
            prefixTemplate: "",
            useTransferAccelerate: false,
            createdAt: .now
        )
    }

    private static func bucket() -> OSSBucket {
        OSSBucket(
            name: "design-assets",
            regionID: "cn-hangzhou",
            location: "oss-cn-hangzhou",
            extranetEndpoint: "oss-cn-hangzhou.aliyuncs.com",
            createdAt: nil
        )
    }

    private static func model(
        account: OSSAccount,
        bucket: OSSBucket,
        transport: any OSSHTTPTransport,
        versioningStatus: OSSBucketVersioningStatus = .disabled,
        services: AppServices? = nil
    ) -> AppModel {
        let model = AppModel(kind: .settings, services: services ?? AppServices(accounts: [account], settings: AppSettings(defaults: defaults()))) { _, _ in
            OSSClient(
                credentials: OSSCredentials(
                    accessKeyId: "test",
                    accessKeySecret: "secret",
                    securityToken: nil
                ),
                region: bucket.regionID,
                endpointHost: bucket.extranetEndpoint,
                bucket: bucket.name,
                transport: transport,
                testingVersioningStatusOverride: versioningStatus
            )
        }
        model.selectedAccountID = account.id
        model.buckets = [bucket]
        model.selectedBucketName = bucket.name
        return model
    }

    private static func windowModel(
        account: OSSAccount,
        bucket: OSSBucket,
        services: AppServices
    ) -> AppModel {
        let model = AppModel(kind: .window, services: services) { _, _ in
            OSSClient(
                credentials: OSSCredentials(
                    accessKeyId: "test",
                    accessKeySecret: "secret",
                    securityToken: nil
                ),
                region: bucket.regionID,
                endpointHost: bucket.extranetEndpoint,
                bucket: bucket.name,
                transport: AccountTestTransport(),
                testingVersioningStatusOverride: .disabled
            )
        }
        model.selectedAccountID = account.id
        model.buckets = [bucket]
        model.selectedBucketName = bucket.name
        return model
    }
}

private enum UploadIdentityMutation: CaseIterable, Sendable {
    case etag
    case versionID
    case size
}

private actor QueuedUploadTransport: OSSHTTPTransport {
    let existingLeaf: String
    private(set) var putKeys: [String] = []

    init(existingLeaf: String) {
        self.existingLeaf = existingLeaf
    }

    func send(
        _ request: URLRequest,
        body: OSSHTTPBody,
        download: Bool,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> OSSHTTPResult {
        let leaf = request.url?.path.split(separator: "/").last.map(String.init) ?? ""
        if request.httpMethod == "HEAD" {
            if leaf == existingLeaf {
                return OSSHTTPResult(
                    status: 200,
                    headers: [
                        "Content-Length": "5",
                        "ETag": "\"existing\"",
                        "x-oss-version-id": "v1"
                    ],
                    data: Data(),
                    temporaryDownloadURL: nil
                )
            }
            return OSSHTTPResult(
                status: 404,
                headers: [:],
                data: Data("<Error><Code>NoSuchKey</Code></Error>".utf8),
                temporaryDownloadURL: nil
            )
        }
        if request.httpMethod == "PUT" {
            putKeys.append(leaf)
        }
        return OSSHTTPResult(
            status: 200,
            headers: ["ETag": "\"written\"", "x-oss-version-id": "v2"],
            data: Data(),
            temporaryDownloadURL: nil
        )
    }
}

private actor UploadIdentityDriftTransport: OSSHTTPTransport {
    static let initialIdentity = OSSObjectIdentity(
        etag: "approved-etag",
        versionID: "version-1",
        size: 9
    )

    private(set) var currentIdentity = UploadIdentityDriftTransport.initialIdentity
    private(set) var putCount = 0

    func apply(_ mutation: UploadIdentityMutation) {
        switch mutation {
        case .etag:
            currentIdentity.etag = "changed-etag"
        case .versionID:
            currentIdentity.versionID = "version-2"
        case .size:
            currentIdentity.size += 1
        }
    }

    func send(
        _ request: URLRequest,
        body: OSSHTTPBody,
        download: Bool,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> OSSHTTPResult {
        if request.httpMethod == "HEAD" {
            return OSSHTTPResult(
                status: 200,
                headers: [
                    "Content-Length": String(currentIdentity.size),
                    "ETag": "\"\(currentIdentity.etag)\"",
                    "x-oss-version-id": currentIdentity.versionID ?? ""
                ],
                data: Data(),
                temporaryDownloadURL: nil
            )
        }
        if request.httpMethod == "PUT" {
            putCount += 1
        }
        return OSSHTTPResult(
            status: 200,
            headers: [:],
            data: Data(),
            temporaryDownloadURL: nil
        )
    }
}

private actor OrganizeLockUploadTransport: OSSHTTPTransport {
    func send(
        _ request: URLRequest,
        body: OSSHTTPBody,
        download: Bool,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> OSSHTTPResult {
        if request.url?.query?.contains("versioning") == true {
            return OSSHTTPResult(
                status: 200,
                headers: [:],
                data: Data("<VersioningConfiguration/>".utf8),
                temporaryDownloadURL: nil
            )
        }
        if request.httpMethod == "HEAD" {
            return OSSHTTPResult(
                status: 404,
                headers: [:],
                data: Data("<Error><Code>NoSuchKey</Code></Error>".utf8),
                temporaryDownloadURL: nil
            )
        }
        try await Task.sleep(for: .seconds(30))
        return OSSHTTPResult(
            status: 200,
            headers: [:],
            data: Data(),
            temporaryDownloadURL: nil
        )
    }
}

private struct DeniedTransport: OSSHTTPTransport {
    func send(_ request: URLRequest, body: OSSHTTPBody, download: Bool,
              onProgress: (@Sendable (Int64, Int64) -> Void)?) async throws -> OSSHTTPResult {
        OSSHTTPResult(status: 403, headers: [:], data: Data("<Error><Code>AccessDenied</Code></Error>".utf8),
                      temporaryDownloadURL: nil)
    }
}

private actor AccountTestTransport: OSSHTTPTransport {
    func send(
        _ request: URLRequest,
        body: OSSHTTPBody,
        download: Bool,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> OSSHTTPResult {
        let xml = """
        <ListAllMyBucketsResult><Buckets>
          <Bucket><Name>design-assets</Name><Location>oss-cn-hangzhou</Location></Bucket>
          <Bucket><Name>website</Name><Location>oss-cn-shanghai</Location></Bucket>
        </Buckets></ListAllMyBucketsResult>
        """
        return OSSHTTPResult(
            status: 200,
            headers: [:],
            data: Data(xml.utf8),
            temporaryDownloadURL: nil
        )
    }
}

private actor TruncatedListTransport: OSSHTTPTransport {
    func send(
        _ request: URLRequest,
        body: OSSHTTPBody,
        download: Bool,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> OSSHTTPResult {
        let xml = """
        <ListBucketResult>
          <IsTruncated>true</IsTruncated>
          <Contents>
            <Key>huge/a.txt</Key><Size>1</Size><ETag>a</ETag><StorageClass>Standard</StorageClass>
          </Contents>
        </ListBucketResult>
        """
        return OSSHTTPResult(status: 200, headers: [:], data: Data(xml.utf8), temporaryDownloadURL: nil)
    }
}

private actor ConflictProbeTransport: OSSHTTPTransport {
    private(set) var headCount = 0
    private(set) var listCount = 0

    func send(
        _ request: URLRequest,
        body: OSSHTTPBody,
        download: Bool,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> OSSHTTPResult {
        if request.httpMethod == "GET" {
            listCount += 1
            let xml = """
            <ListBucketResult>
              <IsTruncated>true</IsTruncated>
              <Contents>
                <Key>file-1.txt</Key><Size>1</Size><ETag>a</ETag><StorageClass>Standard</StorageClass>
              </Contents>
            </ListBucketResult>
            """
            return OSSHTTPResult(status: 200, headers: [:], data: Data(xml.utf8), temporaryDownloadURL: nil)
        }
        headCount += 1
        if request.url?.path.hasSuffix("/file-1.txt") == true {
            return OSSHTTPResult(status: 200, headers: [:], data: Data(), temporaryDownloadURL: nil)
        }
        return OSSHTTPResult(
            status: 404,
            headers: [:],
            data: Data("<Error><Code>NoSuchKey</Code><Message>missing</Message></Error>".utf8),
            temporaryDownloadURL: nil
        )
    }
}

private actor CloudConflictPromptTransport: OSSHTTPTransport {
    private(set) var methods: [String] = []

    func send(
        _ request: URLRequest,
        body: OSSHTTPBody,
        download: Bool,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> OSSHTTPResult {
        methods.append(request.httpMethod ?? "")
        return OSSHTTPResult(
            status: 200,
            headers: ["Content-Length": "1", "ETag": "existing"],
            data: Data(),
            temporaryDownloadURL: nil
        )
    }
}

private actor RecordingDeleteTransport: OSSHTTPTransport {
    private(set) var deletedKeys: [String] = []

    func send(
        _ request: URLRequest,
        body: OSSHTTPBody,
        download: Bool,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> OSSHTTPResult {
        if request.httpMethod == "DELETE" {
            let path = request.url?.path ?? ""
            deletedKeys.append(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
            return OSSHTTPResult(
                status: 204,
                headers: [:],
                data: Data(),
                temporaryDownloadURL: nil
            )
        }
        let xml = """
        <ListBucketResult>
          <IsTruncated>false</IsTruncated>
          <Contents>
            <Key>art/database.dump</Key><Size>84</Size><ETag>dump</ETag><StorageClass>Standard</StorageClass>
          </Contents>
        </ListBucketResult>
        """
        return OSSHTTPResult(
            status: 200,
            headers: [:],
            data: Data(xml.utf8),
            temporaryDownloadURL: nil
        )
    }
}

private actor SearchThenEmptyFolderTransport: OSSHTTPTransport {
    func send(
        _ request: URLRequest,
        body: OSSHTTPBody,
        download: Bool,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> OSSHTTPResult {
        let xml: String
        if request.url?.query?.contains("delimiter") == true {
            xml = """
            <ListBucketResult>
              <IsTruncated>false</IsTruncated>
            </ListBucketResult>
            """
        } else {
            xml = """
            <ListBucketResult>
              <IsTruncated>false</IsTruncated>
              <Contents>
                <Key>art/database.dump</Key><Size>84</Size><ETag>dump</ETag><StorageClass>Standard</StorageClass>
              </Contents>
            </ListBucketResult>
            """
        }
        return OSSHTTPResult(
            status: 200,
            headers: [:],
            data: Data(xml.utf8),
            temporaryDownloadURL: nil
        )
    }
}

private actor BrowserSearchTransport: OSSHTTPTransport {
    func send(
        _ request: URLRequest,
        body: OSSHTTPBody,
        download: Bool,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> OSSHTTPResult {
        let xml = """
        <ListBucketResult>
          <IsTruncated>false</IsTruncated>
          <Contents>
            <Key>art/hero.png</Key><Size>42</Size><ETag>hero</ETag><StorageClass>Standard</StorageClass>
          </Contents>
          <Contents>
            <Key>notes/readme.txt</Key><Size>12</Size><ETag>readme</ETag><StorageClass>Standard</StorageClass>
          </Contents>
          <Contents>
            <Key>art/database.dump</Key><Size>84</Size><ETag>dump</ETag><StorageClass>Standard</StorageClass>
          </Contents>
        </ListBucketResult>
        """
        return OSSHTTPResult(
            status: 200,
            headers: [:],
            data: Data(xml.utf8),
            temporaryDownloadURL: nil
        )
    }
}

private actor DelayedBucketTransport: OSSHTTPTransport {
    private var continuation: CheckedContinuation<Void, Never>?
    var waiting: Bool { continuation != nil }
    func finishList() { continuation?.resume(); continuation = nil }

    func send(_ request: URLRequest, body: OSSHTTPBody, download: Bool,
              onProgress: (@Sendable (Int64, Int64) -> Void)?) async throws -> OSSHTTPResult {
        var xml = "<ListBucketResult/>"
        if request.url?.host == "oss-cn-hangzhou.aliyuncs.com" {
            await withCheckedContinuation { continuation = $0 }
            let buckets = ["later", "slow"].map { "<Bucket><Name>\($0)</Name></Bucket>" }.joined()
            xml = "<ListAllMyBucketsResult><Buckets>\(buckets)</Buckets></ListAllMyBucketsResult>"
        }
        return .init(status: 200, headers: [:], data: Data(xml.utf8), temporaryDownloadURL: nil)
    }
}

private actor ChangingConflictTransport: OSSHTTPTransport {
    var writeCount = 0
    private var added = false
    private var version = "v1"
    func change(addObject: Bool) {
        if addObject { added = true } else { version = "v2" }
    }

    func send(_ request: URLRequest, body: OSSHTTPBody, download: Bool,
              onProgress: (@Sendable (Int64, Int64) -> Void)?) async throws -> OSSHTTPResult {
        if request.httpMethod != "HEAD" { writeCount += 1 }
        let missing = request.url?.path == "/b" && !added
        return .init(status: missing ? 404 : 200, headers: ["Content-Length": "4", "ETag": "tag", "x-oss-version-id": version],
                     data: Data(), temporaryDownloadURL: nil)
    }
}

private struct NumberedUploadTransport: OSSHTTPTransport {
    func send(_ request: URLRequest, body: OSSHTTPBody, download: Bool,
              onProgress: (@Sendable (Int64, Int64) -> Void)?) async throws -> OSSHTTPResult {
        let missing = request.httpMethod == "HEAD" && request.url?.lastPathComponent == "a 3.txt"
        return .init(status: missing ? 404 : 200, headers: ["Content-Length": "4", "ETag": "tag", "x-oss-version-id": "v1"],
                     data: Data(), temporaryDownloadURL: nil)
    }
}

private actor PendingNumberedUpload: OSSHTTPTransport {
    private let existingVersion: String?
    init(existingVersion: String? = nil) { self.existingVersion = existingVersion }

    var writes: [String] = []
    private var published = Set<String>()
    var continuation: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { continuation != nil }
    func release() { continuation?.resume(); continuation = nil }
    func send(
        _ request: URLRequest, body: OSSHTTPBody, download: Bool,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> OSSHTTPResult {
        let key = request.url?.lastPathComponent ?? ""
        if request.httpMethod == "PUT" {
            writes.append(key)
            let version = writes.count
            if version == 1 { await withCheckedContinuation { continuation = $0 } }
            published.insert(key)
            return .init(
                status: 200, headers: ["x-oss-version-id": "write-\(version)"], data: Data(), temporaryDownloadURL: nil)
        }
        if request.httpMethod == "HEAD" {
            var headers = ["Content-Length": "3", "ETag": "original"]
            headers["x-oss-version-id"] = existingVersion
            return .init(
                status: key == "a.txt" || published.contains(key) ? 200 : 404, headers: headers,
                data: Data(), temporaryDownloadURL: nil)
        }
        return .init(status: 200, headers: [:], data: Data("<ListBucketResult/>".utf8), temporaryDownloadURL: nil)
    }
}

private struct FolderFileDownloadTransport: OSSHTTPTransport {
    func send(_ request: URLRequest, body: OSSHTTPBody, download: Bool, onProgress: (@Sendable (Int64, Int64) -> Void)?)
        async throws -> OSSHTTPResult
    {
        if request.httpMethod == "HEAD" {
            return .init(
                status: 200, headers: ["Content-Length": "1", "ETag": "e"], data: Data(), temporaryDownloadURL: nil)
        }
        return .init(
            status: 206, headers: ["Content-Range": "bytes 0-0/1", "ETag": "e"], data: Data("a".utf8),
            temporaryDownloadURL: nil)
    }
}

private actor RecoveringPhotoTransport: OSSHTTPTransport {
    private var available = false
    private(set) var putCount = 0

    func allowRequests() { available = true }

    func send(
        _ request: URLRequest, body: OSSHTTPBody, download: Bool,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> OSSHTTPResult {
        if request.httpMethod == "PUT" { putCount += 1 }
        let status = available ? (request.httpMethod == "HEAD" ? 404 : 200) : 403
        return OSSHTTPResult(status: status, headers: [:], data: Data(), temporaryDownloadURL: nil)
    }
}
