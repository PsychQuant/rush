// Sources/Rush/Server.swift
import Foundation
import CheMCPKit

enum TransportServer {
    /// Serves standard input and output until the input ends, and then ends the process.
    static func run() async -> Never {
        let server = Server(
            name: "rush",
            version: AppVersion.version,
            capabilities: .init(tools: .init())
        )

        let cache = Cache()
        let client = TDXClient()
        let registry = ToolRegistry()

        // Each transport mode module appends its tools + dispatcher into the
        // shared registry. The single ListTools / CallTool handlers below
        // delegate to the registry so adding a new mode doesn't require
        // changing wiring here.
        await RailTools.register(into: registry, client: client, cache: cache)
        await MetroTools.register(into: registry, client: client, cache: cache)
        await BusTools.register(into: registry, client: client, cache: cache)
        await BikeTools.register(into: registry, client: client, cache: cache)
        await AirTools.register(into: registry, client: client, cache: cache)
        await TrafficTools.register(into: registry, client: client, cache: cache)
        await ParkingTools.register(into: registry, client: client, cache: cache)
        await TransitTools.register(into: registry, client: client, cache: cache)

        await server.setHandler(for: ListTools.self) { _, _ in
            ListTools.Result(tools: await registry.allTools())
        }
        await server.setHandler(for: CallTool.self) { params, _ in
            await registry.handleCall(name: params.name, arguments: params.arguments ?? [:])
        }

        await StdioServer.run(server)
    }
}
