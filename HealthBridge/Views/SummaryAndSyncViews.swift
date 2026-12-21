import SwiftUI
import UIKit

@MainActor
struct SummaryScreen: View {
    @ObservedObject var model: SummaryViewModel
    @State private var shareDraft = LocalSummaryShareDraft()
    @State private var shareItem: LocalSummaryShareItem?
    @State private var shareFailed = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Sağlık verilerini özetle", systemImage: "chart.bar.xaxis")
                        .font(.title2.bold())
                        .foregroundStyle(.tint)
                    Text("Seçtiğin ölçümleri bugün, son 7 veya 30 gün için yalnızca bu cihazda hesapla. Özetler kendiliğinden başka bir hizmete gönderilmez.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Picker("Dönem", selection: $model.period) {
                        ForEach(SummaryPeriod.allCases) { period in
                            Text(period.title).tag(period)
                        }
                    }
                    .pickerStyle(.segmented)
                    DisclosureGroup("Ölçümler (\(model.selection.count))") {
                        ForEach(SummaryMetric.catalog) { definition in
                            Toggle(definition.metric.title, isOn: Binding(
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
                        Label(model.busy ? "Hesaplanıyor…" : "Özeti hesapla", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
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
                        Text("\(range.start.formatted(date: .abbreviated, time: .omitted)) – \(range.end.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(model.entries) { entry in
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.definition.title).font(.subheadline.weight(.medium))
                                    if entry.readFailed {
                                        Text("Okunamadı").font(.caption).foregroundStyle(.orange)
                                    } else if entry.value == nil {
                                        Text("Kayıt veya okuma izni olmayabilir").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if let value = entry.value {
                                    Text(display(value, unit: entry.unit))
                                        .font(.headline.monospacedDigit())
                                        .multilineTextAlignment(.trailing)
                                } else {
                                    Text("—").foregroundStyle(.secondary)
                                }
                            }
                            if entry.id != model.entries.last?.id { Divider() }
                        }
                        Text("Adım ve enerji gibi toplamlar HealthKit istatistiklerinden gelir; uyku, uyku olarak işaretlenmiş örtüşen sürelerin birleşimidir. Kaynak önceliği ve dönem sınırları nedeniyle Apple Sağlık ekranından farklı olabilir. Eksik ölçüm sıfır kabul edilmez.")
                            .font(.caption).foregroundStyle(.secondary)
                        sharePanel(range: range)
                        Button("Özeti temizle", role: .destructive) { model.clear() }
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
                Label("Yalnızca özeti paylaş", systemImage: "square.and.arrow.up")
                    .font(.headline)
                Text("Seçilen ölçümlerin hesaplanmış özeti, tarih aralığı ve okuma durumu paylaşılır. Ham kayıtlar veya cihaz bilgileri dahil edilmez. Alıcıyı iOS paylaşım ekranından sen seçersin. Bu işlem hassas kişisel veri içerebilir.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(available) { metric in
                    Toggle(metric.title, isOn: Binding(
                        get: { shareDraft.selected.contains(metric) },
                        set: { value in
                            shareDraft.setMetric(metric, enabled: value)
                            shareFailed = false
                        }
                    ))
                }
                Toggle("Seçtiğim özeti paylaşmak istiyorum.", isOn: Binding(
                    get: { shareDraft.canShare(resultID: model.resultID) },
                    set: { value in
                        shareDraft.setAccepted(value, resultID: model.resultID)
                        shareFailed = false
                    }))
                    .disabled(shareDraft.selected.isEmpty || model.resultID == nil)
                Button {
                    openShare(expectedRange: range)
                } label: {
                    Label("Paylaşım ekranını aç", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!shareDraft.canShare(resultID: model.resultID) || model.busy || shareItem != nil)
                Text("Her paylaşım denemesi için yeniden seçim ve onay gerekir.")
                    .font(.caption).foregroundStyle(.secondary)
                if shareFailed {
                    Text("Özet paylaşıma hazırlanamadı. Seçimini ve onayını yenile.")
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

    private func display(_ value: Double, unit: String) -> String {
        let formatted = value.formatted(.number.precision(.fractionLength(0...2)))
        return unit == "count" ? formatted : "\(formatted) \(unit)"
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
            Text("Son 48 saatin kayıtları, yalnızca onayladığın HTTPS sağlık hizmetine tekrar gönderilir. Alıcı UUID ile tekrarlanan kayıtları tekilleştirmelidir. Daha eski kayıtları manuel aktar; silinen kayıtlar otomatik yansıtılmaz.")
                .font(.caption).foregroundStyle(.secondary)

            if sync.enabled {
                if sync.hasValidLocalProfile {
                    Label("Local automatic transfer enabled", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green).font(.subheadline.weight(.semibold))
                } else {
                    Label("Saved setting; local configuration not yet validated.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).font(.subheadline.weight(.semibold))
                }
                if sync.hasValidLocalProfile, let profile = sync.profile {
                    Text("Hedef: \(profile.endpoint)").font(.caption).textSelection(.enabled)
                    DisclosureGroup("Onaylı veri türleri (\(profile.metrics.count))") {
                        ForEach(HealthMetric.allCases.filter { profile.metrics.contains($0) }) { metric in
                            Text(metric.title).font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                if let last = sync.lastAttempt {
                    Text("Son deneme: \(last.formatted(date: .abbreviated, time: .shortened))").font(.caption)
                }
                if let success = sync.lastSuccess {
                    Text("Son başarılı HTTP aktarımı: \(success.formatted(date: .abbreviated, time: .shortened))").font(.caption)
                }
                if let warning = sync.scheduleWarning {
                    Label(warning, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
                Button {
                    Task { await sync.runIfDue(force: true) }
                } label: {
                    Label(sync.running ? "Transferring…" : "Sync now", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(sync.running || model.busy)
                if sync.running { ProgressView() }
                Button("Stop automatic transfer", role: .destructive) {
                    accepted = false
                    model.stopAutomaticSync()
                }
                .buttonStyle(.bordered)
                Text("Durdurmak gelecekteki gönderimleri iptal eder; başlamış bir HTTP isteği karşı tarafa ulaşmış olabilir.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Off").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                if let endpoint = try? EndpointValidator.url(from: model.endpoint) {
                    Text("Hedef: \(endpoint.absoluteString)").font(.caption).textSelection(.enabled)
                } else {
                    Text("Enter a valid HTTPS address first.").font(.caption)
                }
                Text("Otomatik aktarım için Bearer anahtarı zorunludur. Aktarım sekmesindeki seçili türler bu izne sabitlenir.")
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("Gönderilecek veri türleri (\(model.selected.count))") {
                    ForEach(HealthMetric.available.filter { model.selected.contains($0) }) { metric in
                        Text(metric.title).font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Toggle("Bu hedefin sağlık/fitness hizmeti olduğunu ve listelenen verilerin düzenli olarak gönderilmesini onaylıyorum.", isOn: $accepted)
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
                .disabled(!accepted || model.busy || sync.running || model.selected.isEmpty ||
                          model.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          (try? EndpointValidator.healthUploadURL(from: model.endpoint)) == nil)
            }
            if let status = sync.status {
                Text(status.message).font(.caption).foregroundStyle(.secondary)
            }
            Text("Yaklaşık 6 saatte bir, hatadan sonra yaklaşık 1 saatte yeniden denenir. iOS arka plan zamanlamasını belirler; cihaz kilitli veya uygulama zorla kapatılmışsa gecikebilir. Hedef veya anahtar değişirse otomatik izin kapanır.")
                .font(.caption).foregroundStyle(.secondary)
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
    @State private var token = ""
    @State private var accepted = false
    @State private var running = false
    @State private var result: String?
    @State private var succeeded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("HealthBridge bulut önizleme", systemImage: "cloud")
                    .font(.headline)
                Spacer()
                Text("TEST").font(.caption2.bold())
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
            }
            Text("Ücretsiz test API'si ve Neon veritabanı. Sağlık uygulamandaki kayıtlar okunmaz veya gönderilmez.")
                .font(.subheadline).foregroundStyle(.secondary)
            Text(CloudPreviewClient.origin)
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            Button {
                running = true
                result = nil
                Task {
                    defer { running = false }
                    do {
                        try await CloudPreviewClient().check()
                        succeeded = true
                        result = "API ve veritabanı erişilebilir • Yalnızca sentetik önizleme"
                    } catch {
                        succeeded = false
                        result = "Bağlantı doğrulanamadı. Ücretsiz sunucu uyku modunda olabilir; biraz sonra tekrar dene."
                    }
                }
            } label: {
                Label("Bulut bağlantısını test et", systemImage: "checkmark.shield")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(running)
            DisclosureGroup("Yetkili örnek veri gönderimi") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Yalnızca uygulamaya gömülü 3 yapay kayıt (adım, yağ oranı ve uyku) gönderilir. Bu alan yönetici anahtarı için değildir; süreli upload anahtarı kullan. Anahtar kaydedilmez.")
                        .font(.caption).foregroundStyle(.secondary)
                    SecureField("Sentetik test upload anahtarı", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                    Toggle("Bu 3 yapay kaydın test sunucusuna gönderilmesini onaylıyorum.", isOn: $accepted)
                        .font(.subheadline)
                    Button {
                        let credential = token
                        let consent = accepted
                        token = ""
                        accepted = false
                        running = true
                        result = nil
                        Task {
                            defer { running = false }
                            do {
                                let count = try await CloudPreviewClient().sendSynthetic(token: credential, consent: consent)
                                succeeded = true
                                result = "Sentetik aktarım başarılı • \(count) yapay kayıt kabul edildi"
                            } catch {
                                succeeded = false
                                if case HealthBridgeError.httpError(let code) = error {
                                    result = "Test tamamlanamadı • HTTP \(code). Anahtarın upload yetkisini ve süresini kontrol et."
                                } else {
                                    result = "Test tamamlanamadı. Bağlantıyı ve test anahtarını kontrol et."
                                }
                            }
                        }
                    } label: {
                        Label("Yapay kayıtları gönder", systemImage: "paperplane")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(running || !accepted || token.isEmpty)
                }
                .disabled(running)
                .padding(.top, 8)
            }
            if running { ProgressView("Sunucu yanıtı bekleniyor…").font(.caption) }
            if let result {
                Label(result, systemImage: succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(succeeded ? Color.green : Color.orange)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        .onChange(of: token) { _, _ in accepted = false }
        .onDisappear { token = ""; accepted = false }
    }
}
