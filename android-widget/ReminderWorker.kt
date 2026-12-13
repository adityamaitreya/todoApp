package dev.aditya.todo_app

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.database.sqlite.SQLiteDatabase
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Locale
import java.util.concurrent.TimeUnit

class ReminderWorker(private val ctx: Context, params: WorkerParameters): Worker(ctx,params) {
    override fun doWork(): Result {
        if (!NotificationManagerCompat.from(ctx).areNotificationsEnabled()) return Result.success()
        val path=ctx.getDatabasePath("tasks.db")
        if (!path.exists()) return Result.success()
        return try {
            SQLiteDatabase.openDatabase(path.path,null,SQLiteDatabase.OPEN_READWRITE).use { db ->
                db.beginTransaction()
                try { deliver(db); db.setTransactionSuccessful() } finally { db.endTransaction() }
            }
            Result.success()
        } catch (_: android.database.sqlite.SQLiteException) { Result.retry() }
    }

    private fun deliver(db: SQLiteDatabase) {
        fun setting(key: String): String? =
            db.rawQuery("SELECT value FROM settings WHERE key=?", arrayOf(key)).use {
                if(it.moveToFirst()) it.getString(0) else null
            }
        if(setting("remind.enabled")!="1") return
        val owner=setting("active")?.takeIf { it.isNotEmpty() } ?: return
        val times=setting("remind.times")?.split(",")?.map { it.toInt() } ?: return
        val now=Calendar.getInstance()
        val minute=now.get(Calendar.HOUR_OF_DAY)*60+now.get(Calendar.MINUTE)
        val slot=times.indexOfLast { minute-it in 0..59 }
        if(slot<0) return
        val day=SimpleDateFormat("yyyy-MM-dd",Locale.US).format(now.time)
        val key="remind.sent.$owner.$slot"
        if(setting(key)==day) return
        var count=0
        var pending=0
        val titles=mutableListOf<String>()
        db.rawQuery("SELECT title,done FROM tasks WHERE owner=? AND due=? AND deleted=0 ORDER BY title COLLATE NOCASE,id",arrayOf(owner,day)).use {
            while(it.moveToNext()){
                count++
                if(it.getInt(1)==0){pending++; if(titles.size<2)titles.add(it.getString(0))}
            }
        }
        if(count>0 && (pending>0 || slot==4)){
            val heading=when(slot){0->"Morning plan";4->"Daily summary";else->"Still due today"}
            val body=if(slot==4) "${count-pending} of $count completed." else "$pending pending."
            val text=(body+" "+titles.joinToString(" · ")).trim()
            val manager=ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if(Build.VERSION.SDK_INT>=26) manager.createNotificationChannel(NotificationChannel("reminders","Task reminders",NotificationManager.IMPORTANCE_DEFAULT))
            val launch=PendingIntent.getActivity(ctx,0,Intent(ctx,MainActivity::class.java),PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            val message=NotificationCompat.Builder(ctx,"reminders").setSmallIcon(R.drawable.ic_reminder)
                .setContentTitle(heading).setContentText(text).setStyle(NotificationCompat.BigTextStyle().bigText(text))
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE).setAutoCancel(true).setContentIntent(launch).build()
            manager.notify(3100+slot,message)
        }
        db.execSQL("INSERT OR REPLACE INTO settings VALUES(?,?)",arrayOf(key,day))
    }

    companion object {
        fun schedule(ctx: Context, enabled: Boolean) {
            val manager=WorkManager.getInstance(ctx)
            if(enabled) {
                val request=PeriodicWorkRequestBuilder<ReminderWorker>(15,TimeUnit.MINUTES).build()
                manager.enqueueUniquePeriodicWork("today-reminders",ExistingPeriodicWorkPolicy.KEEP,request)
            } else {
                manager.cancelUniqueWork("today-reminders")
                val notifications=ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                for(id in 3100..3104)notifications.cancel(id)
            }
        }
    }
}
