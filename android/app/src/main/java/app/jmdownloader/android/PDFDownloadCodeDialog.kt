package app.jmdownloader.android

import android.content.Intent
import androidx.compose.foundation.clickable
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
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

@Composable
internal fun DownloadCodeShareDialog(store: AppStore, share: PDFDownloadCode.Share, onDismiss: () -> Unit) {
    val clipboard = LocalClipboardManager.current
    LaunchedEffect(share.code){
        if(share.code.length<=32000)store.editShelf{it.copy(recentCodes=(listOf(share.code)+it.recentCodes).distinct().take(10))}
    }
    var copied by remember(share.code) { mutableStateOf(false) }
    AlertDialog(onDismissRequest = onDismiss, title = { Text(tr("分享下载码")) }, text = {
        Column(Modifier.verticalScroll(rememberScrollState()),verticalArrangement = Arrangement.spacedBy(12.dp)) {
            CodeImage(store,share.code)
            Text(tr("已选")+" · "+share.count)
            Text(tr("在另一台设备开启下载码分享，然后前往下载任务 → 更多 → 粘贴下载码即可下载。"))
            Text(share.code, maxLines = 6, overflow = TextOverflow.Ellipsis, fontFamily = FontFamily.Monospace)
            TextButton(onClick = { clipboard.setText(AnnotatedString(share.code)); copied = true }) {
                Text(tr(if (copied) "已复制下载码" else "复制下载码"))
            }
            TextButton(onClick = {
                val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, share.code)
                store.context.startActivity(Intent.createChooser(send, "分享下载码").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }) { Text(tr("分享下载码")) }
        }
    }, confirmButton = { TextButton(onClick = onDismiss) { Text(tr("完成")) } })
}

@Composable
internal fun DownloadCodeImportDialog(store: AppStore, incoming:String="", onDismiss: () -> Unit) {
    val state by store.state.collectAsState()
    val clipboard = LocalClipboardManager.current
    val scope = rememberCoroutineScope()
    var input by remember { mutableStateOf(incoming) }
    var failure by remember { mutableStateOf<String?>(null) }
    var result by rememberSaveable { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var preview by remember(input){mutableStateOf<List<Comic>?>(null)}
    var selection by remember(input){mutableStateOf(emptySet<String>())}
    var recent by remember{mutableStateOf(false)}
    if (result != null) {
        AlertDialog(onDismissRequest = onDismiss, title = { Text(tr("下载码已导入")) }, text = { Text(result.orEmpty()) },
            confirmButton = { TextButton(onClick = onDismiss) { Text(tr("好")) } })
        return
    }
    AlertDialog(onDismissRequest = { if (!busy) onDismiss() }, title = { Text(tr("粘贴下载码")) }, text = {
        Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedTextField(input, { input = it; failure = null }, enabled = !busy,
                label = { Text(tr("粘贴完整下载码")) }, modifier = Modifier.fillMaxWidth(), minLines = 3, maxLines = 6)
            TextButton(onClick = { clipboard.getText()?.let { input = it.text; failure = null } }, enabled = !busy) { Text(tr("粘贴")) }
            ReadCode(store,{input=it;failure=null},{failure=it})
            if(state.shelf.recentCodes.isNotEmpty()){
                TextButton({recent=!recent}){Text(tr("最近的下载码"))}
                if(recent){
                    state.shelf.recentCodes.forEach {code->TextButton({input=code;recent=false}){Text(code,maxLines=1,overflow=TextOverflow.Ellipsis)}}
                    TextButton({store.editShelf{it.copy(recentCodes=emptyList())}}){Text(tr("清空历史"))}
                }
            }
            Text(tr("导入后自动加入下载队列，已下载和黑名单漫画会跳过。"))
            preview?.let {rows->
                TextButton({selection=if(selection.size==rows.size)emptySet()else rows.map{it.key}.toSet()}){Text(tr(if(selection.size==rows.size)"取消全选" else "全选"))}
                LazyColumn(Modifier.heightIn(max=230.dp)){ items(rows,key={it.key}){c->
                    Row(Modifier.fillMaxWidth().clickable{selection=if(c.key in selection)selection-c.key else selection+c.key},verticalAlignment=androidx.compose.ui.Alignment.CenterVertically){
                        Checkbox(c.key in selection,null);Text(c.title,Modifier.padding(start=8.dp))
                    }
                }}
            }
            failure?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        }
    }, confirmButton = {
        TextButton(enabled = state.settings.downloadCodeEnabled && input.isNotBlank() && !busy && (preview==null || selection.isNotEmpty()), onClick = {
            busy = true
            scope.launch {
                try {
                    failure=null
                    val code=input.trim()
                    if(preview==null) {
                        val rows=withContext(Dispatchers.Default){PDFDownloadCode.decode(code)}
                        if(input.trim()==code){preview=rows;selection=rows.map{it.key}.toSet()}
                    } else {
                        val keys=selection
                        result=withContext(Dispatchers.IO){store.importPDFDownloadCode(code,keys)}
                        if(code.length<=32000)store.editShelf{it.copy(recentCodes=(listOf(code)+it.recentCodes).distinct().take(10))}
                    }
                }
                catch (error: CancellationException) { throw error }
                catch (error: Exception) { failure = error.message ?: "导入失败" }
                finally { busy = false }
            }
        }) { Text(tr(if (busy) "正在导入…" else if(preview==null)"预览下载内容" else "开始下载")) }
    }, dismissButton = { TextButton(enabled = !busy, onClick = onDismiss) { Text(tr("取消")) } })
}

private suspend fun AppStore.importPDFDownloadCode(input: String, selected:Set<String>): String {
    ready.await()
    val (queue, saved, blocked, running) = PDFDownloadCode.planImport(input, { state.value }, {
        localPDFs(this).filter { it.id.isNotEmpty() }.map { it.comic().key }
    },selected) { owner ->
        api(owner).session.let { session ->
            synchronized(session) { session.token.isNotEmpty() || !session.cookies["AVS"].isNullOrEmpty() }
        }
    }
    require(state.value.settings.downloadCodeEnabled) { "请先在开发者功能中开启下载码分享。" }
    val queued = queue.entries.sumOf { (owner, rows) -> enqueueBatch(rows, owner) }
    return buildList {
        add(if (queued == 0) "没有需要新增的下载任务" else "已加入或恢复 $queued 个下载任务")
        if (saved > 0) add("${saved} 部已下载")
        if (running > 0) add("${running} 部正在下载")
        if (blocked > 0) add("${blocked} 部已被黑名单过滤")
    }.joinToString("；")
}
