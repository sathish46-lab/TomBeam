package com.mirroring.android.domain

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import com.mirroring.android.AppVariant
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.MessageDigest
import java.security.spec.ECGenParameterSpec
import java.util.Date
import javax.net.ssl.KeyManager
import javax.net.ssl.KeyManagerFactory
import javax.security.auth.x500.X500Principal

private val ALIAS = AppVariant.keystoreAlias
private const val STORE = "AndroidKeyStore"

internal fun sha256Hex(data: ByteArray): String =
    MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) }

/** Android Keystore creates and keeps both the private key and its self-signed certificate. */
object CertificateStore {
    private fun keyStore(): KeyStore {
        val store = KeyStore.getInstance(STORE).apply { load(null) }
        if (!store.containsAlias(ALIAS)) {
            val spec = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN)
                .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
                // DIGEST_NONE is needed for TLS client authentication.
                .setDigests(
                    KeyProperties.DIGEST_NONE, KeyProperties.DIGEST_SHA256,
                    KeyProperties.DIGEST_SHA384, KeyProperties.DIGEST_SHA512,
                )
                .setCertificateSubject(X500Principal("CN=Mirroring Device"))
                .setCertificateNotBefore(Date(System.currentTimeMillis() - 86_400_000L))
                .setCertificateNotAfter(Date(System.currentTimeMillis() + 3650L * 86_400_000L))
                .build()
            KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, STORE)
                .apply { initialize(spec) }
                .generateKeyPair()
        }
        return store
    }

    fun certificateDer(context: Context): ByteArray? = keyStore().getCertificate(ALIAS)?.encoded

    fun deviceFingerprintHex(context: Context): String =
        sha256Hex(checkNotNull(certificateDer(context)) { "no device certificate" })

    /** Returns the stable device id, creating the key on first use. */
    fun ensureKeyPair(context: Context): String = deviceFingerprintHex(context).take(32)

    fun keyManagers(): Array<KeyManager> {
        val kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm())
        kmf.init(keyStore(), null)
        val managers = kmf.keyManagers
        val aliases = mutableListOf<String>()
        val enumAliases = keyStore().aliases()
        while (enumAliases.hasMoreElements()) {
            aliases.add(enumAliases.nextElement())
        }
        android.util.Log.i("CertificateStore", "keyManagers: count=${managers.size}, storeAliases=$aliases")
        return managers
    }
}
