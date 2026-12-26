// Xcode 27 has these. The UI tests can also run with Xcode 26, which needs them spelled out.
#if compiler(<6.4)
import SwiftUI

extension View {
    func alert<Item, Actions: View, Message: View>(
        _ title: LocalizedStringKey, item: Binding<Item?>,
        @ViewBuilder actions: (Item) -> Actions, @ViewBuilder message: (Item) -> Message
    ) -> some View {
        alert(title, isPresented: item.isPresent(), presenting: item.wrappedValue, actions: actions, message: message)
    }

    func confirmationDialog<Item, Actions: View, Message: View>(
        _ title: LocalizedStringKey, item: Binding<Item?>, titleVisibility: Visibility,
        @ViewBuilder actions: (Item) -> Actions, @ViewBuilder message: (Item) -> Message
    ) -> some View {
        confirmationDialog(Text(title), item: item, titleVisibility: titleVisibility, actions: actions, message: message)
    }

    func confirmationDialog<Item, Actions: View, Message: View>(
        _ title: Text, item: Binding<Item?>, titleVisibility: Visibility,
        @ViewBuilder actions: (Item) -> Actions, @ViewBuilder message: (Item) -> Message
    ) -> some View {
        confirmationDialog(title, isPresented: item.isPresent(), titleVisibility: titleVisibility,
                           presenting: item.wrappedValue, actions: actions, message: message)
    }
}

private extension Binding {
    func isPresent<Item>() -> Binding<Bool> where Value == Item? {
        Binding<Bool>(get: { wrappedValue != nil }, set: { if !$0 { wrappedValue = nil } })
    }
}
#endif
