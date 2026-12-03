import Foundation

/// Checks for how Claude's models are named and chosen: families, never versions, with the
/// number read from Anthropic's list or from Claude's own reply.
enum ClaudeModelsChecks {
    static func run(_ check: (String, Bool) -> Void) {
        // Names from ids.
        check("claude models: an id reads as its family and number",
              ClaudeModels.readable("claude-opus-5-5") == "Opus 5.5" && ClaudeModels.readable("claude-haiku-5") == "Haiku 5")
        check("claude models: a date or a context suffix isn't part of the name",
              ClaudeModels.readable("claude-sonnet-5-5-20260921") == "Sonnet 5.5" && ClaudeModels.readable("claude-opus-5-5[1m]") == "Opus 5.5")
        check("claude models: the older number-first ids read the same way",
              ClaudeModels.readable("claude-3-5-sonnet-20241022") == "Sonnet 3.5")
        check("claude models: an id of another shape is shown as it is",
              ClaudeModels.readable("gpt-9") == "gpt-9" && ClaudeModels.readable("claude-opus-5-5-preview-2") == "claude-opus-5-5-preview-2")

        // Anthropic's list.
        let served = """
        {"data":[
          {"type":"model","id":"claude-opus-6","display_name":"Claude Opus 6","line":"opus","lifecycle":"active","capabilities":{"image_input":{"supported":true}}},
          {"type":"model","id":"claude-quill-1","display_name":"Claude Quill 1","line":"quill","lifecycle":"active","capabilities":{"image_input":{"supported":true}}},
          {"type":"model","id":"claude-opus-5-5","display_name":"Claude Opus 5.5","line":"opus","lifecycle":"active"},
          {"type":"model","id":"claude-sonnet-5-5","display_name":"Claude Sonnet 5.5","lifecycle":"active"},
          {"type":"model","id":"claude-haiku-5-5","display_name":"Claude Haiku 5.5","line":"haiku","lifecycle":"deprecated"},
          {"type":"model","id":"claude-haiku-5","display_name":"Claude Haiku 5","line":"haiku","lifecycle":"active","capabilities":{"image_input":{"supported":false}}},
          {"type":"model","id":"claude-haiku-4-5","display_name":"Claude Haiku 4.5","line":"haiku","lifecycle":"active"}
        ],"has_more":false,"first_id":"claude-opus-6","last_id":"claude-haiku-4-5"}
        """
        let list = ClaudeModels.parse(Data(served.utf8))
        check("claude models: the list keeps models in use that take pictures, in the order served",
              list.map(\.id) == ["claude-opus-6", "claude-quill-1", "claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-4-5"])
        check("claude models: a model listed without its family gets it from its id", list.first { $0.id == "claude-sonnet-5-5" }?.line == "sonnet")
        check("claude models: a reply that isn't a list gives no models", ClaudeModels.parse(Data("{\"error\":{}}".utf8)).isEmpty && ClaudeModels.parse(Data()).isEmpty)
        check("claude models: the usual three families come first, then any new one", ClaudeModels.lines(in: list) == ["opus", "sonnet", "haiku", "quill"])

        // What an API request names.
        check("claude models: a family is the newest model of it that Anthropic lists",
              ClaudeModels.apiModel("opus", list: list) == "claude-opus-6" && ClaudeModels.apiModel("haiku", list: list) == "claude-haiku-4-5")
        check("claude models: Default on a key is the newest Opus", ClaudeModels.apiModel("", list: list) == "claude-opus-6")
        check("claude models: with no list yet, the built-in ids stand in",
              ClaudeModels.apiModel("sonnet", list: []) == "claude-sonnet-5-5" && ClaudeModels.apiModel("", list: []) == "claude-opus-5-5")
        check("claude models: a full id chosen by hand is sent as it is", ClaudeModels.apiModel("claude-opus-5-5", list: list) == "claude-opus-5-5")

        // The menu.
        let bare = ClaudeModels.menu(backend: .cli, choice: "sonnet", listed: list, answered: [:])
        check("claude models: on a plan, before any answer, the menu is the bare families",
              bare.titles == ["Default", "Opus", "Sonnet", "Haiku"] && bare.values == ["", "opus", "sonnet", "haiku"] && bare.selected == 2 && bare.detail == nil)
        let learned = ClaudeModels.menu(backend: .cli, choice: "", listed: [],
                                        answered: ["cli:": "claude-opus-5-5", "cli:sonnet": "claude-sonnet-5-5-20260921", "api:haiku": "claude-haiku-4-5"])
        check("claude models: on a plan, a family shows the number Claude last answered as",
              learned.titles == ["Default", "Opus", "Sonnet 5.5", "Haiku"])
        check("claude models: Default says what it last answered as", learned.detail == "Last answered as Opus 5.5")
        let keyed = ClaudeModels.menu(backend: .api, choice: "", listed: list, answered: [:])
        check("claude models: on a key, every family shows Anthropic's newest, with any new family offered",
              keyed.titles == ["Default", "Opus 6", "Sonnet 5.5", "Haiku 4.5", "Quill 1"] && keyed.values == ["", "opus", "sonnet", "haiku", "quill"])
        check("claude models: on a key, Default says which model it is", keyed.detail == "Default is Opus 6")
        let odd = ClaudeModels.menu(backend: .cli, choice: "claude-opus-5-5", listed: [], answered: [:])
        check("claude models: a choice that isn't a family stays in the menu, selected",
              odd.values.last == "claude-opus-5-5" && odd.titles.last == "Opus 5.5" && odd.selected == 4)
        check("claude models: answers are remembered per connection and choice", ClaudeModels.key(.api, "") == "api:" && ClaudeModels.key(.cli, "opus") == "cli:opus")
    }
}
