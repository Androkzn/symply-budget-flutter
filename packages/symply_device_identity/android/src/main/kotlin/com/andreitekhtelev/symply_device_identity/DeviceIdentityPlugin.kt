package com.andreitekhtelev.symply_device_identity

import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec

/**
 * Registers `symply_budget/device_identity` on every FlutterEngine through the
 * generated plugin registrant, so the WorkManager background engine gets the
 * same hardware-backed identity as the activity engine (AC-BG-01). Behaviour
 * and keystore aliases are unchanged: [DeviceIdentity] is the former app-module
 * handler, moved verbatim.
 */
class DeviceIdentityPlugin : FlutterPlugin {
    private var channel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val messenger = binding.binaryMessenger
        channel = MethodChannel(
            messenger,
            CHANNEL,
            StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue(),
        ).also { it.setMethodCallHandler(DeviceIdentity(binding.applicationContext)) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    private companion object {
        const val CHANNEL = "symply_budget/device_identity"
    }
}
