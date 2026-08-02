//
//  SecurityScopedBookmark.swift
//  CalSync
//
//  Created by Codex on 26.07.2026.
//

import Foundation

nonisolated enum SecurityScopedBookmark {
    static func makeReadOnly(for url: URL) throws -> Data {
        try url.bookmarkData(
            options: [
                .withSecurityScope,
                .securityScopeAllowOnlyReadAccess,
            ],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }
}
