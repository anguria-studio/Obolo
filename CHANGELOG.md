# Changelog

## Unreleased

### Before updating from 1.0.1

On each Mac, choose **Settings → Data → Back up**. Keep the JSON file. Obolo 1.0.1 can only open format 1.

Update Obolo on each device that syncs through iCloud. Older versions may ask you to update before merging changes, even when the local library still uses format 1.

Obolo uses **format 3** if any subscription renews every four weeks. Otherwise, a rate quoted in a currency other than the base requires **format 2**. All other libraries use **format 1**.

### Mac

- Choose **File → Import…** to review suggestions from read-only IMAP email, PDF invoices, screenshots and CSV bank statements.
- Choose **Every 4 weeks** for a 28-day billing cycle or **On the day** for a renewal reminder.
- Home has a redesigned spending chart. Amounts now show the currency symbol after the number.
- **Settings → General** controls website logos. Direct downloads also offer separate controls for catalog and import result logos.
- **Help → Privacy Policy** opens the [studio privacy policy](https://anguria.studio/obolo/privacy/).

### Library and sync

- When both libraries contain subscriptions, review the first iCloud sync and choose whether to continue or cancel.
- Changing the base currency keeps pinned rates and clears downloaded and provisional rates.
- With automatic updates on, Obolo checks for new reference rates after a currency change.
- On iPhone, downloads can replace provisional rates from the subscription form. Pin a rate in Exchange Rates to keep it.
- New price changes default to the next scheduled payment after the latest change, including weekly and month-end renewals.
- Restore validates the backup and saves the previous library in the restore list.

## [1.0.1](https://github.com/anguria-studio/Obolo/releases/tag/v1.0.1) — 2026-11-27

- Fixed a logo lookup that could contact the wrong website when a pasted billing link contained an email address.
- Added **Help → Privacy Policy** so you can read how Obolo handles your data.
- The Mac App Store build fetches icons from subscription websites. The optional Google logo fallback is available in direct downloads.

## [1.0.0](https://github.com/anguria-studio/Obolo/releases/tag/v1.0.0) — 2026-11-27

- Track subscriptions, upcoming renewals, and price history.
- Compare spending by month, category, and subscription across currencies.
- Set payment reminders, add renewals to Apple Calendar, and use Shortcuts to view or add subscriptions.
- Import and export CSVs, back up your library, and optionally sync it between Macs with iCloud.
- Direct downloads check for updates automatically and ask before installing. Use Settings → Updates to disable checks or check now.
