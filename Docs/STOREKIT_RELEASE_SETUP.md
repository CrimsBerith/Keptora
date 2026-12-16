# StoreKit and App Store Connect Setup

## Required identifiers

The identifiers are configured in `project.yml` and mirrored in `Keptora.xcodeproj/project.pbxproj`:

- App bundle: `com.alfagolab.keptora` (tests use `.tests` / `.uitests` / `.ios.tests` / `.ios.uitests`)
- Lifetime product: `com.keptora.app.pro.lifetime`
- Development team: set in `project.yml`

To change the product ID, update it together in `Keptora/Resources/Keptora.storekit` and the
`APP_LIFETIME_PRODUCT_ID` key of both `Info.plist` files (and the fallback in
`Packages/KeptoraCore/Sources/KeptoraCore/AppStoreConfiguration.swift`), then run `python3 Scripts/validate_universal_release.py`,
which fails when they disagree.

## App Store Connect product

Create a **Non-Consumable** product with the exact configured product ID.

Recommended working configuration:

- Reference name: Keptora Pro Lifetime
- US price target: USD 19.99 (see `AppStore/app_store_metadata.json`)
- Family Sharing: disabled for 1.0.0; do not enable in App Store Connect.
- English and Turkish display metadata
- Review screenshot showing the upgrade surface

The final price, territories, tax category, agreements, and banking status must be confirmed in App Store Connect.

## Required StoreKit test matrix

- Local StoreKit configuration purchase
- Sandbox purchase
- User cancellation
- Ask to Buy / pending
- Network unavailable during product load
- Network unavailable after verified transaction
- Restore on a clean install
- Same Apple Account on another Mac
- Revoked/refunded transaction
- Family Sharing entitlement
- App launch while offline with prior entitlement
- Product not approved or unavailable in storefront

Do not gate user-owned files, restore, diagnostics, or safety recovery behind the purchase state. Entitlement should control premium limits only.
