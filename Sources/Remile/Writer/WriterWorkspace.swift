import SwiftUI
import AppKit

struct WriterWorkspace: View {
    @ObservedObject var model: WriterModel
    let goHome: () -> Void
    @StateObject private var state = Presentation()
    @State private var documentFocused = false
    @Environment(\.workspaceForeground) private var workspaceForeground
    @Environment(\.workspaceVisualTheme) private var theme
    @AppStorage("editor.spellcheck") private var spelling = true
    @RemileMotionDisabled private var reduceMotion
    private enum ToolPage: String, CaseIterable { case format = "Format", page = "Page" }
    private enum ShapeChoice: String, CaseIterable {
        case line = "Line", rectangle = "Rectangle"
    }
    private enum ZoomChoice: Hashable {
        case fitPage, fitHeight, fitWidth, scale(Double)

        static let options: [Self] = [.fitPage, .fitHeight, .fitWidth] + [0.5, 0.75, 1, 1.25, 1.5, 2].map(Self.scale)

        var title: String {
            switch self {
            case .fitPage: "Fit"
            case .fitHeight: "Fit height"
            case .fitWidth: "Fit width"
            case .scale(let scale): "\(Int((scale * 100).rounded()))%"
            }
        }
    }
    private final class Presentation: ObservableObject {
        @Published var formula = false
        @Published var latex = ""
        @Published var tools = true
        @Published var colours = false
        @Published var toolPage = ToolPage.format
        @Published var shapes = false
        @Published var zoomChoices = false
        @Published var optionMenu: String?
    }
    var body: some View {
        VStack(spacing: 0) {
            toolbar
            WorkspaceRule()
            GeometryReader { geometry in
                ReaderSplit(isPresented: state.tools, animatesResizing: false, initial: min(320, max(250, geometry.size.width * 0.22)), minimum: 250, maximum: 340, minimumContent: 380, label: "writer tools", paneSurface: RemileStyle.sidebar, contentSurface: RemileStyle.background,
                            dividerToolbars: (DocumentTabMetrics.height, DocumentTabMetrics.height),
                            dividerToolbarFocus: (false, workspaceForeground && documentFocused), overlaysBoundary: true, pane: {
                    tools.opacity(state.tools ? 1 : 0)
                        .animation(reduceMotion ? nil : RemileMotion.panel, value: state.tools)
                }, content: { document })
            }
            WorkspaceRule()
            HStack {
                Text("\(model.pages) \(model.pages == 1 ? "page" : "pages")"); Spacer()
                if model.loading { RemileProgress().controlSize(.mini); Text("Opening…") }
                if model.rendering { RemileProgress().controlSize(.mini); Text("Setting the equation…") }
                if let error = model.error { Text(error).foregroundStyle(RemileStyle.warning).fixedSize(horizontal: false, vertical: true); Button { model.error = nil } label: { SymbolIcon(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("Dismiss message") }
                CopilotCompletionButton()
                ReaderThemeButton()
            }.font(theme.controlFont).padding(.horizontal, 12).frame(minHeight: 32).background(theme.toolbar)
        }.font(RemileType.control).background(RemileStyle.background).tint(RemileStyle.accent)
            .background(WindowResponderObserver { responder in
                let focused = model.canvas.map { canvas in responder === canvas || responder?.isDescendant(of: canvas) == true } ?? false
                if documentFocused != focused { documentFocused = focused }
            })
            .remileModal(presented: state.formula) { _ in formula }
            .onChange(of: theme) { state.shapes = false; state.zoomChoices = false; state.optionMenu = nil }
            .onChange(of: workspaceForeground) { _, visible in
                if !visible { state.shapes = false; state.zoomChoices = false; state.optionMenu = nil }
            }
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
                Task { @MainActor in model.canvas?.refreshCompletion() }
            }
            .onReceive(AIUsage.shared.$online.combineLatest(NetworkAccessState.shared.$offline)) { _ in
                Task { @MainActor in model.canvas?.refreshCompletion() }
            }
    }
    private var toolbar: some View {
            HStack(spacing: RemileControl.spacing) {
                WorkspaceBackButton(title: "Back to Home", action: goHome)
                Button { state.tools.toggle() } label: { SymbolIcon(systemName: "sidebar.left") }
                    .buttonStyle(RemileToolStyle()).foregroundStyle(state.tools ? RemileStyle.accent : RemileStyle.ink)
                    .remileHelp("Show or hide formatting tools").accessibilityLabel("Formatting tools")
                    .accessibilityAddTraits(state.tools ? .isSelected : [])
                Text(model.title).font(RemileType.heading).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if model.dirty { Text("Edited").font(RemileType.small).foregroundStyle(RemileStyle.secondaryInk) }
                WorkspaceRule(vertical: true).frame(height: 17)
                HStack(spacing: RemileControl.spacing) {
                    Button { model.undo.undo(); model.revisionChanged() } label: { SymbolIcon(systemName: "arrow.uturn.backward") }
                        .disabled(!model.undo.canUndo).accessibilityLabel("Undo").remileHelp("Undo")
                    Button { model.undo.redo(); model.revisionChanged() } label: { SymbolIcon(systemName: "arrow.uturn.forward") }
                        .disabled(!model.undo.canRedo).accessibilityLabel("Redo").remileHelp("Redo")
                }.buttonStyle(RemileToolStyle()).foregroundStyle(RemileStyle.ink).padding(.leading, 4)

                Spacer(minLength: 4)
                Button { model.open() } label: { SymbolIcon(systemName: "folder") }.buttonStyle(RemileToolStyle()).foregroundStyle(RemileStyle.ink).remileHelp("Open a DOCX document").accessibilityLabel("Open document")
                Button { model.save() } label: { DocumentActionIcon(action: .save) }.buttonStyle(RemileToolStyle()).foregroundStyle(RemileStyle.ink).accessibilityLabel("Save").remileHelp("Save changes · ⌘S")
                    .contextMenu { Button("Save As…") { model.saveAs() } }
                Button { model.exportCopy() } label: { DocumentActionIcon(action: .export) }.buttonStyle(RemileToolStyle()).foregroundStyle(RemileStyle.ink).accessibilityLabel("Export").remileHelp("Create a separate PDF or DOCX copy.")
            }.font(RemileType.control).padding(.horizontal, DocumentTabMetrics.inset)
                .frame(height: DocumentTabMetrics.height).background(theme.toolbar)
    }
    private func formatting<Value>(_ key: ReferenceWritableKeyPath<WriterModel, Value>) -> Binding<Value> {
        Binding(get: { model[keyPath: key] }, set: { model[keyPath: key] = $0; model.format() })
    }
    private var tools: some View {
        VStack(spacing: 0) {
            WorkspaceTabs(title: "Writer tools", selection: $state.toolPage, options: ToolPage.allCases, label: \.rawValue)
                .padding(.horizontal, DocumentTabMetrics.inset)
                .frame(maxWidth: .infinity, alignment: .leading).background(theme.toolbar)
            WorkspaceRule()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if state.toolPage == .page {
                        WriterPageControls(model: model)
                        section("Editor")
                        Toggle("Check spelling", isOn: $spelling)
                        EditorDictionaryRow()
                    } else {
                        formatTools
                        insertTools.padding(.top, 8)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 14).padding(.trailing, 28).padding(.vertical, 14)
            }.scrollBounceBehavior(.basedOnSize)
        }.font(theme.controlFont).controlSize(.regular).foregroundStyle(RemileStyle.ink).background(theme.pane)
    }
    private var selectionTitle: String {
        switch model.selectedObject?.kind {
        case .line: "Line"
        case .rectangle: "Text box"
        case .table: "Table"
        case .image: "Image"
        case nil: "Text"
        }
    }
    @ViewBuilder private var formatTools: some View {
        HStack {
            Text(selectionTitle).font(RemileType.caption.weight(.semibold))
            Spacer()
            if model.selectedObject != nil {
                Button(role: .destructive) { model.deleteShape() } label: { SymbolIcon(systemName: "trash") }
                    .buttonStyle(.plain).accessibilityLabel("Delete object").remileHelp("Delete object")
            }
        }
        if let object = model.selectedObject {
            if object.kind == .image {
                SymbolLabel("Move freely on the page.", systemImage: "arrow.up.and.down.and.arrow.left.and.right")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("Drag a corner to resize.").font(RemileType.caption).foregroundStyle(.secondary)
            } else {
                if object.kind == .table {
                    VStack(spacing: 12) {
                        Stepper("Rows: \(object.rows)", value: Binding(get: { object.rows }, set: { model.resizeTable(rows: $0, columns: object.columns) }), in: 1...12)
                        Stepper("Columns: \(object.columns)", value: Binding(get: { object.columns }, set: { model.resizeTable(rows: object.rows, columns: $0) }), in: 1...12)
                    }
                }
                if object.kind != .line {
                    section("Text")
                    typography
                    colourTools
                    section("Paragraph")
                    paragraphTools
                }
                VStack(alignment: .leading, spacing: 12) {
                    HStack { Text(object.kind == .table ? "Border" : "Stroke"); Spacer(); Stepper(value: formatting(\.lineWidth), in: 0.5...6, step: 0.5) { Text(String(format: "%g pt", model.lineWidth)).monospacedDigit() } }
                    if object.kind == .line {
                        arrowPicker("Start", key: \.startArrow)
                        arrowPicker("End", key: \.endArrow)
                    } else if object.kind == .rectangle { Toggle("Fill", isOn: formatting(\.fill))
                        if model.fill {
                            ColorPicker("Fill colour", selection: Binding(get: { Color(nsColor: WriterPalette.colour(model.fillColour).withAlphaComponent(model.fillOpacity)) }, set: { let colour = NSColor($0); model.fillColour = WriterPalette.hex(colour); model.fillOpacity = colour.alphaComponent; model.format() }), supportsOpacity: true)
                        } }
                }.padding(.top, object.kind == .line ? 0 : 8)
                if object.kind == .line { colourTools }
                if object.kind != .line {
                    Text(object.kind == .table ? "Double-click a cell to write." : "Double-click to write inside.")
                        .font(RemileType.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            objectLayout
        } else { typography; colourTools; section("Paragraph"); paragraphTools }
    }
    private var objectLayout: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Text wrap", isOn: Binding(get: { model.selectedObject?.wrapsText == true }, set: { value in
                if var item = model.selectedObject { item.wrapsText = value; model.update(item) }
            }))
            Toggle("Lock position", isOn: Binding(get: { model.selectedObject?.locked == true }, set: { value in
                if var item = model.selectedObject { item.locked = value; model.update(item) }
            }))
        }.padding(.top, 8)
    }
    private var typography: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: RemileControl.spacing) {
                optionPicker(WriterOptions.fonts, selected: model.font.rawValue, label: "Font") { value in
                    guard let font = WriterFont(rawValue: value) else { return }
                    model.font = font; model.format()
                }
                HStack(spacing: 2) {
                    TextField("Font size", value: Binding(get: { model.size }, set: { model.size = min(72, max(6, $0)); model.format() }), format: .number.precision(.fractionLength(0...1)))
                        .textFieldStyle(.plain).multilineTextAlignment(.center).frame(width: 34).accessibilityLabel("Font size in points")
                    Stepper("Font size", value: formatting(\.size), in: 6...72).labelsHidden().fixedSize()
                }.padding(.horizontal, 6).frame(height: 28).background(theme.field, in: RoundedRectangle(cornerRadius: theme.controlRadius))
            }
            HStack(spacing: 4) {
                traitButton("Bold", icon: "bold", active: model.bold) { model.bold.toggle(); model.format() }
                traitButton("Italic", icon: "italic", active: model.italic) { model.italic.toggle(); model.format() }
            }
        }
    }
    private var paragraphTools: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    alignButton(.left, icon: "text.alignleft", title: "Align left")
                    alignButton(.center, icon: "text.aligncenter", title: "Centre")
                    alignButton(.right, icon: "text.alignright", title: "Align right")
                    alignButton(.justified, icon: "text.justify", title: "Justify")
                }
            }
            if model.selectedObject == nil {
                HStack(spacing: 12) {
                    SymbolIcon(systemName: "arrow.up.and.down.text.horizontal").frame(width: 20).accessibilityLabel("Line spacing").remileHelp("Line spacing")
                    optionPicker(WriterOptions.spacing, selected: String(format: "%g", model.leading), label: "Line spacing") { value in
                        guard let spacing = Double(value) else { return }
                        model.leading = spacing; model.format()
                    }
                }
                HStack(spacing: 12) {
                    SymbolIcon(systemName: "list.bullet").frame(width: 20).accessibilityHidden(true)
                    optionPicker(WriterOptions.lists, selected: model.list.rawValue, label: "List style") { value in
                        if let style = WriterList(rawValue: value) { model.applyList(style) }
                    }
                }
            }
        }
    }
    private func arrowPicker(_ title: String, key: ReferenceWritableKeyPath<WriterModel, WriterObject.Arrow>) -> some View {
        LabeledContent(title) {
            RemileMenuPicker(title: title, value: model[keyPath: key].rawValue, selection: formatting(key),
                             options: WriterObject.Arrow.allCases, label: \.rawValue)
        }
    }

    private func optionPicker(_ options: [RemileOption], selected: String, label: String, select: @escaping (String) -> Void) -> some View {
        let current = options.first { $0.id == selected }
        let shown = Binding(get: { state.optionMenu == label }, set: { state.optionMenu = $0 ? label : nil })
        return Button { shown.wrappedValue.toggle() } label: {
            RemileMenuLabel {
                Text(current?.title ?? selected)
                    .font(current?.font.map { .custom($0, size: 13) } ?? theme.controlFont)
                    .frame(maxWidth: .infinity, alignment: .leading).lineLimit(1)
            }
        }.buttonStyle(RemilePressStyle())
            .background {
                RemileDropdownPanel(isPresented: shown) {
                    RemileMenuChoices(title: label, selection: current, options: options,
                                       label: { option in option.sample.map { $0 + "  " + option.title } ?? option.title },
                                       hint: nil,
                                       choose: { shown.wrappedValue = false; select($0.id) },
                                       dismiss: { shown.wrappedValue = false },
                                       rowFont: { $0.font.map { .custom($0, size: 13) } ?? theme.controlFont },
                                       separatorBefore: \.separator)
                }.allowsHitTesting(false).accessibilityHidden(true)
            }.accessibilityLabel(label).accessibilityValue(current?.title ?? selected).remileHelp(label)
    }
    private func traitButton(_ title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        traitButton(title, active: active, action: action) { SymbolIcon(systemName: icon) }
    }
    private func traitButton<Icon: View>(_ title: String, active: Bool, action: @escaping () -> Void,
                                        @ViewBuilder icon: () -> Icon) -> some View {
        Button(action: action) {
            icon().frame(maxWidth: .infinity).frame(height: 28)
                .background(active ? RemileStyle.accent.opacity(0.20) : theme.field, in: RoundedRectangle(cornerRadius: theme.controlRadius))
                .foregroundStyle(active ? RemileStyle.accent : RemileStyle.ink)
                .contentShape(Rectangle())
        }.buttonStyle(RemileCompactToolStyle()).accessibilityLabel(title).accessibilityAddTraits(active ? .isSelected : []).remileHelp(title)
    }
    private func alignButton(_ value: NSTextAlignment, icon: String, title: String) -> some View {
        traitButton(title, icon: icon, active: model.alignment == value.rawValue) { model.alignment = value.rawValue; model.format() }
    }
    private var colourTools: some View {
        DisclosureGroup(isExpanded: $state.colours) {
            VStack(alignment: .leading, spacing: 14) {
                RemileMenuPicker(title: "Palette", value: model.palette.rawValue, selection: $model.palette,
                                 options: WriterPalette.allCases, label: \.rawValue)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 7), spacing: 12) {
                    ForEach(model.palette.colours, id: \.self) { hex in
                        Button { model.colour = hex; model.format() } label: {
                            RoundedRectangle(cornerRadius: theme.controlRadius).fill(Color(nsColor: WriterPalette.colour(hex))).frame(width: 21, height: 21)
                                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(model.colour == hex ? RemileStyle.accent : Color.gray.opacity(0.4), lineWidth: model.colour == hex ? 2.5 : 0.5))
                        }.buttonStyle(.plain).accessibilityLabel(String(format: "Colour #%06X", hex)).remileHelp(String(format: "#%06X", hex))
                    }
                }
                ColorPicker("Custom", selection: Binding(get: { Color(nsColor: WriterPalette.colour(model.colour)) }, set: { model.colour = WriterPalette.hex(NSColor($0)); model.format() }), supportsOpacity: false)
            }.padding(.top, 14)
        } label: {
            HStack { Text("Colour"); Spacer(); RoundedRectangle(cornerRadius: theme.controlRadius).fill(Color(nsColor: WriterPalette.colour(model.colour))).frame(width: 18, height: 18).overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(.secondary.opacity(0.4), lineWidth: 0.5)) }
        }
    }
    private func section(_ title: String) -> some View {
        Text(title).font(RemileType.caption.weight(.semibold)).padding(.top, 8)
    }
    private var insertTools: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Insert").font(RemileType.caption.weight(.semibold))
            HStack(spacing: RemileControl.spacing) {
                shapesButton
                traitButton("Insert equation", active: state.formula, action: { state.formula = true }) {
                    ActionArtwork(.equation)
                }.disabled(model.rendering)
                traitButton("Image", icon: "photo", active: false) { model.chooseImage() }
                traitButton("Table", icon: "tablecells", active: false) { model.add(.table) }
            }
        }
    }
    @ViewBuilder private var shapesButton: some View {
        let button = traitButton("Shapes", icon: "square.on.circle", active: state.shapes) { state.shapes.toggle() }
        if theme == .retro {
            button.background {
                RemileDropdownPanel(isPresented: $state.shapes) {
                    RemileMenuChoices(title: "Shapes", selection: nil, options: ShapeChoice.allCases,
                                       label: \.rawValue, hint: nil, choose: { shape in
                        state.shapes = false
                        model.add(shape == .line ? .line : .rectangle)
                    }, dismiss: { state.shapes = false })
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
        } else {
            button.remilePopover(isPresented: $state.shapes, dismissOnTriggerClick: true) {
                VStack(alignment: .leading, spacing: 4) {
                    shapeChoice("Line", icon: "line.diagonal") { model.add(.line) }
                    shapeChoice("Rectangle", icon: "rectangle") { model.add(.rectangle) }
                }.padding(10).frame(width: 170)
            }
        }
    }
    private func shapeChoice(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button { state.shapes = false; action() } label: { SymbolLabel(title, systemImage: icon).frame(maxWidth: .infinity, alignment: .leading) }.buttonStyle(RemileToolStyle())
    }
    private var document: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Spacer()
                Button { model.setZoom(model.zoom - 0.1) } label: { SymbolIcon(systemName: "minus") }.disabled(model.zoom <= 0.25).accessibilityLabel("Zoom out")
                zoomPicker
                Button { model.setZoom(model.zoom + 0.1) } label: { SymbolIcon(systemName: "plus") }.disabled(model.zoom >= 2).accessibilityLabel("Zoom in")
                Button("Fit") { model.fitPage() }.remileHelp("Fit page to available space")
            }.buttonStyle(RemileCompactToolStyle()).font(RemileType.small).padding(.horizontal, DocumentTabMetrics.inset)
                .frame(maxWidth: .infinity).frame(height: DocumentTabMetrics.height)
                .background { WorkspaceFocusBar(focused: workspaceForeground && documentFocused) }
            WorkspaceRule()
            WriterSurface(model: model).allowsHitTesting(!model.loading)
        }
    }
    private var zoomPicker: some View {
        let choice = ZoomChoice.scale(model.zoom)
        let zoomLabel = choice.title
        return Button { state.zoomChoices.toggle() } label: {
            RemileMenuLabel { Text(zoomLabel).monospacedDigit() }
        }.buttonStyle(RemilePressStyle())
            .background {
                RemileDropdownPanel(isPresented: $state.zoomChoices) {
                    RemileMenuChoices(title: "Zoom", selection: ZoomChoice.options.contains(choice) ? choice : nil,
                                      options: ZoomChoice.options, label: \.title, hint: nil,
                                      choose: { state.zoomChoices = false; changeZoom($0) },
                                      dismiss: { state.zoomChoices = false }, separatorBefore: { $0 == .scale(0.5) })
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
            .fixedSize().accessibilityLabel("Zoom").accessibilityValue(zoomLabel).remileHelp("Zoom")
    }

    private func changeZoom(_ choice: ZoomChoice) {
        switch choice {
        case .fitPage: model.fitPage()
        case .fitHeight: model.fitPage(.height)
        case .fitWidth: model.fitWidth()
        case .scale(let scale): model.setZoom(scale)
        }
    }
    private var formula: some View {
        WriterLaTeXSheet(source: $state.latex, cancel: { state.formula = false }) { source in
            state.formula = false
            Task { await model.insertFormula(source) }
        }
    }
}
