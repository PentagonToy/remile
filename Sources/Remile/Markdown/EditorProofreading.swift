import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

enum EditorProofreading {
    static func proofread(_ input: String) async throws -> [String] {
        let status = AppleIntelligence.status()
        guard status.ready else { throw AppleIntelligence.Failure.unavailable(status.message) }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let model = LanguageModelSession(instructions: AssistantPrompts.grammar)
            let schema = try GenerationSchema(root: DynamicGenerationSchema(arrayOf: DynamicGenerationSchema(type: String.self), minimumElements: 0, maximumElements: 3), dependencies: [])
            let result = try await model.respond(to: input, schema: schema, options: GenerationOptions(temperature: 0, maximumResponseTokens: 800))
            try Task.checkCancellation()
            return try [String](result.content)
        }
        #endif
        throw AppleIntelligence.Failure.unavailable(status.message)
    }
}
