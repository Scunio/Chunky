# Chunky implementation plan: Pro, trackers, Kavita, spreads, incognito, cloud, text EPUB

Paths are relative to `/Users/lorenzosalami/Developer/Scunio/Chunky/`. `S/` means `Sources/Chunky/`, `T/` means `Tests/ChunkyTests/`. "Verified" means I read it in the code or in the service's own documentation; anything else is marked "verify".

## 0. Decide or start these first

1. **MyAnimeList needs written authorization.** Its API agreement forbids earning revenue through commercial apps without the company's written approval. Until the owner has it, MAL stays hidden.
2. **AniList is free only below $150/month of app revenue.** Above that it needs a commercial licence (contact@anilist.co). Its terms also bar use in competing list/tracker services; Chunky is a reader, but mention this in the same email.
3. **After Pro goes on sale, every App Store build must come from `Scripts/release-appstore.sh`.** That script uses 12-digit timestamp build numbers. The repo is also set up for Xcode Cloud (`ci_scripts/`), which normally numbers builds 1, 2, 3. A Pro-era build with a small number would make every new customer look like an old one, with Pro free.
4. **No Core Data or CloudKit schema change anywhere in this plan**, so no CloudKit deploy. Server kinds are already strings (`kindRawValue`). New data goes in Keychain, UserDefaults or iCloud's key-value store, as `ComicReaderOverrides` already does.

## 1. Rules for every agent

- Keep the uncommitted changes in `S/Services/AppTheme.swift` and `T/AppThemeTests.swift`. No stash, checkout or revert. Do not commit unless the coordinator says so.
- Never use `@AppStorage` with a dotted key inside an `ObservableObject`: that is the bug the AppTheme fix solves. Use `@Published` plus `didSet`.
- `project.yml` is the source of truth. Run `xcodegen generate` after changing it or adding files.
- UI strings are Italian literals. Add each new key to all 6 `S/Resources/{en,de,es,fr,nl,pt}.lproj/Localizable.strings` (Italian is the key; there is no `it.lproj`).
- SwiftLint errors: force unwrap/cast/try, files over 2000 lines, types over 1200. `ReaderView.swift` is 1564 lines, so new reader code goes in new `ReaderView+X.swift` extension files.
- CI uses Xcode 16.4: guard newer APIs with `#if compiler(>=6.2)`.
- Unit tests are not hosted in the app: no `@testable import`; put StoreKit, network and Keychain behind protocols. `KeychainStore.backend` is already replaceable.
- **Done check for each step:** `Scripts/check-local.sh --no-ui`, then the tvOS unit tests, which that script only builds:
  `xcodebuild test -project Chunky.xcodeproj -scheme Chunky_tvOS -destination 'platform=tvOS Simulator,name=<installed Apple TV>' CODE_SIGNING_ALLOWED=NO`
  Run the full `check-local.sh` (UI tests) at the milestones marked ★.
- Sizes, code plus tests: S under 200 lines, M 200–500, L 500–900.

## 2. Steps that need nothing from the owner

### 1. Baseline and localization test (S)
- **Do:** run the full `check-local.sh` with the AppTheme fix in place. Add `T/LocalizationParityTests.swift`.
- **Design:** the test finds the `.strings` files via `#filePath` and checks that all 6 have the same keys and matching `%d/%lld/%@` specifiers. Fix any gap it finds.
- **Verify:** it fails when a key is removed from one language.

### 2. Incognito reading, free (M)
- **Files:** new `S/Services/IncognitoReading.swift`, new `S/Views/ReaderView+Incognito.swift`, `ReaderView.swift`, `ReaderView+TVPager.swift`, `ReadingStatsRecorder.swift`, `ReaderHeaderViews.swift`, `Library/LibraryToolbarMenus.swift`, `Platform/ChunkyCommands.swift`, `tvOS/TVComicDetailView.swift`.
- **Design:** an app-wide `IncognitoReading.shared.isOn`, not persisted, so it is off after relaunch. The reader captures the value when a comic opens, and shows an eye-slash badge.
- **Never write to `ComicEntity` in incognito.** `flushPendingProgressSave` saves any pending context change, so skipping only the save is not enough. Guard all of these:
  - `onChange(of: currentPage)`, including the three pushes (`RemoteProgressSync`, Komga, Jellyfin)
  - `markFinishedIfNeeded` on tvOS
  - the survivor hand-over in `handleOpenComicDeleted`
  - `handleRemotePageChange` (return early, no banner)
  - `ReadingStatsRecorder`, `OpenReaderMemory.remember` (call `forget()`), the review prompt, `finishStats`
