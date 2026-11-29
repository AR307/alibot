package app.nekodot.client

import android.app.Activity
import android.os.Handler
import android.os.Looper
import com.alipay.sdk.app.PayTask
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/** Pays an order string from nekodot's Relay in the Alipay app (APP 支付). */
object AlipayPay {
    fun register(activity: Activity, engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, "app.nekodot/alipay")
            .setMethodCallHandler { call, result ->
                if (call.method != "pay") return@setMethodCallHandler result.notImplemented()
                val order = requireNotNull(call.arguments as? String)
                // PayTask blocks until the payer comes back from Alipay.
                Thread {
                    val outcome = PayTask(activity).payV2(order, true)
                    Handler(Looper.getMainLooper()).post { result.success(outcome["resultStatus"]) }
                }.start()
            }
    }
}
