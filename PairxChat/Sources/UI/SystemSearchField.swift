import SwiftUI
import UIKit

/// The system search field (UISearchBar) for a search inside a page's content, where `.searchable` has no navigation
/// bar to live in: the same field, magnifier, placeholder and clear button as iOS everywhere, in both themes.
struct SystemSearchField: UIViewRepresentable {
    @Binding var text: String
    let prompt: String
    var onSubmit: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UISearchBar {
        let bar = UISearchBar()
        bar.searchBarStyle = .minimal
        bar.autocapitalizationType = .none
        bar.autocorrectionType = .no
        bar.returnKeyType = .search
        bar.delegate = context.coordinator
        bar.setContentHuggingPriority(.required, for: .vertical)
        bar.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return bar
    }
    func updateUIView(_ bar: UISearchBar, context: Context) {
        context.coordinator.parent = self
        if bar.text != text { bar.text = text }
        bar.placeholder = prompt
        bar.searchTextField.accessibilityLabel = prompt
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UISearchBar, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 320, height: 52)
    }

    final class Coordinator: NSObject, UISearchBarDelegate {
        var parent: SystemSearchField
        init(_ parent: SystemSearchField) { self.parent = parent }
        func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) { parent.text = searchText }
        func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
            searchBar.resignFirstResponder()
            parent.onSubmit?()
        }
    }
}
