package app.jmdownloader.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.drawable.BitmapDrawable
import android.os.Build
import androidx.core.app.NotificationCompat
import coil.imageLoader
import coil.request.ImageRequest
import coil.request.SuccessResult
import coil.size.Precision
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/** Called on the service's main thread so a late cover cannot replace a newer notification. */
internal class DownloadNotifications(private val context: Context, private val scope: CoroutineScope) {
    private val manager = context.getSystemService(NotificationManager::class.java)
    private val openApp = PendingIntent.getActivity(context, 0, Intent(context, MainActivity::class.java)
        .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    private var current = DownloadNotice()
    private var cover: Bitmap? = null
    private var coverJob: Job? = null

    init {
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(NotificationChannel(CHANNEL, "漫画下载", NotificationManager.IMPORTANCE_LOW))
        }
    }

    fun initial(): Notification = build()

    fun update(notice: DownloadNotice) {
        if (current == notice) return
        val coverChanged = notice.cover != current.cover
        current = notice
        if (coverChanged) {
            coverJob?.cancel()
            cover = null
            if (notice.cover.isNotEmpty()) coverJob = scope.launch {
                val request = ImageRequest.Builder(context).data(notice.cover)
                    .size(96, 128).precision(Precision.EXACT).allowHardware(false).build()
                val result = context.imageLoader.execute(request) as? SuccessResult ?: return@launch
                if (current.cover == notice.cover) {
                    cover = (result.drawable as? BitmapDrawable)?.bitmap ?: return@launch
                    manager.notify(ID, build())
                }
            }
        }
        manager.notify(ID, build())
    }

    fun clear() {
        coverJob?.cancel()
        cover = null
        current = DownloadNotice()
    }

    private fun build(): Notification {
        val finished = current.phase == Phase.COMPLETED
        val icon = when (current.phase) {
            Phase.EXPORTING -> R.drawable.ic_download_export
            Phase.COMPLETED -> R.drawable.ic_download_complete
            else -> R.drawable.ic_download_active
        }
        val detail = when {
            finished -> "本批 ${current.total} 部漫画已全部保存为 PDF"
            current.total == 0 -> "正在读取下载队列"
            else -> "${current.phase.label} · 共 ${current.total} 部 · ${current.percent}%"
        }
        return NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(icon).setLargeIcon(cover)
            .setContentTitle(current.title).setContentText(detail)
            .setStyle(NotificationCompat.BigTextStyle().setBigContentTitle(current.title).bigText(detail))
            .setContentIntent(openApp).setShowWhen(false).setOnlyAlertOnce(true).setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_LOW).setOngoing(true)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .apply { if (!finished) setProgress(100, current.percent, current.total == 0) }
            .build()
    }

    companion object {
        const val ID = 180
        private const val CHANNEL = "downloads"
    }
}
