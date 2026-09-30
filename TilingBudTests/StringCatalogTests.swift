// SPDX-License-Identifier: GPL-3.0-or-later
//
//  StringCatalogTests.swift
//  TilingBudTests
//
//  Keeps the string catalog complete: every interface text has a German translation with the same placeholders, and
//  no text the code no longer uses stays behind. Xcode (or `just strings`) adds each new text to the catalog, so a new
//  label without German fails here.
//

import XCTest

final class StringCatalogTests: XCTestCase {

    /// A text and what is wrong with it
    struct Problem: CustomStringConvertible, Equatable {
        let key: String
        let issue: String
        var description: String { "\"\(key)\": \(issue)" }
    }

    static let catalogURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("TilingBud/Localizable.xcstrings")

    func testEveryTextHasAGermanTranslation() throws {
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.catalogURL)) as? [String: Any]
        let problems = Self.problems(in: try XCTUnwrap(catalog), language: "de")
        XCTAssertTrue(problems.isEmpty, "\(problems.count) texts need work:\n" + problems.map(\.description).joined(separator: "\n"))
    }

    func testTheCheckFindsMissingStaleAndWrongTranslations() {
        let catalog: [String: Any] = ["strings": [
            "Done": ["localizations": ["de": ["stringUnit": ["state": "translated", "value": "Fertig"]]]],
            "Missing": [:],
            "Draft": ["localizations": ["de": ["stringUnit": ["state": "needs_review", "value": "Entwurf"]]]],
            "Old": ["extractionState": "stale", "localizations": ["de": ["stringUnit": ["state": "translated", "value": "Alt"]]]],
            "%lld spaces on %@": ["localizations": ["de": ["stringUnit": ["state": "translated", "value": "%lld Spaces"]]]],
            "%lld windows": ["localizations": ["de": ["variations": ["plural": [
                "one": ["stringUnit": ["state": "translated", "value": "%lld Fenster"]],
                "other": ["stringUnit": ["state": "translated", "value": "%lld Fenster"]],
            ]]]]],
            "%lld": ["shouldTranslate": false],
        ]]
        XCTAssertEqual(Self.problems(in: catalog, language: "de").map(\.key).sorted(),
                       ["%lld spaces on %@", "Draft", "Missing", "Old"])
        XCTAssertEqual(Self.placeholders(in: "%2$@ hat %1$lld Spaces"), Self.placeholders(in: "%lld spaces on %@"),
                       "positions may change the order")
    }

    // MARK: - Check

    static func problems(in catalog: [String: Any], language: String) -> [Problem] {
        let strings = catalog["strings"] as? [String: [String: Any]] ?? [:]
        var problems: [Problem] = []
        for (key, entry) in strings.sorted(by: { $0.key < $1.key }) {
            if entry["extractionState"] as? String == "stale" {
                problems.append(Problem(key: key, issue: "no longer used in the code (remove it or move its translation)"))
                continue
            }
            if entry["shouldTranslate"] as? Bool == false { continue }
            let localizations = entry["localizations"] as? [String: Any]
            let source = sourceText(of: key, in: localizations)
            guard let translation = localizations?[language] as? [String: Any] else {
                problems.append(Problem(key: key, issue: "no \(language) translation"))
                continue
            }
            let units = stringUnits(in: translation)
            let expected = placeholders(in: source)
            // A plural case may leave the number out ("ein Fenster"), a single text may not
            let fits = { (value: String) in
                let found = placeholders(in: value)
                return translation["variations"] == nil ? found == expected : Set(found).isSubset(of: Set(expected))
            }
            if units.isEmpty || units.contains(where: { $0["state"] as? String != "translated" }) {
                problems.append(Problem(key: key, issue: "\(language) translation not marked translated"))
            } else if units.contains(where: { !fits($0["value"] as? String ?? "") }) {
                problems.append(Problem(key: key, issue: "\(language) translation has other placeholders than the English text"))
            }
        }
        return problems
    }

    /// The English text: its own localization when the key is not the text itself, else the key
    private static func sourceText(of key: String, in localizations: [String: Any]?) -> String {
        let english = localizations?["en"] as? [String: Any]
        return (english?["stringUnit"] as? [String: Any])?["value"] as? String ?? key
    }

    /// The string units of a localization: one, or one per plural or device variation
    private static func stringUnits(in localization: [String: Any]) -> [[String: Any]] {
        if let unit = localization["stringUnit"] as? [String: Any] { return [unit] }
        guard let variations = localization["variations"] as? [String: [String: Any]] else { return [] }
        return variations.values.flatMap { cases in
            cases.values.compactMap { ($0 as? [String: Any]).flatMap(stringUnits(in:)) }.flatMap { $0 }
        }
    }

    /// The kinds of format placeholders (`%@`, `%lld`, `%.1f`, positional `%2$@`), without their order: a translation
    /// may put them in another order with positions
    static func placeholders(in text: String) -> [String] {
        let pattern = /%(\d+\$)?(\.\d+)?(lld|ld|lf|d|@|f|u|llu)/
        return text.matches(of: pattern).map { String($0.output.3) }.sorted()
    }
}
