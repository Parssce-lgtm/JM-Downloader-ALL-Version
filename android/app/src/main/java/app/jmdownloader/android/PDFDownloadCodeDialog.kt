package app.jmdownloader.android

import android.content.Intent
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

@Composable
internal fun DownloadCodeShareDialog(store: AppStore, share: PDFDownloadCode.Share, onDismiss: () -> Unit) {
    val clipboard = LocalClipboardManager.current
    var copied by remember(share.code) { mutableStateOf(false) }
    AlertDialog(onDismissRequest = onDismiss, title = { Text("分享下载码") }, text = {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("${share.count} 部漫画")
            Text("在另一台设备开启下载码分享，然后前往下载任务 → 更多 → 粘贴下载码即可下载。")
            Text(share.code, maxLines = 6, overflow = TextOverflow.Ellipsis, fontFamily = FontFamily.Monospace)
            TextButton(onClick = { clipboard.setText(AnnotatedString(share.code)); copied = true }) {
                Text(if (copied) "已复制下载码" else "复制下载码")
            }
            TextButton(onClick = {
                val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, share.code)
                store.context.startActivity(Intent.createChooser(send, "分享下载码").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }) { Text("分享下载码") }
        }
    }, confirmButton = { TextButton(onClick = onDismiss) { Text("完成") } })
}

@Composable
internal fun DownloadCodeImportDialog(store: AppStore, onDismiss: () -> Unit) {
    val state by store.state.collectAsState()
    val clipboard = LocalClipboardManager.current
    val scope = rememberCoroutineScope()
    var input by remember { mutableStateOf("") }
    var failure by remember { mutableStateOf<String?>(null) }
    var result by rememberSaveable { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    if (result != null) {
        AlertDialog(onDismissRequest = onDismiss, title = { Text("下载码已导入") }, text = { Text(result.orEmpty()) },
            confirmButton = { TextButton(onClick = onDismiss) { Text("好") } })
        return
    }
    AlertDialog(onDismissRequest = { if (!busy) onDismiss() }, title = { Text("粘贴下载码") }, text = {
        Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedTextField(input, { input = it; failure = null }, enabled = !busy,
                label = { Text("粘贴完整下载码") }, modifier = Modifier.fillMaxWidth(), minLines = 3, maxLines = 6)
            TextButton(onClick = { clipboard.getText()?.let { input = it.text; failure = null } }, enabled = !busy) { Text("粘贴") }
            Text("导入后自动加入下载队列，已下载和黑名单漫画会跳过。")
            failure?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        }
    }, confirmButton = {
        TextButton(enabled = state.settings.downloadCodeEnabled && input.isNotBlank() && !busy, onClick = {
            busy = true
            scope.launch {
                try { result = withContext(Dispatchers.IO) { store.importPDFDownloadCode(input) } }
                catch (error: CancellationException) { throw error }
                catch (error: Exception) { failure = error.message ?: "导入失败" }
                finally { busy = false }
            }
        }) { Text(if (busy) "正在导入…" else "开始下载") }
    }, dismissButton = { TextButton(enabled = !busy, onClick = onDismiss) { Text("取消") } })
}

private suspend fun AppStore.importPDFDownloadCode(input: String): String {
    ready.await()
    require(state.value.settings.downloadCodeEnabled) { "请先在开发者功能中开启下载码分享。" }
    val comics = PDFDownloadCode.decode(input)
    val downloaded = localPDFs(this).filter { it.id.isNotEmpty() }.mapTo(mutableSetOf()) { it.comic().key }
    val snapshot = state.value
    val completed = snapshot.jobs.filter { it.phase == Phase.COMPLETED && File(it.output).isFile }
    downloaded += completed.map { it.comic.key }
    val owners = comics.filterNot { it.key in downloaded }.map { it.platform }.distinct().associateWith { platform ->
        val accounts = snapshot.libraries.filterValues { it.platform == platform }.keys
        (listOf(snapshot.owner) + accounts.sorted()).distinct().firstOrNull { candidate ->
            candidate in accounts && api(candidate).session.let { session ->
                synchronized(session) { session.token.isNotEmpty() || !session.cookies["AVS"].isNullOrEmpty() }
            }
        }
    }
    val blockedByOwner = owners.values.filterNotNull().associateWith { snapshot.blacklistedKeys(it) }
    val knownByOwner = owners.values.filterNotNull().associateWith { owner ->
        val library = snapshot.libraries.getValue(owner)
        (library.recommendations + library.favorites).associateBy { it.key }
    }
    val jobs = snapshot.jobs.associateBy { it.owner to it.comic.key }
    val missing = sortedSetOf<String>()
    val queue = mutableListOf<Pair<String, Comic>>()
    var saved = 0
    var blocked = 0
    var running = 0

    for (comic in comics) {
        if (comic.key in downloaded) { saved++; continue }
        val owner = owners[comic.platform]
        if (owner == null) { missing += comic.platform.label; continue }
        val knownComic = knownByOwner.getValue(owner)[comic.key] ?: comic
        if (comic.key in blockedByOwner.getValue(owner) || TextMatch.blocked(knownComic, snapshot.settings)) { blocked++; continue }
        val old = jobs[owner to comic.key]
        if (old?.phase in setOf(Phase.PREPARING, Phase.DOWNLOADING, Phase.EXPORTING, Phase.QUEUED)) { running++; continue }
        queue += owner to knownComic
    }
    require(missing.isEmpty()) { "请先登录 " + missing.joinToString("、") + "，再导入下载码。" }
    require(state.value.settings.downloadCodeEnabled) { "请先在开发者功能中开启下载码分享。" }
    val queued = queue.groupBy({ it.first }, { it.second }).entries.sumOf { (owner, rows) -> enqueueBatch(rows, owner) }
    return buildList {
        add(if (queued == 0) "没有需要新增的下载任务" else "已加入或恢复 $queued 个下载任务")
        if (saved > 0) add("${saved} 部已下载")
        if (running > 0) add("${running} 部正在下载")
        if (blocked > 0) add("${blocked} 部已被黑名单过滤")
    }.joinToString("；")
}
