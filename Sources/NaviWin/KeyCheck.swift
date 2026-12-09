import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import NaviCore

/// The API key's check, the Windows twin of the Mac's `Connection.check`: one cheap request,
/// `GET /v1/models`, whose answer is also the list of models the key can use. Settings' Model
/// menu reads its names and each family's newest model from that list (`ClaudeModels`), so
/// nothing in the shell names a model version. The key itself is never shown or logged.
enum KeyCheck {
    static let url = URL(string: "https://api.anthropic.com/v1/models?limit=100")!

    /// The models a reply lists, or nil when it isn't a list worth keeping: not a 200, or no
    /// model in it that Navi can use. The list already kept then stays.
    static func models(status: Int, body: Data) -> [ClaudeModels.Model]? {
        guard status == 200 else { return nil }
        let list = ClaudeModels.parse(body)
        return list.isEmpty ? nil : list
    }

    /// Asks Anthropic which models the key can use and keeps the list. `done` runs on the main
    /// thread with whether the list kept has changed.
    static func run(key: String, then done: @escaping (Bool) -> Void = { _ in }) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        URLSession.shared.dataTask(with: request) { data, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let list = models(status: status, body: data ?? Data())
            DispatchQueue.main.async {
                guard let list, list != Settings.shared.claudeModels else { return done(false) }
                Settings.shared.claudeModels = list
                trace("Connection: Anthropic lists \(list.count) model\(list.count == 1 ? "" : "s") for the key; newest \(list[0].id)")
                done(true)
            }
        }.resume()
    }
}
