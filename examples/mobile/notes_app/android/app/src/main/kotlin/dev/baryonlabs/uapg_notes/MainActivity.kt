package dev.baryonlabs.uapg_notes

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.math.BigInteger
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec

/**
 * The device key lives in Android Keystore (spec/mobile/README.md §8.2, §8.3):
 * a P-256 key generated with the gateway's attestation challenge, so its
 * certificate chain is the "android-key" attestation evidence. The private
 * key never leaves Keystore; Dart asks this channel to sign.
 */
class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "uapg/device_key")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "create" -> result.success(
                            create(call.argument<String>("alias")!!, call.argument<ByteArray>("challenge")!!)
                        )
                        "sign" -> result.success(
                            sign(call.argument<String>("alias")!!, call.argument<ByteArray>("data")!!)
                        )
                        "delete" -> {
                            keyStore().deleteEntry(call.argument<String>("alias")!!)
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("keystore", e.message, null)
                }
            }
    }

    private fun keyStore() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

    /** Generate a P-256 signing key with an attestation challenge; return its
     *  public point and attestation certificate chain (leaf first, DER). */
    private fun create(alias: String, challenge: ByteArray): Map<String, Any> {
        val spec = KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_SIGN)
            .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
            .setDigests(KeyProperties.DIGEST_SHA256)
            .setAttestationChallenge(challenge)
            .build()
        val gen = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore")
        gen.initialize(spec)
        val pub = gen.generateKeyPair().public as ECPublicKey
        val chain = keyStore().getCertificateChain(alias).map { it.encoded }
        return mapOf(
            "x" to fixed32(pub.w.affineX),
            "y" to fixed32(pub.w.affineY),
            "chain" to chain,
        )
    }

    /** SHA256withECDSA; the DER signature is converted to JWS r||s in Dart. */
    private fun sign(alias: String, data: ByteArray): ByteArray {
        val key = keyStore().getKey(alias, null) as PrivateKey
        return Signature.getInstance("SHA256withECDSA").run {
            initSign(key)
            update(data)
            sign()
        }
    }

    private fun fixed32(n: BigInteger): ByteArray {
        val b = n.toByteArray()
        return when {
            b.size == 32 -> b
            b.size > 32 -> b.copyOfRange(b.size - 32, b.size)
            else -> ByteArray(32 - b.size) + b
        }
    }
}
