import SwiftUI

struct ToastView: View {
    let text: String
    var isLoading = false

    var body: some View {
        HStack(spacing: 8) {
            if isLoading {
                ProgressView()
            }
            Text(text)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
        .allowsHitTesting(false)
    }
}

struct ErrorStateView: View {
    var title: String = "加载失败"
    var systemImage: String = "wifi.exclamationmark"
    let message: String
    let retry: () async -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
        } actions: {
            Button("重试") {
                Task { await retry() }
            }
            .buttonStyle(.borderedProminent)
        }
    }
}

private struct ToastOverlayModifier: ViewModifier {
    @Binding var message: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var toastNamespace

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                GlassEffectContainer {
                    if let text = message {
                        ToastView(text: text)
                            .glassEffectID("toast", in: toastNamespace)
                            .glassEffectTransition(.materialize)
                            .padding(.horizontal, 24)
                            .padding(.top, 12)
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .opacity.combined(with: .move(edge: .top)).combined(with: .scale(scale: 0.94))
                            )
                            .task(id: text) {
                                AccessibilityNotification.Announcement(text).post()
                                try? await Task.sleep(for: .seconds(2))
                                if message == text {
                                    message = nil
                                }
                            }
                    }
                }
            }
            .animation(.spring(duration: 0.32, bounce: 0.2), value: message)
    }
}

private struct LoadingToastOverlayModifier: ViewModifier {
    @Binding var message: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let text = message {
                    ToastView(text: text, isLoading: true)
                        .padding(.horizontal, 24)
                        .padding(.top, 12)
                        .transition(.opacity)
                        .task(id: text) {
                            AccessibilityNotification.Announcement(text).post()
                        }
                }
            }
            .animation(reduceMotion ? .none : .easeInOut(duration: 0.2), value: message)
    }
}

extension View {
    func toast(_ message: Binding<String?>) -> some View {
        modifier(ToastOverlayModifier(message: message))
    }

    func loadingToast(_ message: Binding<String?>) -> some View {
        modifier(LoadingToastOverlayModifier(message: message))
    }

    func errorAlert(_ message: Binding<String?>, title: String = "操作失败") -> some View {
        alert(
            title,
            isPresented: Binding(
                get: { message.wrappedValue != nil },
                set: { if !$0 { message.wrappedValue = nil } }
            )
        ) {
            Button("好", role: .cancel) {
                message.wrappedValue = nil
            }
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
