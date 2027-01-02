import SwiftUI
import UIKit

enum HBDesign {
    static let brand = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.20, green: 0.83, blue: 0.60, alpha: 1)
            : UIColor(red: 0.02, green: 0.40, blue: 0.29, alpha: 1)
    })
    // Keep the adaptive brand color for text/icons. White text on its
    // bright dark-mode variant is too low contrast for primary buttons.
    static let primaryActionRGB = (red: 12.0 / 255, green: 121.0 / 255, blue: 86.0 / 255)
    static let primaryAction = Color(.sRGB, red: primaryActionRGB.red,
                                     green: primaryActionRGB.green, blue: primaryActionRGB.blue)
    // Explicit readable secondary text on grouped cards in both appearances.
    // The system secondary style rendered at only 3.44:1 on white in CI.
    static func secondaryTextRGB(dark: Bool) -> (red: Double, green: Double, blue: Double) {
        // Keep each arithmetic expression independently typed for Swift's solver.
        let divisor: Double = 255.0
        if dark {
            let gray: Double = 152.0 / divisor
            let blue: Double = 159.0 / divisor
            return (red: gray, green: gray, blue: blue)
        }
        let gray: Double = 96.0 / divisor
        let blue: Double = 102.0 / divisor
        return (red: gray, green: gray, blue: blue)
    }
    static let secondaryText = Color(uiColor: UIColor { traits in
        let rgb = HBDesign.secondaryTextRGB(dark: traits.userInterfaceStyle == .dark)
        return UIColor(red: CGFloat(rgb.red), green: CGFloat(rgb.green),
                       blue: CGFloat(rgb.blue), alpha: 1)
    })
    static let spacing: CGFloat = 16
    static let cardRadius: CGFloat = 20
}
/// Display-only filtering. Search terms never mutate export selections or permissions.
enum MetricSearch {
    static func matches(_ query: String, title: String, locale: Locale = .current) -> Bool {
        query.split(whereSeparator: { $0.isWhitespace }).allSatisfy { term in
            title.range(of: String(term), options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                        locale: locale) != nil
        }
    }
}

private let brand = HBDesign.brand

@MainActor
struct MainView: View {
    @ObservedObject var model: ExportViewModel
    @Binding var appearance: String
    @State private var tab: Tab = .export
    @State private var path: [HomeRoute] = []
    @Environment(\.scenePhase) private var scenePhase

    enum Tab {
        case export, integration, settings
    }

