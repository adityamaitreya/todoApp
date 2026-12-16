# Today — application and architecture guide

Today is an offline-first task manager for **Android and Linux Mint Cinnamon**. A user can add a task on the phone, complete it on the desktop and see the same list on both devices. Each device keeps a SQLite database so that edits and reminders work offline after sign-in. Supabase connects devices through the user's account. Windows is a possible future port.

## What the app can do

| Capability | How it works for the user |
|---|---|
| Manage tasks | Quick-add a task for today, pick another due date, edit its title, reschedule, complete, reopen or remove it. The main screen groups overdue, today and upcoming tasks and shows progress for today. |
| Keep notes | A separate Notes section (bottom navigation) works like Google Keep: text notes and checklists, pin, colors, labels, archive, make a copy, grid or list view and search. Checklist items nest like Notion: Tab/Shift+Tab or the indent buttons make sub-items, dragging moves an item with its sub-items, and checking a parent checks its children. The editor saves as you type; **Save** (Ctrl+S) saves and closes. Delete and archive offer undo. Notes sync across devices like tasks. |
| Review activity | Expand Completed to reopen a task. Activity history shows recent additions, edits, completions, reopenings and removals, with UTC timestamps. |
| Use one account across devices | Sign up or sign in with email and password, optionally reveal the password while typing, or continue with Google. Each device maintains its own session. |
| Work offline | Changes are saved on the device and queued for upload. Reopening the app, a scheduled check or a remote change can start a sync. |
| Use the Android home screen | A resizable widget shows up to six tasks depending on available space. Tap a checkbox to toggle completion, a title to edit, or the plus button to open task entry. The widget offers three background opacity settings. |
| Use the Cinnamon desktop | The desklet shows up to eight tasks. Add a task inline with Enter or the plus button, toggle completion, adjust opacity or open the full list. Completion sound is optional. |
| Receive reminders | Enable reminders separately on either device. Choose five local times for a morning plan, three pending-task checks and an evening summary. |

## How the components connect

```mermaid
flowchart TD
  UI["Flutter task screen"] <--> DB["SQLite on this device"]
  Widget["Android widget or Cinnamon desklet"] <--> DB
  DB --> Reminder["Local reminder worker"]
  Reminder --> Notice["System notification"]
  DB <--> Sync["Dart sync service"]
  Auth["Supabase Auth"] -->|User session| Sync
  Sync <-->|Account-scoped reads and writes| Cloud["Supabase PostgreSQL"]
  Cloud -->|Task change| RT["Supabase Realtime"]
  RT -->|Request a sync| Sync
```

The same arrangement runs on each device. A widget edits its device's SQLite database. The sync service carries that change through Supabase to other signed-in devices. Reminders read SQLite directly, so a phone that is offline uses its latest local task list.

## Technology stack and source map

| Layer | Technologies | Responsibility and entry point |
|---|---|---|
| Shared app | Flutter, Dart, Material 3 | Authentication screens, task editor, date and time pickers, grouped lists, progress, activity and settings. [Main app](lib/main.dart) · [Reminder settings](lib/reminders.dart) |
| Local persistence | SQLite, Dart packages `sqflite`, `sqflite_common_ffi`, `path` and `uuid` | Android uses the SQLite plugin. Linux opens SQLite through Dart FFI. The store creates tables and triggers and generates stable task and device IDs. [Store](lib/store.dart) |
| Account and cloud services | `supabase_flutter`, Supabase Auth, Google OAuth, PostgreSQL, PostgreSQL functions, Row Level Security and Supabase Realtime | Auth establishes identity. PostgreSQL holds shared records. Policies restrict access by user. Realtime signals that a client should fetch changes. [Sync service](lib/sync.dart) · [Database migration](supabase/migrations/001_tasks.sql) |
| Android integration | Kotlin, Android XML resources, AppWidgetProvider, RemoteViews, PendingIntent, Flutter method channels, AndroidX WorkManager and NotificationCompat | Widget rendering and actions, native notification permission, background sync and reminder delivery. [Android integration sources](android-widget) · [Packaged Android app](android/app/src/main) |
| Linux integration | C++, GTK, GLib/GIO, Cinnamon JavaScript, St/Clutter, Python 3 and its SQLite module | The GTK runner hosts Flutter. The desklet starts or reuses the resident app and calls a Python helper to read or edit SQLite. [GTK runner](linux-integration/my_application.cc) · [Desklet](cinnamon/today@todoapp) |
| Local scheduling | Android WorkManager, Linux systemd user services and timers, Python and `notify-send` | At delivery time, calculate the reminder from current tasks and send it through the operating system. [Android worker](android-widget/ReminderWorker.kt) · [Linux helper](assets/reminder.py) |
| Build and verification | Flutter SDK, Gradle/Kotlin DSL and Android SDK, Linux CMake/Ninja and GTK, Python unittest, Bash | Build the platform runners, install the Linux bundle and exercise SQLite behavior. [Build instructions](README.md) · [Tools](tool) · [Tests](tests) · [Pinned package versions](pubspec.lock) |

## How a task moves from phone to laptop

Suppose you complete **Submit PPR** on your phone while it is offline.

