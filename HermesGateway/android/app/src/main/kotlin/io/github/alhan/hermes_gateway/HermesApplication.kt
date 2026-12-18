package io.github.alhan.hermes_gateway

import android.app.Application
import com.dexterous.flutterlocalnotifications.FlutterLocalNotificationsPlugin
import com.it_nomads.fluttersecurestorage.FlutterSecureStoragePlugin
import com.pravera.flutter_foreground_task.FlutterForegroundTaskLifecycleListener
import com.pravera.flutter_foreground_task.FlutterForegroundTaskPlugin
import com.pravera.flutter_foreground_task.FlutterForegroundTaskStarter
import io.flutter.embedding.engine.FlutterEngine

/// 0.8.0 — FGS task engine AYRI bir FlutterEngine üzerinde çalışır; native
/// plugin'ler o engine'e otomatik kaydolmaz. onEngineCreate kancası monitor'ün
/// ihtiyaç duyduğu plugin'leri kaydeder: secure storage (pending run + API
/// anahtarı), local notifications (uyarı bildirimi) ve plugin'in kendi
/// methods kanalı (task handler'dan stopService/updateService).
///
/// Application seviyesinde kayıt: headless servis yeniden başlatmalarını da
/// (process kill + RestartReceiver — Activity hiç oluşmaz) kapsar.
class HermesApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        FlutterForegroundTaskPlugin.addTaskLifecycleListener(TaskEnginePluginRegistrar)
    }
}

object TaskEnginePluginRegistrar : FlutterForegroundTaskLifecycleListener {
    override fun onEngineCreate(flutterEngine: FlutterEngine?) {
        // getPlugins(): PluginRegistry arayüzü döner (pluginRegistry field'i
        // private, dönüş tipi FlutterEngineConnectionRegistry package-private).
        flutterEngine?.plugins?.apply {
            add(FlutterSecureStoragePlugin())
            add(FlutterLocalNotificationsPlugin())
            add(FlutterForegroundTaskPlugin())
        }
    }

    override fun onTaskStart(starter: FlutterForegroundTaskStarter) {}
    override fun onTaskRepeatEvent() {}
    override fun onTaskDestroy() {}
    override fun onEngineWillDestroy() {}
}