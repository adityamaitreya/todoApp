import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'notes.dart';
import 'store.dart';
import 'reminders.dart';
import 'sync.dart';

const accent = Color(0xffd9ed90);
const ink = Color(0xff171b15);
const panel = Color(0xff252a23);
const coral = Color(0xffffa488);
String day(DateTime d) => d.toIso8601String().substring(0, 10);
bool taskScreenActive = false;

// An unmapped Cinnamon window may never paint a first frame. Keep the
// desklet's session and queue moving even before the task screen mounts.
void keepDeskletConnected(Store store) {
  bool busy = false;
  Future<void> tick() async {
    if (busy || taskScreenActive) return;
    busy = true;
    try {
      final api = Supabase.instance.client;
      final owner = api.auth.currentUser?.id;
      await store.activate(owner);
      if (owner != null) await TaskSync(store, api, owner).run();
    } catch (_) {
      /* The SQLite queue is retried on the next tick. */
    } finally {
      busy = false;
    }
  }

  unawaited(tick());
  Timer.periodic(const Duration(seconds: 30), (_) => tick());
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  Widget screen;
  try {
    const url = String.fromEnvironment('SUPABASE_URL');
    const key = String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');
    if (url.isEmpty || key.isEmpty)
      throw const FormatException(
        'Set SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY in config.json, then rebuild.',
      );
    await Supabase.initialize(url: url, anonKey: key);
    final store = await Store.open();
    if (Platform.isLinux) keepDeskletConnected(store);
    screen = Gate(store);
  } catch (e) {
    screen = Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('Setup required\n$e'),
        ),
      ),
    );
  }
  runApp(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Today',
      theme: ThemeData(
        brightness: Brightness.dark,
        useMaterial3: true,
        scaffoldBackgroundColor: ink,
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: panel,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: BorderSide.none,
          ),
        ),
        checkboxTheme: CheckboxThemeData(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
        ),
        colorScheme: ColorScheme.fromSeed(
          seedColor: accent,
          brightness: Brightness.dark,
          primary: accent,
        ),
      ),
      home: screen,
    ),
  );
}

class Gate extends StatefulWidget {
  final Store store;
  const Gate(this.store, {super.key});
  @override
  State<Gate> createState() => _GateState();
}

class _GateState extends State<Gate> {
  final auth = Supabase.instance.client.auth;
  StreamSubscription<AuthState>? sub;
  String? owner;
  bool ready = false;
  @override
  void initState() {
    super.initState();
    update(auth.currentUser?.id);
    sub = auth.onAuthStateChange.listen(
      (_) => update(auth.currentUser?.id),
      onError: (Object _) {},
    );
  }

  Future<void> update(String? id) async {
    await widget.store.activate(id);
    if (mounted && id == auth.currentUser?.id)
      setState(() {
        owner = id;
        ready = true;
      });
  }