    // Keep only the selected screen mounted. The native TabView retained
    // inactive hosting controllers and intermittently stalled tab transitions.
    var body: some View {
        selectedScreen
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if tab != .export || path.isEmpty {
                    tabBar
                }
            }
        .tint(brand)
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                Task { await model.autoSync.runIfDue() }
            } else if phase == .background {
                model.autoSync.schedule()
            }
        }
        .alert("HealthBridge", isPresented: Binding(
            get: { model.alert != nil },
            set: { if !$0 { model.alert = nil } }
        )) {
            Button("OK", role: .cancel) { model.alert = nil }
        } message: { Text(model.alert ?? "") }
        .sheet(item: $model.sharedFile) { file in
            ShareSheet(url: file.url) {
                ExportService.removeFile(file.url)
            }
            .presentationDetents([.medium, .large])
        }
        // Mask sensitive preview while the system snapshots the app switcher.
        .overlay {
            if scenePhase != .active {
                Color(.systemBackground)
                    .ignoresSafeArea()
                    .overlay {
                        VStack(spacing: 12) {
                            Image(systemName: "lock.shield.fill").font(.system(size: 40))
                            Text("HealthBridge").font(.headline)
                        }.foregroundStyle(brand)
                    }
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private var selectedScreen: some View {
        switch tab {
        case .export:
            homeTab
        case .integration:
            IntegrationScreen(model: model, openExport: { tab = .export })
        case .settings:
            PrivacyScreen(model: model, appearance: $appearance)
        }
    }

    private var tabBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 0) {
                tabButton(.export, title: "Home", icon: "house", selectedIcon: "house.fill", id: "hb.tab.home")
                tabButton(.integration, title: "Connections", icon: "link", selectedIcon: "link", id: "hb.tab.connections")
                tabButton(.settings, title: "Settings", icon: "gearshape", selectedIcon: "gearshape.fill", id: "hb.tab.settings")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        .background(Color(.secondarySystemGroupedBackground))
    }

    private func tabButton(_ destination: Tab, title: LocalizedStringKey, icon: String,
                           selectedIcon: String, id: String) -> some View {
        let selected = tab == destination
        return Button {
            tab = destination
        } label: {
            VStack(spacing: 4) {
                Image(systemName: selected ? selectedIcon : icon)
                    .font(.title3)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.caption.weight(selected ? .semibold : .regular))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(selected ? brand : HBDesign.secondaryText)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.vertical, 4)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(brand.opacity(0.10))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    private var homeTab: some View {
        NavigationStack(path: $path) {
            HomeScreen(model: model, openIntegration: openIntegration)
                .navigationTitle("HealthBridge")
                .navigationBarTitleDisplayMode(.inline)
                .navigationDestination(for: HomeRoute.self) { route in
                    switch route {
                    case .manualExport:
                        ExportScreen(model: model, openIntegration: openIntegration)
                            .navigationTitle("Manual export")
                    case .summary:
                        SummaryScreen(model: model.summary)
                            .navigationTitle("Health summary")
                    }
                }
        }
    }

    private func openIntegration() {
        path.removeAll()
        tab = .integration
    }
}

private enum HomeRoute: Hashable {
    case manualExport, summary
}

private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    let didFinish: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let view = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        view.completionWithItemsHandler = { _, _, _, _ in didFinish() }
        return view
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

@MainActor
private struct HomeScreen: View {
    @ObservedObject var model: ExportViewModel
    let openIntegration: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HBDesign.spacing) {
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: "heart.text.square.fill")
                        .font(.largeTitle).foregroundStyle(brand)
                        .accessibilityHidden(true)
                    Text("Your health data, under your control.")
                        .accessibilityIdentifier("hb.home.title")
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                        .fixedSize(horizontal: false, vertical: true)
                    Label("ChatGPT access is not available yet", systemImage: "lock.shield")
                        .accessibilityIdentifier("hb.home.privateUnavailable")
                        .font(.subheadline)
                    Text("You’ll be able to manage sharing permissions when the secure connection is ready.")
                        .font(.subheadline).foregroundStyle(HBDesign.secondaryText)
                    Button(action: openIntegration) {
                        Label("Manage connections", systemImage: "link")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(HBDesign.primaryAction)
                }
                .cardStyle()
                VStack(alignment: .leading, spacing: 12) {
                    sectionTitle("Health data", icon: "heart")
                    NavigationLink(value: HomeRoute.manualExport) {
                        Label("Select and export data", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("hb.home.manualExport")
                    Divider()
                    NavigationLink(value: HomeRoute.summary) {
                        Label("View health summary", systemImage: "chart.bar.xaxis")
                    }
                    .accessibilityIdentifier("hb.home.summary")
                }
                .cardStyle()
                AutomaticSyncPanel(model: model, sync: model.autoSync)
            }
            .padding(HBDesign.spacing)
            .frame(maxWidth: 650)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
    }
}

@MainActor
private struct ExportScreen: View {
    @ObservedObject var model: ExportViewModel
    let openIntegration: () -> Void
    @State private var showEmptyMetrics = false
    @State private var metricQuery = ""
    @FocusState private var metricSearchFocused: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale

