import HostShelfCore
import SwiftUI

struct HostTopologySection: View {
    var store: AppStore
    let host: HostEntry
    let width: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var replay = 0

    var body: some View {
        let jumps = store.jumpAnalysis(for: host)
        let forwards = store.portForwards(for: host)
        if !jumps.isEmpty || !forwards.isEmpty {
            VStack(alignment: .leading, spacing: HostShelfSpacing.s14) {
                if !jumps.isEmpty {
                    jumpSection(jumps)
                }
                if !forwards.isEmpty {
                    forwardsSection(forwards)
                }
            }
            Divider()
        }
    }

    private func jumpSection(_ analysis: ProxyJumpAnalysis) -> some View {
        VStack(alignment: .leading, spacing: HostShelfSpacing.s10) {
            HStack {
                Text("跳板机链路").hostSectionTitle()
                Spacer()
                if !analysis.chains.isEmpty && !reduceMotion {
                    Button { replay += 1 } label: {
                        Label("回放路径", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(.link)
                    .help("仅演示配置声明的路径，不发起连接")
                }
            }

            ForEach(Array(analysis.chains.enumerated()), id: \.offset) { _, chain in
                let nodeWidth = max(106, width / CGFloat(chain.count + 2))
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 0) {
                        node("本机", symbol: "laptopcomputer")
                            .foregroundStyle(.secondary).frame(width: nodeWidth)
                        ForEach(Array(chain.enumerated()), id: \.offset) { index, hop in
                            Group {
                                if let alias = hop.indexedAlias {
                                    Button { store.selectHost(alias: alias) } label: {
                                        node(hop.target, symbol: "server.rack").foregroundStyle(Color.accentColor)
                                    }
                                    .buttonStyle(.plain)
                                    .help("查看跳板机 \(alias) 的配置")
                                } else {
                                    node(hop.target, symbol: "server.rack")
                                }
                            }
                            .frame(width: nodeWidth)
                            .overlay(alignment: .topLeading) { connector(width: nodeWidth, index: index) }
                        }
                        node(host.alias, symbol: "externaldrive.connected.to.line.below")
                            .frame(width: nodeWidth)
                            .overlay(alignment: .topLeading) { connector(width: nodeWidth, index: chain.count) }
                    }
                    .padding(.vertical, HostShelfSpacing.s10)
                }
                if chain.contains(where: \.isConditional) {
                    Text("含条件声明").font(.caption).foregroundStyle(.secondary)
                }
            }

            if analysis.hasCycle {
                Label("检测到 ProxyJump 循环引用，已停止展开。", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            ForEach(Array(analysis.proxyCommands.enumerated()), id: \.offset) { _, declaration in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: HostShelfSpacing.s6) {
                        Text("ProxyCommand")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        if declaration.isConditional {
                            Text("含条件声明")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(declaration.value)
                        .font(.system(.caption, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(HostShelfSpacing.s10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hostSurface(HostShelfSurface.text, cornerRadius: HostShelfRadius.small)
            }
        }
    }

    private func forwardsSection(_ forwards: [PortForwardRule]) -> some View {
        VStack(alignment: .leading, spacing: HostShelfSpacing.s10) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text("端口转发").hostSectionTitle()
                    Spacer(minLength: HostShelfSpacing.s8)
                    tunnelActions
                }
                VStack(alignment: .leading) {
                    Text("端口转发").hostSectionTitle()
                    tunnelActions
                }
            }

            ForEach(forwards) { rule in
                HStack(alignment: .center, spacing: HostShelfSpacing.s10) {
                    HostChip(rule.kind.displayName, isCompact: true)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: HostShelfSpacing.s6) {
                            Text(rule.bindDisplay)
                                .font(.system(.callout, design: .monospaced))
                            if let destination = rule.destinationDisplay {
                                Image(systemName: "arrow.right")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(destination)
                                    .font(.system(.callout, design: .monospaced))
                            }
                        }
                        if rule.isConditional {
                            Text("含条件声明 · \(store.displayPath(rule.location.filePath)):\(rule.location.line)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: HostShelfSpacing.s8)
                    if rule.localBrowserURL != nil {
                        Button("打开本地端口") {
                            store.openForwardedPort(rule)
                        }
                        .buttonStyle(.link)
                        .controlSize(.small)
                    }
                }
                .padding(HostShelfSpacing.s10)
                .hostSurface(HostShelfSurface.control, cornerRadius: HostShelfRadius.small)
            }
        }
    }

    private var tunnelActions: some View {
        HStack(spacing: HostShelfSpacing.s8) {
            Button("仅建立隧道（ssh -N）") { store.connectTunnel(host) }
                .disabled(store.isConnecting)
            Button("复制隧道命令") { store.copyTunnelCommand(host) }
        }
        .buttonStyle(HostActionStyle())
        .controlSize(.small)
    }

    private func node(_ title: String, symbol: String) -> some View {
        VStack(spacing: HostShelfSpacing.s10) {
            Image(systemName: symbol).font(.title2).frame(height: 24).accessibilityHidden(true)
            Text(title).font(.system(.callout, design: .monospaced))
                .lineLimit(1).truncationMode(.middle).help(title)
        }
        .padding(.horizontal, HostShelfSpacing.s4)
    }

    private func connector(width: CGFloat, index: Int) -> some View {
        JumpConnector(index: index, reduceMotion: reduceMotion)
            .id(replay)
            .frame(width: width - 52, height: 24)
            .offset(x: 26 - width / 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct JumpConnector: View {
    let index: Int
    let reduceMotion: Bool
    @State private var drawn = false

    var body: some View {
        Rectangle()
            .fill(HostShelfSurface.separator)
            .frame(height: 1)
            .overlay {
                Rectangle().fill(Color.accentColor.opacity(0.55))
                    .scaleEffect(x: drawn || reduceMotion ? 1 : 0, anchor: .leading)
            }
            .overlay(alignment: .trailing) {
                Image(systemName: "chevron.right").font(.caption2)
                    .foregroundStyle(Color.accentColor.opacity(0.7)).offset(x: 2)
            }
            .onAppear {
                guard !reduceMotion else { drawn = true; return }
                withAnimation(.linear(duration: 0.36).delay(Double(index) * 0.36)) { drawn = true }
            }
    }
}
