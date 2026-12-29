import SwiftUI
import AppKit
import ArohaDesign
import ArohaPluginSDK

/// One directory entry. Installed state is read directly from the host so disabling,
/// replacing or uninstalling a script is reflected in both tabs without a relaunch.
struct CatalogCard: View {
    let plugin: CatalogPlugin
    let featured: Bool
    let catalog: PluginCatalog
    let onConfigure: () -> Void
    @State private var installError: String?
    @State private var confirmUninstall = false
    @State private var consent: InstallConsent?

    private var host: PluginHost { .shared }
    private var manifest: PluginManifest { plugin.manifest }

    var body: some View {
        let status = catalog.status(plugin)
        let busy = catalog.installing.contains(plugin.id)
        DiscoveryCard(manifest: manifest, featured: featured) {
            HStack(spacing: 7) {
                Text(metadata(status))
                    .font(.system(size: FontSize.footnote))
                    .foregroundStyle(Theme.tertiaryText)
                    .lineLimit(1)
                    .help(metadata(status))
                Spacer(minLength: 0)
                // An update of an installed module runs without a word.
                if busy && status == .available {
                    ProgressView("正在安装…")
                        .controlSize(.small)
                        .fixedSize()
                } else {
                    HStack(spacing: 7) { actions(status) }.fixedSize()
                }
            }
            if let installError {
                Text(installError)
                    .font(.callout)
                    .foregroundStyle(Theme.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .onChange(of: plugin) { installError = nil }
        .confirmationDialog("卸载「\(manifest.name)」？", isPresented: $confirmUninstall) {
            Button("卸载", role: .destructive) {
                if host.uninstall(plugin.id) {
                    installError = nil
                    host.toast = "已卸载「\(manifest.name)」"
                } else {
                    host.toast = "卸载失败，请检查文件权限"
                }
            }
        } message: { Text("插件文件会从磁盘删除。") }
        .sheet(item: $consent) { asked in
            InstallConsentSheet(consent: asked, confirm: {
                consent = nil
                install(asked.plugin, consent: asked)
            }, close: { consent = nil })
        }
    }

    private func metadata(_ status: CatalogStatus) -> String {
        if status == .installed || status == .update { return "已安装" }
        // The author field is self-declared; the repository owner is not.
        let origin = plugin.source.map { [String($0.repo.prefix { $0 != "/" }), "★ \($0.stars)"] }
            ?? [manifest.author ?? "", manifest.category]
        return origin.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder
    private func actions(_ status: CatalogStatus) -> some View {
        switch status {
        case .conflict:
            Text("已有同名模块").font(.callout).foregroundStyle(Theme.tertiaryText)
                .help("已安装相同 ID 的其他模块，无法覆盖")
        case .unsupported:
            Text(catalog.unsupportedReason(plugin) ?? "版本不兼容").font(.callout).foregroundStyle(Theme.tertiaryText)
        case .available:
            installButton
        case .installed, .update:
            ArohaPill("配置", action: onConfigure)
            Toggle("启用\(manifest.name)", isOn: Binding(
                get: { host.isEnabled(plugin.id) },
                set: { host.setEnabled(plugin.id, $0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(host.takedown(plugin.id) != nil)
            .help(host.isEnabled(plugin.id) ? "停用" : "启用")
            Menu {
                Button("配置…", action: onConfigure)
                if host.canUninstall(plugin.id) {
                    Button("卸载…", role: .destructive) { confirmUninstall = true }
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 20, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("管理\(manifest.name)")
        }
    }

    private var installButton: some View {
        AccentPill(installError == nil ? "安装" : "重试") {
            installError = nil
            if let needed = catalog.consent(for: plugin) { consent = needed } else { install(plugin, consent: nil) }
        }
        .help("安装并启用\(manifest.name)")
    }

    private func install(_ plugin: CatalogPlugin, consent: InstallConsent?) {
        Task { @MainActor in
            guard !catalog.installing.contains(plugin.id) else { return }
            do {
                try await catalog.install(plugin, consent: consent)
                host.toast = "已安装「\(plugin.manifest.name)」"
            } catch {
                installError = error.localizedDescription
            }
        }
    }
}
