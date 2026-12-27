import SwiftUI

/// The system share sheet, for handing files to a chat app, AirDrop or Files.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct ShareItems: Identifiable { let urls: [URL]; var id: String { urls.map(\.path).joined() } }

// MARK: Another name

extension View {
    /// Asks for a room's new name. The old one is there and selected, so typing takes its place.
    func renaming(_ shown: Binding<Bool>, from old: String, save: @escaping (String) -> Void) -> some View { modifier(NameQuestion(shown: shown, old: old, save: save)) }
}

private struct NameQuestion: ViewModifier {
    @Binding var shown: Bool
    let old: String
    let save: (String) -> Void
    @State private var name = ""
    func body(content: Content) -> some View {
        content
            .alert("Rename this room", isPresented: $shown) {
                TextField("Name", text: $name)
                Button("Save") {
                    let new = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !new.isEmpty, new != old { save(new) }
                }
                Button("Cancel", role: .cancel) {}
            }
            .onChange(of: shown) { if shown { name = old } }
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
                guard shown, let field = note.object as? UITextField else { return }
                DispatchQueue.main.async { field.selectAll(nil) }
            }
    }
}

extension UIApplication {
    /// Something stands over the app's own screen: a sheet, a question, a photo.
    var isCovered: Bool { connectedScenes.contains { ($0 as? UIWindowScene)?.keyWindow?.rootViewController?.presentedViewController != nil } }
}
