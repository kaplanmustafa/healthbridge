#if DEBUG
import SwiftUI

/// UI rehearsal only: no network, management token, HealthKit read or persistent grant.
@MainActor
struct PrivateConsentPreview: View {
    @State private var stage = 0
    @State private var metrics: Set<PrivateReadMetric> = []
    @State private var rangeDays = 7
    @State private var expiryDays = 7
    @State private var accepted = false
    @State private var deadline: Date?
    @State private var result: String?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("ChatGPT bağlantısı • Geliştirme testi", systemImage: "lock.shield")
                .font(.headline)
            Text("Sadece yerel arayüz provasıdır. Hesap bağlanmaz, sağlık verisi okunmaz veya gönderilmez.")
                .font(.caption).foregroundStyle(.secondary)
            if stage == 0 {
                Button("Örnek eşleştirmeyi başlat") {
                    reset()
                    deadline = Date().addingTimeInterval(600)
                    stage = 1
                }.buttonStyle(.bordered)
            } else if stage == 1 {
                Text("Örnek kimlik: ChatGPT test hesabı").font(.subheadline)
                Text("Gerçek OAuth doğrulaması henüz bu ekrana bağlı değil.").font(.caption)
                Button("Örnek kimlik doğrulamasını simüle et") {
                    guard let deadline, deadline > Date() else { reset(); return }
                    stage = 2
                }.buttonStyle(.bordered)
            } else if stage == 2 {
                Text("Paylaşılmasına izin verilecek türler").font(.subheadline.bold())
                ForEach(PrivateReadMetric.allCases) { metric in
                    Toggle(metric.title, isOn: Binding(
                        get: { metrics.contains(metric) },
                        set: { value in
                            if value { metrics.insert(metric) } else { metrics.remove(metric) }
                            accepted = false
                        }
                    ))
                }
                Picker("Veri aralığı", selection: $rangeDays) {
                    ForEach([1, 7, 14, 30], id: \.self) { days in Text("Son \(days) gün").tag(days) }
                }
                Picker("İzin süresi", selection: $expiryDays) {
                    ForEach([1, 7, 14, 30], id: \.self) { days in Text("\(days) gün").tag(days) }
                }
                Text("Veri aralığı onay anında sabitlenir. Süre bitince yeni onay gerekir.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Yalnızca seçili türler ve süre için örnek okuma iznini onaylıyorum.", isOn: $accepted)
                Button("Örnek izni onayla") {
                    guard let deadline, deadline > Date() else { reset(); return }
                    let now = Date()
                    do {
                        _ = try PrivateReadConsentRequest(metrics: metrics,
                            from: now.addingTimeInterval(-Double(rangeDays) * 86400), to: now,
                            expiresAt: now.addingTimeInterval(Double(expiryDays) * 86400),
                            accepted: accepted, now: now)
                        stage = 3
                        accepted = false
                        result = "Yerel onay doğrulandı. Sunucuya izin gönderilmedi."
                    } catch {
                        accepted = false
                        result = "Örnek izin doğrulanamadı."
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!accepted || metrics.isEmpty)
                .onChange(of: rangeDays) { _, _ in accepted = false }
                .onChange(of: expiryDays) { _, _ in accepted = false }
            }
            if let result {
                Text(result).font(.caption).foregroundStyle(.secondary)
            }
            if stage != 0 {
                Button(stage == 3 ? "Örnek izni kaldır" : "İptal et", role: .destructive) { reset() }
                    .buttonStyle(.bordered)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        .onChange(of: scenePhase) { _, phase in if phase != .active { reset() } }
        .onDisappear { reset() }
    }

    private func reset() {
        stage = 0
        metrics = []
        rangeDays = 7
        expiryDays = 7
        accepted = false
        deadline = nil
        result = nil
    }
}
#endif
