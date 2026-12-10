package com.jmdownloader.jmdownloader_app

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.io.FileNotFoundException
import java.security.KeyStore
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal class SessionVault(context: Context) {
    private val file = AtomicFile(File(context.noBackupFilesDir, "jm-session-v1"))
    private val store by lazy { KeyStore.getInstance("AndroidKeyStore").apply { load(null) } }
    private val alias = "jm-session-aes-v1"

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "com.jmdownloader.app/secure_session",
            StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue()
        ).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "read" -> result.success(read())
                    "write" -> {
                        write(call.arguments as String)
                        result.success(null)
                    }
                    "clear" -> {
                        if (store.containsAlias(alias)) store.deleteEntry(alias)
                        check(!store.containsAlias(alias))
                        file.delete()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                result.error("session_storage", "无法访问本机的加密会话存储", null)
            }
        }
    }

    private fun newKey(): SecretKey {
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(KeyGenParameterSpec.Builder(alias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256).build())
        return generator.generateKey()
    }

    private fun write(value: String) {
        val plain = value.toByteArray(Charsets.UTF_8)
        require(plain.size <= 65536)
        val key = store.getKey(alias, null) as? SecretKey ?: newKey()
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key)
        val iv = cipher.iv
        require(iv.size == 12)
        val sealed = cipher.doFinal(plain)
        val out = file.startWrite()
        try {
            out.write(iv)
            out.write(sealed)
            file.finishWrite(out)
        } catch (e: Exception) {
            file.failWrite(out)
            throw e
        }
    }

    private fun read(): String? {
        val key = store.getKey(alias, null) as? SecretKey ?: return null
        val bytes = try { file.readFully() } catch (_: FileNotFoundException) { return null }
        if (bytes.size !in 28..65564) return null
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, bytes, 0, 12))
        return try {
            String(cipher.doFinal(bytes, 12, bytes.size - 12), Charsets.UTF_8)
        } catch (_: AEADBadTagException) {
            null
        }
    }
}
