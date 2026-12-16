package app.jmdownloader.android

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.*
import java.io.ByteArrayOutputStream

@Composable
internal fun LibraryTransferControls(store: AppStore) {
    val scope = rememberCoroutineScope()
    val current by store.state.collectAsState()
    var message by remember { mutableStateOf("") }
    var restore by remember {mutableStateOf(true)}
    var pending by remember { mutableStateOf<String?>(null) }
    val resolver = store.context.contentResolver
    val export = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { uri ->
        if (uri != null) scope.launch {
            try {
                withContext(Dispatchers.IO) {
                    val data = LibraryTransfer.encode(store.state.value).toByteArray()
                    requireNotNull(resolver.openOutputStream(uri, "wt")).use { it.write(data) }
                }
                message = "已导出备份"
            } catch (e: Exception) { message = e.message ?: "导出失败" }
        }
    }
    val open = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) scope.launch {
            try {
                pending = withContext(Dispatchers.IO) {
                    requireNotNull(resolver.openInputStream(uri)).use { input ->
                        val bytes = ByteArrayOutputStream()
                        val buffer = ByteArray(8192)
                        while (true) {
                            val size = input.read(buffer)
                            if (size < 0) break
                            require(bytes.size() + size <= LibraryTransfer.limit) { "备份文件过大" }
                            bytes.write(buffer, 0, size)
                        }
                        bytes.toByteArray().decodeToString(throwOnInvalidSequence = true)
                    }
                }
            } catch (e: Exception) { message = e.message ?: "导入失败" }
        }
    }
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(tr("与 iOS 交换书库数据"), style = MaterialTheme.typography.titleMedium)
        Text(tr("包含当前平台的收藏作者、黑名单及本地合集、置顶、阅读记录和书签。不含账号密码、登录凭据和 PDF 文件。"))
        SettingSwitch("打开 PDF 时恢复阅读页码", current.transfer.rememberPage) { enabled ->
            store.change { it.copy(transfer = it.transfer.copy(rememberPage = enabled)) }
            store.persist()
        }
        Button(onClick = { export.launch("JM-Library.json") }) { Text(tr("导出备份")) }
        OutlinedButton(onClick = { open.launch(arrayOf("application/json", "text/plain")) }) { Text(tr("导入备份")) }
        if (message.isNotEmpty()) Text(tr(message))
        HorizontalDivider()
        FolderPicker(store,true)
    }
    pending?.let { text ->
        AlertDialog(onDismissRequest = { pending = null }, title = { Text(tr("合并到当前书库？")) },
            text = { SettingSwitch("同时恢复偏好设置",restore){restore=it} },
            confirmButton = { TextButton(onClick = {
                pending = null
                scope.launch {
                    try {
                        withContext(Dispatchers.IO) {
                            store.change { LibraryTransfer.merge(it, text,restore) }
                            store.flush()
                        }
                        message = "合并完成"
                    } catch (e: Exception) { message = e.message ?: "备份文件无效" }
                }
            }) { Text(tr("合并")) } },
            dismissButton = { TextButton(onClick = { pending = null }) { Text(tr("取消")) } })
    }
}
