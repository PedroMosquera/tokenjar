import Foundation
import Testing
@testable import TokenjarCore

struct PriceTableTests {
    static let fixtures = TestPaths.fixtures.appending(path: "Pricing")
    static let bundled = TestPaths.repository.appending(path: "Resources/pricing.json")

    static func price(_ input: Double, source: String = "test") -> ModelPrice {
        ModelPrice(input: input, output: input * 5, cacheRead: input / 10, cacheWrite5m: input * 1.25, cacheWrite1h: input * 2, source: source, asOf: "2026-10-10")
    }

    let table = PriceTable(
        prices: [
            "claude-opus-5-5": ModelPrice(input: 4, output: 20, cacheRead: 0.2, cacheWrite5m: 5, cacheWrite1h: 8, source: "opus-5-5", asOf: "2026-10-10"),
            "claude-opus-5": price(5, source: "opus-5"),
            "claude-haiku-4-5": price(1, source: "haiku-4-5"),
            "gpt-5.5": price(5, source: "gpt-5.5"),
        ],
        aliases: ["opus": "claude-opus-5-5"]
    )

    @Test(arguments: [
        ("claude-opus-5-5", "opus-5-5"),
        ("claude-opus-5", "opus-5"),
        ("Claude-Opus-5-5", "opus-5-5"),
        ("opus", "opus-5-5"),
        ("anthropic/claude-opus-5-5", "opus-5-5"),
        ("openai/gpt-5.5", "gpt-5.5"),
        ("anthropic.claude-opus-5-5", "opus-5-5"),
        ("global.anthropic.claude-opus-5-5", "opus-5-5"),
        ("us.anthropic.claude-haiku-4-5-20251001-v1:0", "haiku-4-5"),
        ("claude-haiku-4-5@20251001", "haiku-4-5"),
        ("claude-haiku-4-5-20251001", "haiku-4-5"),
        ("claude-opus-5-5[1m]", "opus-5-5"),
        ("gpt-5.5-2026-04-23", "gpt-5.5"),
    ])
    func resolvesProviderSpellings(model: String, expected: String) {
        #expect(table.price(for: model)?.source == expected)
    }

    @Test(arguments: ["glm-5.2", "<synthetic>", "", "claude-sonnet-5", "gpt-5"])
    func unknownModelsHaveNoPrice(model: String) {
        #expect(table.price(for: model) == nil)
    }

    @Test(arguments: ["gpt-5.5-pro", "gpt-5.5-cyber", "gpt-5.5-codex", "claude-opus-5-6", "claude-opus-5-5-fast"])
    func siblingsOfAPricedModelAreUnpriced(model: String) {
        #expect(table.price(for: model) == nil)
    }

    @Test func normalizationLeavesOrdinaryVersionSuffixesAlone() {
        #expect(PriceTable.normalize("deepseek-v3") == "deepseek-v3")
        #expect(PriceTable.normalize("gpt-6.1-sol") == "gpt-6.1-sol")
        #expect(PriceTable.normalize("claude-3-5-sonnet-20240620") == "claude-3-5-sonnet")
        #expect(PriceTable.normalize("eu.anthropic.claude-sonnet-4-5-20250929-v1:0") == "claude-sonnet-4-5")
    }

    @Test func overrideReplacesEntriesModelByModel() throws {
        let loaded = PriceTable.load(bundled: Self.fixtures.appending(path: "base.json"), override: Self.fixtures.appending(path: "override.json"))

        #expect(loaded.price(for: "model-a")?.input == 1)
        let b = try #require(loaded.price(for: "model-b"))
        #expect(b == ModelPrice(input: 30, output: 150, cacheRead: 3, cacheWrite5m: 37.5, cacheWrite1h: 60, source: "", asOf: ""))
        #expect(loaded.price(for: "model-c")?.source == "my contract")
        #expect(loaded.price(for: "a-legacy")?.input == 1)
        #expect(loaded.price(for: "b-legacy")?.input == 0.5)
    }

