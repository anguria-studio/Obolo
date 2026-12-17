<p align="center">
  <img src="docs/images/obolo-icon.png" width="96" height="96" alt="">
</p>

<h1 align="center">Obolo</h1>

<p align="center">
  A simple subscription tracker for macOS. With cool charts.<br>
  See what you spend each month and which payment comes next.
</p>

<p align="center">
  <a href="#try-obolo">Try Obolo</a> · <a href="#your-data">Your data</a> · <a href="#development">Development</a>
</p>

<p align="center">
  <a href="https://github.com/anguria-studio/Obolo/releases/latest"><img src="https://img.shields.io/github/v/release/anguria-studio/Obolo?label=release&amp;color=8a5fa8&amp;style=flat" alt="Latest Obolo release"></a>
  <a href="https://github.com/anguria-studio/Obolo/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/anguria-studio/Obolo/ci.yml?branch=main&amp;label=CI&amp;style=flat" alt="CI status on main"></a>
  <a href="https://github.com/anguria-studio/Obolo/releases/latest"><img src="https://img.shields.io/badge/Apple-notarized-black?style=flat&amp;logo=apple" alt="Apple-notarized direct download"></a>
  <a href="#try-obolo"><img src="https://img.shields.io/badge/macOS-15%2B%20Apple%20silicon%20or%20Intel-black?style=flat" alt="macOS 15 or later on Apple silicon or Intel"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-8a5fa8?style=flat" alt="MIT license"></a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/home-dark.png">
    <img src="docs/images/home-light.png" width="560" alt="Obolo’s Home screen with sample subscriptions. Monthly spending totals €129.41, with €23.40 in payments still due in August.">
  </picture>
</p>

## What you can track

- **Spending.** Compare costs by category or subscription. The Months view shows when annual renewals push spending up.
- **Renewals.** Pick a day to see what renews. Right-click a day or use its menu to open a subscription. Set reminders or add payments to Apple Calendar. Each price period has its own calendar events.
- **Price changes.** Record the first charge at a new price. A mid-cycle change moves future renewals to that day. Earlier payments keep their dates and currencies. A “Current price since” date on its own never creates payments.
- **Multiple currencies.** Keep original prices, compare totals in your chosen currency and see which subscriptions lack an exchange rate.

The menu bar can show your monthly total or your next payment. In Shortcuts, use **Show Next Renewal**, **Open Upcoming Subscriptions**, or **Add Subscription**.

## Try Obolo

