package `in`.moops.stride

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import `in`.moops.stride.location.StrideLocationPlugin

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.plugins.add(StrideLocationPlugin())

        // Back during a run sends the app to the background (like Home)
        // instead of finishing the activity and ending the run.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "stride/app")
            .setMethodCallHandler { call, result ->
                if (call.method == "moveToBack") {
                    result.success(moveTaskToBack(true))
                } else {
                    result.notImplemented()
                }
            }
    }
}
