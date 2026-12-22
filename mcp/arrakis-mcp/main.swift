import ArrakisCore
import ArrakisMCP
import Foundation
import MCP

// arrakis-mcp [--project <tag>]
// stdout carries only MCP protocol; diagnostics go to stderr.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("arrakis-mcp: \(message)\n".utf8))
    exit(1)
}

var project: String?
var args = CommandLine.arguments.dropFirst()
while let a = args.popFirst() {
    switch a {
    case "--project":
        guard let p = args.popFirst(), isValidProject(p) else { fail("--project needs a tag of letters, digits, '-', '_' or '.'") }
        project = p
    case "--version":
        print("arrakis-mcp 1.0.0")
        exit(0)
    default:
        fail("unknown argument \(a). Usage: arrakis-mcp [--project <tag>]")
    }
}

let storage = ArrakisStorage(root: ArrakisStorage.defaultRoot())
do {
    try storage.prepare()
    if let project { try ProjectRegistry(url: storage.projectsFile).register(project) }
} catch {
    fail("cannot prepare storage at \(storage.root.path): \(error.localizedDescription)")
}

let server = await ArrakisMCPServer.make(tools: SketchTools(storage: storage, defaultProject: project), version: "1.0.0")
do {
    try await server.start(transport: StdioTransport())
    try await server.waitUntilFinished()
} catch {
    fail("\(error)")
}
