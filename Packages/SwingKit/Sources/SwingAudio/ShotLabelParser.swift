import Foundation
import SwingCore

/// Finds a club named at the end of what was said, such as "seven iron" or "okay, pitching wedge".
///
/// Only the last words count: "my driver is broken" names a club but does not choose one.
public enum ShotLabelParser {
    /// `label` is what to show, for example "7 iron".
    public static func parse(_ text: String) -> (label: String, club: Club)? {
        var words = tokens(text)
        while let last = words.last, trailing.contains(last) { words.removeLast() }
        guard let last = words.popLast() else { return nil }
        let before = words.last

        switch last {
        case "driver": return ("Driver", .driver)
        case "putter", "putt", "putting": return ("Putter", .putter)
        case "chip", "chipping", "chipper": return ("Chip", .chip)
        case "pitch", "pitching": return ("Pitch", .pitch)
        case "shot":
            if before == "chip" { return ("Chip", .chip) }
            return before == "pitch" ? ("Pitch", .pitch) : nil
        case "rescue": return ("Hybrid", .hybrid)
        case "fairway": return nil // "on the fairway" is a place
        case "iron", "irons":
            guard let n = number(before), 1...9 ~= n else { return nil }
            return ("\(n) iron", .iron)
        case "wood", "would", "woods":
            if before == "fairway", last != "would" { return ("Fairway wood", .fairwayWood) }
            guard let n = number(before), 2...11 ~= n else { return nil }
            return ("\(n) wood", .fairwayWood)
        case "hybrid":
            guard let n = number(before), 1...9 ~= n else { return ("Hybrid", .hybrid) }
            return ("\(n) hybrid", .hybrid)
        case "wedge":
            if let before, let name = wedges[before] { return (name, .wedge) }
            if before == "degree" || before == "degrees" { words.removeLast() }
            return loft(words).map { ("\($0)° wedge", .wedge) } ?? ("Wedge", .wedge)
        case "degree", "degrees":
            return loft(words).map { ("\($0)° wedge", .wedge) }
        default:
            return nil
        }
    }

    /// Phrases to favour in recognition.
    static let hints: [String] = ["driver", "putter", "chip", "pitch", "pitching wedge", "gap wedge", "sand wedge", "lob wedge",
                                  "fairway wood", "hybrid", "three wood", "five wood", "seven wood", "four hybrid", "five hybrid"]
        + ["two", "three", "four", "five", "six", "seven", "eight", "nine"].map { "\($0) iron" }

    private static let trailing: Set<String> = ["please", "now", "next", "again", "this", "time", "okay", "ok"]
    private static let wedges = ["pitching": "Pitching wedge", "gap": "Gap wedge", "approach": "Gap wedge",
                                 "sand": "Sand wedge", "lob": "Lob wedge"]
    /// Includes what recognition often hears instead.
    private static let units = ["one": 1, "two": 2, "to": 2, "too": 2, "three": 3, "tree": 3, "four": 4, "for": 4, "five": 5,
                                "six": 6, "seven": 7, "eight": 8, "ate": 8, "nine": 9, "ten": 10, "eleven": 11]

    private static func number(_ word: String?) -> Int? { word.flatMap { Int($0) ?? units[$0] } }

    /// Lofts sold as wedges.
    private static func loft(_ words: [String]) -> Int? {
        guard let last = words.last else { return nil }
        let tens = ["forty": 40, "fifty": 50, "sixty": 60]
        var value = Int(last) ?? tens[last]
        if value == nil || value! < 10, let unit = number(last), 1...9 ~= unit, words.count > 1, let ten = tens[words[words.count - 2]] {
            value = ten + unit
        }
        return value.flatMap { 44...64 ~= $0 ? $0 : nil }
    }

    /// Lowercase words, with digits split from letters: "7-iron" and "7iron" both give "7", "iron".
    private static func tokens(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        func flush() { if !current.isEmpty { result.append(current); current = "" } }
        for character in text.lowercased() {
            if character == "°" { flush(); result.append("degrees"); continue }
            guard character.isLetter || character.isNumber else {
                if character != "'" && character != "’" { flush() }
                continue
            }
            if let last = current.last, last.isNumber != character.isNumber { flush() }
            current.append(character)
        }
        flush()
        return result
    }
}