Obolo runs on Apple silicon and Intel Macs with **macOS 15 Sequoia or later**. Download the disk image from the [latest release](https://github.com/anguria-studio/Obolo/releases/latest), open it, and drag **Obolo** into **Applications**.

You can also install Obolo with Homebrew.

```sh
brew install --cask anguria-studio/tap/obolo
```

To explore an example, drop the [sample CSV](Design/fixtures/sample.csv) onto the Obolo window. Review the rows in the import preview before adding them. In **Home**, select **Subscriptions** and click a name to see its renewal date and price history.

## Your data

Obolo saves your library on your Mac. It requires no Obolo account and collects no telemetry. See the [privacy policy](https://anguria.studio/obolo/privacy/) for what leaves your Mac and how to manage your data.

| Feature | How it uses your data |
| --- | --- |
| iCloud sync | Opt in to sync subscriptions, categories, manual exchange rates, subscription logo images and selected settings through your private iCloud database. Turning off sync keeps both copies. |
| Service logos | **Fetch logos** in Settings → General is this Mac’s switch for every logo request. It starts off in the Mac App Store build and on in GitHub and Homebrew builds. While it is on, Obolo can contact a subscription’s website and its icon hosts. GitHub and Homebrew builds also prefetch public catalog icons by default, and import result lookups are opt-in. Settings → General controls both and the Google fallback. The Mac App Store build skips all three. |
| Exchange rates | Automatic updates send currency codes to Frankfurter. You can also enter rates by hand. |
| Export and backup | Export a CSV for a spreadsheet. A JSON backup includes subscriptions, categories, rates and settings. Logo images live separately. |
| App updates | The direct-download edition checks GitHub for new versions automatically and asks before installing. In Settings → Updates, you can turn automatic checks off or choose **Check Now**. The Mac App Store handles updates for its edition. |

## Development

### Where to find things

| Folder | Contents |
| --- | --- |
| [Apps/Mac](Apps/Mac) | Mac window, menu bar, preferences and import interface. The app tests live in [Tests](Apps/Mac/Tests) and the separate Obolo Import Tests scheme uses [ImportTests](Apps/Mac/ImportTests). |
| [Apps/iPhone](Apps/iPhone) | iPhone screens and integration code. [Tests](Apps/iPhone/Tests) checks the logic on macOS. [UITests](Apps/iPhone/UITests) drives the app in the simulator. |
| [Packages/Core](Packages/Core) | Billing, renewal schedules, storage and subscription editing rules. |
| [Packages/Import](Packages/Import) | Import engine for mail, receipts and statements. Both packages have their own Swift tests. |
| [Shared](Shared) | Services, sync, drawing code, fonts and app icon used by both apps. |
| [Tools](Tools) | [SyncValidation](Tools/SyncValidation) is a separate iPhone app for [two-device sync checks](docs/iphone-sync-validation.md). [CompareBackups](Tools/CompareBackups) compares exported libraries. |
| [Scripts](Scripts) | Build, test and distribution scripts. The Python test verifies signed Mac updates using disposable files. |

Each app keeps its Swift files in **Sources** and platform-specific assets in **Resources**. For example, the iPhone subscription form has [rules](Apps/iPhone/Sources/Form/FormRules.swift), [unit tests](Apps/iPhone/Tests/FormRulesTests.swift) and [UI tests](Apps/iPhone/UITests/FormUITests.swift).

### Mac app

Building the app requires XcodeGen and Xcode with the macOS 26 SDK or later. On Sequoia, use Xcode 26.3 on macOS 15.6 or later. From the repository root, generate the project and open it in Xcode.

```sh
brew install xcodegen
xcodegen generate
open Obolo.xcodeproj
```

Choose the **Obolo** scheme and press **⌘R**. For signed builds, copy [the example](Configuration/LocalSigning.xcconfig.example) to `Configuration/LocalSigning.xcconfig` and enter your team ID. A signed run requires a development profile for the app ID `studio.anguria.obolo`, its App Group `group.studio.anguria.obolo` and its CloudKit container `iCloud.studio.anguria.obolo`. Edit build settings in [project.yml](project.yml), which XcodeGen uses to create the Xcode project.

### iPhone app

The iPhone app in `Apps/iPhone/` requires iOS 26 or later and keeps its library in Application Support. Generate its project and run the **OboloiPhone** scheme on an iPhone simulator or device.

```sh
xcodegen generate --spec project-iphone.yml
open OboloiPhone.xcodeproj
```

On an empty Home screen, select **Turn on** beside **Sync with iCloud** and confirm **Start Sync**. Each device makes a local safety backup first. You can also start sync in Settings. Release and TestFlight builds use the Mac’s private `OboloData` zone. Sign the iPhone app with CloudKit for `iCloud.studio.anguria.obolo` and push notifications, and deploy the schema to Production before distribution. Debug builds use the separate Development zone `OboloPhoneDev` and a separate sync opt-in.

For reminders, the phone queues the next 60 notifications and asks iOS for background time to refill them from the saved library. Opening Obolo also refreshes the schedule. If iOS delays background refresh long enough, queued reminders can run out.

The iPhone model tests use temporary libraries on macOS. The UI tests run the app with fixtures on a simulator. Use the ID of an available iPhone running iOS 26 or later in the second command.

```sh
xcodebuild -project OboloiPhone.xcodeproj -scheme OboloiPhoneTests \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
xcrun simctl list devices available
xcodebuild -project OboloiPhone.xcodeproj -scheme OboloiPhoneUITests \
  -destination 'id=<simulator-UDID>' -testLanguage en -testRegion GB test
```

### Run the Mac and package tests

The following suites run without signing credentials. The app tests run without opening Obolo or reading your library.

```sh
swift test --package-path Packages/Core
swift test --package-path Packages/Import
swift test --package-path Tools/CompareBackups
xcodebuild -project Obolo.xcodeproj -scheme Obolo \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
xcodebuild -project Obolo.xcodeproj -scheme 'Obolo Import Tests' \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
```

[CI](.github/workflows/ci.yml) runs Core and Mac app tests on macOS 15 and 26. The iPhone job builds for Release, runs the model tests on macOS, compiles the full UI test target and runs selected UI tests on an iOS simulator. Separate jobs archive both Mac distribution editions without signing.

<details>
<summary>Maintainer commands</summary>

To check the iOS build locally, run this from the repository root with the iOS simulator SDK installed.

```sh
(cd Packages/Core && xcodebuild -scheme OboloCore -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build)
```

If you change the CSV export format, regenerate the sample and review its diff.

```sh
(cd Packages/Core && OBOLO_REGENERATE_FIXTURES=1 swift test --filter sampleFixtureIsCurrent)
```

To package a signed development build, run these scripts in order. See the [distribution guide](docs/distribution.md) for Developer ID and Mac App Store archives.

```sh
Scripts/build-release.sh
Scripts/make-dmg.sh
```

</details>

## Credits

Obolo’s design draws heavily on the work of **Maxim Kuznetsov**. [@disarto_max on X](https://x.com/disarto_max)

## License

Obolo uses the [MIT License](LICENSE). The bundled Geist and Geist Mono fonts have their own [SIL Open Font License](Shared/Resources/Fonts/Geist-OFL.txt). The direct-download edition includes [Sparkle and its notices](licenses/Sparkle.txt).
