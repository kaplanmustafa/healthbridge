# HealthBridge — iOS Apple Sağlık aktarım uygulaması

HealthBridge, Apple HealthKit'ten kullanıcının seçtiği sağlık kayıtlarını yalnızca okur; CSV veya JSON dosyası olarak paylaşmaya ya da uyumlu HTTPS sağlık API'sine kullanıcı onayıyla göndermeye yarayan **iOS 17+** SwiftUI projesidir. "HealthBridge" şimdilik çalışma adıdır.

## Kullanılabilir sürüm ve bağlantı durumu

- Son doğrulanan dahili TestFlight yüklemesi: **1.6 (13)**, 29 Aralık 2026 ([yükleme kaydı](https://github.com/kaplanmustafa/healthbridge/actions/runs/52533028546)). App Store Connect'te aynı gün işlenmiş, dahili test grubuna dağıtılmış ve bir kayıtlı iPhone'da kurulmuş olarak doğrulandı. Kurulum kanıtı, gerçek HealthKit/OAuth işlevlerinin fiziksel QA sonucu değildir. Yüklenen kaynak commit `6460941dc99b3ebd7f77cdfdb29d4083598e6c82` için [iOS CI](https://github.com/kaplanmustafa/healthbridge/actions/runs/52503820858) ve [Backend CI](https://github.com/kaplanmustafa/healthbridge/actions/runs/52503820817) başarılıdır.
- Yeni dahili Xcode yüklemeleri mevcut yetkili test hesabına otomatik dağıtılacak şekilde ayarlanmıştır. Yükleme workflow'u ve imzalama/CI kapıları değişmemiştir.
- Ana sayfadan yerel sağlık özeti ve manuel CSV/JSON aktarımı kullanılabilir. Bağlantılar sekmesinde kullanıcı tarafından onaylanan genel HTTPS API aktarımı ve ayrı sentetik bulut önizlemesi bulunur.
- ChatGPT önizlemesi yalnızca yapay örnek döndürür; kişisel Apple Sağlık verilerine otomatik erişim henüz etkin değildir. Bu iki akış aynı değildir. Ayrıntılar: [sentetik önizleme](docs/CHATGPT-PLUGIN.md), [özel gerçek veri koşulları](docs/PRIVATE-HEALTH-READ.md).

## Özellikler

- 192 veri türüne kadar (iOS sürümüne bağlı): aktivite, kalp/solunum, uyku, vücut, beslenme, hareketlilik, işitme, testler, çevre, ruh hali, kişisel bakım, üreme sağlığı ve belirtiler.
- Seçilebilir tarih aralığı ve veri kategorileri; 7/30/90 günlük kısayollar. Ana daldaki sonraki sürüm için metrik arama, seçili ölçümleri değiştirmeden 10 dilde filtreleme sunar; bu iyileştirme 1.6 (13) yüklemesinden sonradır.
- Apple Sağlık'taki kaynak adı ve kaynak bundle ID'si, benzersiz kayıt UUID'si, başlangıç/bitiş zamanı.
- Okuma izinlerini sadece seçilen türler için isteme; Sağlık verisini değiştirmeme.
- Kayıt sayısı ve seçilen her ölçüm için önizleme.
- UTF-8 CSV ve sürümlenmiş JSON aktarımı; iOS paylaşım sayfası.
- HTTPS POST, isteğe bağlı Bearer anahtarı, açık kullanıcı onayı. Anahtar değişen hedefe otomatik taşınmaz. Yönlendirmeler ve HTTP reddedilir.
- **1.2:** İsteğe bağlı otomatik API aktarımı (zorunlu Bearer anahtarı, sabit hedef ve tür kapsamı, son 48 saatin yeniden gönderimi, son deneme/başarı durumu, arka plan ve uygulama açılışında en iyi gayretle).
- **1.3:** Ayrı bulut önizleme testi, sadece sabit sentetik örnek gönderimi ve bilinen önizleme hostuna gerçek kayıt aktarım engeli. [ChatGPT MCP önizlemesi](docs/CHATGPT-PLUGIN.md).
- **1.2:** Cihaz üzerinde bugün/7/30 günlük sağlık özeti (10 seçilebilir metrik; HealthKit istatistikleri, uyku aralıklarının birleşimi, eksik kayıtların sıfır sayılmaması).
- Yerel RAM işleme, geçici dosya koruması, kaynak adlarındaki CSV formül enjeksiyonu önlemi, takip/analitik/reklam olmaması.
- Üç ana sekmeli SwiftUI arayüzü: **Ana sayfa**, **Bağlantılar**, **Ayarlar**. Varsayılan koyu tema; açık ve sistem seçenekleri.
- 10 dil: Türkçe, İngilizce, Almanca, Fransızca, İspanyolca, İtalyanca, Brezilya Portekizcesi, Arapça (sağdan sola), Japonca ve Basitleştirilmiş Çince. Desteklenmeyen dillerde İngilizceye dönülür.
- Harici paket bağımlılığı yok. Apple SwiftUI, HealthKit, Foundation, Security ve UIKit kullanılır.

## 1. Xcode ile gerçek iPhone'a kurulum

1. ZIP dosyasını aç ve macOS'ta `HealthBridge.xcodeproj` dosyasını Xcode ile aç.
2. Xcode > Settings > Accounts bölümüne Apple Developer hesabını ekle.
3. Sol tarafta HealthBridge projesini, sonra **HealthBridge** uygulama target'ını seç.
4. **Signing & Capabilities** sekmesinde Automatically manage signing açık olsun. Team alanında kendi geliştirici takımını seç.
5. Bundle Identifier: `com.kaplanmustafa.healthbridge`. Kendi Developer takımında bu kimliği ve HealthKit capability'sini doğrula.
6. HealthKit capability ve `HealthBridge.entitlements` zaten projede var. Signing & Capabilities ekranında görünmesini ve seçilen App ID üzerinde etkinleşmesini doğrula.
7. iPhone'ı bağla, gerekiyorsa iPhone'da Developer Mode'u aç, Xcode hedef cihazı olarak iPhone'ı seç.
8. Cmd+R ile çalıştır. **Ana sayfa → Verileri seç ve aktar** yoluyla 7 günlük aralık ve istediğin türleri seç, **Verileri hazırla** düğmesine bas ve Apple Sağlık izin ekranında yalnızca paylaşmak istediğin türlere izin ver.
9. Önizlemeden CSV/JSON dosya paylaşımı veya API bağlantısına geç.

Not: SwiftUI ekranlarını simulator'da inceleyebilirsin ancak kendi gerçek sağlık geçmişini ve HealthKit izin davranışını fiziksel iPhone'da test etmen gerekir. Gerçek verilerin bu projeye eklenmemiştir.

## 2. Windows kullanıyorsan / bulutta derleme

Cloud kaynak kodu: https://github.com/kaplanmustafa/healthbridge. Depo sahibinin onayıyla public yapılandırılmıştır. Gerçek sağlık verisi veya Apple anahtarı commit etme. `.github/workflows/ios-ci.yml` macOS runner üzerinde imzasız iOS Simulator build, XCTest ve sentetik arayüz kontrollerini çalıştırır. Güncel durum: [iOS CI](https://github.com/kaplanmustafa/healthbridge/actions/workflows/ios-ci.yml). CI simulator testleri gerçek cihaz HealthKit testlerinin yerine geçmez.

iPhone'a uzaktan kurulum için ayrı bir imzalı build/Archive ve TestFlight dağıtımı gereklidir. [Mac olmadan TestFlight akışı](docs/CLOUD-TESTFLIGHT.md) hazırlanmıştır. Bir Apple Developer hesabın olduğu için kendi App ID, Team, dağıtım sertifikası ve provisioning profile ile ilerleyebilirsin. Internal TestFlight workflow ve yalnızca main dalına izin veren GitHub environment hazırlanmıştır. İmzalı yüklemenin güncel durumu için [Internal TestFlight çalıştırmaları](https://github.com/kaplanmustafa/healthbridge/actions/workflows/testflight.yml) bağlantısını kullan.

## 3. Kullanım

1. **Ana sayfa → Verileri seç ve aktar** yoluyla manuel aktarım ekranını aç, tarih ve metrikleri seç.
2. **Verileri hazırla** ile sistem izin isteğini ve HealthKit sorgularını başlat.
3. Sonuçta kayıt sayısını ve seçimleri doğrula.
4. Dosya aktarımında JSON veya CSV seç ve Paylaş'a bas. iOS, dosya biçimini kabul eden uygulamaları ve Dosyalar seçeneğini gösterebilir. Dosyanın kabul edilebilmesi, alıcının dosya içeriğini doğru olarak içe aktaracağı anlamına gelmez.
5. API aktarımında hedef sağlık/fitness hizmetinin HTTPS adresini ve gerekiyorsa Bearer anahtarını gir. Ayarları kaydetmek veri göndermez. Seçilen alıcıya sağlık verilerini göndermeyi açıkça onayla ve **Onayla ve gönder** düğmesine bas.

Apple, okuma izninin reddedildiğini uygulamaya bildirmez. Kayıt sayısı 0 ise veri bulunmuyor, izin verilmemiş ya da geçmiş veri erişimi kısıtlanmış olabilir. Uygulama bunu izin verilmiş/yok şeklinde kesin olarak sınıflandırmaz.

### Desteklenen türler (192'ye kadar)

Tam katalog: [HealthMetric.swift](HealthBridge/Models/HealthMetric.swift). iOS 18+ türleri (ör. ruh hali, efor skoru ve uykuda solunum kesintileri) ve iOS 26.2+ hipertansiyon bildirimi daha eski sürümlerde seçim listesine eklenmez. Huawei ve Xiaomi gibi kaynakların **Apple Sağlık'a yazdığı** kayıtlar alınabilir; kaynakların kendi kapalı veritabanları okunamaz.

Sayısal ve kategori kayıtlarının yanı sıra EKG voltaj zaman serileri, ham kalp atım zamanları, antrenman GPS rotaları, odyogram, ruh hali etiketleri ve antrenman toplamları dahildir. GPS konumu, EKG ve diğer hassas kayıtlar seçime ve sistem iznine tabidir; varsayılan önerilen seçim bunları içermez.

Klinik FHIR belgeleri, reçeteler, ilaç listeleri/doz olayları, aktivite halkası hedefleri ve tarih aralığına bağlı olmayan profil bilgileri bu sürümde aktarılmaz. Her Apple Sağlık ekranı için üçüncü taraf uygulamalara açık bir API bulunmayabilir.

### Veri doğruluğu

- İstenen tarihler cihazın yerel saat dilimindeki tam günlerdir. CSV ve JSON örnek zamanları UTC ISO 8601, milisaniye hassasiyetindedir.
- Kayıtlar HealthKit ham örnekleridir; günlük toplamlar hesaplanmaz. Farklı cihaz ve uygulamaların birbiriyle örtüşen örnekleri ayrı korunur. Özellikle adım ve enerji değerlerini doğrudan toplamak Apple Sağlık'ın birleştirilmiş değerlerinden farklı sonuç verebilir.
- Bir aralıkla örtüşen kayıtlar başlangıç/bitişleri kırpılmadan aktarılır; günlük toplama hedef uygulamada yapılmalıdır.
- Yüzde değerleri 0–100 ölçeğine dönüştürülür. Kilo kg, mesafe km, nabız bpm, HRV ms gibi birimler her kayıtta belirtilir.
- Uyku ve antrenmanda kategori kodu, antrenmanda gerçek aktif süre alanı korunur. Antrenman rotası, ayrıntılı antrenman istatistiği ve tansiyon korelasyon grubu ilk sürümde yoktur.
- 100.000 kayıt veya 200.000 seri noktası sınırı aşıldığında işlem hata verir; daha küçük tarih aralıklarına böl. Sessiz kırpma yapılmaz.
- Aynı kayıt yeniden gönderilebilir; alıcı UUID üzerinden idempotent içe aktarım yapmalıdır.

## 4. API entegrasyonu

[API sözleşmesi](docs/API.md), [JSON Schema](docs/healthbridge-v2.schema.json) ve [örnek veri](docs/example-export.json) dosyalarına bak. Her hedefin API formatı farklıdır; kabul edilmeyen şemalarda bir dönüştürücü/adapter gerekir. OAuth gerektiren servisler için servis özelinde entegrasyon yazılmalıdır. Bu sürüm gerçek sağlık verileri için genel OAuth, canlı özel veri sunucusu veya hedefe özel ChatGPT erişimi sağlamaz. Ayrı bulut ve OAuth önizlemeleri yalnızca sentetik örnekler içindir.

### Otomatik aktarım (1.2)

**Bağlantılar** sekmesinden geçerli HTTPS hedefini ve Bearer anahtarını gir; **Ana sayfa → Verileri seç ve aktar** ekranından türleri seç. Otomatik aktarımı ayrı olarak açıkça onaylayıp etkinleştir. İlk deneme hemen yapılır. Onaylanan hedef, anahtar ve tür listesi cihazla sınırlı Keychain öğesinde saklanır. Manuel metrik seçimi otomatik kapsamı genişletmez; hedef veya anahtar değişirse izin kapanır. Bağlantı ekranından istediğin zaman durdurabilirsin.

Son 48 saat tekrar gönderilir; alıcı UUID ile idempotent işlemelidir. Başarılı denemeden 6 saat, başarısız denemeden 1 saat sonra yeni görev istenir; iOS çalışma zamanını garanti etmez. Uygulama açılışı ve Şimdi senkronize et düğmesi ek tetikleyicilerdir. Cihaz kilitli, arka plan yenileme kapalı veya uygulama zorla kapatılmışsa aktarım gecikebilir. Boş/okuma hatalı paket gönderilmez; bazı izin reddi durumları HealthKit tarafından boş kayıt olarak gösterilir. 48 saatten eski boşlukları manuel aktar. HealthKit'ten silinen kayıtlar hedefte otomatik silinmez. HTTP 2xx, sunucunun kayıtları kalıcı olarak işlediğini garanti etmez.

### Sağlık özeti (1.2)

**Ana sayfa → Sağlık özetini görüntüle** yoluyla metrikleri ve dönemi seçip hesapla. Sağlık izinleri yalnızca seçilen özet türleri için istenir. Bugün, son 7 ve son 30 yerel takvim günü (şu ana kadar) desteklenir. Toplam/ortalama/son değerler HealthKit istatistik sorgularından alınır; uyku için uyku olarak etiketlenen örtüşen aralıklar birleştirilir ve dönem sınırlarında kırpılır. Apple Sağlık kaynak önceliğiyle birebir sonuç garantisi yoktur. İzin veya veri bulunmadığında sıfır uydurulmaz. Özetler RAM'de kalır; henüz otomatik olarak API'ye gönderilmez.

## 5. Gizlilik ve App Store

- [Gizlilik politikası taslağı](docs/privacy-policy.md) ve uygulama içinde açıklama bulunur.
- HealthKit entitlement, `NSHealthShareUsageDescription` ve privacy manifest dahil.
- API yalnızca kullanıcı tarafından onaylı sağlık/fitness hizmetine gönderim için tasarlanmıştır. Apple'ın HealthKit kullanım ve üçüncü taraf veri paylaşım kurallarına uygunluğu, dağıtım öncesi gerçek entegrasyonlar bazında değerlendirilmelidir.
- Her hedefin sağlık verilerini işleme izni, şifreleme, saklama ve silme kurallarını kontrol et.
- App Store için gizlilik politikasını gerçek yayıncı bilgileriyle tamamla, herkese açık bir URL'de yayınla, App Privacy beyanlarını gerçek dağıtım ve veri akışına göre doldur. App Review onayı garanti edilmez.
- Fiziksel cihaz QA için [kontrol listesi](docs/QA.md).

Apple kaynakları:
- https://developer.apple.com/documentation/healthkit/setting-up-healthkit
- https://developer.apple.com/documentation/healthkit/authorizing-access-to-health-data
- https://developer.apple.com/documentation/healthkit/protecting-user-privacy
- https://developer.apple.com/app-store/review/guidelines/
