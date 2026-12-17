# Validate iCloud sync on a Mac and iPhone

The iPhone test app and companion Mac build use Obolo’s CloudKit engine and record format. They sync the private zone `OboloValidation5b` in the Development environment of `iCloud.studio.anguria.obolo`. Each has its own local test library. The Mac build and the iPhone must use the **same iCloud Apple Account** for one to see the other’s rows. [Issue #38](https://github.com/anguria-studio/Obolo/issues/38)

## Run the model tests

The [validation app](../Tools/SyncValidation/Sources) has its own [tests](../Tools/SyncValidation/Tests). Run them on a Mac without launching either app or connecting to iCloud.

```sh
xcodegen generate --spec project-sync-validation.yml
xcodebuild -project OboloSyncValidation.xcodeproj -scheme OboloSyncValidationTests \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
```

## Install the pair

1. On the Mac, run `Scripts/build-sync-validation-mac.sh` from the repo root. Open the resulting `build/sync-validation-mac/Build/Products/Release/Obolo.app` in a separate macOS test user signed into the iPhone’s iCloud account. In **Settings → Data**, verify **Development test zone** reads **OboloValidation5b**. This identifies the companion build, including when another copy of Obolo is installed.
2. Connect an unlocked iPhone running iOS 26 or later and trust the Mac. Enable **Settings → Privacy & Security → Developer Mode** on the phone if Xcode requests it. The restart and on-device confirmation are part of enabling Developer Mode. [Apple’s Developer Mode instructions](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)
3. Run `xcodegen generate --spec project-sync-validation.yml` and open `OboloSyncValidation.xcodeproj` in Xcode. Choose the **OboloSyncValidation** scheme and the physical iPhone as the destination, then click **Run**. Set your development team in `Configuration/LocalSigning.xcconfig` using [the example](../Configuration/LocalSigning.xcconfig.example). If signing needs registration, let Xcode register the phone. The iPhone App ID is `studio.anguria.obolo.syncvalidation`. Its development profile must cover the phone and permit the existing Obolo CloudKit container and push notifications. [Apple’s device provisioning guide](https://developer.apple.com/documentation/xcode/distributing-your-app-to-registered-devices/)
4. Open **Obolo Sync Validation** on the phone. Start with sync off, both subscription lists empty, and an unused validation zone for this account. If the zone already contains rows from an earlier run, record that before starting. A fresh local install alone does not empty iCloud. Keep both apps in the foreground for the propagation checks.

## Run the checks

Record each observed result, both OS versions, build revision, time and any use of **Retry Sync**. For each step, wait until the receiving device shows the expected data before continuing.

| Check | Action | Expect |
| --- | --- | --- |
| Seed and cancel | Add **QA Alpha** at EUR 10/month on the Mac and **QA Beta** at EUR 20/month on the phone. Turn on sync on the Mac first and wait for **Up to date**. On the phone tap **Turn On Sync → Review First Sync**. Check the proposed additions, then **Cancel**. | Alpha stays only on the Mac, Beta stays only on the phone, and sync turns off on the phone. |
| Approve fresh changes | Re-enable sync on the phone and open the review. Change Alpha to EUR 11 on the Mac and let it upload. On the phone tap **Confirm** on the old review if available, then **Review Updated Changes**. Verify the revised price before confirming. | Both devices contain exactly one Alpha at EUR 11 and one Beta at EUR 20. The old approval cannot apply the earlier price. |
| Both directions | Change Alpha to EUR 12 on the Mac and Beta to EUR 21 on the phone. Create a temporary row on each device, wait for the other device to see it, then delete it on the device that created it. On the phone, tap a row to edit or delete it. | Both prices arrive on the other device. Both temporary rows disappear on both devices. |
| Offline and relaunch | Put the iPhone in Airplane Mode and verify Wi-Fi is also off. Change Beta to EUR 22, quit the phone app, and reopen it while still offline. Restore connectivity. | Before reconnecting, the phone shows EUR 22 and the Mac shows EUR 21. After reconnecting, both show EUR 22. Record an interrupted upload only if you observed a send begin before the disconnect. |
| Conflicting changes | Take the phone offline. Set Alpha to EUR 13 on the phone and EUR 14 on the Mac. Let the Mac upload, reconnect the phone, review both values, and choose **Keep iPhone Version**. Repeat with a temporary synced row, editing it on the offline phone and deleting it on the Mac. Let the deletion upload, reconnect the phone, and choose **Keep iCloud Version**. | Both show Alpha at EUR 13. The temporary row stays deleted and both conflict lists clear. |
| Account recovery | In the separate macOS test user, back up using **Settings → Data → Back up**. With the Mac app open, sign that user out of iCloud, check its sync status, and add **QA Recovery** at EUR 7. Sign the same account back in. Use **Continue** for account approval or **Try Again** for temporary unavailability. Review any first-sync proposal before applying. | The phone retains Alpha and Beta during the interruption. Both devices end with Alpha at EUR 13, Beta at EUR 22 and Recovery at EUR 7. Record which recovery path you actually saw. The iPhone stays signed in throughout. |

Quit and reopen both apps and check those three rows again. Export the phone’s **Export Local Library to Files** and the Mac’s **Settings → Data → Back up**. Bring both JSON files to the Mac and run the comparator:

```sh
swift run --package-path Tools/CompareBackups obolo-compare-backups "Mac.json" "iPhone.json"
```

A passing run has the expected rows on both devices after relaunch and returns exit code 0. The comparator checks synced record contents, including identities. Keep the JSON files private and report only the fixture results and any unresolved steps on #38.

## Physical run on 29 November 2026

The Mac and iPhone 15 both ran 27.2.1. Testing began on build revision `c144014` in the private Development zone `OboloValidation38` and continued over Wi-Fi. Signed diagnostic builds exercised the app models and shared adapter. Names and amounts below refer to disposable subscriptions.

| Check | Observed result |
| --- | --- |
| Cancel and review again | Cancelling retained Alpha on the Mac and Beta on the iPhone and turned off phone sync. Changing Alpha from EUR 10 to EUR 11 while the phone review was open required a fresh confirmation. |
| First merge and edits | After approval, the iPhone and iCloud held Alpha at EUR 11 and Beta at EUR 20. The Mac displayed only Alpha, even after an explicit sync-engine fetch. A later phone edit to Beta at EUR 21 triggered a push and reached the Mac automatically. The next Mac edit to Alpha at EUR 12 reached the phone. |
| Creates and deletions | A temporary Mac row appeared and disappeared on the iPhone. An iPhone-created row reached iCloud, but the Mac missed its creation and a later price change despite reporting **Up to date**. A diagnostic refresh that read the test zone directly and applied the results through the Mac merge code displayed the row. Its subsequent deletion on the phone also needed this refresh on the Mac. |
| Queued edit and interrupted upload | With the phone app’s CloudKit transport paused, Beta at EUR 22 and its pending edit survived a relaunch while the Mac retained EUR 21. After transport resumed, the app exited after iCloud saved the edit and before recording the acknowledgment locally. On relaunch it kept one Beta with the same ID and an empty queue. A server read and diagnostic Mac refresh confirmed EUR 22. Both device radios stayed online. |
| Conflicts | On the iPhone, choosing the local EUR 13 price over the Mac’s EUR 14 price updated iCloud. The Mac showed EUR 13 after a diagnostic refresh. Choosing the iCloud deletion for a row edited on the phone removed exactly that row and cleared the conflict. Exports then matched across all 15 synced records. |
| Loss of the test zone | At 19:05 CET, CloudKit acknowledged removal of the verified test zone. A separate read returned `zoneNotFound`. Both devices retained Alpha and Beta. Saving Recovery at EUR 7 on the Mac recreated the zone with **only Recovery**. The Mac incorrectly reported **Up to date** for all three local rows. |
| Restoration | After archiving the Mac document and journal, the diagnostic runner requested a fresh first sync from the retained library. Its review showed three local subscriptions, one in iCloud, and zero conflicts. After approval, a direct iCloud read showed Alpha at EUR 13, Beta at EUR 22 and Recovery at EUR 7. Both device exports matched across all 16 synced records. A second comparison after relaunching both apps, including the corrected iPhone build, also matched. |

The shared adapter now pauses for approval when CloudKit reports that an established zone is missing. A signed Mac regression runner supplied an established local sync history for a separate, never-created Development zone. One real CloudKit send returned `zoneNotFound`. The corrected adapter paused for approval, retained all three local record identities and the pending save, and left the zone absent. This exercised the error and pause without a second zone deletion. Automated tests cover pending deletions, a prior user deletion of a zone and the fresh-zone creation path.

## Remaining delivery checks for Release

The earlier run missed an iPhone change while the Mac reported **Up to date**. Later builds check for changes when the Mac wakes or comes forward. A successful foreground refresh alone does not establish that background delivery works.

Use the signed TestFlight app and a production-signed Mac build with the same disposable Apple Account, both in the private `OboloData` zone. The validation pair above and the Debug iPhone app use different zones. Use only disposable test subscriptions and record the build numbers, timestamps and actual changes on each device.

1. Keep the Mac active. Create, edit and delete a subscription on iPhone, waiting for each change to appear on Mac before the next action. Record whether each arrives without a diagnostic refresh, relaunch or focus change.
2. With reminders allowed on iPhone, send the app to the background without force-quitting it. Change a test payment on the Mac. Verify the updated reminder or inspect device logs for delivery and completion before reopening the iPhone app. Record any change that appears only on foregrounding separately.
3. Repeat with the phone app launched in the background by the system, when available. Verify the library and reminders update without an interactive launch. If no background notification arrives, record the check as unobserved.
4. With **Fetch logos** enabled, open a subscription for editing on iPhone. Choose a colored letter on the Mac and wait for the change to reach the phone with the editor still open. Change only the website to one that returns a logo and save on iPhone. Verify the new website and the Mac letter persist on both devices after the lookup finishes. Repeat with a Mac upload replacing an existing image. If the Mac change reaches the phone only after Save, repeat the check.
