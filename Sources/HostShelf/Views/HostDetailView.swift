import HostShelfCore
import SwiftUI

struct HostDetailView: View {
    @Bindable var store: AppStore
    let host: HostEntry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showDeclarations = false
    @State private var appeared = false
    @State private var excerpts: [SourceExcerpt] = []
    @State private var loadedScan: Date?
    @State private var isLoadingExcerpts = false
    @State private var activeExcerptLoad: ActiveExcerptLoad?
    @State private var expandedSources: Set<String> = []
    @State private var highlightedSource: SourceLocation?
    @State private var scrollRequest: SourceScrollRequest?

    private var annotation: HostAnnotation { store.annotation(for: host.alias) }
    private var hasConditions: Bool { host.isConditional || host.declarations.contains(where: \.isConditional) }
    private var sourcePaths: [String] {
        Set(host.locations.map(\.filePath) + host.declarations.map { $0.location.filePath }).sorted()
    }
    private var preferredLinesByPath: [String: Int] {
        var lines: [String: Int] = [:]
        for location in host.locations where lines[location.filePath] == nil {
            lines[location.filePath] = location.line
        }
        for declaration in host.declarations where lines[declaration.location.filePath] == nil {
            lines[declaration.location.filePath] = declaration.location.line
        }
        return lines
    }
    private var displayedExcerpts: [SourceExcerpt] {
        loadedScan == store.snapshot.scannedAt ? excerpts : []
    }

