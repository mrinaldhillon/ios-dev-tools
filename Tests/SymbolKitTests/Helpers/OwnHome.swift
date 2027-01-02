import Foundation
import LanguageServerKit
import TestSupport
@testable import SymbolKit

/// The programs' own folder for the tests in this process, in place of the one below `~/Library/Caches`.
let ownHome = real(TestFolder.all.path) + "/home"

extension IndexQuerier {
    static func open(storePath: String) async throws -> IndexQuerier { try await open(storePath: storePath, home: ownHome) }
}

extension RequestProcessor {
    init(sessionDirectory: String? = nil) { self.init(keptFolder: ownHome, sessionDirectory: sessionDirectory) }
}
