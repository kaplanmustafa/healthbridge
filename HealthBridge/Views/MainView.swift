import SwiftUI
import UIKit

private enum HBDesign {
    static let brand = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.20, green: 0.83, blue: 0.60, alpha: 1)
            : UIColor(red: 0.02, green: 0.40, blue: 0.29, alpha: 1)
    })
    static let spacing: CGFloat = 16
    static let cardRadius: CGFloat = 20
}
private let brand = HBDesign.brand

@MainActor
struct MainView: View {
    @ObservedObject var model: ExportViewModel
    @State private var tab: Tab = .export
    @Environment(\.scenePhase) private var scenePhase

    enum Tab { case export, integration, settings }

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack {
                HomeScreen(model: model, openIntegration: { tab = .integration })
                    .navigationTitle("HealthBridge")
                    .navigationBarTitleDisplayMode(.inline)
            }
            .tabItem { Label("Home", systemImage: "house") }
            .tag(Tab.export)

            NavigationStack {
                IntegrationScreen(model: model, openExport: { tab = .export })
                    .navigationTitle("Connections")
                    .navigationBarTitleDisplayMode(.inline)
            }
            .tabItem { Label("Connections", systemImage: "link") }
            .tag(Tab.integration)

            NavigationStack {
                PrivacyScreen(model: model)
                    .navigationTitle("Settings")
                    .navigationBarTitleDisplayMode(.inline)
            }
            .tabItem { Label("Settings", systemImage: "gearshape") }
            .tag(Tab.settings)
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
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                        .fixedSize(horizontal: false, vertical: true)
                    Label("ChatGPT access is not available yet", systemImage: "lock.shield")
                        .font(.subheadline)
                    Text("You’ll be able to manage sharing permissions when the secure connection is ready.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button(action: openIntegration) {
                        Label("Manage connections", systemImage: "link")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .cardStyle()
                AutomaticSyncPanel(model: model, sync: model.autoSync)
                VStack(alignment: .leading, spacing: 12) {
                    sectionTitle("Health data", icon: "heart")
                    NavigationLink {
                        ExportScreen(model: model, openIntegration: openIntegration)
                            .navigationTitle("Manual export")
                    } label: {
                        Label("Select and export data", systemImage: "square.and.arrow.up")
                    }
                    Divider()
                    NavigationLink {
                        SummaryScreen(model: model.summary)
                            .navigationTitle("Health summary")
                    } label: {
                        Label("View health summary", systemImage: "chart.bar.xaxis")
                    }
                }
                .cardStyle()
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
        .background(Color(.systemGroupedBackground))
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "heart.text.square.fill")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                Label("On-device processing", systemImage: "lock.shield")
                    .font(.caption.weight(.semibold))
                    .padding(8)
                    .background(.white.opacity(0.15), in: Capsule())
            }
            Text("Your health data, under your control.")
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
                .font(.caption).foregroundStyle(.secondary)
        }
        .cardStyle()
        .disabled(model.busy)
    }

    private var metrics: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("Data types", icon: "heart.text.clipboard")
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
            ForEach(MetricGroup.allCases) { group in
                MetricGroupView(group: group, model: model)
                if group != MetricGroup.allCases.last { Divider() }
            }
            Text("Read permission is requested only for selected types supported by your iOS version. Huawei and Xiaomi records are included. Select sensitive types, such as GPS routes and symptoms, only if you want to share them.")
                .font(.caption).foregroundStyle(.secondary)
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
            .disabled(model.busy || model.selected.isEmpty)
            if model.busy && model.export == nil {
                ProgressView(value: model.progress)
                Text("Reading Apple Health records…").font(.caption).foregroundStyle(.secondary)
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
                        .foregroundStyle(.secondary)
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
                    Text(metric.displayTitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("These are raw records; overlapping measurements from different sources are retained. Zero records may mean that there are no measurements or read permission was not granted.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Picker("File format", selection: $model.format) {
                ForEach(ExportFormat.allCases) { format in Text(format.rawValue).tag(format) }
            }
            .pickerStyle(.segmented)
            .disabled(model.busy)
            Text(model.format.detail).font(.caption).foregroundStyle(.secondary)
            if model.format == .csv, export.records.contains(where: { $0.details?.points != nil }) {
                Text("JSON is recommended for ECG, routes and other series data. Some spreadsheet apps may truncate long cells.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Button { model.makeShareFile() } label: {
                Label("Share file", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity).padding(.vertical, 5)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!model.ready)

            Button(action: openIntegration) {
                Label("Transfer via API", systemImage: "arrow.up.right")
                    .frame(maxWidth: .infinity).padding(.vertical, 5)
            }
            .buttonStyle(.bordered)
            .disabled(!model.ready)

            Text("Share only with health services you trust and whose processing of your data you accept. The generated file contains sensitive personal information.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .cardStyle()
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
                    Text(verbatim: "\(count.formatted())/\(metrics.count.formatted())").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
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
                    Toggle(isOn: Binding(
                        get: { model.selected.contains(metric) },
                        set: { value in
                            if value { model.selected.insert(metric) }
                            else { model.selected.remove(metric) }
                        }
                    )) { Text(metric.displayTitle).font(.subheadline) }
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
                    Text("AI connections").font(.title2.bold())
                    Text("The secure ChatGPT connection is not ready yet. Existing manual transfer options are available in advanced settings.")
                        .font(.subheadline).foregroundStyle(.secondary)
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
                        .font(.caption).foregroundStyle(.secondary)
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
                                    .foregroundStyle(.secondary)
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
                        .disabled(!model.ready || !model.consent || (try? EndpointValidator.healthUploadURL(from: model.endpoint)) == nil)
                        if model.busy { ProgressView() }
                    } else {
                        Text("No data is ready to transfer. Open Select and export data from Home first.")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Button("Return to Home", action: openExport)
                            .buttonStyle(.bordered)
                    }
                    if let status = model.apiStatus {
                        Label(status, systemImage: "checkmark.circle.fill")
                            .font(.subheadline).foregroundStyle(.green)
                    }
                    Text("Manual transfer occurs only when you press this button. A successful HTTP response alone does not guarantee that the destination processed the data correctly.")
                        .font(.caption).foregroundStyle(.secondary)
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
    @AppStorage("healthbridge.appearance") private var appearance = "dark"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: "lock.shield.fill").font(.system(size: 38)).foregroundStyle(brand)
                    Text("Gizlilik önce gelir.").font(.title2.bold())
                    Text("HealthBridge Apple Sağlık'taki verileri değiştirmez, reklam veya analiz amaçlı kullanmaz; hesabı, takipçiyi ya da kendi sunucusunu gerektirmez.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .cardStyle()

                VStack(alignment: .leading, spacing: 12) {
                    sectionTitle("ChatGPT bağlantısı", icon: "link")
                    Label("Henüz kullanıma açık değil", systemImage: "lock")
                        .font(.subheadline.weight(.semibold))
                    Text("Güvenli cihaz eşleştirmesi ve özel sunucu doğrulaması tamamlanmadan bağlantı kurulamaz.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Text("Planlanan salt okunur erişim: adım, kilo ve uyku özetleri. İzin en fazla 30 gün geçerli olacak ve iptal edilebilecek.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Davet kodlarını veya erişim anahtarlarını sohbet üzerinden paylaşma.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Örnek eşleştirme ekranı") { showPairingDemo = true }
                        .buttonStyle(.bordered)
                        .sheet(isPresented: $showPairingDemo) {
                            PairingDemoScreen()
                        }
                }
                .cardStyle()

                VStack(alignment: .leading, spacing: 12) {
                    sectionTitle("Appearance", icon: "moon")
                    Picker("Theme", selection: $appearance) {
                        Text("Dark").tag("dark")
                        Text("Light").tag("light")
                        Text("System").tag("system")
                    }
                    .pickerStyle(.menu)
                }
                .cardStyle()

                VStack(alignment: .leading, spacing: 12) {
                    sectionTitle("Veri ve izin yönetimi", icon: "checkmark.shield")
                    Text("Okuma izinleri Apple Sağlık > profil > Uygulamalar bölümünden değiştirilebilir. HealthKit, reddedilen okuma izinlerini uygulamaya açıklamaz.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button("Hazırlanan verileri ve özetleri bellekte temizle", role: .destructive) { model.invalidatePreview(); model.summary.clear() }
                        .disabled(model.busy)
                    Button("Geçici aktarım dosyalarını temizle", role: .destructive) { ExportService.clearTemporaryExports() }
                        .disabled(model.busy || model.sharedFile != nil)
                }
                .cardStyle()

                VStack(alignment: .leading, spacing: 12) {
                    sectionTitle("Gizlilik politikası", icon: "doc.text")
                    Text("Seçilen ölçümler RAM'de işlenir. Dışa aktarma sırasında geçici, cihaz kilidiyle korunan dosya oluşturulur. Dosyayı paylaştığında, API gönderimini onayladığında veya otomatik aktarımı ayrı olarak etkinleştirdiğinde seçilen alıcıya veri aktarılır. Hedef hizmetin saklama ve silme politikaları ayrıdır.")
                        .font(.subheadline)
                    Text("API aracında HTTPS ve standart sistem güven doğrulaması kullanılır; yönlendirmeler reddedilir. Bağlantı URL'si cihaz ayarlarında, anahtar Keychain'de saklanır. Otomatik aktarımın hedefi, anahtarı ve veri türleri cihazın Keychain alanında saklanır. İzin Bağlantı ekranından kaldırılabilir. Sağlık kayıtları iCloud'a veya uygulamaya ait bir veritabanına yazılmaz.")
                        .font(.subheadline)
                    Text(verbatim: "HealthBridge \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .cardStyle()
            }
            .padding(18)
            .frame(maxWidth: 650)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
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
                Section("Sentetik örnek") {
                    Text("Bu ekran yalnızca yerel test içindir. Gerçek davet kodu girme. Sunucuya istek gönderilmez.")
                    Button("Örnek kodu oluştur") {
                        clearSession()
                        sampleCode = fixture
                    }
                    Text(checked ? "Örnek kod doğrulandı" : (sampleCode.isEmpty ? "Örnek kod oluşturulmadı" : "Örnek kod hazır"))
                    Button("Örnek kod biçimini doğrula") {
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
                        Label("Örnek kod biçimi geçerli", systemImage: "checkmark.circle")
                        Text("Bu sonuç cihazın eşleştirildiği anlamına gelmez.")
                    }
                }
                if checked, session.phase == .active, let expiry {
                    Section("Örnek paylaşım izni") {
                        Text(expiry, style: .timer)
                        Button("Örnek oturumu iptal et", role: .destructive) { clearSession() }
                        ForEach(PrivateReadMetric.allCases) { metric in
                            Toggle(metric.title, isOn: Binding(
                                get: { consent.metrics.contains(metric) },
                                set: { enabled in
                                    consent.setMetric(metric, enabled: enabled)
                                    consentError = false
                                }))
                        }
                        Picker("Veri aralığı", selection: Binding(
                            get: { consent.rangeDays },
                            set: { days in consent.setRangeDays(days); consentError = false })) {
                            ForEach(PrivateReadConsentDraft.dayOptions, id: \.self) { days in
                                Text("Son \(days) gün").tag(days)
                            }
                        }
                        Picker("İzin süresi", selection: Binding(
                            get: { consent.expiryDays },
                            set: { days in consent.setExpiryDays(days); consentError = false })) {
                            ForEach(PrivateReadConsentDraft.dayOptions, id: \.self) { days in
                                Text("\(days) gün").tag(days)
                            }
                        }
                        Text("Salt okunur özet erişimi. Veri aralığı onay anında UTC olarak sabitlenir; otomatik yenilenmez.")
                        Toggle("Örnek paylaşım kapsamını onaylıyorum", isOn: Binding(
                            get: { consent.accepted },
                            set: { value in consent.setAccepted(value); consentError = false }))
                            .disabled(!consent.hasValidScope || consent.confirmedRequest != nil)
                        Button("Örnek onayı tamamla") {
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
                            Text("Yerel önizleme tamamlandı. Gerçek izin oluşturulmadı.")
                            LabeledContent("Başlangıç (UTC)", value: request.from)
                            LabeledContent("Bitiş (UTC)", value: request.to)
                            LabeledContent("İzin bitişi (UTC)", value: request.expiresAt)
                        }
                        if consentError {
                            Text("Örnek izin doğrulanamadı.").foregroundStyle(.secondary)
                        }
                        Button("Örnek izni sıfırla", role: .destructive) { resetConsent() }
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
            .navigationTitle("Eşleştirme önizlemesi")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Kapat") { dismiss() }
                }
            }
        }
    }
}
