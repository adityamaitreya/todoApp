# Today

A shared task list for Nothing Phone (Android) and Linux Mint Cinnamon. Both apps use Flutter, an account-scoped SQLite cache and Supabase email/password authentication. PostgreSQL is the shared source for synced tasks. First sign-in requires a connection.

## Install the included Linux x64 release

From this extracted folder run `bash tool/install_desklet.sh`. The archive includes the compiled Linux release and updated Cinnamon desklet. For an existing installation, log out of Cinnamon and back in after installing so the new resident app and widget code load together. For a first installation, add Today in System Settings → Desklets.

Type a task in the main screen and press Enter or select **+** to save it for today. The calendar button lets you choose a different date. On Cinnamon, use **+** or Enter in the desklet. Its settings include panel opacity from 0–100% and optional completion sound. On Android the half-circle cycles between glass, clear and smoke. Task controls have ripple feedback and an overflow count links to the full list.

## Run on Linux Mint and Android

1. Install Flutter stable (3.32 or newer, Kotlin DSL Android template), the Linux desktop build dependencies, SQLite runtime and the Android toolchain. Run `flutter doctor -v` and `flutter devices` to check Linux and the connected phone. The desktop build requires GTK 3, Clang, CMake, Ninja and pkg-config.
2. In your Supabase project, enable Email in Authentication → Sign In / Providers. Configure the confirmation email and Site URL if confirmation is enabled. In SQL Editor, run `supabase/migrations/001_tasks.sql` once against a new project. The migration creates both tables, account-scoped access policies, the write function and the Realtime publication entry.
3. The included `config.json` already points to your Supabase project. Both builds read it through `--dart-define-from-file=config.json`.
4. Generate the platform projects, register the widgets and get the Dart packages.

   ```bash
   python3 tool/bootstrap.py
   flutter analyze
   flutter run -d linux --dart-define-from-file=config.json
   ```

5. Use **Create an account**. If prompted, confirm your email, then sign in. On Android, enable USB debugging, connect the phone, and use the device identifier printed by `flutter devices`.

   ```bash
   flutter run -d <android-device-id> --dart-define-from-file=config.json
   ```

   Sign in with the same account on both devices. To produce an APK for local installation, run `flutter build apk --dart-define-from-file=config.json`. The output is `build/app/outputs/flutter-apk/app-release.apk`. The generated template's signing configuration is for local development.

## Put the list on both home screens

**Nothing Phone.** Long-press the home screen, open Widgets, find Today and drag it into place. Resize vertically to show up to six rows. Tap a checkbox to complete or reopen, a task title to edit, the plus button to add, or the half-circle to change opacity. The caption counts completed tasks due today. Android schedules catch-up with WorkManager while a widget is installed. Widget edits enqueue an additional network-constrained job. Android controls background timing.

**Cinnamon.** Quit the debug app before switching to the installed release build. Build the release and install the desklet under your current Linux account.

```bash
flutter build linux --release --dart-define-from-file=config.json
bash tool/install_desklet.sh
```

Open System Settings → Desklets and add Today. Select **Open task list** to sign in. Enter a title and press Enter to add a task due today, click a row to toggle it or use the full task list to edit the title/date or remove it. Adjust opacity in the desklet settings. The desklet shows up to eight rows and checks SQLite every five seconds. It starts one resident app process for sync. Once launched by the desklet, closing the task window hides it until you open it again. Signing out clears the active account shown by both app and widget on that device.

## Offline and sync behavior

- New, edited, completed, reopened and removed tasks are committed to SQLite immediately. A local history event is recorded in the same transaction.
- The app uploads pending changes, pulls account records in pages and merges them locally. Supabase Realtime wakes the task screen on remote writes. A 30-second retry and resume checks cover lost notifications and reconnections.
- A task's largest (revision, device UUID) pair wins. Simultaneous edits to the same task resolve as a whole record. Deletions use versioned tombstones to prevent older changes bringing back a removed task. Retry acknowledgments clear only writes already covered by the received version.
- The activity panel shows the latest 100 local or downloaded events. History is ordered by device-recorded UTC time. Task due dates are local calendar dates.
- Local data stays under the signed-in account's ID. Signing back into that account resumes its queue. The full app and each widget read the same per-device database.

## Verification

Run `python3 -m unittest discover -s tests -v` from the project directory. The suite runs the production desklet helper and the SQLite schema and merge statements from the app. It covers offline completion/reopening, invalid titles, stale widget actions after sign-out/account changes and deterministic retry/deletion behavior.

For the first live check, sign into both devices, add a task on the phone and confirm it appears in Cinnamon. Disconnect the phone, change the date on Linux and complete the task on the phone. Reconnect and verify that both settle on the same contents and the history appears on each. Remove it on Linux, restart both apps, then sign into a second account and verify that neither widget shows the previous account's tasks.

The source archive requires the platform bootstrap in step 4. A live Supabase project, Flutter compilation, Android launcher rendering and a Cinnamon session are required to validate the full installation.

## Enable Continue with Google

1. In Google Cloud, configure the OAuth consent screen for Today. If the Google app is in Testing, add your Google account as a test user.
2. Create an OAuth client of type **Web application**. For this Supabase project, set the authorized redirect URI to `https://jpgotfaqvfpksuursmky.supabase.co/auth/v1/callback`.
3. Open Supabase Authentication → Sign In / Providers → Google. Enable Google, enter the Google client ID and secret, and save. Keep the secret in Supabase.
4. Open Authentication → URL Configuration → Redirect URLs and add `dev.aditya.today://auth/callback` exactly.
5. Reinstall the updated app on Android. On Cinnamon, run the included desklet installer to register the callback with your desktop, then restart the resident app. Click **Continue with Google**, complete consent in your browser, and allow it to open Today.

Use the same Google account on both devices. For an existing email/password account, use the same verified email and check that your tasks appear.

## Local task reminders

Open the bell in Today, enable reminders for the device, choose five ordered local times and save. Android asks for notification permission and checks roughly every 15 minutes using WorkManager. Cinnamon uses a systemd user timer with notify-send during the desktop session. Each check reads the active account's tasks due on the current local date. Empty days and completed midday lists stay quiet. A delayed check can deliver the most recent slot up to 59 minutes late. The reminder switch and times are stored on each device.
# todoApp
