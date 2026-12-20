# BotLoft for iOS

A native SwiftUI app (iOS 17+) that keeps your personal AI agents in one place on your iPhone. It works on its own: no computer, no relay server and no BotLoft account.

## What it does

- **Agents**: Hark, Gemini Web, ChatGPT Dot, Meta Muse, plus web sessions for Grok, Antigravity and Cue.
- **Two ways to connect an agent**
  - **Web session**: the agent's own website inside a native shell, with its own isolated cookies.
  - **Direct**: a native chat that talks to the agent's service from the phone after you sign in once (Hark, Gemini Web, ChatGPT Dot, Meta Muse).
- **Rooms**: put several agents in one conversation. Auto mode lets them hand off to each other with `@mentions`; Manual mode asks the mentioned agents (or everyone, with `@all`) at the same time.
- **Roundtable**: ask every direct agent the same question, have one of them summarise, and let the others review the summary.

Direct modes rely on each service's private web protocols. They can stop working when a service changes, and the web session is always available as a fallback.

## Build and run

Requirements: macOS with a current Xcode (the CI builds with the latest stable Xcode).

1. Open `ios/BotLoft/BotLoft.xcodeproj`.
2. Select the **BotLoft** target, then **Signing & Capabilities**, and choose your team.
3. Run on an iPhone or an iOS 17+ simulator.

Unit tests:

```bash
cd ios/BotLoft
xcodebuild test -project BotLoft.xcodeproj -scheme BotLoft \
  -destination 'platform=iOS Simulator,name=<an installed iPhone simulator>' \
  CODE_SIGNING_ALLOWED=NO
```

GitHub Actions:

- **iOS tests** runs the unit tests on a simulator for every pull request that touches `ios/`.
- **iOS unsigned IPA** (manual) builds an unsigned Release IPA for sideloading.

`project.yml` describes the project for XcodeGen, but the committed `BotLoft.xcodeproj` is the one that is built, so new source files have to be added to both.

## Data and privacy

- Sign-in credentials for direct agents are stored in the iOS Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
- Chats, rooms and roundtables are stored on the device only.
- Each web session has its own website data store; deleting the session removes it.
- **Settings → Clear All Data** removes chats, rooms, roundtables, credentials, custom names and all web-session data.

## Localization

The interface follows the app language selected in iOS. English is the development language and fallback; Simplified Chinese is bundled alongside it. Third-party web pages, agent output and server messages keep their original language.

For app-owned copy, use `String(localized:)` and update both `Resources/en.lproj` and `Resources/zh-Hans.lproj`. Keep format placeholders consistent across languages. The camera permission prompt uses the `InfoPlist.strings` tables.
