import SwiftUI

/// The companion's input bar: a growing text field and a send or stop button.
///
/// This is a separate view on purpose. It used to be built inline inside
/// `ChaterView`, which re-evaluates on every streamed chunk of a reply — so the
/// text field was rebuilt while the person was still typing, and the keyboard's
/// in-progress composition was discarded with it. Hoisting it here, with its own
/// stable identity and its own `FocusState` binding, keeps the field alive across
/// those redraws.
struct ChaterComposer: View {
    /// The text being typed.
    @Binding var draft: String

    /// Whether the field holds focus.
    @FocusState.Binding var isFocused: Bool

    /// Whether a reply is arriving, which swaps the send button for stop.
    let isStreaming: Bool

    /// A message to show above the field, or nil.
    let error: String?

    /// Called when the person sends.
    let onSend: () -> Void

    /// Called when the person stops the reply.
    let onStop: () -> Void

    /// Whether the field has something worth sending.
    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isStreaming
    }

    var body: some View {
        VStack(spacing: 8) {
            if let error {
                ErrorBanner(message: error)
                    .padding(.horizontal, 14)
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField("和 Chater 聊聊…", text: $draft, axis: .vertical)
                    .focused($isFocused)
                    .lineLimit(1...5)
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                actionButton
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
        }
    }

    /// The trailing button: stop while replying, otherwise send.
    private var actionButton: some View {
        Group {
            if isStreaming {
                Button(action: onStop) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Theme.danger)
                        .frame(width: 42, height: 42)
                        .background(Theme.surfaceRaised, in: Circle())
                }
                .accessibilityLabel("停止回复")
            } else {
                Button(action: onSend) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 42, height: 42)
                        .background(
                            Circle().fill(canSend ? Theme.accent : Theme.surfaceRaised)
                        )
                }
                .disabled(!canSend)
                .accessibilityLabel("发送")
            }
        }
    }
}
