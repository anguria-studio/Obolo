# Validate iCloud sync on two physical Macs

For a Mac and iPhone, use the [Mac and iPhone validation guide](iphone-sync-validation.md). It uses a dedicated Development zone on both devices.

**Status: Pending.** The one-Mac check used two macOS accounts and disposable data. That run passed. Use this procedure for the outstanding two-physical-Mac check. It also verifies the merged first-sync review on hardware. [Issue #38](https://github.com/anguria-studio/Obolo/issues/38), [issue #23](https://github.com/anguria-studio/Obolo/issues/23)

## Set up the test

- Use two physical Macs, A and B, running macOS 15 or later. Create a separate macOS test user on each Mac and sign both test users into the same disposable Apple Account so they share a private CloudKit database. Start with fresh local Obolo data on each Mac and an empty Obolo library in that account’s CloudKit environment.
- Install the same signed Obolo edition, build number, and source revision on both Macs. Verify that each signed app uses the same CloudKit environment (Development or Production) and container `iCloud.studio.anguria.obolo`. For Development, confirm the signing and provisioning setup covers both Macs. Use the same macOS time zone and set both Macs’ **Settings → Currencies → Base currency** to EUR. Record the actual configuration used. See [macOS distribution builds](distribution.md) for the signing and environment setup.
- Confirm **Obolo → Settings → Data → Sync with iCloud** is off on both Macs. Start with empty subscription lists. Use **File → New Subscription** (⌘N) and **Add subscription** to seed the two rows below, using **Monthly** and the **Other** category. Leave the website, notes, and reminder overrides empty. Use the same billing day for both rows. Use **Subscription → Edit** and **Save** for edits and **Subscription → Delete → Delete** for deletions. Use the **All** view to check the full list.

| Mac | Add this subscription | Price |
| --- | --- | --- |
| A | QA Alpha | EUR 10/month |
| B | QA Beta | EUR 20/month |

The scenarios exercise subscription records. The sync payload also includes categories, manual exchange rates, base currency, default reminder lead time and subscription logo images. Automatic exchange rates, EventKit identifiers and other device-only settings stay on each Mac. Keep the default reminder lead time and avoid adding categories, rates, or logos for this run.

### Build for CloudKit Development

Use the Obolo scheme on a Mac with the team's Apple Development signing identity and a development profile for the app and its CloudKit container. From the repo root at the selected revision, build on each appropriately provisioned Mac or copy the signed artifact if its architecture and embedded profile cover both Macs.

```sh
(
  set -e
  sync_signing_dir="$(mktemp -d "${TMPDIR:-/tmp}/obolo-sync.XXXXXX")"
  trap 'rm "$sync_signing_dir/Obolo.entitlements"; rmdir "$sync_signing_dir"' EXIT
  cp Configuration/Mac.entitlements "$sync_signing_dir/Obolo.entitlements"
  plutil -replace 'com\.apple\.developer\.icloud-container-environment' \
    -string Development "$sync_signing_dir/Obolo.entitlements"
  xcodegen generate
  xcodebuild -project Obolo.xcodeproj -scheme Obolo -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath build/icloud-sync-validation \
    CODE_SIGN_ENTITLEMENTS="$sync_signing_dir/Obolo.entitlements" ONLY_ACTIVE_ARCH=NO build
)
```

On both Macs, point `app` at the signed copy you plan to run and check its actual entitlements. Expect `Development` for `com.apple.developer.icloud-container-environment` and `iCloud.studio.anguria.obolo` in `com.apple.developer.icloud-container-identifiers`.

```sh
app="build/icloud-sync-validation/Build/Products/Release/Obolo.app"
codesign --verify --strict "$app"
codesign -d --entitlements - --xml "$app" | plutil -p -
```

## Review the first sync

1. On A, turn on **Sync with iCloud** and click **Start Sync**. Wait for **Up to date** in Data and check that **Safety backup** appears. A should have only QA Alpha at EUR 10.
2. On B, start sync the same way. In **Review first sync**, check that **On this Mac** adds QA Alpha at EUR 10 and **In iCloud** adds QA Beta at EUR 20. Neither subscription should appear as a removal or a conflict. Leave the sheet open and check that A still has only QA Alpha. Click **Cancel** on B. Check that B’s sync switch is off and B has only QA Beta at EUR 20. Check A again and verify QA Beta stayed absent.
3. Start sync on B again and verify that the review still proposes the same two additions. While the sheet is open, change QA Alpha on A to EUR 11. Wait for that edit to finish uploading on A. Look for the pending change to clear and **Status** to return to **Up to date**. On B, click **Continue** if the old review is still shown. Confirm that B requires **Review Updated Changes** before applying the merge. If B already refreshed its review while A was uploading, record that sequence. Open the updated review and check that QA Alpha is now EUR 11 and QA Beta is still EUR 20. Check that A still has no QA Beta before approval. Click **Continue** on the updated review. Verify that both Macs now show one QA Alpha at EUR 11 and one QA Beta at EUR 20.

## Propagate changes and resolve conflicts

Do each row in order. Wait for the receiving Mac to show the expected result before moving to the next row. Compare the subscription list and the saved price or Notes field directly. For the conflict and identical-edit rows, keep A offline until B’s edit or deletion has cleared its pending changes and B is **Up to date**. Use available **Try Again** controls if needed and record that intervention.

| Case | Action | Expected on both Macs |
| --- | --- | --- |
| Edit A → B | On A, set QA Alpha to EUR 12. | QA Alpha EUR 12 and QA Beta EUR 20. |
| Edit B → A | On B, set QA Beta to EUR 21. | QA Alpha EUR 12 and QA Beta EUR 21. |
| Delete A → B | On A, add QA Delete A at EUR 3/month. Wait until B sees it. Delete it on A. | QA Delete A is absent. QA Alpha and QA Beta remain. |
| Delete B → A | On B, add QA Delete B at EUR 4/month. Wait until A sees it. Delete it on B. | QA Delete B is absent. QA Alpha and QA Beta remain. |
| Offline edit and relaunch | Disconnect A from all networks. On A, set QA Alpha to EUR 13. Quit and reopen Obolo while still offline. Verify A kept EUR 13 and B still shows EUR 12. Reconnect A. | QA Alpha EUR 13 and QA Beta EUR 21. |
| Divergent edits, keep local | Disconnect A. Change QA Alpha to EUR 14 on A and EUR 15 on B. Wait for B’s sync to finish, then reconnect A. On A, open the conflict using **Settings → Data → Review** and check that **This Mac** shows EUR 14 and **iCloud** shows EUR 15 while A’s list still shows EUR 14. Choose **Keep This Mac**. | QA Alpha EUR 14, QA Beta EUR 21, and the conflict clears. |
| Divergent edit and deletion, use iCloud | On A, add QA Conflict Delete at EUR 5/month and wait for B to receive it. Disconnect A. On A, change it to EUR 6. On B, delete it and wait for B’s sync to finish, then reconnect A. Open **Review** on A, check EUR 6 against **Deleted**, and choose **Use iCloud**. | QA Conflict Delete is absent, QA Alpha remains EUR 14, QA Beta remains EUR 21, and the conflict clears. |
| Identical edits | Disconnect A. In the edit form’s **More options**, set QA Beta’s **Notes** to `QA same` on both Macs. Wait for B’s sync to finish, then reconnect A. | One QA Beta at EUR 21 with Notes `QA same`, one QA Alpha at EUR 14, and no conflict review. |

The offline case establishes a durable local edit that was queued or waiting for connectivity. Record an upload as interrupted in flight only if you can establish that its send started before disconnecting and was interrupted before acknowledgement. A visible pending count or a missing update on B alone establishes only that the update was still outstanding.

## Recover after an iCloud account interruption

1. Use **Settings → Data → Back up** on A before changing accounts. Leave B online on the test account. While Obolo is running on A, sign out of the disposable Apple Account in macOS **System Settings** on A. Choose to retain local copies if macOS asks. Check whether Obolo reports **Sync is paused** and whether it offers **Continue** or **Try Again**. Record the actual status and message. On A, verify QA Alpha EUR 14 and QA Beta EUR 21 are still present, then add QA Recovery at EUR 7/month. Check that B retains its two rows and has no QA Recovery.
2. Sign A back into the original disposable Apple Account and wait for macOS to make iCloud available. In Obolo, if approval is required, select **Continue** in the **Sync is paused** row and then **Continue** in the account dialog. Check that **Safety backup** shows a new backup. If **Review first sync** appears, verify that the plan adds QA Recovery to iCloud and preserves the two existing rows, then continue. If the app shows the availability retry instead, click **Try Again**. Record which route was observed and whether an account change or unavailability was actually reported.
3. Verify both Macs contain exactly QA Alpha at EUR 14, QA Beta at EUR 21 with Notes `QA same`, and QA Recovery at EUR 7. Quit and reopen Obolo on both Macs and check the rows again. If the sign-out never produced an account or availability interruption in Obolo, record that case as unobserved even if the test rows converge.

## Record the result

At each checkpoint, record A and B, the timestamps with time zone, relevant status or conflict text, the expected and observed rows, and the outcome (pass, fail, or unobserved). Include both macOS versions, Obolo edition and build, source revision, signing and CloudKit environment, whether first-sync review became stale, and any retry or relaunch. If a case stalls, record elapsed time and both Macs' state before changing anything. Treat **Up to date** and **Last successful sync** as diagnostics. Verify membership, prices, notes, and absence of duplicate or resurrected rows in the library.

After convergence, use **Settings → Data → Back up** on both Macs. From the repo root, compare the disposable JSON backups:

```sh
swift run --package-path Tools/CompareBackups obolo-compare-backups "Mac-A.json" "Mac-B.json"
```

Exit 0 means the projected record payloads match, 1 means they differ, and 2 means there is a problem with the inputs or invocation. This checks local backups and excludes device-only settings and external logo bytes. Check the expected rows independently, since equally wrong libraries can match.

Keep raw backups in the disposable profiles or a private test folder. Share only sample row values and redacted evidence. Remove account emails, device and user names, local paths, and CloudKit identifiers from screenshots and logs. Mark each case from observed evidence before reporting a physical-Mac result.
