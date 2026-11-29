# Validate iCloud sync on a Mac and iPhone

The iPhone test app and companion Mac build use Obolo’s CloudKit engine and record format. They sync the private zone `OboloValidation38` in the Development environment of `iCloud.studio.anguria.obolo`. Each has its own local test library. The Mac build and the iPhone must use the **same iCloud Apple Account** for one to see the other’s rows. [Issue #38](https://github.com/anguria-studio/Obolo/issues/38)

## Install the pair

1. On the Mac, run `scripts/build-sync-validation-mac.sh` from the repo root. Open the resulting `build/sync-validation-mac/Build/Products/Release/Obolo.app` in a separate macOS test user signed into the iPhone’s iCloud account. In **Settings → Data**, verify **Development test zone** reads **OboloValidation38**. This identifies the companion build, including when another copy of Obolo is installed.
2. Connect an unlocked iPhone running iOS 26 or later and trust the Mac. Enable **Settings → Privacy & Security → Developer Mode** on the phone if Xcode requests it. The restart and on-device confirmation are part of enabling Developer Mode. [Apple’s Developer Mode instructions](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)
3. Run `xcodegen generate --spec project-phone-validation.yml` and open `OboloPhoneValidation.xcodeproj` in Xcode. Choose the **OboloPhoneValidation** scheme and the physical iPhone as the destination, then click **Run**. Automatic signing uses the Obolo development team. If signing needs registration, let Xcode register the phone. The iPhone App ID is `studio.anguria.obolo.syncvalidation`. Its development profile must cover the phone and permit the existing Obolo CloudKit container and push notifications. [Apple’s device provisioning guide](https://developer.apple.com/documentation/xcode/distributing-your-app-to-registered-devices/)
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