    /// An override that holds only plans still loads, and each plan in it replaces the bundled one of the same name.
    @Test func overrideReplacesAndAddsPlansPlanByPlan() throws {
        let loaded = PriceTable.load(bundled: Self.fixtures.appending(path: "base.json"), override: Self.fixtures.appending(path: "plans-override.json"))

        #expect(loaded.planPrice(provider: .claude, plan: "Pro") == PlanPrice(monthlyUSD: 20, source: "https://example.test/pro", asOf: "2026-01-01"))
        #expect(loaded.planPrice(provider: .claude, plan: "Max 20x") == PlanPrice(monthlyUSD: 180, source: "", asOf: ""))
        #expect(loaded.planPrice(provider: .codex, plan: "Pro")?.source == "my invoice")
        #expect(loaded.price(for: "model-a")?.input == 1)
    }

    @Test func unknownPlansHaveNoPrice() {
        let loaded = PriceTable.load(bundled: Self.fixtures.appending(path: "base.json"), override: nil)
        #expect(loaded.planPrice(provider: .claude, plan: "Pro")?.monthlyUSD == 20)
        #expect(loaded.planPrice(provider: .claude, plan: "Enterprise") == nil)
        #expect(loaded.planPrice(provider: .codex, plan: "Pro") == nil)
    }

    @Test func missingOrInvalidFilesContributeNothing() {
        let base = Self.fixtures.appending(path: "base.json")
        let missing = Self.fixtures.appending(path: "does-not-exist.json")
        #expect(PriceTable.load(bundled: nil, override: nil).prices.isEmpty)
        #expect(PriceTable.load(bundled: missing, override: base).prices.keys.sorted() == ["model-a", "model-b"])
        #expect(PriceTable.load(bundled: base, override: missing).prices.keys.sorted() == ["model-a", "model-b"])
        let wrongUnit = PriceTable.load(bundled: base, override: Self.fixtures.appending(path: "wrong-unit.json"))
        #expect(wrongUnit.price(for: "model-a")?.input == 1)
    }

    // MARK: Cost

    func row(
        model: String = "claude-opus-5-5", reported: Double? = nil, input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite5m: Int = 0,
        cacheWrite1h: Int = 0, webSearches: Int = 0
    ) -> DailyUsageRow {
        DailyUsageRow(
            day: Date(timeIntervalSince1970: 0), accountID: "acct", harness: .claudeCode, model: model, project: nil, requests: 1,
            inputTokens: input, outputTokens: output, cacheReadTokens: cacheRead, cacheWrite5mTokens: cacheWrite5m, cacheWrite1hTokens: cacheWrite1h,
            reasoningTokens: 0, reportedCostUSD: reported, unpricedInputTokens: input, unpricedOutputTokens: output,
            unpricedCacheReadTokens: cacheRead, unpricedCacheWrite5mTokens: cacheWrite5m, unpricedCacheWrite1hTokens: cacheWrite1h,
            unpricedWebSearchRequests: webSearches
        )
    }

    @Test func pricesEveryTokenKindPerMillion() throws {
        let priced = table.priced(row(input: 1_000_000, output: 500_000, cacheRead: 2_000_000, cacheWrite5m: 100_000, cacheWrite1h: 10_000))
        let cost = try #require(priced.cost)
        let expected = [1 * 4.0, 0.5 * 20.0, 2 * 0.2, 0.1 * 5.0, 0.01 * 8.0].reduce(0, +)
        #expect(abs(cost - expected) < 1e-9)
        #expect(priced.isEstimate)
    }

    @Test func addsReportedCostToTheEstimateForUnpricedTokens() throws {
        var mixed = row(reported: 1.5, input: 1_000_000)
        mixed.inputTokens = 3_000_000
        let priced = table.priced(mixed)
        #expect(abs(try #require(priced.cost) - 5.5) < 1e-9)
        #expect(priced.isEstimate)
    }

