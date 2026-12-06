import SwiftUI
import UIKit

/// Source code editor: monospaced UITextView with HTML/CSS/JS highlighting, search-match highlighting,
/// a coding key row above the keyboard, and jump-to-range support.
@MainActor
struct CodeEditorView: UIViewRepresentable {
    @Binding var text: String
    var fileName: String
    var fontSize: CGFloat
    var highlighting: Bool
    var matches: [NSRange]
    var currentMatch: Int?
    /// Changing `jumpToken` selects and scrolls to `jumpRange`.
    var jumpRange: NSRange?
    var jumpToken: UUID?
    var onSelectionChange: (NSRange) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.delegate = context.coordinator
        tv.autocorrectionType = .no
        tv.autocapitalizationType = .none
        tv.spellCheckingType = .no
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.smartInsertDeleteType = .no
        tv.keyboardType = .asciiCapable
        tv.alwaysBounceVertical = true
        tv.keyboardDismissMode = .interactive
        tv.backgroundColor = .clear
        tv.textContainerInset = UIEdgeInsets(top: 12, left: 8, bottom: 40, right: 8)
        tv.font = context.coordinator.baseFont
        tv.text = text
        tv.inputAccessoryView = context.coordinator.makeKeyRow(for: tv)
        tv.accessibilityLabel = "Source code"
        context.coordinator.textView = tv
        context.coordinator.applyAttributes(now: true)
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        let c = context.coordinator
        let previous = c.parent
        c.parent = self
        if tv.text != text {
            let selection = tv.selectedRange
            tv.text = text
            let length = (text as NSString).length
            tv.selectedRange = NSRange(location: min(selection.location, length), length: 0)
        }
        if previous.fontSize != fontSize || previous.fileName != fileName || previous.highlighting != highlighting
            || previous.matches != matches || previous.currentMatch != currentMatch || tv.text != c.lastStyledText {
            c.applyAttributes(now: previous.matches != matches || previous.currentMatch != currentMatch)
        }
        if let token = jumpToken, token != c.lastJumpToken, let range = jumpRange {
            c.lastJumpToken = token
            let length = (tv.text as NSString).length
            let safe = NSRange(location: min(range.location, length), length: min(range.length, max(0, length - range.location)))
            DispatchQueue.main.async {
                tv.selectedRange = safe
                tv.scrollRangeToVisible(safe)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: CodeEditorView
        weak var textView: UITextView?
        var lastJumpToken: UUID?
        var lastStyledText: String?
        private var pendingStyle: DispatchWorkItem?

        init(parent: CodeEditorView) { self.parent = parent }

        var baseFont: UIFont { .monospacedSystemFont(ofSize: parent.fontSize, weight: .regular) }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            applyAttributes(now: false)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            parent.onSelectionChange(textView.selectedRange)
        }

        /// Re-styles the text. Typing is debounced so large files stay responsive.
        func applyAttributes(now: Bool) {
            pendingStyle?.cancel()
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.style() }
            }
            pendingStyle = work
            DispatchQueue.main.asyncAfter(deadline: .now() + (now ? 0 : 0.25), execute: work)
        }

        private func style() {
            guard let tv = textView else { return }
            let text = tv.text ?? ""
            lastStyledText = text
            let storage = tv.textStorage
            let full = NSRange(location: 0, length: storage.length)
            let selection = tv.selectedRange
            storage.beginEditing()
            storage.setAttributes([.font: baseFont, .foregroundColor: UIColor.label], range: full)
            if parent.highlighting {
                let language = SyntaxHighlighter.language(forFileName: parent.fileName)
                for token in SyntaxHighlighter.tokens(for: text, language: language) where NSMaxRange(token.range) <= full.length {
                    storage.addAttribute(.foregroundColor, value: Self.color(token.kind), range: token.range)
                    if token.kind == .keyword || token.kind == .tag {
                        storage.addAttribute(.font, value: UIFont.monospacedSystemFont(ofSize: parent.fontSize, weight: .semibold), range: token.range)
                    }
                }
            }
            for (index, range) in parent.matches.enumerated() where NSMaxRange(range) <= full.length {
                let current = index == parent.currentMatch
                storage.addAttribute(.backgroundColor,
                                     value: current ? UIColor.systemOrange.withAlphaComponent(0.65) : UIColor.systemYellow.withAlphaComponent(0.4),
                                     range: range)
            }
            storage.endEditing()
            tv.typingAttributes = [.font: baseFont, .foregroundColor: UIColor.label]
            if selection.location <= storage.length { tv.selectedRange = selection }
        }

        static func color(_ kind: SyntaxHighlighter.Kind) -> UIColor {
            switch kind {
            case .tag: return .systemPink
            case .attribute: return .systemOrange
            case .string: return .systemGreen
            case .comment: return .secondaryLabel
            case .doctype: return .systemGray
            case .entity: return .systemPurple
            case .keyword: return .systemPurple
            case .property: return .systemTeal
            case .number: return .systemBlue
            }
        }

        // MARK: Coding key row

        func makeKeyRow(for tv: UITextView) -> UIView {
            let bar = UIInputView(frame: CGRect(x: 0, y: 0, width: 320, height: 44), inputViewStyle: .keyboard)
            let scroll = UIScrollView()
            scroll.showsHorizontalScrollIndicator = false
            scroll.translatesAutoresizingMaskIntoConstraints = false
            let stack = UIStackView()
            stack.axis = .horizontal
            stack.spacing = 6
            stack.translatesAutoresizingMaskIntoConstraints = false
            for key in ["⇥", "<", ">", "/", "=", "\"", "'", "{", "}", "(", ")", "[", "]", ";", ":", "#", ".", "-", "&", "!"] {
                var config = UIButton.Configuration.gray()
                config.title = key
                config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
                let button = UIButton(configuration: config, primaryAction: UIAction { [weak tv] _ in
                    tv?.insertText(key == "⇥" ? "  " : key)
                })
                button.accessibilityLabel = key == "⇥" ? "Indent" : key
                stack.addArrangedSubview(button)
            }
            var doneConfig = UIButton.Configuration.filled()
            doneConfig.image = UIImage(systemName: "keyboard.chevron.compact.down")
            let done = UIButton(configuration: doneConfig, primaryAction: UIAction { [weak tv] _ in tv?.resignFirstResponder() })
            done.accessibilityLabel = "Hide keyboard"
            done.translatesAutoresizingMaskIntoConstraints = false
            scroll.addSubview(stack)
            bar.addSubview(scroll)
            bar.addSubview(done)
            NSLayoutConstraint.activate([
                done.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -8),
                done.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
                scroll.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 8),
                scroll.trailingAnchor.constraint(equalTo: done.leadingAnchor, constant: -8),
                scroll.topAnchor.constraint(equalTo: bar.topAnchor),
                scroll.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
                stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
                stack.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
                stack.heightAnchor.constraint(equalToConstant: 34),
            ])
            bar.autoresizingMask = .flexibleWidth
            return bar
        }
    }
}
