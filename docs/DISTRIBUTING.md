# Getting the app onto another iPhone

The repository is source. The build in the project is signed with a free development profile for one iPhone only and expires 2026-12-22, so it cannot be installed on another phone as-is. The options below depend on who holds an Apple Developer account and what the friend has available.

The app also needs **the friend's own Hume Band** (J2208 / 2301B / X3B). The repo/app does not include a band, and the app cannot use someone else's band remotely unless the friend runs their own collector (optional).

## Option A — Friend builds it with their own Apple ID

This is the cheapest path and works with a free Apple ID for the friend's own device. It requires a Mac with Xcode (or a cloud macOS build) and an Apple ID.

1. Friend downloads/clones the repo.
2. Install Xcode 26.x (the project uses Swift 6.2 tools; tested with Xcode 26.3) and accept the licenses.
3. Open `ios/Hume.xcodeproj`.
4. Select the **Hume** target → **Signing & Capabilities** → enable **Automatically manage signing** → choose the friend's team. If they have no team, Xcode can create a free personal team.
5. Change the **Bundle Identifier** to a unique one, e.g. `com.theirname.hume`. The repo's default (`com.elrik.hume`) and team belong to the original account; using them with another team/device is not correct.
6. Connect the friend's iPhone, enable **Developer Mode** if prompted, trust the developer certificate, select the device, and press **Run**. Free development profiles may expire in about a week; when the app stops opening, rebuild/reinstall from Xcode (or use a paid account for one-year profiles).
7. The friend needs iOS 18+ (the repo's deployment target; it was built/tested on iOS 27.2). If their iPhone is older, lower the deployment target in Xcode (Debug/Release) and rebuild/test; the app may use newer APIs/behaviors.

If the friend has no Mac, they need a cloud macOS build service or the account holder must build/ship the app (Options B/C). The repo's `ios/scripts/build-ios.sh` can build from a CLI with `DESTINATION`, `DEVELOPMENT_TEAM`, and `PRODUCT_BUNDLE_IDENTIFIER` overrides, but signing/provisioning still needs an Apple team/device.

## Option B — Paid Apple Developer Program + TestFlight/Ad Hoc

This is the proper one-step install path. It requires a paid Apple Developer Program account ($99/year) and an App Store Connect app record (for TestFlight). The repo does not include signing certificates/profiles; the account holder does the archive/export/upload.

### TestFlight (easier for the friend)

1. Enroll in the Apple Developer Program and create an app record in App Store Connect using the app's bundle ID (if the account is the original account, `com.elrik.hume`; if the friend builds with their own account, use their bundle ID).
2. In Xcode, select the **Hume** target, choose the account team, set a unique bundle ID if needed, and archive the app (**Product → Archive**). Use the Organizer to distribute/upload the build to App Store Connect.
3. Add the friend as a tester (internal if they are in your team; external otherwise) and share the TestFlight link. The friend installs the TestFlight app, opens the link, and installs Hume. External builds may require a brief beta review; the build appears after processing.
4. The friend needs iOS 18+ and their own Hume Band. TestFlight updates replace the build; the app data is per-install.

### Ad Hoc (no App Store review, but device registration)

1. Paid account; register the friend's device UDID in the Apple Developer portal (the friend can obtain it via their device/a registration tool; modern iOS does not show it easily). Create/use an ad-hoc provisioning profile that includes that device.
2. Archive/export the app with an ad-hoc signing identity/profile (`xcodebuild archive` + `xcodebuild -exportArchive` with an Export Ad Hoc plist, or Xcode's distribute flow). This produces an `.ipa`.
3. Send the `.ipa`/install link to the friend. They install it (Safari/AirDrive/a file manager) and may need to trust the developer profile in **Settings → General → VPN & Device Management**. The device must be registered and the profile valid; ad-hoc profiles expire (typically about a year) and need re-signing/re-registration when they do.
4. TestFlight is usually less fiddly than Ad Hoc for one friend; Ad Hoc is useful when you can't use TestFlight/external testing.

The app's bundle ID/team: if the paid account is the original account, `com.elrik.hume`/its team can be used; if the friend builds with their own account, change both to their bundle ID/team. The app's local data/collector URL/token are independent of the bundle ID.

## Option C — Free account only / sideloading

With the current free development profile, the account holder can build/run on their own devices (the included profile is limited to one iPhone and expires 2026-12-22), but cannot install that build on the friend's phone. Options:

- The friend builds Option A on their own device with their own free Apple ID.
- A sideloading tool (AltStore, Sideloadly, etc.) with the friend's own Apple ID can sign/re-sign an `.ipa` for their own device. This requires a computer/device, the friend's Apple ID, and re-signing about every 7 days (refresh), and it is not a public distribution channel. The repo has no prebuilt signed `.ipa`; the friend/account holder builds or exports one. Check the tool's terms/limits and Apple's rules; this is not the recommended path for sharing an app with someone else.
- TestFlight/Ad Hoc need a paid account; there is no free equivalent for installing someone else's build on their phone.

## What to tell the friend

- Send the repo link and tell them to read this `README.md` and, if they're building, this file.
- They need iOS 18+, their own Hume Band (J2208/2301B/X3B), and Bluetooth. The app doesn't include a band.
- If you provide a TestFlight/Ad Hoc link, that is the install path; the repo is the source/duplicatable copy.
- If they build, they must change the bundle ID/team to their own and use their own signing credentials. The repo's default identifiers belong to the original account.
- Keep the collector token private; the repo excludes it. If the friend runs their own collector, they generate their own token; if they use Direct BLE, they don't need one.

## Minimum OS/hardware

- iOS 18+ (deployment target; built/tested on iOS 27.2). The HumeCore package declares iOS 17, but the app target is 18.
- Hume Band J2208/2301B/X3B ("Hume Band V2"); Bluetooth on; the band charged/in range.
- Optional Mac/Linux collector with Bluetooth for Collector mode; not needed for Direct BLE.
- The app is not medical advice; blood pressure is a cuffless optical estimate, not a cuff measurement.