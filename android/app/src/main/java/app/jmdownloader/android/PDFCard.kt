package app.jmdownloader.android

import android.content.ClipData
import android.content.Intent
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider

@OptIn(ExperimentalFoundationApi::class)
@Composable internal fun PDFCard(pdf: LocalPDF, thumbnails: Boolean, selecting: Boolean, selected: Boolean,
    pinned: Boolean, onClick: () -> Unit, onPin: () -> Unit, onBlacklist: () -> Unit, onShare: () -> Unit, onDetail: () -> Unit, onAuthor: () -> Unit, onDelete: () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Card(Modifier.fillMaxWidth().combinedClickable(onClick = onClick, onLongClick = { if (!selecting) menu = true })) {
        Box {
            if (thumbnails) PDFPageImage(pdf.file, 0, Modifier.fillMaxWidth().aspectRatio(2f / 3f).padding(4.dp), 300)
            else Row(Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                PDFPageImage(pdf.file, 0, Modifier.size(50.dp, 76.dp), 150)
                Column(Modifier.weight(1f).padding(start = 12.dp, end = if (selecting) 32.dp else 0.dp)) {
                    Text(pdf.title, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    Text("${pdf.pages} 页", style = MaterialTheme.typography.bodySmall)
                }
            }
            if (selecting) Surface(Modifier.align(Alignment.TopEnd).padding(4.dp), shape = RoundedCornerShape(50)) {
                Icon(if (selected) Icons.Outlined.CheckCircle else Icons.Outlined.RadioButtonUnchecked, if (selected) "已选择" else "未选择", Modifier.padding(4.dp))
            }
        }
        DropdownMenu(menu, { menu = false }) {
            DropdownMenuItem(text = { Text(if (pinned) "取消置顶" else "置顶") }, onClick = { menu = false; onPin() })
            DropdownMenuItem(text = { Text("分享") }, onClick = { menu = false; onShare() })
            DropdownMenuItem(text = { Text("详细信息") }, onClick = { menu = false; onDetail() })
            DropdownMenuItem(text = { Text("查看作者信息") }, enabled = pdf.id.isNotEmpty(), onClick = { menu = false; onAuthor() })
            DropdownMenuItem(text = { Text("拉入黑名单") }, onClick = { menu = false; onBlacklist() })
            DropdownMenuItem(text = { Text("删除源文件") }, onClick = { menu = false; onDelete() })
        }
    }
}

internal fun sharePDFs(store: AppStore, files: List<LocalPDF>) {
    if (files.isEmpty()) return
    try {
        require(files.all { it.file.isFile }) { "源 PDF 已不存在，请刷新后重试。" }
        val uris = ArrayList(files.map { FileProvider.getUriForFile(store.context, "${BuildConfig.APPLICATION_ID}.files", it.file) })
        val intent = Intent(if (uris.size == 1) Intent.ACTION_SEND else Intent.ACTION_SEND_MULTIPLE).setType("application/pdf")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        if (uris.size == 1) intent.putExtra(Intent.EXTRA_STREAM, uris.first()) else intent.putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
        intent.clipData = ClipData.newRawUri("PDF", uris.first()).apply { uris.drop(1).forEach { addItem(ClipData.Item(it)) } }
        store.context.startActivity(Intent.createChooser(intent, "分享 PDF").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    } catch (error: Exception) { store.change { it.copy(alert = "分享失败：${error.message}") } }
}
