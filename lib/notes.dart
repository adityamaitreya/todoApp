import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'main.dart' show accent, ink, panel;
import 'store.dart';
import 'sync.dart';

// ---------------------------------------------------------------------------
// Note helpers
// ---------------------------------------------------------------------------

/// Keep-style dark note colors. Index 0 is the default panel color.
const noteColors = <Color>[
  panel, Color(0xff77172e), Color(0xff692b17), Color(0xff7c4a03), Color(0xff264d3b),
  Color(0xff0c625d), Color(0xff256377), Color(0xff284255), Color(0xff472e5b),
  Color(0xff6c394f), Color(0xff4b443a), Color(0xff3c3f43),
];
const noteColorNames = ['Default', 'Coral', 'Peach', 'Sand', 'Mint', 'Sage', 'Fog',
  'Storm', 'Dusk', 'Blossom', 'Clay', 'Chalk'];
Color noteColor(Object? i) => noteColors[((i as int?) ?? 0).clamp(0, noteColors.length - 1)];

const maxDepth = 4;

List<String> labelsOf(Object? raw) =>
    (raw as String? ?? '').split('\n').where((l) => l.trim().isNotEmpty).toList();

String noteTime(BuildContext context, String iso) {
  final t = DateTime.tryParse(iso)?.toLocal();
  if (t == null) return '';
  final now = DateTime.now();
  final local = MaterialLocalizations.of(context);
  if (t.year == now.year && t.month == now.month && t.day == now.day) {
    return local.formatTimeOfDay(TimeOfDay.fromDateTime(t));
  }
  return local.formatMediumDate(t);
}

/// One checklist line. Lists are stored in the note body as indented
/// Markdown task lines, e.g. `  - [x] Milk`, two spaces per nesting level,
/// so they stay readable, searchable and diff-friendly.
class Item {
  final TextEditingController ctl;
  late final FocusNode focus;
  bool done;
  int depth;
  final key = UniqueKey();
  Item(String text, {this.done = false, this.depth = 0}) : ctl = TextEditingController(text: text);
  void dispose() {
    ctl.dispose();
    focus.dispose();
  }
}

final _line = RegExp(r'^( *)(?:- \[([ xX])\] ?|[-*•] )?(.*)$');

List<({String text, bool done, int depth})> parseList(String body) => [
  for (final raw in body.split('\n'))
    if (raw.trim().isNotEmpty)
      () {
        final m = _line.firstMatch(raw.replaceAll('\t', '  '))!;
        return (
          text: m.group(3)!.trim(),
          done: (m.group(2) ?? ' ').toLowerCase() == 'x',
          depth: (m.group(1)!.length ~/ 2).clamp(0, maxDepth),
        );
      }(),
];

String encodeList(Iterable<Item> items) => items
    .map((i) => '${'  ' * i.depth}- [${i.done ? 'x' : ' '}] ${i.ctl.text.replaceAll('\n', ' ')}')
    .join('\n');

String listToText(Iterable<Item> items) =>
    items.where((i) => i.ctl.text.trim().isNotEmpty).map((i) => '${'  ' * i.depth}${i.ctl.text}').join('\n');

/// Text shown for searching: drop the checkbox markup.
String plainBody(TaskRow n) => n['kind'] == 'list'
    ? parseList(n['body'] as String).map((e) => e.text).join('\n')
    : n['body'] as String;

Future<int?> pickColor(BuildContext context, int current) => showDialog<int>(
  context: context,
  builder: (ctx) => AlertDialog(
    title: const Text('Note color'),
    content: Wrap(spacing: 10, runSpacing: 10, children: [
      for (var i = 0; i < noteColors.length; i++)
        Tooltip(
          message: noteColorNames[i],
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => Navigator.pop(ctx, i),
            child: Container(
              width: 40, height: 40,
              decoration: BoxDecoration(
                color: noteColors[i], shape: BoxShape.circle,
                border: Border.all(color: i == current ? accent : Colors.white24, width: i == current ? 2.5 : 1),
              ),
              child: i == 0 ? const Icon(Icons.format_color_reset_outlined, size: 18, color: Colors.white54)
                : i == current ? const Icon(Icons.check, size: 18) : null,
            ),
          ),
        ),
    ]),
  ),
);

