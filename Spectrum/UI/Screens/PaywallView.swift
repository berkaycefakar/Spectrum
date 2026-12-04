import SwiftUI
import StoreKit
import Supabase

/// What the year card on the paywall is drawn from: the user's own logs and favourite albums.
/// Built by the caller when it already has them (Profile), otherwise loaded by the paywall.
struct PlusCardData {
    var covers: [URL] = []
    var summary: SupabaseManager.UserLogSummary = .empty

    /// Vibe colours by share of logs, most used first.
    var vibeShares: [(hex: String, share: Double)] {
        let all = summary.vibeColors
        guard !all.isEmpty else { return VibePalette.colors.map { ($0, 1.0 / Double(VibePalette.colors.count)) } }
        let counts = Dictionary(all.map { ($0.uppercased(), 1) }, uniquingKeysWith: +)
        return counts.sorted { $0.value > $1.value }.map { ($0.key, Double($0.value) / Double(all.count)) }
    }

    /// Logs per month for the last twelve months, oldest first.
    var monthlyCounts: [Int] {
        let cal = Calendar.current
        let now = Date()
        return (0..<12).reversed().map { back in
            guard let start = cal.date(byAdding: .month, value: -back, to: now),
                  let range = cal.dateInterval(of: .month, for: start) else { return 0 }
            return summary.entries.filter { range.contains($0.createdAt) }.count
        }
    }

    @MainActor
    static func load() async -> PlusCardData {
        #if DEBUG
        if DemoMode.isOn {
            let covers = (DemoData.me.favoriteAlbumIds ?? []).compactMap { DemoData.albumsById[$0]?.artworkUrl600 }
            return PlusCardData(covers: covers, summary: DemoData.summary)
        }
        #endif
        guard let user = try? await SupabaseManager.shared.getCurrentUser() else { return PlusCardData() }
        async let summary = SupabaseManager.shared.fetchUserLogSummary(userId: user.id)
        let ids = (try? await SupabaseManager.shared.getProfile(userId: user.id))?.favoriteAlbumIds ?? []
        let albums = await MusicService.shared.fetchAlbums(ids: ids)
        return PlusCardData(covers: ids.compactMap { albums[$0]?.artworkUrl600 }, summary: await summary)
    }
}

/// Spectrum+ sign-up. Only reachable when `PremiumStore.isOfferEnabled`.
///
/// The thing being sold is the hero: a year card made from the user's own logs, fanned over
/// their monthly spectrum and their rating spread. One screen, no paging.
///
/// Everything sold here is built from the user's own logs or changes how their profile looks.
/// Nothing gates Apple Music content or access (Developer Program License Agreement
/// 3.3.6(D)), so e.g. "export a list to Apple Music" is deliberately not a perk.
struct PaywallView: View {
    var card: PlusCardData? = nil

    @ObservedObject private var store = PremiumStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var data = PlusCardData()
    @State private var plan: PremiumStore.Plan = .yearly
    @State private var isBuying = false
    @State private var errorMessage: String?
    @State private var appeared = false

    private static let orange = Color(hex: "#FF9500")
    private static let purple = Color(hex: "#9652FF")

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                cardStack
                    .frame(height: 380)
                    .padding(.top, 34)

