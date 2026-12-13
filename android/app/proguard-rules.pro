# Room 2.5 constructs WorkManager's database by name and calls its no-arg constructor.
-keep class androidx.work.impl.WorkDatabase_Impl {
    public <init>();
}

# WorkManager recreates this periodic worker from its persisted class name.
-keep class dev.aditya.todo_app.ReminderWorker {
    public <init>(android.content.Context, androidx.work.WorkerParameters);
}
