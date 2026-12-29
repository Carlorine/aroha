import SwiftUI
import AppKit
import ArohaDesign
import ArohaPluginSDK

/// The module's settings: whether it listens, how to install the command, and what it may read.
struct ControlSettingsView: View {
    private static let tool = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/aroha")
    private static let guide = Bundle.main.resourceURL?.appendingPathComponent("agent-skill/aroha/SKILL.md")

    /// For the shell, whatever the app's folder is called.
    static func installCommand(_ tool: String) -> String {
        "mkdir -p ~/.local/bin && ln -sf '\(tool.replacingOccurrences(of: "'", with: "'\\''"))' ~/.local/bin/aroha"
    }

    var body: some View {
        let state = ControlPlugin.State.shared
        let command = Self.installCommand(Self.tool.path)
        ArohaListBox {
            row("状态", state.problem ?? (state.isListening ? "已开启，正在等待命令" : "已关闭")) { EmptyView() }
            ArohaHairline()
            row("安装命令行", "在终端执行一次，之后就能使用 aroha 命令。提示找不到命令时，把 ~/.local/bin 加入 PATH") {
                ArohaPill("拷贝命令") { copy(command, "已拷贝安装命令") }
            }
            Text(command)
                .font(.system(size: FontSize.caption, design: .monospaced))
                .foregroundStyle(Theme.secondaryText)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            ArohaHairline()
            row("给 Agent 的说明", "写明全部命令、参数和返回格式，放进 Agent 的 skill 文件夹即可") {
                ArohaPill("在访达中显示") {
                    if let guide = Self.guide { NSWorkspace.shared.activateFileViewerSelecting([guide]) }
                }
            }
            ArohaHairline()
            row("允许读取观看记录", "打开后，命令可以读到看过的作品和时间。默认不允许") {
                Toggle("允许读取观看记录", isOn: Binding(get: { ControlPlugin.allowsHistory }, set: { ControlPlugin.allowsHistory = $0 }))
                    .toggleStyle(.switch)
                    .tint(Theme.accent)
                    .labelsHidden()
                    .controlSize(.small)
            }
        }
    }

    private func copy(_ text: String, _ message: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        PluginHost.shared.toast = message
    }

    private func row(_ title: String, _ help: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: FontSize.text, weight: .medium)).foregroundStyle(Theme.onBackground)
                Text(help).font(.system(size: FontSize.footnote)).foregroundStyle(Theme.tertiaryText).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