    @Test func reportedCostAloneIsNotAnEstimate() {
        var reportedOnly = row(reported: 2.25)
        reportedOnly.inputTokens = 1_000_000
        #expect(table.priced(reportedOnly) == PricedUsageRow(row: reportedOnly, cost: 2.25, isEstimate: false))
        #expect(table.priced(row(model: "glm-5.2", reported: 2.25)).cost == 2.25)
    }

    @Test func noPriceAndNothingReportedHasNoCost() {
        let priced = table.priced(row(model: "glm-5.2", input: 1_000))
        #expect(priced.cost == nil)
        #expect(!priced.isEstimate)
    }

    @Test func webSearchesArePricedPerThousandOnTopOfTokens() throws {
        var withSearch = table
        withSearch.prices["claude-opus-5-5"]?.webSearchPer1k = 10

        let priced = withSearch.priced(row(output: 1_000_000, webSearches: 3))

        #expect(abs(try #require(priced.cost) - (20 + 0.03)) < 1e-9)
        let searchesOnly = withSearch.priced(row(webSearches: 1))
        #expect(abs(try #require(searchesOnly.cost) - 0.01) < 1e-12)
        #expect(searchesOnly.isEstimate)
    }

    @Test func webSearchesWithoutAPublishedRateAddNothing() {
        #expect(table.priced(row(output: 1_000_000, webSearches: 3)).cost == 20)
    }

    @Test func knownModelWithNoTokensCostsZero() {
        let priced = table.priced(row())
        #expect(priced.cost == 0)
        #expect(!priced.isEstimate)
    }

    // MARK: Bundled table

    @Test func bundledTableIsWellFormedAndSourced() throws {
        let data = try Data(contentsOf: Self.bundled)
        let file = try PriceFile.decode(data)
        #expect(file.version == 1 && file.currency == "USD" && file.unit == "per_million_tokens")
        #expect(!file.models.isEmpty)
        for (id, price) in file.models {
            #expect(id == id.lowercased(), "\(id) is not lowercase")
            #expect(price.source.hasPrefix("https://"), "\(id) has no source URL")
            #expect(price.asOf.wholeMatch(of: #/\d{4}-\d{2}-\d{2}/#) != nil, "\(id) has no asOf date")
            #expect(price.input > 0 && price.output > price.input, "\(id) input/output look wrong")
            #expect(price.cacheRead <= price.input, "\(id) cache read should not cost more than input")
            #expect(price.cacheWrite5m >= price.input && price.cacheWrite1h >= price.cacheWrite5m, "\(id) cache writes look wrong")
        }
        for (alias, target) in file.aliases ?? [:] {
            #expect(file.models[target] != nil, "alias \(alias) points at missing \(target)")
        }
    }

    @Test func bundledPlansAreSourcedAndDated() throws {
        let file = try PriceFile.decode(Data(contentsOf: Self.bundled))
        let plans = try #require(file.plans)
        #expect(!plans.isEmpty)
        for (provider, entries) in plans {
            #expect(ProviderID(rawValue: provider) != nil, "\(provider) is not a provider id")
            for (plan, price) in entries {
                #expect(price.monthlyUSD > 0, "\(provider) \(plan) has no price")
                #expect(price.source.hasPrefix("https://"), "\(provider) \(plan) has no source URL")
                #expect(price.asOf.wholeMatch(of: #/\d{4}-\d{2}-\d{2}/#) != nil, "\(provider) \(plan) has no asOf date")
            }
        }
    }

    /// US monthly list prices read from the providers' own pages. A label that stands for more than one price (Codex's
    /// "Pro" for every Pro tier, a Business seat of either kind) or for no list price at all is left out, so the
    /// dashboard shows nothing rather than a wrong multiple.
    @Test(arguments: [
        (ProviderID.claude, "Pro", 20.0), (.claude, "Max", 100), (.claude, "Ultra", 200), (.claude, "Team", 25),
        (.claude, "Team Premium", 125), (.codex, "Go", 8), (.codex, "Plus", 20), (.opencodeGo, "Go", 10),
    ])
    func bundledPlanPrices(provider: ProviderID, plan: String, monthlyUSD: Double) {
        let table = PriceTable.load(bundled: Self.bundled, override: nil)
        #expect(table.planPrice(provider: provider, plan: plan)?.monthlyUSD == monthlyUSD)
    }

