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

if __name__=='__main__':
    unittest.main()
