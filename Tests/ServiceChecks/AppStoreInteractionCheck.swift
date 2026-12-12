import AppKit
import HostShelfCore

/// Uses temporary configuration, metadata and an injected terminal executor only.
@main
struct AppStoreInteractionCheck {
    @MainActor
    static func main() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".tmp/app-interactions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent("config")
        let systemConfig = root.appendingPathComponent("ssh_config")
        let metadata = root.appendingPathComponent("metadata.json")
        try "Host alpha beta gamma delta user@host SSH://host\n HostName fixture.example.invalid\n".write(to: config, atomically: true, encoding: .utf8)
        try "Host *\n  SendEnv LANG LC_*\n".write(to: systemConfig, atomically: true, encoding: .utf8)
        setenv("HOSTSHELF_CONFIG_ROOTS", "\(config.path):\(systemConfig.path)", 1)
        setenv("HOSTSHELF_METADATA_PATH", metadata.path, 1)
        var document = MetadataDocument(groups: ["empty", "used", "archived", "draft"])
        document.annotations["alpha"] = HostAnnotation(group: "used", note: "original", lastLaunchedAt: Date(timeIntervalSince1970: 100))
        document.annotations["beta"] = HostAnnotation(lastLaunchedAt: Date(timeIntervalSince1970: 200))
        document.annotations["gamma"] = HostAnnotation(lastLaunchedAt: Date(timeIntervalSince1970: 200))
        document.annotations["no-longer-indexed"] = HostAnnotation(group: "archived", note: "retained")
        try HostMetadataStore(fileURL: metadata).save(document)
        let calls = Calls()
        let suite = "HostShelf.StoreCheck.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let launcher = TerminalLauncher(execute: { alias, _ in
            calls.record(alias)
            Thread.sleep(forTimeInterval: 0.25)
            if alias == "gamma" { throw TerminalLaunchError.automationDenied(.terminal) }
            if alias == "delta" { throw TerminalLaunchError.failed(.terminal) }
        }, availability: { _ in .available })
        let store = AppStore(preferences: preferences, launcher: launcher)
        store.refresh()
        try await wait { store.hasScanned && !store.isRefreshing }
        try require(
            store.snapshot.sources == [config.path, systemConfig.path].sorted()
                && store.hostSources == [config.path]
                && store.hostCount(forSource: config.path) == 6
                && store.hostCount(forSource: systemConfig.path) == 0
                && store.snapshot.sourceIdentities[systemConfig.path] != nil,
            "sidebar hostSources excludes zero-host sources while snapshot retains all scanned sources"
        )

        try require(store.recentHosts.map(\.alias) == ["beta", "gamma", "alpha"], "recent date order and deterministic ties")
        store.sidebarSelection = .recent
        store.searchText = "gamma"
        try require(store.visibleHosts.map(\.alias) == ["gamma"], "search within recent filter")
        store.searchText = ""
        try require(store.canDeleteGroup("empty") && store.deleteEmptyGroup("empty"), "delete empty explicit group")
        try require(!store.groups.contains("empty"), "deleted empty group must stay absent")
        try require(!store.deleteEmptyGroup("used") && !store.deleteEmptyGroup("archived"), "indexed and hidden annotations protect groups")

        let initialData = try Data(contentsOf: metadata)
        for index in 0..<100 { store.stageAnnotation(alias: "beta", group: "draft", note: "draft \(index)") }
        try require(try Data(contentsOf: metadata) == initialData, "typing burst must not write synchronously")
        try require(store.pendingAnnotationAliases.contains("beta") && !store.canDeleteGroup("draft"), "pending draft and group protection")
        try await wait { store.pendingAnnotationAliases.isEmpty }
        try require(store.annotation(for: "beta").note == "draft 99" && store.unsavedAnnotations.isEmpty, "debounced latest draft saved")
        let savedFile = try fileIdentity(metadata)
        try await Task.sleep(for: .milliseconds(500))
        try require(try fileIdentity(metadata) == savedFile, "no redundant timer writes")
        store.stageAnnotation(alias: "beta", group: "draft", note: "flush now")
        store.toggleFavorite("beta")
        try require(store.flushAnnotation(alias: "beta") && store.annotation(for: "beta").isFavorite, "flush preserves concurrent favorite change")
        store.sidebarSelection = .all
        store.hostOrder = .favorites
        try require(store.visibleHosts.first?.alias == "beta" && store.visibleHosts.count == 6, "favorite priority keeps other hosts")
        store.hostOrder = .recent
        try require(store.visibleHosts.prefix(3).map(\.alias) == ["beta", "gamma", "alpha"] && store.visibleHosts.count == 6,
                    "recent priority keeps unlaunched hosts and breaks ties by alias")
        store.selectedHostAlias = "beta"
        store.moveSelection(by: -1)
        try require(store.selectedHostAlias == "beta", "up arrow stops at first match")
        store.moveSelection(by: 1)
        try require(store.selectedHostAlias == "gamma", "down arrow respects sorted results")
        store.hostOrder = .alias
        store.sidebarSelection = .recent
        let flushedFile = try fileIdentity(metadata)
        try await Task.sleep(for: .milliseconds(500))
        try require(try fileIdentity(metadata) == flushedFile, "flushing cancels pending timer")
        store.stageAnnotation(alias: "alpha", group: "used", note: "close flush")
        store.mainWindowAppeared()
        store.mainWindowDisappeared()
        try require(store.annotation(for: "alpha").note == "close flush", "window disappearance flushes pending note")
        store.stageAnnotation(alias: "alpha", group: "used", note: "quit flush")
        try require(store.flushAllAnnotations() && store.annotation(for: "alpha").note == "quit flush", "termination flushes pending notes")
        print("PASS: recent filtering, deterministic ordering and empty-group protection include hidden and pending records")
        print("PASS: input bursts stay in memory, debounce saves the latest draft, flush cancels timers and preserves favorites")

        try await verifyFuzzyAndExternalActions(root: root, config: config)
        try await verifyTagsProtectionAndTunnel(root: root, config: config)

        guard let alpha = store.snapshot.hosts.first(where: { $0.alias == "alpha" }),
              let beta = store.snapshot.hosts.first(where: { $0.alias == "beta" }),
              let gamma = store.snapshot.hosts.first(where: { $0.alias == "gamma" }) else { throw Failure.check("fixture hosts") }
        store.mainWindowAppeared()
        store.connect(alpha)
        store.connect(beta)
        try require(store.isConnecting && store.statusMessage != nil, "immediate busy feedback")
        try await Task.sleep(for: .milliseconds(40))
        try require(store.isConnecting, "main actor remains responsive during blocked executor")
        try await wait { !store.isConnecting }
        try require(calls.aliases == ["alpha"] && store.errorNotice == nil, "duplicate submission ignored and success has no alert")
        try require(store.recentHosts.first?.alias == "alpha" && store.statusMessage?.contains("已交给") == true, "handoff updates recent and lightweight feedback")
        try require(store.feedback == .handedOff("alpha", .terminal), "inline confirmation identifies the original host and terminal")
        store.mainWindowDisappeared()
        store.mainWindowAppeared()
        try require(store.statusMessage == nil && store.feedback == nil && store.errorNotice == nil, "success does not reappear on window reopen")
        store.mainWindowDisappeared()
        store.connect(beta)
        try await wait { !store.isConnecting }
        try require(store.statusMessage == nil && store.errorNotice == nil, "no-window success leaves no stale feedback")
        let beforeFailure = store.annotation(for: "gamma").lastLaunchedAt
        store.connect(gamma)
        try await wait { !store.isConnecting }
        try require(store.errorNotice?.message.contains("自动化") == true && store.errorNotice?.offersAutomationSettings == true
                    && store.errorNotice?.copyAlias == "gamma" && store.annotation(for: "gamma").lastLaunchedAt == beforeFailure,
                    "denied automation offers settings and a safe copy action without recording success")
        store.mainWindowAppeared()
        try require(store.errorNotice != nil, "opening window must not swallow a real failure")
        let beforeUnindexed = calls.aliases.count
        store.connect(HostEntry(alias: "not-indexed"))
        try require(!store.isConnecting && calls.aliases.count == beforeUnindexed, "unindexed hosts rejected")
        print("PASS: slow handoff leaves the main actor responsive, ignores duplicates and separates success from recoverable errors")

        guard let delta = store.host(for: "delta") else { throw Failure.check("ordinary failure fixture") }
        store.connect(delta)
        try await wait { !store.isConnecting }
        try require(store.errorNotice?.copyAlias == "delta" && store.errorNotice?.offersAutomationSettings == false,
                    "ordinary failure offers only the safe copy action")
        let callsBeforeValidation = calls.aliases
        for alias in ["user@host", "SSH://host"] {
            guard let host = store.host(for: alias) else { throw Failure.check("ambiguous declaration must remain indexed") }
            store.connect(host)
            try require(!store.isConnecting && store.errorNotice?.message.contains("SSH URI") == true
                        && store.errorNotice?.copyAlias == nil, "ambiguous alias must not be handed to the launcher")
            store.errorNotice = nil
            store.copyCommand(host)
            try require(store.errorNotice?.message.contains("SSH URI") == true && store.errorNotice?.copyAlias == nil,
                        "ambiguous alias must fail copy validation before touching the pasteboard")
        }
        try require(calls.aliases == callsBeforeValidation, "alias validation cannot invoke the executor")
        print("PASS: recovery actions distinguish automation denial, ordinary failure and ambiguous aliases")

        let external = HostMetadataStore(fileURL: metadata)
        var externalDocument = try external.load()
        externalDocument.annotations["gamma"]?.note = "external edit"
        try external.save(externalDocument)
        store.stageAnnotation(alias: "alpha", group: "used", note: "local draft")
        try require(!store.flushAnnotation(alias: "alpha") && !store.metadataWritable
                    && store.metadataError?.contains("已变化") == true, "valid external changes must block a stale save")
        try require(try external.load() == externalDocument, "conflict cannot change the disk document")
        store.reloadMetadata()
        try require(store.metadataWritable && store.metadataError == nil && store.annotation(for: "gamma").note == "external edit"
                    && store.unsavedAnnotations["alpha"]?.note == "local draft", "reload keeps both the external edit and local draft")
        try require(store.flushAnnotation(alias: "alpha"), "draft can be saved after explicit reload")
        let recovered = try external.load()
        try require(recovered.annotations["alpha"]?.note == "local draft" && recovered.annotations["gamma"]?.note == "external edit",
                    "saving the draft after recovery must preserve the external edit")
        print("PASS: external metadata conflict preserves the disk document and allows draft recovery after explicit reload")

        let damaged = Data("{not valid JSON".utf8)
        try damaged.write(to: metadata, options: .atomic)
        store.stageAnnotation(alias: "alpha", group: "used", note: "must survive failure")
        try require(!store.flushAllAnnotations(), "failed flush must be reported")
        try require(store.unsavedAnnotations["alpha"]?.note == "must survive failure"
                    && !store.pendingAnnotationAliases.contains("alpha") && store.metadataError != nil,
                    "save failure retains draft and persistent error")
        store.mainWindowDisappeared()
        try require(try Data(contentsOf: metadata) == damaged, "damaged file must not be overwritten")
        try require(!store.flushAllAnnotations(), "termination must not report unsaved drafts as saved")
        print("PASS: window/termination flushes persist pending drafts; damaged metadata blocks writes and retains unsaved content")
        print("NOTE: no terminal script, Apple Event, real SSH configuration, clipboard or server was used")
    }

    @MainActor
    private static func verifyFuzzyAndExternalActions(root: URL, config: URL) async throws {
        let actionMetadata = root.appendingPathComponent("action-metadata.json")
        var doc = MetadataDocument()
        doc.annotations["beta"] = HostAnnotation(isFavorite: true)
        doc.annotations["delta"] = HostAnnotation(lastLaunchedAt: Date())
        try HostMetadataStore(fileURL: actionMetadata).save(doc)

        setenv("HOSTSHELF_CONFIG_ROOTS", config.path, 1)
        setenv("HOSTSHELF_METADATA_PATH", actionMetadata.path, 1)
        let suite = "HostShelf.ExternalActions.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }

        let terminalRecorder = Calls()
        let launcher = TerminalLauncher(
            execute: { alias, target in terminalRecorder.record("\(alias):\(target.rawValue)") },
            availability: { target in target == .ghostty ? .notInstalled : .available }
        )

        var openedURLs: [(URL, URL?)] = []
        let externalLauncher = ExternalActionLauncher(
            applicationURLProvider: { editor in
                switch editor {
                case .vscode: return URL(fileURLWithPath: "/Applications/Visual Studio Code.app")
                case .cursor: return URL(fileURLWithPath: "/Applications/Cursor.app")
                case .zed: return nil
                case .systemDefault: return nil
                }
            },
            openURL: { url, appURL in
                openedURLs.append((url, appURL))
                return true
            }
        )

        let actionStore = AppStore(preferences: preferences, launcher: launcher, externalLauncher: externalLauncher)
        actionStore.refresh()
        try await wait { actionStore.hasScanned && !actionStore.isRefreshing }

        actionStore.searchText = "alha"
        try require(actionStore.visibleHosts.map(\.alias) == ["alpha"], "fuzzy search should match alpha")
        actionStore.searchText = ""

        let emptyRanked = actionStore.quickLauncherHosts(for: "")
        try require(emptyRanked.prefix(2).map(\.alias) == ["delta", "beta"], "empty quick launcher ranks recent then favorite")
        try require(actionStore.quickLauncherHosts(for: "gma").first?.alias == "gamma", "quick launcher fuzzy subsequence query")

        let alpha = actionStore.host(for: "alpha")!
        actionStore.connect(alpha, target: .iterm2)
        try await wait { !actionStore.isConnecting }
        try require(terminalRecorder.aliases.last == "alpha:iterm2"
                    && actionStore.preferredTerminal == .terminal,
                    "one-off terminal override must not overwrite preferredTerminal")

        actionStore.preferredEditor = .vscode
        actionStore.openHostConfigInEditor(alpha)
        try require(openedURLs.last?.0.absoluteString == "vscode://file\(config.path):1"
                    && openedURLs.last?.1?.lastPathComponent == "Visual Studio Code.app",
                    "editor file jump uses configured editor URL and bundle target")

        actionStore.openRemoteSSH(alpha, editor: .cursor)
        try require(openedURLs.last?.0.absoluteString == "cursor://vscode-remote/ssh-remote+alpha/"
                    && openedURLs.last?.1?.lastPathComponent == "Cursor.app",
                    "remote SSH opens targeted editor URL")

        let countBeforeError = openedURLs.count
        actionStore.openRemoteSSH(alpha, editor: .zed)
        try require(openedURLs.count == countBeforeError && actionStore.errorNotice?.message.contains("Zed") == true,
                    "unavailable editor must report error without opening URL")

        actionStore.errorNotice = nil
        actionStore.openRemoteSSH(actionStore.host(for: "user@host")!, editor: .vscode)
        try require(openedURLs.count == countBeforeError && actionStore.errorNotice?.message.contains("SSH URI") == true,
                    "ambiguous alias must fail Remote-SSH validation")
        print("PASS: fuzzy search, quick launcher ranking, one-off terminal override, editor file jump and Remote-SSH validations")
    }

    @MainActor
    private static func verifyTagsProtectionAndTunnel(root: URL, config: URL) async throws {
        let guardMetadata = root.appendingPathComponent("guard-metadata.json")
        var doc = MetadataDocument(groups: ["prod"])
        doc.annotations["beta"] = HostAnnotation(group: "prod")
        try HostMetadataStore(fileURL: guardMetadata).save(doc)

        setenv("HOSTSHELF_CONFIG_ROOTS", config.path, 1)
        setenv("HOSTSHELF_METADATA_PATH", guardMetadata.path, 1)
        let suite = "HostShelf.TopologyGuard.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }

        let modeCalls = Calls()
        let launcher = TerminalLauncher(
            executeWithMode: { alias, target, mode in
                modeCalls.record("\(alias):\(target.rawValue):\(mode.rawValue)")
            },
            availability: { _ in .available }
        )
        let store = AppStore(preferences: preferences, launcher: launcher)
        var confirmationTriggered = 0
        store.onConfirmationRequired = { confirmationTriggered += 1 }
        store.refresh()
        try await wait { store.hasScanned && !store.isRefreshing }

        // Multi-tag staging, filtering, and fallback when removed.
        store.stageAnnotation(alias: "alpha", group: "", note: "tagged", tags: ["prod", "hk"])
        try require(store.flushAnnotation(alias: "alpha"), "tag annotation should flush")
        try require(store.allTags == ["hk", "prod"], "allTags reflects saved normalized tags")
        store.sidebarSelection = .tag("hk")
        try require(store.visibleHosts.map(\.alias) == ["alpha"], "tag filter shows matching host")

        store.stageAnnotation(alias: "alpha", group: "", note: "tagged", tags: ["prod"])
        try require(store.flushAnnotation(alias: "alpha"), "tag removal flushes")
        try require(store.allTags == ["prod"] && store.sidebarSelection == .all,
                    "removing selected tag falls back to all hosts")

        // Host-level confirmation guardrail.
        let alpha = store.host(for: "alpha")!
        store.setRequiresConfirmation(true, for: "alpha")
        try require(store.requiresConnectionConfirmation(for: "alpha"), "host confirmation active")
        store.connect(alpha)
        try require(store.pendingConfirmation?.host.alias == "alpha"
                    && confirmationTriggered == 1
                    && modeCalls.aliases.isEmpty,
                    "protected host must block direct launch and raise pending confirmation")
        store.cancelPendingConnection()
        try require(store.pendingConfirmation == nil && modeCalls.aliases.isEmpty,
                    "cancelling confirmation must not invoke launcher")

        store.connect(alpha)
        store.confirmPendingConnection()
        try await wait { !store.isConnecting }
        try require(modeCalls.aliases == ["alpha:terminal:interactive"]
                    && store.annotation(for: "alpha").lastLaunchedAt != nil,
                    "confirming launches host once and records timestamp")

        // Group-level confirmation guardrail.
        let beta = store.host(for: "beta")!
        store.toggleGroupProtection("prod")
        try require(store.isGroupProtected("prod") && store.requiresConnectionConfirmation(for: "beta"),
                    "group protection marks group members")
        store.connect(beta)
        try require(store.pendingConfirmation?.reason.contains("prod") == true,
                    "group confirmation reason cites protected group")
        store.cancelPendingConnection()

        // Tunnel-only mode (-N) respects confirmation guardrails cleanly.
        let gamma = store.host(for: "gamma")!
        store.connectTunnel(gamma)
        try await wait { !store.isConnecting }
        try require(modeCalls.aliases.last == "gamma:terminal:tunnelOnly",
                    "unprotected host opens tunnelOnly directly")

        store.connectTunnel(alpha)
        try require(store.pendingConfirmation?.mode == .tunnelOnly,
                    "protected host guards tunnelOnly launches too")
        store.confirmPendingConnection()
        try await wait { !store.isConnecting }
        try require(modeCalls.aliases.last == "alpha:terminal:tunnelOnly",
                    "confirming tunnel launch executes tunnelOnly mode")
        print("PASS: multi-tag filtering, host/group confirmation guardrails and ssh -N tunnel mode completed cleanly")
    }

    @MainActor
    private static func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure.check("async state timeout")
    }

    private static func fileIdentity(_ url: URL) throws -> UInt64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
    }

    private static func require(_ condition: @autoclosure () throws -> Bool, _ name: String) throws {
        guard try condition() else { throw Failure.check(name) }
    }

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []
        var aliases: [String] { lock.lock(); defer { lock.unlock() }; return values }
        func record(_ alias: String) { lock.lock(); defer { lock.unlock() }; values.append(alias) }
    }

    enum Failure: Error { case check(String) }
}