    @Test(arguments: [
        (ProviderID.claude, "Max 5x"), (.claude, "Max 20x"), (.claude, "Enterprise"), (.claude, "Enterprise (usage-based)"), (.codex, "Free"),
        (.codex, "Pro"), (.codex, "Business"), (.codex, "Edu"), (.codex, "Enterprise"), (.copilot, "Pro"),
    ])
    func bundledTableLeavesOutPlansWithoutOneListPrice(provider: ProviderID, plan: String) {
        #expect(PriceTable.load(bundled: Self.bundled, override: nil).planPrice(provider: provider, plan: plan) == nil)
    }

    /// The multipliers below look like typos of the usual 0.1x and are not: Anthropic's are in the footnotes under its model
    /// table, OpenAI's follow from its cached-input prices, and gpt-5.5-pro has no cached rate, so it bills as input.
    @Test func bundledCacheReadsKeepThePublishedMultipliers() throws {
        let file = try PriceFile.decode(Data(contentsOf: Self.bundled))
        let published: [String: Double] = [
            "claude-fable-5-2": 0.025, "claude-fable-5-2+fast": 0.025, "claude-fable-5-1": 0.025,
            "claude-opus-5-6": 0.05, "claude-opus-5-6+fast": 0.05, "claude-sonnet-5-6": 0.05,
            "claude-opus-5-5": 0.05, "claude-opus-5-5+fast": 0.05, "claude-sonnet-5-5": 0.05,
            "gpt-6.3-astra": 0.05, "gpt-6.2-sol": 0.05, "gpt-6.1-sol": 0.05, "gpt-5.5-pro": 1,
            "gpt-6.2-astra": 0.05, "gpt-6.1-terra": 0.05,
            "gemini-4-neon": 0.05, "gemini-4-carbon": 0.05, "gemini-4-argon": 0.05, "gemini-4-hydrogen": 0.05,
            "gemini-helium": 0.05, "kimi-k3.1-pro-highspeed": 0.05, "kimi-k3.2-flash": 0.02,
        ]
        for (id, price) in file.models {
            let expected = published[id] ?? 0.1
            #expect(abs(price.cacheRead / price.input - expected) < 1e-9, "\(id) cache read is \(price.cacheRead / price.input)x input, published \(expected)x")
        }
    }

    @Test func bundledTablePricesGPT55VariantsAtTheirOwnRates() throws {
        let loaded = PriceTable.load(bundled: Self.bundled, override: nil)
        let pro = try #require(loaded.price(for: "gpt-5.5-pro"))
        #expect([pro.input, pro.cacheRead, pro.cacheWrite5m, pro.output] == [30, 30, 30, 180])
        let cyber = try #require(loaded.price(for: "openai/gpt-5.5-cyber"))
        #expect([cyber.input, cyber.cacheRead, cyber.cacheWrite5m, cyber.output] == [12.5, 1.25, 12.5, 75])
    }

    @Test(arguments: [
        ("claude-haiku-5-5", 100_000, "claude-haiku-5-5"),
        ("claude-haiku-5-5", 100_001, "claude-haiku-5-5>100k"),
        ("claude-haiku-5-5-20261001", 50_000, "claude-haiku-5-5-20261001"),
        ("us.anthropic.claude-haiku-5-5-20261001-v1:0", 150_000, "claude-haiku-5-5>100k"),
        ("claude-opus-5-5", 900_000, "claude-opus-5-5"),
        ("glm-5.2", 900_000, "glm-5.2"),
    ])
    func billedModelSplitsOnlyModelsPricedByPromptLength(model: String, promptTokens: Int, expected: String) {
        #expect(PriceTable.billedModel(model, promptTokens: promptTokens) == expected)
    }

