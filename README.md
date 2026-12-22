# Jarvis: iPhone ve Windows asistanı

- `ios/`: iPhone uygulaması (iOS 15 ve üstü; iPhone 6s Plus uygundur)
- `pc/`: Windows uygulaması
- `.github/workflows/build.yml`: ikisini de GitHub'da ücretsiz derler

## 1. Derleme

1. [github.com](https://github.com) üzerinde ücretsiz hesap aç ve **Public** bir depo oluştur. Kodda gizli bilgi yoktur; anahtarlar yalnızca kendi cihazlarında saklanır.
2. [GitHub Desktop](https://desktop.github.com) ile depoyu bilgisayarına klonla. Bu klasörün **içindeki her şeyi** (`.github` klasörü dahil) oraya kopyala, **Commit** ve **Push** de.
3. GitHub'da **Actions** sekmesini aç. İşlem yeşil olunca sayfanın altından `Jarvis-ipa` ve `Jarvis-Windows` dosyalarını indir ve zip'ten çıkar.

## 2. Gemini anahtarı

[aistudio.google.com/apikey](https://aistudio.google.com/apikey) adresinden ücretsiz anahtar al. Kart gerekmez; faturalandırmayı açma. Anahtarı her iki uygulamanın Ayarlar sayfasına ayrı ayrı yapıştır.

Ücretsiz katmanda Google, gönderilen içeriği ürünlerini geliştirmek için kullanabilir. Jarvis'e takvimini veya notlarını sorduğunda bu bilgiler de Gemini'ye gider.

## 3. Windows

`Jarvis.exe` dosyasını aç. İmzasız olduğu için Windows uyarı gösterebilir: **Ek bilgi > Yine de çalıştır**. Pencereyi kapatınca Jarvis saatin yanında çalışmayı sürdürür. **Ayarlar > Windows açılınca başlat** seçeneğini açabilirsin.

Türkçe ses yoksa Windows **Ayarlar > Zaman ve dil > Konuşma** bölümünden Türkçe sesi ekle.

## 4. iPhone

1. iPhone'u iOS 15'in son sürümüne güncelle.
2. Bilgisayara [Sideloadly](https://sideloadly.io) ve sitesinde istenen Apple sürücülerini kur.
3. iPhone'u kabloyla bağla, `Jarvis.ipa` dosyasını Sideloadly'ye sürükle, Apple kimliğinle **Start** de. Sideloadly Apple'a ait değildir; istersen bu iş için ayrı bir Apple kimliği aç.
4. iPhone'da **Ayarlar > Genel > VPN ve Aygıt Yönetimi** bölümünden kendi Apple kimliğine güven.

Ücretsiz Apple kimliğiyle yüklenen uygulama **7 günde bir** yenilenmelidir. Uygulamayı silmeden aynı `.ipa` ve aynı Apple kimliğiyle tekrar yükle; verilerin kalır.

## 5. Bilgisayarın telefonu araması

1. PC'deki Jarvis'te **Telefon** sayfasını aç, karekodu iPhone kamerasıyla okut, **Bağlan** de.
2. **Deneme araması yap** düğmesine bas.
3. Yedek için App Store'dan **ntfy** uygulamasını kur ve PC'de yazan kanala abone ol.

Bilmen gerekenler:

- Arama gelmesi için iki cihaz da internete bağlı, PC'deki Jarvis açık ve telefondaki Jarvis **arka planda çalışıyor** olmalı. Uygulama değiştiriciden yukarı kaydırırsan veya telefonu yeniden başlatırsan Jarvis'i bir kez aç.
- Uygulamayı açık tutmak için duyulmayan bir ses çalınır; pil daha hızlı biter. Telefondaki **Ayarlar > Bilgisayar** bölümünden kapatabilirsin.
- Telefondaki Jarvis yanıt vermezse yaklaşık 20 saniye sonra ntfy bildirimi gider.
- Bu bir hobi projesidir. Hayati konularda (ilaç, güvenlik) tek uyarın bu olmasın.

### Telefondan bilgisayarı aramak

Telefondaki Jarvis'te sağ üstteki **telefon** simgesine dokun. Arama açılınca söylediklerini bilgisayardaki Jarvis yapar: uygulama açma ve kapatma, site veya belge açma, ses ve müzik, ekran görüntüsü, kilitleme, kapatma (60 saniye gecikmeli, onay sorar). Bitince "görüşürüz" de. Aramadan da söyleyebilirsin: "Bilgisayarda Spotify'ı aç".

Bilgisayar açık, Jarvis çalışıyor ve PC'deki Jarvis'te de Gemini anahtarı kayıtlı olmalı. Bu özelliği PC'de **Ayarlar > Telefondan gelen komutları uygula** ile kapatabilirsin. Eşleştirme kodunu bilen kişi bilgisayarına komut verebilir; kimseyle paylaşma, şüphelenirsen **Kodu yenile** de.

Kendi programlarından da arayabilirsin:

```
Jarvis.exe --ara "Render bitti"
```

## Ses ve görünüm

Jarvis hologram tarzı bir ekranla açılır, size "efendim" diye hitap eder. Ses için önce Gemini'nin doğal erkek seslerinden biri kullanılır (Ayarlar'dan seçilir). Bu ses internet ister ve yanıtı bir iki saniye geciktirir. Ücretsiz sınır dolarsa telefonda yerleşik Türkçe ses kalınlaştırılarak, Windows'ta yüklüyse Türkçe erkek sesi kullanılır. Ayarlar'daki **Sesi dene** hangisinin kullanıldığını gösterir.

## 6. Sesle açma ve akıllı ev

**"Hey Jarvis":** Jarvis'in Ayarlar sayfasından açılır ve yalnızca Jarvis ekrandayken çalışır. iOS, diğer uygulamaların Siri gibi her yerde dinlemesine izin vermez. Jarvis kapalıyken aşağıdaki Siri yolunu kullan.

**Hey Siri ile açma:** Kestirmeler uygulamasında **URL'leri Aç** eylemiyle yeni bir kestirme yap, adres olarak `jarvis://dinle` yaz, adını örneğin "Jarvis uyan" koy. Sonra "Hey Siri, Jarvis uyan" de. Aynı kestirmeyi **Ayarlar > Erişilebilirlik > Dokunma > Arkaya Dokunma** ile kullanmak iPhone 8 ve üstünde mümkündür.

**Akıllı ev:** Kestirmeler'de "Salon ışığını aç" gibi bir kestirme oluştur, adını Jarvis'in Ayarlar sayfasına aynen ekle. Jarvis yalnızca bu listedekileri çalıştırabilir.

## iPhone'un izin vermedikleri

- Mesajı senin yerine gönderemez; hazırlar, sen Gönder'e basarsın. Aramayı da sen onaylarsın.
- Müzikte arama sonucunu açar; çalmak için şarkıya dokunursun.
- Apple Notlar'a erişemez; notları kendi içinde tutar.
- Ekranda değilken "Hey Jarvis" sözünü duyamaz; yukarıdaki Siri kestirmesi bunun yerine geçer.

## Yeni yetenek eklemek

iPhone için `ios/Sources/Toolbox.swift`, PC için `pc/core.py` içindeki `Tools` sınıfına bak. Testler: `cd pc && python -m unittest`
