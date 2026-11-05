## 1.0.10-beta
- CocoaPods: CocoaPods Trunk became read-only on 2 December 2026, so this and later versions are published to the [AppsOnAir specs repo](https://github.com/apps-on-air/cocoapods-specs). Add `source 'https://github.com/apps-on-air/cocoapods-specs.git'` and `source 'https://cdn.cocoapods.org/'` to the top of your `Podfile`, then run `pod install --repo-update`. No SDK code changes; Swift Package Manager users need no changes.
- Supports iOS 27 and Xcode 27. The minimum is still iOS 15. CocoaPods users building with Xcode 27 need a `post_install` step (see README → CocoaPods → Xcode 27).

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