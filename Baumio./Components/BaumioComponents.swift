import SwiftUI

// MARK: - Numeric input helpers

extension View {
    /// Restricts a TextField to decimal numbers (digits + one `,` or `.`) on all platforms.
    func decimalOnly(_ text: Binding<String>) -> some View {
        self
            .keyboardType(.decimalPad)
            .onChange(of: text.wrappedValue) { _, newValue in
                let filtered = newValue.filteringDecimal()
                if filtered != newValue { text.wrappedValue = filtered }
            }
    }

    /// Restricts a TextField to whole integers on all platforms.
    func integerOnly(_ text: Binding<String>) -> some View {
        self
            .keyboardType(.numberPad)
            .onChange(of: text.wrappedValue) { _, newValue in
                let filtered = newValue.filter { $0.isNumber }
                if filtered != newValue { text.wrappedValue = filtered }
            }
    }
}

private extension String {
    func filteringDecimal() -> String {
        var hasSeparator = false
        return filter { c in
            if c.isNumber { return true }
            if (c == "." || c == ",") && !hasSeparator {
                hasSeparator = true
                return true
            }
            return false
        }
    }
}

// MARK: -

struct BaumioCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(BaumioTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: BaumioTheme.cardRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: BaumioTheme.cardRadius, style: .continuous)
                    .stroke(BaumioTheme.border, lineWidth: 1)
            }
    }
}

/// Setzt `flag`, lässt SwiftUI einmal zeichnen und führt dann die Arbeit aus (für synchrone Exporte).
@MainActor
func runWithProgress(_ flag: Binding<Bool>, _ work: @escaping @MainActor () async -> Void) {
    flag.wrappedValue = true
    Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(80))
        await work()
        flag.wrappedValue = false
    }
}

/// Dünner, laufender Balken am unteren Rand eines Buttons (Dauer unbekannt → keine Prozentanzeige).
/// Bei „Bewegung reduzieren“ wird stattdessen ein statischer Balken gezeigt.
struct ButtonProgressBar: View {
    var tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animate = false

    var body: some View {
        GeometryReader { proxy in
            let segment = proxy.size.width * 0.4
            ZStack(alignment: .leading) {
                Rectangle().fill(tint.opacity(0.25))
                if reduceMotion {
                    Rectangle().fill(tint.opacity(0.7))
                } else {
                    Rectangle()
                        .fill(tint)
                        .frame(width: segment)
                        .offset(x: animate ? proxy.size.width : -segment)
                }
            }
            .clipped()
        }
        .frame(height: 3)
        .accessibilityHidden(true)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) { animate = true }
        }
    }
}

struct PrimaryButton: View {
    var title: String
    var systemImage: String? = nil
    var isLoading: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage ?? "arrow.right")
                .labelStyle(.titleAndIcon)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .foregroundStyle(.black)
        .background(BaumioTheme.accent)
        .overlay(alignment: .bottom) {
            if isLoading { ButtonProgressBar(tint: .black) }
        }
        .clipShape(RoundedRectangle(cornerRadius: BaumioTheme.controlRadius, style: .continuous))
        .accessibilityLabel(title)
        .accessibilityValue(isLoading ? "Wird ausgeführt" : "")
    }
}

struct SecondaryButton: View {
    var title: String
    var systemImage: String? = nil
    var isLoading: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage ?? "chevron.right")
                .labelStyle(.titleAndIcon)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .foregroundStyle(BaumioTheme.primaryText)
        .background(BaumioTheme.elevatedSurface)
        .overlay(alignment: .bottom) {
            if isLoading { ButtonProgressBar(tint: BaumioTheme.accent) }
        }
        .clipShape(RoundedRectangle(cornerRadius: BaumioTheme.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: BaumioTheme.controlRadius, style: .continuous)
                .stroke(BaumioTheme.border, lineWidth: 1)
        }
        .accessibilityLabel(title)
        .accessibilityValue(isLoading ? "Wird ausgeführt" : "")
    }
}

/// Button, der erst nach 0,9 s Halten auslöst. Während des Haltens füllt sich der Button von links nach rechts in Rot.
/// Loslassen oder Wegziehen bricht ab. VoiceOver-Aktivierung bestätigt direkt.
struct HoldToConfirmButton: View {
    var title: String = "Löschen"
    var systemImage: String = "trash"
    var action: () -> Void

