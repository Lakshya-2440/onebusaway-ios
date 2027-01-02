//
//  StopCacheRepository+FuzzySearch.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import GRDB

extension StopCacheRepository {
    /// Page size for lightweight candidate scans so each hold on `dbQueue` stays
    /// brief and never starves map reads while still scanning the full region.
    private static let fuzzyCandidatePageSize = 1_000

    private struct FuzzyCandidateRow: FetchableRecord, Decodable {
        let id: String
        let name: String?
        let code: String?
        let latitude: Double
        let longitude: Double
        let lastUpdated: Double

        var asSearchCandidate: StopSearchCandidate {
            StopSearchCandidate(
                id: id,
                name: name ?? "",
                code: code ?? "",
                latitude: latitude,
                longitude: longitude
            )
        }
    }

    private struct FuzzyCandidateCollector {
        private var orderedRows: [FuzzyCandidateRow] = []
        private var indexByID: [StopID: Int] = [:]

        mutating func appendOrUpdate(_ rows: [FuzzyCandidateRow]) {
            for row in rows {
                if let existingIndex = indexByID[row.id] {
                    if row.lastUpdated >= orderedRows[existingIndex].lastUpdated {
                        orderedRows[existingIndex] = row
                    }
                } else {
                    indexByID[row.id] = orderedRows.count
                    orderedRows.append(row)
                }
            }
        }

        var candidates: [StopSearchCandidate] {
            orderedRows.map(\.asSearchCandidate)
        }
    }

