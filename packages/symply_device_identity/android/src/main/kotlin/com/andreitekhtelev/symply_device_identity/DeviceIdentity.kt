package com.andreitekhtelev.symply_device_identity

import android.annotation.TargetApi
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.util.Base64
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.math.BigInteger
import java.security.KeyFactory
import java.security.Signature
import java.security.SignatureException
import java.security.interfaces.ECPublicKey
import java.security.spec.ECFieldFp
import java.security.spec.X509EncodedKeySpec
import javax.crypto.KeyAgreement
import java.util.concurrent.Executors
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.MessageDigest
import java.security.PrivateKey
import java.security.spec.ECGenParameterSpec
import java.util.Locale

internal class DeviceIdentity(private val context: Context) : MethodChannel.MethodCallHandler {
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val reply = object : MethodChannel.Result {
            override fun success(value: Any?) { main.post { result.success(value) } }
            override fun error(code: String, message: String?, details: Any?) {
                main.post { result.error(code, message, details) }
            }
            override fun notImplemented() { main.post { result.notImplemented() } }
        }
        worker.execute {
            when (call.method) {
                "isSupported" -> reply.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.S)
                "loadOrCreate" -> handleLoadOrCreate(call.arguments, reply)
                "sign", "agree" -> handleCrypto(call, reply)
                "verify" -> handleVerify(call.arguments, reply)
                "deleteAll" -> handleDeleteAll(reply)
                else -> reply.notImplemented()
            }
        }
    }

    private fun handleVerify(arguments: Any?, result: MethodChannel.Result) {
        try {
            val args = arguments as? Map<*, *> ?: throw InvalidRequestException()
            if (args.size != 3) throw InvalidRequestException()
            val publicKey = parsePeer(decode(args["publicKey"], 91))
            val message = decode(args["message"], 128 * 1024)
            val signature = decode(args["signature"], 64)
            if (signature.size != 64) throw InvalidRequestException()
            val verifier = Signature.getInstance("SHA256withECDSA")
            verifier.initVerify(publicKey)
            verifier.update(message)
            // Malformed/out-of-range scalars are invalid signatures, never provider errors.
            val valid = try {
                verifier.verify(rawToDer(signature))
            } catch (_: SignatureException) { false }
            result.success(valid)
        } catch (_: InvalidRequestException) {
            result.error("invalid_request", "Device identity request is invalid.", null)
        } catch (_: Exception) {
            result.error("storage", "Device identity operation is unavailable.", null)
        }
    }

    private fun rawToDer(raw: ByteArray): ByteArray {
        // Positive, minimally encoded ASN.1 INTEGERs, preserving leading sign zeros.
        fun integer(start: Int): ByteArray {
            var first = start
            while (first < start + 31 && raw[first] == 0.toByte()) first++
            val padding = if ((raw[first].toInt() and 128) != 0) 1 else 0
            val length = start + 32 - first + padding
            val encoded = ByteArray(length + 2)
            encoded[0] = 2
            encoded[1] = length.toByte()
            raw.copyInto(encoded, 2 + padding, first, start + 32)
            return encoded
        }
        val body = integer(0) + integer(32)
        return byteArrayOf(0x30, body.size.toByte()) + body
    }

    private fun handleCrypto(call: MethodCall, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            result.error("unsupported", "Device identity requires Android 12 or later.", null)
            return
        }
        try {
            val args = call.arguments as? Map<*, *> ?: throw InvalidRequestException()
            val backend = args["backend"] as? String ?: throw InvalidRequestException()
            val email = args["email"] as? String ?: throw InvalidRequestException()
            if (args.size != 3 || backend.isBlank() || email.isBlank() ||
                '\u0000' in backend || '\u0000' in email) throw InvalidRequestException()
            val bytes = if (call.method == "sign") {
                decode(args["message"], 128 * 1024)
            } else {
                decode(args["peerPublicKey"], 91)
            }
            val peer = if (call.method == "agree") parsePeer(bytes) else null
            val output = synchronized(lock) {
                val prefix = aliasPrefix(backend, email)
                val marker = File(checkNotNull(context.noBackupFilesDir), "$prefix.committed")
                if (!hasCommitMarker(marker)) throw IncompleteIdentityException()
                val store = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
                // Both members must be valid even when only one is used. Never generate here.
                val agreement = readPublicKey(store, "$prefix.agreement")
                    ?: throw IncompleteIdentityException()
                val signing = readPublicKey(store, "$prefix.signing")
                    ?: throw IncompleteIdentityException()
                if (agreement == signing) throw IncompleteIdentityException()
                if (call.method == "sign") {
                    val key = store.getKey("$prefix.signing", null) as PrivateKey
                    // AndroidKeyStore supports SHA256withECDSA; its result is ASN.1 DER.
                    // The provider hashes the message once, then we only re-encode r and s.
                    val signer = Signature.getInstance("SHA256withECDSA")
                    signer.initSign(key)
                    signer.update(bytes)
                    derToRaw(signer.sign())
                } else {
                    val key = store.getKey("$prefix.agreement", null) as PrivateKey
                    KeyAgreement.getInstance("ECDH", ANDROID_KEYSTORE).run {
                        init(key)
                        doPhase(checkNotNull(peer), true)
                        generateSecret().also { if (it.size != 32) throw IOException() }
                    }
                }
            }
            result.success(encode(output))
        } catch (_: InvalidRequestException) {
            result.error("invalid_request", "Device identity request is invalid.", null)
        } catch (_: IncompleteIdentityException) {
            result.error("identity_incomplete", "Device identity keys are incomplete.", null)
        } catch (_: Exception) {
            result.error("storage", "Device identity operation is unavailable.", null)
        }
    }

    private fun decode(value: Any?, maxBytes: Int): ByteArray {
        val encoded = value as? String ?: throw InvalidRequestException()
        if (encoded.length > (maxBytes * 8 + 5) / 6 ||
            !encoded.matches(Regex("^[A-Za-z0-9_-]*$"))) throw InvalidRequestException()
        val bytes = try {
            Base64.decode(encoded, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
        } catch (_: IllegalArgumentException) { throw InvalidRequestException() }
        if (bytes.size > maxBytes || encode(bytes) != encoded) throw InvalidRequestException()
        return bytes
    }

    private fun parsePeer(der: ByteArray): ECPublicKey {
        if (der.size != 91 || !p256SpkiPrefix.indices.all { der[it] == p256SpkiPrefix[it] }) {
            throw InvalidRequestException()
        }
        try {
            val key = KeyFactory.getInstance("EC").generatePublic(X509EncodedKeySpec(der)) as ECPublicKey
            val curve = key.params.curve
            val prime = (curve.field as ECFieldFp).p
            val x = key.w.affineX
            val y = key.w.affineY
            if (x.signum() < 0 || y.signum() < 0 || x >= prime || y >= prime ||
                y.modPow(BigInteger.valueOf(2), prime) !=
                x.modPow(BigInteger.valueOf(3), prime).add(curve.a.multiply(x)).add(curve.b).mod(prime)) {
                throw InvalidRequestException()
            }
            return key
        } catch (_: Exception) { throw InvalidRequestException() }
    }

    private fun derToRaw(der: ByteArray): ByteArray {
        if (der.size !in 8..72 || der[0] != 0x30.toByte() ||
            (der[1].toInt() and 255) != der.size - 2) throw IOException()
        var offset = 2
        val raw = ByteArray(64)
        for (part in 0..1) {
            if (offset + 2 > der.size || der[offset++] != 2.toByte()) throw IOException()
            val length = der[offset++].toInt() and 255
            if (length !in 1..33 || offset + length > der.size) throw IOException()
            val first = der[offset].toInt() and 255
            if (first >= 128 || (length > 1 && first == 0 &&
                    (der[offset + 1].toInt() and 128) == 0)) throw IOException()
            val skip = if (first == 0 && length > 1) 1 else 0
            val size = length - skip
            if (size > 32) throw IOException()
            der.copyInto(raw, (part + 1) * 32 - size, offset + skip, offset + length)
            offset += length
        }
        if (offset != der.size) throw IOException()
        return raw
    }

    private fun handleLoadOrCreate(arguments: Any?, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            result.error("unsupported", "Device identity requires Android 12 or later.", null)
            return
        }

        val scope = arguments as? Map<*, *>
        val backend = scope?.get("backend") as? String
        val email = scope?.get("email") as? String
        if (scope?.size != 2 || backend.isNullOrBlank() || email.isNullOrBlank() ||
            '\u0000' in backend || '\u0000' in email
        ) {
            result.error("invalid_request", "A valid backend and email are required.", null)
            return
        }

        val identity = try {
            loadOrCreate(backend, email)
        } catch (_: IncompleteIdentityException) {
            result.error("identity_incomplete", "Device identity keys are incomplete.", null)
            return
        } catch (_: Exception) {
            result.error("storage", "Device identity storage is unavailable.", null)
            return
        }
        result.success(identity)
    }

    @TargetApi(Build.VERSION_CODES.S)
    private fun loadOrCreate(backend: String, email: String): Map<String, String> = synchronized(lock) {
        val aliasPrefix = aliasPrefix(backend, email)

        val directory = checkNotNull(context.noBackupFilesDir)
        if (!directory.isDirectory) throw IOException()
        val marker = File(directory, "$aliasPrefix.committed")
        val committed = hasCommitMarker(marker)

        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        val agreementPublicKey = loadPublicKey(
            keyStore, "$aliasPrefix.agreement", KeyProperties.PURPOSE_AGREE_KEY, committed,
        )
        val signingPublicKey = loadPublicKey(
            keyStore, "$aliasPrefix.signing", KeyProperties.PURPOSE_SIGN, committed,
        )
        if (agreementPublicKey == signingPublicKey) throw IncompleteIdentityException()

        // An empty file is the commit record. Sync it and its directories before replying,
        // including on retry if a previous call stopped after creating the file.
        if (!committed && !marker.createNewFile()) throw IOException()
        sync(marker)
        sync(directory)
        sync(checkNotNull(directory.parentFile))

        val name = Build.MODEL.orEmpty().trim().take(60)
            .trimEnd { it.isHighSurrogate() }.ifBlank { "Android device" }
        mapOf(
            "name" to name,
            "agreementPublicKey" to agreementPublicKey,
            "signingPublicKey" to signingPublicKey,
        )
    }

    // Local wipe (lib/data/local_wipe.dart): every account's key pair and commit
    // marker on this device. Returns how many entries were removed.
    private fun handleDeleteAll(result: MethodChannel.Result) {
        try {
            result.success(deleteAll())
        } catch (_: Exception) {
            result.error("storage", "Device identity operation is unavailable.", null)
        }
    }

    private fun deleteAll(): Int = synchronized(lock) {
        var removed = 0
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        for (alias in keyStore.aliases().toList()) {
            if (alias.startsWith(ALIAS_ROOT)) {
                keyStore.deleteEntry(alias)
                removed++
            }
        }
        context.noBackupFilesDir?.listFiles()?.forEach { file ->
            if (file.name.startsWith(ALIAS_ROOT) && file.name.endsWith(".committed")) {
                if (!file.delete()) throw IOException()
                removed++
            }
        }
        removed
    }

    private fun aliasPrefix(backend: String, email: String): String {
        val hash = MessageDigest.getInstance("SHA-256").apply {
            update(backend.toByteArray(Charsets.UTF_8))
            update(0)
        }
        val scopeHash = encode(hash.digest(email.lowercase(Locale.ROOT).toByteArray(Charsets.UTF_8)))
        return "$ALIAS_ROOT$scopeHash"

    }

    private fun loadPublicKey(keyStore: KeyStore, alias: String, purpose: Int, committed: Boolean): String {
        readPublicKey(keyStore, alias)?.let { return it }
        if (committed) throw IncompleteIdentityException()

        val spec = KeyGenParameterSpec.Builder(alias, purpose)
            .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
        if (purpose == KeyProperties.PURPOSE_SIGN) spec.setDigests(KeyProperties.DIGEST_SHA256)
        val generator = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, ANDROID_KEYSTORE)
        generator.initialize(spec.build())
        generator.generateKeyPair()

        return readPublicKey(keyStore, alias) ?: throw IncompleteIdentityException()
    }

    private fun readPublicKey(keyStore: KeyStore, alias: String): String? {
        // A private key handle confirms the entry exists even if certificate lookup fails.
        val key = keyStore.getKey(alias, null) ?: return null
        if (key !is PrivateKey || key.algorithm != KeyProperties.KEY_ALGORITHM_EC) {
            throw IncompleteIdentityException()
        }
        val der = keyStore.getCertificate(alias)?.publicKey?.encoded ?: throw IncompleteIdentityException()
        if (der.size != 91 || !p256SpkiPrefix.indices.all { der[it] == p256SpkiPrefix[it] }) {
            throw IncompleteIdentityException()
        }
        return encode(der)
    }

    private fun hasCommitMarker(marker: File): Boolean {
        val stat = try {
            Os.lstat(marker.path)
        } catch (error: ErrnoException) {
            if (error.errno == OsConstants.ENOENT) return false
            throw error
        }
        if (!OsConstants.S_ISREG(stat.st_mode)) throw IOException()
        return true
    }

    private fun sync(file: File) {
        val descriptor = Os.open(file.path, OsConstants.O_RDONLY or OsConstants.O_NOFOLLOW, 0)
        try {
            Os.fsync(descriptor)
        } finally {
            Os.close(descriptor)
        }
    }

    private fun encode(bytes: ByteArray): String =
        Base64.encodeToString(bytes, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)

    private class InvalidRequestException : Exception()

    private class IncompleteIdentityException : Exception()

    private companion object {
        const val ANDROID_KEYSTORE = "AndroidKeyStore"
        const val ALIAS_ROOT = "symply_budget.device_identity.v1."
        val lock = Any()
        val worker = Executors.newSingleThreadExecutor()
        val main = Handler(Looper.getMainLooper())

        // DER header for id-ecPublicKey, prime256v1, and a 65-byte uncompressed EC point.
        val p256SpkiPrefix = byteArrayOf(
            0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86.toByte(), 0x48,
            0xCE.toByte(), 0x3D, 0x02, 0x01, 0x06, 0x08, 0x2A, 0x86.toByte(),
            0x48, 0xCE.toByte(), 0x3D, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00, 0x04,
        )
    }
}
