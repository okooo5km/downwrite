import XCTest
@testable import DownwriteDiagrams

/// Step 1 of the native Mermaid change: the vendored beautiful-mermaid pipeline,
/// laid out through the dagre adapter, draws each of its six diagram types.
final class VendoredRenderTests: XCTestCase {
    static let sources: [(name: String, source: String)] = [
        ("flowchart", """
        flowchart LR
            subgraph Frontend
                A[Browser] --> B[React app]
            end
            subgraph Backend
                C[API] --> D[(Postgres)]
                C --> E[Cache]
            end
            B -->|HTTPS| C
            E --> B
        """),
        ("state", """
        stateDiagram-v2
            [*] --> Idle
            Idle --> Running : start
            state Running {
                [*] --> Loading
                Loading --> Ready : loaded
                Ready --> Loading : reload
            }
            Running --> Paused : pause
            Paused --> Running : resume
            Running --> [*] : stop
        """),
        ("sequence", """
        sequenceDiagram
            participant A as Alice
            participant B as Bob
            participant C as Carol
            A->>+B: Hello Bob
            B->>+C: Ask Carol
            C-->>B: Answer
            Note over A,B: A note
            loop Every minute
                A->>B: ping
            end
            alt ok
                B->>A: pong
            else fail
                B-xA: error
            end
        """),
        ("class", """
        classDiagram
            class Animal {
                +String name
                +makeSound() void
            }
            class Dog {
                +fetch() void
            }
            class Owner {
                +adopt(Animal a) bool
            }
            Animal <|-- Dog
            Owner "1" --> "*" Animal : owns
        """),
        ("er", """
        erDiagram
            CUSTOMER ||--o{ ORDER : places
            ORDER ||--|{ LINE_ITEM : contains
            CUSTOMER {
                string name
                string email PK
            }
            ORDER {
                int id PK
            }
        """),
        ("xychart", """
        xychart-beta
            title "Sales Revenue"
            x-axis [jan, feb, mar, apr, may]
            y-axis "Revenue" 0 --> 1000
            bar [500, 600, 750, 820, 950]
            line [400, 550, 700, 800, 900]
            line [300, 350, 380, 420, 480]
        """),
    ]

    func testEachInheritedTypeRendersAnSVG() throws {
        for (name, source) in Self.sources {
            let svg = try renderMermaidSVG(source)
            XCTAssertTrue(svg.hasPrefix("<svg"), "\(name) does not start with <svg: \(svg.prefix(80))")
            XCTAssertTrue(svg.contains("</svg>"), "\(name) is not closed")
        }
    }

    func testTheSameSourceGivesTheSameSVGTwice() throws {
        for (name, source) in Self.sources {
            let first = try renderMermaidSVG(source)
            let second = try renderMermaidSVG(source)
            XCTAssertEqual(first, second, "\(name) differs between two renders in one process")
        }
    }

    /// The paths whose iteration order was fixed are reached by these sources:
    /// sequence activations left open at the end (two actors' stacks, the
    /// `activationStacks` loop; this source uses the `->>+` / `->>-` suffixes, and
    /// `NativeMermaidTests` the `activate X` lines) and xychart dots (sparse lines).
    func testTheReorderedPathsAreExercised() throws {
        let lines = LayoutScene.lines(Self.sources[2].source)
        let sequence = try layoutSequenceDiagram(try parseSequenceDiagram(lines), RenderOptions())
        XCTAssertEqual(sequence.activations.count, 2)
        let chart = try renderMermaidSVG(Self.sources[5].source)
        XCTAssertEqual(chart.components(separatedBy: "r=\"5\"").count - 1, 10)  // the dots (r 5; grid dots are r 1.5)
    }

    /// The flowchart's sibling subgraphs go through the adapter's compound path.
    func testSubgraphMembersAreLaidOutInsideTheirGroups() throws {
        let graph = try parseMermaid(Self.sources[0].source)
        let positioned = try layoutGraphSync(graph, RenderOptions())
        let nodes = positioned.flowchartNodes ?? []
        let groups = positioned.flowchartGroups ?? []
        XCTAssertEqual(nodes.count, 5)
        XCTAssertEqual(groups.count, 2)
        for node in nodes {
            XCTAssertTrue(node.x.isFinite && node.y.isFinite, "\(node.id) has no position")
        }
    }
}
