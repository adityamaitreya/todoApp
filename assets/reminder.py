"""Deliver the latest eligible Today reminder from the local SQLite cache."""
import datetime
import os
import sqlite3
import subprocess
from pathlib import Path


def deliver(db, now, notify):
    db.execute("BEGIN IMMEDIATE")
    settings = dict(db.execute("SELECT key,value FROM settings"))
    owner = settings.get("active")
    if not owner or settings.get("remind.enabled") != "1":
        return
    times = list(map(int, settings["remind.times"].split(",")))
    minute = now.hour * 60 + now.minute
    eligible = [i for i, t in enumerate(times) if 0 <= minute - t < 60]
    if not eligible:
        return
    slot = eligible[-1]
    key = f"remind.sent.{owner}.{slot}"
    date = now.date().isoformat()
    if settings.get(key) == date:
        return
    rows = list(db.execute("SELECT title,done FROM tasks WHERE owner=? AND due=? AND deleted=0 ORDER BY title COLLATE NOCASE,id", (owner,date)))
    pending = [title for title, done in rows if not done]
    if rows and (pending or slot == 4):
        heading = "Morning plan" if slot == 0 else "Daily summary" if slot == 4 else "Still due today"
        if slot == 4:
            body = f"{len(rows)-len(pending)} of {len(rows)} completed."
        else:
            body = f"{len(pending)} pending."
        if pending:
            body += " " + " · ".join(pending[:2])
        notify(heading,body)
    db.execute("INSERT OR REPLACE INTO settings VALUES(?,?)",(key,date))


def main():
    root = Path(os.environ.get("XDG_DATA_HOME") or Path.home()/".local/share")
    path = root/"todo_app/tasks.db"
    if not path.is_file():
        return
    def notify(title, body):
        import html
        subprocess.run(["notify-send","--app-name=Today","--icon=dev.aditya.todo_app","--",title,html.escape(body)],check=True,timeout=10)
    with sqlite3.connect(path,timeout=5) as db:
        deliver(db,datetime.datetime.now(),notify)


if __name__ == "__main__":
    main()
