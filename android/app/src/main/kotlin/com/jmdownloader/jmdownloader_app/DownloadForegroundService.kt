package com.jmdownloader.jmdownloader_app

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.content.ContextCompat
import androidx.core.app.NotificationCompat

class DownloadForegroundService : Service() {

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        ensureChannels(this)
        when (intent?.action) {
            ACTION_UPDATE_PROGRESS -> {
                val activeCount = intent.getIntExtra(EXTRA_ACTIVE_COUNT, 1)
                val downloaded = intent.getIntExtra(EXTRA_DOWNLOADED, 0)
                val total = intent.getIntExtra(EXTRA_TOTAL, 0)
                val title = intent.getStringExtra(EXTRA_TITLE).orEmpty().ifEmpty { "正在下载" }
                val phase = intent.getStringExtra(EXTRA_PHASE).orEmpty()

                val openAppIntent = packageManager.getLaunchIntentForPackage(packageName)
                val contentIntent = if (openAppIntent != null) {
                    PendingIntent.getActivity(
                        this,
                        0,
                        openAppIntent,
                        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                    )
                } else {
                    null
                }

                val contentText = when (phase) {
                    "packaging_pdf" -> if (total > 0) {
                        "正在打包 PDF $downloaded/$total · 进行中 $activeCount 项"
                    } else {
                        "正在打包 PDF · 进行中 $activeCount 项"
                    }
                    "packaging_zip" -> if (total > 0) {
                        "正在打包 ZIP $downloaded/$total · 进行中 $activeCount 项"
                    } else {
                        "正在打包 ZIP · 进行中 $activeCount 项"
                    }
                    else -> if (total > 0) {
                        "进度 $downloaded/$total · 进行中 $activeCount 项"
                    } else {
                        "准备下载 · 进行中 $activeCount 项"
                    }
                }

                val builder = NotificationCompat.Builder(this, CHANNEL_PROGRESS)
                    .setSmallIcon(android.R.drawable.stat_sys_download)
                    .setContentTitle(title)
                    .setContentText(contentText)
                    .setOngoing(true)
                    .setOnlyAlertOnce(true)
                    .setPriority(NotificationCompat.PRIORITY_LOW)
                    .setProgress(
                        if (total > 0) total else 0,
                        if (total > 0) downloaded.coerceIn(0, total) else 0,
                        total <= 0,
                    )
                if (contentIntent != null) {
                    builder.setContentIntent(contentIntent)
                }

                val notification = builder.build()
                try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        startForeground(
                            PROGRESS_NOTIFICATION_ID,
                            notification,
                            ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                        )
                    } else {
                        startForeground(PROGRESS_NOTIFICATION_ID, notification)
                    }
                } catch (_: IllegalStateException) {
                    stopSelf()
                } catch (_: SecurityException) {
                    stopSelf()
                } finally {
                    awaitingPromotion = false
                    if (stopAfterPromotion) {
                        stopAfterPromotion = false
                        stopSelf()
                    }
                }
            }
        }
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        stopSelf()
    }

    companion object {
        // MethodChannel and Service callbacks both run on the main thread.
        // A stop arriving before the first promotion must not cancel a pending
        // startForegroundService before it has called startForeground.
        private var awaitingPromotion = false
        private var stopAfterPromotion = false

        fun requestUpdate(context: Context, intent: Intent) {
            ContextCompat.startForegroundService(context, intent)
            awaitingPromotion = true
            stopAfterPromotion = false
        }

        fun requestStop(context: Context) {
            if (awaitingPromotion) {
                stopAfterPromotion = true
            } else {
                context.stopService(Intent(context, DownloadForegroundService::class.java))
            }
        }

        const val CHANNEL_PROGRESS = "jm_download_progress"
        const val CHANNEL_RESULT = "jm_download_result"
        const val PROGRESS_NOTIFICATION_ID = 1001
        const val ACTION_UPDATE_PROGRESS = "com.jmdownloader.action.UPDATE_PROGRESS"

        const val EXTRA_ACTIVE_COUNT = "activeCount"
        const val EXTRA_DOWNLOADED = "downloaded"
        const val EXTRA_TOTAL = "total"
        const val EXTRA_TITLE = "title"
        const val EXTRA_PHASE = "phase"

        fun ensureChannels(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (manager.getNotificationChannel(CHANNEL_PROGRESS) == null) {
                manager.createNotificationChannel(
                    NotificationChannel(
                        CHANNEL_PROGRESS,
                        "下载进度",
                        NotificationManager.IMPORTANCE_LOW,
                    ).apply {
                        description = "展示后台漫画下载实时进度"
                    },
                )
            }
            if (manager.getNotificationChannel(CHANNEL_RESULT) == null) {
                manager.createNotificationChannel(
                    NotificationChannel(
                        CHANNEL_RESULT,
                        "下载结果",
                        NotificationManager.IMPORTANCE_DEFAULT,
                    ).apply {
                        description = "下载完成或失败时提醒"
                    },
                )
            }
        }

        fun postFinishedNotification(
            context: Context,
            title: String,
            status: String,
            error: String,
        ) {
            ensureChannels(context)
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val statusTitle = when (status) {
                "completed" -> "下载完成：$title"
                "failed" -> "下载失败：$title"
                else -> return
            }
            val body = if (status == "failed" && error.isNotEmpty()) {
                error
            } else {
                "点击返回应用查看"
            }
            val icon = if (status == "completed") {
                android.R.drawable.stat_sys_download_done
            } else {
                android.R.drawable.stat_notify_error
            }
            val openAppIntent = context.packageManager.getLaunchIntentForPackage(context.packageName)
            val contentIntent = if (openAppIntent != null) {
                PendingIntent.getActivity(
                    context,
                    1,
                    openAppIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
            } else {
                null
            }
            val builder = NotificationCompat.Builder(context, CHANNEL_RESULT)
                .setSmallIcon(icon)
                .setContentTitle(statusTitle)
                .setContentText(body)
                .setAutoCancel(true)
            if (contentIntent != null) {
                builder.setContentIntent(contentIntent)
            }
            val notification = builder.build()
            val id = (System.currentTimeMillis() and 0x7FFFFFFF).toInt().coerceAtLeast(2000)
            manager.notify(id, notification)
        }
    }
}