                VStack(spacing: 8) {
                    Text("Your year, on one card.", bundle: appStringsBundle)
                        .font(.system(size: 29, weight: .heavy))
                        .tracking(-0.6)
                        .multilineTextAlignment(.center)
                    Text("Plus monthly colours, deep stats and search across every log.", bundle: appStringsBundle)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.62))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 30)

                perks
                    .padding(.top, 16)
                    .padding(.horizontal, 18)

                planToggle
                    .padding(.top, 20)
                    .padding(.horizontal, 18)

                buyButton
                    .padding(.top, 12)
                    .padding(.horizontal, 18)

                Text(priceLine)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
                    .padding(.top, 8)

                if let errorMessage {
                    Text(errorMessage).font(.footnote).foregroundStyle(Color(hex: "#FF6B6B")).padding(.top, 6)
                }

                legal
                    .padding(.top, 12)
                    .padding(.bottom, 16)
            }
            .foregroundStyle(.white)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(background.ignoresSafeArea())
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(.white.opacity(0.12), in: Circle())
            }
            .padding(16)
            .accessibilityLabel(Text("Close", bundle: appStringsBundle))
        }
        .preferredColorScheme(.dark)
        .onChange(of: store.isPlus) { _, plus in if plus { dismiss() } }
        .task {
            if let card { data = card } else { data = await PlusCardData.load() }
            withAnimation(.spring(response: 0.7, dampingFraction: 0.75)) { appeared = true }
            if store.products.isEmpty { await store.loadProducts() }
        }
    }

    // MARK: - Background

    private var background: some View {
        ZStack {
            Color(hex: "#0A090D")
            RadialGradient(colors: [Self.orange.opacity(0.35), .clear], center: UnitPoint(x: 0.2, y: 0.18), startRadius: 0, endRadius: 320)
            RadialGradient(colors: [Self.purple.opacity(0.33), .clear], center: UnitPoint(x: 0.92, y: 0.36), startRadius: 0, endRadius: 300)
        }
    }

    // MARK: - Cards

    private var cardStack: some View {
        ZStack {
            MonthlyCard(counts: data.monthlyCounts, colors: data.vibeShares.prefix(6).map { Color(hex: $0.hex) })
                .rotationEffect(.degrees(appeared ? -10 : -2))
                .offset(x: appeared ? -78 : 0)
            RatingsCard(ratings: data.summary.ratings)
                .rotationEffect(.degrees(appeared ? 10 : 2))
                .offset(x: appeared ? 78 : 0)
            YearCard(data: data)
                .rotationEffect(.degrees(-2))
                .scaleEffect(appeared ? 1 : 0.9)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("A preview of your year in music card", bundle: appStringsBundle))
    }

    // MARK: - Perks

    private var perks: some View {
        FlowLayout(spacing: 7) {
            chip("calendar", String(localized: "Year in review", bundle: appStringsBundle))
            chip("chart.bar.fill", String(localized: "Monthly spectrum", bundle: appStringsBundle))
            chip("person.2.fill", String(localized: "Top artists", bundle: appStringsBundle))
            chip("magnifyingglass", String(localized: "Log search", bundle: appStringsBundle))
            chip("paintpalette.fill", String(localized: "Profile colour", bundle: appStringsBundle))
            chip("app.badge.fill", String(localized: "App icons", bundle: appStringsBundle))
            chip("sparkles", String(localized: "Animated cover", bundle: appStringsBundle))
        }
    }

    private func chip(_ symbol: String, _ title: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(Self.orange)
            Text(title).font(.footnote.weight(.medium))
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(.white.opacity(0.08), in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.1), lineWidth: 1))
    }

    // MARK: - Plans

    private var planToggle: some View {
        HStack(spacing: 0) {
            planSegment(.yearly) {
                HStack(spacing: 5) {
                    Text("Yearly", bundle: appStringsBundle)
                    if let saving = yearlySaving {
                        Text(saving).font(.caption.weight(.bold)).foregroundStyle(plan == .yearly ? Color(hex: "#E06A00") : Self.orange)
                    }
                }
            }
            planSegment(.monthly) { Text("Monthly", bundle: appStringsBundle) }
        }
        .padding(4)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    private func planSegment<L: View>(_ p: PremiumStore.Plan, @ViewBuilder label: () -> L) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.22)) { plan = p }
        } label: {
            label()
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(plan == p ? .black : .white.opacity(0.6))
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background {
                    if plan == p { RoundedRectangle(cornerRadius: 11).fill(.white) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// "−44%" from the real prices; nothing if they haven't loaded.
    private var yearlySaving: String? {
        guard let y = store.products[.yearly]?.price, let m = store.products[.monthly]?.price, m > 0 else { return nil }
        let pct = Int(((1 - (y as NSDecimalNumber).doubleValue / ((m as NSDecimalNumber).doubleValue * 12)) * 100).rounded())
        return pct > 0 ? "−\(pct)%" : nil
    }

    private var buyButton: some View {
        Button { Task { await buy() } } label: {
            Group {
                if isBuying { ProgressView().tint(.black) }
                else { Text(ctaTitle).font(.headline) }
            }
            .foregroundStyle(.black)
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background(Self.orange, in: RoundedRectangle(cornerRadius: 16))
            .shadow(color: Self.orange.opacity(0.35), radius: 16, y: 6)
        }
        .disabled(isBuying || store.products[plan] == nil)
        .opacity(store.products[plan] == nil ? 0.55 : 1)
    }

    private var hasTrial: Bool {
        plan == .yearly && store.products[.yearly]?.subscription?.introductoryOffer != nil
    }

    private var ctaTitle: String {
        hasTrial ? String(localized: "Try 7 days free", bundle: appStringsBundle)
                 : String(localized: "Subscribe", bundle: appStringsBundle)
    }

    private var priceLine: String {
        let price = store.products[plan]?.displayPrice ?? "—"
        let then = plan == .yearly
            ? String(localized: "\(price)/year", bundle: appStringsBundle)
            : String(localized: "\(price)/month", bundle: appStringsBundle)
        return hasTrial
            ? String(localized: "then \(then) · cancel anytime", bundle: appStringsBundle)
            : String(localized: "\(then) · cancel anytime", bundle: appStringsBundle)
    }

    private var legal: some View {
        VStack(spacing: 8) {
            HStack(spacing: 16) {
                Button { Task { await store.restore() } } label: {
                    Text("Restore Purchases", bundle: appStringsBundle)
                }
                Link(String(localized: "Terms of Service", bundle: appStringsBundle), destination: LegalLinks.terms)
                Link(String(localized: "Privacy Policy", bundle: appStringsBundle), destination: LegalLinks.privacy)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white.opacity(0.6))

            Text("Renews automatically until cancelled. Cancel anytime in Settings › Apple ID › Subscriptions.", bundle: appStringsBundle)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.4))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
        }
    }

    private func buy() async {
        isBuying = true
        defer { isBuying = false }
        do {
            _ = try await store.purchase(plan)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - The three cards

private let cardSize = CGSize(width: 228, height: 340)

/// The front card: what the shareable year card looks like, from the user's own data.
private struct YearCard: View {
    let data: PlusCardData

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("MY YEAR IN MUSIC", bundle: appStringsBundle)
                .font(.system(size: 12, weight: .heavy))
                .tracking(0.4)
                .foregroundStyle(.white.opacity(0.6))
            Text(String(Calendar.current.component(.year, from: .now)))
                .font(.system(size: 34, weight: .heavy).monospacedDigit())
                .tracking(-1)

            VStack(spacing: 6) {
                HStack(spacing: 6) { cover(0); cover(1) }
                HStack(spacing: 6) { cover(2); cover(3) }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 10)

            HStack(alignment: .firstTextBaseline, spacing: 16) {
                stat("\(data.summary.entries.count)", String(localized: "logs", bundle: appStringsBundle))
                stat(data.summary.entries.isEmpty ? "–" : String(format: "%.1f", data.summary.averageRating),
                     String(localized: "avg", bundle: appStringsBundle))
                VStack(alignment: .leading, spacing: 2) {
                    Circle().fill(Color(hex: data.vibeShares.first?.hex ?? "#FF9500"))
                        .frame(width: 20, height: 20)
                        .padding(.bottom, 1)
                    Text("top colour", bundle: appStringsBundle).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.5))
                }
            }
            .padding(.top, 12)

            GeometryReader { geo in
                HStack(spacing: 0) {
                    ForEach(Array(data.vibeShares.enumerated()), id: \.offset) { _, v in
                        Color(hex: v.hex).frame(width: geo.size.width * v.share)
                    }
                }
            }
            .frame(height: 8)
            .clipShape(Capsule())
            .padding(.top, 12)
        }
        .padding(18)
        .frame(width: cardSize.width, height: cardSize.height, alignment: .topLeading)
        .background(
            LinearGradient(colors: [Color(hex: "#2A1B12"), Color(hex: "#140F1D"), Color(hex: "#0F0D16")],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 26)
        )
        .overlay(RoundedRectangle(cornerRadius: 26).stroke(.white.opacity(0.14), lineWidth: 1))
        .shadow(color: .black.opacity(0.55), radius: 30, y: 24)
        .shadow(color: Color(hex: "#FF9500").opacity(0.18), radius: 40)
    }

    @ViewBuilder private func cover(_ i: Int) -> some View {
        let fallback = Color(hex: data.vibeShares[i % data.vibeShares.count].hex).opacity(0.5)
        Group {
            if i < data.covers.count {
                AsyncImage(url: data.covers[i]) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() } else { fallback }
                }
            } else {
                fallback
            }
        }
        .frame(width: 80, height: 80)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.system(size: 20, weight: .heavy).monospacedDigit())
            Text(label).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.5))
        }
    }
}

