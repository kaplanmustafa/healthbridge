# HealthBridge OAuth deneme ortamı

Bu değişiklik mevcut `/mcp` sentetik önizlemesini değiştirmez. Yeni `/mcp/auth-preview` ayrı, **varsayılan olarak kapalı** bir uç noktadır. Gerçek Apple Sağlık verisi yüklemez, okumaz veya saklamaz; veritabanındaki sağlık kayıtlarıyla ilişkisi yoktur.

## Tasarım

- Yönetilen Neon Auth (Better Auth) OAuth 2.1 sunucusu; sağlayıcı şubeye bağlıdır. Yerel token üretimi, parola veritabanı veya özel OAuth protokol uygulaması yoktur.
- `@neon/oauth` MCP middleware'ı, RFC 9728 metadata, JWKS imzası, `iss`, `aud`, `openid` kapsamı, `sub` ve süre kontrolü. Hedef kaynak birebir eşleşir. Token, kullanıcı kimliği ve parola loglanmaz, araç argümanlarına güvenilmez.
- `/auth-preview/sign-in`, `/auth-preview/consent`: Türkçe oturum açma, test hesabı oluşturma, e-posta OTP doğrulaması ve onay ekranları. `@neon/auth` istemcisi build sırasında yerel JavaScript'e paketlenir, üçüncü taraf CDN yoktur. Ekranlarda gerçek sağlık verisi olmadığını açıkça belirtir. Kullanıcı bağlantıyı reddedebilir.
- Yalnızca üç salt okunur yapay kayıt aracı (`healthbridge_auth_*`). Kimliksiz MCP keşfine izin verilir fakat araç çağrıları OAuth challenge döndürür, veri döndürmez. OAuth koruması, kişisel kayıt izolasyonu veya gerçek sağlık senkronizasyonu kanıtı değildir; bu aşamada tüm hesaplar aynı açık test fixture'ını görür.

## Etkinleştirmeden önce (güvenlik kapısı)

Neon Auth'ın sentetik projede kurulması, OAuth sunucu ayarlarının etkinleştirildiği anlamına gelmez. Sağlayıcı tarafındaki doğrulanmış e-posta, parola sıfırlamada oturum iptali, hesap oluşturma politikası ve OAuth istemci kaydı ayrı olarak incelenmeli ve yetkilendirilmelidir. Test hesabı oluşturulabilir, ancak sağlayıcının sunucu tarafında e-posta doğrulamayı zorunlu tutması şarttır. E-posta ve parola doğrulama sağlayıcısına gider; test kullanıcısının kimliği sağlık kayıtlarıyla eşleştirilmez. Geliştirme SMTP'si üretim için uygun kabul edilmez.

İnceleme tamamlandığında Neon Auth OAuth sunucusu, aynı ücretsiz Render test origin'inde `/auth-preview/sign-in`, `/auth-preview/consent` ve MCP kaynak URL'si `/mcp/auth-preview` ile yapılandırılır. Sağlayıcı dokümantasyonuna göre önce CIMD kullanılmalı, dinamik kayıt varsayılan olarak kapalı tutulmalı, üçüncü taraf istemci için onay atlanmamalıdır. Render değişkenleri yalnızca yetkilendirilmiş test dağıtımında:

```
HEALTHBRIDGE_PREVIEW_ONLY=true
HEALTHBRIDGE_AUTH_PREVIEW_ENABLED=true
HEALTHBRIDGE_AUTH_PREVIEW_ISSUER=https://<Neon-Auth-issuer-from-dashboard>
HEALTHBRIDGE_AUTH_PREVIEW_RESOURCE=https://<preview-host>/mcp/auth-preview
```

Başlatma, gerçek-data modunda, HTTP URL'lerinde, yanlış MCP yolunda ya da Render servis origin'i farklıysa reddedilir. Ortak preview egress ve compute kotaları geçerlidir; plan yükseltme yapılmaz. Mevcut public preview plugin manifesti değişmez; ayrı özel OAuth plugin yapılandırması sunucu keşfi, challenge ve PKCE ön kontrolleri sonrasında pilot kullanıcı ile test edilir; kişisel sağlık verisi entegrasyonu yapılmaz.

## Testler

`npm test` test veritabanına ek olarak sahte yerel issuer ve Ed25519 imzası ile aşağıdaki durumları denetler: anonim araç keşfi ve anonim çağrının OAuth challenge ile reddi, yanlış imza, yanlış issuer/audience, birden fazla audience, eksik `sub`, eksik/geçmiş `exp`, eksik scope, yabancı origin, geçerli token ile SDK MCP bağlantısı, araç argümanlarında owner reddi, salt okunur üç sentetik aracın erişimi, giriş/izin ekranı HTTP ve frame koruması. Gerçek kullanıcı oturumu, e-posta doğrulaması, uzaktaki OAuth akışı, iptal/refresh ve ChatGPT OAuth bağlantısı ayrıca uçtan uca doğrulanmalıdır.

## Üretim için sonraki aşama

Kullanıcı hesabını REST yükleme kimliğine güvenli biçimde bağlama, metrik bazında izin ve geri alma, gerçek kayıtları hesaplar arasında ayıran entegrasyon testleri, kullanıcı onayı ve veri silme/saklama politikaları, platform/mahremiyet ve uygun barındırma denetimi gereklidir. Önizlemenin dosya ve veritabanı kısıtları kaldırılmamalıdır. Gerçek sağlık verisi için ücretli plan gerekip gerekmediği henüz doğrulanmış değildir.
