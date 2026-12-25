import Foundation

struct TeXWorkspaceLayout {
    let width: CGFloat
    let filesRequested: Bool

    var canDockFiles: Bool { width >= 980 }
    var showsFileColumn: Bool { canDockFiles && filesRequested }
    var showsSplit: Bool { width >= 760 }
    var inspectorWidth: CGFloat { min(510, max(320, width * (showsFileColumn ? 0.31 : 0.38))) }
}