    private var searchingMetrics: Bool {
        !metricQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                hero
                dates
                metrics
                prepare
                if let export = model.export { preview(export) }
            }
            .padding(18)
            .frame(maxWidth: 650)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(.systemGroupedBackground))
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 14) {
            let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                Image(systemName: "heart.text.square.fill")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(.white)
                    .accessibilityHidden(true)
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                Label("On-device processing", systemImage: "lock.shield")
                    .font(.caption.weight(.semibold))
                    .padding(8)
                    .background(.white.opacity(0.15), in: Capsule())
            }
            Text("Your health data, under your control.")
                .accessibilityIdentifier("hb.export.title")
                .accessibilityAddTraits(.isHeader)
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
            Text("Select, preview and export Apple Health records to a compatible service of your choice.")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.88))
            VStack(alignment: .leading, spacing: 6) {
                Text("\(model.selected.count) data types selected")
                Text(model.permissionRequested
                     ? String(localized: "Permission request made")
                     : String(localized: "Permission not requested yet"))
            }
            .font(.caption.weight(.medium))
            .padding(.top, 4)
        }
        .foregroundStyle(.white)
        .padding(22)
        .background(LinearGradient(colors: [Color(red: 0.02, green: 0.36, blue: 0.26), Color(red: 0.06, green: 0.29, blue: 0.39)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 24))
    }

    private var dates: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Date range", icon: "calendar")
            Menu("Quick range") {
                Button("Last 7 days") { model.setRange(days: 7) }
                Button("Last 30 days") { model.setRange(days: 30) }
                Button("Last 90 days") { model.setRange(days: 90) }
            }
            .buttonStyle(.bordered)
            DatePicker("Start date", selection: $model.startDate, in: ...Date(), displayedComponents: .date)
            Divider()
            DatePicker("End date", selection: $model.endDate, in: ...Date(), displayedComponents: .date)
            Text("Start and end dates are inclusive.")
                .font(.caption).foregroundStyle(HBDesign.secondaryText)
        }
        .cardStyle()
        .disabled(model.busy)
    }

    private var metrics: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("Data types", icon: "heart.text.clipboard")
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(HBDesign.secondaryText)
                        .accessibilityHidden(true)
                    TextField("Search data types", text: $metricQuery)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($metricSearchFocused)
                        .submitLabel(.search)
                        .onSubmit { metricSearchFocused = false }
                        .accessibilityIdentifier("hb.export.metricSearch")
                    if !metricQuery.isEmpty {
                        Button {
                            metricQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(HBDesign.secondaryText)
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                        .accessibilityIdentifier("hb.export.clearMetricSearch")
                    }
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                if searchingMetrics {
                    Text("\(model.selected.count) data types selected")
                        .font(.caption).foregroundStyle(HBDesign.secondaryText)
                        .accessibilityIdentifier("hb.export.filteredSelectionCount")
                } else {
                    Button {
                        model.selected = model.selected.count == HealthMetric.available.count ? [] : Set(HealthMetric.available)
                    } label: {
                        if model.selected.count == HealthMetric.available.count {
                            Text("Clear")
                        } else {
                            HStack {
                                Text("Select all")
                                Text(HealthMetric.available.count, format: .number)
                            }
                        }
                    }
                    .font(.subheadline.weight(.medium))
                }
            }
            if searchingMetrics {
                // No bulk selection while filtering: only visible, individually tapped
                // metric toggles can change the selection. Hidden selections stay intact.
                let matches = HealthMetric.available.filter {
                    MetricSearch.matches(metricQuery, title: $0.displayTitle, locale: locale)
                }
                if matches.isEmpty {
                    Text("No matching data types")
                        .font(.subheadline).foregroundStyle(HBDesign.secondaryText)
                        .accessibilityIdentifier("hb.export.noMatchingMetrics")
                } else {
                    ForEach(matches) { metric in
                        MetricSelectionRow(metric: metric, model: model)
                    }
                }
                Text("Search only filters the list; your other selections remain selected.")
                    .font(.caption).foregroundStyle(HBDesign.secondaryText)
            } else {
                ForEach(MetricGroup.allCases) { group in
                    MetricGroupView(group: group, model: model)
                    if group != MetricGroup.allCases.last { Divider() }
                }
            }
            Text("Read permission is requested only for selected types supported by your iOS version. Huawei and Xiaomi records are included only if they are available in Apple Health and readable within your selection. Select sensitive types, such as GPS routes and symptoms, only if you want to share them.")
                .font(.caption).foregroundStyle(HBDesign.secondaryText)
        }
        .cardStyle()
        .disabled(model.busy)
    }

    private var prepare: some View {
        VStack(spacing: 10) {
            Button {
                Task { await model.prepare() }
            } label: {
                Label(model.busy && model.export == nil ? String(localized: "Preparing records…") : String(localized: "Prepare data"),
                      systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(HBDesign.primaryAction)
            .disabled(model.busy || model.selected.isEmpty)
            if model.busy && model.export == nil {
                ProgressView(value: model.progress)
                Text("Reading Apple Health records…").font(.caption).foregroundStyle(HBDesign.secondaryText)
            }
        }
    }

    private func preview(_ export: HealthExport) -> some View {
        let counts = export.counts
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    sectionTitle("Export preview", icon: "checkmark.shield")
                    Text("\(export.records.count) records")
                        .font(.system(.title, design: .rounded, weight: .bold))
                }
                Spacer()
                Button("Clear", role: .destructive) { model.invalidatePreview() }
                    .font(.caption)
                    .disabled(model.busy)
            }
            ForEach(HealthMetric.allCases.filter { export.selectedMetrics.contains($0.rawValue) && (showEmptyMetrics || (counts[$0.rawValue] ?? 0) > 0) }) { metric in
                HStack {
                    Text(metric.displayTitle).font(.subheadline)
                    Spacer()
                    Text((counts[metric.rawValue] ?? 0).formatted())
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(HBDesign.secondaryText)
                }
            }
            let emptyCount = export.selectedMetrics.filter { (counts[$0] ?? 0) == 0 }.count
            if emptyCount > 0 {
                Button {
                    showEmptyMetrics.toggle()
                } label: {
                    HStack {
                        Text(showEmptyMetrics ? String(localized: "Hide types without records") : String(localized: "Show types without records"))
                        Text(emptyCount, format: .number)
                    }
                }
                .font(.caption.weight(.medium))
            }
            if let issues = export.readIssues, !issues.isEmpty {
                Label("\(issues.count) data types could not be read and were not included.", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                ForEach(HealthMetric.available.filter { issues[$0.rawValue] != nil }) { metric in
                    Text(metric.displayTitle).font(.caption).foregroundStyle(HBDesign.secondaryText)
                }
            }
            Text("These are raw records; overlapping measurements from different sources are retained. Zero records may mean that there are no measurements or read permission was not granted.")
                .font(.caption).foregroundStyle(HBDesign.secondaryText)
            Divider()
            Picker("File format", selection: $model.format) {
                ForEach(ExportFormat.allCases) { format in Text(format.rawValue).tag(format) }
            }
            .pickerStyle(.segmented)
            .disabled(model.busy)
            Text(model.format.detail).font(.caption).foregroundStyle(HBDesign.secondaryText)
            if model.format == .csv, export.records.contains(where: { $0.details?.points != nil }) {
                Text("JSON is recommended for ECG, routes and other series data. Some spreadsheet apps may truncate long cells.")
                    .font(.caption).foregroundStyle(HBDesign.secondaryText)
            }

            Button { model.makeShareFile() } label: {
                Label("Share file", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity).padding(.vertical, 5)
            }
            .buttonStyle(.borderedProminent)
            .tint(HBDesign.primaryAction)
            .disabled(!model.ready)

            Button(action: openIntegration) {
                Label("Transfer via API", systemImage: "arrow.up.right")
                    .frame(maxWidth: .infinity).padding(.vertical, 5)
            }
            .buttonStyle(.bordered)
            .disabled(!model.ready)

            Text("Share only with health services you trust and whose processing of your data you accept. The generated file contains sensitive personal information.")
                .font(.caption).foregroundStyle(HBDesign.secondaryText)
        }
        .cardStyle()
    }
}

