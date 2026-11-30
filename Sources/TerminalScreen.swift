// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import UIKit

struct TerminalScreen: View {
    let model: UbuntuModel
    @Environment(\.dismiss) private var dismiss
    @State private var keyboardRequest = 0
    @State private var confirmForceStop = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ConsoleView(text: model.console, keyboardRequest: keyboardRequest, send: model.send)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if model.running {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            key("Esc", "\u{1B}")
                            key("Tab", "\t")
                            key("Ctrl+C", "\u{03}")
                            key("Ctrl+D", "\u{04}")
                            key("↑", "\u{1B}[A")
                            key("↓", "\u{1B}[B")
                            key("←", "\u{1B}[D")
                            key("→", "\u{1B}[C")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    }
                    .background(.bar)
                }
            }
            .navigationTitle("Ubuntu Console")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Keyboard", systemImage: "keyboard") { keyboardRequest += 1 }
                        .disabled(!model.running)
                    Menu("Power", systemImage: "power") {
                        Button("Shut Down", systemImage: "power") { model.shutdown() }
                        Button("Force Stop", systemImage: "stop", role: .destructive) { confirmForceStop = true }
                    }
                    .disabled(!model.running)
                }
            }
            .confirmationDialog("Force stop Ubuntu?", isPresented: $confirmForceStop, titleVisibility: .visible) {
                Button("Force Stop", role: .destructive) { model.forceStop() }
            } message: {
                Text("Ubuntu may lose unsaved work.")
            }
        }
    }

    private func key(_ title: String, _ value: String) -> some View {
        Button(title) { model.send(value) }
            .font(.system(.footnote, design: .monospaced))
            .buttonStyle(.glass)
    }
}

private struct ConsoleView: UIViewRepresentable {
    let text: String
    let keyboardRequest: Int
    let send: (String) -> Void

    func makeUIView(context: Context) -> ConsoleSurface { ConsoleSurface() }

    func updateUIView(_ view: ConsoleSurface, context: Context) {
        view.send = send
        view.update(text: text)
        if view.keyboardRequest != keyboardRequest {
            view.keyboardRequest = keyboardRequest
            if view.isFirstResponder { view.resignFirstResponder() }
            else { view.becomeFirstResponder() }
        }
    }
}

private final class ConsoleSurface: UIView, UIKeyInput {
    private let output = UITextView()
    var keyboardRequest = 0
    var send: ((String) -> Void)?

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var autocorrectionType: UITextAutocorrectionType = .no
    var spellCheckingType: UITextSpellCheckingType = .no
    var keyboardType: UIKeyboardType = .asciiCapable
    var smartDashesType: UITextSmartDashesType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no

    override init(frame: CGRect) {
        super.init(frame: frame)
        output.isEditable = false
        output.isSelectable = true
        output.keyboardDismissMode = .none
        output.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
        output.backgroundColor = UIColor(white: 0.055, alpha: 1)
        output.textColor = UIColor(white: 0.92, alpha: 1)
        output.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        output.accessibilityLabel = "Guest console output"
        output.translatesAutoresizingMaskIntoConstraints = false
        addSubview(output)
        NSLayoutConstraint.activate([
            output.leadingAnchor.constraint(equalTo: leadingAnchor),
            output.trailingAnchor.constraint(equalTo: trailingAnchor),
            output.topAnchor.constraint(equalTo: topAnchor),
            output.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func insertText(_ text: String) { send?(text.replacingOccurrences(of: "\n", with: "\r")) }
    func deleteBackward() { send?("\u{7F}") }

    func update(text: String) {
        guard output.text != text else { return }
        let wasAtBottom = output.contentOffset.y + output.bounds.height >= output.contentSize.height - 28
        let offset = output.contentOffset
        output.text = text
        if wasAtBottom && !text.isEmpty {
            let length = (text as NSString).length
            output.scrollRangeToVisible(NSRange(location: length, length: 0))
        } else {
            output.setContentOffset(offset, animated: false)
        }
    }
}
