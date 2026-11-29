import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

enum AppleIntelligence {
    static let presetID = "apple-intelligence"
    static let endpoint = "http://127.0.0.1/typeleast-apple-intelligence"
    static let modelID = "apple-intelligence"
    static var route: LLMRoute { LLMRoute(baseURL: endpoint, model: modelID, apiKey: "") }

    private struct Request: Decodable {
        struct Message: Decodable { let role: String; let content: String }
        let messages: [Message]
        let max_tokens: Int?
    }

    static func runWorker() async -> Int32 {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let model = SystemLanguageModel.default
            guard model.isAvailable else { return 3 }
            do {
                let request = try JSONDecoder().decode(Request.self, from: FileHandle.standardInput.readDataToEndOfFile())
                guard let prompt = request.messages.first(where: { $0.role == "user" })?.content else { return 2 }
                let instructions = request.messages.first(where: { $0.role == "system" })?.content ?? ""
                let session = LanguageModelSession(model: model, instructions: instructions)
                let cap = max(1, min(request.max_tokens ?? 1024, 2048))
                let result = try await session.respond(to: prompt,
                    options: GenerationOptions(sampling: .greedy, maximumResponseTokens: cap))
                print(result.content)
                return 0
            } catch {
                return 2
            }
        }
        #endif
        return 3
    }
}
