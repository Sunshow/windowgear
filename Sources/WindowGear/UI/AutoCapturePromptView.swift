import AppKit
import SwiftUI

struct AutoCapturePromptView: View {
    @ObservedObject var store: WorkspaceStore
    @State private var dontAskAgainChecked: Bool = false

    var body: some View {
        Group {
            if let prompt = store.pendingAutoCapturePrompt {
                promptCard(prompt)
                    .onChange(of: prompt.ruleKey) { _, _ in
                        dontAskAgainChecked = false
                    }
            } else {
                Color.clear
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private func promptCard(_ prompt: PendingAutoCapturePrompt) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 11) {
                Image(nsImage: prompt.icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 3) {
                    Text("启动时自动收入「\(prompt.appName)」？")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    Text("开启后，每次启动 WindowGear 会自动聚合该应用的窗口")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.55))
                    .frame(width: 22, height: 22)
                    .background(Color.white.opacity(0.07), in: Circle())
                    .overlay(
                        FirstMouseClickSurface {
                            store.dismissAutoCapturePrompt(dontAskAgain: dontAskAgainChecked)
                        }
                    )
            }

            Divider()
                .overlay(Color.white.opacity(0.10))

            HStack(spacing: 10) {
                // Per-app "Don't ask again" checkbox (1-click responsive via FirstMouseClickSurface)
                HStack(spacing: 6) {
                    Image(systemName: dontAskAgainChecked ? "checkmark.square.fill" : "square")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(dontAskAgainChecked ? Color.accentColor : .white.opacity(0.55))

                    Text("不再提醒（仅针对 \(prompt.appName)）")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.vertical, 4)
                .padding(.trailing, 4)
                .overlay(
                    FirstMouseClickSurface {
                        dontAskAgainChecked.toggle()
                    }
                )

                Spacer(minLength: 6)

                Text("暂不")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5.5)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.10)))
                    .overlay(
                        FirstMouseClickSurface {
                            store.dismissAutoCapturePrompt(dontAskAgain: dontAskAgainChecked)
                        }
                    )

                Text("自动收入")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 5.5)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.accentColor))
                    .overlay(
                        FirstMouseClickSurface {
                            store.confirmAutoCaptureFromPrompt()
                        }
                    )
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .frame(width: 440, height: 112)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: NSColor(calibratedRed: 0.13, green: 0.14, blue: 0.18, alpha: 0.98)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1.2)
        )
    }
}
