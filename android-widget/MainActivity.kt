package dev.aditya.todo_app

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var permissionResult: MethodChannel.Result? = null
    private var bridge: MethodChannel? = null
    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        bridge = MethodChannel(engine.dartExecutor.binaryMessenger, "todo/widget")
        bridge!!.setMethodCallHandler { call, result ->
            when (call.method) {
                "refresh" -> { TodayWidget.refresh(this); result.success(null) }
                "scheduleReminders" -> {
                    val enabled=call.arguments==true
                    if(enabled && android.os.Build.VERSION.SDK_INT>=33 &&
                        checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)!=android.content.pm.PackageManager.PERMISSION_GRANTED){
                        if(permissionResult==null){
                            permissionResult=result
                            requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),7401)
                        } else result.success(false)
                    }else{
                        val allowed=!enabled || androidx.core.app.NotificationManagerCompat.from(this).areNotificationsEnabled()
                        if(allowed)ReminderWorker.schedule(this,enabled)
                        result.success(allowed)
                    }
                }
                "takeAction" -> {
                    val action = intent.getStringExtra("task")
                    intent.removeExtra("task")
                    result.success(action)
                }
                else -> result.notImplemented()
            }
        }
    }
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode,permissions,grantResults)
        if(requestCode==7401){
            val granted=grantResults.firstOrNull()==android.content.pm.PackageManager.PERMISSION_GRANTED
            if(granted)ReminderWorker.schedule(this,true)
            permissionResult?.success(granted)
            permissionResult=null
        }
    }
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        bridge?.invokeMethod("action", null)
    }
}
