package com.jmdownloader.jmdownloader_app

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.concurrent.thread

class AppUpdateInstaller(private val activity: Activity) {
    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "com.jmdownloader.app/update").setMethodCallHandler { call, result ->
            when (call.method) {
                "install" -> install(call.arguments as? String, result)
                "settings" -> {
                    try {
                        activity.startActivity(
                            Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${activity.packageName}")),
                        )
                        result.success(null)
                    } catch (_: Exception) {
                        result.error("settings", "请在系统设置中允许 JMDownloader 安装应用。", null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun install(version: String?, result: MethodChannel.Result) {
        // Only the app's own private update cache may reach the installer.
        val apk = File(activity.cacheDir, "jm-update.apk")
        thread(name = "apk-validation") {
            val error = try {
                validate(apk, version)
            } catch (_: Exception) {
                "无法验证安装包，请重新下载。"
            }
            activity.runOnUiThread {
                when {
                    error != null -> result.error("invalid", error, null)
                    activity.isFinishing || activity.isDestroyed ->
                        result.error("inactive", "请返回应用后重试。", null)
                    else -> launch(apk, result)
                }
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun validate(apk: File, version: String?): String? {
        val pm = activity.packageManager
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            PackageManager.GET_SIGNATURES
        }
        val installed = pm.getPackageInfo(activity.packageName, flags)
        val update = pm.getPackageArchiveInfo(apk.absolutePath, flags)
            ?: return "安装包无法解析，请重新下载。"
        if (update.packageName != activity.packageName) return "安装包的应用包名不匹配。"
        if (version.isNullOrBlank() || version != update.versionName ||
            versionCode(update) <= versionCode(installed)
        ) return "安装包版本不匹配或版本号未递增，已阻止安装。"
        val expected = signers(installed)
        if (expected.isEmpty() || expected != signers(update)) return "应用签名不匹配，已阻止安装。"
        return null
    }

    @Suppress("DEPRECATION")
    private fun versionCode(info: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.longVersionCode else info.versionCode.toLong()

    @Suppress("DEPRECATION")
    private fun signers(info: PackageInfo): Set<Signature> =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.signingInfo?.apkContentsSigners?.toSet().orEmpty()
        } else {
            info.signatures?.toSet().orEmpty()
        }

    private fun launch(apk: File, result: MethodChannel.Result) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                !activity.packageManager.canRequestPackageInstalls()
            ) {
                result.success("permission")
                return
            }
            val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.jmdownloader.fileprovider", apk)
            activity.startActivity(
                Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(uri, "application/vnd.android.package-archive")
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                },
            )
            result.success("opened")
        } catch (_: Exception) {
            result.error("installer", "无法打开系统安装器，请检查安装权限后重试。", null)
        }
    }
}