/// Choose labels for a note, creating new ones on the way.
Future<List<String>?> pickLabels(BuildContext context, List<String> all, List<String> chosen) {
  final picked = {...chosen};
  final known = {...all, ...chosen}.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  final input = TextEditingController();
  return showDialog<List<String>>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, refresh) {
      void create() {
        final name = input.text.trim().replaceAll('\n', ' ');
        if (name.isEmpty) return;
        refresh(() {
          if (!known.contains(name)) known.add(name);
          picked.add(name);
          input.clear();
        });
      }
      return AlertDialog(
        title: const Text('Labels'),
        content: SizedBox(
          width: 340,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: input,
              maxLength: 40,
              onSubmitted: (_) => create(),
              decoration: InputDecoration(
                hintText: 'New label',
                suffixIcon: IconButton(tooltip: 'Create label', onPressed: create, icon: const Icon(Icons.add)),
              ),
            ),
            Flexible(
              child: ListView(shrinkWrap: true, children: [
                for (final l in known)
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    secondary: const Icon(Icons.label_outline, size: 18),
                    title: Text(l),
                    value: picked.contains(l),
                    onChanged: (v) => refresh(() => v == true ? picked.add(l) : picked.remove(l)),
                  ),
              ]),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, known.where(picked.contains).toList()),
            child: const Text('Done'),
          ),
        ],
      );
    }),
  ).whenComplete(input.dispose);
}

// ---------------------------------------------------------------------------
// Notes list
// ---------------------------------------------------------------------------

/// The Notes section: Keep-style cards (grid or list), pinned first, labels,
/// colors, archive and search. Notes live in the same SQLite file as tasks and
/// sync through Supabase with the same revision rule.
class Notes extends StatefulWidget {
  final Store store;
  final String owner;
  const Notes(this.store, this.owner, {super.key});
  @override
  State<Notes> createState() => _NotesState();
}

class _NotesState extends State<Notes> {
  List<TaskRow> notes = [];
  bool archive = false, grid = true, syncing = false, again = false;
  String? label;
  String query = '';
  final search = TextEditingController();
  Timer? debounce;

  @override
  void initState() {
    super.initState();
    widget.store.notesChanged.addListener(reload);
    reload();
    widget.store.setting('notes_view').then((v) {
      if (mounted && v != null) setState(() => grid = v != 'list');
    });
  }

  @override
  void dispose() {
    widget.store.notesChanged.removeListener(reload);
    debounce?.cancel();
    search.dispose();
    super.dispose();
  }

  Future<void> reload() async {
    final rows = await widget.store.notes(widget.owner);
    if (mounted) setState(() => notes = rows);
  }