    static let holdDuration: Double = 0.9

    @State private var progress: CGFloat = 0

    var body: some View {
        ZStack {
            label(color: BaumioTheme.danger)
            label(color: .white)
                .mask(alignment: .leading) {
                    Rectangle().scaleEffect(x: progress, anchor: .leading)
                }
        }
        .frame(maxWidth: .infinity, minHeight: 56)
        .background(alignment: .leading) {
            ZStack {
                BaumioTheme.danger.opacity(0.14)
                BaumioTheme.danger
                    .scaleEffect(x: progress, anchor: .leading)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: BaumioTheme.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: BaumioTheme.controlRadius, style: .continuous)
                .stroke(BaumioTheme.danger.opacity(0.6), lineWidth: 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: BaumioTheme.controlRadius, style: .continuous))
        .onLongPressGesture(minimumDuration: Self.holdDuration, maximumDistance: 30) {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            action()
        } onPressingChanged: { pressing in
            if pressing {
                withAnimation(.linear(duration: Self.holdDuration)) { progress = 1 }
            } else {
                withAnimation(.easeOut(duration: 0.15)) { progress = 0 }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityHint("Aktivieren bestätigt direkt")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }

    private func label(color: Color) -> some View {
        VStack(spacing: 2) {
            Label(title, systemImage: systemImage)
                .labelStyle(.titleAndIcon)
                .font(.headline)
            Text("gedrückt halten")
                .font(.caption2)
        }
        .foregroundStyle(color)
    }
}

/// Eigenes Bestätigungs-Sheet für endgültiges Löschen (System-Dialoge können kein Halten darstellen).
struct HoldToDeleteSheet: View {
    var title: String
    var message: String
    var onCancel: () -> Void
    var onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.title3.bold())
                    .foregroundStyle(BaumioTheme.primaryText)
                if !message.isEmpty {
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(BaumioTheme.secondaryText)
                }
            }
            HoldToConfirmButton(action: onConfirm)
            SecondaryButton(title: "Abbrechen", systemImage: "xmark", action: onCancel)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .presentationDetents([.height(300), .medium])
        .presentationDragIndicator(.visible)
        .background(BaumioTheme.background.ignoresSafeArea())
    }
}

/// Platzhalter-Karten mit sanftem Pulsieren, solange eine Liste noch geladen wird.
struct SkeletonList: View {
    var count: Int = 3
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dimmed = false

    var body: some View {
        VStack(spacing: 12) {
            ForEach(0..<count, id: \.self) { _ in
                BaumioCard {
                    VStack(alignment: .leading, spacing: 10) {
                        bar(width: 0.55, height: 16)
                        bar(width: 0.9, height: 12)
                        bar(width: 0.7, height: 12)
                    }
                }
            }
        }
        .opacity(reduceMotion ? 1 : (dimmed ? 0.45 : 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Wird geladen")
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dimmed = true }
        }
    }

    private func bar(width: CGFloat, height: CGFloat) -> some View {
        GeometryReader { proxy in
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(BaumioTheme.elevatedSurface)
                .frame(width: proxy.size.width * width, height: height)
        }
        .frame(height: height)
    }
}

struct FeatureRow: View {
    var title: String
    var isIncluded: Bool = true

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isIncluded ? "checkmark.circle.fill" : "minus.circle")
                .foregroundStyle(isIncluded ? BaumioTheme.success : BaumioTheme.secondaryText)
                .accessibilityHidden(true)
            Text(title)
                .foregroundStyle(isIncluded ? BaumioTheme.primaryText : BaumioTheme.secondaryText)
            Spacer(minLength: 0)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(isIncluded ? "enthalten" : "nicht enthalten")")
    }
}

struct PricingCard: View {
    var plan: PricingPlan
    var action: () -> Void

