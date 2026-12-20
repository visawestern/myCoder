import Foundation
import Testing
@testable import MyCoderCore

@Suite("Сохранение вложенных расширений при разборе ответа провайдера")
struct ChatCompletionToolCallExtraTests {
    @Test("В delta и message расширения function не теряются и не становятся аргументами",
          arguments: ["delta", "message"])
    func keepsFunctionMetadataOnlyInDecodedModel(container: String) throws {
        let body = #"""
        {"choices":[{"\#(container)":{"role":"assistant","tool_calls":[{
          "index":0,"id":"call_fixture","type":"function","outer_meta":["outside",null],
          "function":{"name":"fixture_lookup","arguments":{"key":"0012","flag":"true","optional":null},
                      "vendor_meta":{"enabled":true,"nested":[1.5,"[1,2]",{"label":"Пример 例"}]},
                      "vendor_null":null}
        }]}}]}
        """#
        let response = try ChatCompletionChunk.decode(Data(body.utf8))
        let choice = try #require(response.choices.first)
        let message = try #require(container == "delta" ? choice.delta : choice.message)
        let call = try #require(message.toolCalls.first)
        let functionMetadata: [String: JSONValue] = [
            "vendor_meta": ["enabled": true, "nested": [1.5, "[1,2]", ["label": "Пример 例"]]],
            "vendor_null": .null
        ]
        #expect(call.functionExtra == functionMetadata)
        #expect(call.extra == ["outer_meta": ["outside", .null]])
        #expect(call.id == "call_fixture")
        #expect(call.index == 0)
        #expect(call.name == "fixture_lookup")
        #expect(call.type == "function")

        let arguments = try #require(call.arguments)
        let value = try JSONValue.decode(Data(arguments.utf8))
        #expect(value == ["key": "0012", "flag": "true", "optional": .null])
        var accumulator = NativeToolCallAccumulator()
        accumulator.ingest([call])
        #expect(accumulator.completeCalls() == [
            NativeToolCall(id: "call_fixture", name: "fixture_lookup", arguments: arguments)
        ])
    }

    @Test("Диагностическое расширение не меняет прежнее равенство кусков вызова")
    func equalityStaysCompatible() throws {
        let left = try #require(ToolCallDelta(json: [
            "id": "same", "function": ["name": "fixture_lookup", "extra_hint": "left"]
        ]))
        let right = try #require(ToolCallDelta(json: [
            "id": "same", "function": ["name": "fixture_lookup", "extra_hint": "right"]
        ]))
        var changedName = right
        changedName.name = "different"
        var changedOuterMetadata = right
        changedOuterMetadata.extra["outer_meta"] = true
        #expect(left == right)
        #expect(left != changedName)
        #expect(left != changedOuterMetadata)
    }

    @Test("Неверные формы не превращаются в вызов инструмента")
    func invalidShapesDoNotProduceCallableData() throws {
        #expect(ToolCallDelta(json: .string("not an object")) == nil)
        #expect(throws: DecodingError.self) { try ChatCompletionChunk.decode(Data("[]".utf8)) }
        for malformed: JSONValue in [.null, "not an object", [true]] {
            let call = try #require(ToolCallDelta(json: ["id": "bad", "function": malformed]))
            #expect(call.name == nil)
            #expect(call.arguments == nil)
            #expect(call.functionExtra.isEmpty)
            var accumulator = NativeToolCallAccumulator()
            accumulator.ingest([call])
            #expect(accumulator.completeCalls().isEmpty)
        }
    }
}