- The book opens at its saved page. Filling in a missing `pageCount` is still allowed. Bookmarks and favourites are explicit actions, so they still save.
- **Tests:** a pure `ProgressRecordingPolicy` (what is recorded for incognito on/off); the stats file is unchanged.
- **Verify:** read 5 pages in incognito, close. Progress, "Continua a leggere", stats and widget are unchanged.

### 3. Kavita client (M)
- **Files:** new `S/Services/KavitaClient.swift`, `T/KavitaClientTests.swift`, opt-in `T/KavitaIntegrationTests.swift` (model: `KomgaIntegrationTests`).
- **Design** (endpoints checked in Kavita's OpenAPI 0.9.2):
  - Auth: `x-api-key` header, ephemeral session without cookies, like Komga. On 401, fall back to `POST api/Plugin/authenticate?apiKey&pluginName=Chunky` and use the bearer token, for older servers.
  - Browse: `GET api/Library/libraries`, then `POST api/Series/v2` (paged; filter on the client by `libraryId`), then `GET api/Series/volumes?seriesId`. The last level is a flat list of files, in server order.
  - Download: `GET api/Download/chapter?chapterId`. The name comes from `files[].filePath`. A chapter with several files downloads as a zip, treated as cbz.
  - Source URL keeps only the chapter ID: `<base>/api/Download/chapter?chapterId=N`.
  - Progress: get `volumeId`, `seriesId` and `libraryId` from `GET api/Reader/chapter-info`, then `POST api/Reader/progress` with those plus `chapterId`, `pageNum` and `lastModifiedUtc` (all required). Check in the integration test whether `pageNum` is 0-based. Debounce 3 s, like `KomgaProgressPush`.
- **Tests:** decoding, URL building and parsing, progress body, base URL cleanup.

### 4. Kavita in the UI (M)
- **Files:** `S/Models/RemoteAccountEntity+Extensions.swift`, `RemoteBrowsing.swift` (factory), `RemoteProgressSyncKey.swift` (two switches), `RemoteBrowserView.swift:367` (keep server order), `AddAccountView.swift` (placeholders, credentials), `AccountsView.swift`, reader push site.
- **Design:** the form asks for address and API key. On save, authenticate and store the returned user name in `username`, the key in Keychain. This matters: `needsPasswordOnThisDevice` returns false when the user name is empty, so a key-only account synced to a second device would keep failing instead of asking for the key.
- Replace the hardcoded add lists on Mac and tvOS with `RemoteAccountKind.addOrder`. The tvOS list currently lacks Komga and Jellyfin, so this also fixes a gap.
- **Tests:** exhaustive kinds, sync key, needs-password case.
- **Verify:** a real Kavita in Docker, on iPhone, Mac and tvOS. ★

### 5. Rotate wide pages in portrait, free, iPhone and iPad (M)
- **Files:** new `S/Models/PageTransform.swift`, `PageImageCache.swift`, `ComicPageProvider.swift`, `PDFPageProvider.swift`, `ReaderPageContentViews.swift`, `SettingsView.swift`, new `ReaderView+WidePages.swift`.
- **Design:** setting "Pagine doppie in verticale": Intera (default), Ruota, Dividi (added in step 6). Global only.
- Applies when the viewport is taller than wide, layout is single page, vertical scroll and panel reading are off, and page width/height > 1.1.
- Add `transform` (`none`, `rotated`, `leftHalf`, `rightHalf`) to `ProcessingOptions`, applied after crop. **The cache is keyed by page index only today; key it by index plus transform**, or two halves of a page evict each other.
- Proportions: add `pagePixelSize(atPage:)` to the provider (image header via ImageIO; page box for PDF), read in the background for a window of ±5 pages. An unknown page counts as whole.
- Hide search highlights on transformed pages, because their OCR coordinates refer to the original.
- **Tests:** policy (sizes, orientations, modes), pixel checks with `PixelProbe`, cache key.

### 6. Split wide pages in portrait (L)
- **Files:** new `S/Models/SplitPagination.swift`, `ReaderView+WidePages.swift`, `ReaderView+IOSPager.swift`, `advancePage` in `ReaderView.swift`.
- **Design:** `currentPage` and `lastReadPage` stay **physical page numbers**: sync, Komga, bookmarks, thumbnails and stats depend on them. Add `@State currentHalf`. The pager receives stop IDs `page * 2 + half`, mapped by a binding; those IDs do not change when a neighbour is discovered to be wide.
- First half is the left one, or the right one in manga. Going back enters a page on its second half. Reopening starts on the first half. Rotating the device returns to the whole page.
- The last page counts as finished as soon as it is reached, as now.
- **Tests:** LTR and RTL, forward and back, wide first and last page, late discovery, orientation change.
- **Verify:** `ReaderLayoutUITests`, plus a CBZ with wide pages: swipe, tap, zoom, slider. ★

### 7. Entitlement engine, switched off (M)
- **Files:** new `S/Services/Pro/{ProEntitlement,ProStore,ProFeature}.swift`, `Config/Services.xcconfig`, `Config/Services.local.xcconfig.example`, `.gitignore`, `Config/Signing.xcconfig` (add the include), `project.yml`, `ChunkyApp.swift`, new `Config/Chunky.storekit`.
- **Switch:** Info.plist key `ChunkyProOnSale` from `CHUNKY_PRO_ON_SALE`, default `NO`. **While off, everything is unlocked and no Pro screen appears**, so any release in between is safe.
- **Product ID:** `com.scunio.Chunky.pro`, non-consumable.
- **Pure resolver** `resolve(onSale, purchased, appTransaction, evidence, isGranted, lastKnown)`:
  - Not on sale: unlocked.
  - Verified, non-revoked purchase in `Transaction.currentEntitlements`: Pro.
  - Early user, **only if `environment == .production`**: `originalAppVersion` without dots is compared as `Int64` with `firstProBuild`; with dots, component by component with `1.1.0`. Decide by format, not by the platform running the code.
  - **And only with reading evidence** dated before `ProReadingEvidence.readBefore` (10 January 2027, local time): a day of the statistics with a page read or a comic finished (this device or another), or a library comic with `dateLastOpened` before it. The sample comics don't count in the library; the daily statistics can't tell them apart. `lastReadPage` alone doesn't count: it has no date. Downloading is not enough.
  - `dateLastOpened` is also written by iCloud progress sync (with the other device's reading time) and by "mark as read"; both count.
  - The evidence is read at launch, before the reader can overwrite a date, and saved at once (`proReadingSeen`); the status, once established, is saved for good (`proEarlyUser`), both in UserDefaults and iCloud's key-value store. The saved status stands in for the evidence, never for the download check.
  - History that may still arrive (store not open, or an empty library before iCloud's first import) gives `undetermined`, never a new lock. It is checked again on statistics, key-value and library changes and on "Ripristina": `free` can become `earlyUser`.
  - StoreKit error or offline: keep the last known state, never lock.
- **Why by format (verified):** Apple documents `CFBundleVersion` on iOS/tvOS and `CFBundleShortVersionString` on macOS. How it behaves for someone who first downloaded on another platform is not documented there, so handle both. `originalPlatform` exists only from iOS 18.4/macOS 15.4: log it, do not depend on it.
- **Why the environment check (verified):** in sandbox the value is always `1.0`, so without it every tester would count as an early user. TestFlight and App Review should therefore see the purchase screen. Add a DEBUG launch argument to simulate early user, free and Pro.
- Listen to `Transaction.updates` from launch. Call `AppTransaction.refresh()` and `AppStore.sync()` only from "Ripristina", as they can ask for sign-in.
- Attach the `.storekit` file to the run schemes only, not to a target.
- **Tests:** evidence cases; resolver table: `6`, `202612010000`, a value past the cutoff, `1.0.9`, `1.0.27`, `1.1.0`, `1.0` in sandbox, revoked, error with each last known state, switch off.

### 8. Purchase screen (M)
- **Files:** new `S/Views/Pro/ProView.swift`, `ProBadge.swift`, `SettingsView.swift`, `MacSettingsView.swift`, `tvOS/TVRootTabView.swift`.
- **Design:** one screen with benefits, `product.displayPrice` (never a fixed 7.99), Buy, Restore, privacy link. States: loading, product unavailable, pending approval (Ask to Buy), cancelled, already Pro, "Pro incluso: grazie, usavi già Chunky".
- **List only what exists on that platform and is configured:**

| Feature | iPhone/iPad | Mac | Apple TV |
|---|---|---|---|
| Unlimited servers, upscaling, tint/contrast | yes | yes | yes |
| Statistics | yes | yes | no (no screen today) |
| Extra widgets, app icons | yes | no | no |
| Trackers, Dropbox/OneDrive, text EPUB | yes | yes | no in v1 |

- The parental lock must cover the screen. On tvOS use the focus patterns in `docs/tvOS-design-patterns.md`.
- **Tests:** benefits by platform and configuration, view state mapping.
- **Verify:** buy, refund, restore and offline with the `.storekit` file on all three platforms.

### 9. Gates: servers and image quality (M)
- **Servers:** pure `ServerLimitPolicy`: free allows creating one when the count of non-`.folder` accounts is 0. **Gate only creation.** Never gate edit, browse, scan, download or accounts arriving through iCloud.
- Creation points: `AccountsView` (iOS list, Mac menu, tvOS rows), `LibraryAddMenu`, and a final check in both save paths of `AddAccountView` (generic and `saveSMB`). `FolderSourceAddView` stays free.
- **Upscaling and tint:** one helper `EffectiveImageOptions` that turns the stored flags off without Pro. Use it everywhere the flags are read: `ReaderView` (including both prefetch branches), `SpreadPairView` and `PageView` in `ReaderPageContentViews.swift`. If one place differs, the prefetch cache misses. Keep the stored preference and purge the page cache when Pro changes.
- Settings toggles (`SettingsView`, `MacSettingsView`, `TVRootTabView`) show a Pro badge and open the screen. White border crop stays free.
- **Tests:** 0/1/3 servers, folders not counted, synced account usable, flag combinations.

### 10. Gates: statistics and widgets (M)
- **Statistics:** keep **recording for everyone** and gate only the display, so history is there after purchase. Gate the row in `SettingsView`, the `.streak` header card (show the classic card, keep the preference) and the figures in `finishStats` (`ReaderView+Cards.swift`).
- **Widgets:** add `isPro` to `ReadingSnapshot`; a missing key decodes as `true`, so nobody is locked between update and first launch. `ReadingSnapshotWriter` returns an empty snapshot under the app lock: it must still carry `isPro`. "Continua a leggere" stays free; the other three show a "Chunky Pro" state that opens the app. Top Shelf stays free.
- An entitlement change must trigger a snapshot write.
- **Tests:** old JSON decodes, app-lock case, widget state. ★

### 11. Shared sign-in and tracker core (L)
- **Files:** new `S/Services/OAuth/{OAuthSession,OAuthTokenStore}.swift`, `S/Services/Trackers/{ReadingTracker,TrackerLinks,TrackerSync,IssueNumber}.swift`.
- **Design:** use `ASWebAuthenticationSession`, checking `state`. Do not use `onOpenURL`: today it sends any unknown URL to file import. Tokens go in Keychain, per device.
- Links from series to tracker entry go in the key-value store as `trackerLinks.v1`, with the unit (chapters or volumes).
- Trigger when a comic is finished or marked read. Read the number from the title. **Progress only moves forward**, never above the known total. No number found means nothing is sent.
- Never send protected or incognito comics. Persistent retry queue; obey `Retry-After`; at most 1 request every 2 s (AniList currently allows 30 per minute).
- **Tests:** number parsing (`v01`, `c012`, `#3`, `12.5`, year in title), forward-only, queue, protected comics, OAuth callback parsing.

### 12. AniList client and screens (M; built and tested with mocks, hidden until a client ID exists)
- **Files:** `Trackers/AniListTracker.swift`, `S/Views/Trackers/{TrackerSettingsView,TrackerLinkSheet}.swift`, link entry in `ComicInfoSheet` and series menu.
- **Design:** GraphQL, implicit grant, which AniList recommends for mobile apps (no secret). Tokens last one year with no refresh, so show "Accedi di nuovo" on expiry. The user confirms the series match; never link automatically. Include disconnect.
- AniList has no scopes: a token gives nearly full account access, so never log it.
- **Tests:** queries, decoding, error 429, expired token.

### 13. Dropbox and OneDrive (two steps, M each; hidden until IDs exist)
- **Files:** new kinds `.dropbox` and `.onedrive`, `S/Services/DropboxClient.swift`, `OneDriveClient.swift`, plus the same switch sites as step 4.
- **Design:** authorization code with PKCE, no secret, read-only scopes (`files.metadata.read` and `files.content.read`; `Files.Read offline_access`). Refresh token in Keychain, provider account ID in `username`.
- Stable source URLs: `chunky-dropbox://files/<id>`, `chunky-onedrive://items/<id>`. Follow pagination.
- **Pre-cache off by default:** the scanner downloads whole files.
- They need Pro to add. If Pro is lost, existing ones keep working.
- `AccountsView` already lists Dropbox and OneDrive as **file-picker shortcuts. Keep them free**, under "Importa da file"; name the new ones "Collega Dropbox" and "Collega OneDrive". Update the comment there that says no purchases exist.
- **Tests:** listing, pagination, token refresh, revoked token, URL round trip.

### 14. Text EPUB, Pro, iOS and macOS (three steps)
- **14a Parser (M):** new `S/Services/TextEPUBBook.swift`, reusing the package parser in `EPUBPageProvider`. Detect fixed layout or text, chapters, contents. Refuse files with real DRM; allow font obfuscation.
  **Page meaning:** `pageCount` is the number of 1000-character positions and `lastReadPage` the current position. It does not depend on screen or font, so sync, `isFinished` and percentages keep working.
- **14b Reader (L):** new `S/Views/TextReader/`. `WKWebView` with a custom scheme handler serving from the archive, JavaScript from the book off, remote content blocked, CSS columns for pages. Branch in `ReaderView`, after the protected-comic gate.
- **14c Settings and integration (M):** font size, theme, margins, contents, stats, incognito, resume. Without Pro, opening shows the purchase screen, not an error. tvOS says it is not supported (no WebKit).
- **Tests:** small text EPUB fixture, position mapping both ways, last position means finished, malicious paths, comic EPUBs unchanged. ★

## 3. Steps that wait for the owner

| Step | Needs | Hidden until then by |
|---|---|---|
| 15. Alternate icons (S), iPhone/iPad only: `setAlternateIconName`, `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`, picker in Aspetto | Artwork | Empty icon list: no row |
| 16. MyAnimeList (M): PKCE `plain` (the only method it supports), refresh token, `PATCH /manga/{id}/my_list_status` (verify field names) | Written authorization, client ID | Missing client ID |
| 17. Enable AniList, Dropbox, OneDrive: live test per service (S each) | Client IDs | Missing client ID |
| 18. Texts (M), just before release | Final feature list | n/a |
| 19. Go on sale (S): version 1.1.0, set `firstProBuild`, switch on, sandbox and TestFlight test | Everything in section 4 marked "19" | `CHUNKY_PRO_ON_SALE = NO` |

**Step 18, texts that become false:**
- `OnboardingView` page 1: "senza account da creare e senza pubblicità né dati raccolti". Suggested: "Senza pubblicità. Nessun account obbligatorio: i tuoi fumetti restano tuoi." Also its header comment about prices.
- `Metadata/AppStore/localizations.json`, 7 languages: upscaling and tint/contrast are listed as standard. Mark Pro features as requiring a purchase. The Italian text says "Nessun tracciamento": still true, but name the optional services.
- `README.md` (features, privacy, build without IDs), `docs/roadmap.md`, release notes, screenshots that show Pro features.
- `PrivacyInfo.xcprivacy` declares no collected data: re-check together with the App Store privacy answers.

**Step 19, order:**
1. `firstProBuild` = `202612240000`: every free build is dated 23 December 2026 or earlier (to confirm in App Store Connect for all three platforms).
2. `release-appstore.sh` refuses a build that sells Pro without a number above it (`Scripts/check-pro-build.sh`). The switch for Release builds is in `Config/Services.local.xcconfig`.
3. Release iOS, Mac and tvOS together. Do not ship another free build after the cutoff.
4. Test the production early-user path right after release: sandbox cannot prove it.

## 4. What only the owner can supply or approve

| Item | Where | Blocks |
|---|---|---|
| Paid Apps agreement, tax, bank details, EU trader status | App Store Connect, Business | 19 |
| Product `com.scunio.Chunky.pro`, non-consumable, 7.99 EUR, names in 7 languages, review screenshot, submitted **with** 1.1.0 | App Store Connect | 19 |
| Family Sharing yes/no. I suggest yes; check first, as I believe it cannot be turned off later | App Store Connect | 19 |
| List of every version and build number ever released, per platform | App Store Connect | 19 |
| Confirm Xcode Cloud will not ship Pro builds | App Store Connect | 19 |
| Privacy answers and updated scunio.com/privacy (trackers and cloud are optional and direct from device to service) | App Store Connect, site | 17, 19 |
| AniList client ID, redirect `chunky://oauth/anilist`; licence email | anilist.co/settings/developer | 17 |
| MyAnimeList authorization and client ID, redirect `chunky://oauth/mal` | MAL support form, myanimelist.net/apiconfig | 16 |
| Dropbox app key, read-only scopes, custom redirect (verify) | dropbox.com/developers/apps | 17 |
| Dropbox production approval: at 50 linked users there are 2 weeks to get it, and Dropbox will not review earlier | Same | Growth after release |
| Microsoft Entra registration: personal and work accounts, public client, "Mobile and desktop applications" redirect (verify custom scheme) | entra.microsoft.com | 17 |
| 3–6 icons at 1024×1024, no transparency, own artwork | Owner | 15 |
| Approval of price, texts, commits and submission | Owner | 18, 19 |

**IDs and the public repo:** client IDs are not secret, but keep them in the gitignored `Services.local.xcconfig` so forks do not use them. **No client secret goes in the app or repo.** The release script should print which services are configured, so a missing ID is noticed.

## 5. Risks

- **Early users:** only those who downloaded before Pro **and** had read something before 10 January 2027 get it free. A wrong cutoff either locks loyal users or gives Pro away. The resolver tests, the last-known-state rule and the script check cover this. "Ripristina" must also re-check the early-user status.
- **Mixed versions over iCloud:** older Chunky versions read an unknown server kind as OPDS. A synced Kavita, Dropbox or OneDrive account will show an error there until that device updates. Say so in the release notes.
- **App Review:** 3.1.1 needs a visible Restore. Give reviewers notes, a demo Kavita or Komga server and tracker instructions. 5.2.2 (third-party services) is another reason to hold MAL.
- **MIT licence:** anyone can build a copy with Pro unlocked. Accept it; do not add obfuscation.
- **Reader regressions:** step 6 touches the most delicate code. It can be left out of a release without affecting other steps.

## 6. Suggested releases

- **1.0.28, free:** steps 1–6.
- **1.1.0, Pro:** steps 7–11 and 18–19, plus whichever of 12, 13, 15 and 17 are unblocked.
- **1.2:** text EPUB (step 14) and MyAnimeList. It is the largest item and should not delay Pro. If the owner wants it at launch, do step 14 before 18.

Sources: [originalAppVersion](https://developer.apple.com/documentation/storekit/apptransaction/originalappversion), [originalPlatform](https://developer.apple.com/documentation/storekit/apptransaction/originalplatform), [AniList docs](https://github.com/AniList/docs), [MAL API agreement](https://myanimelist.net/static/apiagreement.html), [MAL authorization](https://myanimelist.net/apiconfig/references/authorization), [Kavita API](https://wiki.kavitareader.com/guides/api/), [Dropbox developer guide](https://www.dropbox.com/developers/reference/developer-guide), [Microsoft redirect URIs](https://learn.microsoft.com/en-us/entra/identity-platform/reply-url)

### Critical Files for Implementation
- /Users/lorenzosalami/Developer/Scunio/Chunky/Sources/Chunky/Views/ReaderView.swift
- /Users/lorenzosalami/Developer/Scunio/Chunky/Sources/Chunky/Models/RemoteAccountEntity+Extensions.swift
- /Users/lorenzosalami/Developer/Scunio/Chunky/Sources/Chunky/Views/AccountsView.swift
- /Users/lorenzosalami/Developer/Scunio/Chunky/Sources/Chunky/Views/ReaderPageContentViews.swift
- /Users/lorenzosalami/Developer/Scunio/Chunky/project.yml