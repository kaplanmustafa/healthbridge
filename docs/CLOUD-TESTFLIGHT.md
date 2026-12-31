# Mac olmadan iPhone'a dağıtım

Depo: https://github.com/kaplanmustafa/healthbridge

GitHub Actions'taki `iOS CI` workflow'u standart macOS runner ile simulator derleme ve test yapar. TestFlight yükleme workflow'u ayrı olarak yalnızca manuel ve ana dalda çalışır. Apple tarafındaki yükleme sonrası dahili grup dağıtımı otomatiktir. App Store incelemesine göndermez; yalnızca internal TestFlight yüklemesi yapar.

## Mevcut durum

- Son doğrulanan sürüm 1.6 (build 13), 29 Aralık 2026. [Internal yükleme](https://github.com/kaplanmustafa/healthbridge/actions/runs/52533028546), kaynak commit için [iOS CI](https://github.com/kaplanmustafa/healthbridge/actions/runs/52503820858) ve [Backend CI](https://github.com/kaplanmustafa/healthbridge/actions/runs/52503820817) başarılı. App Store Connect aynı build için Testing ve kayıtlı iPhone'da Installed durumunu gösterdi; işlevsel HealthKit/OAuth cihaz QA'sı ayrı doğrulanmalıdır.
- [Internal TestFlight workflow](https://github.com/kaplanmustafa/healthbridge/actions/workflows/testflight.yml) oluşturuldu.
- [GitHub testflight environment](https://github.com/kaplanmustafa/healthbridge/settings/environments/28682416531/edit) oluşturuldu; yalnızca main dalına açık.
- App ID, uygulama kaydı ve dahili yükleme hattı hazır. 29 Aralık 2026'da `HealthBridge Internal Auto` grubu oluşturuldu ve sadece mevcut test hesabı eklendi. App Store Connect grup ayarları `Automatic for Xcode Builds` olarak doğrulandı; eski manuel grup korundu. Diğer uygulamalara veya harici test gruplarına değişiklik yapılmadı.

## Apple tarafı (ilk kurulum / hesap sahibi)

1. https://developer.apple.com/account/resources/identifiers/list adresinden iOS App ID oluştur:
   - Description: HealthBridge
   - Explicit Bundle ID: `com.kaplanmustafa.healthbridge`
   - Capability: HealthKit (klinik kayıtlar veya arka plan teslimi gerekmez).
2. Apple Developer hesabındaki Team ID'yi not et.
3. https://appstoreconnect.apple.com/apps adresinden iOS app record oluştur. Name: HealthBridge (kullanılabilirliğe bağlı), Bundle ID: üstteki App ID; SKU: healthbridge-ios; Primary Language: Turkish; erişimi yalnızca gerekli kişilere ver.
4. App Store Connect > Users and Access > Integrations > App Store Connect API'de **yetkili hesap sahibi** olarak bu CI için özel API anahtarı oluştur. Takım anahtarları tüm uygulamaları kapsar; kullanılan rolün cloud signing/yükleme için yeterli olmasının yanı sıra en dar yetkiye sahip olduğundan emin ol. Anahtarın yalnızca bir kez indirilebilen .p8 dosyasını güvenli yerde sakla.
5. GitHub > HealthBridge > Settings > Environments > testflight altında dört secret tanımla:
   - APPLE_TEAM_ID
   - ASC_KEY_ID
   - ASC_ISSUER_ID
   - ASC_KEY_P8 (dosyanın PEM içeriği, baş/son satırlar dahil)
   Bu değerleri commit, issue, PR, log veya sohbet içinde paylaşma. Environment deployment branch kuralı zaten sadece main olarak ayarlanmıştır; dağıtımdan önce doğrula.
6. GitHub Actions > Internal TestFlight > Run workflow > main. Workflow, Xcode'un API anahtarıyla otomatik provisioning/dağıtım imzalamasını kullanır; Apple hesabındaki izinler ve sertifika kapasitesi buna izin vermelidir.
7. Yükleme işlendikten sonra App Store Connect > TestFlight > Internal Testing. İlk kurulumda internal grup oluştururken `Enable automatic distribution` seçeneğini işaretle ve yalnızca yetkilendirilmiş test hesabını ekle. Apple bu seçeneğin sonradan değiştirilemeyeceğini belirtir; manuel grubu silmeden otomatik bir grup oluşturmak yeterlidir. GitHub'dan Xcode ile yüklenen uygun build'ler işlendiğinde otomatik dağıtılır; Xcode Cloud için Apple'ın manuel ekleme kuralı geçerlidir. Gerekirse export compliance sorularını yanıtla. TestFlight üzerinden iPhone'a yükle.

## Güvenlik

- Workflow sadece owner tarafından main üzerinde manuel tetiklenebilir. PR/fork üzerinde imzalama çalışmaz.
- Public repo içinde gerçek sağlık kaydı, API anahtarı, .p8, .p12 veya provisioning profile tutulmaz.
- Runner'daki geçici imzalama dosyaları işlem bitince silinir ve public artifact olarak yayımlanmaz.
- TestFlight yüklemesi App Store yayını değildir; bu workflow'da internal-only export seçeneği doğrulanmadan upload yapılmaz.
- Build başarısı, HealthKit gerçek cihaz davranışını kanıtlamaz. Uygulama açılınca cihaz QA kontrol listesini uygula.
- Apple hesabında yetki/sertifika hatası çıkarsa Apple Developer rolü ve cloud signing izinlerini kontrol et. Hiçbir mevcut sertifika veya API anahtarını otomatik olarak iptal etme.

Resmi referanslar:
- https://developer.apple.com/help/account/identifiers/register-an-app-id/
- https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-api/
- https://developer.apple.com/videos/play/wwdc2021/10204/
- https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers/

## 1.4 dahili sürüm adayı — sentetik cihaz provası

- TestFlight yüklemesinden önce main commit'inin backend/iOS CI ve güvenlik incelemesi tamamlanmalıdır. Manuel workflow'da `expected_commit` alanına doğrulanmış 40 karakterli main SHA değerini gir; workflow checkout SHA ile eşleşmiyorsa imzalamayı reddeder. Ek olarak, imzalama öncesi GitHub Actions üzerinden aynı SHA/main için başarılı iOS CI ve Backend CI push veya manuel çalıştırması doğrulanır; PR/fork sonuçları kabul edilmez. Backend CI her main commit'inde (iOS veya dokümantasyon değişikliği dahil) otomatik tetiklenir. Beklenen exact-main çalışma yoksa mevcut Backend CI workflow'unu main üzerinde manuel çalıştır ve başarılı sonucu bekle; eksik veya atlanmış CI sonucu kabul edilmez. Mevcut owner/main/environment kapıları korunur.
- iOS PR CI yalnızca değişikliklerin tamamı `backend/test/**`, `docs/` altındaki Markdown veya kök `README.md` dosyasındaysa otomatik tetiklenmez. Swift/Xcode, yerelleştirme, ortak JSON fixture/şema, workflow ve karma PR'lar normalde test edilir. Bu sınırlama yalnız PR planlaması içindir; main push ve manuel iOS CI filtrelenmez. Atlanan PR işi başarılı sayılmaz; TestFlight için exact-main iOS ve backend CI gereksinimi aynen kalır. İleride iOS CI'ı zorunlu bir PR check'i olarak tanımlamadan önce, atlanan işler Pending kalabileceğinden ilgili branch koruma ve workflow planlamasını birlikte gözden geçir.
- Release arşivinde yalnızca mevcut dahili TestFlight workflow'u `HEALTHBRIDGE_INTERNAL_TESTFLIGHT` derleme koşulunu kullanır. Normal Release'te sentetik prova görünmez. iOS CI, imzasız Release konfigürasyonunu da bu koşulla derler.
- Dahili 1.4 sürümünü kurduktan sonra Bağlantı ekranında “ChatGPT bağlantısı • Sentetik test” bölümünden örnek davet oluştur, tüket, örnek kimlik doğrulamasını simüle et, kapsamı seç, onayla, izni kaldır ve arka plana geçip dönerek sıfırlamayı kontrol et. Gerçek davet, hesap veya Apple Sağlık verisi kullanma. Sonuç yalnızca yerel sentetik UI provasıdır; Secure Enclave, canlı OAuth ve gerçek izin/veri akışı için ayrı fiziksel ve güvenlik doğrulamaları gerekir. Yükleme başarıyla tamamlanmadan sürüm yayınlanmış sayılmaz.

## 1.5 dahili sürüm adayı — tarihsel not

1.5 adayında üç sekmeli arayüz, varsayılan koyu tema ve kalıcı tema seçimi, 10 dilde katalog, tüm 192 ölçüm için yerelleştirilmiş gösterim, özel bağlantı için yalnız sentetik prova ve simülatör gezinme testleri bulunur. Sürüm adayı hazırlığı yayın başarısı değildir. Build numarası mevcut workflow tarafından GitHub run number üzerinden atanır; App Store Connect'te benzersizlik ve işleme sonucu doğrulanmalıdır.

1.6 ve sonraki dahili sürümler için yükleme öncesi adayın tam commit'i üzerinde iOS ve backend CI, gerekli bağımsız güvenlik incelemesi, lokalizasyon ve fiziksel cihaz kontrol kapıları (docs/LOCALIZATION.md ve docs/PRIVATE-HEALTH-READ.md) geçilmelidir. Ardından güvenli merge, main CI doğrulaması ve yalnız mevcut Internal TestFlight iş akışı. Sentetik önizleme dışında gerçek sağlık verisi veya gerçek eşleştirme etkinleştirilmez. Ücretli kaynak ya da herkese açık App Store yayını yoktur. Yüklenmiş veya kullanılabilir saymak için App Store Connect kanıtı gerekir; cihaz kurulumu ayrı doğrulanır.

## Signing quota recovery candidate (31 Dec 2026)

- Internal TestFlight run 14 failed during archive, after both exact-main CI gates had passed: Apple refused to issue another Development certificate and no matching development profile was available. The existing signed internal build 13 is unaffected.
- The candidate separates local device archive creation from Apple distribution signing. The archive uses `CODE_SIGN_IDENTITY=-` and `AD_HOC_CODE_SIGNING_ALLOWED=YES` with no provisioning-update flag and no App Store Connect API credentials in the archive subprocess. It is **not** an installable or distributable App Store build. It must contain a locally valid signature, no embedded development provisioning profile, the exact bundle/build and a signed HealthKit entitlement, otherwise the release fails before export.
- The existing owner/main/exact CI/environment gates and `testFlightInternalTestingOnly=true` Xcode upload stay unchanged. Only the final `-exportArchive` step receives Apple credentials; it still requires Apple distribution signing/validation. No intermediate archive, signing material or IPA is published. No certificate/profile is revoked, and no credential is added.
- The existing iOS CI job additionally rehearses the same intermediate device archive without Apple credentials; existing simulator/Release checks remain. Passing that check is not proof of cloud export or physical HealthKit authorization. Validate the exact-main internal upload and App Store Connect processing before declaring the quota issue resolved. If export rejects the archive or requests another certificate, stop: do not revoke certificates, weaken entitlement checks, or retry blindly.
- References: https://developer.apple.com/help/account/certificates/cloud-managed-certificates/ and https://developer.apple.com/forums/thread/756119 (reported CI approach, not an Apple guarantee).
