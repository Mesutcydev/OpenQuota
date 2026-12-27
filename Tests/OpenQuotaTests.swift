import Foundation
import Testing
import UIKit
@testable import OpenQuota

private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

private let utc = BillingMonth.utc

// MARK: - Money

@Test func budgetInputReadsEitherSeparator() {
    let cases: [(String, Double?)] = [
        ("1.000,50", 1000.5), ("1,000.50", 1000.5), ("1000,5", 1000.5), ("1.000", 1000), ("1,000,000", 1_000_000),
        ("250", 250), ("5.", 5), ("", nil), ("abc", nil),
    ]
    for (text, value) in cases { #expect(BudgetEditor.parse(text) == value, "\(text)") }
}

@Test func xaiCreditKeepsItsSign() {
    #expect(XAIProvider.credit(from: Data(#"{"total":{"val":"-1000"}}"#.utf8)) == 10)
    #expect(XAIProvider.credit(from: Data(#"{"total":{"val":"250"}}"#.utf8)) == -2.5)
}

@Test func anthropicCostsAreCentsAndOpenAICostsAreDollars() throws {
    let now = date("2026-11-20T12:00:00Z")
    let anthropic = #"{"data":[{"starting_at":"2026-11-20T00:00:00Z","results":[{"amount":"123.45","currency":"USD"}]}]}"#
    #expect(try abs(AnthropicProvider.summarize(costData: Data(anthropic.utf8), now: now, calendar: utc).todayTotal - 1.2345) < 1e-9)
    let openAI = #"{"data":[{"start_time":1795132800,"results":[{"amount":{"value":123.45,"currency":"usd"}}]}]}"#
    #expect(try OpenAIProvider.summarize(costData: Data(openAI.utf8), now: now, calendar: utc).monthTotal == 123.45)
    #expect(AnthropicProvider.monthLabel(date("2026-11-01T00:00:00Z")).hasSuffix(" 1"))
}

@Test func figuresThatShowWhatIsLeftSaySo() {
    let premium = UsageMetric(id: "premium", title: "Premium requests", used: 180, limit: 300, remaining: 120, unit: .requests)
    #expect(premium.displayValue == 120)
    #expect(premium.leadTitle == "Premium requests left")
    let credits = UsageMetric(id: "credits", title: "Credits left", used: 1, limit: 5, remaining: 4, unit: .usd)
    #expect(credits.leadTitle == "Credits left")
    let window = UsageMetric(id: "5h", title: "5-hour window", used: 64, limit: 100, remaining: 36, unit: .percent)
    #expect(window.leadTitle == "5-hour window")
}

// MARK: - Spend by day

@Test func missedDaysShareTheRiseInsteadOfSpiking() {
    let account = UUID()
    var ledger = SpendLedger()
    // $10 a day, but nobody opened the app from the 13th to the 15th.
    for (day, total) in [(9, 90.0), (10, 100), (11, 110), (12, 120), (16, 160)] {
        ledger.record(account: account, monthToDate: total, at: date(String(format: "2026-11-%02dT12:00:00Z", day)), calendar: utc)
    }
    let days = ledger.daily(account: account, calendar: utc)
    #expect(days.map(\.amount) == Array(repeating: 10, count: 7))
    #expect(SpendSpike.detect(days, now: date("2026-11-16T13:00:00Z"), calendar: utc) == nil)

    ledger.record(account: account, monthToDate: 260, at: date("2026-11-17T12:00:00Z"), calendar: utc)
    #expect(SpendSpike.detect(ledger.daily(account: account, calendar: utc),
                              now: date("2026-11-17T13:00:00Z"), calendar: utc)?.today == 100)
}

@Test func newMonthStartsFromZero() {
    let account = UUID()
    var ledger = SpendLedger()
    ledger.record(account: account, monthToDate: 500, at: date("2026-11-30T12:00:00Z"), calendar: utc)
    ledger.record(account: account, monthToDate: 20, at: date("2026-12-02T12:00:00Z"), calendar: utc)
    #expect(ledger.daily(account: account, calendar: utc).map(\.amount) == [10, 10])
}