    @Test(arguments: [
        ("claude-opus-5-5", true, "claude-opus-5-5+fast"),
        ("claude-opus-5-5[1m]", true, "claude-opus-5-5+fast"),
        ("claude-opus-5-20261001", true, "claude-opus-5+fast"),
        ("claude-opus-5-5", false, "claude-opus-5-5"),
        ("glm-5.2", true, "glm-5.2+fast"),
    ])
    func billedModelSplitsFastModeRequests(model: String, fast: Bool, expected: String) {
        #expect(PriceTable.billedModel(model, promptTokens: 1_000, fast: fast) == expected)
    }

    /// Fast mode publishes its own input and output rates, and prompt caching multipliers apply on top of them.
    @Test(arguments: [("claude-fable-5-2", 16.0, 80.0), ("claude-opus-5-6", 8.0, 40.0), ("claude-opus-5-5", 8.0, 40.0), ("claude-opus-5", 10.0, 50.0)])
    func bundledTablePricesFastModeAtItsPublishedRates(model: String, input: Double, output: Double) throws {
        let loaded = PriceTable.load(bundled: Self.bundled, override: nil)
        let standard = try #require(loaded.price(for: model))
        let fast = try #require(loaded.price(for: PriceTable.billedModel(model, promptTokens: 1_000, fast: true)))
        #expect([fast.input, fast.output] == [input, output])
        #expect(abs(fast.cacheRead / fast.input - standard.cacheRead / standard.input) < 1e-12)
        #expect(fast.cacheWrite5m == input * 1.25 && fast.cacheWrite1h == input * 2)
    }

    @Test func bundledTablePricesWebSearchForEveryClaudeModel() throws {
        let file = try PriceFile.decode(Data(contentsOf: Self.bundled))
        for (id, price) in file.models {
            #expect(price.webSearchPer1k == (id.hasPrefix("claude-") ? 10 : nil), "\(id) web search is \(String(describing: price.webSearchPer1k))")
        }
    }

    @Test func bundledTableBillsLongHaiku55PromptsAtFiveTimesEveryRate() throws {
        let loaded = PriceTable.load(bundled: Self.bundled, override: nil)
        let short = try #require(loaded.price(for: PriceTable.billedModel("claude-haiku-5-5", promptTokens: 100_000)))
        let long = try #require(loaded.price(for: PriceTable.billedModel("claude-haiku-5-5", promptTokens: 100_001)))
        let rates = { (p: ModelPrice) in [p.input, p.output, p.cacheRead, p.cacheWrite5m, p.cacheWrite1h] }
        for (s, l) in zip(rates(short), rates(long)) {
            #expect(abs(l - 5 * s) < 1e-12, "long-prompt rate \(l) is not 5x \(s)")
        }
    }

    /// Fable 5.2 costs less than 5.1, and gpt-6.3-astra less than gpt-6-astra, so neither can borrow its sibling's rates.
    @Test(arguments: [
        ("claude-fable-5-2", [8.0, 40, 0.2, 10, 16]),
        ("gpt-6.3-astra", [8, 40, 0.4, 10, 10]),
        ("gpt-6.2-sol", [2, 10, 0.1, 2.5, 2.5]),
        ("gpt-6-luna", [0.1, 0.5, 0.01, 0.125, 0.125]),
        ("claude-opus-5-6", [4, 20, 0.2, 5, 8]),
        ("claude-sonnet-5-6", [2, 10, 0.1, 2.5, 4]),
        ("gpt-6.2-astra", [8, 40, 0.4, 10, 10]),
        ("gpt-6.1-terra", [1, 5, 0.05, 1.25, 1.25]),
        ("gpt-6-sol", [2, 10, 0.2, 2.5, 2.5]),
        ("gpt-5.6-sol", [5, 30, 0.5, 6.25, 6.25]),
        ("gpt-5.6-terra", [2, 12, 0.2, 2.5, 2.5]),
        ("gpt-5.6-luna", [0.2, 1.2, 0.02, 0.25, 0.25]),
    ] as [(String, [Double])])
    func bundledTablePricesNewerModelsAtTheirOwnRates(model: String, rates: [Double]) throws {
        let price = try #require(PriceTable.load(bundled: Self.bundled, override: nil).price(for: model))
        #expect([price.input, price.output, price.cacheRead, price.cacheWrite5m, price.cacheWrite1h] == rates)
    }

