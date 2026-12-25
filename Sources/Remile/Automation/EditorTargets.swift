import Foundation

extension HomeModel {
    var automationProjectID: String { texProject.flatMap { overleaf.connection(for: $0.root) }.map { OverleafProjectID.reference($0.projectID) } ?? "" }
    var automationTarget: UUID? { if let writer { return writer.identity }; return texProject?.identity ?? (reader.url == nil ? nil : reader.identity) }
    var automationDescription: [String: Any]? {
        if let writer { return ["target": writer.identity.uuidString, "kind": "writer", "path": writer.url?.path ?? "", "dirty": writer.dirty] }
        guard let target = automationTarget else { return nil }
        return ["projectID": automationProjectID, "target": target.uuidString, "kind": texProject == nil ? "document" : "latex-local", "path": texProject?.root.path ?? reader.url?.path ?? "", "dirty": texProject?.dirty ?? reader.dirty]
    }

    func containsAutomationTarget(_ target: UUID) -> Bool {
        automationTarget == target || (libraryReader.url != nil && libraryReader.identity == target)
            || (shelter.reader.url != nil && shelter.reader.identity == target)
    }

    var automationDocuments: [[String: Any]] {
        var documents = automationDescription.map { [$0] } ?? []
        if let url = libraryReader.url {
            documents.append(["projectID": "", "target": libraryReader.identity.uuidString, "kind": "document",
                              "path": url.path, "dirty": libraryReader.dirty])
        }
        if let url = shelter.reader.url {
            documents.append(["target": shelter.reader.identity.uuidString, "kind": "shelter",
                              "path": url.path, "dirty": shelter.reader.dirty])
        }
        return documents
    }

}
