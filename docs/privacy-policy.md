# HealthBridge Gizlilik Politikası Taslağı

> Yayın öncesinde yayıncı adı, iletişim bilgisi ve geçerli tarih doldurulmalı; gerçek dağıtım ve hedef hizmetlerle birlikte incelenmelidir.

## Toplanan veya erişilen veriler

HealthBridge seçtiğiniz HealthKit ölçüm türleri ve tarih aralığındaki ham verileri okumak için Apple Sağlık sistem izinlerini kullanır. Sağlık kayıtları uygulama içinde hazırlama, önizleme ve seçili ölçümlerin yerel özeti için bellekte işlenir. Uygulama hesap, reklam, analitik, konum ya da kendi veri toplama sunucusunu kullanmaz. HealthKit verisi değiştirilmez.

## Dışa aktarma ve paylaşma

CSV veya JSON dosyası oluşturduğunuzda geçici olarak cihazda saklanan, cihaz kilidiyle korunan bir dosya hazırlanır ve iOS paylaşım sayfası açılır. Paylaşacağınız alıcıyı siz seçersiniz. Dosyalar cihazda kalabilir; başka bir hizmete gönderiyorsanız o hizmetin sağlık verilerinizi işlemeye yetkili olduğuna ve gizlilik politikasına dikkat edin.

API bağlantısında kullanıcı tarafından belirtilen HTTPS sağlık/fitness hizmetine manuel gönderim öncesindeki açık onayınızla seçilen veriler aktarılır. 1.2 sürümünde ayrıca kapalı olarak gelen otomatik aktarımı etkinleştirebilirsiniz: açıkça onayladığınız sabit hedefe, sabit tür kapsamıyla son 48 saatlik kayıtlar yeniden gönderilir. Bu izin ve zorunlu Bearer anahtarı yalnız bu cihazın kilidi açıkken erişilebilen Keychain öğesinde tutulur. Son deneme/başarı zamanları ve teknik durum cihazda saklanır. İzni Bağlantı ekranından istediğiniz zaman kaldırabilirsiniz; başlamış istek geri alınamayabilir. İsteğe bağlı Bearer anahtarı cihazın Keychain alanında, bağlantı adresi cihazın uygulama ayarlarında saklanır. Yönlendirme izlenmez. Uygulamanın kendi sunucusuna sağlık verisi gönderilmez.

## Saklama ve silme

Hazırlanan sağlık kayıtları bellekte bulunur; uygulama kapanınca veya Ayarlar ekranından temizleyince silinir. Geçici dosyalar paylaşım tamamlandığında ve sonraki açılışta temizlenir; Ayarlar ekranından da silinebilir. API ayarları ve otomatik aktarım izni kaldırılabilir; hedefin önceden aldığı kopyalar otomatik silinmez. Apple Sağlık izinlerini sistemin Sağlık ayarlarından değiştirebilirsiniz. Hedef uygulamanın aldığı kopyaların silinmesi için o uygulamanın veri silme yöntemini kullanmanız gerekir.

## İletişim

Yayıncı: [Yayıncı adı]
İletişim: [İletişim adresi]
Son güncelleme: [Tarih]
