import SwiftUI
import UIKit

@MainActor
struct SummaryScreen: View {
    @ObservedObject var model: SummaryViewModel
    @State private var shareDraft = LocalSummaryShareDraft()
    @State private var shareItem: LocalSummaryShareItem?
    @State private var shareFailed = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var locale

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Summarize health data", systemImage: "chart.bar.xaxis")
                        .font(.title2.bold())
                        .foregroundStyle(.tint)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("hb.summary.title")
                    Text("Calculate selected measurements on this device only, for today or the last 7 or 30 days. Summaries are not sent automatically to another service.")
                        .font(.subheadline).foregroundStyle(HBDesign.secondaryText)
                    Picker("Period", selection: $model.period) {
                        ForEach(SummaryPeriod.allCases) { period in
                            Text(period.title).tag(period)
                        }
                    }
                    .pickerStyle(.menu)
                    DisclosureGroup("\(model.selection.count) measurements") {
                        ForEach(SummaryMetric.catalog) { definition in
                            Toggle(definition.title, isOn: Binding(
                                get: { model.selection.contains(definition.metric) },
                                set: { selected in
                                    if selected { model.selection.insert(definition.metric) }
                                    else { model.selection.remove(definition.metric) }
                                }
                            ))
                            .font(.subheadline)
                        }
                    }
                    Button {
                        Task { await model.refresh() }
                    } label: {
                        Label(model.busy ? String(localized: "Calculating…") : String(localized: "Calculate summary"), systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(HBDesign.primaryAction)
                    .disabled(model.selection.isEmpty || model.busy)
                    if model.busy { ProgressView() }
                }
                .padding(16)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
                .disabled(model.busy)
                if let error = model.error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.subheadline).foregroundStyle(.orange)
                }
                if let range = model.window, !model.entries.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(SummaryDisplayFormatter.interval(range, locale: locale))
                            .font(.caption).foregroundStyle(HBDesign.secondaryText)
                        ForEach(model.entries) { entry in
                            SummaryResultRow(entry: entry, locale: locale)
                            if entry.id != model.entries.last?.id { Divider() }
                        }
                        Text("Totals such as steps and energy come from HealthKit statistics. Sleep is the union of overlapping intervals marked as asleep. Results may differ from Apple Health because of source priority and period boundaries. Missing measurements are not treated as zero.")
                            .font(.caption).foregroundStyle(HBDesign.secondaryText)
                        sharePanel(range: range)
                        Button("Clear summary", role: .destructive) { model.clear() }
                            .font(.caption)
                    }
                    .padding(16)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
                }
            }
            .padding(18)
            .frame(maxWidth: 650)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .onChange(of: model.resultID) { _, _ in resetShare(); shareItem = nil }
        .onChange(of: model.selection) { _, _ in resetShare() }
        .onChange(of: model.busy) { _, _ in resetShare() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { resetShare() }
            if phase == .background { shareItem = nil }
        }
        .onDisappear { resetShare() }
        .sheet(item: $shareItem, onDismiss: { resetShare() }) { item in
            LocalSummaryActivitySheet(text: item.text) {
                if shareItem?.id == item.id { shareItem = nil }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func sharePanel(range: DateInterval) -> some View {
        let available = PrivateReadMetric.allCases.filter { metric in
            model.entries.contains { $0.id == metric.rawValue }
        }
        return VStack(alignment: .leading, spacing: 10) {
            if !available.isEmpty {
                Divider()
                Label("Share summary only", systemImage: "square.and.arrow.up")
                    .font(.headline)
                Text("The calculated summary of selected measurements, date range and read status will be shared. Raw records and device information are not included. You choose the recipient in the iOS share sheet. This may include sensitive personal data.")
                    .font(.caption).foregroundStyle(HBDesign.secondaryText)
                ForEach(available) { metric in
                    Toggle(model.entries.first(where: { $0.id == metric.rawValue })?.definition.title ?? metric.displayTitle, isOn: Binding(
                        get: { shareDraft.selected.contains(metric) },
                        set: { value in
                            shareDraft.setMetric(metric, enabled: value)
                            shareFailed = false
                        }
                    ))
                }
                Toggle("I want to share the selected summary.", isOn: Binding(
                    get: { shareDraft.canShare(resultID: model.resultID) },
                    set: { value in
                        shareDraft.setAccepted(value, resultID: model.resultID)
                        shareFailed = false
                    }))
                    .disabled(shareDraft.selected.isEmpty || model.resultID == nil)
                Button {
                    openShare(expectedRange: range)
                } label: {
                    Label("Open share sheet", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!shareDraft.canShare(resultID: model.resultID) || model.busy || shareItem != nil)
                Text("Each share attempt requires selecting and approving again.")
                    .font(.caption).foregroundStyle(HBDesign.secondaryText)
                if shareFailed {
                    Text("The summary could not be prepared for sharing. Select and approve again.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    private func openShare(expectedRange: DateInterval) {
        guard scenePhase == .active, !model.busy, shareItem == nil,
              let range = model.window, range == expectedRange, let resultID = model.resultID else {
            resetShare()
            shareFailed = true
            return
        }
        do {
            let text = try shareDraft.consume(entries: model.entries, window: range, resultID: resultID)
            shareFailed = false
            shareItem = LocalSummaryShareItem(text: text)
        } catch {
            shareFailed = true
        }
    }

    private func resetShare() {
        shareDraft.reset()
        shareFailed = false
    }

}

/// Display only: preserve the complete metric name, read status and formatted
/// value when a translation or larger text size cannot fit on one line.
@MainActor
private struct SummaryResultRow: View {
    let entry: SummaryEntry
    let locale: Locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                stacked
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        description.fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 8)
                        valueLabel.fixedSize(horizontal: true, vertical: false)
                            .multilineTextAlignment(.trailing)
                    }
                    stacked
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 5) {
            description
            valueLabel
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var description: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(entry.definition.title).font(.subheadline.weight(.medium))
            if entry.readFailed {
                Text("Could not read").font(.caption).foregroundStyle(.orange)
            } else if entry.value == nil {
                Text("Records or read permission may be unavailable")
                    .font(.caption).foregroundStyle(HBDesign.secondaryText)
            }
        }
    }

    @ViewBuilder
    private var valueLabel: some View {
        if let value = entry.value {
            Text(SummaryDisplayFormatter.value(value, unit: entry.unit, locale: locale))
                .font(.headline.monospacedDigit())
        } else {
            Text("—")
                .foregroundStyle(HBDesign.secondaryText)
                .accessibilityHidden(true)
        }
    }
}

private struct LocalSummaryShareItem: Identifiable {
    let id = UUID()
    let text: String
}

private struct LocalSummaryActivitySheet: UIViewControllerRepresentable {
    let text: String
    let didFinish: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in didFinish() }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

@MainActor
struct AutomaticSyncPanel: View {
    @ObservedObject var model: ExportViewModel
    @ObservedObject var sync: AutomaticSync
    @State private var accepted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Automatic API transfer", systemImage: "arrow.triangle.2.circlepath")
                .font(.headline)
            Text("Records from the last 48 hours are resent only to the HTTPS health service you approved. The recipient must deduplicate repeated records by UUID. Export older records manually; deleted records are not reflected automatically.")
                .font(.caption).foregroundStyle(HBDesign.secondaryText)

            if sync.enabled {
                if sync.hasValidLocalProfile {
                    Label("Local automatic transfer enabled", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green).font(.subheadline.weight(.semibold))
                } else {
                    Label("Saved setting; local configuration not yet validated.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).font(.subheadline.weight(.semibold))
                }
                if sync.hasValidLocalProfile, let profile = sync.profile {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Destination").font(.caption.weight(.semibold))
                        Text(verbatim: profile.endpoint).font(.caption).textSelection(.enabled)
                    }
                    DisclosureGroup {
                        ForEach(HealthMetric.allCases.filter { profile.metrics.contains($0) }) { metric in
                            Text(metric.displayTitle).font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } label: {
                        HStack {
                            Text("Approved data types")
                            Text(profile.metrics.count, format: .number)
                        }
                    }
                }
                if let last = sync.lastAttempt {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Last attempt").font(.caption.weight(.semibold))
                        Text(last.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                    }
                }
                if let success = sync.lastSuccess {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Last successful HTTP transfer").font(.caption.weight(.semibold))
                        Text(success.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                    }
                }
                if let warning = sync.scheduleWarning {
                    Label(warning, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
                Button {
                    Task { await sync.runIfDue(force: true) }
                } label: {
                    Label(sync.running ? String(localized: "Transferring…") : String(localized: "Sync now"), systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(HBDesign.primaryAction)
                .disabled(sync.running || model.busy)
                if sync.running { ProgressView() }
                Button("Stop automatic transfer", role: .destructive) {
                    accepted = false
                    model.stopAutomaticSync()
                }
                .buttonStyle(.bordered)
                Text("Stopping cancels future transfers; an HTTP request already started may have reached the recipient.")
                    .font(.caption).foregroundStyle(HBDesign.secondaryText)
            } else {
                Text("Off").font(.subheadline.weight(.semibold)).foregroundStyle(HBDesign.secondaryText)
                if let endpoint = try? EndpointValidator.url(from: model.endpoint) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Destination").font(.caption.weight(.semibold))
                        Text(verbatim: endpoint.absoluteString).font(.caption).textSelection(.enabled)
                    }
                } else {
                    Text("Enter a valid HTTPS address first.").font(.caption)
                }
                Text("Automatic transfer requires a Bearer token. The data types selected on the manual export screen are fixed to this permission.")
                    .font(.caption).foregroundStyle(HBDesign.secondaryText)
                DisclosureGroup {
                    ForEach(HealthMetric.available.filter { model.selected.contains($0) }) { metric in
                        Text(metric.displayTitle).font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                    }
                } label: {
                    HStack {
                        Text("Data types to send")
                        Text(model.selected.count, format: .number)
                    }
                }
                Toggle("I confirm that this destination is a health or fitness service and consent to sending the listed data regularly.", isOn: $accepted)
                    .font(.subheadline)
                Button {
                    let consent = accepted
                    accepted = false
                    Task { await model.enableAutomaticSync(consent: consent) }
                } label: {
                    Label("Enable and try first transfer", systemImage: "checkmark.shield")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(HBDesign.primaryAction)
                .disabled(!accepted || model.busy || sync.running || model.selected.isEmpty ||
                          model.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          (try? EndpointValidator.healthUploadURL(from: model.endpoint)) == nil)
            }
            if let status = sync.status {
                Text(status.message).font(.caption).foregroundStyle(HBDesign.secondaryText)
            }
            Text("Retries occur roughly every 6 hours, or about 1 hour after an error. iOS determines background scheduling; transfers may be delayed when the device is locked or the app is force-quit. Changing the destination or token disables automatic permission.")
                .font(.caption).foregroundStyle(HBDesign.secondaryText)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        .onChange(of: model.endpoint) { _, _ in accepted = false }
        .onChange(of: model.token) { _, _ in accepted = false }
        .onChange(of: model.selected) { _, _ in accepted = false }
        .onChange(of: sync.enabled) { _, _ in accepted = false }
    }
}

@MainActor
struct CloudPreviewPanel: View {
    @State private var draft = SyntheticPreviewDraft()
    @State private var operationID: UUID?
    @State private var previewTask: Task<Void, Never>?
    @State private var result: String?
    @State private var succeeded = false
    @Environment(\.scenePhase) private var scenePhase

    private var running: Bool { operationID != nil }
    private var tokenBinding: Binding<String> {
        Binding(get: { draft.token }, set: { draft.replaceToken($0) })
    }
    private var acceptanceBinding: Binding<Bool> {
        Binding(get: { draft.accepted }, set: { draft.setAcceptance($0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("HealthBridge cloud preview", systemImage: "cloud")
                    .font(.headline)
                Spacer()
                Text("Test").font(.caption2.bold())
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
            }
            Text("Free test API and Neon database. Records in your Health app are neither read nor sent.")
                .font(.subheadline).foregroundStyle(HBDesign.secondaryText)
            Text(CloudPreviewClient.origin)
                .font(.caption).foregroundStyle(HBDesign.secondaryText).textSelection(.enabled)
            Button {
                runPreview {
                    try await CloudPreviewClient().check()
                    return String(localized: "API and database are reachable. Synthetic preview only.")
                } failure: { _ in
                    String(localized: "Connection could not be verified. The free server may be asleep; try again later.")
                }
            } label: {
                Label("Test cloud connection", systemImage: "checkmark.shield")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(HBDesign.primaryAction)
            .disabled(running || scenePhase != .active)
            DisclosureGroup("Authorized sample data transfer") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Only the three built-in synthetic records (steps, body fat and sleep) are sent. Do not use an admin token here; use an expiring upload token. The token is not saved.")
                        .font(.caption).foregroundStyle(HBDesign.secondaryText)
                    SecureField("Synthetic test upload token", text: tokenBinding)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                    Toggle("I consent to sending these three synthetic records to the test server.", isOn: acceptanceBinding)
                        .font(.subheadline)
                        .disabled(draft.token.isEmpty)
                    Button {
                        guard scenePhase == .active, !running,
                              let credential = draft.takeAuthorizedToken() else { return }
                        runPreview {
                            let count = try await CloudPreviewClient().sendSynthetic(token: credential, consent: true)
                            return String(localized: "Synthetic records accepted") + ": " + count.formatted()
                        } failure: { error in
                            if case HealthBridgeError.httpError(let code) = error {
                                return String(localized: "Test failed. Check the token's upload permission and expiry.") + " (HTTP " + String(code) + ")"
                            }
                            return String(localized: "Test failed. Check the connection and test token.")
                        }
                    } label: {
                        Label("Send synthetic records", systemImage: "paperplane")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(running || !draft.canSend || scenePhase != .active)
                }
                .disabled(running || scenePhase != .active)
                .padding(.top, 8)
            }
            if running { ProgressView("Waiting for server response…").font(.caption) }
            if let result {
                Label(result, systemImage: succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(succeeded ? Color.green : Color.orange)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { resetPreview() }
        }
        .onDisappear { resetPreview() }
    }

    // Only the current screen's foreground attempt can publish a result.
    private func runPreview(
        operation: @escaping @MainActor () async throws -> String,
        failure: @escaping @MainActor (Error) -> String
    ) {
        guard scenePhase == .active, !running else { return }
        let id = UUID()
        operationID = id
        result = nil
        succeeded = false
        previewTask = Task { @MainActor in
            defer {
                if operationID == id {
                    operationID = nil
                    previewTask = nil
                }
            }
            // A reset may have happened before this task got its first turn.
            guard operationID == id, !Task.isCancelled else { return }
            do {
                let message = try await operation()
                guard operationID == id, !Task.isCancelled else { return }
                succeeded = true
                result = message
            } catch {
                guard operationID == id, !Task.isCancelled else { return }
                succeeded = false
                result = failure(error)
            }
        }
    }

    private func resetPreview() {
        // Invalidate before cancelling so a late completion cannot overwrite
        // the next attempt or reintroduce a stale connection status.
        // Ordinary tab navigation from an untouched panel is a no-op.
        guard operationID != nil || previewTask != nil || draft != SyntheticPreviewDraft()
                || result != nil || succeeded else { return }
        operationID = nil
        previewTask?.cancel()
        previewTask = nil
        draft = SyntheticPreviewDraft()
        result = nil
        succeeded = false
    }
}
