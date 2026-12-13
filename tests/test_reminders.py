import datetime
import sqlite3
import unittest

from assets.reminder import deliver


class ReminderDelivery(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(':memory:')
        self.addCleanup(self.db.close)
        self.db.executescript("""
          CREATE TABLE settings(key TEXT PRIMARY KEY,value TEXT);
          INSERT INTO settings VALUES('active','me'),('remind.enabled','1'),
              ('remind.times','480,660,840,1020,1290');
          CREATE TABLE tasks(owner TEXT,title TEXT,done INT,due TEXT,deleted INT,id TEXT);
          INSERT INTO tasks VALUES ('me','Study',0,'2026-12-13',0,'a'),
              ('other','Private',0,'2026-12-13',0,'b'),
              ('me','Later',0,'2026-12-14',0,'c');
        """)

    def tick(self, hour, minute=0, day=13):
        messages = []
        with self.db:
            deliver(self.db, datetime.datetime(2026,12,day,hour,minute),
                    lambda title, text: messages.append((title,text)))
        return messages

    def test_fresh_counts_and_single_delivery(self):
        self.assertEqual(self.tick(8), [('Morning plan','1 pending. Study')])
        self.assertEqual(self.tick(8,1), [])
        self.assertEqual(len(self.tick(11)), 1)
        with self.db:
            self.db.execute("UPDATE tasks SET done=1 WHERE id='a'")
        self.assertEqual(self.tick(14), [])
        self.assertEqual(self.tick(21,30), [('Daily summary','1 of 1 completed.')])
        self.assertEqual(self.tick(8,day=14), [('Morning plan','1 pending. Later')])

    def test_wake_and_device_switch(self):
        self.assertEqual(self.tick(12,1), [])
        self.assertEqual(self.tick(17,15), [('Still due today','1 pending. Study')])
        with self.db:
            self.db.execute("UPDATE settings SET value='0' WHERE key='remind.enabled'")
        self.assertEqual(self.tick(21,30), [])
