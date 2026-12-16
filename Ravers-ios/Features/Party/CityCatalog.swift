//
//  CityCatalog.swift
//  Raverse-ios
//
//  The cities the Party city picker offers, and how a party's free-text city ("Bangalore", "Gurugram",
//  "BENGALURU") is matched to one of them.
//
import Foundation

nonisolated struct PickerCity: Identifiable, Hashable {
    let name: String
    let symbol: String
    var id: String { name }
}

nonisolated enum CityCatalog {
    /// The big rave cities, shown as a grid of tiles.
    static let popular: [PickerCity] = [
        PickerCity(name: "Mumbai", symbol: "water.waves"),
        PickerCity(name: "Delhi-NCR", symbol: "building.columns"),
        PickerCity(name: "Bengaluru", symbol: "tree"),
        PickerCity(name: "Hyderabad", symbol: "building.2"),
        PickerCity(name: "Pune", symbol: "mountain.2"),
        PickerCity(name: "Goa", symbol: "beach.umbrella"),
        PickerCity(name: "Chennai", symbol: "sun.max"),
        PickerCity(name: "Kolkata", symbol: "tram"),
        PickerCity(name: "Chandigarh", symbol: "hand.raised"),
        PickerCity(name: "Ahmedabad", symbol: "building"),
    ]

    /// Every other city, listed A to Z under the grid.
    static let others: [String] = [
        "Agra", "Ajmer", "Alibaug", "Amritsar", "Aurangabad", "Bhopal", "Bhubaneswar", "Coimbatore",
        "Dehradun", "Dharamshala", "Gangtok", "Gokarna", "Guwahati", "Gwalior", "Hampi", "Indore",
        "Jabalpur", "Jaipur", "Jammu", "Jodhpur", "Kanpur", "Kasol", "Kochi", "Kota", "Kozhikode", "Leh",
        "Lonavala", "Lucknow", "Ludhiana", "Madurai", "Manali", "Mangaluru", "Mussoorie", "Mysuru",
        "Nagpur", "Nainital", "Nashik", "Patna", "Prayagraj", "Puducherry", "Pushkar", "Raipur", "Ranchi",
        "Rishikesh", "Shillong", "Shimla", "Siliguri", "Srinagar", "Surat", "Thiruvananthapuram",
        "Udaipur", "Vadodara", "Varanasi", "Vijayawada", "Visakhapatnam",
    ]

    /// Other spellings and nearby areas that belong to a listed city.
    private static let aliases: [String: [String]] = [
        "Mumbai": ["Bombay", "Navi Mumbai", "Thane", "Bandra", "Andheri", "Powai", "Lower Parel"],
        "Delhi-NCR": ["Delhi", "New Delhi", "Delhi NCR", "NCR", "Gurugram", "Gurgaon", "Noida",
                      "Greater Noida", "Faridabad", "Ghaziabad"],
        "Bengaluru": ["Bangalore", "Bengaluru Urban", "Whitefield", "Indiranagar", "Koramangala"],
        "Hyderabad": ["Secunderabad", "Gachibowli", "Hitech City"],
        "Pune": ["Poona", "Pimpri-Chinchwad", "Pimpri Chinchwad"],
        "Goa": ["Panaji", "Panjim", "North Goa", "South Goa", "Anjuna", "Vagator", "Arambol", "Morjim",
                "Calangute", "Baga", "Mapusa", "Margao", "Candolim", "Assagao"],
        "Chennai": ["Madras"],
        "Kolkata": ["Calcutta", "Howrah"],
        "Chandigarh": ["Mohali", "Panchkula", "Tricity"],
        "Ahmedabad": ["Gandhinagar"],
        "Kochi": ["Cochin", "Ernakulam"],
        "Mangaluru": ["Mangalore"],
        "Mysuru": ["Mysore"],
        "Puducherry": ["Pondicherry", "Pondy"],
        "Prayagraj": ["Allahabad"],
        "Thiruvananthapuram": ["Trivandrum"],
        "Visakhapatnam": ["Vizag"],
        "Vadodara": ["Baroda"],
        "Varanasi": ["Banaras", "Benares"],
        "Kozhikode": ["Calicut"],
        "Dharamshala": ["Mcleodganj", "McLeod Ganj"],
    ]

    private static let canonicalByKey: [String: String] = {
        var map: [String: String] = [:]
        for name in popular.map(\.name) + others { map[key(name)] = name }
        for (name, names) in aliases { for alias in names { map[key(alias)] = name } }
        return map
    }()

    /// Lower-case letters only, so "Delhi - NCR", "delhi ncr" and "DELHI-NCR" compare equal.
    static func key(_ city: String) -> String {
        city.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0.isLetter }
    }

    /// The listed city a raw name belongs to, or the raw name (trimmed) when it isn't listed.
    static func canonical(_ city: String) -> String {
        canonicalByKey[key(city)] ?? city.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether a party's city counts as the picked city.
    static func matches(_ eventCity: String, _ picked: String) -> Bool {
        key(canonical(eventCity)) == key(canonical(picked))
    }

    /// True when the search text is in the city's name or one of its other names.
    static func matchesSearch(_ city: String, _ query: String) -> Bool {
        let q = key(query)
        guard !q.isEmpty else { return true }
        if key(city).contains(q) { return true }
        return (aliases[city] ?? []).contains { key($0).contains(q) }
    }
}