    /// Fetches cached stops matching `query` using acronym, intersection,
    /// diacritic folding, and bounded typo tolerance via ``StopSearchMatcher``.
    ///
    /// Reads only lightweight `(id, name, code, latitude, longitude, lastUpdated)` columns
    /// across short paged transactions (starting with the code-prefix index so exact code
    /// hits stay ordered first), ranks in memory outside the database lock, and hydrates
    /// only the winning `limit` stops with their routes.
    ///
    /// `acronyms` are the region's own, from ``StopSearchAcronyms``.
    public func searchStopsMatching(
        _ query: String,
        regionId: Int,
        acronyms: StopSearchAcronyms = .none,
        around coordinate: CLLocationCoordinate2D? = nil,
        limit: Int = 50
    ) -> [Stop] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }

        let validCoordinate = coordinate.flatMap { CLLocationCoordinate2DIsValid($0) ? $0 : nil }

        do {
            let rankedIDs = try rankedFuzzyStopIDs(
                query: trimmed,
                regionId: regionId,
                acronyms: acronyms,
                coordinate: validCoordinate,
                limit: limit
            )
            guard !rankedIDs.isEmpty else { return [] }

            // Hydrate only the winning stop IDs (<= limit) with routes.
            return try database.dbQueue.read { db in
                let cachedStops = try visibleStops(stopIDs: rankedIDs, regionId: regionId, in: db)
                let decodedStops = try stops(from: cachedStops, regionId: regionId, in: db)
                let byID = Dictionary(uniqueKeysWithValues: decodedStops.map { ($0.id, $0) })
                return rankedIDs.compactMap { byID[$0] }
            }
        } catch {
            Logger.error("Failed fuzzy search for query in region \(regionId): \(error)")
            return []
        }
    }

    private func rankedFuzzyStopIDs(
        query: String,
        regionId: Int,
        acronyms: StopSearchAcronyms,
        coordinate: CLLocationCoordinate2D?,
        limit: Int
    ) throws -> [StopID] {
        let codePrefixLimit = max(limit * 2, 100)
        func rank(_ candidates: [StopSearchCandidate]) -> [StopID] {
            StopSearchMatcher.rankCandidateIDs(
                candidates: candidates,
                query: query,
                acronyms: acronyms,
                around: coordinate,
                limit: limit
            )
        }

        if Self.shouldFallbackFromFTS(for: query) {
            return rank(try fetchAllFuzzySearchCandidates(query: query, regionId: regionId, codePrefixLimit: codePrefixLimit))
        }

        // Fast path: indexed code prefix + FTS5 full-text match.
        let ftsRanked = rank(try fetchFTSFuzzySearchCandidates(query: query, regionId: regionId, acronyms: acronyms, codePrefixLimit: codePrefixLimit))
        if !ftsRanked.isEmpty {
            return ftsRanked
        }

        // Typo-tolerance FTS5 relaxation (2-char prefix narrowing) before full scan.
        if let relaxedExpression = Self.ftsRelaxedPrefixMatchExpression(for: query) {
            let relaxedCandidates = try fetchFTSCandidates(matchExpression: relaxedExpression, regionId: regionId)
                .map { StopSearchCandidate(id: $0.id, name: $0.name ?? "", code: $0.code ?? "", latitude: $0.latitude, longitude: $0.longitude) }
            let relaxedRanked = rank(relaxedCandidates)
            if !relaxedRanked.isEmpty {
                return relaxedRanked
            }
        }

        // Final fallback when initialisms, mid-word substrings, or leading-character typos miss FTS5 prefixes.
        return rank(try fetchAllFuzzySearchCandidates(query: query, regionId: regionId, codePrefixLimit: codePrefixLimit))
    }

    private func fetchFTSFuzzySearchCandidates(
        query: String,
        regionId: Int,
        acronyms: StopSearchAcronyms,
        codePrefixLimit: Int
    ) throws -> [StopSearchCandidate] {
        let codePattern = Self.likePrefixPattern(for: query)
        let matchExpression = Self.ftsFuzzyMatchExpression(for: query, acronyms: acronyms)
        var collector = FuzzyCandidateCollector()

        try database.dbQueue.read { db in
            let syncID = try RegionStopSyncState.fetchOne(db, key: regionId)?.publishedSyncID
            let codeRows = try fetchFuzzyCodePrefixRows(
                regionId: regionId,
                publishedSyncID: syncID,
                pattern: codePattern,
                limit: codePrefixLimit,
                in: db
            )
            collector.appendOrUpdate(codeRows)

            if let matchExpression {
                let ftsRows = try fetchFTSCandidates(matchExpression: matchExpression, regionId: regionId, in: db).map {
                    FuzzyCandidateRow(id: $0.id, name: $0.name, code: $0.code, latitude: $0.latitude, longitude: $0.longitude, lastUpdated: $0.lastUpdated)
                }
                collector.appendOrUpdate(ftsRows)
            }
        }

        return collector.candidates
    }

    private func fetchFTSCandidates(
        matchExpression: String,
        regionId: Int
    ) throws -> [StopFTSCandidateRow] {
        try database.dbQueue.read { db in
            try fetchFTSCandidates(matchExpression: matchExpression, regionId: regionId, in: db)
        }
    }

    private func fetchAllFuzzySearchCandidates(
        query: String,
        regionId: Int,
        codePrefixLimit: Int
    ) throws -> [StopSearchCandidate] {
        var collector = FuzzyCandidateCollector()

        // Pass 1: indexed case-insensitive code-prefix hits stay at the front of the ordered array.
        let codePattern = Self.likePrefixPattern(for: query)
        let publishedSyncID = try database.dbQueue.read { db -> String? in
            let syncID = try RegionStopSyncState.fetchOne(db, key: regionId)?.publishedSyncID
            let codeRows = try fetchFuzzyCodePrefixRows(
                regionId: regionId,
                publishedSyncID: syncID,
                pattern: codePattern,
                limit: codePrefixLimit,
                in: db
            )
            collector.appendOrUpdate(codeRows)
            return syncID
        }

        // Pass 2: brief primary-key-paged lightweight scan across the whole region.
        try collectPagedCandidates(into: &collector) { cursor, db in
            try self.fetchMainCandidatePage(regionId: regionId, after: cursor, limit: Self.fuzzyCandidatePageSize, in: db)
        }
        if let publishedSyncID {
            try collectPagedCandidates(into: &collector) { cursor, db in
                try self.fetchStagedCandidatePage(syncID: publishedSyncID, regionId: regionId, after: cursor, limit: Self.fuzzyCandidatePageSize, in: db)
            }
        }

        return collector.candidates
    }

    private func collectPagedCandidates(
        into collector: inout FuzzyCandidateCollector,
        fetchPage: (StopID?, Database) throws -> [FuzzyCandidateRow]
    ) throws {
        var cursor: StopID?
        while true {
            let page = try database.dbQueue.read { db in
                try fetchPage(cursor, db)
            }
            collector.appendOrUpdate(page)
            if page.count < Self.fuzzyCandidatePageSize { break }
            cursor = page.last?.id
        }
    }

    private func fetchFuzzyCodePrefixRows(
        regionId: Int,
        publishedSyncID: String?,
        pattern: String,
        limit: Int,
        in db: Database
    ) throws -> [FuzzyCandidateRow] {
        var rows = try FuzzyCandidateRow.fetchAll(
            db,
            sql: """
                SELECT id, name, code, latitude, longitude, lastUpdated
                FROM cachedStop
                WHERE regionId = ? AND code LIKE ? ESCAPE '\\'
                ORDER BY code COLLATE NOCASE ASC, id ASC
                LIMIT ?
                """,
            arguments: [regionId, pattern, limit]
        )
        if let publishedSyncID {
            rows += try FuzzyCandidateRow.fetchAll(
                db,
                sql: """
                    SELECT id, name, code, latitude, longitude, lastUpdated
                    FROM cachedStopSync
                    WHERE syncID = ? AND regionId = ? AND code LIKE ? ESCAPE '\\'
                    ORDER BY code COLLATE NOCASE ASC, id ASC
                    LIMIT ?
                    """,
                arguments: [publishedSyncID, regionId, pattern, limit]
            )
        }
        return rows
    }

    private func fetchMainCandidatePage(
        regionId: Int,
        after cursor: StopID?,
        limit: Int,
        in db: Database
    ) throws -> [FuzzyCandidateRow] {
        if let cursor {
            return try FuzzyCandidateRow.fetchAll(
                db,
                sql: """
                    SELECT id, name, code, latitude, longitude, lastUpdated
                    FROM cachedStop
                    WHERE regionId = ? AND id > ?
                    ORDER BY id ASC
                    LIMIT ?
                    """,
                arguments: [regionId, cursor, limit]
            )
        }
        return try FuzzyCandidateRow.fetchAll(
            db,
            sql: """
                SELECT id, name, code, latitude, longitude, lastUpdated
                FROM cachedStop
                WHERE regionId = ?
                ORDER BY id ASC
                LIMIT ?
                """,
            arguments: [regionId, limit]
        )
    }

    private func fetchStagedCandidatePage(
        syncID: String,
        regionId: Int,
        after cursor: StopID?,
        limit: Int,
        in db: Database
    ) throws -> [FuzzyCandidateRow] {
        if let cursor {
            return try FuzzyCandidateRow.fetchAll(
                db,
                sql: """
                    SELECT id, name, code, latitude, longitude, lastUpdated
                    FROM cachedStopSync
                    WHERE syncID = ? AND regionId = ? AND id > ?
                    ORDER BY id ASC
                    LIMIT ?
                    """,
                arguments: [syncID, regionId, cursor, limit]
            )
        }
        return try FuzzyCandidateRow.fetchAll(
            db,
            sql: """
                SELECT id, name, code, latitude, longitude, lastUpdated
                FROM cachedStopSync
                WHERE syncID = ? AND regionId = ?
                ORDER BY id ASC
                LIMIT ?
                """,
            arguments: [syncID, regionId, limit]
        )
    }
}
