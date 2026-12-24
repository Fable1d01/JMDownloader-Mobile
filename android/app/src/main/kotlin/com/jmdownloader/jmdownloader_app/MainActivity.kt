package com.jmdownloader.jmdownloader_app

import android.Manifest
import android.app.DownloadManager
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.DocumentsContract
import android.webkit.MimeTypeMap
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        WindowCompat.setDecorFitsSystemWindows(window, false)
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        SessionVault(applicationContext).register(flutterEngine.dartExecutor.binaryMessenger)
        AppUpdateInstaller(this).register(flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL_NAME,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "requestNotificationPermission" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        val granted = ContextCompat.checkSelfPermission(
                            this,
                            Manifest.permission.POST_NOTIFICATIONS,
                        ) == PackageManager.PERMISSION_GRANTED
                        if (!granted) {
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                                REQ_POST_NOTIFICATIONS,
                            )
                        }
                    }
                    result.success(true)
                }
                "updateProgress" -> {
                    val activeCount = call.argument<Int>("activeCount") ?: 1
                    val downloaded = call.argument<Int>("downloaded") ?: 0
                    val total = call.argument<Int>("total") ?: 0
                    val title = call.argument<String>("title") ?: ""
                    val phase = call.argument<String>("phase") ?: ""
                    val intent = Intent(this, DownloadForegroundService::class.java).apply {
                        action = DownloadForegroundService.ACTION_UPDATE_PROGRESS
                        putExtra(DownloadForegroundService.EXTRA_ACTIVE_COUNT, activeCount)
                        putExtra(DownloadForegroundService.EXTRA_DOWNLOADED, downloaded)
                        putExtra(DownloadForegroundService.EXTRA_TOTAL, total)
                        putExtra(DownloadForegroundService.EXTRA_TITLE, title)
                        putExtra(DownloadForegroundService.EXTRA_PHASE, phase)
                    }
                    try {
                        DownloadForegroundService.requestUpdate(this, intent)
                        result.success(null)
                    } catch (e: IllegalStateException) {
                        // Includes Android 12's ForegroundServiceStartNotAllowedException.
                        result.error("foreground_start_restricted", e.message, null)
                    } catch (e: SecurityException) {
                        result.error("foreground_permission_denied", e.message, null)
                    }
                }
                "notifyTaskFinished" -> {
                    val title = call.argument<String>("title") ?: ""
                    val status = call.argument<String>("status") ?: ""
                    val error = call.argument<String>("error") ?: ""
                    DownloadForegroundService.postFinishedNotification(
                        this,
                        title = title,
                        status = status,
                        error = error,
                    )
                    result.success(null)
                }
                "stopForeground" -> {
                    DownloadForegroundService.requestStop(this)
                    result.success(null)
                }
                "scanFile" -> {
                    val path = call.argument<String>("path")
                    if (!path.isNullOrEmpty()) {
                        MediaScannerConnection.scanFile(
                            applicationContext,
                            arrayOf(path),
                            null,
                            null,
                        )
                    }
                    result.success(null)
                }
                "openFile" -> {
                    val path = call.argument<String>("path") ?: ""
                    val mimeType = call.argument<String>("mimeType")
                    result.success(openLocalFile(path, mimeType))
                }
                "openDirectory" -> {
                    val path = call.argument<String>("path") ?: ""
                    result.success(openLocalDirectory(path))
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun openLocalFile(path: String, explicitMimeType: String?): Boolean {
        val file = File(path)
        if (!file.exists() || !file.isFile) {
            return false
        }
        val uri = try {
            FileProvider.getUriForFile(
                this,
                "${applicationContext.packageName}.jmdownloader.fileprovider",
                file,
            )
        } catch (_: IllegalArgumentException) {
            return false
        }

        val mime = explicitMimeType?.takeIf { it.isNotBlank() }
            ?: inferMimeType(file.extension)
        val viewIntent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mime)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return try {
            startActivity(Intent.createChooser(viewIntent, "选择打开方式").apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            })
            true
        } catch (_: ActivityNotFoundException) {
            false
        }
    }

    private fun openLocalDirectory(path: String): Boolean {
        val dir = File(path)
        if (!dir.exists() || !dir.isDirectory) {
            return false
        }

        // 1. 尝试通过 DocumentsUI 直接定位外部存储子目录（如 /storage/emulated/0/...）
        val primaryPrefix = "/storage/emulated/0/"
        val absPath = dir.absolutePath
        if (absPath.startsWith(primaryPrefix)) {
            val relPath = absPath.removePrefix(primaryPrefix)
            val docUri = DocumentsContract.buildDocumentUri(
                "com.android.externalstorage.documents",
                "primary:$relPath",
            )
            val docIntent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(docUri, DocumentsContract.Document.MIME_TYPE_DIR)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            if (tryStartActivity(docIntent)) {
                return true
            }
        }

        // 2. 尝试通过 FileProvider + resource/folder 打开（部分国产文件管理器支持）
        val providerUri: Uri? = try {
            FileProvider.getUriForFile(
                this,
                "${applicationContext.packageName}.jmdownloader.fileprovider",
                dir,
            )
        } catch (_: IllegalArgumentException) {
            null
        }
        if (providerUri != null) {
            val folderIntent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(providerUri, "resource/folder")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            if (tryStartActivity(folderIntent)) {
                return true
            }
        }

        // 3. 回退到系统「下载」管理器
        return tryStartActivity(
            Intent(DownloadManager.ACTION_VIEW_DOWNLOADS).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            },
        )
    }

    private fun tryStartActivity(intent: Intent): Boolean {
        return try {
            startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun inferMimeType(extension: String): String {
        val ext = extension.lowercase()
        return when (ext) {
            "pdf" -> "application/pdf"
            "zip" -> "application/zip"
            "png" -> "image/png"
            "jpg", "jpeg" -> "image/jpeg"
            "webp" -> "image/webp"
            "gif" -> "image/gif"
            else -> MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "*/*"
        }
    }

    companion object {
        private const val CHANNEL_NAME = "com.jmdownloader.app/android_platform"
        private const val REQ_POST_NOTIFICATIONS = 100
    }
}
