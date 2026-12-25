import SwiftUI

struct OverleafProjectIDButton: View {
    let project: OverleafConnection
    var body: some View {
        Button("Copy project ID") { Self.copyID(project) }
    }

    static func copyID(_ project: OverleafConnection) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(OverleafProjectID.reference(project.projectID), forType: .string)
    }
}
