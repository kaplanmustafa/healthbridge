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
            Label("ChatGPT bağlantısı • Sentetik test", systemImage: "lock.shield")
                .font(.headline)
            Text("Yerel sentetik prova. Hesap bağlanmaz, gerçek davet kodu kullanılmaz, sağlık verisi okunmaz veya gönderilmez.")
                .font(.caption).foregroundStyle(.secondary)
            switch flow.stage {
            case .idle, .expired:
                if flow.stage == .expired {
                    Text("Örnek oturumun süresi doldu. Yeni davet gerekli.")
                        .font(.caption).foregroundStyle(.orange)
                }
                Button("Örnek cihaz daveti oluştur") {
                    failed = false
                    flow.issue()
                }.buttonStyle(.bordered)
            case .invited:
                Text("Tek kullanımlık örnek davet hazır • 10 dakika geçerli.")
                    .font(.subheadline)
                Button("Örnek daveti kullan") { flow.redeem() }
                    .buttonStyle(.borderedProminent)
            case .enrolled:
                Label("Örnek cihaz oturumu hazır", systemImage: "iphone")
                    .font(.subheadline)
                Text("Oturum yalnızca eşleştirme için geçerli; sağlık verisi okuma veya yükleme yetkisi yok.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Örnek kimlik doğrulamasını simüle et") { flow.claim() }
                    .buttonStyle(.bordered)
            case .consenting:
                Text("Örnek kimlik: ChatGPT test hesabı").font(.subheadline)
                Text("Paylaşılmasına izin verilecek türler").font(.subheadline.bold())
                ForEach(PrivateReadMetric.allCases) { metric in
                    Toggle(metric.title, isOn: Binding(
                        get: { flow.draft.metrics.contains(metric) },
                        set: { flow.setMetric(metric, enabled: $0); failed = false }
                    ))
                }
                Picker("Veri aralığı", selection: Binding(
                    get: { flow.draft.rangeDays },
                    set: { flow.setRangeDays($0); failed = false }
                )) {
                    ForEach(PrivateReadConsentDraft.dayOptions, id: \.self) { days in
                        Text("Son \(days) gün").tag(days)
                    }
                }
                Picker("İzin süresi", selection: Binding(
                    get: { flow.draft.expiryDays },
                    set: { flow.setExpiryDays($0); failed = false }
                )) {
                    ForEach(PrivateReadConsentDraft.dayOptions, id: \.self) { days in
                        Text("\(days) gün").tag(days)
                    }
                }
                Text("Veri aralığı onay anında sabitlenir. Süre bitince yeni onay gerekir.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Yalnızca seçili türler ve süre için örnek okuma iznini onaylıyorum.",
                       isOn: Binding(get: { flow.draft.accepted },
                                     set: { flow.setAccepted($0); failed = false }))
                    .disabled(!flow.draft.hasValidScope)
                Button("Örnek izni onayla") {
                    do { try flow.approve(); failed = false }
                    catch { failed = true }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!flow.draft.canConfirm)
                if failed {
                    Text("Örnek izin doğrulanamadı. Seçimini ve onayını yenile.")
                        .font(.caption).foregroundStyle(.orange)
                }
            case .approved:
                Text("Yerel onay doğrulandı. Sunucuya izin gönderilmedi.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if flow.stage != .idle && flow.stage != .expired {
                Button(flow.stage == .approved ? "Örnek izni kaldır" : "İptal et",
                       role: .destructive) { reset() }
                    .buttonStyle(.bordered)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                catch { break }
                guard !Task.isCancelled else { break }
                flow.refresh()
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
