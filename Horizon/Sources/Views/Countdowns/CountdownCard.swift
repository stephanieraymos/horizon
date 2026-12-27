import SwiftUI
import AppShellKit

/// Every clock ticks on whole seconds, so cards on screen flip together
/// rather than each on its own fraction of a second.
enum CountdownTick {
    static let origin = Date(timeIntervalSinceReferenceDate: 0)
}

// The Countdowns screen's cards, after the design she pointed at on 2026-09-14:
// the photo full-bleed behind a dark film, a coloured edge, and the whole clock
// — days, hours, minutes, seconds — ticking on the card itself.

/// "6 : 15 : 27 : 54" with D / HR / MIN / S under each group.
struct ClockDigits: View {
    let parts: LiveCountdown.Parts
    var size: CGFloat = 44
    var digit: Color = FamilyPalette.ink
    var colon: Color = FamilyPalette.inkSecondary
    var label: Color = FamilyPalette.inkSecondary
    // Grows with Dynamic Type, capped at 1.5x so four groups still fit a card.
    @ScaledMetric(relativeTo: .largeTitle) private var scale: CGFloat = 1
    // The D / HR / MIN / S label never drops below a scaled 11 pt.
    @ScaledMetric(relativeTo: .caption2) private var unitFloor: CGFloat = 11
    private var s: CGFloat { size * min(scale, 1.5) }

