//
//  StopCacheRepository+FTS5.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import GRDB

struct StopFTSCandidateRow: FetchableRecord, Decodable, Sendable {
    let id: String
    let name: String?
    let code: String?
    let latitude: Double
    let longitude: Double
    let lastUpdated: Double
    let rank: Double
}

extension StopCacheRepository {

    /// Tokenizes `text` into folded alphanumeric tokens matching `cachedStops_fts`'s
    /// `unicode61 remove_diacritics 2` + non-decomposing Latin folding rules.
    static func ftsTokens(for text: String) -> [String] {
        StopSearchMatcher.fold(text)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    /// Returns `true` when `query` is a single character or pure punctuation
    /// (no alphanumeric tokens), preserving exact legacy fallback behavior.
    static func shouldFallbackFromFTS(for query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return true }
        let tokens = ftsTokens(for: trimmed)
        return tokens.isEmpty || (tokens.count == 1 && tokens[0].count < 2)
    }

    /// Builds a column-scoped FTS5 `MATCH` expression against `cachedStops_fts.name`.
    static func ftsNameMatchExpression(for query: String) -> String? {
        let tokens = ftsTokens(for: query)
        guard !tokens.isEmpty else { return nil }
        return tokens.map { "name : \(quotedFTSToken($0))*" }.joined(separator: " AND ")
    }

    /// Builds an FTS5 `MATCH` expression across `name` and `code` that also accepts
    /// bidirectional generic expansions and region-specific acronyms.
    static func ftsFuzzyMatchExpression(for query: String, acronyms: StopSearchAcronyms) -> String? {
        let tokens = StopSearchMatcher.normalizedTokens(query)
        guard !tokens.isEmpty else { return nil }

        let clauses = tokens.map { token -> String in
            var variants: [String] = ["\(quotedFTSToken(token))*"]
            var seen = Set<String>([token])

            for expansion in StopSearchMatcher.genericExpansions[token] ?? [] where seen.insert(expansion).inserted {
                variants.append("\(quotedFTSToken(expansion))*")
            }
            for abbreviation in StopSearchMatcher.reverseGenericExpansions[token] ?? [] where seen.insert(abbreviation).inserted {
                variants.append("\(quotedFTSToken(abbreviation))*")
            }
            for expansion in acronyms.expansions(of: token) {
                let expansionTokens = ftsTokens(for: expansion)
                guard !expansionTokens.isEmpty else { continue }
                if expansionTokens.count == 1 {
                    let single = expansionTokens[0]
                    if seen.insert(single).inserted {
                        variants.append("\(quotedFTSToken(single))*")
                    }
                } else {
                    let phrase = expansionTokens.map { "\(quotedFTSToken($0))*" }.joined(separator: " AND ")
                    variants.append("(\(phrase))")
                }
            }

            if variants.count == 1 {
                return variants[0]
            }
            return "(\(variants.joined(separator: " OR ")))"
        }

        return clauses.joined(separator: " AND ")
    }

    /// Builds a relaxed 2-character prefix FTS5 query so typo-tolerant searches
    /// (e.g. `"Belltwn"` -> `"be"*`) narrow candidates via FTS5 when the exact
    /// token prefix misses.
    static func ftsRelaxedPrefixMatchExpression(for query: String) -> String? {
        let tokens = StopSearchMatcher.normalizedTokens(query)
        guard !tokens.isEmpty, tokens.contains(where: { $0.count >= 4 }) else { return nil }

        let clauses = tokens.map { token -> String in
            let prefix = token.count >= 4 ? String(token.prefix(2)) : token
            return "\(quotedFTSToken(prefix))*"
        }
        return clauses.joined(separator: " AND ")
    }

    /// Searches cached stops using `cachedStops_fts` ranked by SQLite BM25
    /// (weighting `code` higher than `name`), respecting staged snapshot
    /// publication and precedence.
    func searchStopsFTS(
        _ query: String,
        regionId: Int,
        limit: Int = defaultNameSearchLimit
    ) -> [Stop] {
        guard limit > 0,
              !Self.shouldFallbackFromFTS(for: query),
              let matchExpression = Self.ftsFuzzyMatchExpression(for: query, acronyms: .none) else {
            return []
        }

        do {
            return try database.dbQueue.read { db in
                let rows = try fetchFTSCandidates(
                    matchExpression: matchExpression,
                    regionId: regionId,
                    limit: limit,
                    in: db
                )
                let rankedIDs = rows.map(\.id)
                guard !rankedIDs.isEmpty else { return [] }

                let cachedStops = try visibleStops(stopIDs: rankedIDs, regionId: regionId, in: db)
                let decodedStops = try stops(from: cachedStops, regionId: regionId, in: db)
                let byID = Dictionary(uniqueKeysWithValues: decodedStops.map { ($0.id, $0) })
                return rankedIDs.compactMap { byID[$0] }
            }
        } catch {
            Logger.error("Failed FTS5 stop search in region \(regionId): \(error)")
            return []
        }
    }

