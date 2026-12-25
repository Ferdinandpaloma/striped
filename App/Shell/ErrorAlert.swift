import SwiftUI
import SwingSession

extension View {
    /// Global error alert at the root. Sheets use `presentsErrors()` because the root cannot present over them.
    func rootErrorAlert() -> some View { modifier(ErrorAlert(isRoot: true)) }
    func presentsErrors() -> some View { modifier(ErrorAlert(isRoot: false)) }
    /// For sheets that show errors inline.
    func handlesErrorsInline() -> some View { modifier(ErrorAlert(isRoot: false, isQuiet: true)) }
}

private struct ErrorAlert: ViewModifier {
    let isRoot: Bool
    var isQuiet = false
    @Environment(PracticeController.self) private var controller
    @Environment(Router.self) private var router

    func body(content: Content) -> some View {
        content
            .alert("Something needs attention", isPresented: isPresented) {
                Button("OK", role: .cancel) {}
            } message: { Text(controller.errorMessage ?? "") }
            .onAppear { if !isRoot { router.openSheets += 1 } }
            .onDisappear { if !isRoot { router.openSheets -= 1 } }
    }

    private var isPresented: Binding<Bool> {
        Binding(get: { !isQuiet && controller.errorMessage != nil && (!isRoot || router.openSheets == 0) },
                set: { if !$0 { controller.errorMessage = nil } })
    }
}
