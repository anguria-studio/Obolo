# Obolo privacy policy

Last updated December 17, 2026.

Obolo is a subscription tracker for Mac and iPhone from Anguria Studio. Your library starts on your device. Obolo requires no Obolo account and sends no analytics or crash reports to Anguria Studio. Anguria Studio does not use Obolo data for advertising, tracking or sale.

## On your Mac

Obolo stores the subscriptions and categories you enter or import, along with their prices, renewal dates, notes, links and payment method labels. It also stores logo images, exchange rates and preferences. It tracks the information you enter without connecting to payment accounts or processing payments.

Obolo schedules renewal notifications on your Mac. They can show the subscription name and amount. When you run **Show Next Renewal** in Shortcuts, it returns the name, renewal date and amount to your shortcut.

Turn on **Add payments to a calendar** in **Settings → Reminders** to write renewal events to your chosen calendar. Obolo requests full Calendar access so it can update and remove its events later. The events include the subscription name, amount and currency, dates, recurrence, notes and any alerts you set. Your calendar provider and people who share that calendar may see those details even if Obolo’s iCloud sync is off. Use **Remove calendar reminders** in the same pane to remove Obolo’s events and turn calendar sync off. You can also manage calendar and notification permissions in macOS System Settings.

Obolo reads CSVs and backup files you choose on your Mac. In **Settings → Data**, you can export a CSV or save a JSON backup to a location you choose. A JSON backup excludes logo images. Your exports and backups are separate copies that you can manage in Finder.

## Email and file import

When you start an email scan, Obolo connects to your mail provider over read-only IMAP. Account setup may use DNS to find your mail server. If you choose to remember an account, Obolo stores its sign-in details in this Mac’s Keychain. Remove an account in **Settings → Data**.

Obolo analyzes messages, PDFs, statements and screenshots on your Mac, using Apple Intelligence when available. It keeps the last scan’s results locally. These can include sender and account details, message subjects, short excerpts, dates, amounts and filenames. Obolo leaves full messages and source documents out of the results. **Settings → Data → Last scan → Clear** removes the saved results. Subscriptions you have already added stay in your library.

## Optional iCloud sync

**Sync with iCloud** starts off on each device. Select **Turn on** on the empty Home screen or use **Settings → Data** on Mac or **Settings → Sync with iCloud** on iPhone. Sync uses the same Apple Account on each device. Before the first merge, Obolo makes a local safety backup. If both libraries contain subscriptions, Obolo shows the proposed changes. Select **Continue** to apply them or **Cancel** to turn off sync on this device.

Obolo uses Apple’s CloudKit to store this data in your private iCloud database:

- Subscription details, including prices and price history, renewal and reminder details, payment method labels, notes and links
- Categories and subscription logo images, including images you choose yourself
- Manual exchange rates, your base currency and your default reminder lead time

