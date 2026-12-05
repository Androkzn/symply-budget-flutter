package com.andreitekhtelev.symply_budget_flutter

import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec

class MainActivity : FlutterFragmentActivity() {
    private var deviceIdentityChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        deviceIdentityChannel = MethodChannel(
            messenger,
            "symply_budget/device_identity",
            StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue(),
        ).also { it.setMethodCallHandler(DeviceIdentity(applicationContext)) }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        deviceIdentityChannel?.setMethodCallHandler(null)
        deviceIdentityChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
