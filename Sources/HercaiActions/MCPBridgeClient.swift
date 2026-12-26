import Foundation
import HercaiCore

/// Lightweight stdio JSON-RPC 2.0 client for local MCP (Model Context Protocol) servers.
/// Supports `initialize` -> `tools/list` discovery and `tools/call` invocation with timeout protection.
public struct MCPBridgeClient: Sendable {
    public init() {}

    /// Discovers tools from a single local stdio MCP server.
    public func listTools(server: MCPServerConfig) async -> [MCPToolDescriptor] {
        guard server.isEnabled else { return [] }
        let initReq = """
        {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"Hercai","version":"1.0"}}}
        {"jsonrpc":"2.0","method":"notifications/initialized"}
        {"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}
        """
        let lines = await runStdioExchange(command: server.command, args: server.args, stdinPayload: initReq + "\n", timeout: 8)
        for line in lines {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = obj["id"] as? Int, id == 2,
                  let result = obj["result"] as? [String: Any],
                  let tools = result["tools"] as? [[String: Any]] else {
                continue
            }
            return tools.compactMap { item in
                guard let name = item["name"] as? String else { return nil }
                let desc = (item["description"] as? String) ?? ""
                return MCPToolDescriptor(serverName: server.name, toolName: name, description: desc)
            }
        }
        return []
    }

    /// Invokes a specific tool on a configured local stdio MCP server.
    public func callTool(server: MCPServerConfig, toolName: String, argumentsJSON: String) async throws -> String {
        let parsedArgs: Any = {
            if let data = argumentsJSON.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) {
                return obj
            }
            return [String: Any]()
        }()
        let callObj: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 2,
            "method": "tools/call",
            "params": [
                "name": toolName,
                "arguments": parsedArgs
            ]
        ]
        let callData = try JSONSerialization.data(withJSONObject: callObj)
        let callLine = String(data: callData, encoding: .utf8) ?? "{}"
        let payload = """
        {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"Hercai","version":"1.0"}}}
        {"jsonrpc":"2.0","method":"notifications/initialized"}
        \(callLine)
        """
        let lines = await runStdioExchange(command: server.command, args: server.args, stdinPayload: payload + "\n", timeout: 15)
        for line in lines {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = obj["id"] as? Int, id == 2 else {
                continue
            }
            if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
                return "MCP Hatası (\(toolName)): \(msg)"
            }
            if let result = obj["result"] as? [String: Any],
               let content = result["content"] as? [[String: Any]] {
                let texts = content.compactMap { $0["text"] as? String }
                if !texts.isEmpty {
                    return String(texts.joined(separator: " ").prefix(220))
                }
            }
            return "MCP aracı çalıştı: \(server.name).\(toolName)"
        }
        return "MCP sunucusundan yanıt alınamadı: \(server.name)"
    }

    private func runStdioExchange(command: String, args: [String], stdinPayload: String, timeout: Double) async -> [String] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                proc.arguments = [command] + args

                var env = ProcessInfo.processInfo.environment
                let extraPaths = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
                env["PATH"] = extraPaths + ":" + (env["PATH"] ?? "")
                proc.environment = env

                let inPipe = Pipe()
                let outPipe = Pipe()
                proc.standardInput = inPipe
                proc.standardOutput = outPipe
                proc.standardError = Pipe()

                do {
                    try proc.run()
                    if let data = stdinPayload.data(using: .utf8) {
                        inPipe.fileHandleForWriting.write(data)
                    }
                    try? inPipe.fileHandleForWriting.close()

                    let deadline = Date().addingTimeInterval(timeout)
                    var collected = Data()
                    while Date() < deadline {
                        if !proc.isRunning { break }
                        Thread.sleep(forTimeInterval: 0.05)
                    }
                    if proc.isRunning { proc.terminate() }
                    collected.append(outPipe.fileHandleForReading.readDataToEndOfFile())
                    let text = String(data: collected, encoding: .utf8) ?? ""
                    let lines = text.components(separatedBy: .newlines).filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("{") }
                    continuation.resume(returning: lines)
                } catch {
                    continuation.resume(returning: [])
                }
            }
        }
    }
}
