import Foundation
import Testing
@testable import Tokenjar
import TokenjarCore

struct FormattingTests {
    private let us = Locale(identifier: "en_US")
    private let decimalComma = Locale(identifier: "de_DE")

    /// A +5:45 zone no dev Mac runs in, so a formatter that falls back to the system zone goes red.
    private var kathmandu: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kathmandu")!
        return calendar
    }

    private func kathmanduDate(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        kathmandu.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private func clock(_ date: Date, now: Date, spoken: Bool = false, locale: String) -> String {
        Format.clockTime(date, now: now, spoken: spoken, locale: Locale(identifier: locale), calendar: kathmandu)
    }

    @Test func clockTimeSameDayReadsAtTheTime_AC_1() {
        let now = kathmanduDate(11, 26, 12, 0)
        #expect(clock(kathmanduDate(11, 26, 14, 30), now: now, locale: "en_GB") == "at 14:30")
        #expect(clock(kathmanduDate(11, 26, 14, 30), now: now, locale: "en_US") == "at 2:30\u{202F}PM")
        #expect(Format.clockTime(kathmanduDate(11, 26, 14, 30), now: now, atToday: false, locale: Locale(identifier: "en_GB"), calendar: kathmandu) == "14:30")
    }

    @Test func clockTimeWithinSixDaysLeadsWithTheWeekday_AC_1() {
        let now = kathmanduDate(11, 26, 12, 0)
        #expect(clock(kathmanduDate(11, 28, 1, 47), now: now, locale: "en_GB") == "Sat 01:47")
        #expect(clock(kathmanduDate(11, 28, 1, 47), now: now, locale: "en_US") == "Sat 1:47\u{202F}AM")
        #expect(clock(kathmanduDate(12, 2, 23, 59), now: now, locale: "en_GB") == "Wed 23:59")
    }

    @Test func clockTimeFromSevenDaysLeadsWithTheDate_AC_1() {
        let now = kathmanduDate(11, 26, 12, 0)
        #expect(clock(kathmanduDate(11, 30, 1, 47), now: kathmanduDate(11, 23, 12, 0), locale: "en_GB") == "30 Nov 01:47")
        #expect(clock(kathmanduDate(11, 30, 1, 47), now: kathmanduDate(11, 23, 12, 0), locale: "en_US") == "Nov 30 1:47\u{202F}AM")
        #expect(clock(kathmanduDate(12, 3, 9, 15), now: now, locale: "en_GB") == "3 Dec 09:15")
    }

    @Test func clockTimeCountsCalendarDaysNotElapsedHours_AC_1() {
        let lateNow = kathmanduDate(11, 26, 23, 50)
        #expect(clock(kathmanduDate(11, 27, 0, 10), now: lateNow, locale: "en_GB") == "Fri 00:10")
        #expect(clock(kathmanduDate(11, 26, 23, 59), now: lateNow, locale: "en_GB") == "at 23:59")
    }

    @Test func clockTimeSpokenSpellsOutWeekdayAndMonth_AC_2() {
        let now = kathmanduDate(11, 26, 12, 0)
        #expect(clock(kathmanduDate(11, 26, 14, 30), now: now, spoken: true, locale: "en_GB") == "at 14:30")
        #expect(clock(kathmanduDate(11, 28, 1, 47), now: now, spoken: true, locale: "en_GB") == "Saturday 01:47")
        #expect(clock(kathmanduDate(12, 3, 9, 15), now: now, spoken: true, locale: "en_US") == "December 3 9:15\u{202F}AM")
    }

    private func past(_ date: Date) -> String {
        Format.pastClockTime(date, now: kathmanduDate(11, 26, 12, 0), locale: Locale(identifier: "en_GB"), calendar: kathmandu)
    }

    @Test func aPastTimeOnTheSameDayIsTheClockAlone() {
        #expect(past(kathmanduDate(11, 26, 10, 0)) == "10:00")
    }

    @Test func aPastTimeWithinSixDaysLeadsWithTheWeekday() {
        #expect(past(kathmanduDate(11, 25, 23, 0)) == "Wed 23:00")
        #expect(past(kathmanduDate(11, 20, 10, 0)) == "Fri 10:00")
    }

    /// The weekday alone would read as today.
    @Test func aStartSevenDaysBackIsNamedByItsDate() {
        #expect(past(kathmanduDate(11, 19, 13, 0)) == "19 Nov 13:00")
    }

    /// Requests and money follow the locale, so token counts beside them must too, or "1.506" and "164.6M" share a row.
    @Test func tokensUseTheLocaleDecimalSeparator() {
        #expect(Format.tokens(1_506, locale: decimalComma) == "1,5k")
        #expect(Format.tokens(164_612_345, locale: decimalComma) == "164,6M")
        #expect(Format.tokens(2_345_678_901, locale: decimalComma) == "2,3B")
        #expect(Format.tokens(164_612_345, locale: us) == "164.6M")
        #expect(Format.tokens(999, locale: us) == "999")
    }

    @Test func tokensPickTheUnitAfterRounding() {
        #expect(Format.tokens(999_949, locale: us) == "999.9k")
        #expect(Format.tokens(999_950, locale: us) == "1.0M")
        #expect(Format.tokens(999_960_000, locale: us) == "1.0B")
    }

    @Test func wholeAmountsDropTheCents() {
        #expect(Format.money(30, locale: us) == "$30")
        #expect(Format.money(0, locale: us) == "$0")
        #expect(Format.money(12.4, locale: us) == "$12.40")
        #expect(Format.money(1_234.6, locale: us) == "$1,235")
    }

    @Test func theCentsRuleReadsTheAmountAsShown() {
        let summed = (0..<300).reduce(0.0) { total, _ in total + 0.1 }
        #expect(Format.money(summed, locale: us) == "$30")
        #expect(Format.money(29.999, locale: us) == "$30")
        #expect(Format.money(30.004, locale: us) == "$30")
        #expect(Format.money(99.999, locale: us) == "$100")
        #expect(Format.money(99.994, locale: us) == "$99.99")
        #expect(Format.money(12.4, locale: us) == "$12.40")
        #expect(Format.moneyUsed(29.999, of: 50, locale: us) == "$30 used of $50")
        #expect(Format.moneyUsed(12.4, of: 100, locale: us) == "$12.40 used of $100.00")
    }

    @Test func theCentsRuleRoundsAsTheFormatterDoes() {
        #expect(Format.money(2.005, locale: us) == "$2")
        #expect(Format.money(8.995, locale: us) == "$9")
        #expect(Format.money(0.005, locale: us) == "$0")
        #expect(Format.money(2.015, locale: us) == "$2.02")
    }

    @Test func anAmountAndItsLimitShareOnePrecision() {
        #expect(Format.moneyUsed(12.4, of: 100, locale: us) == "$12.40 used of $100.00")
        #expect(Format.moneyUsed(150.3, of: 200, locale: us) == "$150 used of $200")
        #expect(Format.moneyUsed(20, of: 100, locale: us) == "$20 used of $100")
    }

    /// A spend limit is money, so its amounts lead and the share and the reset go under the bar.
    @Test func aSpendLimitLeadsWithItsAmounts() {
        #expect(Format.moneyOf(477.15, of: 3000, locale: us) == "$477 of $3,000")
        #expect(Format.moneyOf(12.4, of: 50, locale: us) == "$12.40 of $50.00")
        let now = Date(timeIntervalSince1970: 1_791_660_000)
        let limit = UsageWindow(id: UsageWindow.spendCapID, label: "Spend limit", usedPercent: 35.2, resetsAt: now.addingTimeInterval(21 * 86_400 + 4 * 3600))
        #expect(Format.spendLimitDetail(limit, now: now) == "35% used · resets in 21d 4h")
        #expect(Format.spendLimitDetail(UsageWindow(id: UsageWindow.spendCapID, label: "Spend limit", usedPercent: 35.2), now: now) == "35% used")
        var over = limit
        over.usedPercent = 108
        let overMoney = MoneyLine(label: "Extra usage", amount: 3_240, limit: 3_000, currency: "USD")
        #expect(Format.spendLimitDetail(over, money: overMoney, now: now, locale: us) == "108% used · $240 over · resets in 21d 4h")
    }

    /// The detail line says what kind of budget it is and how far through the day, so no duration reads as an amount.
    @Test func todayLeadsWithItsAmountsAndSaysTheRestUnderTheBar() {
        let utc = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_791_660_000)
        func day(_ spent: Double, _ budget: Double, recommended: Bool = false, from: Date? = nil) -> DailySpend {
            DailySpend(
                spent: spent, budget: budget, isRecommended: recommended, currency: "USD", dayStart: now.addingTimeInterval(-19 * 3600),
                dayEnd: now.addingTimeInterval(4 * 3600 + 40 * 60), countedFrom: from
            )
        }
        func detail(_ spend: DailySpend) -> String { Format.dailyDetail(spend, now: now, locale: us, timeZone: utc) }
        #expect(Format.dailyAmounts(day(79, 133), locale: us) == "$79 of $133")
        // Under $100 a day the cents carry the information, as with a $200 monthly limit.
        #expect(Format.dailyAmounts(day(4.27, 6.14, recommended: true), locale: us) == "$4.27 of $6.14")
        #expect(detail(day(4.27, 6.14, recommended: true)) == "70% of the recommended budget · 4h 40m left today")
        #expect(detail(day(79, 100)) == "79% of the daily budget · 4h 40m left today")
        #expect(detail(day(175, 133)) == "$42 over the daily budget · 4h 40m left today")
        #expect(detail(day(7.5, 6.14)) == "$1.36 over the daily budget · 4h 40m left today")
        #expect(detail(day(12, 100, from: DateParsing.iso8601("2026-10-13T09:14:00Z"))) == "12% of the daily budget · since 9:14\u{202F}AM · 4h 40m left today")
    }

    /// Rounding must never call a window empty while it has use, or full while it has room.
    @Test func percentNeverRoundsToAnEdgeItHasNotReached() {
        #expect(Format.percent(0) == "0%")
        #expect(Format.percent(0.04) == "<1%")
        #expect(Format.percent(0.6) == "<1%")
        #expect(Format.percent(1) == "1%")
        #expect(Format.percent(42.4) == "42%")
        #expect(Format.percent(99.6) == "99%")
        #expect(Format.percent(100) == "100%")
        #expect(Format.percent(112) == "112%")
    }

    @Test func durationsDropAZeroTrailingUnit() {
        #expect(Format.duration(259_200) == "3d")
        #expect(Format.duration(7_200) == "2h")
        #expect(Format.duration(6_480) == "1h 48m")
        #expect(Format.duration(3 * 86_400 + 4 * 3_600 + 59) == "3d 4h")
        #expect(Format.duration(12 * 60) == "12m")
        #expect(Format.duration(30) == "<1m")
    }

    /// VoiceOver reads "48m" as meters, so accessibility text spells the units out.
    @Test func spokenDurationsSpellTheUnitsOut() {
        #expect(Format.spokenDuration(6_480) == "1 hour, 48 minutes")
        #expect(Format.spokenDuration(47 * 60) == "47 minutes")
        #expect(Format.spokenDuration(2 * 86_400 + 4 * 3_600 + 10 * 60) == "2 days, 4 hours")
        #expect(Format.spokenDuration(20) == "less than a minute")
    }
}