@MainActor
private struct MetricSelectionRow: View {
    let metric: HealthMetric
    @ObservedObject var model: ExportViewModel

    var body: some View {
        Toggle(isOn: Binding(
            get: { model.selected.contains(metric) },
            set: { value in
                if value { model.selected.insert(metric) }
                else { model.selected.remove(metric) }
            }
        )) { Text(metric.displayTitle).font(.subheadline) }
            .accessibilityIdentifier("hb.metric." + metric.rawValue)
    }
}

@MainActor
private struct MetricGroupView: View {
    let group: MetricGroup
    @ObservedObject var model: ExportViewModel
    @State private var expanded = false
    private var metrics: [HealthMetric] { HealthMetric.available.filter { $0.group == group } }
    private var count: Int { metrics.filter { model.selected.contains($0) }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack {
                    Image(systemName: group.icon)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(brand)
                        .frame(width: 36, height: 36)
                        .background(brand.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                    Text(group.displayTitle).font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Text(verbatim: "\(count.formatted())/\(metrics.count.formatted())").font(.caption.monospacedDigit()).foregroundStyle(HBDesign.secondaryText)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold)).foregroundStyle(HBDesign.secondaryText)
                }
                .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(group.displayTitle))
            .accessibilityValue(Text("\(count) data types selected"))
            if expanded {
                Button(count == metrics.count ? String(localized: "Clear group") : String(localized: "Select entire group")) {
                    model.selectAll(in: group)
                }
                .font(.caption.weight(.medium))
                ForEach(metrics) { metric in
                    MetricSelectionRow(metric: metric, model: model)
                }
            }
        }
    }
}