/// Back-left card: logs per month, coloured with the user's vibes.
private struct MonthlyCard: View {
    let counts: [Int]
    let colors: [Color]

    var body: some View {
        let peak = max(counts.max() ?? 0, 1)
        VStack(alignment: .leading) {
            Spacer()
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(counts.indices, id: \.self) { i in
                    let c = colors.isEmpty ? Color.white : colors[i % colors.count]
                    RoundedRectangle(cornerRadius: 3)
                        .fill(LinearGradient(colors: [c, colors.isEmpty ? c : colors[(i + 1) % colors.count]],
                                             startPoint: .top, endPoint: .bottom))
                        .frame(height: max(8, 120 * CGFloat(counts[i]) / CGFloat(peak)))
                }
            }
            .frame(height: 124, alignment: .bottom)
        }
        .padding(18)
        .frame(width: cardSize.width, height: cardSize.height)
        .background(Color(hex: "#17141F"), in: RoundedRectangle(cornerRadius: 26))
        .overlay(RoundedRectangle(cornerRadius: 26).stroke(.white.opacity(0.08), lineWidth: 1))
    }
}

/// Back-right card: how the user's ratings spread from ½ to 5.
private struct RatingsCard: View {
    let ratings: [Double]

    var body: some View {
        // Nearest half star; a 0.1 (stored 0.2) still counts in the ½ bar.
        let buckets = (1...10).map { b in ratings.filter { max(1, Int($0.rounded())) == b }.count }
        let peak = max(buckets.max() ?? 0, 1)
        VStack(alignment: .trailing) {
            Spacer()
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(buckets.indices, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(i == buckets.firstIndex(of: peak) ? Color(hex: "#FF9500") : .white.opacity(0.22))
                        .frame(height: max(6, 110 * CGFloat(buckets[i]) / CGFloat(peak)))
                }
            }
            .frame(height: 114, alignment: .bottom)
            HStack {
                Text("½").font(.caption2)
                Spacer()
                Text("5★").font(.caption2)
            }
            .foregroundStyle(.white.opacity(0.45))
        }
        .padding(18)
        .frame(width: cardSize.width, height: cardSize.height)
        .background(Color(hex: "#17141F"), in: RoundedRectangle(cornerRadius: 26))
        .overlay(RoundedRectangle(cornerRadius: 26).stroke(.white.opacity(0.08), lineWidth: 1))
    }
}

