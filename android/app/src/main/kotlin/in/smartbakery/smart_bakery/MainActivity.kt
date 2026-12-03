package `in`.smartbakery.smart_bakery

import android.os.Build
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
            if (call.method == "installedArm64Build") {
                result.success(installedArm64Build())
            } else {
                result.notImplemented()
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun installedArm64Build(): Int? {
        if (packageName != "in.smartbakery.smart_bakery" ||
            "arm64-v8a" !in Build.SUPPORTED_ABIS
        ) return null
        return packageManager.getPackageInfo(packageName, 0).versionCode
    }
}
