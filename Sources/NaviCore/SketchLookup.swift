import Foundation

/// What a sketch's `photo(…)` and `molecule(…)` look up: a free photo
/// for a few search words, from the lead image of the best-matching Wikipedia article or else a
/// Wikimedia Commons search, with its author and licence for the sheet's sources line; and a
/// molecule's atoms, bonds and coordinates by name from PubChem. Only the words Claude wrote go
/// out, never the screen, and only while `Settings.lookUpOnline` is on. The fetching is the
/// shell's (`Fetch`), so everything here is checked without the network.
public enum SketchLookup {
    /// Gets a URL: the body and its media type.
    public typealias Fetch = (URL) async throws -> (data: Data, mime: String?)

    public struct Photo: Equatable {
        /// A data: URL, so the note's web view never goes to the network itself.
        public var dataURL: String
        /// "Photo: Jane Doe, CC BY-SA 4.0, Wikimedia Commons"
        public var credit: String
    }

    /// The most a photo may weigh: a 640-pixel thumbnail is far less.
    static let maxPhotoBytes = 3_000_000
    /// The most atoms drawn: a protein would be a grey cloud.
    static let maxAtoms = 160

    // MARK: Photos

    public static func photo(_ query: String, fetch: Fetch) async -> Photo? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, q.count <= 120 else { return nil }
        // The lead image of the article that best matches: usually the thing itself.
        if let data = try? await fetch(wikipediaSearch(q)).data, let hit = pageImage(data) {
            var credit: String?
            for host in ["commons.wikimedia.org", "en.wikipedia.org"] where credit == nil {
                if let info = try? await fetch(fileInfo(hit.file, host: host)).data { credit = self.credit(info) }
            }
            if let photo = await download(hit.thumb, credit: credit, fetch: fetch) { return photo }
        }
        // Else the best free picture on Commons for the words.
        if let data = try? await fetch(commonsSearch(q)).data, let hit = commonsHit(data),
           let photo = await download(hit.thumb, credit: hit.credit, fetch: fetch) { return photo }
        return nil
    }

    static func wikipediaSearch(_ q: String) -> URL {
        api("en.wikipedia.org", ["action": "query", "format": "json", "formatversion": "2", "generator": "search",
                                 "gsrsearch": q, "gsrlimit": "3", "prop": "pageimages", "piprop": "thumbnail|name", "pithumbsize": "640"])
    }

    static func commonsSearch(_ q: String) -> URL {
        api("commons.wikimedia.org", ["action": "query", "format": "json", "formatversion": "2", "generator": "search",
                                      "gsrsearch": q + " filetype:bitmap", "gsrnamespace": "6", "gsrlimit": "5", "prop": "imageinfo",
                                      "iiprop": "url|mime|extmetadata", "iiurlwidth": "640", "iiextmetadatafilter": "Artist|LicenseShortName"])
    }

    static func fileInfo(_ file: String, host: String) -> URL {
        api(host, ["action": "query", "format": "json", "formatversion": "2", "titles": "File:" + file, "prop": "imageinfo",
                   "iiprop": "extmetadata", "iiextmetadatafilter": "Artist|LicenseShortName"])
    }

    private static func api(_ host: String, _ items: [String: String]) -> URL {
        var c = URLComponents()
        c.scheme = "https"
        c.host = host
        c.path = "/w/api.php"
        c.queryItems = items.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return c.url!
    }

    /// The first search result (in rank order) that has a lead image: its thumbnail and file name.
    static func pageImage(_ data: Data) -> (thumb: URL, file: String)? {
        guard let pages = pages(data) else { return nil }
        for p in pages.sorted(by: { ($0["index"] as? Int ?? 99) < ($1["index"] as? Int ?? 99) }) {
            if let t = p["thumbnail"] as? [String: Any], let src = t["source"] as? String, let url = URL(string: src),
               let file = p["pageimage"] as? String { return (url, file) }
        }
        return nil
    }

    /// The first ranked Commons file that is a photo-like bitmap, with its credit.
    static func commonsHit(_ data: Data) -> (thumb: URL, credit: String?)? {
        guard let pages = pages(data) else { return nil }
        for p in pages.sorted(by: { ($0["index"] as? Int ?? 99) < ($1["index"] as? Int ?? 99) }) {
            guard let info = (p["imageinfo"] as? [[String: Any]])?.first, let mime = info["mime"] as? String,
                  mime == "image/jpeg" || mime == "image/png" || mime == "image/webp",
                  let src = info["thumburl"] as? String, let url = URL(string: src) else { continue }
            return (url, credit(fromInfo: info))
        }
        return nil
    }

    /// "Photo: <author>, <licence>, Wikimedia Commons" from a file's imageinfo.
    static func credit(_ data: Data) -> String? {
        guard let info = (pages(data)?.first?["imageinfo"] as? [[String: Any]])?.first else { return nil }
        return credit(fromInfo: info)
    }

    private static func credit(fromInfo info: [String: Any]) -> String? {
        let meta = info["extmetadata"] as? [String: Any]
        func value(_ k: String) -> String? {
            guard let v = (meta?[k] as? [String: Any])?["value"] as? String else { return nil }
            let plain = plainText(v)
            return plain.isEmpty ? nil : plain
        }
        let licence = value("LicenseShortName")
        var author = value("Artist")
        if let a = author, a.count > 48 { author = String(a.prefix(46)) + "…" }
        guard licence != nil || author != nil else { return nil }
        return "Photo: " + [author, licence, "Wikimedia Commons"].compactMap { $0 }.joined(separator: ", ")
    }

    /// An HTML attribution as plain words: tags dropped, entities read, spaces tidied.
    static func plainText(_ html: String) -> String {
        var s = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        for (e, c) in ["&amp;": "&", "&quot;": "\"", "&#39;": "'", "&lt;": "<", "&gt;": ">", "&nbsp;": " "] { s = s.replacingOccurrences(of: e, with: c) }
        return s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    private static func pages(_ data: Data) -> [[String: Any]]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let query = root["query"] as? [String: Any] else { return nil }
        if let list = query["pages"] as? [[String: Any]] { return list }
        if let dict = query["pages"] as? [String: [String: Any]] { return Array(dict.values) }   // formatversion 1
        return nil
    }

    private static func download(_ url: URL, credit: String?, fetch: Fetch) async -> Photo? {
        guard let got = try? await fetch(url), !got.data.isEmpty, got.data.count <= maxPhotoBytes else { return nil }
        let ext = url.pathExtension.lowercased()
        let mime = got.mime.flatMap { $0.hasPrefix("image/") ? $0 : nil }
            ?? (ext == "png" ? "image/png" : ext == "webp" ? "image/webp" : "image/jpeg")
        return Photo(dataURL: "data:\(mime);base64," + got.data.base64EncodedString(), credit: credit ?? "Photo: Wikimedia Commons")
    }

    // MARK: Molecules

    /// The molecule as the engine draws it: {"atoms": [["O", x, y, z], …], "bonds": [[i, j, order], …]}.
    /// 3D asks for PubChem's conformer and falls back to the flat drawing.
    public static func molecule(_ name: String, threeD: Bool, fetch: Fetch) async -> String? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n.count <= 80 else { return nil }
        for record in threeD ? ["3d", "2d"] : ["2d"] {
            if let data = try? await fetch(pubchem(n, record: record)).data, let json = moleculeJSON(data) { return json }
        }
        return nil
    }

    static func pubchem(_ name: String, record: String) -> URL {
        var c = URLComponents()
        c.scheme = "https"
        c.host = "pubchem.ncbi.nlm.nih.gov"
        c.percentEncodedPath = "/rest/pug/compound/name/" + (name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? name) + "/JSON"
        c.queryItems = [URLQueryItem(name: "record_type", value: record)]
        return c.url!
    }

    static func moleculeJSON(_ data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let c = (root["PC_Compounds"] as? [[String: Any]])?.first,
              let atoms = c["atoms"] as? [String: Any], let aids = atoms["aid"] as? [Int], let elements = atoms["element"] as? [Int],
              aids.count == elements.count, !aids.isEmpty, aids.count <= maxAtoms,
              let coords = (c["coords"] as? [[String: Any]])?.first, let caids = coords["aid"] as? [Int],
              let conf = (coords["conformers"] as? [[String: Any]])?.first,
              let xs = conf["x"] as? [Double], let ys = conf["y"] as? [Double], xs.count == caids.count, ys.count == caids.count
        else { return nil }
        let zs = conf["z"] as? [Double]
        var at: [Int: (Double, Double, Double)] = [:]
        for (i, aid) in caids.enumerated() { at[aid] = (xs[i], ys[i], zs.map { $0.count > i ? $0[i] : 0 } ?? 0) }
        var index: [Int: Int] = [:]
        var outAtoms: [String] = []
        for (i, aid) in aids.enumerated() {
            guard let p = at[aid] else { return nil }
            index[aid] = i
            outAtoms.append("[\"\(symbol(elements[i]))\",\(number(p.0)),\(number(p.1)),\(number(p.2))]")
        }
        var outBonds: [[Int]] = []
        if let b = c["bonds"] as? [String: Any], let a1 = b["aid1"] as? [Int], let a2 = b["aid2"] as? [Int] {
            let orders = b["order"] as? [Int] ?? Array(repeating: 1, count: a1.count)
            for k in 0..<min(a1.count, a2.count) { if let i = index[a1[k]], let j = index[a2[k]] { outBonds.append([i, j, k < orders.count ? max(1, min(3, orders[k])) : 1]) } }
        }
        return "{\"atoms\":[" + outAtoms.joined(separator: ",") + "],\"bonds\":[" + outBonds.map { "[\($0[0]),\($0[1]),\($0[2])]" }.joined(separator: ",") + "]}"
    }

    /// A coordinate to three places, as JSON writes a number: "2.537", "-0.155", "0".
    static func number(_ v: Double) -> String {
        guard v.isFinite else { return "0" }
        var s = String(format: "%.3f", v)
        while s.contains("."), s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s == "-0" ? "0" : s
    }

    static func symbol(_ z: Int) -> String {
        let table = ["H", "He", "Li", "Be", "B", "C", "N", "O", "F", "Ne", "Na", "Mg", "Al", "Si", "P", "S", "Cl", "Ar", "K", "Ca",
                     "Sc", "Ti", "V", "Cr", "Mn", "Fe", "Co", "Ni", "Cu", "Zn", "Ga", "Ge", "As", "Se", "Br", "Kr", "Rb", "Sr", "Y", "Zr",
                     "Nb", "Mo", "Tc", "Ru", "Rh", "Pd", "Ag", "Cd", "In", "Sn", "Sb", "Te", "I", "Xe", "Cs", "Ba"]
        if z == 78 { return "Pt" }
        if z == 79 { return "Au" }
        if z == 80 { return "Hg" }
        if z == 82 { return "Pb" }
        return z >= 1 && z <= table.count ? table[z - 1] : "X"
    }
}
