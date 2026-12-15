import Foundation
import FoundationModels

// The Mac's own model (Apple Intelligence) for work that never needs to leave the machine:
// the nightly knowledge digests, the writing-style study, notification triage. Claude stays the
// agent that talks and acts. When Apple Intelligence is off, or the user turns this off, those
// jobs go to Claude as before, and only that night's new items are sent.
enum LocalModel {
    static var preferred: Bool {
        get { UserDefaults.standard.object(forKey: "localModel") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "localModel") }
    }

    static var available: Bool {
        if #available(macOS 26, *), case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    static var status: String {
        guard #available(macOS 26, *) else { return "Needs macOS 26." }
        switch SystemLanguageModel.default.availability {
        case .available: return "The on-device model is ready."
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: return "This Mac can't run Apple Intelligence."
            case .appleIntelligenceNotEnabled: return "Turn on Apple Intelligence in System Settings to use it."
            case .modelNotReady: return "Apple Intelligence is still downloading its model."
            @unknown default: return "The on-device model isn't available."
            }
        }
    }

    // One answer from the on-device model. Its window is small (about 4,000 tokens in and out),
    // so callers keep the input short; anything the model's guardrails refuse comes back nil and
    // the caller falls through to Claude.
    static func ask(system: String, user: String) async -> String? {
        guard preferred, available, #available(macOS 26, *) else { return nil }
        let session = LanguageModelSession(instructions: system)
        do {
            return try await session.respond(to: user).content
        } catch {
            log("local model: \(error)")
            return nil
        }
    }
}

// Summaries and distillation: the on-device model when it's there and the input fits, else Claude.
func summarise(system: String, user: String, maxTokens: Int = 900) async -> String? {
    if user.count < 9000, let out = await LocalModel.ask(system: system, user: user), out.count > 10 {
        log("summarise: on-device model (\(user.count) chars in, \(out.count) out)")
        return out
    }
    log("summarise: Claude (\(user.count) chars in)")
    return await askClaude(system: system, user: user, maxTokens: maxTokens)
}
