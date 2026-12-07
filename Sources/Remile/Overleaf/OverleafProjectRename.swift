import Foundation

enum OverleafProjectRename {
    static func validName(_ name: String) -> Bool {
        !name.isEmpty && name.utf16.count <= 150 && name.rangeOfCharacter(from: .controlCharacters) == nil
    }

    static func path(projectID: String, name: String) throws -> String {
        guard projectID.utf8.count == 24, projectID.range(of: "^[a-f0-9]{24}$", options: .regularExpression) != nil else { throw Failure.unavailable }
        guard validName(name) else { throw Failure.invalidName }
        return "/project/" + projectID + "/rename"
    }

    enum Failure: LocalizedError {
        case unavailable, invalidName, offline, signIn, permission
        var errorDescription: String? {
            switch self {
            case .unavailable: "This Overleaf project is unavailable or busy."
            case .invalidName: "Use an Overleaf project name up to 150 characters."
            case .offline: "Connect to the internet to rename this Overleaf project."
            case .signIn: "Sign in to Overleaf to rename this project."
            case .permission: "This Overleaf account cannot rename the project."
            }
        }
    }
}
