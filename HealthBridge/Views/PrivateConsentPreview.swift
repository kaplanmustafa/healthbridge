#if DEBUG || HEALTHBRIDGE_INTERNAL_TESTFLIGHT
import SwiftUI

/// UI rehearsal only: no network, management token, HealthKit read or persistent grant.
@MainActor
struct PrivateConsentPreview: View {
    @State private var flow = PrivateEnrollmentRehearsal()
    @State private var failed = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("ChatGPT connection · Synthetic test", systemImage: "lock.shield")
                .font(.headline)
            Text("Local synthetic rehearsal. No account is linked, no real invitation code is used, and health data is neither read nor sent.")
                .font(.caption).foregroundStyle(HBDesign.secondaryText)
            switch flow.stage {
            case .idle, .expired:
                if flow.stage == .expired {
                    Text("The sample session expired. A new invitation is required.")
                        .font(.caption).foregroundStyle(.orange)
                }
                Button("Generate sample device invitation") {
                    failed = false
                    flow.issue()
                }.buttonStyle(.bordered)
            case .invited:
                Text("One-time sample invitation ready. Valid for 10 minutes.")
                    .font(.subheadline)
                Button("Redeem sample invitation") { flow.redeem() }
                    .buttonStyle(.borderedProminent)
                    .tint(HBDesign.primaryAction)
            case .enrolled:
                Label("Sample device session ready", systemImage: "iphone")
                    .font(.subheadline)
                Text("The session is for pairing only; it cannot read or upload health data.")
                    .font(.caption).foregroundStyle(HBDesign.secondaryText)
                Button("Simulate sample authentication") { flow.claim() }
                    .buttonStyle(.bordered)
            case .consenting:
                Text("Sample identity: ChatGPT test account").font(.subheadline)
                Text("Data types to authorize for sharing").font(.subheadline.bold())
                ForEach(PrivateReadMetric.allCases) { metric in
                    Toggle(metric.displayTitle, isOn: Binding(
                        get: { flow.draft.metrics.contains(metric) },
                        set: { flow.setMetric(metric, enabled: $0); failed = false }
                    ))
                }
                Picker("Lookback period", selection: Binding(
                    get: { flow.draft.rangeDays },
                    set: { flow.setRangeDays($0); failed = false }
                )) {
                    ForEach(PrivateReadConsentDraft.dayOptions, id: \.self) { days in
                        Text("\(days) days").tag(days)
                    }
                }
                Picker("Permission duration", selection: Binding(
                    get: { flow.draft.expiryDays },
                    set: { flow.setExpiryDays($0); failed = false }
                )) {
                    ForEach(PrivateReadConsentDraft.dayOptions, id: \.self) { days in
                        Text("\(days) days").tag(days)
                    }
                }
                Text("The date range is fixed at confirmation. New approval is required when permission expires.")
                    .font(.caption).foregroundStyle(HBDesign.secondaryText)
                Toggle("I approve sample read access only for the selected data types and duration.",
                       isOn: Binding(get: { flow.draft.accepted },
                                     set: { flow.setAccepted($0); failed = false }))
                    .disabled(!flow.draft.hasValidScope)
                Button("Approve sample permission") {
                    do { try flow.approve(); failed = false }
                    catch { failed = true }
                }
                .buttonStyle(.borderedProminent)
                .tint(HBDesign.primaryAction)
                .disabled(!flow.draft.canConfirm)
                if failed {
                    Text("Sample permission could not be validated. Select and approve again.")
                        .font(.caption).foregroundStyle(.orange)
                }
            case .approved:
                Text("Local approval validated. No permission was sent to a server.")
                    .font(.caption).foregroundStyle(HBDesign.secondaryText)
            }
            if flow.stage != .idle && flow.stage != .expired {
                Button(flow.stage == .approved ? String(localized: "Revoke sample permission") : String(localized: "Cancel"),
                       role: .destructive) { reset() }
                    .buttonStyle(.bordered)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        // Do not keep an idle or completed rehearsal ticking in a hidden
        // disclosure or during a tab transition. Expiry checks remain active
        // in the timed stages, and publish only an actual expiry transition.
        .task(id: flow.stage) {
            guard flow.needsExpiryMonitoring else { return }
            let monitoredStage = flow.stage
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                catch { return }
                guard !Task.isCancelled, flow.stage == monitoredStage else { return }
                if let expired = flow.expiredSnapshot() {
                    flow = expired
                    return
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { reset() } }
        .onDisappear { reset() }
    }

    private func reset() {
        flow.reset()
        failed = false
    }
}
#endif