@MainActor
private struct IntegrationScreen: View {
    @ObservedObject var model: ExportViewModel
    let openExport: () -> Void
    @State private var confirmReset = false
    @State private var showAdvanced = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "arrow.up.right.circle.fill")
                        .font(.system(size: 34)).foregroundStyle(brand)
                        .accessibilityHidden(true)
                    Text("AI connections")
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("hb.connections.title")
                    Text("The secure ChatGPT connection is not ready yet. Existing manual transfer options are available in advanced settings.")
                        .font(.subheadline).foregroundStyle(HBDesign.secondaryText)
                }
                .cardStyle()

                DisclosureGroup("Advanced connection options", isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: HBDesign.spacing) {
                CloudPreviewPanel()
                #if DEBUG || HEALTHBRIDGE_INTERNAL_TESTFLIGHT
                PrivateConsentPreview()
                #endif

                VStack(alignment: .leading, spacing: 12) {
                    sectionTitle("Connection details", icon: "link")
                    Text("HTTPS endpoint").font(.caption.weight(.semibold))
                    TextField("https://example.com/api/health", text: $model.endpoint)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .textFieldStyle(.roundedBorder)
                    Text("Bearer token (optional)").font(.caption.weight(.semibold))
                    SecureField("Access token", text: $model.token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                    if let url = try? EndpointValidator.url(from: model.endpoint), EndpointValidator.isPreviewHost(url) {
                        Label("Real records cannot be sent to this test address.", systemImage: "exclamationmark.shield")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Button("Save connection") { model.saveConnection() }
                        .buttonStyle(.bordered)
                        .disabled((try? EndpointValidator.healthUploadURL(from: model.endpoint)) == nil)
                    Button("Remove connection", role: .destructive) { confirmReset = true }
                        .font(.caption)
                    Text("The token is stored in this iPhone’s Keychain. Saving does not send data.")
                        .font(.caption).foregroundStyle(HBDesign.secondaryText)
                }
                .cardStyle()
                .disabled(model.busy)

                VStack(alignment: .leading, spacing: 14) {
                    sectionTitle("Send", icon: "paperplane")
                    if model.ready || (model.busy && model.export != nil) {
                        HStack {
                            Text("\(model.recordCount) records").font(.title3.bold())
                            Text(verbatim: "JSON").font(.caption)
                        }
                        if let url = try? EndpointValidator.url(from: model.endpoint) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Destination").font(.caption.weight(.semibold))
                                Text(verbatim: url.absoluteString)
                                    .font(.caption).textSelection(.enabled)
                                    .foregroundStyle(HBDesign.secondaryText)
                            }
                        }
                        Toggle("I confirm that this destination is a health or fitness service and consent to its processing of my selected health data.", isOn: $model.consent)
                            .font(.subheadline)
                            .disabled(model.busy)
                        Button {
                            Task { await model.send() }
                        } label: {
                            Label(model.busy ? String(localized: "Sending…") : String(localized: "Confirm and send"), systemImage: "paperplane.fill")
                                .frame(maxWidth: .infinity).padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(HBDesign.primaryAction)
                        .disabled(!model.ready || !model.consent || (try? EndpointValidator.healthUploadURL(from: model.endpoint)) == nil)
                        if model.busy { ProgressView() }
                    } else {
                        Text("No data is ready to transfer. Open Select and export data from Home first.")
                            .font(.subheadline).foregroundStyle(HBDesign.secondaryText)
                        Button("Return to Home", action: openExport)
                            .buttonStyle(.bordered)
                    }
                    if let status = model.apiStatus {
                        Label(status, systemImage: "checkmark.circle.fill")
                            .font(.subheadline).foregroundStyle(.green)
                    }
                    Text("Manual transfer occurs only when you press this button. A successful HTTP response alone does not guarantee that the destination processed the data correctly.")
                        .font(.caption).foregroundStyle(HBDesign.secondaryText)
                }
                .cardStyle()
                AutomaticSyncPanel(model: model, sync: model.autoSync)
                }
                }
                .cardStyle()
            }
            .padding(18)
            .frame(maxWidth: 650)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .confirmationDialog("Remove connection settings?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Delete connection", role: .destructive) { model.clearConnection() }
            Button("Cancel", role: .cancel) {}
        }
    }
}