1. The phone updates the task in SQLite, increments its revision, records the device ID and marks the row dirty. A SQLite trigger records the completion event in the same transaction. The phone can show the new state immediately.
2. When connectivity is available, the sync service sends the pending task to the PostgreSQL function `put_todo`. The function checks the authenticated owner before accepting the update.
3. The phone fetches its account's task rows in ID order, 200 at a time, including deletion records. When the returned version covers the local change, the local dirty flag clears. A newer local edit stays pending. History events upload separately with stable IDs so retries do not duplicate them.
4. A signed-in laptop with the task screen open receives a Realtime notification and runs its own sync. Its next periodic check can also pick up the update. The laptop merges the task into SQLite, and the Cinnamon desklet picks it up on its next five-second refresh.

**Concurrent offline edits.** If both devices change the same task, the larger revision wins. At equal revisions, the writer device UUID breaks the tie consistently. The entire winning row is used. For example, a title edit on one device and a completion on the other can conflict even though the edits touched different fields. Removal writes a versioned deletion marker so an older queued edit cannot restore the task.

**When sync runs.** The task screen syncs on startup, resume, local edits, Realtime changes and a 30-second timer. On Linux, the resident app can keep syncing while its window is hidden. Installing the Android widget schedules a network-constrained background check at a 15-minute interval. Toggling a task from the widget also queues a one-time sync. Android controls actual background execution time.

## Where data lives

| Record | Stored on the device | Shared through Supabase |
|---|---|---|
| Task | `tasks` holds owner, task ID, title, local due date, completion and deletion flags, revision, writer and dirty flag. | `public.todo_tasks`, keyed by owner and task ID. The dirty flag is local. |
| Note | `notes` holds owner, note ID, title, body, kind (`text` or `list`; list bodies are indented `- [ ]` lines), color, labels, pinned and archived flags, UTC edit time, deletion flag, revision, writer and dirty flag. | `public.todo_notes` via `put_note`, same (revision, writer) rule as tasks. Apply [migration 002](supabase/migrations/002_notes.sql) then [003](supabase/migrations/003_note_lists.sql). |
| Activity | `events` holds event ID, owner, title, action, UTC time and upload status. | `public.todo_events`. Clients download the latest 100 account events; the activity panel displays up to 100. |
| Device preferences | `settings` holds the device ID, active account, reminder switch, times and last delivered slots. Widget appearance is managed by each platform. | Reminder times and widget appearance are device-specific. |
| Sign-in session | The Supabase SDK persists the session on the device. Signing out clears the active account selection; cached tasks remain associated with their owner. | Supabase Auth manages account identity. Database policies match each row's owner to the signed-in user. |

On Linux the database is `$XDG_DATA_HOME/todo_app/tasks.db`, normally `~/.local/share/todo_app/tasks.db`. On Android it is `tasks.db` in the application's database directory. The native widget, notification worker and Flutter app on a given device use that same file.

## Sign-in and Google callbacks

The app reads `SUPABASE_URL` and `SUPABASE_PUBLISHABLE_KEY` from Flutter build definitions. Email/password sign-in goes to Supabase Auth. For Google sign-in, Today opens the system browser, Google returns to Supabase, and Supabase returns an authorization code to the app. The session then identifies whose tasks to display and sync.

| Configure in | Value for this project |
|---|---|
| Google Cloud OAuth web client → authorized redirect URI | `https://jpgotfaqvfpksuursmky.supabase.co/auth/v1/callback` |
| Supabase Auth → allowed redirect URLs for Android | `dev.aditya.today://auth/callback` |
| Supabase Auth → allowed redirect URLs for the current Linux app | `http://127.0.0.1:43823/auth/callback` |

On Android an intent filter delivers the callback to Today. On Linux the running app listens on the loopback interface during sign-in, exchanges the code for a session and responds to the browser. The listener expires after ten minutes. Configure the Google client secret in Supabase's provider settings; the distributed app only needs its public project configuration.

## Reminder delivery

The default local times are **08:00**, **11:00**, **14:00**, **17:00** and **21:30**. At each check the worker finds the most recent slot less than an hour old, reads non-deleted tasks due today for the active account and checks whether that slot has already been delivered. Pending reminders include up to two titles. The evening summary counts completed tasks against all tasks due today. Empty days stay quiet, and daytime reminders are skipped once everything due today is complete.

Android uses a periodic WorkManager job and requests notification permission where required. Linux installs a systemd user timer that checks each minute and invokes the Python helper. Delivery depends on OS scheduling, permissions and the desktop session. No cloud push service or AI summarization API is required.

## Running and checking the project

From the project root, run `python3 -m unittest discover -s tests -v` for the offline storage and reminder tests. They cover account switching, stale widget actions, completion/reopening, invalid titles, sync retries, deletion conflicts, reminder counts and duplicate suppression.

Build with `flutter build apk --release --dart-define-from-file=config.json` on the Android toolchain, or `flutter build linux --release --dart-define-from-file=config.json` on Linux. After the Linux build, `bash tool/install_desklet.sh` installs the bundle, desktop launcher and Cinnamon desklet. See the [README](README.md) for initial setup. To check the complete system, sign into both devices, complete a task offline, reconnect and verify that the other device shows the completion. Google consent, launcher behavior and actual notification delivery require device checks beyond the automated SQLite tests.
