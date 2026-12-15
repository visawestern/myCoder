import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие `WebChatSurfaceLogic`: model-aware проверки поверхности Kimi —
/// isKimiAgentModel (кейсы/регистр/пробелы/чужой vendor), isChatSurface
/// (хост, парсинг, agent-vs-chat соответствие модели), targetSurfaceURL
/// (agent-модели → /agent, прочие/не-kimi/битый URL → как есть),
/// isProductDetour (пусто/чужой хост/детур только при несоответствии).
@Suite("WebChatSurfaceLogic — поверхность Kimi vs модель")
struct WebChatSurfaceLogicTests {

    private let chat = "https://www.kimi.ai/chat"
    private let agent = "https://www.kimi.ai/agent"

    // MARK: - isKimiAgentModel

    @Test("isKimiAgentModel: точные/регистр/пробелы/чужой vendor")
    func agentModelRecognition() {
        #expect(WebChatSurfaceLogic.isKimiAgentModel("K3", vendor: .kimi))
        #expect(WebChatSurfaceLogic.isKimiAgentModel("K3 Swarm", vendor: .kimi))
        #expect(WebChatSurfaceLogic.isKimiAgentModel("k3", vendor: .kimi), "регистр не важен")
        #expect(WebChatSurfaceLogic.isKimiAgentModel("  K3 Swarm  ", vendor: .kimi), "пробелы режутся")
        #expect(!WebChatSurfaceLogic.isKimiAgentModel("K3 Pro", vendor: .kimi), "не точное совпадение")
        #expect(!WebChatSurfaceLogic.isKimiAgentModel("k2", vendor: .kimi))
        #expect(!WebChatSurfaceLogic.isKimiAgentModel("", vendor: .kimi))
        // Не-Kimi вендор: даже имя agent-модели не считается.
        #expect(!WebChatSurfaceLogic.isKimiAgentModel("K3", vendor: .custom))
    }

    // MARK: - isChatSurface

    @Test("isChatSurface: хост и соответствие поверхности модели")
    func chatSurface() {
        // Тот же хост, обычный вендор — поддерживается.
        #expect(WebChatSurfaceLogic.isChatSurface(
            urlString: "https://example.com/anything", chatURL: "https://example.com/chat",
            vendor: .custom))
        // Другой хост — нет.
        #expect(!WebChatSurfaceLogic.isChatSurface(
            urlString: "https://other.com/chat", chatURL: "https://example.com/chat",
            vendor: .custom))
        // Непарсящиеся URL — нет (guard).
        #expect(!WebChatSurfaceLogic.isChatSurface(
            urlString: "not a url", chatURL: chat, vendor: .kimi))
        #expect(!WebChatSurfaceLogic.isChatSurface(
            urlString: agent, chatURL: "::::", vendor: .kimi))

        // Kimi: Fast ↔ chat surface.
        #expect(WebChatSurfaceLogic.isChatSurface(urlString: chat, chatURL: chat,
                                                  vendor: .kimi, selectedModel: "Fast"))
        // Kimi: Fast ↔ /agent — дрейф.
        #expect(!WebChatSurfaceLogic.isChatSurface(urlString: agent, chatURL: chat,
                                                   vendor: .kimi, selectedModel: "Fast"))
        // Kimi: K3 ↔ /agent — правильно.
        #expect(WebChatSurfaceLogic.isChatSurface(urlString: agent, chatURL: chat,
                                                  vendor: .kimi, selectedModel: "K3"))
        // Kimi: K3 ↔ chat surface — дрейф.
        #expect(!WebChatSurfaceLogic.isChatSurface(urlString: chat, chatURL: chat,
                                                   vendor: .kimi, selectedModel: "K3"))
        // Пустая модель ведёт себя как Fast (не agent).
        #expect(!WebChatSurfaceLogic.isChatSurface(urlString: agent, chatURL: chat,
                                                   vendor: .kimi))
    }

    // MARK: - targetSurfaceURL

    @Test("targetSurfaceURL: agent-модели → /agent, прочие — как есть")
    func targetSurface() {
        #expect(WebChatSurfaceLogic.targetSurfaceURL(
            chatURL: chat, vendor: .kimi, selectedModel: "K3") == agent)
        #expect(WebChatSurfaceLogic.targetSurfaceURL(
            chatURL: chat, vendor: .kimi, selectedModel: "K3 Swarm") == agent)
        // Fast остаётся на chat surface.
        #expect(WebChatSurfaceLogic.targetSurfaceURL(
            chatURL: chat, vendor: .kimi, selectedModel: "Fast") == chat)
        // Не-kimi — URL не трогаем.
        #expect(WebChatSurfaceLogic.targetSurfaceURL(
            chatURL: chat, vendor: .custom, selectedModel: "K3") == chat)
        // Битый chatURL без схемы — как есть (guard).
        #expect(WebChatSurfaceLogic.targetSurfaceURL(
            chatURL: "www.kimi.ai", vendor: .kimi, selectedModel: "K3") == "www.kimi.ai")
        #expect(WebChatSurfaceLogic.targetSurfaceURL(
            chatURL: "::::", vendor: .kimi, selectedModel: "K3") == "::::")
    }

    // MARK: - isProductDetour

    @Test("isProductDetour: пусто/чужой хост/несоответствие поверхности")
    func productDetour() {
        #expect(!WebChatSurfaceLogic.isProductDetour(
            afterURL: "", chatURL: chat, vendor: .kimi, selectedModel: "Fast"),
            "пустой URL — не детур")
        #expect(!WebChatSurfaceLogic.isProductDetour(
            afterURL: "https://other.com/agent", chatURL: chat, vendor: .kimi,
            selectedModel: "Fast"),
            "смена хоста — не детур (легитимно)")
        #expect(!WebChatSurfaceLogic.isProductDetour(
            afterURL: agent, chatURL: "::::", vendor: .kimi, selectedModel: "Fast"),
            "непарсящийся chatURL — не детур")
        // Kimi: Fast оказался на /agent — детур.
        #expect(WebChatSurfaceLogic.isProductDetour(
            afterURL: agent, chatURL: chat, vendor: .kimi, selectedModel: "Fast"))
        // Kimi: Fast на chat — детура нет.
        #expect(!WebChatSurfaceLogic.isProductDetour(
            afterURL: chat, chatURL: chat, vendor: .kimi, selectedModel: "Fast"))
        // Kimi: K3 на /agent — правильно, не детур.
        #expect(!WebChatSurfaceLogic.isProductDetour(
            afterURL: agent, chatURL: chat, vendor: .kimi, selectedModel: "K3"))
        // Не-kimi — детур не определён.
        #expect(!WebChatSurfaceLogic.isProductDetour(
            afterURL: agent, chatURL: chat, vendor: .custom, selectedModel: "K3"))
    }
}