# Spectrum — Proje Durumu & Devir Notu

> Diğer dokümanlar: `HANDOFF.md` (teknik günce), `APP_STORE_READINESS.md` (mağaza),
> `AUTH_SETUP.md` (Apple/Google giriş kurulumu), `SPECTRUM_NOTES.md` (strateji).
>
> Bu dosyanın alt kısmı tarih sırasıyla giden bir günce. **En güncel durum burası, en üstte.**

---

## 🟢 DURUM — 1 Aralık 2026: 1.0 İNCELEMEDE (WAITING_FOR_REVIEW)

- 1.0 (build 24) 1 Aralık 10:24 UTC'de incelemeye gönderildi, onaylanınca otomatik yayınlanır.
- Build 24'te `PremiumStore.showInTestFlight = false`: incelemede Spectrum+ görünmez.
  1.1'de ürünler App Store Connect'te açılınca tekrar `true`/kaldırılacak.
- App Store görselleri yenilendi (eski düzen, yeni ekranlar, kesintisiz gökkuşağı).
  Kaynak: `~/Desktop/spectrumlogs/appstore-v4/_olustur.py` + `kaynak/`.
- İnceleme notuna bildirimler maddesi eklendi.
- Spectrum+ ekranı yeniden tasarlandı (yıl kartı, tek ekran). TestFlight build 23'te görünür.
- Export: `ExportOptions.plist` manual imza, profil "Spectrum App Store Push" (cloud signing izni yok).

## 🟢 DURUM — 28 Kasım 2026 (push bildirimleri canlı, build 22)

