import K10sCore
import XCTest

private func codec<T: Codable>(_ type: T.Type) -> (Data) throws -> Data {
    { try JSONEncoder().encode(try JSONDecoder().decode(type, from: $0)) }
}

/// Every golden file in internal/engine/testdata/protocol must decode into its
/// Swift type and encode back to the same JSON.
final class ProtocolTests: XCTestCase {
    private let types: [String: (Data) throws -> Data] = [
        "contexts.changed.event.json": codec(ContextsChanged.self),
        "contexts.list.result.json": codec(ContextsListResult.self),
        "envelope.event.json": codec(Event.self),
        "envelope.request.json": codec(Request.self),
        "envelope.response.error.json": codec(Response.self),
        "envelope.response.result.json": codec(Response.self),
        "logs.end.error.event.json": codec(End.self),
        "logs.end.event.json": codec(End.self),
        "logs.lines.event.json": codec(Lines.self),
        "logs.lines.pod.event.json": codec(Lines.self),
        "logs.pods.event.json": codec(Pods.self),
        "logs.subscribe.params.json": codec(LogsSubscribeParams.self),
        "logs.subscribeParent.params.json": codec(LogsSubscribeParentParams.self),
        "object.describe.params.json": codec(ObjectParams.self),
        "object.describe.result.json": codec(TextResult.self),
        "object.events.params.json": codec(ObjectEventsParams.self),
        "object.events.result.json": codec(ObjectEventsResult.self),
        "object.yaml.params.json": codec(ObjectParams.self),
        "object.yaml.result.json": codec(TextResult.self),
        "object.children.params.json": codec(ObjectParams.self),
        "object.children.result.json": codec(ChildrenResult.self),
        "table.subscribe.filters.params.json": codec(TableSubscribeParams.self),
        "pod.containers.params.json": codec(PodContainersParams.self),
        "pod.containers.result.json": codec(PodContainersResult.self),
        "resources.list.params.json": codec(ResourcesListParams.self),
        "resources.list.result.json": codec(ResourcesListResult.self),
        "subscribe.result.json": codec(SubscribeResult.self),
        "table.context.state.event.json": codec(ContextStateChange.self),
        "table.context.state.live.event.json": codec(ContextStateChange.self),
        "table.delete.event.json": codec(Delete.self),
        "table.snapshot.event.json": codec(Snapshot.self),
        "table.subscribe.all.params.json": codec(TableSubscribeParams.self),
        "table.subscribe.params.json": codec(TableSubscribeParams.self),
        "table.upsert.event.json": codec(Upsert.self),
        "object.delete.params.json": codec(ObjectParams.self),
        "overview.subscribe.params.json": codec(OverviewSubscribeParams.self),
        "overview.summary.event.json": codec(Summary.self),
        "overview.summary.failing.event.json": codec(Summary.self),
        "object.replace.params.json": codec(ReplaceParams.self),
        "object.replace.result.json": codec(ReplaceResult.self),
        "table.forbidden.event.json": codec(Forbidden.self),
        "workload.restart.params.json": codec(ObjectParams.self),
        "workload.scale.params.json": codec(ScaleParams.self),
        "unsubscribe.params.json": codec(UnsubscribeParams.self),
    ]

    func testGoldenFilesRoundTrip() throws {
        // macos/K10s/Tests/K10sTests/ProtocolTests.swift -> repository root.
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let dir = root.appendingPathComponent("internal/engine/testdata/protocol")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasSuffix(".json") }
            .sorted()
        XCTAssertFalse(names.isEmpty, "no golden files in \(dir.path)")
        for name in names {
            guard let roundTrip = types[name] else {
                XCTFail("golden file \(name) has no Swift type")
                continue
            }
            let golden = try Data(contentsOf: dir.appendingPathComponent(name))
            let again = try roundTrip(golden)
            let a = try XCTUnwrap(JSONSerialization.jsonObject(with: golden) as? NSDictionary, name)
            let b = try XCTUnwrap(JSONSerialization.jsonObject(with: again) as? NSDictionary, name)
            XCTAssertEqual(a, b, name)
        }
    }

    private func golden(_ name: String) throws -> Data {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        return try Data(contentsOf: root.appendingPathComponent("internal/engine/testdata/protocol/\(name)"))
    }

    func testParentLogsEvents() throws {
        XCTAssertNil(try JSONDecoder().decode(Lines.self, from: golden("logs.lines.event.json")).pod)
        let l = try JSONDecoder().decode(Lines.self, from: golden("logs.lines.pod.event.json"))
        XCTAssertEqual(l.pod, "web-7d9f-x2k")
        XCTAssertEqual(l.lines, ["[app] hello", "[sidecar] ready"])
        let p = try JSONDecoder().decode(Pods.self, from: golden("logs.pods.event.json"))
        XCTAssertEqual(p.total, 140)
        XCTAssertEqual(p.pods.map(\.state), ["streaming", "ended"])
        XCTAssertNil(p.pods[0].error)
        XCTAssertEqual(p.pods[1].error, "container is waiting to start")
    }
}