  @override
  void dispose() {
    sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => !ready
      ? const Scaffold(body: Center(child: CircularProgressIndicator()))
      : owner == null
      ? const Login()
      : Home(widget.store, owner!, key: ValueKey(owner));
}

/// Tasks and Notes as two sections. Both stay mounted so the task screen keeps
/// its sync loop running while notes are open.
class Home extends StatefulWidget {
  final Store store;
  final String owner;
  const Home(this.store, this.owner, {super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  int section = 0;
  @override
  Widget build(BuildContext context) => Scaffold(
    body: IndexedStack(index: section, children: [
      Today(widget.store, widget.owner),
      Notes(widget.store, widget.owner),
    ]),
    bottomNavigationBar: NavigationBar(
      selectedIndex: section,
      backgroundColor: panel,
      height: 64,
      onDestinationSelected: (i) => setState(() => section = i),
      destinations: const [
        NavigationDestination(icon: Icon(Icons.check_circle_outline), selectedIcon: Icon(Icons.check_circle), label: 'Tasks'),
        NavigationDestination(icon: Icon(Icons.sticky_note_2_outlined), selectedIcon: Icon(Icons.sticky_note_2), label: 'Notes'),
      ],
    ),
  );
}

// On Linux the browser hands Google's result back over loopback HTTP instead
// of a custom URL scheme, so it does not depend on xdg-open, the browser's
// protocol prompt or D-Bus reaching the resident app. Add this exact URL to
// Supabase → Authentication → URL Configuration → Redirect URLs.
const linuxCallbackPort = 43823;
const linuxRedirect = 'http://127.0.0.1:$linuxCallbackPort/auth/callback';
HttpServer? _callbackServer;

String _escape(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

String _callbackPage(String? failure) => '''<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>Today</title></head>
<body style="font-family:sans-serif;background:#171b15;color:#eee;display:grid;place-items:center;height:100vh;margin:0">
<div style="text-align:center"><h2>${failure == null ? 'Signed in to Today' : 'Sign-in failed'}</h2>
<p>${failure == null ? 'You can close this tab and return to the app.' : _escape(failure)}</p></div>
</body></html>''';

/// Listens once on [linuxRedirect] and exchanges the returned code for a
/// session. The server lives outside the Login widget, which is disposed as
/// soon as the session arrives.
Future<void> listenForLinuxCallback(void Function(String) onFailure) async {
  await _callbackServer?.close(force: true);
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, linuxCallbackPort);
  _callbackServer = server;
  final expiry = Timer(const Duration(minutes: 10), () => server.close(force: true));
  unawaited(() async {
    try {
      await for (final request in server) {
        if (request.uri.path != '/auth/callback') {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          continue;
        }
        final q = request.uri.queryParameters;
        String? failure = q['error_description'] ?? q['error'];
        final code = q['code'];
        if (failure == null && code == null) failure = 'Google did not return a sign-in code.';
        if (failure == null) {
          try {
            await Supabase.instance.client.auth.exchangeCodeForSession(code!);
          } on AuthException catch (e) {
            failure = e.message;
          } catch (_) {
            failure = 'Could not finish Google sign-in. Try again.';
          }
        }
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.html
          ..write(_callbackPage(failure));
        await request.response.close();
        if (failure != null) onFailure(failure);
        break;
      }
    } finally {
      expiry.cancel();
      await server.close(force: true);
      if (identical(_callbackServer, server)) _callbackServer = null;
    }
  }());
}

class Login extends StatefulWidget {
  const Login({super.key});
  @override
  State<Login> createState() => _LoginState();
}

class _LoginState extends State<Login> {
  final email = TextEditingController(), password = TextEditingController();
  bool signup = false, busy = false, passwordVisible = false;
  StreamSubscription<AuthState>? loginEvents;

  @override
  void initState() {
    super.initState();
    loginEvents = Supabase.instance.client.auth.onAuthStateChange.listen(
      (_) {},
      onError: (Object error) {
        if (mounted && error is AuthException) setState(() => message = error.message);
      },
    );
  }

  Future<void> continueWithGoogle() async {
    if (busy) return;
    setState(() {busy = true; message = '';});
    try {
      if (Platform.isLinux) {
        try {
          await listenForLinuxCallback((failure) {
            if (mounted) setState(() => message = failure);
          });
        } on SocketException {
          if (mounted) setState(() => message = 'Port $linuxCallbackPort is in use. Close the program using it and try again.');
          return;
        }
      }
      final opened = await Supabase.instance.client.auth.signInWithOAuth(
        OAuthProvider.google,
        redirectTo: Platform.isLinux ? linuxRedirect : 'dev.aditya.today://auth/callback',
        authScreenLaunchMode: LaunchMode.externalApplication,
      );
      if (mounted) setState(() => message = opened
        ? 'Finish signing in with Google in your browser.'
        : 'Could not open your browser. Try again.');
    } on AuthException catch (error) {
      if (mounted) setState(() => message = error.message);
    } catch (_) {
      if (mounted) setState(() => message = 'Could not start Google sign-in. Check your connection and browser.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }
  String message = '';
  Future<void> submit() async {
    if (busy) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      final auth = Supabase.instance.client.auth;
      if (signup) {
        final result = await auth.signUp(
          email: email.text.trim(),
          password: password.text,
        );
        if (result.session == null && mounted)
          setState(() {
            message = 'Check your email to confirm your account, then sign in.';
            signup = false;
          });
      } else {
        await auth.signInWithPassword(
          email: email.text.trim(),
          password: password.text,
        );
      }
    } on AuthException catch (e) {
      if (mounted) setState(() => message = e.message);
    } catch (_) {
      if (mounted)
        setState(
          () => message =
              'Could not reach Supabase. Check your connection and try again.',
        );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    loginEvents?.cancel();
    email.dispose();
    password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(alignment: Alignment.centerLeft, child: ClipRRect(borderRadius: BorderRadius.circular(16), child: Image.asset('assets/today.png', width: 72, height: 72, excludeFromSemantics: true))),
              const SizedBox(height: 16),
              Text(
                signup ? 'Create account' : 'Sign in to Today',
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              const SizedBox(height: 24),
              TextField(
                controller: email,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Email'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: password,
                obscureText: !passwordVisible,
                autocorrect: false,
                enableSuggestions: false,
                onSubmitted: (_) => submit(),
                decoration: InputDecoration(labelText: 'Password',
                  suffixIcon: IconButton(
                    tooltip: passwordVisible ? 'Hide password' : 'Show password',
                    onPressed: () => setState(() => passwordVisible = !passwordVisible),
                    icon: Icon(passwordVisible ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                  ),
                ),
              ),
              if (message.isNotEmpty) Text(message),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: busy ? null : submit,
                child: Text(signup ? 'Create account' : 'Sign in'),
              ),
              const SizedBox(height: 8),
              OutlinedButton(onPressed: busy ? null : continueWithGoogle,
                child: const Text('Continue with Google')),
              TextButton(
                onPressed: busy
                    ? null
                    : () => setState(() {
                        signup = !signup;
                        passwordVisible = false;
                        message = '';
                      }),
                child: Text(
                  signup
                      ? 'Already have an account? Sign in'
                      : 'Create an account',
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class Today extends StatefulWidget {
  final Store store;
  final String owner;
  const Today(this.store, this.owner, {super.key});
  @override
  State<Today> createState() => _TodayState();
}

class _TodayState extends State<Today> with WidgetsBindingObserver {
  final api = Supabase.instance.client;
  final bridge = const MethodChannel('todo/widget');
  Timer? timer;
  RealtimeChannel? channel;
  List<TaskRow> tasks = [];
  bool running = false, pending = false;
  String status = 'Loading tasks…';
  int loadId = 0;
  final draft = TextEditingController();
  final quickFocus = FocusNode();
  bool adding = false;
  final transitioning = <String>{};
  Future<void> quickAdd() async {
    final title = draft.text.trim();
    if (adding || title.isEmpty) return;
    setState(() => adding = true);
    try {
      await widget.store.add(widget.owner, title, day(DateTime.now()));
      if (!mounted) return;
      if (draft.text.trim() == title) draft.clear();
      quickFocus.requestFocus();
      await changed();
    } finally {
      if (mounted) setState(() => adding = false);
    }
  }

  Future<void> toggle(TaskRow row) async {
    final id = row['id'] as String;
    if (transitioning.contains(id)) return;
    setState(() => transitioning.add(id));
    final motion = !MediaQuery.disableAnimationsOf(context);
    try {
      await widget.store.edit(widget.owner, id, {
        'done': row['done'] == 1 ? 0 : 1,
      });
      if (motion) await Future<void>.delayed(const Duration(milliseconds: 170));
      if (mounted) await changed();
    } finally {
      if (mounted) setState(() => transitioning.remove(id));
    }
  }

  @override
  void initState() {
    super.initState();
    taskScreenActive = true;
    WidgetsBinding.instance.addObserver(this);
    channel = api
        .channel('tasks-${widget.owner}')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'todo_tasks',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'owner',
            value: widget.owner,
          ),
          callback: (_) => sync(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'todo_notes',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'owner',
            value: widget.owner,
          ),
          callback: (_) => sync(),
        )
        .subscribe();
    timer = Timer.periodic(const Duration(seconds: 30), (_) => sync());
    unawaited(sync());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widgetAction();
    });
    if (Platform.isAndroid)
      bridge.setMethodCallHandler((call) async {
        if (call.method == 'action') await widgetAction();
      });
  }

  Future<void> widgetAction() async {
    if (!Platform.isAndroid) return;
    final action = await bridge.invokeMethod<String>('takeAction');
    if (action == null || !mounted) return;
    if (action == 'add') {
      await editor();
      return;
    }
    final rows = await widget.store.visible(widget.owner);
    for (final r in rows) {
      if (r['id'] == action && mounted) {
        await editor(r);
        break;
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) sync();
  }

  Future<void> reload() async {
    final ticket = ++loadId;
    final rows = await widget.store.visible(widget.owner);
    if (mounted && ticket == loadId) setState(() => tasks = rows);
  }

  Future<void> sync() async {
    if (!mounted) return;
    if (running) {
      pending = true;
      return;
    }
    running = true;
    try {
      await reload();
      if (!mounted) return;
      setState(() => status = 'Syncing…');
      await TaskSync(widget.store, api, widget.owner).run();
      await reload();
      if (mounted) setState(() => status = 'Synced');
    } catch (_) {
      if (mounted) setState(() => status = 'Sync paused · tap to retry');
    } finally {
      running = false;
      if (pending && mounted) {
        pending = false;
        unawaited(sync());
      }
    }
  }

  Future<void> changed() async {
    await reload();
    await widget.store.refreshWidget();
    unawaited(sync());
  }

  Future<bool> editor([TaskRow? r, String initial = '']) async {
    var title = r?['title'] as String? ?? initial;
    var due = DateTime.parse(r?['due'] as String? ?? day(DateTime.now()));
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => AlertDialog(
          title: Text(r == null ? 'New task' : 'Edit task'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                initialValue: title,
                autofocus: true,
                maxLength: 240,
                onChanged: (v) => refresh(() => title = v),
                decoration: const InputDecoration(labelText: 'Task'),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.calendar_today_outlined),
                title: Text(day(due)),
                onTap: () async {
                  final d = await showDatePicker(
                    context: ctx,
                    initialDate: due,
                    firstDate: DateTime(1900),
                    lastDate: DateTime(2200),
                  );
                  if (d != null && ctx.mounted) refresh(() => due = d);
                },
              ),
            ],
          ),
          actions: [
            if (r != null)
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'delete'),
                child: const Text('Remove'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: title.trim().isEmpty
                  ? null
                  : () => Navigator.pop(ctx, 'save'),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (result == null || !mounted) return false;
    if (r == null) {
      await widget.store.add(widget.owner, title.trim(), day(due));
    } else {
      await widget.store.edit(
        widget.owner,
        r['id'] as String,
        result == 'delete'
            ? {'deleted': 1}
            : {'title': title.trim(), 'due': day(due)},
      );
    }
    await changed();
    return true;
  }

  Widget tile(TaskRow row) {
    final id = row['id'] as String;
    final done = (row['done'] == 1) != transitioning.contains(id);
    return Card(
      key: ValueKey(id),
      color: panel,
      margin: const EdgeInsets.only(bottom: 5),
      child: ListTile(
        contentPadding: const EdgeInsets.only(left: 4, right: 14),
        leading: Semantics(
          checked: done,
          child: IconButton(
            tooltip: done ? 'Reopen task' : 'Complete task',
            onPressed: () => toggle(row),
            icon: AnimatedContainer(
              duration: Duration(
                milliseconds: MediaQuery.disableAnimationsOf(context) ? 0 : 160,
              ),
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                color: done ? accent : Colors.transparent,
                borderRadius: BorderRadius.circular(done ? 12 : 8),
                border: Border.all(
                  color: done ? accent : Colors.white54,
                  width: 1.6,
                ),
              ),
              child: done
                  ? const Icon(Icons.check_rounded, size: 18, color: ink)
                  : null,
            ),
          ),
        ),
        title: Text(
          row['title'] as String,
          style: TextStyle(
            fontWeight: FontWeight.w500,
            color: done ? Colors.white60 : Colors.white,
            decoration: done ? TextDecoration.lineThrough : null,
          ),
        ),
        trailing: const Icon(
          Icons.edit_outlined,
          size: 16,
          color: Colors.white54,
        ),
        onTap: () => editor(row),
      ),
    );
  }

  @override
  void dispose() {
    draft.dispose();
    quickFocus.dispose();
    WidgetsBinding.instance.removeObserver(this);
    taskScreenActive = false;
    timer?.cancel();
    if (channel != null) api.removeChannel(channel!);
    if (Platform.isAndroid) bridge.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final today = day(DateTime.now()),
        completed = tasks.where((r) => r['done'] == 1).toList();
    final groups = <String, List<TaskRow>>{'Overdue': [], 'Today': []};
    for (final r in tasks.where((r) => r['done'] == 0)) {
      final date = r['due'] as String;
      (groups[date.compareTo(today) < 0
                  ? 'Overdue'
                  : date == today
                  ? 'Today'
                  : date] ??=
              [])
          .add(r);
    }
    final dueToday = tasks.where((r) => r['due'] == today);
    final doneToday = dueToday.where((r) => r['done'] == 1).length;
    final now = DateTime.now();
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(18, 18, 18, 40),
              children: [
                Row(
                  children: [
                    ClipRRect(borderRadius: BorderRadius.circular(9), child: Image.asset('assets/today.png', width: 36, height: 36, excludeFromSemantics: true)),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Today',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 20,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: sync,
                      icon: Icon(
                        status == 'Synced'
                            ? Icons.cloud_done_outlined
                            : Icons.sync,
                        size: 16,
                      ),
                      label: Text(
                        status.startsWith('Sync paused')
                            ? 'Retry sync'
                            : status,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Sign out',
                      onPressed: () =>
                          api.auth.signOut(scope: SignOutScope.local),
                      icon: const Icon(Icons.logout, size: 19),
                    ),
                  ],
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: OutlinedButton.icon(
                    onPressed: () => Navigator.push(context, MaterialPageRoute<void>(
                      builder: (_) => ReminderSettings(widget.store),
                    )),
                    icon: const Icon(Icons.notifications_outlined),
                    label: const Text('Reminders'),
                  ),
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(22),
                  decoration: BoxDecoration(
                    color: accent,
                    borderRadius: BorderRadius.circular(28),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              MaterialLocalizations.of(context)
                                  .formatMediumDate(now),
                              style: const TextStyle(
                                color: ink,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const Text(
                              'Today',
                              style: TextStyle(
                                fontSize: 54,
                                height: 1.15,
                                letterSpacing: -3,
                                fontWeight: FontWeight.w900,
                                color: ink,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              dueToday.isEmpty
                                  ? 'No tasks due today'
                                  : '$doneToday of ${dueToday.length} complete',
                              style: const TextStyle(color: ink),
                            ),
                          ],
                        ),
                      ),
                      SizedBox.square(
                        dimension: 74,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            SizedBox.expand(
                              child: TweenAnimationBuilder<double>(
                                duration: Duration(
                                  milliseconds:
                                      MediaQuery.disableAnimationsOf(context)
                                      ? 0
                                      : 260,
                                ),
                                tween: Tween<double>(
                                  begin: 0,
                                  end: dueToday.isEmpty
                                      ? 0
                                      : doneToday / dueToday.length,
                                ),
                                builder: (_, v, child) =>
                                    CircularProgressIndicator(
                                      value: v,
                                      strokeCap: StrokeCap.round,
                                      strokeWidth: 6,
                                      color: ink,
                                      backgroundColor: const Color(0xffb9ca7d),
                                    ),
                              ),
                            ),
                            Transform.rotate(
                              angle: -0.16,
                              child: Icon(
                                doneToday > 0 && doneToday == dueToday.length
                                    ? Icons.check_rounded
                                    : Icons.wb_sunny_outlined,
                                color: ink,
                                size: 35,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.fromLTRB(6, 4, 8, 4),
                  decoration: BoxDecoration(
                    color: panel,
                    borderRadius: BorderRadius.circular(19),
                    border: Border.all(color: Colors.white24),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: draft,
                          focusNode: quickFocus,
                          maxLength: 240,
                          buildCounter: (
                            _, {
                            required currentLength,
                            required isFocused,
                            maxLength,
                          }) => null,
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) => quickAdd(),
                          decoration: const InputDecoration(
                            hintText: 'Add a task for today…',
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Choose task date',
                        onPressed: () async {
                          final text = draft.text;
                          final saved = await editor(null, text);
                          if (saved && mounted && draft.text == text)
                            draft.clear();
                        },
                        icon: const Icon(Icons.event_outlined),
                      ),
                      IconButton.filled(
                        tooltip: 'Add task',
                        onPressed: adding ? null : quickAdd,
                        style: IconButton.styleFrom(
                          backgroundColor: accent,
                          foregroundColor: ink,
                        ),
                        icon: const Icon(Icons.add_rounded),
                      ),
                    ],
                  ),
                ),
                for (final g in groups.entries)
                  if (g.value.isNotEmpty || g.key == 'Today') ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 22, 4, 9),
                      child: Row(
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: g.key == 'Overdue' ? coral : accent,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            g.key == 'Today' ? 'Due today' : g.key,
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 17,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '${g.value.length}',
                            style: const TextStyle(color: Colors.white54),
                          ),
                        ],
                      ),
                    ),
                    if (g.value.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(12),
                        child: Text(
                          'Nothing left for today.',
                          style: TextStyle(color: Colors.white70),
                        ),
                      ),
                    ...g.value.map(tile),
                  ],
                const SizedBox(height: 14),
                ExpansionTile(
                  title: Text('Completed (${completed.length})'),
                  children: completed.map(tile).toList(),
                ),
                Activity(widget.store, widget.owner, tasks),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class Activity extends StatelessWidget {
  final Store store;
  final String owner;
  final List<TaskRow> tasks;
  const Activity(this.store, this.owner, this.tasks, {super.key});
  @override
  Widget build(BuildContext context) => ExpansionTile(
    title: const Text('Activity history'),
    children: [
      FutureBuilder<List<TaskRow>>(
        future: store.db.query(
          'events',
          where: 'owner=?',
          whereArgs: [owner],
          orderBy: 'at DESC,id DESC',
          limit: 100,
        ),
        builder: (ctx, s) => Column(
          children: [
            for (final e in s.data ?? <TaskRow>[])
              ListTile(
                title: Text(e['title'] as String),
                subtitle: Text("${e['action']} · ${e['at']} UTC"),
              ),
          ],
        ),
      ),
    ],
  );
}

@pragma('vm:entry-point')
Future<void> widgetSync() async {
  WidgetsFlutterBinding.ensureInitialized();
  var success = false;
  try {
    await Supabase.initialize(
      url: const String.fromEnvironment('SUPABASE_URL'),
      anonKey: const String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY'),
    );
    final api = Supabase.instance.client;
    final owner = api.auth.currentUser?.id;
    if (owner != null)
      await TaskSync(await Store.open(), api, owner).run(refreshWidget: false);
    success = true;
  } finally {
    await const MethodChannel('todo/background')
        .invokeMethod<void>('finish', success);
  }
}
