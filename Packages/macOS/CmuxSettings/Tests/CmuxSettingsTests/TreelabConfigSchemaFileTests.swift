import CmuxFoundation
import Foundation
import Testing

/// Treelab's `cmux.json` names a schema file on this Mac, never one a server holds.
@Suite("Treelab cmux.json schema")
struct TreelabConfigSchemaFileTests {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("treelab-schema-\(UUID().uuidString)", isDirectory: true)
    private var config: URL { directory.appendingPathComponent("cmux.json") }
    private var schema: URL { directory.appendingPathComponent("cmux.schema.json") }

    private func write(_ text: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try text.write(to: config, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
    }

    @Test func treelabNamesALocalFile() throws {
        let address = TreelabConfigSchemaFile(branding: .treelab, directory: directory).address
        #expect(address == schema.absoluteString)
        #expect(URL(string: address)?.isFileURL == true)
        #expect(TreelabConfigSchemaFile(branding: .cmux, directory: directory).address
            == TreelabConfigSchemaFile.upstreamAddress)
    }

    @Test func installWritesTheEmbeddedSchemaAndMovesTheAddress() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try write("{\n  // mine\n  \"$schema\": \"\(TreelabConfigSchemaFile.upstreamAddress)\",\n  \"schemaVersion\": 1\n}\n")
        let file = TreelabConfigSchemaFile(branding: .treelab, directory: directory)
        try file.install(configURL: config)

        #expect(try String(contentsOf: config, encoding: .utf8)
            == "{\n  // mine\n  \"$schema\": \"\(file.address)\",\n  \"schemaVersion\": 1\n}\n")
        let mode = try FileManager.default.attributesOfItem(atPath: config.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let written = try #require(FileManager.default.contents(atPath: schema.path))
        let root = try #require(try JSONSerialization.jsonObject(with: written) as? [String: Any])
        #expect(root["properties"] != nil)
        #expect(!String(decoding: written, as: UTF8.self).contains("manaflow"))
    }

    @Test func aLinkedConfigStaysALink() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try write("{\"$schema\": \"\(TreelabConfigSchemaFile.upstreamAddress)\"}")
        let link = directory.appendingPathComponent("linked.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: config)
        let file = TreelabConfigSchemaFile(branding: .treelab, directory: directory)
        try file.install(configURL: link)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == config.path)
        #expect(try String(contentsOf: config, encoding: .utf8).contains(file.address))
    }

    /// JSONSerialization writes `/` as `\/`; the schema had another name before `cmux.json`.
    @Test(arguments: [
        #"https:\/\/raw.githubusercontent.com\/manaflow-ai\/cmux\/main\/web\/data\/cmux.schema.json"#,
        "https://raw.githubusercontent.com/manaflow-ai/cmux/main/web/data/cmux-settings.schema.json",
    ]) func otherSpellingsMoveToo(_ address: String) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try write("{\"$schema\": \"\(address)\"}")
        let file = TreelabConfigSchemaFile(branding: .treelab, directory: directory)
        try file.install(configURL: config)
        #expect(try String(contentsOf: config, encoding: .utf8) == "{\"$schema\": \"\(file.address)\"}")
    }

    @Test func anotherSchemaAndCmuxStayUntouched() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let own = "{\"$schema\": \"https://example.com/mine.json\"}"
        try write(own)
        try TreelabConfigSchemaFile(branding: .treelab, directory: directory).install(configURL: config)
        #expect(try String(contentsOf: config, encoding: .utf8) == own)

        try FileManager.default.removeItem(at: directory)
        let upstream = "{\"$schema\": \"\(TreelabConfigSchemaFile.upstreamAddress)\"}"
        try write(upstream)
        try TreelabConfigSchemaFile(branding: .cmux, directory: directory).install(configURL: config)
        #expect(try String(contentsOf: config, encoding: .utf8) == upstream)
        #expect(!FileManager.default.fileExists(atPath: schema.path))
    }
}
