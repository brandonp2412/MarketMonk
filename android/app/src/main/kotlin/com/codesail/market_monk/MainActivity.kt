package com.codesail.market_monk

import android.content.Intent
import android.os.Bundle
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.Currency
import java.util.Locale
import java.util.TimeZone

class MainActivity : FlutterActivity() {
    private var backupChannel: BackupChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        backupChannel = BackupChannel(this, flutterEngine.dartExecutor.binaryMessenger)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "market_monk/device_region",
        ).setMethodCallHandler { call, result ->
            if (call.method != "getLocalCurrencyCode") {
                result.notImplemented()
                return@setMethodCallHandler
            }

            val currencyCode = try {
                val region = android.icu.util.TimeZone.getRegion(TimeZone.getDefault().id)
                val locale = Locale.Builder().setRegion(region).build()
                Currency.getInstance(locale).currencyCode
            } catch (_: Exception) {
                null
            }

            result.success(currencyCode)
        }
    }

    @Deprecated("Needed for the storage access framework folder picker")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        backupChannel?.onActivityResult(requestCode, if (resultCode == RESULT_OK) data else null)
    }
}
