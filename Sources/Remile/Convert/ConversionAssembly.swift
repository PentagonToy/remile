import Foundation

extension ConversionBatch {
    private struct IncompleteConversion: LocalizedError {
        var errorDescription: String? { "Convert every file before combining." }
    }

    func combinedPDF(in order: [URL]) throws -> URL {
        let ready = Dictionary(uniqueKeysWithValues: items.map { ($0.input, $0) })
        let inputs = order.compactMap { ready[$0]?.output }
        guard order.count >= 2, order.count == items.count, Set(order).count == order.count, inputs.count == order.count else {
            throw IncompleteConversion()
        }
        let output = directory.appendingPathComponent("combined-" + UUID().uuidString + ".pdf")
        do {
            try DocumentTools.create(.combine, inputs: inputs, destination: output)
            try Task.checkCancellation()
            return output
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }
}