    func fetchFTSCandidates(
        matchExpression: String,
        regionId: Int,
        limit: Int? = nil,
        in db: Database
    ) throws -> [StopFTSCandidateRow] {
        let publishedSyncID = try RegionStopSyncState.fetchOne(db, key: regionId)?.publishedSyncID
        let mainRows = try fetchMainFTSCandidates(
            matchExpression: matchExpression,
            regionId: regionId,
            publishedSyncID: publishedSyncID,
            limit: limit,
            in: db
        )
        guard let publishedSyncID else {
            return mainRows
        }

        let stagedRows = try fetchStagedFTSCandidates(
            matchExpression: matchExpression,
            regionId: regionId,
            publishedSyncID: publishedSyncID,
            limit: limit,
            in: db
        )
        return Self.mergeFTSCandidates(main: mainRows, staged: stagedRows, limit: limit)
    }

    private func fetchMainFTSCandidates(
        matchExpression: String,
        regionId: Int,
        publishedSyncID: String?,
        limit: Int?,
        in db: Database
    ) throws -> [StopFTSCandidateRow] {
        var sql = """
            SELECT s.id, s.name, s.code, s.latitude, s.longitude, s.lastUpdated,
                   bm25(cachedStops_fts, 0.0, 0.0, 0.0, 1.0, 2.0) AS rank
            FROM cachedStops_fts
            JOIN cachedStop s
              ON s.regionId = cachedStops_fts.regionId
             AND s.id = cachedStops_fts.stopId
            WHERE cachedStops_fts MATCH ?
              AND cachedStops_fts.regionId = ?
              AND cachedStops_fts.syncID = ''
            """
        var args: [any DatabaseValueConvertible] = [matchExpression, regionId]
        if let publishedSyncID {
            sql += """
                  AND NOT EXISTS (
                      SELECT 1 FROM cachedStopSync st
                      WHERE st.syncID = ?
                        AND st.regionId = s.regionId
                        AND st.id = s.id
                        AND st.lastUpdated >= s.lastUpdated
                  )
                """
            args.append(publishedSyncID)
        }
        if let limit {
            sql += " ORDER BY rank ASC, s.id ASC LIMIT ?"
            args.append(limit)
        }
        return try StopFTSCandidateRow.fetchAll(db, sql: sql, arguments: StatementArguments(args))
    }

    private func fetchStagedFTSCandidates(
        matchExpression: String,
        regionId: Int,
        publishedSyncID: String,
        limit: Int?,
        in db: Database
    ) throws -> [StopFTSCandidateRow] {
        var sql = """
            SELECT st.id, st.name, st.code, st.latitude, st.longitude, st.lastUpdated,
                   bm25(cachedStops_fts, 0.0, 0.0, 0.0, 1.0, 2.0) AS rank
            FROM cachedStops_fts
            JOIN cachedStopSync st
              ON st.syncID = cachedStops_fts.syncID
             AND st.regionId = cachedStops_fts.regionId
             AND st.id = cachedStops_fts.stopId
            WHERE cachedStops_fts MATCH ?
              AND cachedStops_fts.regionId = ?
              AND cachedStops_fts.syncID = ?
              AND NOT EXISTS (
                  SELECT 1 FROM cachedStop m
                  WHERE m.regionId = st.regionId
                    AND m.id = st.id
                    AND m.lastUpdated > st.lastUpdated
              )
            """
        var args: [any DatabaseValueConvertible] = [matchExpression, regionId, publishedSyncID]
        if let limit {
            sql += " ORDER BY rank ASC, st.id ASC LIMIT ?"
            args.append(limit)
        }
        return try StopFTSCandidateRow.fetchAll(db, sql: sql, arguments: StatementArguments(args))
    }

    private static func mergeFTSCandidates(
        main: [StopFTSCandidateRow],
        staged: [StopFTSCandidateRow],
        limit: Int?
    ) -> [StopFTSCandidateRow] {
        guard !staged.isEmpty else {
            return main
        }
        var byID = Dictionary(uniqueKeysWithValues: main.map { ($0.id, $0) })
        for row in staged {
            if let existing = byID[row.id] {
                if row.lastUpdated >= existing.lastUpdated {
                    byID[row.id] = row
                }
            } else {
                byID[row.id] = row
            }
        }
        let sorted = byID.values.sorted { lhs, rhs in
            if lhs.rank != rhs.rank {
                return lhs.rank < rhs.rank
            }
            return lhs.id < rhs.id
        }
        return limit.map { Array(sorted.prefix($0)) } ?? sorted
    }

    private static func quotedFTSToken(_ token: String) -> String {
        let escaped = token.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }
}
