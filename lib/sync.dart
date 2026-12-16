import 'package:supabase_flutter/supabase_flutter.dart';
import 'store.dart';

class TaskSync {
  final Store store;
  final SupabaseClient api;
  final String owner;
  TaskSync(this.store,this.api,this.owner);
  void checkAccount() {
    if(api.auth.currentUser?.id != owner) throw StateError('Account changed');
  }
  Future<void> run({bool refreshWidget=true}) async {
    checkAccount();
    final changes=await store.db.query('tasks',where:'owner=? AND dirty=1',whereArgs:[owner]);
    for(final r in changes) {
      checkAccount();
      await api.rpc('put_todo',params:{
        'p_owner':owner,'p_id':r['id'],'p_title':r['title'],'p_due':r['due'],'p_done':r['done']==1,
        'p_deleted':r['deleted']==1,'p_revision':r['revision'],'p_writer':r['writer']
      });
    }
    String? after;
    while(true) {
      checkAccount();
      var query=api.from('todo_tasks').select().eq('owner',owner);
      if(after != null) query=query.gt('id',after);
      final rows=await query.order('id',ascending:true).limit(200);
      if(rows.isEmpty) break;
      await store.merge(rows,owner);
      after=rows.last['id'] as String;
    }
    final events=await store.db.query('events',where:'owner=? AND dirty=1',whereArgs:[owner]);
    for(final event in events){
      checkAccount();
      await api.from('todo_events').upsert(Map<String,dynamic>.from(event)..remove('dirty'),
        onConflict:'owner,id',ignoreDuplicates:true);
      await store.db.update('events',{'dirty':0},where:'owner=? AND id=?',whereArgs:[owner,event['id']]);
    }
    checkAccount();
    final history=await api.from('todo_events').select().eq('owner',owner)
      .order('at',ascending:false).order('id',ascending:false).limit(100);
    final batch=store.db.batch();
    for(final e in history){
      batch.rawInsert('INSERT OR IGNORE INTO events(id,owner,title,action,at,dirty) VALUES(?,?,?,?,?,0)',
        [e['id'],owner,e['title'],e['action'],e['at']]);
    }
    await batch.commit(noResult:true);
    await syncNotes();
    if(refreshWidget)await store.refreshWidget();
  }

  Future<void> syncNotes() async {
    checkAccount();
    final changes=await store.db.query('notes',where:'owner=? AND dirty=1',whereArgs:[owner]);
    for(final r in changes) {
      checkAccount();
      final params={
        'p_owner':owner,'p_id':r['id'],'p_title':r['title'],'p_body':r['body'],
        'p_pinned':r['pinned']==1,'p_archived':r['archived']==1,'p_updated':r['updated'],
        'p_deleted':r['deleted']==1,'p_revision':r['revision'],'p_writer':r['writer']
      };
      try {
        await api.rpc('put_note',params:{...params,'p_kind':r['kind'],'p_color':r['color'],'p_labels':r['labels']});
      } on PostgrestException catch(e) {
        // Migration 003 not applied yet: keep syncing text, title and flags.
        if(e.code != 'PGRST202') rethrow;
        await api.rpc('put_note',params:params);
      }
    }
    String? after;
    while(true) {
      checkAccount();
      var query=api.from('todo_notes').select().eq('owner',owner);
      if(after != null) query=query.gt('id',after);
      final rows=await query.order('id',ascending:true).limit(200);
      if(rows.isEmpty) break;
      await store.mergeNotes(rows,owner);
      after=rows.last['id'] as String;
    }
  }
}