**Push bildirimleri çalışıyor** (uçtan uca denendi, telefona ulaştı).
- Anahtarlar: `6YY2836FJH` Production, topic `berkay.Spectrum` (TestFlight/App Store);
  `JXPMVJ5KVY` Sandbox (Xcode build'leri). İkisi de `~/.appstoreconnect/private_keys/`.
  Sandbox & Production tek anahtar olamadı: o seçenek yalnızca Team Scoped veriyor ve
  Team Scoped sınırı dolu (Fuaye'nin anahtarı). İki anahtar bu yüzden.
- Akış: tablo insert → `notify_push()` trigger → pg_net → Edge Function `push`
  (`supabase/functions/push`) → APNs. Gizli değerler `supabase secrets` ve vault'ta
  (`push_webhook_secret`). Migration: `Supabase_migration_push_notifications.sql` (uygulandı).
- Türler: takip, beğeni, yorum, aynı loga gelen diğer yorumlar, yorum beğenisi, gönderilen
  şarkı/albüm, arkadaşın yeni logu (varsayılan kapalı). Engelleme her iki yönde kontrol edilir,
  beğeni/takip tekrarı 24 saatte bir kez. Metin telefonun/uygulamanın diline göre TR/EN.
- Uygulama: Ayarlar → Bildirimler (tür başına anahtar, `notification_prefs`), bildirime
  dokununca Activity sekmesinde ilgili log/profil/albüm açılır.
- Elle gönderim: scratchpad `push.py` (venv `pv`).

**Spectrum+ düğmesi** Debug ve TestFlight'ta görünür (`PremiumStore.showInTestFlight`).
App Review de sandbox kullandığı için **incelemeye gidecek build'de bunu `false` yap.**
Build 22 bu yüzden App Store sürümüne bağlanmadı; incelemede build 21 bağlı.

Log ekranı: kadran büyüyünce şarkı log sayfası taşıp kapak tutamacın altına giriyordu, düzeltildi.

## 🟢 DURUM — 21 Kasım 2026 (güvenlik + sadece Apple/Google kayıt)

Build 1.0 (14) yükleniyor/bağlanıyor. 11–13: Apple Music tarzı renkli arka plan, tam ekran kapak,
yorum avatarı + yorum beğenisi, App Store tarzı topluluk puanı, "arkadaşa şarkı gönder" (shares),
kaydırmalı paywall (kapalı). 14: **giriş ekranı Apple + Google; e-posta sadece "E-postayla giriş yap"
linki** (demo hesap için). Yeni e-posta kaydı sunucuda kapalı (`Supabase_migration_social_only_signup.sql`,
before-user-created hook; curl ile denendi: kayıt 403, demo girişi 200).

Güvenlik (hepsi canlıda, test edildi): iki Claude Security taraması (`CLAUDE-SECURITY-*`, gitignore'da),
`Supabase_migration_security_scan_fixes.sql`, `_field_limits.sql`, `_hardening_2.sql`: GraphQL kapalı,
depolar listelenemiyor, engel yorum/beğeniyi kesiyor, avatar/kapak URL'si kendi kovasına sabit,
hesap başına saatlik sınırlar, şifre değişiminde mevcut şifre soruluyor.
**Açık kalanlar:** sızmış şifre kontrolü (Pro plan), captcha yok (yeni kayıt artık Apple/Google
olduğu için önemi düştü), push bildirim yok (APNs anahtarı gerekli).

---

## 🟢 DURUM — 19 Kasım 2026 gece

Build 1.0 (10) sürüme bağlı (20 Kasım). 10'da: şarkı/albüm sayfası büyük kapak + bulanık arka plan (Apple Music tarzı), küçük Apple Music rozeti önizleme kartında, akış kartı logu açar (kapak/başlık şarkıyı), log sayfası üst boşluk, sanatçı sayfası alt boşluk. Açık: avatar storage kuralını büyük/küçük harfe duyarsız yapan migration (eski build'lerden yükleme RLS'e takılıyor) kullanıcı onayı bekliyor.

Build 9'da:
- **Profil fotoğrafı yükleme 4 Kasım'dan beri bozuktu** (klasör adı büyük harf, depolama kuralı küçük harf) → düzeltildi, canlı kovaya karşı test edildi.
- Liste kapak fotoğrafı (galeriden). `Supabase_migration_list_covers.sql` canlıda.
- Log ekranındaki boşluk dağıtıldı; log detayında kapağa/başlığa basınca şarkı açılıyor; akış kartında yorum sayısı.
- Diskten açılan akışta beğeniler hiç yüklenmiyordu → düzeltildi.
- Resmi "Listen on Apple Music" rozeti, önizleme atfı, marka satırı (Apple kuralları). Ayrıntı ve Supabase kapasite tahmini: `docs/API_COMPLIANCE.md`.
- Paywall yeniden tasarlandı (hâlâ kapalı); "Apple Music'e aktar" premium'dan çıkarıldı (PLA 3.3.6(D)).

**Yayından önce:** Supabase Pro'ya geç ($25/ay): 1 haftalık durdurma ve yedeksizlik riski.

---

## 🟢 DURUM — 19 Kasım 2026 akşam (13 maddelik liste)

Build 1.0 (8) yüklendi (sürüme bağlanıyor). Hepsi simülatörde UI testiyle denendi, cihazda değil.
- Favori 4 kendiliğinden kaydediyor (Save yok); kapak seçici gerçek kapakları ızgarada gösteriyor.
- Yarım puan çubuğu taşmıyor; albüm puanlama ekranı tam açılıyor; prizmada renk adı yok.
- Mor (#FF00FF) ve mor→turkuaz gradyanlar kalktı → tek vurgu `Color.spectrumAccent` (#FF8A3D, logodaki turuncu).
- Activity'de log satırı kişinin logunu açıyor, logda "Go to song".
- **Loglara yorum** (`review_comments`, canlıya uygulandı, RLS curl ile test edildi: sahte user_id ve boş yorum reddediliyor).
- **Spectrum'da en yüksek puanlılar** (Discover; Bayes ortalaması RPC'leri canlıda). 8 öğe × 3 puan olana kadar gizli.
- Listeler yeniden tasarlandı (kullanıcı C "Duvar"ı seçti + kapak altında isim).
- Musicboard araştırması: `docs/MUSICBOARD_RESEARCH.md`. Premium planı: `docs/PREMIUM_PLAN.md`;
  StoreKit altyapısı kodda ama `PremiumStore.isOfferEnabled` kapalı → 1.1'e.
- Demo hesabın (`applereview`) bir "Night drives" listesi ve bir yorumu var (inceleme için dolu görünsün).

---

## 🟢 DURUM — 17 Kasım 2026 (incelemeye hazırlık)

- **Build 1.0 (7)** sürüme bağlı (19 Kasım): akış yüklenirken spinner yerine iskelet kartlar; açılış ekranı
  artık koyu (renk Info.plist'e hiç geçmiyordu, beyaz yanıp sönüyordu).
- Build 6 (19 Kasım): Açılış simülatörde ölçüldü (`launchTrace`):
  iTunes hızlı yolu `artistId` sayı geldiği için hiç çalışmıyormuş (0/4) → düzeltildi; akış diskten
  önbellekle anında çiziliyor; splash profili beklemiyor. İlk kareden kapaklı kartlara ~0,4 sn.
- Build 5 (18 Kasım): İçinde: akış kartları eksik şarkı/yazar
  için tekrar deniyor (soğuk açılışta "yükleniyor"da takılma), yorumdan yazarın profiline geçiş
  (feed isim etiketi, şarkı sayfası yorumu, log detay), şarkı paylaş menüsü (Apple Music / Spotify /
  YouTube Music + song.link). Spotify/YT Music arama linki açıyor — song.link API'si ücretsiz erişimi kapattı.
  **Hiçbiri cihazda denenmedi.**
- **Supabase projesi duraklatılmıştı** (ücretsiz plan, hareketsizlik). API ile geri açıldı.
  Yine kapanabilir: inceleme sırasında kapanırsa uygulama boş görünür → Pro plan ya da düzenli ping düşün.
- **Demo hesap:** `berkaycefakar+applereview@icloud.com` (`applereview`), şifresi App Store Connect
  inceleme bilgisinde. Arkadaşı `maya` (`berkaycefakar+maya@icloud.com`, şifre rastgele, bilinmiyor);
  karşılıklı takip, temiz loglar. Eski test hesaplarında küfürlü deneme yorumları var.
- **Ekran görüntüleri:** 6.9" set (01–06) yüklendi.
- Yeniden tasarım denemeleri (4 yön) reddedildi; mevcut tasarımla çıkılıyor.

### Kalan
1. TestFlight'ta build 7'yi cihazda dene (davet kabulü gerekli).
2. Panelden kontrol (API bu uçlarda 401/500 verdi): App Privacy anketi, yaş derecelendirmesi, fiyat, ad/alt başlık.
3. İncelemeye gönder.
4. Spotify client secret'ını iptal et.

---

## 🟢 DURUM — 4 Kasım 2026 (profil/aktivite/ayarlar yeniden tasarım)

Hepsi commit'li ve push'lu (`feature/backlog-pass`).
- **Profil:** kapak bandı (vibe renkleri ya da favori albümlerden biri), favori dört rafı
  (isim + sanatçı), "Tüm zamanlar" kartı (kayıt, ortalama, başlangıç, spektrum, puan dağılımı).
  Supabase `profiles` tablosuna `favorite_album_ids` + `cover_album_id` eklendi (canlıya uygulandı,
  `Supabase_migration_profile_showcase.sql`).
- **Aktivite:** Tümü / Kayıtlar / Takipçiler filtresi, vibe renkli zaman çizgisi, takip et butonu.
- **Ayarlar:** hesap kartı, ikonlu grup satırları, dil menüsü, kaydırılabilir.
- **Akış yavaşlığı:** cihazda ölçüldü — açılış 0,4 sn, ama kart kapakları MusicKit'te 25+ sn takılıyordu.
  Yükleme paralel yapıldı; MusicKit 4 sn'de cevap vermezse iTunes lookup'a düşüyor. **Cihazda tekrar ölçülmedi.**

- **Güvenlik taraması (elle, 4 Kasım):** avatar bucket'ında herkesin herkesin avatarını
  üzerine yazabildiği iki eski storage policy vardı — silindi, bucket'a 5 MB + resim türü sınırı
  kondu; review/bio/username'e uzunluk sınırı; tekrarlanan RLS policy'leri temizlendi
  (`Supabase_migration_security_hardening.sql`, canlıya uygulandı, sahte kullanıcıyla test edildi).
  Temiz çıkanlar: koddaki anahtar sadece `anon`, git geçmişinde sır yok, tüm tablolarda RLS açık,
  `delete-user` kimliği token'dan alıyor, SECURITY DEFINER fonksiyonların `search_path`'i sabit.
- **Build 1.0 (2)** yeni ikonla yüklendi (elle imza: `Spectrum App Store 2026` profili —
  API anahtarının bulut imzalama yetkisi yok). `main` bu dala fast-forward edildi.

### Sıradaki işler
1. **Ekran görüntüleri** (cihazdan) → incelemeye gönder.
2. Spotify client secret'ını iptal et (Spotify panelinden, senin yapman gerek).
3. 1.0 sonrası: Sentry, push bildirimi.

---

## 🟢 DURUM — 27 Ekim 2026 (dil seçici + yeni logo + mağaza adı)

**Her şey commit'li ve push'lu** (`feature/backlog-pass`). Birim testleri geçiyor.

Bu oturumda:
- `2ae3119` — **Uygulama içi dil seçici** (Ayarlar → Language: Sistem / English / Türkçe).
  11 Ekim'den commit'lenmemiş kalmıştı; derlendi, testler geçti, commit'lendi. Cihazda denenmedi.
  Kural: her `String(localized:)` çağrısı `bundle: appStringsBundle` almalı, yoksa dil değişince güncellenmez.
- `dedf4a6` — Mağaza adı **`Spectrum: Rate & Review Music`** (App Store Connect'te elle değiştirilmeli).
- `91ec827` — **Yeni logo:** siyah zeminde krem konuşma balonu, içinde 5 renkli ses dalgası çubuğu.
  Eski prizma ikonu Pink Floyd *Dark Side of the Moon* kapağına çok benziyordu (inceleme riski).
  `SpectrumMark` aynı geometriyi çiziyor (feed başlığı, splash, paylaşım kartı, Apple Music ekranı).
  Splash ve launch arka planı ikonun düz siyahı `#0E0A14`. Tasarım canvas'ı:
  https://claude.ai/artifact/2Txu5qq3WzeT6A9yA9z67M (seçilen: 2a).

### Sıradaki işler
1. **App Store Connect:** adı güncelle; yeni ikonla yeni build (1.0 (2)) yükle.
2. **Cihazda test:** dil seçici, listeler, mini-player, önizleme çubuğu, istatistik, paylaşım kartı (yeni logolu).
3. **Spotify client secret'ını iptal et** (hâlâ açık).
4. **Ekran görüntüleri** — cihazdan, yeni ikonla; sonra submit.
5. 1.0 sonrası: crash reporting (Sentry), gerçek push bildirimi.

---

## 🟢 DURUM — 2 Ekim 2026 (yerelleştirme geçişi sonrası)

**Her şey commit'li ve GitHub'da. Çalışma dizini temiz.**

| | |
|---|---|
| Aktif dal | `feature/backlog-pass` (push'lu, `main`'in 18 commit önünde) |
| `main` | `f8830d3` — **bilerek el değmemiş**, geri dönüş noktası |
| Build | Temiz. **Uyarı var:** `SupabaseManager.swift`'te 8 tane Swift 6 concurrency uyarısı (`pageSize`, `MineRow`, `newest(_:)`). **Benim dokunmadığım kodda, önceden var.** Bu dosyanın eski "sıfır uyarı" notu artık doğru değil. |
| Test | **95 geçiyor**, 0 hata (`SpectrumTests`) + `SpectrumUITests/LanguageConsistencyUITests` |
| Dil | **EN + TR, 349 anahtarın 349'u çevrili.** Katalog ile kodun çıkardığı anahtar kümesi birebir eşit. |
| Backend | Tüm migration'lar uygulandı ve denetlendi |
| App Store | 1.0 (1) build'i yüklü ve VALID; **submit bilerek beklemede** |

### Yeni sohbete başlarken
```bash
cd ~/projects/Spectrum
git branch --show-current          # feature/backlog-pass olmalı
xcodebuild test -project Spectrum.xcodeproj -scheme Spectrum \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:SpectrumTests CODE_SIGNING_ALLOWED=NO
```

> **Çalışma tarzı:** commit'ler özelliğe göre bölünüyor ve iş ilerledikçe push'lanıyor —
> kullanıcı bir parçayı beğenmezse tek başına geri alabilsin diye. Sonda tek dev commit atma.
> Ara commit'lerin hepsi tek başına derlenmiyor (UI commit'i servis commit'inden önce
> gelebiliyor); bisect için uygun değil, geri alma için sorun değil.

### Bu oturumda yapılanlar (4 commit, hepsi push'lu — cihazda DENENMEDİ)

Hepsi kullanıcının 29 Eylül'deki listesinden. Sırayla:

1. ~~**`e722022` — Arayüz İngilizce'ye sabitlendi.**~~ **BU YANLIŞTI, `38e3019` ile geri alındı.**
   Uygulamanın `Localizable.xcstrings` içinde zaten bir Türkçe çevirisi varmış (223 anahtarın
   195'i çevrili) — ben onu görmeden "sistem sızdırıyor" diye teşhis koyup bundle'ı
   İngilizce'ye kilitledim. Senin "eksikleri ekle" dediğin şey tam tersiydi. Ayrıntı için
   aşağıdaki 5. maddeye bak.

2. **`a172075` — Dokunma alanları + şarkı sayfasındaki yorumlar.**
   Kök sebep: `Button`/`NavigationLink` yalnızca label'ın *çizdiği* yerde tıklanabilir,
   `Spacer()` hiçbir şey çizmez. Kart arka planı link'in DIŞINDA olan her satırda ortası
   ölüydü (profil Hesap satırları — Settings'e sadece yazıya/oka basarak giriliyordu —,
   albüm ve sanatçı parça listeleri, arama sonucu satırı). Dördüne de label içine
   `.contentShape(Rectangle())`.
   Şarkı sayfasındaki topluluk yorumları hiç link değildi; artık her kart
   `LogDetailView` açıyor (kendi logun düzenlenebilir, başkasınınki salt okunur) ve
   chevron taşıyor. Albüm sayfasının alt boşluğu 40 → 120 ("Rate this album" tab bar'ın
   altında kalıyordu).
3. **`c264539` — Önizlemeye gerçek bir oynatıcı.**
   Oynatma, dört özdeş dairenin biriydi. Artık kendi kartı var: 64pt oynat düğmesi,
   sürüklenebilir ilerleme çubuğu, geçen/kalan süre; klip yoksa bunu söylüyor.
   `AudioManager`'a `currentTime`/`duration`/`progress`/`seek(toFraction:)` ve 0.25 sn'lik
   periodic observer eklendi. **İki davranış değişti:** (a) biten önizleme artık kendini
   yok etmiyor, sonunda park ediyor — mini-player kaybolmuyor, `toggle` başa sarıyor;
   (b) time observer `stop()`'ta ait olduğu player ile birlikte kaldırılıyor (başka
   player'a verilirse crash). Mini-player da aynı saatten ince bir ilerleme çizgisi aldı.
   Çubuk `Slider` değil elle yazıldı: `Slider` sadece topuzundan tutuluyor.
4. **`fddfc74` — Listeyi kendi içinden doldurma.**
   Liste sadece ters yönden doldurulabiliyordu (şarkıya gir → "Add to List"), yani yeni
   açılan liste boş görünüp seni başka yere yolluyordu. Yeni `AddRecordsToListView`:
   Song/Album/Artist seçici + 350ms debounce'lu katalog araması + doğrudan bu listeye
   ekleyen satır (zaten ekliyse tik). Liste toolbar'ındaki "+" ve boş ekrandaki düğmeden
   açılıyor.
   **Yan bulgu:** satırdaki `swipeActions` hiç çalışmamış — `swipeActions` yalnızca `List`
   içinde geçerli, bu ekran `ScrollView` + `LazyVStack`. Yani listeden öğe silmek hiç
   mümkün değildi. `contextMenu`'ye çevrildi (uzun bas → "Remove from list").

5. **`38e3019` — Türkçe çeviri tamamlandı (1. maddenin doğrusu).**
   `e722022`'nin yaptığı her şey geri alındı: zorlanan `\.locale`, `CFBundleLocalizations`/
   `CFBundleDevelopmentRegion` anahtarları, pbxproj'dan silinen `tr` bölgesi ve sabitlenen
   tarih biçimlendiricileri. Tarihler yine cihazı takip ediyor — Türkçe başlıkların altında
   Türkçe tarih **doğru** olan.
   **Karışıklığın gerçek sebebi:** bir metin ancak SwiftUI'a `LocalizedStringKey` olarak
   ulaşırsa katalog'a çıkarılıyor. Düz `String` olarak üretilen her şey — computed property,
   enum'un `title`'ı, `switch`'ten dönen etiket, `String` tipli parametre,
   `NSLocalizedDescriptionKey` — çıkarıcıya görünmüyordu, dolayısıyla hiç çevrilemiyordu.
   Kullanıcının okuduğu metinlerin büyük kısmı buradaydı: tüm `AuthErrorMessage` mesajları
   (giriş hataları hep İngilizce'ydi), tab bar'ın dört başlığı, vibe isimleri, rapor
   sebepleri, Activity tarih grupları, Ayarlar satırları, profil istatistik etiketleri,
   doğrulama mesajları ve `SupabaseManager`'ın fırlattığı "giriş yapmalısın" hataları.
   Hepsi `String(localized:)`'e çevrildi. Katalog 223 → **349 anahtar; 349'u da çevrili**,
   her biri kodda referanslı, yetim kayıt yok, her çevirinin format argümanları anahtarıyla
   aynı. Noktalama/format-only 12 anahtar `shouldTranslate: false`.
   **Koruma:** `LanguageConsistencyUITests` Türkçe simülatörde landing + auth ekranını
   geziyor, görünür tek bir İngilizce metin kalırsa düşüyor; İngilizce cihazda kendini
   atlıyor. Simülatörü Türkçe'ye almak için:
   ```bash
   xcrun simctl spawn <udid> defaults write "Apple Global Domain" AppleLanguages -array tr en
   xcrun simctl shutdown <udid> && xcrun simctl boot <udid>
   ```
   Ayrıca: `SearchDiscoveryView` ve `ProfileView`'daki "bu özellik şimdilik kapalı" notları
   bayattı — Artists sekmesi de sanatçı puanlaması da çalışıyor; notlar silindi.

### 🔴 Sende kalan iki iş
1. **Spotify client secret'ı iptal et.** `SpotifyCredentials.txt` silindi ama
   **anahtar hâlâ geçerli.** Spotify Developer panelinden iptal edilmeli. Kod Spotify'a
   hiç dokunmuyor, dosya tamamen artıktı.
2. **Cihazda kalan yeni özellikleri dene.** Beğeni **çalıştığı doğrulandı (kullanıcı,
   29 Eylül)**. Henüz gerçek donanımda denenmemiş olanlar: listeler, mini-player,
   istatistik ekranı, paylaşım kartı, Activity rozeti, Top Charts satırı.
   **Bu oturumun dördü de buna dahil** — simülatörde MusicKit boş döndüğü için şarkı/albüm
   sayfası ve katalog araması orada doğrulanamıyor. Özellikle bak: önizleme çubuğunu
   sürükleyince ses gerçekten atlıyor mu, biten önizlemeye tekrar basınca başa sarıyor mu,
   Türkçe telefonda profildeki zaman damgaları artık İngilizce mi.

### Bir sonraki mantıklı adımlar (öneri, yapılmadı)
- **Crash reporting** — kullanıcı 1.0 sonrasına erteledi. Sentry hesabı + DSN gerekiyor;
  eklenince `PrivacyInfo.xcprivacy` ve App Privacy anketi de güncellenmeli.
- **Gerçek push bildirimi** — şu an sadece uygulama öne gelince rozet var. APNs anahtarı +
  DB yazmalarına tepki veren bir Edge Function gerekiyor.
- **Submit** — ekran görüntüleri (cihazdan, simülatörde MusicKit boş döner), App Privacy
  anketi (panelden elle), demo hesabı. Ayrıca `APP_STORE_CONNECT.md` "Content Rights: No"
  derken bu dosya "USES_THIRD_PARTY_CONTENT set edildi" diyor — **panelde hangisi girili,
  doğrula.**

---

## Proje 30 saniyede

- **Spectrum = "müzik için Letterboxd".** Kullanıcı şarkı/albüm/sanatçı loglar, 0-5 puan verir,
  yorum yazar, bir "vibe" rengi seçer, başkalarını takip eder, feed'de görür.
- **iOS 17+, SwiftUI.** Bundle `berkay.Spectrum`, Team `8ZCY68284F`.
- **Müzik verisi:** Apple MusicKit (`MusicService.swift`). Simülatörde ÇALIŞMAZ, cihaz şart.
  Abonelik gerekmez (arama/kapak/preview ücretsiz).
- **Backend:** Supabase (`SupabaseManager.swift`). Tablolar: `profiles`, `reviews`,
  `album_reviews`, `artist_reviews`, `follows`, `content_reports`, `user_blocks`,
  `review_likes`, `lists`, `list_items`. **Güvenlik tamamen RLS'e bağlı** — anon anahtarı
  IPA'dan çıkarılabiliyor, istemci tarafı filtreleme bir öneridir.
- **Gerçek konum: `~/projects/Spectrum`** — 11 Ekim 2026'da taşındı. Eskiden burada duran ölü
  iTunes denemesi silindi, masaüstündeki yol artık yok. Taşımanın sebebi erişim: macOS
  `~/Desktop`'ı korumalı klasör sayıyor ve terminale izin verilmediğinde araçlar klasörü
  hiç okuyamıyor (`Operation not permitted`); `~/projects` o korumanın dışında.
- **Build:** `xcodebuild -project Spectrum.xcodeproj -scheme Spectrum -destination
  'generic/platform=iOS' -configuration Debug build CODE_SIGNING_ALLOWED=NO`
- Editördeki "No such module 'Supabase'/'UIKit'" uyarıları SourceKit'in yanlış alarmı;
  gerçek xcodebuild temiz derliyor. **Şu an build TEMİZ (doğrulandı).**

---

## Son sohbetlerde YAPILAN İŞLER (hepsi derleniyor, HİÇBİRİ cihazda test edilmedi)

### 1. Topluluk puanları (community stats)
- **Yeni:** `UI/Components/CommunityStatsView.swift` — `VibePalette` (8 vibe rengi + isimleri +
  en yakın tona yuvarlama), `CommunityStats` (ortalama puan, kişi sayısı, renk dağılımı),
  `CommunityStatsCard`.
- Şarkı / albüm / sanatçı sayfalarının üçünde de: **ortalama puan, kaç kişi puanladı, en çok
  verilen vibe rengi** + dağılım çubuğu. (Sanatçı sayfasında topluluk bölümü hiç yoktu.)

### 2. Profilde sanatçı fotoğrafları
- `artist_reviews` sadece isim tutuyor → fotoğraf yoktu, harf rozeti görünüyordu.
- `MusicService.fetchArtistBriefs(names:)` + `ArtistBriefCache` actor + `ArtistBrief` modeli:
  isimleri MusicKit'te paralel arayıp foto+id çözüyor, cache'liyor.

### 3. Similar Artists
- `MusicKit.Artist.similarArtists` → sanatçı sayfasında yuvarlak fotoğraflı yatay satır.
  Boşsa gizli.

### 4. Kaydetme katmanı (KRİTİK bug'lar düzeltildi)
- `saveReview`/`saveAlbumReview`/`saveArtistReview` artık `upsert(onConflict:)` KULLANMIYOR:
  - `reviews`: unique index olmadığı için Postgres "no unique or exclusion constraint..."
    hatası veriyordu → **şarkı loglamak hata veriyordu.**
  - `album_reviews`: conflict target yoktu → her kayıt **yeni satır** ekliyordu, düzenleme
    çalışmıyordu, renk değişmiyordu, kopyalar birikiyordu.
- Yeni akış: satırı bul → varsa update, yoksa insert; eski kopyaları best-effort sil.
  **Artık hiçbir SQL migration'a bağımlı değil.**
- Sanatçı adı eşleşmesi harf duyarsız (`ilike`, `%`/`_`/`\` escape'li) → "Daft Punk" =
  "daft punk".

### 5. Albüm log & sıralama
- Albüm logu vibe rengini `#FFCC00` SABİT kaydediyordu → prism picker eklendi.
- Rating vermeden save → artık **"Add a rating before saving."** uyarısı (buton eskiden
  ölüydü), DB hataları ekranda görünüyor, başarıda sheet kapanıyor.
- Albümler **en yeniden eskiye** sıralanıyor (`Album.newestFirst`), kırpmadan ÖNCE.

### 6. Tür sayısı (genre)
- `combinedGenres`: sanatçının kendi türleri önde + top şarkı/albüm türleri sıklığa göre,
  "Music" üst türü elenmiş, max 8. (1 yerine 4-6 tür.)

### 7. Giriş / kayıt ekranı — komple elden geçti
- **Hata mesajları hiç görünmüyordu — kök sebep:** `signIn/signUp` global `isLoading`'i true
  yapıyordu, `ContentView` de o an `SplashView` gösteriyordu → `AuthView` ekrandan silinip
  boş yeniden kuruluyordu. Düzeltildi (`isLoading` artık sadece "açılışta oturum yükleniyor").
- **`AuthErrorMessage`** (yeni): Supabase/URLSession hatalarını insan diline çeviriyor + gönderim
  öncesi istemci doğrulaması.
- **Apple ile giriş** — `SignInWithAppleButton` + `signInWithIdToken` (native akış).
  `AppleSignInCoordinator.swift` (nonce üretimi + SHA-256). `Spectrum.entitlements` eklendi.
- **Google ile giriş** — `signInWithOAuth` web akışı (ekstra bağımlılık YOK). `GoogleGMark.swift`
  ile dört renkli "G" çizildi (globe simgesi yerine).
- **Şifremi unuttum** — `PasswordResetView` + `resetPasswordForEmail`.
- **Şifre sıfırlama ekranı** — `NewPasswordView.swift` + `AuthDeepLink.swift`. Recovery linki
  yakalanıp "yeni şifre belirle" ekranı açılıyor. Settings → Change Password yolu da var.
- **Kayıt olunca doğrudan giriş** — `signUp` artık `SignUpOutcome` döndürüyor.
- **Buton dokunma alanları** — `.frame/.padding/.background` Button dışına uygulanınca dokunma
  alanı yazı kadar kalıyordu; 4 gerçek yerde düzeltildi (label içine taşındı).
- **Landing ekranı** — tasarım AYNI kaldı; sadece kırık iki URL düzeltildi (kapak + preview
  ikisi de 404'tü). `refreshDemoTrack()` ile çalışma zamanında iTunes lookup'tan tazeleniyor.

### 8. Preview (ses) gecikmesi
- `AVAudioSession` çağrıları main thread'i kilitliyordu → seri arka plan kuyruğuna taşındı.
- `isBuffering` eklendi: indirme sürerken spinner (eskiden ikon "pause"a dönüp sessiz kalıyordu).
- `automaticallyWaitsToMinimizeStalling = false` (30 sn preview için erken başlama).

### 9. URL şeması düzeltmesi (KRİTİK)
- `spectrum://` şeması bundle'da HİÇ kayıtlı değildi → e-posta onay + şifre sıfırlama linkleri
  uygulamayı açamıyordu. `SpectrumInfo.plist` eklendi (`INFOPLIST_FILE`). **Not:** bu dosya
  bilerek `Spectrum/` klasörünün DIŞINDA — içine konunca "Multiple commands produce" hatası
  veriyor (synchronized file group onu iki kez alıyor).

### 10. Hesap silme (App Store için ZORUNLU)
- `SettingsView` → onay → `SupabaseManager.deleteAccount()` (loglar, follow grafiği iki yönlü,
  avatar, profil, signOut). `auth.users` satırına dokunulmuyor (service-role key uygulamaya
  gömülemez → Edge Function gerekli, `APP_STORE_READINESS.md`'de).

### 11. Apple Music izni reddedilirse
- `MusicAuthorizationStore` + `MusicAccessView`: ne bozulduğunu anlatan ekran, Settings'e deep
  link, öne gelince izin yeniden okunuyor.

### 12. Diğer bug düzeltmeleri (Chief oturumu — detay `APP_STORE_READINESS.md` §2)
- `SessionStore.signOut` hata alınca oturumu temizlemiyordu → çıkış yapılamıyordu.
- `SearchDiscoveryView`: 4 arama tek tuple'da, biri patlayınca dördü çöpe gidiyordu.
- `ArtistDetailView` rating her `onChange`'de kaydediyordu → 550ms debounce.
- `EditProfileView` sessiz return → spinner sonsuza dönüyordu.
- Sıralamalar stabil değildi → `createdAt` tie-break.
- `ActivityView`'a `.refreshable`.
- Detay sayfalarındaki ardışık await'ler `async let` ile paralelleştirildi.
- Ölü `iTunesService.swift` silindi.
- Deployment target **26.2 → 17.0** (bu haliyle neredeyse hiçbir cihaza kurulamazdı — tek
  başına en kritik bulgu).
- `PrivacyInfo.xcprivacy` eklendi, `ITSAppUsesNonExemptEncryption = NO`.

---

## KALAN İŞLER (öncelik sırasıyla)

### ~~🔴 Yayın öncesi ZORUNLU~~ — ⚠️ AŞILDI, GEÇMİŞ KAYIT

> **Bu listedeki her madde kapandı.** 31 Temmuz backend denetimi 2–7'yi, 26 Eylül
> migration'ları da kalanları kapattı. Güncel açık işler için **dosyanın en üstüne** bak.
> Buradaki hiçbir maddeyi yapılacak iş olarak alma.
> **30 Temmuz 2026 güncellemesi (2).** UGC migration'ı (`content_reports` + `user_blocks` +
> trigger) Supabase'de **çalıştırıldı** — rapor ve engelleme artık canlı. Kalanlar:
> `Supabase_migration_artist_reviews.sql`, RLS denetimi, `avatars` bucket + storage policy'leri,
> `supabase functions deploy delete-user`, e-posta doğrulaması kontrolü.
>
> **30 Temmuz 2026 güncellemesi (1).** Aşağıdaki 1. madde (commit/push) tamamlandı — `32594f5`
> commit'i atıldı ve push edildi. 4. ve 5. maddelerin **kod tarafı da yazıldı**; artık senden
> sadece panel işleri kaldı:
> - `Supabase_migration_ugc_reports_blocks.sql` çalıştırılacak (rapor + engelleme tabloları)
> - `supabase functions deploy delete-user` (hesap silmenin sunucu adımı)
>
> Ayrıca tab bar'a scroll'da küçülüp yazılarını gizleyen efekt eklendi
> (`UI/Components/SpectrumTabBar.swift`), iOS 26'da gerçek Liquid Glass kullanıyor.

1. ~~**Commit + push**~~ — yapıldı (`32594f5`).
2. **RLS denetimi** — tüm tablolarda RLS açık mı, policy'ler doğru mu? Uygulamanın TÜM güvenliği
   buna bağlı. Audit script'i + gereken policy seti `APP_STORE_READINESS.md` §7'de.
3. **Apple/Google giriş panel ayarları** — kod hazır ama panel ayarları yapılmadan ÇALIŞMAZ.
   Adım adım: `AUTH_SETUP.md`. Özet: Supabase Redirect URL + iki provider + Apple Developer
   portal + Google Cloud Console.
4. **Hesap silme Edge Function'ı** — `auth.users` satırı için (`APP_STORE_READINESS.md` §1.2).
5. **UGC gereksinimleri** — içerik bildirme + kullanıcı engelleme + küfür filtresi. Hesap
   silmeden sonra **en olası ikinci ret sebebi**, kodda YOK (`APP_STORE_READINESS.md` §8).
6. **iPad kararı** — uygulama iPad desteği beyan ediyor ama arayüz sadece telefon-dikey
   (`APP_STORE_READINESS.md` §3.2).
7. **artist_reviews tablosu** (`Supabase_migration_artist_reviews.sql`) + **avatars bucket**
   (Public + policy) hâlâ gerekli.

### 🟡 Test edilmesi gerekenler (cihazda, hiçbiri doğrulanmadı)
- Albümü iki kez kaydet → renginin gerçekten değiştiğini + kopya satırların temizlendiğini gör.
- **Hesap silme** — geri dönüşü YOK, önce tek kullanımlık hesapla dene.
- Şifre sıfırlama akışı (gerçek cihazda, mail linkiyle).
- Similar artists satırı, albüm sıralaması, preview spinner'ı.
- Apple Music iznini reddet → açıklama ekranı çıkıyor mu.
- Preview çalarken arkadaki müziğin susmaması.
- iPhone SE'de AddLogView tek ekrana sığıyor mu.

### 🟢 Öneriler (yapılmadı, `HANDOFF.md` sonunda detaylı)
1. **Gerçek listeler** — `MusicCatalogChartsRequest` (Discover kullanıcı azken boş). En yüksek getiri.
2. Albüm rozetleri (Explicit, Dolby Atmos/Lossless).
3. "Latest release" bloğu, besteci alanı, mini-player, paylaşım kartı.
4. Yarım yıldız gösterimi (`ArtistReviewRow` `rating/2` tam sayı bölmesi yapıyor).

---

## 30 Temmuz 2026 — bu oturumda yapılanlar

Hepsi `xcodebuild` ile temiz derleniyor. **Hiçbiri gerçek cihazda test edilmedi** — simülatörde
UI test ile swipe/tap attırıp ekran görüntüsüyle doğrulandı.

### 1. Tab bar: scroll'da küçülen kapsül (`UI/Components/SpectrumTabBar.swift`)
- Sistem tab bar'ı gizli (`.toolbar(.hidden, for: .tabBar)`), yerine custom kapsül.
- Aşağı kaydırınca yazılar gizlenip kapsül küçülüyor; durunca 250 ms sonra geri geliyor.
- iOS 26'da **gerçek Liquid Glass**: `glassEffect(.regular.interactive(), in: .capsule)`.
  `interactive()` parmakla etkileşen efekti veriyor. iOS 17–25 için material yedeği var.
- Ölçüler native kapsülden alındı: 22pt kenar boşluğu, 52pt öğe yüksekliği.
- **Öğrenilenler (tekrar aynı hataya düşmemek için):**
  - Scroll state'i `ContentView` dinlerse her açılıp kapanmada 4 ekran birden yeniden kurulur
    ve bar "yavaş" hissettirir. State sadece bar view'ının içinde dinlenmeli.
  - Her dokunuşta yeni `UIImpactFeedbackGenerator` yaratmak ilk tıkta belirgin gecikme yapıyor;
    tek örnek tutulup `prepare()` edilmeli.
  - Seçili pill doğrudan `selection`'a bağlanırsa hedef ekran kurulana kadar kıpırdamaz; ayrı
    bir state ile dokunulan karede hareket ettiriliyor, sekme geçişi bir runloop sonra.
  - iOS 26'nın kendi `.tabBarMinimizeBehavior(.onScrollDown)` davranışı bizim istediğimiz şey
    DEĞİL: barı tek yuvarlağa indirip diğer ikonları tamamen gizliyor (simülatörde doğrulandı).

### 2. UGC — App Store Guideline 1.2 (2. en olası ret sebebi kapandı)
- `Core/Utils/ProfanityFilter.swift` — TR+EN, leet-speak ("s1kt1r") ve tekrar harf ("fuuuck")
  çözümlü. `SupabaseManager.writeReview`'a konuldu: şarkı/albüm/sanatçı yazma yollarının üçü de
  oradan geçtiği için sonradan eklenecek bir ekran atlayamaz. Okurken de maskeleniyor
  (`ProfanityFilter.masked`) — filtre öncesi yazılmış satırlar DB'de duruyor.
- `UI/Screens/ReportContentView.swift` — sebep seçimi + detay + 24 saat yanıt taahhüdü.
- `UI/Components/ModerationActions.swift` — feed kartına / topluluk incelemesine uzun basınca
  Report + Block. Profilde ⋯ menüsünden de var.
- `UI/Screens/BlockedUsersView.swift` — Settings → Blocked Users, engel kaldırma.
- Engellenen kullanıcı feed, arama, aktivite ve tüm inceleme listelerinden süzülüyor
  (`SupabaseManager.blockedUserIds()`, 60 sn cache).
- **Moderasyon manuel:** `select * from content_reports where status = 'pending' order by created_at;`

### 3. Hesap silme sunucu adımı
- `supabase/functions/delete-user/index.ts` yazıldı (çağıranı kendi token'ından doğrulayıp
  sonra service-role'e yükseliyor). `deleteAccount()` önce bunu deniyor, yoksa eski istemci
  yoluna düşüyor. ~~**Deploy edilmedi.**~~ → 31 Temmuz'da deploy edildi ve doğrulandı.

### 4. Navigasyon: sekmeye tekrar basınca köke dönme
- `Core/Navigation/AppRoute.swift` — dört sekmenin ilk seviye linkleri değer tabanlı
  navigasyona çevrildi (`NavigationLink(value:)` + `navigationDestination(for: AppRoute.self)`).
- **Neden:** `NavigationPath` sıfırlamak `NavigationLink(destination:)` ile açılmış sayfayı
  KAPATMIYOR (simülatörde doğrulandı). Değer tabanlı olunca kapatıyor.
- `TabReselectionState` ayrı bir observable — `TabBarScrollState`'e eklenseydi her scroll
  collapse'ında 4 ekran birden yeniden kurulurdu.
- Detay ekranlarının kendi içindeki linkler destination tabanlı kalabilir; alttaki view
  pop'lanınca üstündekiler de gidiyor.

### 5. Düzeltilen bug'lar
- **Kullanıcı aramasında wildcard sızması:** `searchUsers` `ilike` desenini escape etmiyordu;
  arama kutusuna `%` yazan biri tüm kullanıcıları çekiyordu. `literalPattern` bağlandı.
- **Yarım yıldız kayboluyordu:** `ArtistReviewRow`'da `rating / 2` tam sayı bölmesi 3.5 puanı
  3 yıldız çiziyordu. `star.leadinghalf.filled` ile düzeltildi.
- **Klavye kapanmıyordu:** `AddLogView`, albüm inceleme sheet'i ve `EditProfileView` dikey
  `TextField` kullanıyor (Return = yeni satır). Üçüne de klavye üstü **Done** butonu +
  boşluğa dokununca kapanma eklendi.

### Sonraki oturum için açık işler
- Cihazda test (yukarıdakilerin hiçbiri gerçek donanımda denenmedi).
- `avatars` bucket + storage policy'leri, RLS denetimi, artist_reviews migration.
- iPad kararı, `EditProfileView`'daki Türkçe hata mesajları (karışık dil).
- `SupabaseManager.blockedCache` düz `class` üzerinde mutable — strict concurrency'ye
  geçilirse actor'a taşınmalı.

---

## 30 Temmuz 2026 (2) — App Store hazırlık geçişi

Hepsi `xcodebuild` ile temiz derleniyor, hiçbiri cihazda test edilmedi. Commit'ler:
`e99e1ac`, `38385a3`, `07e7d23`, `96ab5f1`, `70d639e` — hepsi push'landı.

### Yapılandırma
- **`TARGETED_DEVICE_FAMILY = "1,2,7"` → `1`** ve `SUPPORTED_PLATFORMS` sadece iOS. Uygulama
  iPad + Mac + **Vision Pro** beyan ediyordu; her layout telefon-dikey. iPad ekran görüntüsü
  zorunluluğu da böylece kalktı.
- Yönelim sadece **portrait** (landscape beyan ediliyordu).
- `PrivacyInfo.xcprivacy`'den **`NSPrivacyCollectedDataTypeContacts` silindi** — o tip rehber
  demek, uygulama rehbere dokunmuyor. Takip grafiği zaten `UserID` altında.
- `AccentColor` colorset boştu (sistem vurguları maviye düşüyordu) → `#FF00FF`.
- Launch screen siyah (`LaunchBackground` colorset) + kökte `.preferredColorScheme(.dark)`.

### UGC / Guideline 1.2
- **Aktivite kartları ve `LogDetailView`'da rapor/engelle yolu yoktu** — ikisi de başkasının
  yorum metnini gösteriyordu. `.moderationActions` eklendi (`ActivityItem.reportedContentType`).
- Feed ve Aktivite kartlarına **görünür ⋯ butonu** (`showsAffordance`). Sadece uzun basma
  görünmez bir yol; "rapor mekanizması bulunamadı" en sık 1.2 ret gerekçesi.
- **Kullanıcı adı ve bio artık filtreden geçiyor** (`rejectProfanity`) — ikisi de herkese açık.
- `content_reports`: `status`/`content_type`/`reason` CHECK kısıtlı, insert policy `status`'u
  `'pending'`e sabitliyor. Anon key çıkarılabilir olduğu için istemci `'dismissed'` gönderip
  raporu triyajdan kalıcı olarak gizleyebiliyordu.
- **Şartlar/gizlilik/destek sayfaları yazıldı** (`docs/`), `LegalLinks.swift` üzerinden giriş
  ekranına ve Settings → About'a bağlandı. Öncesinde tıklanamaz düz metindi.

### Küfür filtresi — kritik false positive
`ı→i` ve `ş→s` katlaması yüzünden `"sik"` terimi **"sık"** ("sık sık dinliyorum") ve **"şık"**
("bu şarkı çok şık") kelimelerini reddediyordu. `"amina"` substring olarak **"stamina"** içinde
eşleşiyordu. İkisi de çıkarıldı; çekimli formlar (`siktir`, `sikeyim`, `sikerim`) kaldı.

### Doğruluk
- **`blockedCache` actor'a taşındı** ve sahibine (`user.id`) göre anahtarlandı. Düz mutable
  state'ti, üst üste binen sekme yüklemelerinden okunuyordu; çıkış yaptıktan sonra da hayatta
  kalıp bir sonraki hesabın feed'ini süzüyordu.
- **Başarısız blok sorgusu artık "engel yok" diye cache'lenmiyor** — şebeke gidince 60 saniye
  boyunca engellenen herkes geri geliyordu.
- **`deleteAccount` sadece fonksiyon gerçekten yoksa (404) fallback'e düşüyor.** Önceden her
  hata yutuluyordu: kullanıcıya "hesabın silindi" denip `auth.users` satırı hayatta kalıyordu.
- **PostgREST `*`'ı sunucu tarafında `%`'e çeviriyor**, bizim escape'imizden sonra. Desenler
  artık `_`'e eşliyor + `matches(_:_:)` ile kesinleştiriliyor; arama kutusu tamamen atıyor.
  `*` yazan biri hâlâ tüm kullanıcı tablosunu çekebiliyordu, ve `N*E*R*D` gibi bir isim aynı
  kullanıcının **başka** bir yorumunu update edip gerisini siliyordu.

### UI / erişilebilirlik
- `EditProfileView`'daki **Türkçe hata mesajları İngilizceye çevrildi**; fotoğraf yükleme hatası
  artık "Supabase" ve "storage bucket" demiyor.
- İki `TextField` tek `Bool` `@FocusState` paylaşıyordu → `enum Field` ile ayrıldı.
- İkon-only butonlara `accessibilityLabel` (önceden kod tabanında **0** adet vardı).
- Tab bar küçülünce başlık `opacity(0)` olup erişilebilirlik ağacından düşüyordu → etiket
  artık kapsayıcıda beyan ediliyor + `.isSelected` trait'i.
- `BlockedUsersView`: başarısız unblock tüm listeyi temizlenemez hata ekranına çeviriyordu.
- `UserProfileView`: `blockError` yazılıp hiç gösterilmiyordu.
- Servis logları `debugLog` ile Release'te derlenmiyor.

## 31 Temmuz 2026 — backend denetimi TAMAM

Management API ile denetlendi (`supabase login` token'ı üzerinden). **Backend tarafında açık iş
kalmadı:**

- **RLS yedi tabloda da açık** — `profiles`, `reviews`, `album_reviews`, `artist_reviews`,
  `follows`, `content_reports`, `user_blocks`.
- **Yazma policy'lerinin hiçbirinde `true` yok** — hepsi `auth.uid() = <owner>` ile kilitli.
  Silme policy'leri de var, yani hesap silme gerçekten satırları kaldırabiliyor.
- `artist_reviews` **zaten oluşturulmuş** (migration dosyası artık gereksiz).
- `avatars` bucket var, **public**, SELECT/INSERT/UPDATE/DELETE policy'leri tam.
- Unique constraint'ler ve indeksler **uygulanmış**; kopya satır sayısı dört tabloda da **0**.
- `delete-user` Edge Function **deploy edildi** ve doğrulandı (yetkisiz çağrı 401).
- `content_reports` sıkılaştırması **uygulandı**: `status`/`content_type`/`reason` CHECK kısıtlı
  ve insert policy `status`'u `'pending'`e sabitliyor.
- `docs/` sayfaları GitHub Pages'te **canlı** (üçü de 200).

> Fazlalık: `follows`, `profiles` ve `reviews`'ta aynı koşulu tekrarlayan mükerrer policy'ler
> var (ör. `reviews` için 3 ayrı DELETE policy'si). Postgres bunları OR'ladığı için davranış
> doğru, sadece kalabalık. Temizlemek isteğe bağlı, aciliyeti yok.

---

## 2 Ağustos 2026 — App Store Connect dolduruldu, build yüklendi

App Store Connect API ile (key `22H7A52C65`, App Manager yetkisi) yapıldı:

- Subtitle, description, keywords, promotional text, support + privacy URL, copyright
- Kategoriler: **Music** / **Social Networking**
- Content Rights: **USES_THIRD_PARTY_CONTENT** (MusicKit kapak + preview gösteriliyor)
- Yaş sınırı beyanı: `matureOrSuggestiveThemes` ve `profanityOrCrudeHumor` = Infrequent/Mild,
  `userGeneratedContent` = true, `socialMedia` = true, geri kalan hepsi None/false
- App Review Information: ad, telefon, e-posta, 1739 karakterlik review notu
- **Build 1.0 (1) yüklendi, işlendi (VALID) ve sürüme bağlandı**

### İmzalama — PC değişikliğinin kalıntısı çözüldü
Hesapta bir `iOS Distribution` sertifikası vardı ama **özel anahtarı eski bilgisayarda** kaldı,
bu yüzden arşiv App Store için yeniden imzalanamıyordu (`Cloud signing permission error`).
Bu Mac için yenisi üretildi:

- Sertifika `V32J9SMM8B` — *iPhone Distribution: Berkay CEFAKAR*, keychain'de kurulu
- Profil `84Z2JN5QDR` — *Spectrum App Store 2026*, `IOS_APP_STORE`, Sign in with Apple
  entitlement'ını içeriyor (App ID'nin doğru yapılandırıldığının kanıtı)
- API key ayrıca `~/.appstoreconnect/private_keys/` altına kopyalandı (`altool` orada arıyor)

> **Yedek al:** yeni dağıtım sertifikasının özel anahtarı sadece bu Mac'in keychain'inde.
> Keychain Access → "iPhone Distribution: Berkay CEFAKAR" → sağ tık → Export → `.p12`.
> Bu dosya olmadan başka bir bilgisayarda App Store build'i imzalayamazsın.

### Senden kalan işler
- **Ekran görüntüleri** — App Store Connect'te 0 set var, zorunlu. Cihazdan çek
  (simülatörde MusicKit boş döner)
- **App Privacy anketi** — API'de endpoint'i yok, panelden: Email Address, User ID,
  Photos or Videos, Other User Content; hepsi "Linked: Yes", "Tracking: No"
- **Demo hesabı** — Confirm email açık olduğu için doğrulanmış olmalı.
  `berkaycefakar+demo@icloud.com` gibi bir + takma adı işe yarar
- **Cihazda test** — hiçbir şey gerçek donanımda denenmedi (özellikle hesap silme,
  tek kullanımlık hesapla)

---

## 26 Eylül 2026 — eksik kapatma turu

Submit işleri bilerek ertelendi; bu tur tamamen ürün ve kod eksiklerine ayrıldı. **Her adımda
`xcodebuild` temiz derledi, build artık SIFIR uyarı veriyor.** Cihazda test edildiği teyit
edildi (kullanıcı beyanı).

### Test altyapısı: 0 → çalışan suite
`SpectrumTests.swift` boş Xcode şablonuydu. Silindi, yerine dört dosya:
`ProfanityFilterTests`, `QueryPatternTests`, `ModelTests`, `ListeningStatsTests`.
Hepsi geçmişte gerçekten yaşanmış bug'ların regresyonu.

> **Test, canlı bir açık buldu:** Türkçe `İ` (U+0130) `lowercased()` ile `i` + U+0307
> (birleşen nokta) oluyor. `ProfanityFilter.normalize` önce küçültüp sonra folding tablosuna
> baktığı için `"İ": "i"` satırı **hiç çalışmıyordu** — `SİKTİR` "si̇ktir"e dönüşüp filtreden
> geçiyordu. Yani **caps yazmak küfür filtresinin tamamını bypass ediyordu.** `normalize`
> artık Foundation'ın `.caseInsensitive + .diacriticInsensitive` folding'ini önce uyguluyor;
> `sık`/`şık` false-positive koruması caps'te de doğrulandı.

### Düzeltilenler
- **Paylaşım Spotify'a gidiyordu.** `spotify:search:...` bir URI şeması: Messages/WhatsApp'ta
  tıklanabilir link değil, alıcıda Spotify yoksa ölü, ve tüm veri Apple Music'ten gelirken
  rakibe yönlendiriyordu. `Track.appleMusicUrl` MusicKit'in kanonik `song.url`'ünden
  doldu, `music.apple.com/song/<id>` fallback'i var. Elle `UIActivityViewController`
  sunumu da `ShareLink`'e çevrildi — eski kod `connectedScenes.first`'e uzanıyordu, bu
  ekran bir sheet içindeyken paylaşım **sessizce hiç açılmıyordu.**
- **15 çıplak `print(` → `debugLog`.** `DebugLog.swift` yazılmıştı ama sadece servis
  katmanına uygulanmıştı; 9 View dosyası Release'te de konsola yazıyordu.
- **`ArtistDetailView` bomboş sayfa**: id lookup + isim araması ikisi de patlarsa hiçbir şey
  yoktu. "Couldn't load this artist" + Try Again eklendi.
- **`SpotifyCredentials.txt` silindi.** ⚠️ Dosya gitti ama **anahtar hâlâ geçerli** —
  Spotify panelinden secret'ı iptal et.
- **3 derleme uyarısı kapandı.** Proje `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`
  kullanıyor, bu yüzden saf yardımcılar arka plan bağlamından çağrılınca uyarı veriyordu
  (Swift 6'da hata olacaklardı): `ProfanityFilter` ve `Album.newestFirst` artık
  `nonisolated`. `URLQueryRepresentable` → `PostgrestFilterValue`.
- **`SupabaseManager` artık `final`** (default argümanda `Self` kullanılamıyordu).

### Pagination — üç ekranda
`SupabaseManager.pageSize = 30`. Profil sorguları `.range()` alıyor ve **benzersiz
tie-break**'le sıralı (`rating → created_at → id`): rating 0-10 olduğu için eşitlik kural,
tie-break olmadan sayfalar arası satır hem tekrarlanır hem kaybolur. Feed
`ReviewPage { reviews, hasMore }` döndürüyor; `hasMore` **sunucunun** döndürdüğü satır
sayısına bakıyor, filtreden geçenlere değil — yoksa tamamı engelli kullanıcılardan oluşan
bir sayfa "feed bitti" gibi görünürdü.

Sayfalamanın açığa çıkardığı iki sessiz hata:
- Sekme sayıları `reviews.count`'tan geliyordu → "yüklenen kadar" demeye başlardı.
  `countUserLogs` (head request) eklendi.
- "Your Spectrum" grafiği ve ortalama puan da yüklü sayfadan hesaplanıyordu → sessizce
  "son 30 logun özeti" olurdu. `fetchUserLogSummary` sadece `vibe_color,rating,created_at`
  çekiyor.
- Client tarafı `sorted` kaldırıldı: sayfa 2'nin 5 yıldızı ekrandaki 3 yıldızın üstüne
  zıplıyordu. Sıralama artık sunucuda.

### Beğeni sistemi
`Supabase_migration_review_likes.sql` — tek polimorfik tablo, RLS (okuma herkese,
yazma/silme `auth.uid()`), tekil indeks (çift dokunuş 23505 → "zaten beğenilmiş"),
`review_like_counts` RPC'si (PostgREST `group by` yapamıyor; popüler bir log'un her
kaydırmada beğeni başına bir satır indirmesini engelliyor), silinen log'un beğenilerini
temizleyen üç trigger. İstemci tarafı: `LikeButton` + `HapticFeedback` (tek hazırlanmış
generator), iyimser toggle (kalp dokunuşla aynı karede döner, sadece yazma patlarsa geri
alınır), feed sayfa başına tek istekle tüm durumları çekiyor, kendi logunda kalp gizli.
`deleteAccountClientSide` verilen beğenileri de siliyor.

> 🔴 **SENDE:** `Supabase_migration_review_likes.sql`'i SQL Editor'de çalıştır. Çalışana
> kadar kalpler görünür ama sayı 0 kalır ve dokunuş sessizce geri alınır.

### Discover gerçek verilere bağlandı
`MusicService.fetchTopSongs` / `fetchTopAlbums` (`MusicCatalogChartsRequest`). 15
sanatçılık sabit tohum havuzu **silindi** — her yeni kullanıcı aynı altı şarkıyı
görüyordu. Yeni "Top Charts" yatay satırı + topluluk logları "Logged Recently".
Hiçbir şey yapmayan "See All" butonu kaldırıldı (`TODO: Navigate to full list` idi).

### MusicKit'te bedava duran alanlar
Hepsi zaten yapılan isteklerle geliyordu: albüm sayfasında **Explicit / Dolby Atmos /
Lossless / Hi-Res** rozetleri + "plak şirketi · yıl · N şarkı" satırı
(`CatalogBadges.swift`), şarkı sayfasında **besteci** ("Written by…", sanatçıyla aynıysa
gizli) ve Explicit, sanatçı sayfasında **Latest Release** kartı.
Not: `MusicKit.Track` (Song ∪ MusicVideo) `composerName` taşımıyor — albüm parça
listelerinde besteci yok, şarkının kendi sayfasında var.

### Mini-player
`AudioManager` artık `currentTrack` yayınlıyor. Tab bar'ın üstünde kapsül: kapak, başlık,
play/pause, kapat; dokununca şarkının sayfasını sheet olarak açıyor. **`TrackDetailView`
artık `onDisappear`'da sesi durdurmuyor** — mini-player varken sayfadan çıkmak sesi kesen
tek eylem olurdu. Çıkış yapınca ses susuyor (`SessionStore.signOut`).

### Bildirim rozeti (push değil)
Gerçek push APNs anahtarı + DB yazmalarına tepki veren bir sunucu ister; ikisi de yok.
Yapılabilen kısım yapıldı: `ActivityBadgeStore` + `latestActivityTimestamp` (üç adet
`limit 1` okuma) → uygulama öne gelince Activity sekmesinde nokta. "Görüldü" işareti
`UserDefaults`'ta **kullanıcı id'sine göre** (aynı telefonda ikinci hesap birincinin
durumunu devralmasın) ve `now` yerine **o fetch'in bildiği en yeni timestamp**'e
ayarlanıyor — saat kullanmak, fetch ile dokunuş arasında yazılanı sessizce okundu yapardı.

### Dynamic Type — iddia değil, doğrulama
60 sabit `.system(size:)`in sadece 8'i metin, gerisi ikon. Metin olanlar `@ScaledMetric`'e
çevrildi (Activity başlığı, log başlığı, sanatçı adı). Sabit yükseklikli chrome (tab bar,
mini-player) `dynamicTypeSize(...xxLarge)` ile sınırlandı.

> **Simülatörde AccessibilityXXXL ile doğrulandı ve gerçek bir taşma buldu:** LandingView'da
> tagline 3 satıra çıkıp "Spectrum" wordmark'ını durum çubuğunun/Dynamic Island'ın altına
> itiyordu. `VStack` + `Spacer()` taşamaz, sadece kırpar. `GeometryReader` + `ScrollView` +
> `frame(minHeight:)` yapıldı — normal boyutlarda ortalama aynı, büyük boyutta kayıyor.
> Ekran görüntüleriyle önce/sonra doğrulandı.

### Yeni: istatistik ekranı ve paylaşım kartı
- **`ListeningStatsView`** — profildeki "Your Spectrum" bloğu artık tıklanabilir. Toplam
  log, ortalama, gün serisi, renk dağılımı (tek spektrum çubuğu), puan histogramı, son 12
  ay. Tamamı `ListeningStats` saf değer tipinde ve test edilmiş. **Bilerek sanatçı
  istatistiği yok:** bir ömürlük track id'yi isme çevirmek yüzlerce katalog isteği demek.
- **`ShareCard`** — log'u 1080×1080 karta çeviriyor (kapak, yıldız, vibe rengi, yorum,
  @kullanıcı adı), `ImageRenderer` ile ekran dışında. Log sayfasında paylaş butonu; görsel
  + Apple Music linki birlikte gidiyor. `AsyncImage` değil `Image(uiImage:)` — renderer
  senkron çalışır ve placeholder'ı yakalardı.

### Listeler — Letterboxd'un en ayırt edici özelliği
`Supabase_migration_lists.sql`: `lists` + `list_items`, manuel sıralamalı (`position`) ve
kayıt başına not alanlı. Varsayılan **private** — kullanıcının yazdığı bir şey, sahibi aksini
söyleyene kadar taslaktır.

RLS'in dikkat edilen yeri: `list_items` SELECT policy'si `exists (... lists ...)` ile
ebeveynine bakıyor. Bu olmasa bir item satırı kendi başına okunabilirdi ve istemci
`list_items`'ı doğrudan tarayıp **birinin yayınlanmamış listesini yeniden kurabilirdi.**

Ayrıca: `list_item_counts` RPC'si (on listeli bir profil, on sayı yazdırmak için hepsinin
bütün içeriğini indirmesin), item değişince ebeveynin `updated_at`'ini güncelleyen trigger
(profil `updated_at`'e göre sıralı; "son güncellenen" listeye kayıt eklemeyi de kapsamalı).

İstemci: profilde Lists bölümü (kendi profilinde private'lar da, başkasınınkinde sadece
public — **filtreleme istemcide değil RLS'te**, anon key IPA'dan çıkarılabiliyor),
`ListDetailView` (sürükle-bırak sıralama, kaydırıp silme, iki toplu MusicKit isteğiyle
çözümleme), `EditListView`, şarkı/albüm/sanatçı sayfalarında **Add to List**.

`reorderList` bilerek satır satır UPDATE yapıyor, toplu upsert değil: `list_items`'ta bu
payload şekli için conflict target yok ve bu, inceleme tablolarının düştüğü tuzağın aynısı —
oradaki upsert sessizce kopya satır ekliyordu.

`rejectProfanity` genelleştirildi (`context:` parametresi): mesaj koşulsuz "your profile"
diyordu, liste başlığı için yanlıştı.

### Kararlar (26 Eylül, kullanıcı onayı)
- **Türkçe + İngilizce yapılacak.** ~190 benzersiz kullanıcı metni. Altyapı kuruldu:
  `Spectrum/Localizable.xcstrings`, `SWIFT_EMIT_LOC_STRINGS = YES` (6 hedef yapılandırması),
  `knownRegions`'a `tr`. **Yarım bırakılmayacak** — karışık dil hiç çeviri yapmamaktan kötü.
- **Crash reporting ertelendi.** 1.0 sonrasına. Eklenince `PrivacyInfo.xcprivacy` ve App
  Privacy anketi de güncellenmeli.

### Türkçe yerelleştirme — tamamlandı
`Spectrum/Localizable.xcstrings` (205 anahtar) + `Spectrum/SpectrumInfoPlist.xcstrings`.
**200 çeviri + 11 çevrilmeyecek format/marka dizesi, eksik sıfır.** Kod değişmedi: SwiftUI'da
`Text("literal")` zaten kataloğa bağlanıyor, `NSLocalizedString` sarmalamaya gerek yok.

Ayarlar: `SWIFT_EMIT_LOC_STRINGS = YES`, `STRING_CATALOG_GENERATE_SYMBOLS = NO`,
`knownRegions`'a `tr`. Altı yapılandırmanın her birinde **tam bir kez** — Xcode bu iki
anahtarı zaten tanımlamıştı, ilk denemede aynı sözlüğe çakışan ikinci kopyalar eklenmişti,
temizlendi.

> **Sembol üretimi neden kapalı:** katalog her anahtarı bir Swift tanıtıcısına çeviriyor ve
> bu burada mümkün değil — on bir anahtar saf format dizesi (`%lld`, `/ %lld`, `·`), tanıtıcı
> türetilecek harf yok. Üretilen semboller zaten hiçbir yerde kullanılmıyor.

**Bu arada kaynakta beş çift ikiz metin tekilleştirildi** (yalnızca büyük/küçük harfle
ayrılan anahtarlar aynı sembolü üretip derlemeyi kırıyordu): `Add to list`→`Add to List`,
`New list`→`New List`, `No Activity Yet`→`No activity yet`, `Play preview`→`Play Preview`.
Sabit büyük harfli başlıklar (`ARTIST`, `USERNAME`) `.textCase(.uppercase)`'e çevrildi —
bu zaten doğru biçim: **Türkçe'de büyük harfe çevirme yerele bağlı** (i→İ) ve elle yazılmış
ASCII "ARTIST" bunu hiçbir zaman veremez.

### Migration'lar ÇALIŞTIRILDI (26 Eylül)
Her ikisi de Management API üzerinden `ysgbqlltzdhgsezukxxm` projesine uygulandı ve
denetlendi:

- `review_likes`, `lists`, `list_items` — üçünde de **RLS açık**, policy'ler eksiksiz
  (lists/list_items: SELECT+INSERT+UPDATE+DELETE; review_likes: SELECT+INSERT+DELETE,
  UPDATE bilerek yok — bir beğeninin değişecek bir şeyi yok).
- `review_like_counts` ve `list_item_counts` RPC'leri **anon anahtarıyla çağrılabiliyor**
  (uygulamanın kendi yolundan doğrulandı).
- Dört trigger yerinde: üç inceleme tablosunda `*_delete_likes`, `list_items`'ta
  `list_items_touch_list`.
- Benzersiz indeksler yerinde: `review_likes_unique_per_user`, `list_items_unique_per_list`.

**RLS gerçek veriyle test edildi** (rollback içinde, kalıcı veri bırakmadan). Kritik olan
`list_items`'ın ebeveynine bakan SELECT policy'siydi:

| Kim | Gördüğü liste | Gördüğü item |
|---|---|---|
| Başka oturumlu kullanıcı | 0 | 0 |
| Sahibi | 2 (private + public) | 2 |
| Oturumsuz ziyaretçi | 1 (sadece public) | 1 |

### Bu turda YAPILMAYAN, sende kalan
1. **Spotify client secret iptal edilecek** (dosya silindi, anahtar hâlâ geçerli).
2. **Cihazda yeni özellikleri dene** — beğeni, listeler, mini-player, istatistik ekranı,
   paylaşım kartı. Hiçbiri gerçek donanımda çalıştırılmadı.

---

## Bilinen açık uçlar / riskler
- **Karışık dil:** `EditProfileView` hata mesajları Türkçe, gerisi İngilizce. Mağaza öncesi karar ver.
- **Şifre sıfırlama:** Supabase Redirect URL eklenmeden linkler uygulamayı açmaz (`AUTH_SETUP.md` Bölüm 0).
- **Google logosu** çizim; yayın öncesi Google'ın resmî asset'iyle değiştir (marka kuralı).
- **Supabase ücretsiz plan:** ilk darboğaz Storage (1 GB) — avatarları yüklemeden küçültmek
  (256×256 JPEG) birkaç bin → on binlerce kullanıcı yapar. Yapılmadı, istenirse eklenir.
- Preview'ın bir kısmı ağ gecikmesi, kalıcı. Gerçek performans için **Release** ile ölç, Debug ile değil.

---

## Yeni eklenen dosyalar (untracked — commit'e girmesi lazım)
```
Spectrum/Core/Extensions/AuthDeepLink.swift
Spectrum/Core/Extensions/AuthErrorMessage.swift
Spectrum/Services/AppleSignInCoordinator.swift
Spectrum/Services/MusicAuthorizationStore.swift
Spectrum/UI/Components/CommunityStatsView.swift
Spectrum/UI/Components/GoogleGMark.swift
Spectrum/UI/Screens/MusicAccessView.swift
Spectrum/UI/Screens/NewPasswordView.swift
Spectrum/Spectrum.entitlements
Spectrum/PrivacyInfo.xcprivacy
SpectrumInfo.plist
APP_STORE_READINESS.md, AUTH_SETUP.md, HANDOFF.md, PROJECT_STATE.md (bu dosya)
```
`git add -A` hepsini alır (`.gitignore` sadece build/DerivedData/credentials'ı hariç tutuyor).

## 24 Nov 2026
- Build 18: Futura wordmark, Friends/Popular feed switch, smaller Apple Music badge. Build 19: push notifications (APNs registration, `device_tokens` table applied live, profile "Spectrum App Store Push"). Build 19 attached to 1.0.
- ASC: age rating completed, price Free, 174 territories (China removed: needs ICP/security assessment), App Privacy published (Email, User ID, Photos, Other User Content; app functionality, linked, no tracking). Review notes now explain "Log in with email" for the demo account.
- TestFlight external group "Arkadaşlar" (public link https://testflight.apple.com/join/175KNw4W), build 19 in beta review.
- Store screenshots: 01-06 kept, 07-popular / 08-diary / 09-top-rated added in the same style (sources: ~/Desktop/spectrumlogs/appstore-yeni).
- Push is blocked on an APNs key with "Sandbox & Production" environment (key JXPMVJ5KVY is sandbox-only → BadEnvironmentKeyInToken).