    /// Model ids `agy models` lists, plus the Claude 5.6 ids it does not list yet. The endings match the thinking levels on Google's model pages, which list one
    /// price per model with thinking tokens included.
    @Test(arguments: [
        ("gemini-4-neon", "low medium high xhigh", "3.0 15.0 0.15"),
        ("gemini-4-hydrogen", "low medium high xhigh", "1.5 7.5 0.075"),
        ("gemini-helium", "low medium high xhigh", "1.5 7.5 0.075"),
        ("gemini-4-carbon", "low medium high", "4.0 20.0 0.2"),
        ("gemini-4-argon", "low medium high", "4.0 20.0 0.2"),
        ("gemini-3.8-flash", "low medium high", "0.75 3.75 0.075"),
        ("claude-opus-5-6", "low medium high max", "4.0 20.0 0.2"),
        ("claude-sonnet-5-6", "low medium high max", "2.0 10.0 0.1"),
        ("claude-opus-5-5", "low medium high max", "4.0 20.0 0.2"),
        ("claude-sonnet-5-5", "low medium high max", "2.0 10.0 0.1"),
    ])
    func bundledTablePricesTheModelsAgyOffers(model: String, levels: String, rates: String) {
        let table = PriceTable.load(bundled: Self.bundled, override: nil)
        for id in [model] + levels.split(separator: " ").map({ "\(model)-\($0)" }) {
            #expect(table.price(for: id).map { "\($0.input) \($0.output) \($0.cacheRead)" } == rates, "\(id)")
        }
    }

    /// Kimi Code logs its own short ids, and Moonshot's price page lists the API ids.
    @Test(arguments: [
        ("k3.2-flash", "kimi-k3.2-flash", [0.3, 1.2, 0.006, 0.3, 0.6]),
        ("k3.1-pro", "kimi-k3.1-pro", [2, 10, 0.2, 2, 4]),
        ("k3.1-pro-highspeed", "kimi-k3.1-pro-highspeed", [4, 20, 0.2, 4, 8]),
        ("k3", "kimi-k3", [3, 15, 0.3, 3, 6]),
        ("k3-256k", "kimi-k3", [3, 15, 0.3, 3, 6]),
    ] as [(String, String, [Double])])
    func bundledTablePricesTheModelsKimiCodeOffers(logged: String, api: String, rates: [Double]) throws {
        let table = PriceTable.load(bundled: Self.bundled, override: nil)
        for id in [logged, api] {
            let price = try #require(table.price(for: id), "\(id)")
            #expect([price.input, price.output, price.cacheRead, price.cacheWrite5m, price.cacheWrite1h] == rates, "\(id)")
        }
    }

    /// The `kimi-for-coding` ids name whatever model Kimi Code serves under them at the time, and the others have no published rate.
    @Test(arguments: ["kimi-for-coding", "kimi-for-coding-highspeed", "codex-auto-review", "gpt-reserve", "gemini-pro-orchestrator"])
    func bundledTableLeavesOutModelsWithoutOneRate(model: String) {
        #expect(PriceTable.load(bundled: Self.bundled, override: nil).price(for: model) == nil)
    }

    /// Model ids Claude Code and Codex wrote to their logs as of 2026-12-22.
    @Test(arguments: [
        "claude-opus-5-6", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5", "claude-sonnet-5", "claude-fable-5-2", "claude-fable-5-1", "claude-fable-5",
        "claude-haiku-5-5", "claude-haiku-4-5-20251001", "gpt-5.5", "gpt-6.1-sol", "gpt-6-astra", "gpt-6.3-astra", "gpt-6.2-sol", "gpt-6-luna",
    ])
    func bundledTablePricesModelsSeenLocally(model: String) {
        let loaded = PriceTable.load(bundled: Self.bundled, override: nil)
        #expect(loaded.price(for: model) != nil)
    }
}