    var body: some View {
        HStack(alignment: .top, spacing: s * 0.05) {
            group(parts.days, "D", pad: false)
            separator
            group(parts.hours, "HR")
            separator
            group(parts.minutes, "MIN")
            separator
            group(parts.seconds, "S")
        }
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spoken(parts))
    }

    static func spoken(_ p: LiveCountdown.Parts) -> String {
        func n(_ v: Int, _ unit: String) -> String { "\(v) \(unit)\(v == 1 ? "" : "s")" }
        return [n(p.days, "day"), n(p.hours, "hour"), n(p.minutes, "minute"), n(p.seconds, "second")]
            .joined(separator: ", ") + " to go"
    }

    private func group(_ value: Int, _ unit: String, pad: Bool = true) -> some View {
        VStack(spacing: 1) {
            Text(pad ? String(format: "%02d", value) : "\(value)")
                .font(.system(size: s, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(digit)
                .contentTransition(.numericText(countsDown: true))
            Text(unit)
                .font(.system(size: max(unitFloor, s * 0.24), weight: .semibold))
                .foregroundStyle(label)
        }
    }

    private var separator: some View {
        Text(":")
            .font(.system(size: s * 0.9, weight: .semibold, design: .rounded))
            .foregroundStyle(colon)
    }
}

/// A countdown as a card: photo (or its colour) behind a dark film, title and
/// date on top, the live clock underneath.
struct CountdownCard: View {
    let item: Countdown
    var large = false
    // Scale with Dynamic Type: at accessibility sizes the text rows outgrow a
    // fixed 148 pt and the title was clipped off the top.
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .headline) private var smallHeight: CGFloat = 148
    @ScaledMetric(relativeTo: .title3) private var largeHeight: CGFloat = 196
    @ScaledMetric(relativeTo: .headline) private var watermark: CGFloat = 104
    @ScaledMetric(relativeTo: .title3) private var watermarkLarge: CGFloat = 130

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            background
            // The film: enough to keep white text readable on a bright photo, and
            // on a bright tint (teal/orange/green) in light mode.
            LinearGradient(colors: [.black.opacity(item.cover == nil ? 0.25 : 0.38),
                                    .black.opacity(item.cover == nil ? 0.45 : 0.62)],
                           startPoint: .top, endPoint: .bottom)
            content
        }
        .frame(height: large ? largeHeight : smallHeight)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .leading) {
            Rectangle().fill(item.tint).frame(width: 5)
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var background: some View {
        if let cover = item.cover {
            AdjustableCoverImage(cover: cover, focus: item.coverFocus) { tintFill }
        } else {
            tintFill
        }
    }

    /// No photo: the countdown's own colour, with its symbol large and faint.
    private var tintFill: some View {
        // The symbol is an overlay, not a ZStack sibling: at accessibility sizes it is
        // wider than the card, and a sibling would widen the whole card (and clip its text).
        LinearGradient(colors: [item.tint.opacity(0.95), item.tint.opacity(0.6)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(alignment: .trailing) {
                Image(systemName: item.systemImage)
                    .font(.system(size: large ? watermarkLarge : watermark, weight: .bold))
                    .foregroundStyle(.white.opacity(0.13))
                    .offset(x: 18, y: 12)
                    .accessibilityHidden(true)
            }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                if let emoji = item.emoji {
                    Text(emoji).font(large ? .title3 : .headline)
                } else {
                    Image(systemName: item.systemImage).font(.subheadline.weight(.semibold))
                }
                Text(item.title)
                    .font(large ? .title3.weight(.bold) : .headline)
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                Spacer(minLength: 6)
                Text(item.badge)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.white.opacity(0.22), in: Capsule())
            }
            Text(CountdownFormat.subtitle(item))
                .font(.caption)
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
            Spacer(minLength: 0)
            clock
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
        .padding(.vertical, 14)
        .padding(.leading, 19)
        .padding(.trailing, 14)
    }

    private var clock: some View {
        TimelineView(.periodic(from: CountdownTick.origin, by: 1)) { context in
            let target = item.moment
            if item.isHappeningNow {
                Text(CountdownFormat.phrase(item))
                    .font(.system(large ? .title2 : .title3, design: .rounded).weight(.bold))
            } else if target > context.date {
                ClockDigits(parts: LiveCountdown.parts(from: context.date, to: target),
                            size: large ? 40 : 28,
                            digit: .white, colon: .white.opacity(0.6), label: .white.opacity(0.78))
            } else if Calendar.current.isDate(target, inSameDayAs: context.date) {
                Label("Today", systemImage: "sparkles")
                    .font(.system(large ? .title2 : .title3, design: .rounded).weight(.bold))
            } else {
                // Only on a screen left open past its day; the next refresh drops it.
                Text("Passed")
                    .font(.system(large ? .title2 : .title3, design: .rounded).weight(.bold))
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
    }
}

/// How much of this month or this year has gone, and the clock to its end.
/// Two ways to show the percent — a bar or a ring — switchable from the card's
/// long-press menu, remembered per card.
struct PeriodCard: View {
    enum Period: String { case month, year }

    let period: Period
    @AppStorage private var style: String
    @ScaledMetric(relativeTo: .headline) private var height: CGFloat = 176
    @ScaledMetric(relativeTo: .headline) private var backdropSize: CGFloat = 150

    init(period: Period) {
        self.period = period
        _style = AppStorage(wrappedValue: period == .month ? "bar" : "ring",
                            "countdowns.period.\(period.rawValue).style")
    }

    // The bar and ring sit on a dark backdrop by design, so they are white, not a hue.
    private var tint: Color { .white }

    var body: some View {
        TimelineView(.periodic(from: CountdownTick.origin, by: 1)) { context in
            let now = context.date
            let span = Self.interval(period, containing: now)
            let fraction = Self.fraction(of: span, at: now)
            ZStack(alignment: .bottomLeading) {
                backdrop
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Image(systemName: period == .month ? "moon" : "globe").font(.headline)
                                .accessibilityHidden(true)
                            Text(period == .month ? "This Month" : "This Year").font(.headline)
                        }
                        Text(rangeLabel(span))
                            .font(.caption).foregroundStyle(.white.opacity(0.85))
                        Spacer(minLength: 0)
                        ClockDigits(parts: LiveCountdown.parts(from: now, to: span.end), size: 28,
                                    digit: .white, colon: .white.opacity(0.6), label: .white.opacity(0.78))
                        if style == "bar" {
                            HStack(spacing: 10) {
                                bar(fraction)
                                Text(percent(fraction)).font(.subheadline.weight(.bold)).monospacedDigit()
                            }
                            .padding(.top, 4)
                        }
                        Text(dayLabel(span, now: now))
                            .font(.caption2).foregroundStyle(.white.opacity(0.8))
                    }
                    if style == "ring" {
                        Spacer(minLength: 0)
                        ring(fraction)
                    }
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                .padding(.vertical, 14)
                .padding(.leading, 19)
                .padding(.trailing, 14)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(period == .month ? "This month" : "This year"): \(percent(fraction)) gone, \(dayLabel(span, now: now))")
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .leading) { Rectangle().fill(DataKind.countdown.color).frame(width: 5) }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contextMenu {
            Picker("Show the percent as", selection: $style) {
                Label("Bar", systemImage: "chart.bar.fill").tag("bar")
                Label("Ring", systemImage: "circle.circle").tag("ring")
            }
        }
    }

    private var backdrop: some View {
        // Overlay, not a sibling: see CountdownCard.tintFill.
        LinearGradient(colors: period == .month ? Theme.Colors.monthBackdrop : Theme.Colors.yearBackdrop,
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(alignment: .trailing) {
                Image(systemName: period == .month ? "moon.fill" : "globe.americas.fill")
                    .font(.system(size: backdropSize))
                    .foregroundStyle(.white.opacity(0.10))
                    .offset(x: 40, y: 20)
                    .accessibilityHidden(true)
            }
    }

    private func bar(_ f: Double) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18))
                Capsule().fill(tint).frame(width: max(8, g.size.width * f))
            }
        }
        .frame(height: 8)
    }

    private func ring(_ f: Double) -> some View {
        ZStack {
            Circle().stroke(.white.opacity(0.18), lineWidth: 8)
            Circle().trim(from: 0, to: f)
                .stroke(tint, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(percent(f)).font(.system(.headline, design: .rounded).weight(.bold)).monospacedDigit()
        }
        .frame(width: 78, height: 78)
    }

    private func percent(_ f: Double) -> String { "\(Int((f * 100).rounded(.down)))%" }

    /// "Sep 1 → Sep 30" / "Jan 1 → Dec 31, 2026".
    private func rangeLabel(_ span: DateInterval) -> String {
        let last = span.end.addingTimeInterval(-1)
        let start = span.start.formatted(.dateTime.month(.abbreviated).day())
        let end = period == .month ? last.formatted(.dateTime.month(.abbreviated).day())
                                   : last.formatted(.dateTime.month(.abbreviated).day().year())
        return "\(start) → \(end)"
    }

    /// "Day 14 of 30" / "Day 257 of 365".
    private func dayLabel(_ span: DateInterval, now: Date) -> String {
        let cal = Calendar.current
        let total = cal.dateComponents([.day], from: span.start, to: span.end).day ?? 0
        let today = (cal.dateComponents([.day], from: span.start, to: now).day ?? 0) + 1
        return "Day \(today) of \(total)"
    }

    static func interval(_ period: Period, containing date: Date) -> DateInterval {
        Calendar.current.dateInterval(of: period == .month ? .month : .year, for: date)
            ?? DateInterval(start: date, duration: 1)
    }

    static func fraction(of span: DateInterval, at date: Date) -> Double {
        guard span.duration > 0 else { return 0 }
        return min(max(date.timeIntervalSince(span.start) / span.duration, 0), 1)
    }
}
