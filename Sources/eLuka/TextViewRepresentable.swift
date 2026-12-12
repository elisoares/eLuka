import SwiftUI
import AppKit

/// NSTextView embutido no SwiftUI. O destaque é feito com atributos de
/// NSAttributedString (.backgroundColor) direto no textStorage.
struct TextViewRepresentable: NSViewRepresentable {
    @Binding var text: String
    var isEditable: Bool
    var highlightRange: NSRange?
    var highlightColor: NSColor
    var fontSize: CGFloat = 17

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        guard let tv = scroll.documentView as? NSTextView else { return scroll }

        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 14, height: 14)
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.typingAttributes = Self.baseAttributes(fontSize: fontSize)

        context.coordinator.textView = tv
        context.coordinator.setText(text)

        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let tv = coordinator.textView else { return }

        if tv.string != text { coordinator.setText(text) }
        if tv.isEditable != isEditable { tv.isEditable = isEditable }
        coordinator.applyHighlight(range: highlightRange, color: highlightColor)
    }

    static func baseAttributes(fontSize: CGFloat) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.25
        style.paragraphSpacing = 4
        return [
            .font: NSFont.systemFont(ofSize: fontSize),
            .foregroundColor: NSColor.textColor,
            .paragraphStyle: style
        ]
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: TextViewRepresentable
        weak var textView: NSTextView?
        private var appliedRange: NSRange?     // intervalo efetivamente pintado
        private var requestedRange: NSRange?   // último pedido (para evitar trabalho repetido)
        private var requestedColor: NSColor?

        init(_ parent: TextViewRepresentable) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
        }

        func setText(_ string: String) {
            guard let tv = textView, let storage = tv.textStorage else { return }
            appliedRange = nil
            requestedRange = nil
            tv.string = string
            storage.setAttributes(TextViewRepresentable.baseAttributes(fontSize: parent.fontSize),
                                  range: NSRange(location: 0, length: storage.length))
        }

        func applyHighlight(range: NSRange?, color: NSColor) {
            guard let tv = textView, let storage = tv.textStorage else { return }
            if requestedRange == range, let c = requestedColor, c.isEqual(color) { return }
            requestedRange = range
            requestedColor = color

            let full = NSRange(location: 0, length: storage.length)
            storage.beginEditing()
            if let old = appliedRange {
                let r = NSIntersectionRange(old, full)
                if r.length > 0 {
                    storage.removeAttribute(.backgroundColor, range: r)
                    storage.addAttribute(.foregroundColor, value: NSColor.textColor, range: r)
                }
            }
            var painted: NSRange?
            if let new = range {
                let r = NSIntersectionRange(new, full)
                if r.length > 0 {
                    // Texto preto sobre pastel: contraste alto também no Dark Mode.
                    storage.addAttributes([.backgroundColor: color, .foregroundColor: NSColor.black], range: r)
                    painted = r
                }
            }
            if range == nil, appliedRange != nil {
                // fim do destaque: garante que nada (nem texto digitado na pausa) fique colorido
                storage.setAttributes(TextViewRepresentable.baseAttributes(fontSize: parent.fontSize), range: full)
            }
            storage.endEditing()
            tv.typingAttributes = TextViewRepresentable.baseAttributes(fontSize: parent.fontSize)
            appliedRange = painted
            if let painted { tv.scrollRangeToVisible(painted) }
        }
    }
}