// MARK: - Spectrum stream (also drawn on the profile's paywall entry row)

/// Stacked colour bands drifting over twelve months: an illustration of "spectrum over time".
struct SpectrumStream: View {
    let colors: [Color]

    var body: some View {
        Canvas { context, size in
            let months = 12
            let n = max(colors.count, 1)
            // Deterministic wobble per band so the picture is stable between renders.
            func weight(_ band: Int, _ month: Double) -> Double {
                1 + 0.6 * sin(month * 0.7 + Double(band) * 1.3) + 0.3 * cos(month * 1.4 - Double(band))
            }
            var lower = [Double](repeating: 0, count: months + 1)
            let totals = (0...months).map { m in (0..<n).reduce(0.0) { $0 + weight($1, Double(m)) } }
            for band in 0..<n {
                var upper = lower
                for m in 0...months { upper[m] = lower[m] + weight(band, Double(m)) / totals[m] }
                var path = Path()
                let x = { (m: Int) in size.width * CGFloat(m) / CGFloat(months) }
                path.move(to: CGPoint(x: 0, y: size.height * (1 - upper[0])))
                for m in 1...months {
                    let p0 = CGPoint(x: x(m - 1), y: size.height * (1 - upper[m - 1]))
                    let p1 = CGPoint(x: x(m), y: size.height * (1 - upper[m]))
                    path.addCurve(to: p1, control1: CGPoint(x: (p0.x + p1.x) / 2, y: p0.y),
                                  control2: CGPoint(x: (p0.x + p1.x) / 2, y: p1.y))
                }
                for m in stride(from: months, through: 0, by: -1) {
                    path.addLine(to: CGPoint(x: x(m), y: size.height * (1 - lower[m])))
                }
                path.closeSubpath()
                context.fill(path, with: .color(colors[band % colors.count]))
                lower = upper
            }
        }
        .background(Color.black)
        .accessibilityHidden(true)
    }
}
