<h1 align="center">apti SDK for iOS</h1>

<p align="center">
  <b>Subscription infrastructure for your apps.</b><br>
  The client side: every App Store purchase lands on the install that made it.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/SwiftPM-compatible-orange.svg" alt="SwiftPM compatible">
  <img src="https://img.shields.io/badge/iOS-16%2B-blue.svg" alt="iOS 16+">
  <img src="https://img.shields.io/badge/Swift-6-F05138.svg" alt="Swift 6">
  <img src="https://img.shields.io/badge/dependencies-none-brightgreen.svg" alt="No dependencies">
</p>

apti SDK is a lightweight Swift package that connects your iOS app to [apti](https://apti.work). It registers each install as a profile, keeps the profile's attribution and custom fields current, and reports the purchases your app makes, so every signed notification the App Store sends to apti names the install it belongs to.

It's native, has no dependencies and is built for Swift 6 strict concurrency.

## Why apti?

- **One ledger behind every number.** apti checks the signature of every App Store notification first and keeps it exactly as it arrived. Subscription state, access and revenue are all worked out from that one history.
- **Purchases that know their install.** The profile id doubles as the `appAccountToken`, so Apple's own notifications name the profile.
- **Attribution travels with the profile.** AppsFlyer conversion data is sent with it, once per change. The SDK asks Apple for the install's Apple Ads campaign itself and adds it.
- **Works next to Adapty.** apti never buys anything: it doesn't finish transactions, doesn't listen to `Transaction.updates` and doesn't call `AppStore.sync()`. Your purchase SDK keeps deciding access.
- **Nothing gets lost.** Every call returns at once. The work is written to disk first, survives relaunches and is retried until the server answers.
- **Quiet on the device.** No IDFA and no tracking prompt. API keys, profile ids, transactions and tokens never reach the log. A privacy manifest is included.

## Installation

### Swift Package Manager

In Xcode, choose **File → Add Package Dependencies…**, paste this repository's URL and add the `Apti` library to your app target.

Or in `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/Anlapps/iOS-SDK.git", from: "0.2.0")
],
targets: [
    .target(name: "YourApp", dependencies: [.product(name: "Apti", package: "iOS-SDK")])
]
```

## Quick start

You need your app's publishable key from apti: `pub_<app>_<32 hex>`. The examples use Adapty 4 and AppsFlyer; any purchase or attribution SDK works the same way.

### 1. Activate before Adapty

```swift
import Apti

Apti.activate(with: Apti.Configuration(apiKey: "pub_<app>_<32 hex>"))

var adapty = AdaptyConfiguration.builder(withAPIKey: adaptyKey)
if let profileId = Apti.profileId {
    // No accounts of your own: the profile id is both customerUserId and appAccountToken.
    adapty = adapty.with(customerUserId: profileId, withAppAccountToken: Apti.appAccountToken)
}
Adapty.activate(with: adapty.build())
```

- **Your app has its own user ids?** Pass yours as `customerUserId` and keep `Apti.appAccountToken` beside it. Don't replace an existing `customerUserId`: in Adapty that merges profiles.
- **`Apti.profileId` is `nil`** before `activate`, and while the Keychain can't be read (a launch before the first unlock after a reboot). Activate Adapty without it then. apti tries again on unlock, when the app comes back and when it becomes active.

### 2. Send attribution

```swift
// In AppsFlyer's onConversionDataSuccess
Apti.updateAttribution(appsFlyerConversionData: conversionInfo)
```

It's safe on every launch: unchanged data isn't sent again. For another source, build the value yourself:

```swift
Apti.updateAttribution(Apti.Attribution(source: "branch", network: "tiktok", campaign: "spring", campaignId: "42"))
```

#### Apple Ads

There's nothing to call. At launch the SDK reads the AdServices token, asks Apple's attribution API which Apple Ads campaign the install came from, and adds the answer to the profile's `attribution` as `asa_*` fields, next to whatever your attribution SDK reported:

```json
{
  "source": "appsflyer",
  "network": "Apple Search Ads",
  "asa_attribution": true,
  "asa_org_id": 40669820,
  "asa_campaign_id": 542370539,
  "asa_ad_group_id": 542317095,
  "asa_keyword_id": 87675432,
  "asa_ad_id": 542317136,
  "asa_country_or_region": "US",
  "asa_conversion_type": "Download",
  "asa_claim_type": "Click",
  "asa_click_date": "2026-11-28T17:17Z"
}
```

- Every field Apple returns is kept, named `asa_` plus its snake-case name.
- Without an attribution SDK, an Apple Ads install gets `"source": "apple_search_ads"`, `"network": "Apple Search Ads"` and the campaign id as `campaign_id`.
- An install that didn't come from Apple Ads gets `"asa_attribution": false`.
- The token itself goes to apti too, as `asa_token`.
- The simulator has no token, so test this on a device.

### 3. Report purchases and restores

```swift
let result = try await Adapty.makePurchase(product: product)
if let signed = result.signedTransaction {
    Apti.reportPurchase(signed)
}
// or Apti.reportPurchase(jws: jwsTransaction) when only the JWS string is at hand

_ = try await Adapty.restorePurchases()
Apti.reportRestore()
```

Unverified transactions and transactions from an Xcode StoreKit configuration aren't reported, because the server can't verify them. Test purchases in the sandbox or TestFlight.

### 4. Link the Adapty profile (optional)

Keeps the numbers in both tools easy to reconcile:

```swift
if let adaptyProfileId = try? await Adapty.getProfile().profileId {
    Apti.updateProfile(Apti.ProfileParameters()
        .with(customAttribute: .string(adaptyProfileId), forKey: "adapty_profile_id"))
}
```

## Profile fields

Only two fields belong to the app: your user id and custom attributes.

```swift
Apti.updateProfile(Apti.ProfileParameters()
    .with(customerUserId: "user-42")              // nil clears it
    .with(customAttribute: "pro", forKey: "plan")
    .removingCustomAttribute(forKey: "old_key"))
```

| Limit | Value |
| --- | --- |
| Custom attributes | up to 30 |
| Attribute key | 1–128 characters |
| String value | up to 1024 characters |
| `customerUserId` | 1–256 characters |

A value over a limit isn't sent, and a warning goes to the log.

## Configuration

Every `with` returns a changed copy, as in `AdaptyConfiguration`.

| Method | Default | What it does |
| --- | --- | --- |
| `with(serverURL:)` | `https://apti.work/v1` | another `/v1` base, for example your own domain |
| `with(existingProfileId:)` | none | reads the profile id an earlier integration stored; see below |
| `with(installDate:)` | `nil` | your own install date |
| `with(appleSearchAdsTokenCollection:)` | `true` | whether to read the Apple Search Ads token and ask Apple for the install's Apple Ads campaign |
| `with(logLevel:)` | `.warning` | the lowest level written to the system log |

The install date is taken in this order: `installDate` from the configuration, then `AppTransaction.originalPurchaseDate` (so shipping the SDK to an app with existing users doesn't look like a wave of new installs), then the first launch with the SDK.

## Moving from an existing integration

If your app already registered profiles with apti through its own code, hand that id to the SDK. Otherwise every current user becomes a new profile and a new install.

```swift
Apti.activate(with: Apti.Configuration(apiKey: key)
    .with(existingProfileId: { .keychainItem(account: "<key of the earlier item>") }))
```

`keychainItem(account:service:)` reads a generic-password Keychain item (for KeychainSwift, `account` is its key and `service` isn't needed) and answers one of three ways:

| Answer | What the SDK does |
| --- | --- |
| `.id` | takes that id |
| `.absent` | there's no earlier id: makes a new one |
| `.unreadable` | the Keychain is locked right now: makes no id and asks again later |

So a launch in the background before the first unlock never splits one person into two profiles. If the earlier integration stored the id some other way, pass your own function with the same three answers.

## How it works

- **Registration** runs at every launch and after `updateProfile` or `updateAttribution`. Calls within 2 seconds of each other become one request, and registration always goes before reports.
- **Apple Ads** is looked up at launch until Apple answers. While Apple has no record yet, the SDK asks three times, 5 seconds apart, then again on the next launch. After five launches without a record it stops asking. If AppsFlyer data was sent by an earlier SDK version, the Apple fields are added with AppsFlyer's next callback, so they never replace it.
- **A purchase snapshot** is taken at launch: the newest verified transaction of each chain StoreKit knows. Each transaction is sent once per install.
- **Reports are queued on disk** before anything is sent. The queue keeps at most 100 reports for up to 30 days.
- **Retries** follow the server's rules: jittered backoff of up to 30 seconds within a pass, and `Retry-After` is honored in full. Another pass runs at launch, when the app comes back or becomes active, on a new call, and every 20 seconds after a temporary failure while the app is alive.
- **A report leaves the queue** only on a final answer from the server. Anything else keeps it and moves it to the back of the queue, so one stuck report never holds up the rest.
- **`401` and `403`** stop sending until the next launch. Nothing is deleted.
- **The connection** has its own session per process: no cookies, no cache, a 30-second timeout, and no redirects, so a `POST` can never turn into a `GET` of someone else's page.

## Privacy

What the SDK sends with the profile:

- app version and build, OS version, hardware model (`iPhone16,1`), locale, time zone;
- the identifier for vendor (IDFV) and the App Store storefront country;
- the Apple Search Ads token, Apple's answer about it and the attribution you pass;
- your `customerUserId` and custom attributes;
- signed App Store transactions.

Besides apti, the SDK calls only Apple's attribution API (`api-adservices.apple.com`), and sends it nothing but the AdServices token. It doesn't read the IDFA and doesn't ask for tracking permission. `PrivacyInfo.xcprivacy` declares device ID, purchase history and advertising data, all for analytics, none linked to the user or used for tracking.

What it keeps on the device:

| Where | What |
| --- | --- |
| Keychain, service `<bundle id>.apti` | the profile id and the first launch date; `AfterFirstUnlock`, not synced |
| `Application Support/<bundle id>/apti/state.json` | the report queue, fields the server hasn't accepted yet, what has already been sent, and Apple's attribution answer |

This layout is a contract: later versions of the SDK read the same data, so the person stays the same profile.

## Requirements

- iOS 16+ (macOS 13+ for running the tests)
- Swift 6, Xcode 16+
- No dependencies

## Development

```bash
swift test                                                                         # fast, on macOS
xcodebuild test -scheme Apti -destination 'platform=iOS Simulator,name=iPhone 17'  # on the simulator
```

## Contributing

Found a bug, or need something the SDK doesn't do yet? Open an issue.

<p align="center"><b>One ledger. Every subscription.</b></p>
