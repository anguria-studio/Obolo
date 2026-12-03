# Changelog

## Unreleased

- Review the first iCloud sync when both libraries contain subscriptions. You can see which items will change on each side, then continue or cancel.
- Changing the base currency preserves pinned exchange rates. Obolo clears downloaded and provisional rates, and checks for new reference rates when automatic updates are on.
- Exchange rates entered in the iPhone subscription form are provisional. A later download can replace them. Pin a rate in Exchange Rates to keep it.
- Adding a price change starts on the next scheduled payment after the latest recorded change, including for weekly plans and plans billed at month end.
- Restore validates the backup and saves a copy of the current library before replacing it. This copy is available from the restore list.
- Libraries with a pinned rate quoted in a currency other than the base use format 2. Obolo 1.0.1 requires a format 1 backup. Keep a backup from before changing the base or receiving a rate quoted in another currency if you need to return to 1.0.1.

## [1.0.1](https://github.com/anguria-studio/Obolo/releases/tag/v1.0.1) — 2026-11-27

- Fixed a logo lookup that could contact the wrong website when a pasted billing link contained an email address.
- Added **Help → Privacy Policy** so you can read how Obolo handles your data.
- The Mac App Store build fetches icons from subscription websites. The optional Google logo fallback is available in direct downloads.

## [1.0.0](https://github.com/anguria-studio/Obolo/releases/tag/v1.0.0) — 2026-11-27

- Track subscriptions, upcoming renewals, and price history.
- Compare spending by month, category, and subscription across currencies.
- Set payment reminders, add renewals to Apple Calendar, and use Shortcuts to view or add subscriptions.
- Import and export CSVs, back up your library, and optionally sync it between Macs with iCloud.
- The direct-download edition checks for updates automatically and asks before installing. Use Settings → Updates to turn checks off or check immediately.
