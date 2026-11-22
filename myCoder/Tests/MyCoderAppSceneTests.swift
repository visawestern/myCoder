import AppKit
import SwiftUI
import Testing
@testable import myCoder

/// Покрытие `MyCoderApp.body` (Scene + CommandGroup/CommandMenu) без запуска
/// настоящего NSApplication: обращение к `body` строит Scene-дерево и
/// замыкания команд, не монтируя WindowGroup (onAppear не срабатывает).
@MainActor
@Suite("MyCoderApp — Scene и команды меню")
struct MyCoderAppSceneTests {
    @Test("MyCoderApp.body строится без запуска NSApplication")
    func sceneBodyBuilds() {
        let app = MyCoderApp()
        _ = app.body
    }

    @Test("Scene доступен повторно (instance не одноразовый)")
    func sceneBodyTwice() {
        let app = MyCoderApp()
        _ = app.body
        _ = app.body
    }
}
