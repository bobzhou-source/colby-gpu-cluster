import GodWorld
import SwiftUI

/// A result that takes the player somewhere, rather than putting a tool in hand.
struct Find {
    enum Destination { case thing(Subject), law, book(BookTab) }
    let name, group: String, target: Destination
    @MainActor func go(_ session: GodSession) {
        session.isSearching = false
        switch target {
        case let .thing(subject): session.link(subject)
        case .law: session.book = .rules; session.lawFilter = nil; session.bookQuery = name
        case let .book(tab): session.book = tab
        }
    }
    static func rank(_ name: String, _ query: String) -> Int {
        guard let part = name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { return 3 }
        if part.lowerBound != name.startIndex { return 2 }
        return part.upperBound == name.endIndex ? 0 : 1
    }
    @MainActor static func matches(_ q: String, in session: GodSession) -> [Find] {
        guard !q.isEmpty else { return [] }
        var found: [(Int, Find)] = []
        for line in session.desk.aim.matchingNames(q) {
            if let s = line.link { found.append((rank(line.value, q), Find(name: line.value, group: line.label, target: .thing(s)))) }
        }
        for law in Realm.lawBook where law.name.localizedStandardContains(q) {
            found.append((rank(law.name, q), Find(name: law.name, group: "Rules", target: .law)))
        }
        for tab in BookTab.allCases where tab.rawValue.localizedStandardContains(q) {
            found.append((rank(tab.rawValue, q), Find(name: tab.rawValue, group: "World", target: .book(tab))))
        }
        return found.sorted { ($0.0, $0.1.name.count, $0.1.name) < ($1.0, $1.1.name.count, $1.1.name) }.map(\.1)
    }
}

struct WorldMatches: View {
    let session: GodSession, power: Power?
    var body: some View {
        let places = session.places
        let byGroup = Dictionary(grouping: places, by: \.group)
        HStack(spacing: 4) {
            if let first = places.first {
                Button { first.go(session) } label: {
                    Text("\(first.group) · \(first.name)").lineLimit(1)
                }.buttonStyle(PixelButton(isOn: session.firstPlace(before: power) != nil, height: 24, inset: 6))
            }
            if places.count > 1 {
                Menu("Other results · \(places.count - 1)") {
                    ForEach(byGroup.keys.sorted(), id: \.self) { group in
                        let hits = byGroup[group]!
                        let start = group == places.first?.group ? 1 : 0
                        if hits.count > start {
                            Menu("\(group) · \(hits.count - start)") {
                                ForEach(start..<hits.count, id: \.self) { i in
                                    Button(hits[i].name) { hits[i].go(session) }
                                }
                            }
                        }
                    }
                }.fixedSize()
            }
            Spacer(minLength: 0)
        }
    }
}
