import Foundation

public enum PlanMath {
    public static func perMonth(yearly: Decimal) -> Decimal { rounded(yearly / 12, scale: 2) }

    /// Whole percent saved by paying yearly, rounded down so we never overstate it. Nil if there is no saving.
    public static func savingPercent(monthly: Decimal, yearly: Decimal) -> Int? {
        guard monthly > 0 else { return nil }
        let saving = (1 - yearly / (monthly * 12)) * 100
        let whole = NSDecimalNumber(decimal: rounded(saving, scale: 0, mode: .down)).intValue
        return whole > 0 ? whole : nil
    }

    private static func rounded(_ value: Decimal, scale: Int, mode: NSDecimalNumber.RoundingMode = .plain) -> Decimal {
        var input = value, output = Decimal()
        NSDecimalRound(&output, &input, scale, mode)
        return output
    }
}

public enum RenewalReminder {
    /// 7 days before a renewal. A trial only lasts 7 days, so it is 2 days before the first payment.
    public static func date(paymentOn payment: Date, isTrial: Bool, now: Date) -> Date? {
        let lead: TimeInterval = (isTrial ? 2 : 7) * 86_400
        let date = payment.addingTimeInterval(-lead)
        return date > now ? date : nil
    }
}

public enum Clock {
    public static func text(_ interval: TimeInterval) -> String {
        let s = max(0, Int(interval))
        return String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }
}
