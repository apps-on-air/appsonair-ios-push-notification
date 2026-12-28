## Unreleased
- In-app messages, matching the Android SDK: banners, centred cards and full-screen messages from the AppsOnAir console, with triggers, segments, scheduling, frequency limits, test previews and analytics.
- New `AppPushService.InAppMessages` / `AOAInAppMessages` API: `paused`, `addTrigger(s)` / `removeTrigger(s)` / `clearTriggers`, `add/removeLifecycleListener`, `add/removeClickListener`, `setUrlHandler`, `setLocationPermissionHandler`.
- **Breaking** (pre-release IAM API): `setListener` / `InAppListener` / `AOAIamListener` are replaced by the lifecycle and click listeners; `InAppError` and `iamDidError` are removed, and IAM errors now arrive through `PushListener.onError` with the new codes `iamFetchFailed`, `iamRenderTimeout`, `iamRenderFailed`, `iamActionRejected` and `iamUnsupportedMessage`; `addTrigger(name:value:)` is now `addTrigger(_:value:)`; the URL handler receives the click result.
- Every SDK request now sends `X-Iam-Bridge-Version`.
- In-app messages show much faster. Each message used to get a new WebView, and WebKit started a new content process for it (about 2 s in the simulator). The WebView is now kept after a message closes and reused for the next one (35–45 ms), and while IAM is on the SDK starts WebKit in a spare WebView shortly after launch, so the first message doesn't wait either; an app that adds an in-app lifecycle or click listener gets the spare WebView too, even before the backend turns IAM on. A reused WebView is now blanked between messages; its blank page used to be blocked.
- In-app message pages get the safe area as CSS variables on `<html>`, `--aoa-safe-top`, `--aoa-safe-right`, `--aoa-safe-bottom` and `--aoa-safe-left` (px, kept current on rotation and resize), so a full-screen page can pad itself with `calc(var(--aoa-safe-right) + 8px)` and no script. The sample full-screen message uses them; it used to ignore the side insets, which put its close button under the status bar on iPhone Duo's outer screen and in landscape.
- A message paused, ended or deleted in the console no longer flashes up at app open from the saved copy: when the saved messages file is over 30 s old, nothing but a test preview shows until the CDN confirms it (one HEAD) or the newer file is downloaded, for at most 4 s. A message on screen that a newer file no longer has closes with `EXPIRED`; an edited one stays up (as on Android).
- No built-in CDN: nothing is fetched until the registration or session response sends `cdnDomains` (the `blob.appsonair.com` fallback and its first-launch prefetch are gone). A CDN domain may now carry a path prefix, such as `appsonair-local.b-cdn.net/app-details`; files are fetched from `https://{domain}/{appId}/…`.
- Debug builds can point at another AppsOnAir server with `AppsOnAirPushBaseURL` in Info.plist (an https URL, such as `https://push.dev.appsonair.com/`). Release builds ignore it and always use production.
- New `AppPushService.Debug.showInAppMessage(_:)` / `[AOAPushDebug showInAppMessage:]`: shows an in-app message built by the app as a test preview, for trying out templates without the console (as on Android).
- The example app now matches the Android example: one screen with inputs for every user call and an on-screen log, and an in-app messages screen with sample messages for each layout, triggers, pause and a URL handler. It also has a full-screen location prompt sample (a LOCATION_PROMPT action), and links CoreLocation so that action can ask.

## 1.0.9-beta
- Bumped minimum `AppsOnAir-Core` dependency to `1.3.0` in both SPM (`Package.swift`) and CocoaPods (`AppsOnAir-AppPush.podspec`).

## 1.0.8-beta
- Fixed a crash on launch (`EXC_BAD_ACCESS`) in apps whose AppDelegate doesn't implement every APNs callback, e.g. React Native. Introduced in 1.0.7-beta.
- The `sound` payload key can omit the file extension, as on Android: `"pop"` plays `pop.wav`. A sound that isn't found plays the default sound.

## 1.0.7-beta
- Default log level is now `.warn`, so errors and warnings always reach the console. Set it without code via the Info.plist key `AppsOnAirLogLevel`.
- New `apnsCallbackNotReceived` error when no APNs callback arrives after registering (e.g. another library proxies the AppDelegate).
- APNs tokens and AppsOnAir silent pushes now reach the SDK in apps using Firebase Auth or other AppDelegate proxies.

## 1.0.6-beta
- New `AppsOnAir-AppPush-ServiceExt` and `AppsOnAir-AppPush-ContentExt` pods for the notification extensions (modules match the SPM products). Fixes "Multiple commands produce AppsOnAir_AppPush.framework" on archive with `use_frameworks!`. The `ServiceExtension` / `ContentExtension` subspecs are deprecated.
- With swizzling on, AppsOnAir pushes now reach the SDK when another component owns the notification delegate (e.g. Notifee in React Native, a Flutter plugin, the host AppDelegate). No AppDelegate push code is needed.
- Foreground and tap handling process each notification once, even if the host also forwards it manually.
- APNs callbacks are hooked immediately at `initialize()` when the app delegate is already set.
- Silent AppsOnAir pushes are now reported as delivered, as on Android.

## 1.0.4-beta
- Minor SDK improvements.
- Minor Cross SDK improvements.

## 1.0.3-beta
- Minor SDK improvements.

## 1.0.2-beta
- Minor SDK improvements.

## 1.0.1-beta
- Minor SDK improvements.
- Email and Alias method integration.


## 1.0.0-beta
- Minor SDK improvements.

## 0.0.4-alpha
- SDK improvements.

* Minor NSE SDK improvements (Sound).
* Analytics integration.

## 0.0.2-alpha
* SDK improvements.
* Code of conduct file added.
* CocoaPods warning fixes.

## 0.0.1-alpha
* AppsOnAir Push Notification service. (Alpha Internal Release).