  List<String> get allLabels {
    final set = <String>{for (final n in notes) ...labelsOf(n['labels'])};
    return set.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  /// Upload local note edits soon after they happen. The task screen's
  /// periodic sync also carries notes, so a failure here is retried there.
  void pushSoon() {
    debounce?.cancel();
    debounce = Timer(const Duration(milliseconds: 800), () async {
      if (syncing) {
        again = true;
        return;
      }
      syncing = true;
      try {
        await TaskSync(widget.store, Supabase.instance.client, widget.owner).syncNotes();
      } catch (_) {
        /* Retried by the next sync. */
      } finally {
        syncing = false;
        if (again) {
          again = false;
          pushSoon();
        }
      }
    });
  }

  Future<void> open([TaskRow? note, String kind = 'text']) async {
    final result = await Navigator.push<String>(context, MaterialPageRoute(
      builder: (_) => NoteEditor(widget.store, widget.owner, note,
        kind: kind, labels: allLabels, initialLabel: note == null ? label : null, onSaved: pushSoon),
    ));
    if (!mounted || result == null) return;
    final id = result.substring(result.indexOf(':') + 1);
    if (result.startsWith('deleted:')) undoable('Note deleted', () => widget.store.restoreNote(widget.owner, id));
    if (result.startsWith('archived:')) {
      undoable('Note archived', () => widget.store.editNote(widget.owner, id, {'archived': 0}));
    }
  }

  void undoable(String message, Future<void> Function() undo) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(message),
        action: SnackBarAction(label: 'Undo', onPressed: () async {
          await undo();
          pushSoon();
        }),
      ));
  }

  Future<void> update(TaskRow note, TaskRow fields) async {
    await widget.store.editNote(widget.owner, note['id'] as String, fields);
    pushSoon();
  }

  Future<void> action(TaskRow n, String a) async {
    final id = n['id'] as String;
    final archived = n['archived'] == 1;
    switch (a) {
      case 'pin':
        await update(n, {'pinned': n['pinned'] == 1 ? 0 : 1, if (archived) 'archived': 0});
      case 'color':
        final c = await pickColor(context, (n['color'] as int?) ?? 0);
        if (c != null) await update(n, {'color': c});
      case 'labels':
        final l = await pickLabels(context, allLabels, labelsOf(n['labels']));
        if (l != null) await update(n, {'labels': l.join('\n')});
      case 'copy':
        await widget.store.addNote(widget.owner, n['title'] as String, n['body'] as String,
          kind: n['kind'] as String? ?? 'text', color: (n['color'] as int?) ?? 0, labels: n['labels'] as String? ?? '');
        pushSoon();
      case 'archive':
        await update(n, {'archived': archived ? 0 : 1, if (!archived) 'pinned': 0});
        if (mounted) {
          undoable(archived ? 'Note unarchived' : 'Note archived',
            () => widget.store.editNote(widget.owner, id, {'archived': archived ? 1 : 0}));
        }
      case 'delete':
        await update(n, {'deleted': 1});
        if (mounted) undoable('Note deleted', () => widget.store.restoreNote(widget.owner, id));
    }
  }

  /// Toggle a checklist item straight from the card, as in Keep.
  Future<void> toggleFromCard(TaskRow n, int index) async {
    final items = parseList(n['body'] as String);
    final out = [for (final e in items) Item(e.text, done: e.done, depth: e.depth)..focus = FocusNode()];
    setChecked(out, index, !out[index].done);
    final body = encodeList(out);
    for (final i in out) {
      i.dispose();
    }
    await update(n, {'body': body});
  }

  Widget card(TaskRow n) {
    final title = (n['title'] as String).trim();
    final pinned = n['pinned'] == 1, archived = n['archived'] == 1;
    final labels = labelsOf(n['labels']);
    final isList = n['kind'] == 'list';
    final items = isList ? parseList(n['body'] as String) : const <({String text, bool done, int depth})>[];
    final body = isList ? '' : (n['body'] as String).trim();
    final open = [for (var i = 0; i < items.length; i++) if (!items[i].done) i];
    final checked = items.length - open.length;
    final color = noteColor(n['color']);
    return Card(
      key: ValueKey(n['id']),
      color: color,
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: color == panel ? Colors.white12 : Colors.transparent),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => this.open(n),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 2, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: title.isEmpty && body.isEmpty && items.isEmpty
                      ? const Text('Empty note', style: TextStyle(color: Colors.white38))
                      : title.isEmpty ? const SizedBox.shrink()
                      : Text(title, maxLines: 2, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                  ),
                ),
                if (pinned) const Padding(padding: EdgeInsets.only(top: 6), child: Icon(Icons.push_pin, size: 15, color: accent)),
                SizedBox(
                  width: 34, height: 30,
                  child: PopupMenuButton<String>(
                    padding: EdgeInsets.zero,
                    tooltip: 'Note actions',
                    icon: const Icon(Icons.more_vert, size: 18, color: Colors.white60),
                    onSelected: (a) => action(n, a),
                    itemBuilder: (_) => [
                      PopupMenuItem(value: 'pin', child: Text(pinned ? 'Unpin' : 'Pin to top')),
                      const PopupMenuItem(value: 'color', child: Text('Change color')),
                      const PopupMenuItem(value: 'labels', child: Text('Labels')),
                      const PopupMenuItem(value: 'copy', child: Text('Make a copy')),
                      PopupMenuItem(value: 'archive', child: Text(archived ? 'Unarchive' : 'Archive')),
                      const PopupMenuItem(value: 'delete', child: Text('Delete')),
                    ],
                  ),
                ),
              ]),
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (body.isNotEmpty) ...[
                    if (title.isNotEmpty) const SizedBox(height: 4),
                    Text(body, maxLines: grid ? 8 : 4, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white70, height: 1.35)),
                  ],
                  for (final i in open.take(grid ? 8 : 5))
                    Padding(
                      padding: EdgeInsets.only(left: items[i].depth * 16.0, top: 2),
                      child: InkWell(
                        onTap: () => toggleFromCard(n, i),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          const Padding(padding: EdgeInsets.only(top: 2, right: 6),
                            child: Icon(Icons.check_box_outline_blank, size: 16, color: Colors.white60)),
                          Expanded(child: Text(items[i].text, maxLines: 2, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white70))),
                        ]),
                      ),
                    ),
                  if (open.length > (grid ? 8 : 5))
                    Padding(padding: const EdgeInsets.only(top: 2),
                      child: Text('+ ${open.length - (grid ? 8 : 5)} more', style: const TextStyle(color: Colors.white54, fontSize: 12))),
                  if (checked > 0)
                    Padding(padding: const EdgeInsets.only(top: 4),
                      child: Text('+ $checked checked item${checked == 1 ? '' : 's'}',
                        style: const TextStyle(color: Colors.white54, fontSize: 12))),
                  if (labels.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Wrap(spacing: 6, runSpacing: 4, children: [
                      for (final l in labels)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(10)),
                          child: Text(l, style: const TextStyle(fontSize: 11)),
                        ),
                    ]),
                  ],
                  const SizedBox(height: 6),
                  Text(noteTime(context, n['updated'] as String),
                    style: const TextStyle(color: Colors.white38, fontSize: 11)),
                ]),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Masonry: deal cards into columns, always onto the shortest so far.
  Widget cards(List<TaskRow> list, double width) {
    if (!grid || width < 420) return Column(children: list.map(card).toList());
    final count = width >= 760 ? 3 : 2;
    final columns = List.generate(count, (_) => <Widget>[]);
    final heights = List.filled(count, 0.0);
    for (final n in list) {
      var c = 0;
      for (var i = 1; i < count; i++) {
        if (heights[i] < heights[c]) c = i;
      }
      columns[c].add(card(n));
      final lines = n['kind'] == 'list'
          ? parseList(n['body'] as String).where((e) => !e.done).length.clamp(0, 9)
          : ((n['body'] as String).length / 32).ceil().clamp(0, 8);
      heights[c] += 3 + lines + (labelsOf(n['labels']).isEmpty ? 0 : 1);
    }
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (var i = 0; i < count; i++) ...[
        if (i > 0) const SizedBox(width: 10),
        Expanded(child: Column(children: columns[i])),
      ],
    ]);
  }

  Widget header(String text, int count) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
    child: Row(children: [
      Text(text, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: Colors.white70)),
      const SizedBox(width: 8),
      Text('$count', style: const TextStyle(color: Colors.white38)),
    ]),
  );

  @override
  Widget build(BuildContext context) {
    final q = query.trim().toLowerCase();
    final labels = allLabels;
    if (label != null && !labels.contains(label)) label = null;
    final shown = notes.where((n) =>
      (n['archived'] == 1) == archive &&
      (label == null || labelsOf(n['labels']).contains(label)) &&
      (q.isEmpty || '${n['title']}\n${plainBody(n)}\n${n['labels']}'.toLowerCase().contains(q))).toList();
    final pinned = shown.where((n) => n['pinned'] == 1).toList();
    final others = shown.where((n) => n['pinned'] != 1).toList();
    final archivedCount = notes.where((n) => n['archived'] == 1).length;
    return Scaffold(
      floatingActionButton: archive ? null : Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          FloatingActionButton.small(
            heroTag: 'new-list',
            tooltip: 'New list',
            backgroundColor: panel,
            onPressed: () => open(null, 'list'),
            child: const Icon(Icons.checklist_rounded),
          ),
          const SizedBox(height: 10),
          FloatingActionButton(
            heroTag: 'new-note',
            tooltip: 'New note',
            backgroundColor: accent,
            foregroundColor: ink,
            onPressed: () => open(),
            child: const Icon(Icons.edit_note_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 980),
            child: LayoutBuilder(builder: (context, box) => ListView(
              padding: const EdgeInsets.fromLTRB(18, 18, 18, 140),
              children: [
                Row(children: [
                  const Icon(Icons.sticky_note_2_outlined, size: 28),
                  const SizedBox(width: 8),
                  const Expanded(child: Text('Notes', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 20))),
                  IconButton(
                    tooltip: grid ? 'List view' : 'Grid view',
                    icon: Icon(grid ? Icons.view_agenda_outlined : Icons.grid_view_outlined),
                    onPressed: () {
                      setState(() => grid = !grid);
                      widget.store.setSetting('notes_view', grid ? 'grid' : 'list');
                    },
                  ),
                ]),
                const SizedBox(height: 12),
                TextField(
                  controller: search,
                  onChanged: (v) => setState(() => query = v),
                  decoration: InputDecoration(
                    hintText: 'Search notes, lists and labels…',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: query.isEmpty ? null : IconButton(
                      tooltip: 'Clear search',
                      icon: const Icon(Icons.close),
                      onPressed: () => setState(() {search.clear(); query = '';}),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(children: [
                    ChoiceChip(
                      avatar: const Icon(Icons.lightbulb_outline, size: 16),
                      label: const Text('Notes'), selected: !archive && label == null,
                      onSelected: (_) => setState(() {archive = false; label = null;})),
                    for (final l in labels) ...[
                      const SizedBox(width: 8),
                      ChoiceChip(
                        avatar: const Icon(Icons.label_outline, size: 16),
                        label: Text(l), selected: !archive && label == l,
                        onSelected: (_) => setState(() {archive = false; label = l;})),
                    ],
                    const SizedBox(width: 8),
                    ChoiceChip(
                      avatar: const Icon(Icons.archive_outlined, size: 16),
                      label: Text('Archived ($archivedCount)'), selected: archive,
                      onSelected: (_) => setState(() {archive = true; label = null;})),
                  ]),
                ),
                if (shown.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                      q.isNotEmpty ? 'No notes match “${query.trim()}”.'
                        : archive ? 'No archived notes.'
                        : label != null ? 'No notes with the label “$label”.'
                        : 'No notes yet. Tap the pen for a note or the checklist for a list.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white70),
                    ),
                  ),
                if (pinned.isNotEmpty) ...[header('PINNED', pinned.length), cards(pinned, box.maxWidth - 36)],
                if (others.isNotEmpty) ...[
                  if (pinned.isNotEmpty) header('OTHERS', others.length) else const SizedBox(height: 14),
                  cards(others, box.maxWidth - 36),
                ],
              ],
            )),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Checklist tree operations (shared by the editor and card toggles)
// ---------------------------------------------------------------------------

/// Index just past [i]'s subtree (its nested items).
int subtreeEnd(List<Item> items, int i) {
  var e = i + 1;
  while (e < items.length && items[e].depth > items[i].depth) {
    e++;
  }
  return e;
}

int? parentOf(List<Item> items, int i) {
  for (var j = i - 1; j >= 0; j--) {
    if (items[j].depth < items[i].depth) return j;
  }
  return null;
}

/// Checking an item checks its sub-items; a parent is checked exactly when all
/// of its direct children are.
void setChecked(List<Item> items, int i, bool done) {
  for (var k = i; k < subtreeEnd(items, i); k++) {
    items[k].done = done;
  }
  for (var p = parentOf(items, i); p != null; p = parentOf(items, p)) {
    var all = true;
    for (var k = p + 1; k < subtreeEnd(items, p); k++) {
      if (items[k].depth == items[p].depth + 1 && !items[k].done) all = false;
    }
    items[p].done = all;
  }
}

/// Keep every item at most one level deeper than the one above it.
void normalize(List<Item> items) {
  for (var i = 0; i < items.length; i++) {
    final limit = i == 0 ? 0 : items[i - 1].depth + 1;
    if (items[i].depth > limit) items[i].depth = limit;
  }
}

// ---------------------------------------------------------------------------
// Editor
// ---------------------------------------------------------------------------

/// Full-screen editor for text notes and nested checklists. Changes save
/// automatically while typing and when leaving; Save (or Ctrl+S) saves and
/// closes. An empty new note is discarded.
class NoteEditor extends StatefulWidget {
  final Store store;
  final String owner;
  final TaskRow? note;
  final String kind;
  final List<String> labels;
  final String? initialLabel;
  final VoidCallback onSaved;
  const NoteEditor(this.store, this.owner, this.note,
      {this.kind = 'text', this.labels = const [], this.initialLabel, required this.onSaved, super.key});
  @override
  State<NoteEditor> createState() => _NoteEditorState();
}

class _NoteEditorState extends State<NoteEditor> {
  late final title = TextEditingController(text: widget.note?['title'] as String? ?? '');
  late final body = TextEditingController(
    text: widget.note?['kind'] == 'list' ? '' : widget.note?['body'] as String? ?? '');
  late String kind = widget.note?['kind'] as String? ?? widget.kind;
  late final items = <Item>[];
  late String? id = widget.note?['id'] as String?;
  late bool pinned = widget.note?['pinned'] == 1;
  late bool archived = widget.note?['archived'] == 1;
  late int color = (widget.note?['color'] as int?) ?? 0;
  late List<String> labels = widget.note == null
      ? [if (widget.initialLabel != null) widget.initialLabel!]
      : labelsOf(widget.note!['labels']);
  late Map<String, Object?> saved;
  bool hideChecked = false, gone = false;
  Timer? autosave;
  Future<void> saving = Future.value();

  @override
  void initState() {
    super.initState();
    if (kind == 'list') {
      for (final e in parseList(widget.note?['body'] as String? ?? '')) {
        items.add(newItem(e.text, done: e.done, depth: e.depth));
      }
      if (items.isEmpty) items.add(newItem(''));
    }
    saved = snapshot();
  }

  @override
  void dispose() {
    autosave?.cancel();
    title.dispose();
    body.dispose();
    for (final i in items) {
      i.dispose();
    }
    super.dispose();
  }

  Item newItem(String text, {bool done = false, int depth = 0}) {
    final item = Item(text, done: done, depth: depth);
    item.focus = FocusNode(onKeyEvent: (_, e) => keyOn(item, e));
    item.focus.addListener(() {
      if (mounted) setState(() {});
    });
    return item;
  }

  String get bodyText => kind == 'list'
      ? encodeList(items.where((i) => i.ctl.text.trim().isNotEmpty))
      : body.text;

  Map<String, Object?> snapshot() => {
    'title': title.text,
    'body': bodyText,
    'kind': kind,
    'color': color,
    'labels': labels.join('\n'),
    'pinned': pinned ? 1 : 0,
    'archived': archived ? 1 : 0,
  };

  bool get hasContent =>
      title.text.trim().isNotEmpty ||
      (kind == 'list' ? items.any((i) => i.ctl.text.trim().isNotEmpty) : body.text.trim().isNotEmpty);

  bool get unsaved {
    final now = snapshot();
    return now.keys.any((k) => now[k] != saved[k]);
  }

  void edited() {
    autosave?.cancel();
    autosave = Timer(const Duration(milliseconds: 900), save);
    setState(() {});
  }

  /// Serialised so a slow write and the save on leaving never race.
  Future<void> save() => saving = saving.then((_) => _save());

  Future<void> _save() async {
    autosave?.cancel();
    if (gone || !unsaved) return;
    final now = snapshot();
    if (id == null) {
      if (!hasContent) return;
      id = await widget.store.addNote(widget.owner, title.text, now['body'] as String,
        kind: kind, color: color, labels: labels.join('\n'), pinned: pinned);
    } else {
      await widget.store.editNote(widget.owner, id!, now);
    }
    saved = now;
    widget.onSaved();
    if (mounted) setState(() {});
  }

  Future<void> saveAndClose() async {
    await save();
    if (mounted) Navigator.pop(context);
  }

  Future<void> leaveWith(String what) async {
    autosave?.cancel();
    await save();
    gone = true;
    if (id != null) {
      await widget.store.editNote(widget.owner, id!, what == 'deleted' ? {'deleted': 1} : {'archived': 1, 'pinned': 0});
      widget.onSaved();
    }
    if (mounted) Navigator.pop(context, id == null ? null : '$what:$id');
  }

  // --- list editing -------------------------------------------------------

  void focusItem(Item item, {bool atEnd = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !items.contains(item)) return;
      item.focus.requestFocus();
      if (atEnd) item.ctl.selection = TextSelection.collapsed(offset: item.ctl.text.length);
    });
  }

  void addAfter(int i) {
    // Enter on an empty nested item steps it out a level, as in Notion.
    if (items[i].ctl.text.isEmpty && items[i].depth > 0) {
      shift(i, -1);
      return;
    }
    final hasChildren = i + 1 < items.length && items[i + 1].depth > items[i].depth;
    final item = newItem('', depth: hasChildren ? items[i].depth + 1 : items[i].depth);
    setState(() => items.insert(i + 1, item));
    focusItem(item);
    edited();
  }

  void addAtEnd() {
    final item = newItem('');
    setState(() => items.add(item));
    focusItem(item);
    edited();
  }

  /// Indent (+1) or outdent (-1) an item together with its sub-items.
  void shift(int i, int delta) {
    final d = items[i].depth + delta;
    if (d < 0 || d > maxDepth) return;
    if (delta > 0 && (i == 0 || items[i - 1].depth < items[i].depth)) return;
    final end = subtreeEnd(items, i);
    setState(() {
      for (var k = i; k < end; k++) {
        items[k].depth = (items[k].depth + delta).clamp(0, maxDepth);
      }
    });
    edited();
  }

  void removeAt(int i, {bool focusPrevious = true}) {
    final item = items[i];
    setState(() {
      items.removeAt(i);
      // Sub-items move up one level instead of disappearing.
      for (var k = i; k < items.length && items[k].depth > item.depth; k++) {
        items[k].depth--;
      }
      normalize(items);
      if (items.isEmpty) items.add(newItem(''));
    });
    if (focusPrevious) focusItem(items[(i - 1).clamp(0, items.length - 1)]);
    WidgetsBinding.instance.addPostFrameCallback((_) => item.dispose());
    edited();
  }

  void toggle(int i, bool done) {
    setState(() => setChecked(items, i, done));
    edited();
  }

  /// Dragging an item carries its sub-items with it.
  void reorder(List<int> visible, int oldV, int newV) {
    final old = visible[oldV];
    final end = subtreeEnd(items, old);
    var target = newV >= visible.length ? items.length : visible[newV];
    if (target > old && target <= end) return;
    setState(() {
      final block = items.sublist(old, end);
      items.removeRange(old, end);
      if (target > old) target -= block.length;
      items.insertAll(target, block);
      final limit = target == 0 ? 0 : items[target - 1].depth + 1;
      final delta = block.first.depth > limit ? limit - block.first.depth : 0;
      for (final b in block) {
        b.depth = (b.depth + delta).clamp(0, maxDepth);
      }
      normalize(items);
    });
    edited();
  }

  KeyEventResult keyOn(Item item, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final i = items.indexOf(item);
    if (i < 0) return KeyEventResult.ignored;
    if (e.logicalKey == LogicalKeyboardKey.tab) {
      shift(i, HardwareKeyboard.instance.isShiftPressed ? -1 : 1);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.backspace && item.ctl.text.isEmpty && item.ctl.selection.baseOffset <= 0) {
      if (item.depth > 0) {
        shift(i, -1);
      } else if (items.length > 1) {
        removeAt(i);
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void setKind(String to) {
    if (to == kind) return;
    setState(() {
      if (to == 'list') {
        for (final e in parseList(body.text)) {
          items.add(newItem(e.text, done: e.done, depth: e.depth));
        }
        if (items.isEmpty) items.add(newItem(''));
        body.clear();
        focusItem(items.last);
      } else {
        body.text = listToText(items);
        for (final i in items) {
          WidgetsBinding.instance.addPostFrameCallback((_) => i.dispose());
        }
        items.clear();
      }
      kind = to;
    });
    edited();
  }

  Widget itemRow(int i, int visibleIndex) {
    final item = items[i];
    final focused = item.focus.hasFocus;
    final canIndent = i > 0 && items[i - 1].depth >= item.depth && item.depth < maxDepth;
    return Padding(
      key: item.key,
      padding: EdgeInsets.only(left: item.depth * 26.0),
      child: Row(children: [
        ReorderableDragStartListener(
          index: visibleIndex,
          child: const MouseRegion(
            cursor: SystemMouseCursors.grab,
            child: Padding(padding: EdgeInsets.all(4), child: Icon(Icons.drag_indicator, size: 18, color: Colors.white30)),
          ),
        ),
        Checkbox(value: item.done, onChanged: (v) => toggle(i, v ?? false)),
        Expanded(
          child: TextField(
            controller: item.ctl,
            focusNode: item.focus,
            onChanged: (_) => edited(),
            onSubmitted: (_) => addAfter(i),
            onEditingComplete: () {},
            textInputAction: TextInputAction.next,
            style: TextStyle(
              fontSize: 16,
              color: item.done ? Colors.white54 : Colors.white,
              decoration: item.done ? TextDecoration.lineThrough : null,
            ),
            decoration: const InputDecoration(
              isDense: true, filled: false, border: InputBorder.none, hintText: 'List item'),
          ),
        ),
        if (focused) ...[
          IconButton(
            tooltip: 'Outdent (Shift+Tab)', visualDensity: VisualDensity.compact,
            onPressed: item.depth > 0 ? () => shift(i, -1) : null,
            icon: const Icon(Icons.format_indent_decrease, size: 18)),
          IconButton(
            tooltip: 'Make sub-item (Tab)', visualDensity: VisualDensity.compact,
            onPressed: canIndent ? () => shift(i, 1) : null,
            icon: const Icon(Icons.format_indent_increase, size: 18)),
        ],
        IconButton(
          tooltip: 'Remove item', visualDensity: VisualDensity.compact,
          onPressed: () => removeAt(i, focusPrevious: false),
          icon: const Icon(Icons.close, size: 18, color: Colors.white54)),
      ]),
    );
  }

  Widget listEditor() {
    final visible = [
      for (var i = 0; i < items.length; i++)
        if (!(hideChecked && items[i].done)) i,
    ];
    final checked = items.where((i) => i.done).length;
    return ReorderableListView.builder(
      buildDefaultDragHandles: false,
      padding: const EdgeInsets.only(bottom: 24),
      itemCount: visible.length,
      // onReorderItem gives the index after removal; reorder() expects the
      // slot before removal, which lets it carry sub-items along.
      onReorderItem: (o, n) => reorder(visible, o, n > o ? n + 1 : n),
      header: titleField(),
      footer: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        TextButton.icon(onPressed: addAtEnd, icon: const Icon(Icons.add), label: const Text('List item')),
        if (checked > 0)
          TextButton.icon(
            onPressed: () => setState(() => hideChecked = !hideChecked),
            icon: Icon(hideChecked ? Icons.expand_more : Icons.expand_less),
            label: Text(hideChecked ? 'Show $checked checked item${checked == 1 ? '' : 's'}' : 'Hide checked items'),
          ),
      ]),
      itemBuilder: (_, v) => itemRow(visible[v], v),
    );
  }

  Widget titleField() => Column(
    key: const ValueKey('title'),
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      TextField(
        controller: title,
        autofocus: widget.note == null && kind == 'text',
        maxLength: 240,
        buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
        onChanged: (_) => edited(),
        onSubmitted: (_) {
          if (kind == 'list' && items.isNotEmpty) focusItem(items.first);
        },
        textInputAction: TextInputAction.next,
        style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
        decoration: const InputDecoration(hintText: 'Title', filled: false, border: InputBorder.none),
      ),
      if (labels.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Wrap(spacing: 6, runSpacing: 4, children: [
            for (final l in labels)
              InputChip(
                label: Text(l),
                visualDensity: VisualDensity.compact,
                backgroundColor: Colors.black26,
                onDeleted: () {
                  setState(() => labels = [...labels]..remove(l));
                  edited();
                },
              ),
          ]),
        ),
    ],
  );

  Future<void> overflow(String a) async {
    switch (a) {
      case 'copy':
        await save();
        await widget.store.addNote(widget.owner, title.text, bodyText,
          kind: kind, color: color, labels: labels.join('\n'));
        widget.onSaved();
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copy created')));
      case 'uncheck':
        setState(() {
          for (final i in items) {
            i.done = false;
          }
        });
        edited();
      case 'clear':
        for (var i = items.length - 1; i >= 0; i--) {
          if (i < items.length && items[i].done) {
            final end = subtreeEnd(items, i);
            final removed = items.sublist(i, end);
            setState(() => items.removeRange(i, end));
            WidgetsBinding.instance.addPostFrameCallback((_) {
              for (final g in removed) {
                g.dispose();
              }
            });
          }
        }
        setState(() {
          normalize(items);
          if (items.isEmpty) items.add(newItem(''));
        });
        edited();
    }
  }

  @override
  Widget build(BuildContext context) {
    final bg = noteColor(color) == panel ? ink : noteColor(color);
    final status = gone ? '' : unsaved ? 'Editing…' : id == null ? '' : 'Saved';
    return PopScope(
      onPopInvokedWithResult: (_, __) {
        autosave?.cancel();
        unawaited(save());
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyS, control: true): saveAndClose,
          const SingleActivator(LogicalKeyboardKey.keyS, meta: true): saveAndClose,
        },
        child: Scaffold(
          backgroundColor: bg,
          appBar: AppBar(
            backgroundColor: bg,
            title: Text(status, style: const TextStyle(fontSize: 13, color: Colors.white54)),
            actions: [
              IconButton(
                tooltip: pinned ? 'Unpin' : 'Pin to top',
                icon: Icon(pinned ? Icons.push_pin : Icons.push_pin_outlined),
                onPressed: () {
                  setState(() {pinned = !pinned; if (pinned) archived = false;});
                  save();
                },
              ),
              IconButton(
                tooltip: archived ? 'Unarchive' : 'Archive',
                icon: Icon(archived ? Icons.unarchive_outlined : Icons.archive_outlined),
                onPressed: () {
                  if (archived) {
                    setState(() => archived = false);
                    save();
                  } else {
                    leaveWith('archived');
                  }
                },
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: FilledButton.icon(
                  onPressed: saveAndClose,
                  style: FilledButton.styleFrom(backgroundColor: accent, foregroundColor: ink),
                  icon: const Icon(Icons.check_rounded, size: 18),
                  label: const Text('Save'),
                ),
              ),
            ],
          ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 820),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 0),
                  child: kind == 'list'
                    ? listEditor()
                    : Column(children: [
                        titleField(),
                        Expanded(
                          child: TextField(
                            controller: body,
                            onChanged: (_) => edited(),
                            maxLines: null,
                            expands: true,
                            maxLength: 100000,
                            buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
                            keyboardType: TextInputType.multiline,
                            textAlignVertical: TextAlignVertical.top,
                            style: const TextStyle(fontSize: 16, height: 1.45),
                            decoration: const InputDecoration(
                              hintText: 'Note', filled: false, border: InputBorder.none),
                          ),
                        ),
                      ]),
                ),
              ),
            ),
          ),
          bottomNavigationBar: SafeArea(
            child: Container(
              color: Colors.black12,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(children: [
                IconButton(
                  tooltip: kind == 'list' ? 'Hide checkboxes' : 'Show checkboxes',
                  icon: Icon(kind == 'list' ? Icons.notes_rounded : Icons.check_box_outlined),
                  onPressed: () => setKind(kind == 'list' ? 'text' : 'list'),
                ),
                IconButton(
                  tooltip: 'Color',
                  icon: const Icon(Icons.palette_outlined),
                  onPressed: () async {
                    final c = await pickColor(context, color);
                    if (c != null) {
                      setState(() => color = c);
                      save();
                    }
                  },
                ),
                IconButton(
                  tooltip: 'Labels',
                  icon: const Icon(Icons.label_outline),
                  onPressed: () async {
                    final l = await pickLabels(context, widget.labels, labels);
                    if (l != null) {
                      setState(() => labels = l);
                      save();
                    }
                  },
                ),
                Expanded(
                  child: Text(
                    widget.note == null ? '' : 'Edited ${noteTime(context, widget.note!['updated'] as String)}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white38, fontSize: 12),
                  ),
                ),
                IconButton(
                  tooltip: 'Delete note',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => leaveWith('deleted'),
                ),
                PopupMenuButton<String>(
                  tooltip: 'More',
                  onSelected: overflow,
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'copy', child: Text('Make a copy')),
                    if (kind == 'list') ...[
                      const PopupMenuItem(value: 'uncheck', child: Text('Uncheck all items')),
                      const PopupMenuItem(value: 'clear', child: Text('Delete checked items')),
                    ],
                  ],
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
