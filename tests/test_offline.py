"""Exercise the app's SQLite statements and the production Cinnamon helper."""
import importlib.util
import re
import sqlite3
import unittest
from pathlib import Path

ROOT=Path(__file__).resolve().parents[1]
SOURCE=(ROOT/'lib/store.dart').read_text()
spec=importlib.util.spec_from_file_location('desklet_store',ROOT/'cinnamon/today@todoapp/store.py')
helper=importlib.util.module_from_spec(spec)
spec.loader.exec_module(helper)

class LocalTasks(unittest.TestCase):
    def setUp(self):
        self.db=sqlite3.connect(':memory:')
        self.addCleanup(self.db.close)
        self.db.row_factory=sqlite3.Row
        # Read the actual SQL that creates schema version 1 in the Dart app.
        for quote,statement in re.findall(r"await d.execute\(('''|\"\"\"|')(CREATE TABLE .*?)\1\);",SOURCE,re.S):
            self.db.execute(statement)
        template=re.search(r'"""(CREATE TRIGGER .*?)"""',SOURCE,re.S).group(1)
        edit_action=re.search(r'"""(CASE WHEN NEW.deleted.*?END)"""',SOURCE,re.S).group(1)
        for op,action in [('INSERT',"'Added'"),('UPDATE',edit_action)]:
            statement=template.replace('${op.toLowerCase()}',op.lower()).replace('$op',op).replace('$action',action)
            self.db.execute(statement)
        self.db.executemany("INSERT INTO settings VALUES(?,?)",[('device','device-a'),('active','alice')])
        self.merge=re.search(r"tx.rawInsert\('''(INSERT INTO tasks.*?)'''",SOURCE,re.S).group(1)

    def command(self,*args):
        return helper.handle(self.db,args)

    def test_widget_create_complete_reopen_offline(self):
        row=self.command('add','alice','  Buy milk  ')['tasks'][0]
        self.assertEqual(row['title'],'Buy milk')
        for done in (1,0):
            current=self.command('toggle','alice',row['id'])['tasks'][0]
            self.assertEqual(current['done'],done)
        self.assertEqual(tuple(self.db.execute('SELECT revision,dirty FROM tasks').fetchone()),(3,1))
        self.assertEqual([r[0] for r in self.db.execute('SELECT action FROM events ORDER BY rowid')],
                         ['Added','Completed','Reopened'])

    def test_stale_widget_for_previous_user(self):
        old=self.command('add','alice','Private')['tasks'][0]
        self.db.execute("UPDATE settings SET value='bob' WHERE key='active'")
        self.assertEqual(self.command('toggle','alice',old['id'])['tasks'],[])
        self.assertEqual(self.command('add','alice','stale')['tasks'],[])
        self.db.execute("UPDATE settings SET value='' WHERE key='active'")
        self.assertFalse(self.command('list')['signed'])
        self.assertEqual(self.db.execute('SELECT count(*) FROM tasks').fetchone()[0],1)

    def test_merge_and_retries(self):
        row=self.command('add','alice','Plan')['tasks'][0]
        self.command('toggle','alice',row['id'])
        incoming=['alice',row['id'],'Plan',row['due'],1,0,1,'device-z']
        self.db.execute(self.merge,incoming)
        self.assertEqual(self.db.execute('SELECT dirty FROM tasks').fetchone()[0],1)
        incoming[6:]=[2,'device-a']
        self.db.execute(self.merge,incoming)
        self.assertEqual(self.db.execute('SELECT dirty FROM tasks').fetchone()[0],0)
        incoming[5:]=[1,2,'device-z']
        for _ in range(2):
            self.db.execute(self.merge,incoming)
        self.assertEqual(self.command('list')['tasks'],[])
        incoming[5:]=[0,2,'device-a']
        self.db.execute(self.merge,incoming)
        self.assertEqual(self.command('list')['tasks'],[])
        self.assertEqual(self.db.execute('SELECT count(*) FROM events').fetchone()[0],2)

    def test_invalid_titles(self):
        for title in ('  ','x'*241):
            self.assertEqual(self.command('add','alice',title)['tasks'],[])

class LocalNotes(unittest.TestCase):
    def setUp(self):
        self.db=sqlite3.connect(':memory:')
        self.addCleanup(self.db.close)
        statement=re.search(r"await d.execute\('''(CREATE TABLE IF NOT EXISTS notes.*?)'''\);",SOURCE,re.S).group(1)
        self.db.execute(statement)
        self.db.execute(statement)  # The v1 -> v2 upgrade may run it again.
        self.merge=re.search(r"tx.rawInsert\('''(INSERT INTO notes.*?)'''",SOURCE,re.S).group(1)
        self.restore=re.search(r"rawUpdate\('''(UPDATE notes SET deleted=0.*?)'''",SOURCE,re.S).group(1)

    def row(self):
        return self.db.execute('SELECT title,body,deleted,revision,writer,dirty FROM notes').fetchone()

    def test_merge_newer_wins_and_tombstones_hold(self):
        self.db.execute("INSERT INTO notes VALUES('alice','n1','Local','draft',0,0,'t1',0,2,'device-a',1,'text',0,'')")
        incoming=['alice','n1','Old','stale',0,0,'t0',0,1,'device-z','text',0,'']
        self.db.execute(self.merge,incoming)
        self.assertEqual(self.row(),('Local','draft',0,2,'device-a',1))
        incoming=['alice','n1','Remote','- [x] newer',1,0,'t2',1,3,'device-z','list',4,'Home\nWork']
        self.db.execute(self.merge,incoming)
        self.assertEqual(self.row(),('Remote','- [x] newer',1,3,'device-z',0))
        self.assertEqual(self.db.execute('SELECT kind,color,labels FROM notes').fetchone(),('list',4,'Home\nWork'))
        self.db.execute(self.merge,['alice','n1','Ghost','edit',0,0,'t3',0,2,'device-b','text',0,''])
        self.assertEqual(self.row()[2],1)

    def test_upgrade_from_v2_adds_columns(self):
        old=sqlite3.connect(':memory:')
        self.addCleanup(old.close)
        old.execute('CREATE TABLE notes(owner,id,title,body,pinned,archived,updated,deleted,revision,writer,dirty)')
        old.execute("INSERT INTO notes VALUES('alice','n1','T','B',0,0,'t',0,1,'d',0)")
        for _,statement in re.findall(r'await d.execute\((["\'])(ALTER TABLE notes .*?)\1\);',SOURCE):
            old.execute(statement)
        self.assertEqual(old.execute('SELECT kind,color,labels FROM notes').fetchone(),('text',0,''))

    def test_restore_outranks_tombstone(self):
        self.db.execute("INSERT INTO notes VALUES('alice','n1','T','B',0,0,'t1',1,4,'device-z',0,'text',0,'')")
        self.db.execute(self.restore,['t2','device-a','alice','n1'])
        self.assertEqual(self.row(),('T','B',0,5,'device-a',1))

if __name__=='__main__':
    unittest.main()
