import SwiftUI
import ArohaCore
import ArohaDesign

/// 设置 → AI 服务: filled in once, used by every module that translates or recognises speech.
struct AIServiceSettings: View {
    private enum Outcome: Equatable {
        case works, missing, failed(String)
    }

    @State private var settings = AISettings.load()
    @State private var outcomes: [AIService.Use: Outcome] = [:]
    @State private var test: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 10) {
                Text("AI 服务").font(.title2.weight(.bold)).foregroundStyle(Theme.onBackground)
                Spacer()
                Button(action: runTest) {
                    if test != nil {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("测试中…")
                        }
                    } else {
                        Text("测试连接")
                    }
                }
                .disabled(test != nil || !AIService.Use.allCases.contains(where: settings.isFilledIn))
            }

            SettingsSection("字幕翻译和语音识别共用") {
                field("地址") { TextField("服务地址", text: $settings.address, prompt: Text(AISettings.defaultAddress)) }
                ArohaHairline()
                field("密钥") { AIKeyField(key: $settings.key) }
            }

            SettingsSection("模型") {
                field("翻译", outcome: outcomes[.chat]) {
                    TextField("翻译模型", text: $settings.chatModel, prompt: Text("模型名，如 gpt-4o-mini"))
                }
                ArohaHairline()
                field("语音识别", outcome: outcomes[.speech]) {
                    TextField("语音识别模型", text: $settings.speechModel, prompt: Text(settings.knownSpeechModel ?? "模型名，如 whisper-large-v3"))
                }
            }

            SettingsSection {
                SettingsRow("语音识别用另一个服务") {
                    Toggle("语音识别用另一个服务", isOn: $settings.separateSpeech.animation(.easeOut(duration: 0.16)))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                }
                if settings.separateSpeech {
                    ArohaHairline()
                    field("地址") { TextField("语音识别的服务地址", text: $settings.speechAddress, prompt: Text(AISettings.defaultAddress)) }
                    ArohaHairline()
                    field("密钥") { AIKeyField(key: $settings.speechKey) }
                }
            }
        }
        .onChange(of: settings) {
            settings.save()
            test?.cancel()
            test = nil
            outcomes = [:]
        }
        .onDisappear { test?.cancel() }
    }

    private func field<Field: View>(_ title: String, outcome: Outcome? = nil, @ViewBuilder _ field: () -> Field) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.onBackground)
                    .frame(width: 64, alignment: .leading)
                field()
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .font(.system(size: 13))
                switch outcome {
                case .works:
                    Label("可用", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.accent)
                case .missing:
                    Text("未填写")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiaryText)
                case .failed, nil:
                    EmptyView()
                }
            }
            if case .failed(let reason) = outcome {
                Text(reason)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 76)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func runTest() {
        settings.save()
        outcomes = [:]
        let settings = settings
        test = Task {
            async let chat = Self.outcome(.chat, settings)
            async let speech = Self.outcome(.speech, settings)
            let found = await [AIService.Use.chat: chat, .speech: speech]
            guard !Task.isCancelled else { return }
            outcomes = found
            test = nil
        }
    }

    private static func outcome(_ use: AIService.Use, _ settings: AISettings) async -> Outcome {
        guard settings.isFilledIn(use) else { return .missing }
        return await AIService.shared.test(use).map(Outcome.failed) ?? .works
    }
}

/// A key, hidden until asked for.
private struct AIKeyField: View {
    @Binding var key: String?
    @State private var isShown = false

    var body: some View {
        let text = Binding(get: { key ?? "" }, set: { key = $0.isEmpty ? nil : $0 })
        HStack(spacing: 8) {
            Group {
                if isShown { TextField("密钥", text: text, prompt: Text("没有就不填")) } else { SecureField("密钥", text: text, prompt: Text("没有就不填")) }
            }
            Button { isShown.toggle() } label: {
                Image(systemName: isShown ? "eye.slash" : "eye")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.secondaryText)
            }
            .buttonStyle(.plain)
            .help(isShown ? "隐藏密钥" : "显示密钥")
        }
    }
}