@MainActor
private struct PrivacyScreen: View {
    @ObservedObject var model: ExportViewModel
    @State private var showPairingDemo = false
    @Binding var appearance: String

    var body: some View {
        // Use a bounded, non-lazy layout for this small settings screen.
        // Avoid Form's collection-view layout during RTL tab transitions.
        ScrollView {
            VStack(alignment: .leading, spacing: HBDesign.spacing) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Privacy first.")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("hb.settings.title")
                Text("HealthBridge does not modify Apple Health records or use them for advertising or analytics. Local export requires no HealthBridge account or server.")
                    .font(.subheadline).foregroundStyle(HBDesign.secondaryText)
            }
            .cardStyle()

            VStack(alignment: .leading, spacing: 12) {
                Text("ChatGPT connection").font(.headline).accessibilityAddTraits(.isHeader)
                Label("Not available yet", systemImage: "lock")
                    .font(.subheadline.weight(.semibold))
                Text("Connection requires completed secure device pairing and private server verification.")
                    .font(.subheadline).foregroundStyle(HBDesign.secondaryText)
                Text("Planned read-only access: step, weight and sleep summaries. Permission will last at most 30 days and can be revoked.")
                    .font(.caption).foregroundStyle(HBDesign.secondaryText)
                Text("Do not share invitation codes or access tokens in chat.")
                    .font(.caption).foregroundStyle(HBDesign.secondaryText)
                Button("Pairing example") { showPairingDemo = true }
                    .buttonStyle(.bordered)
            }
            .cardStyle()

            VStack(alignment: .leading, spacing: 12) {
                Text("Appearance").font(.headline).accessibilityAddTraits(.isHeader)
                Text("Theme")
                    .font(.subheadline)
                    .foregroundStyle(HBDesign.secondaryText)
                themeOption("Dark", value: "dark", icon: "moon.fill")
                themeOption("Light", value: "light", icon: "sun.max")
                themeOption("System", value: "system", icon: "circle.lefthalf.filled")
            }
            .cardStyle()

            VStack(alignment: .leading, spacing: 12) {
                Text("Data and permissions").font(.headline).accessibilityAddTraits(.isHeader)
                Text("Change read permissions in Apple Health under your profile and Apps. HealthKit does not tell the app which read permissions were denied.")
                    .font(.subheadline).foregroundStyle(HBDesign.secondaryText)
                Button("Clear prepared data and summaries from memory", role: .destructive) { model.invalidatePreview(); model.summary.clear() }
                    .buttonStyle(.bordered)
                    .disabled(model.busy)
                Button("Clear temporary export files", role: .destructive) { ExportService.clearTemporaryExports() }
                    .buttonStyle(.bordered)
                    .disabled(model.busy || model.sharedFile != nil)
            }
            .cardStyle()

            VStack(alignment: .leading, spacing: 12) {
                Text("Privacy policy").font(.headline).accessibilityAddTraits(.isHeader)
                Text("Selected measurements are processed in memory. Export creates a temporary file protected by the device lock. Data is transferred to the selected recipient when you share the file, confirm an API transfer or separately enable automatic transfer. The destination service has its own retention and deletion policies.")
                    .font(.subheadline)
                Text("API transfers use HTTPS and standard system trust validation; redirects are rejected. The connection URL is stored in device settings and the token in Keychain. The automatic transfer destination, token and data types are stored in the device Keychain. Revoke permission in Connections. Health records are not written to iCloud or an app-owned database.")
                    .font(.subheadline)
                Text(verbatim: "HealthBridge \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"))")
                    .font(.caption).foregroundStyle(HBDesign.secondaryText)
            }
            .cardStyle()
            }
            .padding(HBDesign.spacing)
            .frame(maxWidth: 650)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        // Present from the stable screen instead of an off-screen/lazy row.
        .sheet(isPresented: $showPairingDemo) {
            PairingDemoScreen()
        }
    }

    // Keep appearance selection in the same SwiftUI tree and avoid presenting
    // a native menu while the tab's preferred color scheme is being resolved.
    private func themeOption(_ title: LocalizedStringKey, value: String, icon: String) -> some View {
        let selected = appearance == value
        return Button {
            appearance = value
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .foregroundStyle(brand)
                    .accessibilityHidden(true)
                Text(title)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(brand)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("hb.settings.theme.\(value)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private func sectionTitle(_ title: LocalizedStringKey, icon: String) -> some View {
    Label(title, systemImage: icon)
        .font(.headline)
        .foregroundStyle(.primary)
        .accessibilityAddTraits(.isHeader)
}

private extension View {
    func cardStyle() -> some View {
        self.padding(HBDesign.spacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: HBDesign.cardRadius))
    }
}


// Local-only UI prototype: never accepts actual enrollment credentials or makes requests.
private struct PairingDemoScreen: View {
    @Environment(\.dismiss) private var dismiss
    @State private var sampleCode = ""
    @State private var session = PrivatePairingSessionState()
    @State private var expiry: Date?

    private func clearSession() {
        session.cancel()
        expiry = nil
        sampleCode = ""
        checked = false
        resetConsent()
    }

    private func startSampleSession() {
        let now = Date()
        let end = now.addingTimeInterval(900)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let id = session.start()
        let receipt = PrivatePairingClient.SessionReceipt(
            token: "hbp_" + fixture, scope: "pairing-only", expiresAt: formatter.string(from: end))
        session.complete(id, receipt: receipt, now: now)
        expiry = session.phase == .active ? end : nil
    }
    @State private var checked = false
    @State private var consent = PrivateReadConsentDraft()
    @State private var consentError = false
    @Environment(\.scenePhase) private var scenePhase

    private func resetConsent() {
        consent = PrivateReadConsentDraft()
        consentError = false
    }

    private let fixture = String(repeating: "a", count: 43)

    var body: some View {
        NavigationStack {
            Form {
                Section("Synthetic example") {
                    Text("This screen is for local testing only. Do not enter a real invitation code. No server requests are made.")
                    Button("Generate sample code") {
                        clearSession()
                        sampleCode = fixture
                    }
                    Text(checked ? String(localized: "Sample code validated") : (sampleCode.isEmpty ? String(localized: "No sample code generated") : String(localized: "Sample code ready")))
                    Button("Validate sample code format") {
                        checked = PrivatePairingClient.validSecret(sampleCode)
                        if checked {
                            resetConsent()
                            startSampleSession()
                            sampleCode = ""
                            if session.phase != .active { clearSession() }
                        }
                    }
                    .disabled(sampleCode.isEmpty || checked)
                    if checked {
                        Label("Sample code format is valid", systemImage: "checkmark.circle")
                        Text("This does not mean that the device is paired.")
                    }
                }
                if checked, session.phase == .active, let expiry {
                    Section("Sample sharing permission") {
                        Text(expiry, style: .timer)
                        Button("Cancel sample session", role: .destructive) { clearSession() }
                        ForEach(PrivateReadMetric.allCases) { metric in
                            Toggle(metric.displayTitle, isOn: Binding(
                                get: { consent.metrics.contains(metric) },
                                set: { enabled in
                                    consent.setMetric(metric, enabled: enabled)
                                    consentError = false
                                }))
                        }
                        Picker("Lookback period", selection: Binding(
                            get: { consent.rangeDays },
                            set: { days in consent.setRangeDays(days); consentError = false })) {
                            ForEach(PrivateReadConsentDraft.dayOptions, id: \.self) { days in
                                Text("\(days) days").tag(days)
                            }
                        }
                        Picker("Permission duration", selection: Binding(
                            get: { consent.expiryDays },
                            set: { days in consent.setExpiryDays(days); consentError = false })) {
                            ForEach(PrivateReadConsentDraft.dayOptions, id: \.self) { days in
                                Text("\(days) days").tag(days)
                            }
                        }
                        Text("Read-only summary access. The date range is fixed in UTC at confirmation and does not renew automatically.")
                        Toggle("I approve the sample sharing scope", isOn: Binding(
                            get: { consent.accepted },
                            set: { value in consent.setAccepted(value); consentError = false }))
                            .disabled(!consent.hasValidScope || consent.confirmedRequest != nil)
                        Button("Complete sample approval") {
                            let now = Date()
                            guard session.usableToken(now: now) != nil else { clearSession(); return }
                            do {
                                try consent.confirm(now: now)
                                consentError = false
                            } catch {
                                consentError = true
                            }
                        }
                        .disabled(!consent.canConfirm)
                        if let request = consent.confirmedRequest {
                            Text("Local preview completed. No real permission was created.")
                            LabeledContent("Start (UTC)", value: request.from)
                            LabeledContent("End (UTC)", value: request.to)
                            LabeledContent("Permission expires (UTC)", value: request.expiresAt)
                        }
                        if consentError {
                            Text("Sample permission could not be validated.").foregroundStyle(HBDesign.secondaryText)
                        }
                        Button("Reset sample permission", role: .destructive) { resetConsent() }
                    }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active {
                    clearSession()
                }
            }
            .task(id: expiry) {
                guard let expiry else { return }
                do { try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow))) }
                catch { return }
                guard !Task.isCancelled, self.expiry == expiry else { return }
                _ = session.usableToken()
                clearSession()
            }
            .onDisappear { clearSession() }
            .navigationTitle("Pairing preview")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }
}