    var body: some View {
        BaumioCard {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(plan.name)
                            .font(.title2.bold())
                            .foregroundStyle(BaumioTheme.primaryText)
                        Text(plan.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(BaumioTheme.secondaryText)
                    }
                    Spacer()
                    if plan.isHighlighted {
                        StatusBadge(title: "Empfohlen", color: BaumioTheme.accent)
                    }
                }

                Text(plan.price)
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .foregroundStyle(plan.isHighlighted ? BaumioTheme.accent : BaumioTheme.primaryText)
                    .minimumScaleFactor(0.8)

                VStack(alignment: .leading, spacing: 10) {
                    ForEach(plan.features) { feature in
                        FeatureRow(title: feature.title, isIncluded: feature.isIncluded)
                    }
                }

                if plan.isHighlighted {
                    PrimaryButton(title: plan.buttonTitle, systemImage: "crown.fill", action: action)
                } else {
                    SecondaryButton(title: plan.buttonTitle, systemImage: plan.buttonSystemImage, action: action)
                }
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: BaumioTheme.cardRadius, style: .continuous)
                .stroke(plan.isHighlighted ? BaumioTheme.accent : BaumioTheme.border, lineWidth: plan.isHighlighted ? 2 : 1)
        }
    }
}

struct DashboardMetricCard: View {
    var title: String
    var value: String
    var subtitle: String
    var systemImage: String
    var tint: Color = BaumioTheme.accent

    var body: some View {
        BaumioCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: systemImage)
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                    Text(title.uppercased())
                        .font(.caption.bold())
                        .foregroundStyle(BaumioTheme.secondaryText)
                    Spacer()
                }
                Text(value)
                    .font(.title2.bold())
                    .foregroundStyle(tint)
                    .minimumScaleFactor(0.75)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(BaumioTheme.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct StatusBadge: View {
    var title: String
    var color: Color

    var body: some View {
        Text(title)
            .font(.caption.bold())
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(color)
            .background(color.opacity(0.14))
            .clipShape(Capsule())
            .overlay {
                Capsule().stroke(color.opacity(0.35), lineWidth: 1)
            }
    }
}

struct EmptyStateView: View {
    /// Solange noch geladen wird, erscheinen Platzhalter-Karten statt des Leer-Zustands.
    var isLoading: Bool = false
    var title: String
    var message: String
    var systemImage: String

    var body: some View {
        if isLoading {
            SkeletonList()
        } else {
            content
        }
    }

    private var content: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.largeTitle)
                .foregroundStyle(BaumioTheme.accent)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
                .foregroundStyle(BaumioTheme.primaryText)
            Text(message)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(BaumioTheme.secondaryText)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

struct LoadingView: View {
    var title: String = "Wird geladen"

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
                .tint(BaumioTheme.accent)
            Text(title)
                .foregroundStyle(BaumioTheme.secondaryText)
        }
        .frame(maxWidth: .infinity, minHeight: 180)
        .accessibilityLabel(title)
    }
}

struct ErrorView: View {
    var title: String
    var message: String
    var retryTitle: String = "Erneut versuchen"
    var retry: () -> Void

    var body: some View {
        BaumioCard {
            VStack(alignment: .leading, spacing: 12) {
                Label(title, systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(BaumioTheme.danger)
                Text(message)
                    .foregroundStyle(BaumioTheme.secondaryText)
                SecondaryButton(title: retryTitle, systemImage: "arrow.clockwise", action: retry)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

struct SectionHeader: View {
    var title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.title2.bold())
                .foregroundStyle(BaumioTheme.primaryText)
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(BaumioTheme.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Error Toast

struct BaumioErrorToast: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.subheadline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.bold())
                    .foregroundStyle(.white.opacity(0.6))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.orange.opacity(0.35), lineWidth: 1))
        .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
        .padding(.horizontal, 20)
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onTapGesture { onDismiss() }
    }
}

private struct ErrorToastModifier: ViewModifier {
    @Binding var message: String?
    @State private var autoDismissTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let msg = message {
                    BaumioErrorToast(message: msg) {
                        autoDismissTask?.cancel()
                        withAnimation(.spring(response: 0.35)) { message = nil }
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .padding(.bottom, 24)
                    .onAppear { scheduleAutoDismiss() }
                    .onDisappear { autoDismissTask?.cancel() }
                }
            }
            .animation(.spring(response: 0.4, dampingFraction: 0.8), value: message)
    }

    private func scheduleAutoDismiss() {
        autoDismissTask?.cancel()
        autoDismissTask = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.spring(response: 0.35)) { message = nil }
            }
        }
    }
}

extension View {
    func errorToast(_ message: Binding<String?>) -> some View {
        modifier(ErrorToastModifier(message: message))
    }
}
