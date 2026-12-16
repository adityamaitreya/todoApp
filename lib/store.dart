import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show databaseFactoryFfi, sqfliteFfiInit;
import 'package:uuid/uuid.dart';

typedef TaskRow = Map<String, Object?>;

class Store {
  final Database db;
  final String device;
  Store(this.db, this.device);

  static Future<Store> open() async {
    String folder;
    if (Platform.isLinux) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final env = Platform.environment;
      folder = p.join(env['XDG_DATA_HOME'] ?? p.join(env['HOME']!, '.local/share'), 'todo_app');
    } else {
      folder = await getDatabasesPath();
    }
    await Directory(folder).create(recursive: true);
    final db = await openDatabase(p.join(folder, 'tasks.db'), version: 3,
      onConfigure: (d) async { await d.execute('PRAGMA busy_timeout=5000'); },
      onUpgrade: (d, from, _) async {
        if (from < 2) {
          await createNotes(d);
        } else if (from < 3) {
          await d.execute("ALTER TABLE notes ADD COLUMN kind TEXT NOT NULL DEFAULT 'text'");
          await d.execute('ALTER TABLE notes ADD COLUMN color INTEGER NOT NULL DEFAULT 0');
          await d.execute("ALTER TABLE notes ADD COLUMN labels TEXT NOT NULL DEFAULT ''");
        }
      },
      onCreate: (d, _) async {
        await d.execute('CREATE TABLE settings(key TEXT PRIMARY KEY,value TEXT NOT NULL)');
        await d.execute('''CREATE TABLE tasks(owner TEXT NOT NULL,id TEXT NOT NULL,
          title TEXT NOT NULL,due TEXT NOT NULL,done INTEGER NOT NULL,deleted INTEGER NOT NULL,
          revision INTEGER NOT NULL,writer TEXT NOT NULL,dirty INTEGER NOT NULL,
          PRIMARY KEY(owner,id))''');
        await d.execute("""CREATE TABLE events(id TEXT PRIMARY KEY,owner TEXT NOT NULL,
          title TEXT NOT NULL,action TEXT NOT NULL,at TEXT NOT NULL,dirty INTEGER NOT NULL)""");
        for(final op in ['INSERT','UPDATE']) {
          final action = op=='INSERT' ? "'Added'" : """CASE WHEN NEW.deleted>OLD.deleted THEN 'Removed'
            WHEN NEW.done>OLD.done THEN 'Completed' WHEN NEW.done<OLD.done THEN 'Reopened' ELSE 'Edited' END""";
          await d.execute("""CREATE TRIGGER event_${op.toLowerCase()} AFTER $op ON tasks WHEN NEW.dirty=1
            BEGIN INSERT INTO events VALUES(lower(hex(randomblob(16))),NEW.owner,NEW.title,$action,
              strftime('%Y-%m-%d %H:%M:%f','now'),1); END""");
        }
        await createNotes(d);
        await d.insert('settings', {'key':'device','value':const Uuid().v4()});
      });
    final key = (await db.query('settings',where:"key='device'")).single;
    return Store(db,key['value'] as String);
  }

  // Schema version 2 added notes; version 3 added kind ('text' or 'list'),
  // a color index and newline-separated labels. Notes use the same (revision, writer) conflict rule and
  // deletion tombstones as tasks. `updated` is the UTC time of the last edit.
  static Future<void> createNotes(DatabaseExecutor d) async {
    await d.execute('''CREATE TABLE IF NOT EXISTS notes(owner TEXT NOT NULL,id TEXT NOT NULL,
      title TEXT NOT NULL,body TEXT NOT NULL,pinned INTEGER NOT NULL,archived INTEGER NOT NULL,
      updated TEXT NOT NULL,deleted INTEGER NOT NULL,revision INTEGER NOT NULL,writer TEXT NOT NULL,
      dirty INTEGER NOT NULL,kind TEXT NOT NULL DEFAULT 'text',color INTEGER NOT NULL DEFAULT 0,
      labels TEXT NOT NULL DEFAULT '',PRIMARY KEY(owner,id))''');
  }

  /// Bumped whenever local notes change, including merges from the cloud.
  final notesChanged = ValueNotifier<int>(0);

  Future<void> activate(String? owner) async {
    await db.insert('settings',{'key':'active','value':owner ?? ''},conflictAlgorithm: ConflictAlgorithm.replace);
    await refreshWidget();
  }

  Future<String?> setting(String key) async {
    final rows=await db.query('settings',where:'key=?',whereArgs:[key]);
    return rows.isEmpty ? null : rows.single['value'] as String;
  }

  Future<void> setSetting(String key,String value) =>
    db.insert('settings',{'key':key,'value':value},conflictAlgorithm: ConflictAlgorithm.replace);

  Future<void> refreshWidget() async {
    if (Platform.isAndroid) {
      await const MethodChannel('todo/widget').invokeMethod<void>('refresh');
    }
  }

  Future<List<TaskRow>> visible(String owner) => db.query('tasks',where:'owner=? AND deleted=0',
    whereArgs:[owner],orderBy:'due,title COLLATE NOCASE,id');

  Future<void> add(String owner,String title,String due) async {
    await db.insert('tasks',{'owner':owner,'id':const Uuid().v4(),'title':title,'due':due,
      'done':0,'deleted':0,'revision':1,'writer':device,'dirty':1});
  }

  Future<void> edit(String owner,String id,TaskRow fields) async {
    await db.transaction((tx) async {
      final rows=await tx.query('tasks',where:'owner=? AND id=? AND deleted=0',whereArgs:[owner,id]);
      if(rows.isEmpty) return;
      await tx.update('tasks',{...fields,'revision':(rows.single['revision'] as int)+1,
        'writer':device,'dirty':1},where:'owner=? AND id=?',whereArgs:[owner,id]);
    });
  }

  Future<void> merge(List<dynamic> rows,String owner) async {
    await db.transaction((tx) async {
      for(final r in rows) {
        if(r['owner'] != owner) continue;
        await tx.rawInsert('''INSERT INTO tasks(owner,id,title,due,done,deleted,revision,writer,dirty)
          VALUES(?,?,?,?,?,?,?,?,0) ON CONFLICT(owner,id) DO UPDATE SET
          title=excluded.title,due=excluded.due,done=excluded.done,deleted=excluded.deleted,
          revision=excluded.revision,writer=excluded.writer,dirty=0
          WHERE (excluded.revision,excluded.writer)>=(tasks.revision,tasks.writer)''',
          [owner,r['id'],r['title'],r['due'],r['done']==true?1:0,r['deleted']==true?1:0,r['revision'],r['writer']]);
      }
    });
  }

  static String now() => DateTime.now().toUtc().toIso8601String();

  Future<List<TaskRow>> notes(String owner) => db.query('notes',where:'owner=? AND deleted=0',
    whereArgs:[owner],orderBy:'pinned DESC,updated DESC,id');

  Future<String> addNote(String owner,String title,String body,
      {String kind='text',int color=0,String labels='',bool pinned=false}) async {
    final id=const Uuid().v4();
    await db.insert('notes',{'owner':owner,'id':id,'title':title,'body':body,'pinned':pinned?1:0,
      'archived':0,'updated':now(),'deleted':0,'revision':1,'writer':device,'dirty':1,
      'kind':kind,'color':color,'labels':labels});
    notesChanged.value++;
    return id;
  }

  Future<void> editNote(String owner,String id,TaskRow fields) async {
    await db.transaction((tx) async {
      final rows=await tx.query('notes',where:'owner=? AND id=? AND deleted=0',whereArgs:[owner,id]);
      if(rows.isEmpty) return;
      await tx.update('notes',{...fields,'updated':now(),'revision':(rows.single['revision'] as int)+1,
        'writer':device,'dirty':1},where:'owner=? AND id=?',whereArgs:[owner,id]);
    });
    notesChanged.value++;
  }

  /// Undo a deletion. A newer revision supersedes the tombstone everywhere.
  Future<void> restoreNote(String owner,String id) async {
    await db.rawUpdate('''UPDATE notes SET deleted=0,updated=?,revision=revision+1,writer=?,dirty=1
      WHERE owner=? AND id=? AND deleted=1''',[now(),device,owner,id]);
    notesChanged.value++;
  }

  Future<void> mergeNotes(List<dynamic> rows,String owner) async {
    await db.transaction((tx) async {
      for(final r in rows) {
        if(r['owner'] != owner) continue;
        await tx.rawInsert('''INSERT INTO notes(owner,id,title,body,pinned,archived,updated,deleted,revision,writer,kind,color,labels,dirty)
          VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,0) ON CONFLICT(owner,id) DO UPDATE SET
          title=excluded.title,body=excluded.body,pinned=excluded.pinned,archived=excluded.archived,
          updated=excluded.updated,deleted=excluded.deleted,revision=excluded.revision,writer=excluded.writer,
          kind=excluded.kind,color=excluded.color,labels=excluded.labels,dirty=0
          WHERE (excluded.revision,excluded.writer)>=(notes.revision,notes.writer)''',
          [owner,r['id'],r['title'],r['body'],r['pinned']==true?1:0,r['archived']==true?1:0,r['updated'],
           r['deleted']==true?1:0,r['revision'],r['writer'],r['kind'] ?? 'text',r['color'] ?? 0,r['labels'] ?? '']);
      }
    });
    if(rows.isNotEmpty) notesChanged.value++;
  }
}
