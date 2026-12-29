import SwiftUI
import ArohaDesign
import ArohaPluginSDK

/// Asked before an unofficial module, or one that uses the AI service, is installed.
struct InstallConsentSheet: View {
    let consent: InstallConsent
    let confirm: () -> Void
    let close: () -> Void

    private var manifest: PluginManifest { consent.plugin.manifest }

    /// What it reads can leave this Mac.
    private var warning: String? {
        manifest.hosts?.isEmpty == false && manifest.access?.isEmpty == false ? "能把这些内容发到上面的网站" : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(symbol: manifest.symbol, title: "安装「\(manifest.name)」", close: close)
            ArohaListBox {
                if let repo = consent.plugin.source?.repo, let url = moduleHomepageURL("https://github.com/\(repo)") {
                    row("仓库") {
                        Link(repo, destination: url).foregroundStyle(Theme.accent)
                    }
                    ArohaHairline()
                }
                // What goes to the AI service leaves this Mac too.
                if manifest.ai == nil || manifest.hosts?.isEmpty == false {
                    row("可访问") {
                        let hosts = manifest.hosts ?? []
                        list(hosts.isEmpty ? ["不联网"] : manifest.hostLabels(hosts))
                    }
                    if manifest.ai != nil { ArohaHairline() }
                }
                if manifest.ai != nil {
                    row("会使用") { list(["你在设置里填的 AI 服务，可能产生费用"]) }
                }
                if let access = manifest.access, !access.isEmpty {
                    ArohaHairline()
                    row("可读取") { list(manifest.accessLabels(access)) }
                }
            }
            if let warning {
                Text(warning)
                    .font(.system(size: FontSize.body))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if consent.plugin.source != nil {
                Text("非官方模块，Aroha 没有审核")
                    .font(.system(size: FontSize.body))
                    .foregroundStyle(Theme.tertiaryText)
            }
            HStack(spacing: 8) {
                Spacer()
                ArohaPill("取消", action: close)
                AccentPill("安装", action: confirm).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.background)
        .tint(Theme.accent)
    }

    private func list(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(lines, id: \.self) { Text($0).textSelection(.enabled) }
        }
        .foregroundStyle(Theme.onBackground)
    }

    private func row<Value: View>(_ title: String, @ViewBuilder value: () -> Value) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).foregroundStyle(Theme.tertiaryText).frame(width: 56, alignment: .leading)
            value().frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: FontSize.control))
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// Filled capsule for the one main action of a card or sheet.
struct AccentPill: View {
    let title: String
    let action: () -> Void
    init(_ title: String, action: @escaping () -> Void) { self.title = title; self.action = action }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: FontSize.body, weight: .semibold))
                .foregroundStyle(Theme.onAccent)
                .frame(width: 60, height: 26)
                .background(Theme.accent, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
