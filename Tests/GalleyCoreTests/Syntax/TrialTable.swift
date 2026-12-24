import Foundation

/// A table and the cells cmark-gfm 0.29.0.gfm.14 renders for it.
struct TrialTable: Decodable {
    let name: String
    let markdown: String
    let header: [String]
    let rows: [[String]]

    static func loadAll() throws -> [TrialTable] {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/trial_tables_cmark_gfm.json")
        return try JSONDecoder().decode([TrialTable].self, from: Data(contentsOf: fixture))
    }
}
