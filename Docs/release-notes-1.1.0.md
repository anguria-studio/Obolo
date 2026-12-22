# Obolo 1.1.0 for Mac

Find subscriptions in email and files, track payments every four weeks, and review what will change before your first iCloud sync.

## Before you update

In Obolo 1.0.1, choose **Settings → Data → Back up** on each Mac. Keep the JSON backup somewhere safe. It includes subscriptions, categories, exchange rates and settings. Logo images live separately.

**Update Obolo on every device that shares your library through iCloud.** Sync data has its own format. An older copy of Obolo may ask you to update before it can merge changes, even with a format 1 library.

## New in 1.1.0

**Find recurring payments.** Open **File → Import…** to scan a mailbox over read-only IMAP or choose PDF invoices, screenshots and CSV bank statements. Obolo analyzes them on your Mac. Review suggested subscriptions and correct dates or prices before adding them. Without Apple Intelligence, Obolo can still recognize some receipts and membership terms.

**Follow the billing schedule.** Choose **Every 4 weeks** for a plan that renews every 28 days. A January 1 payment puts the next charge on January 29. Choose **On the day** to get a reminder on the payment date.

**Review your first sync.** If both libraries contain subscriptions, Obolo shows what will change on your Mac and in iCloud. You can continue or cancel.

**Explore your spending.** Compare subscriptions and categories in the redesigned Home chart. In All, filter by category and sort by monthly cost. Amounts now show the currency symbol after the number.

**Choose which logos to fetch.** In **Settings → General**, turn off **Fetch logos from websites** to stop new requests on this Mac. The GitHub and Homebrew editions start with website and catalog downloads on. Lookups for import results start off. You can also turn off the Google fallback.

## Library compatibility

Obolo chooses the local file format from the contents of your library. Check the first row that applies.

| What the library contains | Format |
| --- | --- |
| A subscription that renews every four weeks | 3 |
| A rate quoted in a currency other than your base currency | 2 |
| Neither of these | 1 |

For example, a rate you pinned in euros keeps its original currency when you switch your base to dollars. That library uses format 2 unless it also contains a four-week plan.

**Obolo 1.0.1 can only open format 1.** It will ask you to update if it finds format 2 or 3. It cannot restore a backup over that newer library.

To revisit your old data, use a separate macOS account with Obolo 1.0.1 and leave iCloud sync off. Choose **Settings → Data → Restore** and select your original format 1 backup. That copy will lack any changes you made after the backup.

## Install

If you already use the direct download, choose **Obolo → Check for Updates…** after backing up. For a new installation, open **Obolo-1.1.0-4.dmg** and drag **Obolo** into **Applications**. Obolo runs on Apple silicon and Intel Macs with macOS 15 or later.

Read the [privacy policy](https://anguria.studio/obolo/privacy/) or open **Help → Privacy Policy** in Obolo 1.1.0.
