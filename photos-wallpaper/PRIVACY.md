# Photos Wallpaper Privacy

Photos Wallpaper is a local macOS menu bar app. It uses your Photos library to choose images for your desktop wallpaper and, if you ask it to, it can add the current wallpaper photo(s) to a Photos album, called 'Photos Wallpaper'. The app performs this work locally using macOS Photos services. If an image is stored only in iCloud, Photos may download it. Album changes may sync through your existing iCloud Photos settings; Photos Wallpaper does not operate a cloud service or receive your photos.

## The Short Version

- Your photos are not uploaded.
- Your wallpaper history is not uploaded.
- There are no accounts, analytics, advertising services, or server-side databases.
- The app reads from your Photos library, asks macOS to set an image as wallpaper, can add selected wallpaper photos to a Photos album, and writes a small amount of local app data.

## Photos Access

Photos Wallpaper asks macOS for permission to read and update your Photos library. That access is needed so the app can pick photo assets, render image data for the wallpaper, and add current wallpaper photos to the Photos Wallpaper album if you choose that menu item or run its AppleScript album command.

Photos Wallpaper does not modify, delete, move, tag, favorite, or otherwise edit your photos. The only Photos library change it makes is creating the Photos Wallpaper album if needed and adding selected existing photo assets to that album if you ask it to.

## Photos Wallpaper Album

When you choose "Find Current Wallpaper in Photos", or run the matching AppleScript command, Photos Wallpaper looks up the photos it set as wallpaper and adds them to an album named "Photos Wallpaper" in your Photos library.

Adding a photo to that album does not duplicate, edit, or move the photo. It only adds the existing Photos asset to the album. If you later remove a photo from that album in Photos, the original photo remains in your library unless you explicitly delete it from Photos.

If you then choose "Open Album", Photos Wallpaper asks Photos to display the Photos Wallpaper album. macOS may ask for Automation permission the first time. Photos Wallpaper sends this request only when you choose "Open Album"; it does not otherwise control Photos.

## Local Settings

The app stores a few settings locally on your Mac:

- the wallpaper refresh frequency you selected
- your keyboard shortcut and the identifier of the Photos Wallpaper album
- whether the app should start at login, if you enable that option
- local wallpaper history
- local runtime diagnostics

## Screenshot and Utility Filtering

The app filters screenshots, receipts and documents from all scheduled and manual wallpaper changes. It excludes screenshots using Photos metadata and uses Apple's Vision framework on-device to identify utility images such as receipts and documents. This is a best-effort filter; aesthetic quality scores do not affect selection. Vision utility classification requires macOS 15 or later; on older supported Macs, only screenshot exclusion is available.

With a schedule selected, the app keeps up to ten eligible photo references ready for rotation. With No Schedule selected, the app accesses your Photos library only when you use a command that needs it, such as “Change Wallpaper Now” or “Find Current Wallpaper in Photos”.

Classification uses a temporary, upright rendition up to 512 pixels from Photos. If needed, Photos may download it through your existing iCloud Photos settings. The app releases these images after classification. Successful utility classifications are cached locally, with the Photos asset identifier and last-edit date, in a bounded cache. Edited photos can be classified again. Failed classifications are skipped without retrying during the current session.

## Login and Wake Scheduling

To run schedules such as "When I log in" at the right time, Photos Wallpaper reads local macOS session state, including whether this user owns the active console session and the current user's graphical login session identifier. It uses that information only to decide whether a wallpaper cycle should run.

## Wallpaper History

When a wallpaper is applied, Photos Wallpaper writes a plain-text history entry for the current app session. You can view this from the app's Logs menu.

History entries may include:

- the photo filename, when Photos provides one
- the photo creation date, when available
- the Photos asset identifier
- the display name or screen number
- the time the wallpaper was applied

History entries are kept for the current app session and cleared when Photos Wallpaper starts, so the app does not build up a long-term record of wallpaper activity. The history log is kept locally and is not sent anywhere by the app.

## Runtime Diagnostics

Photos Wallpaper also keeps a local diagnostics log to make troubleshooting possible. You can view this from the app's Logs menu.

Diagnostics entries may include:

- wallpaper cycle timing and schedule changes
- Photos permission state and library asset counts
- Photos asset identifiers for selected photos and for candidates skipped as screenshots or utility images
- generated wallpaper file paths
- success or failure messages from wallpaper updates
- app errors useful for troubleshooting

The runtime log starts fresh each time Photos Wallpaper launches. It stays on your Mac.

## Error Log

Photos Wallpaper keeps a separate local error log across launches. To view it, open Logs and hold down the Option key to reveal Show Error Log.

The log records errors, unexpected exits and crash summaries supplied by macOS. Entries include the time, app and macOS versions, and may include numeric error codes, signals and exception codes. Crash summaries show when the app received the report and when the reporting period ended. The app uses a small marker file to detect when the previous session ended unexpectedly, including after a force quit or power loss.

The error log is limited to 1 MB. When it rolls over, it records the truncation time and keeps up to ten recent entries. It contains no photos, photo identifiers, filenames or file paths. Photos Wallpaper does not send these logs anywhere.

## Temporary Wallpaper Files

macOS wallpaper APIs work with files, so Photos Wallpaper writes generated wallpaper images into a local app cache before asking macOS to use them as desktop wallpaper. The app marks those generated files as hidden and removes old generated wallpaper files as it continues running. Cleanup protects current desktop URLs and keeps the most recent generated image per display. Other unreferenced files have a seven-day grace period for disconnected displays and other Spaces; macOS does not expose all inactive Space wallpaper references through this API.

## What Never Leaves Your Mac

Photos Wallpaper does not:

- upload your photos
- upload your wallpaper history
- upload your diagnostics log
- create or require an online account
- send your data to a server
- use analytics services
- use advertising services

## Data Flow

The data flow is intentionally simple:

1. Photos Wallpaper reads image data from your Photos library after you grant permission.
2. It creates a local wallpaper image file for the relevant display.
3. It asks macOS to apply that file as desktop wallpaper.
4. If you choose "Find Current Wallpaper in Photos" or run the matching AppleScript command, it adds the current wallpaper photo assets to the Photos Wallpaper album.
5. If you then choose "Open Album", it asks Photos to display that album.
6. It writes local history and diagnostics entries as described above.

© Stuart Dunkeld 2026
