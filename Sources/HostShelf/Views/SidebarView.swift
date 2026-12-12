import SwiftUI

struct SidebarView: View {
    @Bindable var store: AppStore
    @State private var showNewGroup = false
    @State private var groupName = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let counts = store.sortedHosts.reduce(into: (favorites: 0, recent: 0)) { result, host in
            let annotation = store.annotation(for: host.alias)
            if annotation.isFavorite { result.favorites += 1 }
            if annotation.lastLaunchedAt != nil { result.recent += 1 }
        }
        let tags = store.allTags
        List(selection: $store.sidebarSelection) {
            Section("主机目录") {
                item("全部主机", "server.rack", .all, count: store.sortedHosts.count)
                item("收藏", "star", .favorites, count: counts.favorites)
                item("最近发起", "clock", .recent, count: counts.recent)
            }
            Section {
                ForEach(store.groups, id: \.self) { group in
                    item(group, "folder", .group(group))
                        .contextMenu {
                            Button(store.isGroupProtected(group) ? "取消高危连接确认" : "开启高危连接确认") {
                                store.toggleGroupProtection(group)
                            }
                            .disabled(!store.metadataWritable)
                            Divider()
                            Button("删除空分组", role: .destructive) { _ = store.deleteEmptyGroup(group) }
                                .disabled(!store.metadataWritable || !store.canDeleteGroup(group))
                        }
                }
            } header: {
                HStack {
                    Text("分组")
                    Spacer()
                    Button { groupName = ""; showNewGroup = true } label: {
                        Label("新建分组", systemImage: "plus").labelStyle(.iconOnly)
                            .frame(width: 20, height: 20).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("新建分组")
                    .disabled(!store.metadataWritable)
                    .accessibilityIdentifier("newGroupButton")
                }
            }
            if !tags.isEmpty {
                Section("标签") {
                    ForEach(tags, id: \.self) { tag in
                        item("#\(tag)", "tag", .tag(tag))
                    }
                }
            }
            if !store.hostSources.isEmpty {
                Section("配置来源") {
                    ForEach(store.hostSources, id: \.self) { path in
                        item(URL(fileURLWithPath: path).lastPathComponent, "doc.text", .source(path))
                            .help(store.displayPath(path))
                            .contextMenu { Button("在 Finder 中显示") { store.showInFinder(path) } }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Label("SSH 配置只读", systemImage: "lock")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .padding(.horizontal, HostShelfSpacing.s16)
                .background(HostShelfSurface.sidebar)
        }
        .background(HostShelfSurface.sidebar)
        .navigationTitle("HostShelf")
        .sheet(isPresented: $showNewGroup) {
            VStack(alignment: .leading, spacing: HostShelfSpacing.s16) {
                Text("新建分组").font(.title2.weight(.semibold))
                TextField("分组名称，例如“工作”", text: $groupName)
                    .onSubmit { createGroup() }
                Text("分组只保存在 HostShelf 中，不会修改 SSH 配置。")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("取消", role: .cancel) { showNewGroup = false }
                    Button("创建") { createGroup() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(groupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let error = store.metadataError { Text(error).font(.caption).foregroundStyle(.orange) }
            }.padding(HostShelfSpacing.s24).frame(width: 370)
        }
    }

    private func item(_ title: String, _ symbol: String, _ filter: SidebarFilter, count: Int? = nil) -> some View {
        let selected = store.sidebarSelection == filter
        return HStack(spacing: HostShelfSpacing.s8) {
            Image(systemName: symbol).frame(width: 16)
                .foregroundStyle(selected ? Color.accentColor : Color.secondary).accessibilityHidden(true)
            Text(title).lineLimit(1).foregroundStyle(selected ? Color.accentColor : Color.primary)
            Spacer(minLength: 0)
            if let count {
                Text("\(count)").font(.caption.monospacedDigit())
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
            } else if case .group(let group) = filter, store.isGroupProtected(group) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.caption).foregroundStyle(.orange)
                    .help("已开启高危连接确认").accessibilityLabel("已开启高危连接确认")
            }
        }
        .font(.body)
        .frame(minHeight: 22)
        .contentShape(Rectangle())
        .hostSelection(selected, radius: HostShelfRadius.small)
        .animation(reduceMotion ? nil : HostMotion.selection, value: selected)
        .tag(filter)
    }

    private func createGroup() {
        if store.addGroup(groupName) { showNewGroup = false }
    }
}
