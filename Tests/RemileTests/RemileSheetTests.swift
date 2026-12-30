import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Remile

final class RemileSheetTests: XCTestCase {
    @MainActor func testActionLabelsStayOnOneLineInNarrowDialogs() {
        _ = NSApplication.shared
        for theme in WorkspaceVisualTheme.allCases {
            let button = NSHostingController(rootView: Button("Use the existing storage folder") {}
                .buttonStyle(RemileActionStyle())
                .frame(width: 120)
                .environment(\.workspaceVisualTheme, theme))
            XCTAssertEqual(button.view.fittingSize.height, RemileControl.height, accuracy: 1)

            func promptSize(width: CGFloat) -> CGSize {
                let prompt = RemilePrompt(title: "Confirm", actionTitle: "Discard Changes", availableWidth: width,
                                          destructive: true, cancelTitle: "Keep Editing", cancel: {}, confirm: {}) {
                    EmptyView()
                }
                let host = NSHostingController(rootView: prompt.environment(\.workspaceVisualTheme, theme))
                return host.view.fittingSize
            }
            let regular = promptSize(width: 440)
            let narrow = promptSize(width: 240)
            XCTAssertEqual(narrow.width, 208, accuracy: 1)
            XCTAssertEqual(narrow.height - regular.height, RemileControl.height + RemileControl.spacing, accuracy: 1)
            let sheetPrompt = RemilePrompt(title: "Confirm", actionTitle: "Discard Changes", cancel: {}, confirm: {}) {
                EmptyView()
            }.environment(\.remileDialogViewport, CGSize(width: 240, height: 300))
            XCTAssertEqual(NSHostingController(rootView: sheetPrompt).view.fittingSize.width, 208, accuracy: 1)
        }
    }

    @MainActor func testClosingSaveDecisionCancelsAndRemovesThePanel() {
        let app = NSApplication.shared
        let close = Timer(timeInterval: 0.1, repeats: false) { _ in
            MainActor.assumeIsolated {
                guard let panel = app.modalWindow else { XCTFail("Missing save decision"); app.abortModal(); return }
                XCTAssertEqual(panel.title, "Note still in progress")
                XCTAssertFalse(panel.styleMask.contains(.titled))
                XCTAssertFalse(panel.isOpaque)
                XCTAssertGreaterThan(panel.frame.width, 360)
                panel.performClose(nil)
            }
        }
        let timeout = Timer(timeInterval: 2, repeats: false) { _ in
            MainActor.assumeIsolated { XCTFail("Save decision did not close"); app.abortModal() }
        }
        RunLoop.main.add(close, forMode: .modalPanel)
        RunLoop.main.add(timeout, forMode: .modalPanel)
        defer { close.invalidate(); timeout.invalidate() }

        let choice = RemileSaveDecision.run(title: "Note still in progress", document: "Review.pdf",
                                            message: "Finish your note to save this PDF.", save: nil,
                                            discard: "Discard Draft", cancel: "Keep Editing")
        XCTAssertEqual(choice, .cancel)
        XCTAssertNil(app.modalWindow)
    }

    @MainActor func testWorkspaceConfirmationCancelsThroughTheSharedPanel() {
        let app = NSApplication.shared
        let close = Timer(timeInterval: 0.1, repeats: false) { _ in
            MainActor.assumeIsolated {
                guard let panel = app.modalWindow else { XCTFail("Missing confirmation"); app.abortModal(); return }
                XCTAssertFalse(panel.styleMask.contains(.titled))
                XCTAssertEqual(panel.title, "Move to Trash?")
                panel.performClose(nil)
            }
        }
        let timeout = Timer(timeInterval: 2, repeats: false) { _ in
            MainActor.assumeIsolated { XCTFail("Confirmation did not close"); app.abortModal() }
        }
        RunLoop.main.add(close, forMode: .modalPanel)
        RunLoop.main.add(timeout, forMode: .modalPanel)
        defer { close.invalidate(); timeout.invalidate() }

        XCTAssertFalse(RemilePrompt.confirm("Move to Trash?", action: "Move to Trash",
                                            message: "Also removed from Overleaf once synced.", destructive: true))
        XCTAssertNil(app.modalWindow)
    }

    @MainActor func testAppKitPromptUsesADocumentSheetAndDismissesIndependently() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 420),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }

        RemileDialogPanel.present(title: "Save equation template", in: window) { close in
            RemilePrompt(title: "Save equation template", actionTitle: "Save", size: .form,
                         cancel: close, confirm: close) {
                TextField("Template name", text: .constant(""))
            }
        }
        try await waitFor { window.attachedSheet != nil }
        let sheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertFalse(sheet.styleMask.contains(.titled))
        XCTAssertEqual(sheet.title, "Save equation template")
        XCTAssertNil(NSApplication.shared.modalWindow)
        sheet.performClose(nil)
        try await waitFor { window.attachedSheet == nil }
    }

    @MainActor func testBorderlessSheetRestoresItsParentAfterNestedDismissal() async throws {
        _ = NSApplication.shared
        let state = SheetState()
        let frame = NSRect(x: 0, y: 0, width: 560, height: 420)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: SheetRoot(state: state))
        window.orderBack(nil)
        defer { window.close() }

        state.presented = true
        try await waitFor { window.attachedSheet != nil }
        let sheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertFalse(sheet.styleMask.contains(.titled))
        XCTAssertFalse(sheet.isOpaque)
        XCTAssertEqual(sheet.backgroundColor?.alphaComponent, 0)
        XCTAssertGreaterThan(sheet.frame.width, 200)

        state.width = 300
        try await waitFor { sheet.frame.width > 300 }
        XCTAssertTrue(window.attachedSheet === sheet)

        state.childPresented = true
        try await waitFor { sheet.attachedSheet != nil }
        let child = try XCTUnwrap(sheet.attachedSheet)
        XCTAssertFalse(child.styleMask.contains(.titled))
        await Task.yield()

        state.dismissChild.send()
        try await waitFor { !state.childPresented && sheet.attachedSheet == nil && state.childDismissals == 1 }
        XCTAssertTrue(window.attachedSheet === sheet)

        state.dismissParent.send()
        try await waitFor { !state.presented && window.attachedSheet == nil && state.dismissals == 1 }
        XCTAssertTrue(window.sheets.isEmpty)
    }

    @MainActor private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition())
    }
}

@MainActor private final class SheetState: ObservableObject {
    @Published var presented = false
    @Published var childPresented = false
    @Published var width: CGFloat = 240
    let dismissParent = PassthroughSubject<Void, Never>()
    let dismissChild = PassthroughSubject<Void, Never>()
    var dismissals = 0
    var childDismissals = 0
}

private struct SheetRoot: View {
    @ObservedObject var state: SheetState

    var body: some View {
        Color.clear.frame(width: 560, height: 420)
            .remileSheet(isPresented: $state.presented, onDismiss: { state.dismissals += 1 }) {
                SheetParent(state: state)
            }
    }
}

private struct SheetParent: View {
    @ObservedObject var state: SheetState
    @RemileDismiss private var dismiss

    var body: some View {
        Text("Preferences").padding().frame(width: state.width)
            .onReceive(state.dismissParent) { _ in dismiss() }
            .remileSheet(isPresented: $state.childPresented, onDismiss: { state.childDismissals += 1 }) {
                SheetChild(state: state)
            }
    }
}

private struct SheetChild: View {
    let state: SheetState
    @RemileDismiss private var dismiss

    var body: some View {
        Text("Shortcut").padding().frame(width: 200)
            .onReceive(state.dismissChild) { _ in dismiss() }
    }
}