@Test func lastMonthsBillIsNotThisMonths() {
    var istanbul = Calendar(identifier: .gregorian)
    istanbul.timeZone = TimeZone(identifier: "Europe/Istanbul")!
    // 01:30 on 1 December in Istanbul is still November in UTC.
    #expect(!BillingMonth.isSettled(date("2026-11-30T22:30:00Z"), calendar: istanbul))
    #expect(BillingMonth.isSettled(date("2026-12-01T00:30:00Z"), calendar: istanbul))

    let snapshot = UsageSnapshot(accountID: UUID(), fetchedAt: date("2026-11-28T10:00:00Z"), metrics: [
        UsageMetric(id: "month-cost", title: "Spent this month", used: 500, unit: .usd)])
    #expect(BoardSummary.monthToDate(snapshot, now: date("2026-11-29T10:00:00Z")) == 500)
    #expect(BoardSummary.monthToDate(snapshot, now: date("2026-12-02T10:00:00Z")) == nil)
}

// MARK: - Alerts and resets

@MainActor
@Test func thresholdAlertsFireOncePerWindow() throws {
    let account = UUID(), now = date("2026-11-20T09:00:00Z")
    func metric(_ id: String, resets: Date?) -> UsageMetric {
        UsageMetric(id: id, title: id, used: 90, limit: 100, unit: .percent, resetsAt: resets)
    }
    let reset = date("2026-11-20T12:00:00Z")
    let first = try #require(AppModel.thresholdStamp(account: account, metric: metric("5h", resets: reset), sent: [], now: now))
    #expect(AppModel.thresholdStamp(account: account, metric: metric("5h", resets: reset.addingTimeInterval(20)), sent: [first], now: now) == nil)
    #expect(AppModel.thresholdStamp(account: account, metric: metric("5h", resets: reset.addingTimeInterval(5 * 3600)), sent: [first], now: now) != nil)
    #expect(AppModel.thresholdStamp(account: account, metric: metric("weekly", resets: reset), sent: [first], now: now) != nil)

    let limit = try #require(AppModel.thresholdStamp(account: account, metric: metric("ratelimit-tokens", resets: now), sent: [], now: now))
    #expect(AppModel.thresholdStamp(account: account, metric: metric("ratelimit-tokens", resets: now.addingTimeInterval(7200)), sent: [limit], now: now) == nil)
}

@Test func openRouterWindowsTurnOverAtMidnightUTC() {
    let friday = date("2026-11-20T09:00:00Z")
    #expect(OpenRouterProvider.parseReset("daily", now: friday) == date("2026-11-21T00:00:00Z"))
    #expect(OpenRouterProvider.parseReset("weekly", now: friday) == date("2026-11-23T00:00:00Z"))
    #expect(OpenRouterProvider.parseReset("monthly", now: friday) == date("2026-12-01T00:00:00Z"))
}

// MARK: - Sessions and identity

@Test func rolledSessionCookiesReplaceTheStoredOnes() throws {
    let response = try #require(HTTPURLResponse(
        url: URL(string: "https://chatgpt.com/api/auth/session")!, statusCode: 200, httpVersion: nil, headerFields: [
            "Set-Cookie": "token.0=new; Path=/; Secure, token.1=; Path=/; Expires=Thu, 01 Jan 1970 00:00:00 GMT, extra=1; Path=/"]))
    #expect(WebSession.renewed("token.0=old; token.1=b=c; keep=x", by: response) == "token.0=new; keep=x; extra=1")
}

@Test func alibabaWindowsParse() {
    let windows = AlibabaAccessKeyPlanProvider.windows(from: [
        "per1WeekPercentage": 0.25, "per5HourPercentage": 0.5, "per5HourResetTime": 1_795_132_800_000, "per1MonthResetTime": 1])
    #expect(windows.map(\.title) == ["5-hour window", "Weekly window"])
    #expect(windows.map(\.usedPercent) == [50, 25])
}

@Test func everyProviderHasAUniqueIDAndItsLogo() {
    let ids = ProviderRegistry.all.map(\.descriptor.id)
    #expect(Set(ids).count == ids.count)
    #expect(ids.filter { ProviderMark.logo($0) == nil } == ["litellm", "custom"])
}
