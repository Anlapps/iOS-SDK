<h1 align="center">apti SDK for iOS</h1>

<p align="center">
  <b>Subscription infrastructure for your apps.</b><br>
  The client side: paywalls and onboardings from the console, purchases through StoreKit 2, and what each user has paid for.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/SwiftPM-compatible-orange.svg" alt="SwiftPM compatible">
  <img src="https://img.shields.io/badge/iOS-16%2B-blue.svg" alt="iOS 16+">
  <img src="https://img.shields.io/badge/Swift-6-F05138.svg" alt="Swift 6">
  <img src="https://img.shields.io/badge/dependencies-none-brightgreen.svg" alt="No dependencies">
</p>

apti SDK is a lightweight Swift package that connects your iOS app to [apti](https://apti.work). It runs the whole subscription side of the app: loads products, sells and restores through StoreKit 2, tells you what the user has access to, and shows the flows you make in the apti console: onboardings, quizzes and paywalls, drawn natively. It registers each install as a profile and keeps its attribution and custom fields current, so every signed notification the App Store sends to apti names the install it belongs to.

The package has two libraries:

| Library | What it does |
| --- | --- |
| `Apti` | profile, access levels, products, purchases and restores, placements, attribution. No UI |
| `AptiUI` | draws the flows |

It's native, has no dependencies and is built for Swift 6 strict concurrency.

## Why apti?

- **One ledger behind every number.** apti checks the signature of every App Store notification first and keeps it exactly as it arrived. Subscription state, access and revenue are all worked out from that one history.
- **The whole cycle in one package.** Products, purchases, restores, renewals, refunds, access and paywalls: no other purchase SDK is needed.
- **Access that is there at once.** A purchase opens its access level on the device in the same moment, without waiting for the server, and stays open without a network.
- **Purchases that know their install.** The profile id doubles as the `appAccountToken`, so Apple's own notifications name the profile.
- **Attribution travels with the profile.** AppsFlyer conversion data is sent with it, once per change. The SDK asks Apple for the install's Apple Ads campaign itself and adds it.
- **Flows without a release.** What a placement shows, to whom and in which test, is decided in the console. The flow is loaded ahead of time and kept on the device, so it opens at once and without a network too.
- **Events by themselves.** Screens, taps, answers, paywalls and purchases of a flow reach apti with no code in the app.
- **Works next to another purchase SDK too.** Until you turn its own purchases on, apti never buys anything: it doesn't finish transactions, doesn't listen to `Transaction.updates` and doesn't call `AppStore.sync()`.
- **Nothing gets lost.** Every call returns at once. The work is written to disk first, survives relaunches and is retried until the server answers.
- **Quiet on the device.** No IDFA and no tracking prompt. API keys, profile ids, user ids, transactions, tokens and custom attribute values never reach the log. A privacy manifest is included.

## Installation

### Swift Package Manager

In Xcode, choose **File → Add Package Dependencies…**, paste this repository's URL and add the `Apti` library to your app target, and `AptiUI` if the app shows flows.

Or in `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/Anlapps/iOS-SDK.git", from: "0.3.0")
],
targets: [
    .target(name: "YourApp", dependencies: [
        .product(name: "Apti", package: "iOS-SDK"),
        .product(name: "AptiUI", package: "iOS-SDK")
    ])
]
```

## Quick start

You need your app's publishable key from apti: `pub_<app>_<32 hex>`. Here apti sells. If another SDK sells in your app, see [Next to another purchase SDK](#next-to-another-purchase-sdk).

### 1. Activate

First thing at launch, in `didFinishLaunching` or the `App`'s `init`: the SDK listens to the App Store from there on.

```swift
import Apti

Apti.delegate = subscriptions // see "Access"
Apti.activate(with: Apti.Configuration(apiKey: "pub_<app>_<32 hex>")
    .with(purchaseMode: .sdk)
    .with(productAccess: ["com.example.pro.yearly": "premium"]))
```

`productAccess` names the access level each product opens, as in the console. It's a safety net: a purchase then opens its access at once, even on a first launch without a network. What the console publishes comes first.

### 2. Sell

```swift
let products = try await Apti.getProducts(ids: ["com.example.pro.yearly", "com.example.pro.weekly"])

switch await Apti.makePurchase(products[0]) {
case .purchased: break          // the access is open already
case .pending: break            // Ask to Buy: it comes to the delegate once approved
case .cancelled: break
case .failed(let error): show(error)
}

switch await Apti.restorePurchases() {
case .restored, .cancelled: break
case .nothingToRestore: show("Nothing to restore")
case .failed(let error): show(error)
}
```

A product has the price as the store writes it, the period, the price per another period (`displayPrice(per: .week)`) and the introductory offer, `nil` when this user can't have it. Products of a paywall from the console come with its placement: see [Flows](#flows).

The SDK sets the `appAccountToken`, checks the signature, reports the transaction, finishes it and listens to `Transaction.updates` for everything that happens without the app.

### 3. Access

```swift
if try await Apti.hasAccess(to: "premium") { … }

let profile = try await Apti.getProfile()
profile.accessLevels["premium"]  // isActive, expiresAt, willRenew, isTrial, isInGracePeriod, productId
profile.subscriptions            // with their state: trial, active, grace, expired, refunded…
profile.oneTimePurchases
```

The delegate hears of every change by itself, on the main actor, and gets the known profile as soon as it is set:

```swift
final class Subscriptions: AptiDelegate {
    func didLoadLatestProfile(_ profile: Apti.Profile) {
        isPremium = profile.hasAccess(to: "premium")
    }
}
```

| `AptiDelegate` | When |
| --- | --- |
| `didLoadLatestProfile` | the profile is known or changed: a purchase, a renewal, an end, a refund, a sign-in |
| `didReceivePromotedPurchase` | a promoted purchase was tapped in the App Store; buys it unless you do something else |
| `didReceiveTransaction` | a transaction that didn't come from `makePurchase`, for what only the app can give, such as coins |

Whether a user has access is decided by the server, and by the device's own App Store transactions until the server has seen them. `getProfile` throws when neither can say: a first launch without a network by someone who has bought nothing on this device. Keep what you knew then.

### 4. Send attribution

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

#### Other SDKs' ids

Give the SDK the ids other services know the install by, under the keys of Adapty's `setIntegrationIdentifier`. With Firebase's app instance id the server sends the install's purchases, trials and refunds to Firebase and Google Analytics, when that integration is on for the app in the console:

```swift
FirebaseApp.configure()
Apti.setIntegrationIdentifier(
    .firebaseAppInstanceId(Analytics.appInstanceID()),   // nil without consent: the key is removed
    .appsflyerId(AppsFlyerLib.shared().getAppsFlyerUID())
)
```

- Call it at every launch, once each SDK is configured. Calls made before `activate` wait for it.
- The ids go in the profile's custom attributes, next to yours, and count toward their 30 keys. The SDK keeps them between launches, sends them with every launch's registration and again when one changes, and retries until the server has them.
- They belong to the install: after `identify` or `logout` they go on with the new profile. Your own custom attributes stay with the old one.
- `nil` or an empty id removes its key, so pass what the SDK gave as it is.
- The keys are Adapty's: `adjustDeviceId`, `airbridgeDeviceId`, `amplitudeUserId`, `amplitudeDeviceId`, `appmetricaDeviceId`, `appmetricaProfileId`, `appsflyerId`, `branchId`, `facebookAnonymousId`, `firebaseAppInstanceId`, `mixpanelUserId`, `oneSignalSubscriptionId`, `oneSignalPlayerId`, `posthogDistinctUserId`, `pushwooshHWID`, `tenjinAnalyticsInstallationId`. Another service's: `Apti.IntegrationIdentifier(key: "my_sdk_id", value: id)`. The server keeps every id; it sends events to Firebase and Google Analytics only.
- Once the server sends purchases to Google, don't log them from the app as well (`Analytics.logTransaction`, a `purchase` event), and don't leave another service sending them: revenue would count twice.

### 5. Sign in, if the app has accounts

```swift
try await Apti.identify("user-42") // safe at every launch
try await Apti.logout()
```

A user who already has a profile from another device gets that one: `Apti.profileId` changes, and what this device bought before the sign-in moves to them. After `logout` the device goes on with a new profile without access.

Only `identify` signs a user in: a `customerUserId` set with `updateProfile` is a note, and `logout` with nobody signed in changes nothing. After a reinstall the device keeps its profile but not the sign-in, so call `identify` at every launch while the user is signed in.

## Flows

A placement is a place in your app, such as `onboarding`. The console decides what each user gets there.

### Show a flow

```swift
import Apti
import AptiUI

// At launch, right after activate: what these placements show is on the device before it is needed.
Apti.preloadPlacements(["onboarding", "main"])

let placement = try await Apti.getPlacement("onboarding")
switch placement.content {
case .flow:
    let configuration = try await AptiUI.getFlowConfiguration(for: placement)
    present(AptiUI.flowController(with: configuration, delegate: self), animated: true)
case .customPaywall(let paywall):
    showOwnPaywall(products: try await Apti.getProducts(for: placement), config: paywall.remoteConfig)
case .none:
    break // Nothing for this user here.
}
```

In SwiftUI, `AptiFlowView` shows a configuration inside your own cover, and `.aptiFlow($configuration, …)` presents it over the whole screen and takes it away at the end.

A flow follows the device's language, or the one passed as `locale`. When a flow ends, the controller dismisses itself; implement `didFinish` to decide that yourself.

| `AptiFlowControllerDelegate` | When |
| --- | --- |
| `didSend event` | every event of the flow, already on its way to apti: for your own analytics |
| `didStartPurchase`, `didFinishPurchase`, `didFinishRestore` | around the store; the flow tells the user how it went by itself |
| `open url` | a link was tapped; opens it unless you do |
| `didFinish result` | the flow is over: `.completed` or `.closed`, both with the user's `answers` |

`controller.answers` has the answers given so far, for example at each `screen_view`.

Products the App Store did not return in time are asked for again while the flow is shown, 0.5, 1, 2, 4 and 8 seconds apart. Those that come are drawn at once, and the screen's `paywall_shown` is sent then. Until then, an element that reads a missing product is not drawn: its conditions don't hold, `ne` included, as in the console's preview.

The pictures of the screens one tap away, video posters among them, are read while the screen before them is shown, so the next screen opens with them.

### Who buys in a flow

**The SDK itself** in `.sdk` mode: leave `purchaseHandler` out. `didFinishPurchase` tells you how it went.

**Another purchase SDK** (the default mode, `.app`). Pass a `PurchaseHandler`; the flow calls it, shows the progress and the result, and sends the events:

```swift
struct Store: Apti.PurchaseHandler {
    func purchase(_ product: Apti.Product) async -> Apti.PurchaseOutcome {
        do {
            let result = try await Adapty.makePurchase(product: adaptyProduct(product.id))
            if result.isPurchaseCancelled { return .cancelled }
            if result.isPurchasePending { return .pending }
            return .purchased(result.signedTransaction)
        } catch { return .failed(error) }
    }

    func restore() async -> Apti.RestoreOutcome { … }
}
```

### Your own paywall

For a `customPaywall` placement you draw the screen. Tell apti when it is shown and buy through the SDK, so its events are complete:

```swift
Apti.logShowPaywall(placement)
let outcome = await Apti.makePurchase(product, in: placement) // and `handler: store` in .app mode
```

### Remote config and A/B tests

Every placement may have a remote config, whatever it shows, a flow or nothing included:

```swift
struct Switches: Decodable { var showOnboarding: Bool? }
let switches = try placement.remoteConfig(as: Switches.self) // or placement.remoteConfig["showOnboarding"]
```

`placement.ruleId` and `placement.variantId` name the audience's rule and the variant this user got, for your own analytics.

### Without a network

What a placement showed last is kept on the device. For the very first launch, put the fallback file from the console into the app and update it with every release:

```swift
Apti.setFallback(fileURL: Bundle.main.url(forResource: "apti_fallback", withExtension: "json")!)
```

The SDK looks in this order: what it asked for a moment ago, the server, what the placement showed last, the published settings kept on the device, the fallback file. `getPlacement` throws only when none of them has anything. The wait for the server is set in the console; `loadTimeout` changes it for one call. While the server is awaited, the flow the published settings on the device give the placement is downloaded, so a server too late for the wait still leaves that flow to show.

The very first launch without a network has nothing but the fallback file: nothing published is on the device yet, and the server decides only for a registered profile.

## Next to another purchase SDK

In the default mode, `.app`, your purchase SDK sells and decides access, and apti keeps the ledger. The example uses Adapty 4; any other works the same way.

**Activate apti first:**

```swift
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

**Report purchases and restores:**

```swift
let result = try await Adapty.makePurchase(product: product)
if let signed = result.signedTransaction {
    Apti.reportPurchase(signed)
}
// or Apti.reportPurchase(jws: jwsTransaction) when only the JWS string is at hand

_ = try await Adapty.restorePurchases()
Apti.reportRestore()
```

**Link the Adapty profile** (optional), to reconcile the numbers in both:

```swift
if let adaptyProfileId = try? await Adapty.getProfile().profileId {
    Apti.updateProfile(Apti.ProfileParameters()
        .with(customAttribute: .string(adaptyProfileId), forKey: "adapty_profile_id"))
}
```

### Leaving it

When apti is to sell instead, take the other SDK out and turn `.sdk` on in the same version: two SDKs must not finish the same transactions.

| Adapty | apti |
| --- | --- |
| `Adapty.activate` | `Apti.activate` with `purchaseMode: .sdk` |
| `getFlow` / `getPaywall`, `getPaywallProducts` | `getPlacement`, `getProducts(for:)` |
| `makePurchase`, `restorePurchases` | the same names |
| `getProfile`, `AdaptyDelegate.didLoadLatestProfile` | the same names; `accessLevels["premium"]?.isActive` too |
| `identify`, `logout`, `updateProfile`, `updateAttribution`, `setIntegrationIdentifier` | the same names |
| `logShowFlow` / `logShowPaywall` | `logShowPaywall`, only for a paywall you draw |
| `AdaptyUI` | `AptiUI` |

- **Users keep what they bought.** The SDK reads the App Store's own transactions, so an existing subscriber has access at the first launch of the new version, with nothing to restore. Access given by hand in the other service's console isn't in the App Store and doesn't come over.
- **Set up first:** the products and their access levels in the console, and `productAccess` in the app.
- **Integrations** the other service ran from its server (purchase events to analytics and ad networks) end with it. Move them before you ship. apti sends purchases to Firebase and Google Analytics itself, with the app instance id from `setIntegrationIdentifier`.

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

A value over a limit isn't sent, and a warning goes to the log. For signing in use `identify`, which also brings the user's existing profile; `customerUserId` here only writes the id down.

## Configuration

Every `with` returns a changed copy, as in `AdaptyConfiguration`.

| Method | Default | What it does |
| --- | --- | --- |
| `with(serverURL:)` | `https://apti.work/v1` | another `/v1` base, for example your own domain |
| `with(cdnURL:)` | apti's CDN | where the published flows and their files are |
| `with(purchaseMode:)` | `.app` | who buys: `.app`, your purchase SDK, or `.sdk`, the SDK through StoreKit 2 |
| `with(productAccess:)` | none | the access level each product opens, until the console says it |
| `with(existingProfileId:)` | none | reads the profile id an earlier integration stored; see below |
| `with(installDate:)` | `nil` | your own install date |
| `with(appleSearchAdsTokenCollection:)` | `true` | whether to read the Apple Search Ads token and ask Apple for the install's Apple Ads campaign |
| `with(logLevel:)` | `.warning` | the lowest level written to the system log |
| `with(unreleasedFlows:)` | `false` | whether the sandbox also shows flows published for an SDK that is not released yet; for a build with that SDK, never in production |

The install date is taken in this order: `installDate` from the configuration, then `AppTransaction.originalPurchaseDate` (so shipping the SDK to an app with existing users doesn't look like a wave of new installs), then the first launch with the SDK. The server fixes it at the profile's first registration, so only that one waits for `AppTransaction`, and for at most 1 second: placements wait for the registration.

The environment, sandbox or production, is `AppTransaction`'s once it answered, and until then the build's: debug and simulator builds, TestFlight builds (`sandboxReceipt`) and builds that carry a provisioning profile (Xcode, ad hoc and enterprise; the App Store removes it) are sandbox.

### The log

In a debug build, turn the log up to `.debug`. Each step is then in Xcode's console and in Console.app, subsystem `apti.sdk`, so you can see whether a show was counted without opening the console:

```swift
var configuration = Apti.Configuration(apiKey: key)
#if DEBUG
configuration = configuration.with(logLevel: .debug)
#endif
Apti.activate(with: configuration)
```

| Level | What it adds |
| --- | --- |
| `.error` | what was lost: a request the server refused, a body it could not take |
| `.warning` | what needs a look: a placement that could not be loaded, an invalid placement key, products the App Store did not return, a value over a limit, transactions or events the server refused |
| `.info` | each step that went through: the activation, the profile and the purchases the server took, what each placement shows and where that came from, the events the server took, each purchase and restore, sign-ins and sign-outs, the access levels when they change, and what waits for the network |
| `.debug` | each event as it is queued, preloads and the published manifest |

A launch, a paywall and a purchase at `.debug`:

```
Activated: SDK 0.3.0; the SDK buys and restores
The server took the profile with custom attributes: adapty_profile_id, firebase_app_instance_id; the Apple Ads token
Preloading onboarding, main
The flows' manifest for sandbox was read: 2 placements
Placement main: a flow, version 5d0a4c0e-2f6b-4d0a-8a43-0e5b6c1d2a90, variant yearly_first, from the server in 140 ms
Event screen_view in main, screen plans is queued
Event paywall_shown in main, screen plans is queued
The server took 2 events: screen_view in main, paywall_shown in main
Purchase of com.example.pro.yearly: purchased
The server took 1 transaction of a purchase
Access: premium until 2027-12-24T10:00:00Z
```

"The server took … events" means the events are stored and counted. The log never names the key, the profile, the user, a transaction, a token or an attribute's value: to find the profile in the console, print `Apti.profileId` in your own debug code.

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

- **Registration** runs at every launch and after `updateProfile` or `updateAttribution`. Calls within 2 seconds of each other become one request, and registration always goes before reports. A registration that would tell the server nothing new is not sent. The install's facts, the device's and the Apple Ads token are read side by side; the token is waited for at most 0.5 seconds, and the next registration carries it if it is late.
- **Decisions** the server made for placements are kept for the time it says. After an answer about the profile they are asked for again only when it changed what audiences read: the store country, the locale, the sign-in, the access levels, or a custom attribute an audience of the published settings reads.
- **The published settings** are read at launch, when a decision names a newer publication, and when a kept decision is shown and they were read more than 5 minutes ago.
- **Apple Ads** is looked up at launch until Apple answers. While Apple has no record yet, the SDK asks three times, 5 seconds apart, then again on the next launch. After five launches without a record it stops asking. If AppsFlyer data was sent by an earlier SDK version, the Apple fields are added with AppsFlyer's next callback, so they never replace it.
- **Transactions from an Xcode StoreKit configuration** open their access on the device and are never sent: the server can't verify them. Test the server's side in the sandbox or TestFlight.
- **Access** is asked of the server at launch, after a purchase, when a level ends and when the app comes back, and kept on the device. A purchase the server hasn't seen yet counts from the first moment.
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
- the ids other SDKs gave the install, passed with `setIntegrationIdentifier`;
- signed App Store transactions.

What it sends about a flow: the screens seen, the buttons tapped, the paywalls shown, purchases and restores, and, when a flow is completed, the answers the user gave, text typed into its fields included. If a flow asks for a name or other personal data, say so in the app's own privacy answers.

Besides apti and its CDN, the SDK calls only Apple's attribution API (`api-adservices.apple.com`), and sends it nothing but the AdServices token. It doesn't read the IDFA and doesn't ask for tracking permission. `PrivacyInfo.xcprivacy` declares device ID, purchase history, product interaction and advertising data, all for analytics, none linked to the user or used for tracking.

What it keeps on the device:

| Where | What |
| --- | --- |
| Keychain, service `<bundle id>.apti` | the profile id and the first launch date; `AfterFirstUnlock`, not synced |
| `Application Support/<bundle id>/apti/state.json` | the report queue, fields the server hasn't accepted yet, what has already been sent, and Apple's attribution answer |
| `Application Support/<bundle id>/apti/flows/` | the last known access, what the placements showed, events not sent yet |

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
