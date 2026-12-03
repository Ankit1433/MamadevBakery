package `in`.smartbakery.smart_bakery

import android.os.Build
import android.print.PrintAttributes
import android.print.PrintManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "in.smartbakery.smart_bakery/updates",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "installedArm64Build" -> result.success(installedArm64App()?.get("versionCode"))
                "installedArm64App" -> result.success(installedArm64App())
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "in.smartbakery.smart_bakery/printing",
        ).setMethodCallHandler { call, result ->
            if (call.method != "printReceipt") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val pdf = call.argument<ByteArray>("pdf")
            val title = call.argument<String>("title")?.take(80) ?: "Bakery receipt"
            val widthMm = call.argument<Int>("widthMm")
            val printManager = getSystemService(PrintManager::class.java)
            if (pdf == null || pdf.size !in 6..5242880 ||
                (widthMm != 58 && widthMm != 80) || printManager == null
            ) {
                result.success(false)
                return@setMethodCallHandler
            }
            val receiptWidth = if (widthMm == 58) 2283 else 3150
            val attributes = PrintAttributes.Builder()
                .setMediaSize(PrintAttributes.MediaSize("bakery-thermal-$widthMm", "$widthMm mm receipt", receiptWidth, 11811))
                .setMinMargins(PrintAttributes.Margins.NO_MARGINS)
                .build()
            try {
                printManager.print(title, ReceiptPrintAdapter(title, pdf), attributes)
                result.success(true)
            } catch (_: RuntimeException) {
                result.success(false)
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun installedArm64App(): Map<String, Any?>? {
        if (packageName != "in.smartbakery.smart_bakery" ||
            "arm64-v8a" !in Build.SUPPORTED_ABIS
        ) return null
        val app = packageManager.getPackageInfo(packageName, 0)
        return mapOf("versionCode" to app.versionCode, "versionName" to app.versionName)
    }
}