    var body: some View {
        let loadKey = ExcerptLoadKey(alias: host.alias, scannedAt: store.snapshot.scannedAt, needsLoad: !expandedSources.isEmpty)
        GeometryReader { geometry in
            let contentWidth = max(0, geometry.size.width - 64)
            let isCompactLabels = contentWidth < 340 || annotation.group.count > 24
            let isWideOverview = contentWidth >= 442

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: HostShelfSpacing.s16) {
                        header(isCompactLabels: isCompactLabels, width: contentWidth)
                        Divider()
                        overview(isWide: isWideOverview) {
                            showDeclarations = true
                            DispatchQueue.main.async { proxy.scrollTo("declarations", anchor: .top) }
                        }
                        Divider()
                        HostMetadataSection(store: store, alias: host.alias)
                        Divider()
                        HostTopologySection(store: store, host: host, width: contentWidth)
                        InspectorDisclosure(title: "全部声明", symbol: "list.bullet.rectangle",
                                            summary: "\(host.declarations.count) 条声明", expanded: $showDeclarations)
                            .accessibilityIdentifier("toggleDeclarations")
                            .id("declarations")
                        if showDeclarations {
                            HostDeclarationsSection(store: store, host: host) { location in
                                scrollRequest?.invalidate()
                                expandedSources.insert(location.filePath)
                                highlightedSource = location
                                scrollRequest = SourceScrollRequest(location: location)
                            }
                        }
                        Divider()
                        let paths = sourcePaths
                        InspectorDisclosure(
                            title: "来源片段", symbol: "chevron.left.forwardslash.chevron.right",
                            summary: paths.count == 1 ? URL(fileURLWithPath: paths[0]).lastPathComponent : "\(paths.count) 个来源",
                            expanded: Binding(get: { !expandedSources.isEmpty }, set: { expand in
                                expandedSources = expand ? Set(paths) : []
                            })
                        )
                        .accessibilityIdentifier("toggleSources")
                        .disabled(paths.isEmpty)
                        if !expandedSources.isEmpty {
                            HostSourceExcerptsSection(
                                store: store,
                                sourcePaths: paths,
                                preferredLines: preferredLinesByPath,
                                excerpts: displayedExcerpts,
                                isLoadingExcerpts: isLoadingExcerpts,
                                expandedSources: $expandedSources,
                                highlightedSource: highlightedSource,
                                scrollRequest: scrollRequest
                            )
                        }
                    }
                    .padding(.horizontal, HostShelfSpacing.s24).padding(.vertical, HostShelfSpacing.s20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(appeared || reduceMotion ? 1 : 0.65)
                    .animation(reduceMotion ? nil : HostMotion.feedback, value: appeared)
                    .onAppear { appeared = true }
                }
            }
        }
        .onChange(of: store.snapshot.scannedAt) { _, _ in
            expandedSources.formIntersection(sourcePaths)
            highlightedSource = nil
            scrollRequest?.invalidate()
            scrollRequest = nil
            if activeExcerptLoad?.scannedAt != store.snapshot.scannedAt {
                activeExcerptLoad = nil
                isLoadingExcerpts = false
            }
            if expandedSources.isEmpty {
                excerpts = []
                loadedScan = nil
            }
        }
        .onDisappear {
            scrollRequest?.invalidate()
            scrollRequest = nil
            activeExcerptLoad = nil
        }
        .task(id: loadKey) {
            let targetScan = loadKey.scannedAt
            guard !Task.isCancelled, loadKey.needsLoad, !expandedSources.isEmpty,
                  store.snapshot.scannedAt == targetScan, loadedScan != targetScan else { return }
            let load = ActiveExcerptLoad(id: UUID(), scannedAt: targetScan)
            activeExcerptLoad = load
            isLoadingExcerpts = true
            let result = await store.loadExcerpts(for: host)
            #if DEBUG
            defer { store.excerptLoadDidFinish?(result) }
            #endif
            guard !Task.isCancelled, activeExcerptLoad == load, store.snapshot.scannedAt == targetScan else {
                if activeExcerptLoad == load {
                    isLoadingExcerpts = false
                    activeExcerptLoad = nil
                }
                return
            }
            excerpts = result
            loadedScan = targetScan
            isLoadingExcerpts = false
            activeExcerptLoad = nil
        }
        .textSelection(.enabled)
    }

    private func header(isCompactLabels: Bool, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: HostShelfSpacing.s16) {
            HStack(alignment: .top, spacing: HostShelfSpacing.s12) {
                VStack(alignment: .leading, spacing: HostShelfSpacing.s6) {
                    Text(host.alias)
                        .font(.system(.title, design: .monospaced).weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("selectedHostAlias")
                    if isCompactLabels {
                        VStack(alignment: .leading, spacing: HostShelfSpacing.s6) { identityLabels }
                    } else {
                        HStack(spacing: HostShelfSpacing.s8) { identityLabels }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                Button { store.toggleFavorite(host.alias) } label: {
                    Image(systemName: annotation.isFavorite ? "star.fill" : "star")
                        .font(.title3)
                        .foregroundStyle(annotation.isFavorite ? Color.yellow : Color.secondary)
                        .contentTransition(.opacity)
                        .animation(reduceMotion ? nil : HostMotion.feedback, value: annotation.isFavorite)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(annotation.isFavorite ? "取消收藏" : "收藏主机")
                .help(annotation.isFavorite ? "取消收藏" : "收藏主机")
                .disabled(!store.metadataWritable)
            }
            Group {
                if width < 260 {
                    VStack(alignment: .leading, spacing: HostShelfSpacing.s8) {
                        connectButton(showShortcut: false)
                        HStack(spacing: HostShelfSpacing.s8) { secondaryActions(showTitle: true) }
                    }
                } else {
                    HStack(spacing: HostShelfSpacing.s8) {
                        connectButton(showShortcut: width >= 380)
                        secondaryActions(showTitle: width >= 330)
                    }
                }
            }
            .controlSize(.regular)
        }
    }

    @ViewBuilder private var identityLabels: some View {
        Label(annotation.group.isEmpty ? "未分组" : annotation.group, systemImage: "folder")
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        if hasConditions {
            Label("含条件声明", systemImage: "line.3.horizontal.decrease.circle")
                .font(.caption).foregroundStyle(.secondary)
        }
        if let reason = store.confirmationReason(for: host.alias) {
            Label("需连接确认", systemImage: "shield")
                .font(.caption).foregroundStyle(.orange)
                .help(reason).accessibilityHint(reason)
        }
        Text("\(sourcePaths.count) 个声明来源").font(.caption).foregroundStyle(.secondary)
    }

    private func connectButton(showShortcut: Bool) -> some View {
        let busy = store.connectingAlias == host.alias
        let launchTitle = "在 \(store.preferredTerminal.displayName) 中连接"
        return Button { store.connect(host) } label: {
            HStack(spacing: HostShelfSpacing.s8) {
                if busy {
                    Label("正在交给终端…", systemImage: "arrow.up.forward.app")
                } else if case let .handedOff(alias, target) = store.feedback, alias == host.alias {
                    Label("已交给 \(target.displayName)", systemImage: "checkmark")
                } else {
                    Label(launchTitle, systemImage: "terminal")
                }
                if showShortcut { Text("⌘↵").font(.callout).accessibilityHidden(true) }
            }
            .frame(minWidth: showShortcut ? 174 : 128)
            .animation(reduceMotion ? nil : HostMotion.feedback, value: store.feedback)
        }
        .buttonStyle(HostActionStyle(primary: true))
        .disabled(store.isConnecting)
        .accessibilityLabel(launchTitle)
        .help("交给 \(store.preferredTerminal.displayName) 连接（⌘Return）")
        .accessibilityIdentifier("connectHost")
    }

    @ViewBuilder private func secondaryActions(showTitle: Bool) -> some View {
        let copied = store.feedback == .copied(host.alias)
        Button { store.copyCommand(host) } label: {
            HStack(spacing: HostShelfSpacing.s6) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                if showTitle { Text(copied ? "已复制" : "复制命令").frame(minWidth: 54) }
            }
            .contentTransition(.opacity)
            .animation(reduceMotion ? nil : HostMotion.feedback, value: copied)
        }
        .buttonStyle(HostActionStyle())
        .accessibilityLabel(copied ? "已复制连接命令" : "复制命令")
        .help("复制连接命令")
        Menu {
            HostMoreActionsMenuContent(store: store, host: host)
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 36, height: 34)
        .background(HostShelfSurface.subtle, in: RoundedRectangle(cornerRadius: HostShelfRadius.small))
        .accessibilityLabel("更多操作")
        .help("更多连接、复制与编辑器操作")
        .accessibilityIdentifier("moreHostActions")
    }

    private func overview(isWide: Bool, showDeclarations: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: HostShelfSpacing.s12) {
            HStack {
                Text("声明概览").hostSectionTitle()
                Spacer(minLength: HostShelfSpacing.s8)
                Text("实际参数由 SSH 解释").font(.caption).foregroundStyle(.secondary)
            }
            if isWide {
                HStack(alignment: .top, spacing: HostShelfSpacing.s16) {
                    overviewValue("HostName", label: "地址", showDeclarations: showDeclarations).frame(minWidth: 210)
                    overviewValue("User", label: "用户", showDeclarations: showDeclarations).frame(minWidth: 100, maxWidth: 136)
                    overviewValue("Port", label: "端口", showDeclarations: showDeclarations).frame(minWidth: 80, maxWidth: 94)
                }
            } else {
                VStack(alignment: .leading, spacing: HostShelfSpacing.s12) {
                    overviewValue("HostName", label: "地址", showDeclarations: showDeclarations)
                    HStack(alignment: .top, spacing: HostShelfSpacing.s16) {
                        overviewValue("User", label: "用户", showDeclarations: showDeclarations)
                        overviewValue("Port", label: "端口", showDeclarations: showDeclarations)
                    }
                }
            }
        }
    }

    private func overviewValue(_ keyword: String, label: String, showDeclarations: @escaping () -> Void) -> some View {
        let declarations = host.declarations.filter { $0.keyword.lowercased() == keyword.lowercased() }
        return VStack(alignment: .leading, spacing: HostShelfSpacing.s4) {
            Text(keyword).font(.caption).foregroundStyle(.secondary).help(label)
            if declarations.count > 1 {
                Button("\(declarations.count) 处声明", action: showDeclarations)
                    .buttonStyle(.link)
                    .accessibilityLabel("\(keyword) 有 \(declarations.count) 处声明，查看全部声明")
            } else if let declaration = declarations.first {
                Text(declaration.value).font(.system(.body, design: .monospaced))
                    .fixedSize(horizontal: false, vertical: true)
                if declaration.isConditional {
                    Text("含条件声明").font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                Text("未声明").font(.callout).foregroundStyle(.secondary)
                Text("由 SSH 判断").font(.caption2).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ActiveExcerptLoad: Equatable {
    let id: UUID
    let scannedAt: Date
}

private struct ExcerptLoadKey: Equatable {
    let alias: String
    let scannedAt: Date
    let needsLoad: Bool
}

struct HostMoreActionsMenuContent: View {
    var store: AppStore
    let host: HostEntry

    var body: some View {
        Menu("使用其他终端连接") {
            ForEach(store.availableTerminals(), id: \.target) { item in
                let label = item.availability.unavailableReason.map {
                    "\(item.target.displayName)（\($0)）"
                } ?? item.target.displayName
                Button(label) { store.connect(host, target: item.target) }
                    .disabled(store.isConnecting || !item.availability.isAvailable)
            }
        }
        Menu("在 Remote-SSH 中打开") {
            ForEach(EditorTarget.remoteSSHTargets) { editor in
                let available = store.isEditorAvailable(editor)
                Button(available ? editor.displayName : "\(editor.displayName)（未安装）") {
                    store.openRemoteSSH(host, editor: editor)
                }
                .disabled(!available)
            }
        }
        Divider()
        Button("复制主机地址（HostName）") { store.copyHostName(host) }
            .disabled(ExternalActionBuilder.singleDeclaredAddress(for: host) == nil)
        Button("复制 User@HostName") { store.copyUserAtHost(host) }
            .disabled(ExternalActionBuilder.userAtHostAddress(for: host) == nil)
        Button("复制 SCP 命令模板") { store.copySCPCommand(host) }
        Divider()
        Button("仅建立 SSH 隧道（-N）") { store.connectTunnel(host) }
            .disabled(store.isConnecting)
        Button("复制隧道命令") { store.copyTunnelCommand(host) }
        Divider()
        Button("在 \(store.preferredEditor.displayName) 中打开配置") {
            store.openHostConfigInEditor(host)
        }
        .disabled(host.locations.isEmpty || !store.isEditorAvailable(store.preferredEditor))
        Menu("用指定编辑器打开配置") {
            ForEach(EditorTarget.allCases) { editor in
                let available = store.isEditorAvailable(editor)
                Button(available ? editor.displayName : "\(editor.displayName)（未安装）") {
                    store.openHostConfigInEditor(host, editor: editor)
                }
                .disabled(host.locations.isEmpty || !available)
            }
        }
    }
}
