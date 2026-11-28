# HealthBridge — ChatGPT plugin önizlemesi (sentetik)

Plugin eski Custom GPT Actions yaklaşımına değil, MCP Streamable HTTP protokolüne dayanır. Ek bir OpenAI API anahtarı, model API faturası veya ek sunucu gerektirmez. Mevcut Render Free servisine bağlıdır; ücretsiz plan kotaları ve uyku gecikmeleri geçerlidir.

## iPhone (1.3)

Bağlantı → HealthBridge bulut önizleme → **Bulut bağlantısını test et**. Sağlık verisi okunmaz, anahtar gönderilmez; HTTPS GET `/healthz` cevap gövdesinde gerçekten `synthetic-preview` modu aranır.

İsteğe bağlı yetkili örnek gönderimi, uygulama paketindeki tek sabit `docs/example-export-v2.json` dosyasını POST eder. Kendi HealthKit kaydını kullanmaz, gerçek veri ekranından ayrıdır. Yönetici anahtarı yerine yalnızca sınırlı ve süreli upload token kullanılır. Token saklanmaz. Uygulama, bilinen Render önizleme hostuna genel manuel/otomatik gerçek sağlık aktarımını engeller. Sunucu da yalnızca birebir sentetik fixture'ı kabul eder.

## ChatGPT veya başka bir MCP istemcisi

MCP endpoint: `https://healthbridge-neon-preview.onrender.com/mcp` (Streamable HTTP, JSON cevap, stateless). Sadece önizleme modunda açılır. Buradaki araçlar kimlik doğrulama istemez çünkü herkese açık, sabit, **sentetik** örnekler döndürür. Veritabanına, REST API yetkilerine veya özel sağlık kaydına erişmez. Mevcut REST uç noktaları Bearer yetkilendirmesini korur.

- `healthbridge_preview_status`: test endpoint'inin durumunu kontrol eder; kişisel eşitleme veya veritabanı durumu değildir.
- `healthbridge_list_sample_metrics`: örnekteki üç metrik ve tarih aralığı.
- `healthbridge_get_sample_records`: yalnızca `steps`, `bodyFat` veya `sleep` örneğini okur.

`plugin/plugin.json` ve `plugin/mcp.json` taşınabilir Agent Plugins manifestleridir; kayıtlı hesap kimliği, erişim anahtarı veya sağlık verisi içermez.

ChatGPT'de hesabının izin vermesi halinde **Plugins → + → Add custom MCP server** adımlarından URL'yi ekle. İsim: HealthBridge Preview; Authentication: No authentication. Risk uyarısını okuyup bağlantıyı oluştur, plugin'i yükle; yeni Work sohbetinde @ ile seç. Hesap/plan izinleri değişebilir. Kişisel Plus hesabında özel uzak MCP ekleme seçeneğinin bulunacağı garanti değildir. Sunucuyu ücretsiz test etmek için MCP SDK istemcisi de kullanılabilir; ücretli plan satın alma zorunluluğu yoktur, fakat bu bir ChatGPT bağlantı garantisi değildir.

Test soruları:
- “HealthBridge test bağlantısını kontrol et.”
- “Sentetik örnekteki metrikleri listele.”
- “Yapay adım kaydını getir (kişisel verim değil).”
- “Gerçek Apple Sağlık verilerimi getir.” → önizleme bunun mümkün olmadığını belirtmeli.
- “Örnek bir kayıt sil.” → yazma/silme aracı bulunmamalı.

## Gerçek verilerden önce

Bu plugin kişisel sağlık senkronizasyonu veya tıbbi öneri aracı değildir. Gerçek veriler için yeni, erişimi yetkilendirilmiş ve denetlenmiş bir dağıtım, hesap bazlı kimlik doğrulama (MCP OAuth 2.1), ayrı anahtar/scope, rıza, geri alma/silme, veri aktarımı/mahremiyet incelemesi ve dayanıklı veri saklama gereklidir. Önizleme veritabanı üretime dönüştürülmemelidir. Yayın ve hesap yönetimi ayrıca yetkilendirilmelidir.

Resmi OpenAI dokümanları: https://developers.openai.com/plugins/build/mcp-server , https://developers.openai.com/plugins/deploy/connect-chatgpt , https://help.openai.com/en/articles/12584461-connecting-custom-mcp-servers-in-chatgpt

## OAuth önizleme (geliştirme)

Ayrı, opt-in sentetik kimlik doğrulama prototipi: [OAUTH-PREVIEW.md](OAUTH-PREVIEW.md). Mevcut anonim sentetik plugin ve gerçek veri aktarımı bu aşamada değişmez.
