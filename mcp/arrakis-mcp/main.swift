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
// A sandboxed agent may be able to read Arrakis storage but not write it. Reading sketches needs no writes,
// so start anyway; send_to_ipad reports the problem when it is used.
do {
    try storage.prepare()
} catch {
    FileHandle.standardError.write(Data("arrakis-mcp: storage at \(storage.root.path) is not writable (\(error.localizedDescription)); running read-only\n".utf8))
}
if let project {
    do { try ProjectRegistry(url: storage.projectsFile).register(project) } catch {
        FileHandle.standardError.write(Data("arrakis-mcp: could not register project \(project) for the iPad picker: \(error.localizedDescription)\n".utf8))
    }
}

let server = await ArrakisMCPServer.make(tools: SketchTools(storage: storage, defaultProject: project), version: "1.0.0")
do {
    try await server.start(transport: StdioTransport())
    try await server.waitUntilFinished()
} catch {
    fail("\(error)")
}