Obolo also uses an iCloud account identifier on your device to detect account changes. Appearance, launch settings, notification time, calendar selection, the **Fetch logos** setting, automatic exchange rates, dark logo variants and backup files stay outside Obolo’s iCloud sync. Anguria Studio cannot view the records in your private database. Apple handles iCloud storage under its [privacy policy](https://www.apple.com/legal/privacy/).

Turning **Sync with iCloud** off stops Obolo’s sync on that device. Your local library and the records already in iCloud remain. Other devices with sync on can continue syncing. If you turn sync back on, Obolo can merge the retained iCloud records with your local library.

## Logo and exchange-rate requests

**Website icons.** Obolo starts at the home page of the domain in the subscription’s Website field. On Mac, if that field is empty, it uses the host from the management link. It follows redirects, looks for icon links in the page, and tries common icon paths such as `/favicon.ico`. The website can direct Obolo to another host, such as its content delivery network. Those hosts can see your IP address, the requested address and standard request headers. Obolo makes cookie-free requests directly from your device. Anguria Studio receives no copy of your icon requests. Obolo reads the page and icon files without running the site’s scripts.

**Fetch logos.** Obolo makes logo requests only while **Fetch logos from websites** is on. Find it in **Settings → General** on Mac or **Settings → Import & export** on iPhone. The Mac App Store edition and new iPhone libraries start with this setting off. Existing iPhone libraries with subscriptions and the GitHub and Homebrew editions start with it on. You can also allow logo requests on the empty Home screen or in a subscription’s icon picker. Turning it on fetches missing logos across your library. The setting applies to one device and stays out of iCloud sync and JSON backups. Turning it off stops new logo requests from that device, including catalog and import requests. Requests already sent may finish. Logos already downloaded stay, and subscriptions without one show their initial.

**Catalog icons.** On iPhone and in the direct Mac edition from GitHub or Homebrew, opening New Subscription or Import can start a background download of logos for the public service catalog, even if you cancel. The list is independent of your email, files and library. On iPhone, **Fetch logos from websites** controls these downloads. The direct Mac edition also has a separate **Settings → General → Prefetch catalog logos** switch. The Mac App Store edition skips these downloads.

**Import results.** On iPhone, when **Fetch logos from websites** is on, Import can contact the websites of suggested merchants and email providers before you add a subscription. These requests can reveal which services appeared in a scan. To prevent them on iPhone, turn off **Fetch logos from websites** before opening Import. The direct Mac edition has a separate **Settings → General → Fetch logos for import results** switch that starts off. If Google lookup is enabled on that edition, it also applies to catalog and import requests. The Mac App Store edition uses cached logos for Import. iPhone never uses the Google fallback.

**Library icons.** While **Fetch logos** is on, Obolo can fetch a logo when you save a subscription in logo mode outside Import, use **Fetch logos**, or leave **Fetch logos after import** selected for CSV imports. For an existing or newly synced logo, it may also check the site for a dark version. A host name can include a subdomain specific to your organization. The sites that receive these requests apply their own privacy policies and may keep server logs. To avoid lookups based on a subscription, keep its website and management link empty and leave automatic import lookups off.

**Google icon lookup in the direct-download edition.** If the site’s icon is missing or small, the direct edition can also send Google the service domain and requested icon size. Google receives normal connection information, including your IP address. This fallback starts on. You can change it even while logo fetching is off. Turn it off in **Settings → General → Look up missing logos with Google** to use website icons alone. The Mac App Store edition uses the website lookup described above and has no Google fallback. [Google’s privacy policy](https://policies.google.com/privacy)

**Exchange rates.** Automatic rate updates are on by default. When Obolo needs an exchange rate, it sends the base and target currency codes to Frankfurter. The service says it keeps no IP address or request URL logs. Turn off **Update rates automatically** in **Settings → Currencies** to stop requests. You can enter rates by hand. [Frankfurter’s privacy information](https://frankfurter.dev/#faq)

## Retention and deletion

You can delete individual subscriptions in Obolo. With iCloud sync on, changes and deletions sync when your Mac connects. For the local library and its supporting files, **Settings → Data → Stored at** shows the file location in Finder. Quit Obolo before removing that local data. Safety backups and copies you exported or saved separately remain until you remove them.

Deleting the app or turning off sync leaves the iCloud copy in place. To check whether macOS offers to remove Obolo’s iCloud data, open **System Settings**, click your name, then **iCloud → Manage**. Save any copy you want to keep and turn off sync on your Macs before removing the iCloud data. Apple explains the options in [Manage iCloud storage on Mac](https://support.apple.com/guide/mac-help/manage-icloud-storage-mh36833/mac).

## App updates and contact

Apple handles app updates for the Mac App Store edition. The direct-download edition contacts GitHub to check for updates and download them. GitHub receives normal request information such as the IP address. You can turn off automatic update checks in **Settings → Updates**. [GitHub Privacy Statement](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement)

For privacy or deletion requests, email Anguria Studio at [hello@anguria.studio](mailto:hello@anguria.studio). We use the information you choose to send to handle your request.
