import 'dart:io';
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
    final db = await openDatabase(p.join(folder, 'tasks.db'), version: 1,
      onConfigure: (d) async { await d.execute('PRAGMA busy_timeout=5000'); },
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
        await d.insert('settings', {'key':'device','value':const Uuid().v4()});
      });
    final key = (await db.query('settings',where:"key='device'")).single;
    return Store(db,key['value'] as String);
  }

  Future<void> activate(String? owner) async {
    await db.insert('settings',{'key':'active','value':owner ?? ''},conflictAlgorithm: ConflictAlgorithm.replace);
    await refreshWidget();
  }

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
}
