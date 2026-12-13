package dev.aditya.todo_app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.database.sqlite.SQLiteDatabase
import android.graphics.Color
import android.net.Uri
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors

class TodayWidget : AppWidgetProvider() {
    companion object {
        private val executor = Executors.newSingleThreadExecutor()
        fun refresh(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(ComponentName(context, TodayWidget::class.java))
            if (ids.isNotEmpty()) context.sendBroadcast(Intent(context, TodayWidget::class.java)
                .setAction(AppWidgetManager.ACTION_APPWIDGET_UPDATE)
                .putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids))
        }
    }
    override fun onEnabled(context: Context) { SyncWorker.schedule(context) }
    override fun onDisabled(context: Context) { androidx.work.WorkManager.getInstance(context).cancelUniqueWork("today-widget-periodic") }
    override fun onAppWidgetOptionsChanged(c: Context, manager: AppWidgetManager, id: Int, options: Bundle) { refresh(c) }
    override fun onReceive(c: Context, intent: Intent) {
        if (intent.action !in listOf("todo.toggle","todo.opacity",AppWidgetManager.ACTION_APPWIDGET_UPDATE)) {
            super.onReceive(c,intent)
            return
        }
        val pending = goAsync()
        executor.execute {
            try { render(c,intent) } finally { pending.finish() }
        }
    }
    private fun open(c: Context, task: String): PendingIntent {
        val intent = Intent(c,MainActivity::class.java).setData(Uri.parse("today://open/"+task))
            .putExtra("task",task).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        return PendingIntent.getActivity(c,0,intent,PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }
    private fun command(c: Context, action: String, owner: String="", id: String=""): PendingIntent {
        val intent = Intent(c,TodayWidget::class.java).setAction(action)
            .setData(Uri.parse("today://widget/"+action+"/"+owner+"/"+id))
            .putExtra("owner",owner).putExtra("id",id)
        return PendingIntent.getBroadcast(c,0,intent,PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }
    private fun render(c: Context, intent: Intent) {
        val prefs = c.getSharedPreferences("widget",0)
        var surface = prefs.getInt("surface",0)
        if(intent.action=="todo.opacity"){
            surface=(surface+1)%3
            prefs.edit().putInt("surface",surface).apply()
        }
        val manager=AppWidgetManager.getInstance(c)
        val dbPath=c.getDatabasePath("tasks.db")
        val today=SimpleDateFormat("yyyy-MM-dd",Locale.US).format(Date())
        val rows=mutableListOf<List<String>>()
        var total=0
        var active=""
        var progress="Open Today and sign in"
        if(dbPath.exists()) SQLiteDatabase.openDatabase(dbPath.path,null,SQLiteDatabase.OPEN_READWRITE).use { db ->
            db.rawQuery("SELECT value FROM settings WHERE key='active'",null).use { if(it.moveToFirst()) active=it.getString(0) }
            if(active.isNotEmpty()){
                if(intent.action=="todo.toggle" && intent.getStringExtra("owner")==active){
                    db.execSQL("""UPDATE tasks SET done=1-done,revision=revision+1,dirty=1,
                        writer=(SELECT value FROM settings WHERE key='device')
                        WHERE owner=(SELECT value FROM settings WHERE key='active') AND owner=? AND id=? AND deleted=0""",
                        arrayOf(active,intent.getStringExtra("id") ?: ""))
                    SyncWorker.enqueue(c)
                }
                db.rawQuery("SELECT count(*),coalesce(sum(done),0) FROM tasks WHERE owner=? AND due=? AND deleted=0",arrayOf(active,today)).use {
                    it.moveToFirst();progress="${it.getInt(1)} of ${it.getInt(0)} complete today"
                }
                db.rawQuery("SELECT count(*) FROM tasks WHERE owner=? AND deleted=0",arrayOf(active)).use {
                    it.moveToFirst();total=it.getInt(0)
                }
                db.rawQuery("SELECT id,title,due,done FROM tasks WHERE owner=? AND deleted=0 ORDER BY done,due,title COLLATE NOCASE,id LIMIT 6",arrayOf(active)).use {
                    while(it.moveToNext()) rows.add((0..3).map { col->it.getString(col) })
                }
            }
        }
        for(widgetId in manager.getAppWidgetIds(ComponentName(c,TodayWidget::class.java))){
            val view=RemoteViews(c.packageName,R.layout.today_widget)
            view.setImageViewResource(R.id.card,listOf(R.drawable.panel_glass,R.drawable.panel_clear,R.drawable.panel_smoke)[surface])
            view.setTextViewText(R.id.date,"Today  ·  "+SimpleDateFormat("d MMM",Locale.getDefault()).format(Date()))
            view.setOnClickPendingIntent(R.id.progress,open(c,"home"))
            view.setOnClickPendingIntent(R.id.date,open(c,"home"))
            view.setOnClickPendingIntent(R.id.opacity,command(c,"todo.opacity"))
            view.setOnClickPendingIntent(R.id.add,open(c,"add"))
            view.removeAllViews(R.id.rows)
            val height=manager.getAppWidgetOptions(widgetId).getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT,200)
            val visibleRows=rows.take(((height-92)/48).coerceIn(0,6))
            val remaining=total-visibleRows.size
            view.setTextViewText(R.id.progress,if(remaining>0) "$progress  ·  +$remaining more" else progress)
            for(row in visibleRows){
                val item=RemoteViews(c.packageName,R.layout.today_row)
                val completed=row[3]=="1"
                item.setImageViewResource(R.id.check,if(completed) R.drawable.check_done else R.drawable.check_open)
                item.setContentDescription(R.id.check,(if(completed) "Reopen " else "Complete ")+row[1])
                item.setTextColor(R.id.title,if(completed) Color.LTGRAY else Color.WHITE)
                item.setTextViewText(R.id.title,row[1])
                item.setTextViewText(R.id.due,if(row[2]==today) "Today" else row[2].takeLast(5))
                item.setTextColor(R.id.due,if(row[2]<today && row[3]=="0") Color.rgb(235,161,153) else Color.LTGRAY)
                item.setOnClickPendingIntent(R.id.check,command(c,"todo.toggle",active,row[0]))
                item.setOnClickPendingIntent(R.id.title,open(c,row[0]))
                view.addView(R.id.rows,item)
            }
            manager.updateAppWidget(widgetId,view)
        }
    }
}
