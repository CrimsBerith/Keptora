# Keptora 1.0.5 Universal Release Candidate Status (macOS & iOS)

Güncellendi: 1 Aralık 2026 (Pre-Submission Release Candidate)

## 1. Uygulama Kimliği & Geliştirici Yapılandırması (Doğrulandı)

- **Platform:** macOS 13.0+ & iOS 17.0+ (Evrensel Tek Kimlik, yalnızca iPhone + Mac)
- **Bundle Identifier:** `com.alfagolab.keptora` (Mac & iOS eşit)
- **Development Team:** `ZSRUTGX74S` (KAGAN KARTAL BABAHAN)
- **Sürüm / Derleme:** `1.0.5 (193)`
- **Durum:** Yerel kalite kapıları, ekran görüntüleri, StoreKit 2 entegrasyonu ve imzalı Release arşiv doğrulamaları tamamlanmış yüklemeye hazır aday (App Store Connect portalı ve fiziksel cihaz/sandbox son adımları dışsaldır).
- **App Store URL:** `https://apps.apple.com/us/app/keptora/id6815902595`
- **Hedef Cihaz Ailesi:** Apple Silicon / Intel Mac (`arm64` / `x86_64`) & iPhone (`1320×2868` 6.9", `1284×2778` 6.5")
- **Şifreleme İhracat Uyumluluğu:** `ITSAppUsesNonExemptEncryption = false` (Her iki Info.plist'te tanımlandı)

---

## 2. Gizlilik & İzinler (Apple Privacy Manifest & Entitlements)

- **Privacy Manifest (`PrivacyInfo.xcprivacy`):**
  - App hedefleri ve `KeptoraCore` içine dahil edildi.
  - Tracking: `false`, Tracking Domain: boş.
  - İzin Neden Kodları: FileTimestamp (`C617.1`, `DDA9.1`) ve UserDefaults (`CA92.1`).
  - Yasaklı/bildirilmemiş API'ler (`verifyAvailableCapacity`, `systemUptime`, vb.) sıfır eşleşme ile doğrulandı.
- **macOS Yetkileri (`Keptora.entitlements`):**
  - App Sandbox aktif (`true`).
  - User-selected read-write, app-scope security bookmarks ve Photos erişimi açık.
- **Canlı Web Bağlantıları & Statik Üretim (`Scripts/build_keptora_web.py`):**
  - `AppStore/Web/publish/keptora/`: Ana Sayfa, Gizlilik (`/privacy`) ve Destek (`/support`) sayfaları build edilip `AppStore/Web/manifest.json` ile doğrulandı.

---

## 3. StoreKit 2 & Paywall Uyumluluğu (Guideline 3.1.2)

- **Ürün Kimliği:** `com.keptora.app.pro.lifetime` (Non-Consumable, Family Sharing kapalı).
- **Lansman Fiyatı:** `$19.99` (yalnızca tek seferlik ömür boyu kilit açma; abonelik yok).
- **Paywall Görünümleri (Mac & iOS):**
  - **Restore Purchases** / **Satın Alımları Geri Yükle**, **Redeem Pro Code** / **Pro Kodunu Kullan**, **Privacy Policy** ve **Terms of Use** bağlantıları aktif.
  - Manuel seçim, Swipe Clean, dosya kurtarma ve kopya inceleme Pro gerektirmez.

---

## 4. Native App Store Ekran Görüntüleri (26 PNG, RGB, Alfa Kanalsız)

### Mac App Store (`1440 × 900`, 16:10 native RGB, alfa kanalsız):
1. `AppStore/Screenshots/Mac/01_Keptora_Home_Overview.png`
2. `AppStore/Screenshots/Mac/02_Keptora_Exact_Duplicates.png`
3. `AppStore/Screenshots/Mac/03_Keptora_Similar_Comparison.png`
4. `AppStore/Screenshots/Mac/04_Keptora_Safety_Plan.png`
5. `AppStore/Screenshots/Mac/05_Keptora_History_Restore.png`
6. `AppStore/Screenshots/Mac/06_Keptora_Privacy_Pro.png`

### iOS App Store (`iPhone-6.9` `1320 × 2868` & `iPhone-6.5` `1284 × 2778`, `en` & `tr`, `09:41`, alfa kanalsız):
1. `01_library.png`
2. `02_copies_selected.png`
3. `03_preview.png`
4. `04_review.png`
5. `05_pro_lifetime.png`

---

## 5. Yerel Doğrulama Kapıları (Tümü PASS)

- `Scripts/validate_project_references.py`, `validate_photo_cleaner_assets.py`, `validate_mac_localization.py`, `validate_app_store_metadata.py`, `validate_universal_release.py`, `verify_all_120_audit_invariants.py`, `validate_package.sh`
- `KeptoraCoreTests`, `KeptoraTests` (`ReleaseTesting`), `KeptoraiOSTests` (`Debug` + `ReleaseTesting`, StoreKit 2 TestSession dahil)
- `xcodebuild analyze` (`Keptora` Release & `KeptoraiOS` Release) ve imzalı Release `.xcarchive` + `.ipa`/App Store export.
