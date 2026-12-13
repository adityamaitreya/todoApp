package dev.aditya.todo_app

import android.content.Context
import androidx.work.*
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

class SyncWorker(context: Context, params: WorkerParameters): CoroutineWorker(context,params) {
    override suspend fun doWork(): Result = withContext(Dispatchers.Main) {
        val ctx=applicationContext
        val loader=FlutterInjector.instance().flutterLoader()
        loader.startInitialization(ctx)
        loader.ensureInitializationComplete(ctx,null)
        val engine=FlutterEngine(ctx)
        try {
            val done=CompletableDeferred<Boolean>()
            val bridge=MethodChannel(engine.dartExecutor.binaryMessenger,"todo/background")
            bridge.setMethodCallHandler { call,result ->
                if(call.method=="finish"){
                    result.success(null)
                    done.complete(call.arguments==true)
                }else result.notImplemented()
            }
            engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint(loader.findAppBundlePath(),"widgetSync"))
            if(withTimeoutOrNull(90000L){done.await()}==true){TodayWidget.refresh(ctx);Result.success()}else Result.retry()
        } finally { engine.destroy() }
    }
    companion object {
        fun schedule(c: Context) {
            val request=PeriodicWorkRequestBuilder<SyncWorker>(15,java.util.concurrent.TimeUnit.MINUTES)
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()).build()
            WorkManager.getInstance(c).enqueueUniquePeriodicWork("today-widget-periodic",ExistingPeriodicWorkPolicy.KEEP,request)
        }
        fun enqueue(c: Context) {
            val request=OneTimeWorkRequestBuilder<SyncWorker>().setConstraints(
                Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()).build()
            WorkManager.getInstance(c).enqueueUniqueWork("today-sync",ExistingWorkPolicy.APPEND_OR_REPLACE,request)
        }
    }
}
