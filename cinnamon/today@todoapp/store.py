import datetime
import json
import os
import sqlite3
import sys
import uuid
from pathlib import Path

base = Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share")
path = base / "todo_app/tasks.db"

def handle(db, args):
    owner = db.execute("SELECT value FROM settings WHERE key='active'").fetchone()
    if not owner or not owner[0]:
        return {"signed": False}
    owner = owner[0]
    today = datetime.date.today().isoformat()
    writer = db.execute("SELECT value FROM settings WHERE key='device'").fetchone()[0]
    if args[0] == "add" and args[1] == owner:
        title = args[2].strip()
        if 0 < len(title) <= 240:
            db.execute("INSERT INTO tasks VALUES(?,?,?,?,0,0,1,?,1)",
                       (owner,str(uuid.uuid4()),title,today,writer))
    elif args[0] == "toggle" and args[1] == owner:
        db.execute("UPDATE tasks SET done=1-done,dirty=1,revision=revision+1,writer=? WHERE owner=? AND id=? AND deleted=0",
                   (writer,owner,args[2]))
    rows = db.execute("SELECT id,title,due,done FROM tasks WHERE owner=? AND deleted=0 ORDER BY done,due,title COLLATE NOCASE,id LIMIT 8",(owner,))
    total = db.execute("SELECT count(*) FROM tasks WHERE owner=? AND deleted=0", (owner,)).fetchone()[0]
    return {"total":total,"signed":True,"owner":owner,"today":today,"tasks":[dict(r) for r in rows]}

if __name__ == "__main__":
    if not path.is_file():
        print('{"signed":false}')
    else:
        with sqlite3.connect(path, timeout=5) as db:
            db.row_factory = sqlite3.Row
            db.execute("BEGIN IMMEDIATE" if sys.argv[1] != "list" else "BEGIN")
            print(json.dumps(handle(db,sys.argv[1:])))
