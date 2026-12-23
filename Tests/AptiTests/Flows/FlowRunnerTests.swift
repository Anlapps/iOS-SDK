import Foundation
import Testing
@testable import Apti

@Suite struct FlowRunnerTests {
    struct Vector: Decodable {
        struct Step: Decodable {
            let tap: String?
            let input: String?
            let text: String?
        }

        struct Ending: Decodable {
            let outcome: String
            let endedBy: String
        }

        struct Event: Decodable {
            let name: String
            let screen: String
            let properties: [String: FlowValue]
        }

        struct Expectation: Decodable {
            let screen: String
            let values: [String: FlowValue]
            let ended: Ending?
            let events: [Event]
        }

        let name: String
        let flow: String
        let products: [String: FactsFixture?]?
        let taps: [Step]
        let expect: Expectation
    }

    @Test func playsTheSharedVectors() throws {
        let vectors: [Vector] = try FlowFixtures.decode("v2/vectors")
        #expect(vectors.count == 11)
        for vector in vectors {
            let products = vector.products.map { $0.compactMapValues { $0?.facts } }
            var runner = FlowRunner(flow: try FlowFixtures.flow(vector.flow), products: products)
            var events = runner.startEvents
            for step in vector.taps {
                if let element = step.tap { events += runner.tap(element).events }
                if let element = step.input { runner.input(element, text: step.text ?? "") }
            }
            #expect(runner.state.screen == vector.expect.screen, "\(vector.name)")
            #expect(runner.state.values == vector.expect.values, "\(vector.name)")
            #expect(runner.state.ended?.name == vector.expect.ended?.endedBy, "\(vector.name)")
            #expect(events.map(\.name.rawValue) == vector.expect.events.map(\.name), "\(vector.name)")
            #expect(events.map(\.screen) == vector.expect.events.map(\.screen), "\(vector.name)")
            #expect(events.map(\.properties) == vector.expect.events.map(\.properties), "\(vector.name)")
        }
    }

    @Test func aGroupStartsOnItsDefaultOrTheFirstReturnedTile() throws {
        struct Selection: Decodable {
            struct Expected: Decodable {
                let selected: String?
            }

            let name: String
            let products: [String]
            let `default`: String?
            let returned: [String]
            let expected: Expected
        }
        for vector in try FlowFixtures.decode("selection", as: [Selection].self) where vector.default != nil {
            let flow = try Self.flow(tiles: vector.products, defaultTile: vector.default)
            let returned = Dictionary(uniqueKeysWithValues: vector.returned.map { ($0, ProductFacts.sample()) })
            let runner = FlowRunner(flow: flow, products: returned)
            #expect(runner.state.values["plans"]?.string == vector.expected.selected, "\(vector.name)")
        }
    }

    @Test func readsTheImportedFlows() throws {
        for name in FlowFixtures.importedNames {
            let flow = try FlowFixtures.flow("imported/\(name)")
            #expect(!flow.screens.isEmpty, "\(name)")
            #expect(!flow.productIds.isEmpty, "\(name)")
            let runner = FlowRunner(flow: flow, products: nil)
            #expect(runner.startEvents.first?.name == .screenView, "\(name)")
        }
    }

    @Test func skipsWhatThisBuildDoesNotKnow() throws {
        let flow = try Self.flow(json: """
        {"id":"future","type":"hologram","depth":3},
        {"id":"box","type":"stack","layout":{"direction":"vertical","alignH":"start","alignV":"start","gap":0,"wrap":true},
         "children":[],"fill":[{"type":"plasma"},{"type":"color","color":{"hex":"#ffffff"}}],
         "onTap":[{"do":"teleport"},{"do":"close"}],"glow":7}
        """)
        #expect(flow.screens[0].children.map(\.id) == ["box"])
        #expect(flow.screens[0].children[0].fill?.count == 1)
        #expect(flow.screens[0].children[0].onTap == [.close])
    }

    @Test func aPurchaseTakesTheSelectionOfTheMomentItRuns() throws {
        let flow = try Self.flow(json: """
        {"id":"buy","type":"stack","layout":{"direction":"vertical","alignH":"start","alignV":"start","gap":0},"children":[],
         "onTap":[{"do":"select","group":"plans","value":"a"},{"do":"purchase","product":{"selected":"plans"}},
                  {"do":"select","group":"plans","value":"b"}]}
        """)
        var runner = FlowRunner(flow: flow, products: nil)
        #expect(runner.tap("buy").requests == [.purchase(product: "a")])
        #expect(runner.state.values["plans"] == .string("b"))
    }

    @Test func theClosingGestureNeedsADrawnCloseButton() throws {
        let flow = try Self.flow(json: """
        {"id":"box","type":"stack","visible":{"left":{"variable":"done"},"op":"eq","right":true},
         "layout":{"direction":"vertical","alignH":"start","alignV":"start","gap":0},
         "children":[{"id":"x","type":"icon","icon":"X:bold","size":20,"onTap":[{"do":"close"}]}]},
        {"id":"finish","type":"icon","icon":"X:bold","size":20,"onTap":[{"do":"set_variable","variable":"done","value":true}]}
        """)
        var runner = FlowRunner(flow: flow, products: nil)
        #expect(!runner.drawsCloseAction)
        _ = runner.tap("finish")
        #expect(runner.drawsCloseAction)
    }

    @Test func theFlowEndsOnce() throws {
        var runner = FlowRunner(flow: try FlowFixtures.flow("paywall"), products: nil)
        #expect(runner.end(.completed(.purchase)).map(\.name) == [.flowCompleted])
        #expect(runner.end(.closed(.app)).isEmpty)
        #expect(runner.state.ended == .completed(.purchase))
    }

    static func flow(json children: String, products: [String] = []) throws -> FlowDocument {
        let listed = products.map { "\"\($0)\"" }.joined(separator: ",")
        return try JSONDecoder().decode(FlowDocument.self, from: Data("""
        {"schemaVersion":2,"start":"main","future":1,
         "screens":[{"id":"main","fill":[],"layout":{"direction":"vertical","alignH":"start","alignV":"start","gap":0},
                     "scrollable":true,"safeArea":true,"statusBar":"dark","products":[\(listed)],"children":[\(children)]}],
         "groups":[{"id":"plans","kind":"product"}],
         "styles":{"colors":[],"text":[],"fonts":[]},"variables":{},"icons":{},"translations":{},
         "locales":{"default":"en","list":["en"]}}
        """.utf8))
    }

    static func flow(tiles: [String], defaultTile: String?) throws -> FlowDocument {
        let children = tiles.map { id in
            """
            {"id":"tile_\(tiles.firstIndex(of: id) ?? 0)","type":"product","product":"\(id)","group":"plans",
             "default":\(id == defaultTile),"layout":{"direction":"vertical","alignH":"start","alignV":"start","gap":0},"children":[]}
            """
        }
        return try flow(json: children.joined(separator: ","), products: tiles)
    }
}
