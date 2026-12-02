package app.jmdownloader.android

import android.text.format.Formatter
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.*
import coil.imageLoader
import kotlin.math.roundToInt

@OptIn(ExperimentalMaterial3Api::class, coil.annotation.ExperimentalCoilApi::class)
@Composable fun SettingsScreen(store: AppStore,s: AppState,onBack: ()->Unit){
    var destination by rememberSaveable{mutableStateOf("")};var user by rememberSaveable{mutableStateOf("")};var password by remember{mutableStateOf("")};var busy by remember{mutableStateOf(false)};var p by remember(s.settings){mutableStateOf(s.settings)};var error by remember{mutableStateOf<String?>(null)}
    val scope = rememberCoroutineScope()
    var coverCleared by remember(destination) { mutableStateOf(false) }
    var onlineCleared by remember(destination) { mutableStateOf(false) }
    var clearing by remember { mutableStateOf(false) }
    var brightness by remember { mutableFloatStateOf(s.settings.brightness.toFloat()) }
    var blacklistExpanded by rememberSaveable { mutableStateOf(false) }
    val blocked = remember(s.library, s.pdfBlacklist, s.owner, s.jobs) { s.blacklistEntries() }
    var entries by remember { mutableStateOf<List<ComicSearchCache.Entry>?>(null) }
    var selectedCache by remember { mutableStateOf<ComicSearchCache.Entry?>(null) }
    val cacheChanges by store.searchCache.changes.collectAsState()
    LaunchedEffect(destination, cacheChanges) {
        if (destination == "缓存与文件") entries = withContext(Dispatchers.IO) { store.searchCache.entries() }
    }
    fun save(value: Settings){try{store.settings(value)}catch(e:Exception){error=e.message}}
    androidx.activity.compose.BackHandler {if(destination.isEmpty())onBack()else destination=""}
    Scaffold(topBar={TopAppBar(title={Text(destination.ifEmpty{"设置"})},navigationIcon={IconButton(onClick={if(destination.isEmpty())onBack()else destination=""}){Icon(Icons.AutoMirrored.Outlined.ArrowBack,"返回")}})}){padding->LazyColumn(Modifier.testTag("settingsList").padding(padding).fillMaxSize(),contentPadding=PaddingValues(20.dp),verticalArrangement=Arrangement.spacedBy(12.dp)){
        when(destination){
            ""->{
                item{Text("切换平台",style=MaterialTheme.typography.titleMedium);SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()){Platform.entries.forEachIndexed{i,platform->SegmentedButton(selected=s.settings.platform==platform,onClick={save(s.settings.copy(platform=platform))},shape=SegmentedButtonDefaults.itemShape(i,Platform.entries.size)){Text(platform.label)}}}}
                item{HorizontalDivider();Text(s.library?.let{"${it.platform.label} · ${it.username}"}?:"尚未登录",Modifier.padding(top=12.dp));if(s.owner.isNotEmpty())TextButton(onClick={store.logout()}){Text("退出登录")}}
                item{OutlinedTextField(user,{user=it},label={Text(if(s.settings.platform==Platform.JM)"用户名"else"邮箱")},singleLine=true,modifier=Modifier.fillMaxWidth())}
                item{OutlinedTextField(password,{password=it},label={Text("密码")},visualTransformation=PasswordVisualTransformation(),singleLine=true,modifier=Modifier.fillMaxWidth())}
                item{Button(onClick={busy=true;store.login(user,password){success->busy=false;if(success)password=""}},enabled=!busy,modifier=Modifier.fillMaxWidth()){Text(if(busy)"正在登录…"else"登录")}}
                item{SettingSwitch("记住登录会话",s.settings.remember){save(s.settings.copy(remember=it))}}
                item{HorizontalDivider()}
                items(listOf("API 与代理","下载设置","黑名单","主题设置","缓存与文件")){label->FilledTonalButton(onClick={destination=label},modifier=Modifier.fillMaxWidth()){Text(label)}}
                item{Spacer(Modifier.height(12.dp));HorizontalDivider();Spacer(Modifier.height(12.dp));OutlinedButton(onClick={destination="开发者功能"},modifier=Modifier.fillMaxWidth()){Text("开发者功能")}}
                item{TextButton(onClick={destination="关于"},modifier=Modifier.fillMaxWidth()){Text("关于 · ${BuildConfig.VERSION_NAME}")}}
            }
            "API 与代理"->{
                item{Text("仅填写 HTTPS 主机名，多条 API 或图片线路使用英文逗号分隔。线路超时或失败会自动切换。")}
                item{OutlinedTextField(p.jmHosts,{p=p.copy(jmHosts=it)},label={Text("JM API 主机")},modifier=Modifier.fillMaxWidth())}
                item{OutlinedTextField(p.imageHost,{p=p.copy(imageHost=it)},label={Text("JM 图片主机")},modifier=Modifier.fillMaxWidth())}
                item{OutlinedTextField(p.picaHost,{p=p.copy(picaHost=it)},label={Text("PicACG API 主机")},modifier=Modifier.fillMaxWidth())}
                item{OutlinedTextField(p.proxyHost,{p=p.copy(proxyHost=it)},label={Text("HTTP CONNECT 代理主机（可选）")},modifier=Modifier.fillMaxWidth())}
                item{OutlinedTextField(p.proxyPort.toString(),{p=p.copy(proxyPort=it.toIntOrNull()?:0)},label={Text("代理端口")},modifier=Modifier.fillMaxWidth())}
                item{Button(onClick={save(p)}){Text("保存")}}
            }
            "下载设置"->{item{Text("图片并发：${s.settings.concurrency}");Slider(value=s.settings.concurrency.toFloat(),onValueChange={save(s.settings.copy(concurrency=it.toInt().coerceIn(1,12)))},valueRange=1f..12f,steps=10)};item{SettingSwitch("自动下载收藏",s.settings.autoDownload){save(s.settings.copy(autoDownload=it))}};item{Text("已排除的漫画不会随全部开始或自动下载启动。点击单独下载时需要确认。\nPDF 保存位置：${store.pdfRoot.path}")}}
            "黑名单" -> {
                item { OutlinedTextField(p.tagBlacklist, { p = p.copy(tagBlacklist = it) },
                    label = { Text("标签黑名单（逗号或换行分隔）") }, modifier = Modifier.fillMaxWidth()) }
                item { OutlinedTextField(p.titleBlacklist, { p = p.copy(titleBlacklist = it) },
                    label = { Text("漫画名黑名单（支持模糊屏蔽）") }, modifier = Modifier.fillMaxWidth()) }
                item { Button(onClick = { save(p) }) { Text("保存") } }
                item {
                    HorizontalDivider()
                    TextButton(onClick = { blacklistExpanded = !blacklistExpanded }, modifier = Modifier.fillMaxWidth()) {
                        Icon(Icons.Outlined.Block, null)
                        Text("漫画黑名单", Modifier.weight(1f).padding(horizontal = 12.dp))
                        Text(blocked.size.toString())
                        Icon(if (blacklistExpanded) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,
                            if (blacklistExpanded) "收起" else "展开")
                    }
                }
                if (blacklistExpanded) {
                    if (blocked.isEmpty()) item { Text("暂无漫画", color = MaterialTheme.colorScheme.onSurfaceVariant) }
                    items(blocked, key = { it.key }) { comic ->
                        Card { Row(Modifier.fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                            if (comic.cover.isNotBlank()) ComicCover(comic, Modifier.size(44.dp, 66.dp))
                            else Icon(Icons.Outlined.MenuBook, null, Modifier.size(44.dp))
                            Column(Modifier.weight(1f).padding(horizontal = 12.dp)) {
                                Text(comic.title, maxLines = 2)
                                Text(if (comic.id.startsWith("file:")) "本地 PDF" else "${comic.platform.label} ${comic.id}",
                                    style = MaterialTheme.typography.bodySmall)
                            }
                            TextButton(onClick = { store.restore(comic) }) { Text("移出黑名单") }
                        } }
                    }
                }
            }
            "主题设置"->{items(listOf("跟随系统","浅色","深色")){mode->Row(verticalAlignment=Alignment.CenterVertically){RadioButton(s.settings.appearance==mode,{save(s.settings.copy(appearance=mode))});Text(mode)}}}
            "缓存与文件" -> {
                item { Text("PDF 文件根目录：${store.pdfRoot.path}\n\n在 PDF 预览的更多菜单中导入文件。") }
                item { Button(enabled = !clearing, onClick = {
                    clearing = true
                    scope.launch {
                        try {
                            store.context.imageLoader.memoryCache?.clear()
                            withContext(Dispatchers.IO) { store.context.imageLoader.diskCache?.clear() }
                            coverCleared = true
                        } catch (e: CancellationException) { throw e }
                        catch (e: Exception) { error = e.message ?: "清理失败" }
                        finally { clearing = false }
                    }
                }) { Text(if (coverCleared) "已完成清理！" else "清理封面缓存") } }
                item { Button(enabled = !clearing, onClick = {
                    clearing = true
                    scope.launch {
                        try { store.online.clear(); onlineCleared = true }
                        catch (e: CancellationException) { throw e }
                        catch (e: Exception) { error = e.message ?: "清理失败" }
                        finally { clearing = false }
                    }
                }) { Text(if (onlineCleared) "已完成清理！" else "清理在线预览缓存") } }
                item { HorizontalDivider(); Text("漫画搜索缓存", Modifier.padding(top = 12.dp), style = MaterialTheme.typography.titleMedium) }
                if (entries?.isEmpty() == true) item { Text("暂无缓存", color = MaterialTheme.colorScheme.onSurfaceVariant) }
                items(entries.orEmpty(), key = { it.id }) { entry ->
                    TextButton(onClick = { selectedCache = entry }, modifier = Modifier.fillMaxWidth()) {
                        Text(entry.label, Modifier.weight(1f), maxLines = 2)
                        Text(Formatter.formatShortFileSize(store.context, entry.bytes))
                        Icon(Icons.Outlined.DeleteOutline, "删除此缓存", Modifier.padding(start = 8.dp))
                    }
                }
            }
            "开发者功能" -> {
                item { SettingSwitch("下载码分享", s.settings.downloadCodeEnabled) { save(s.settings.copy(downloadCodeEnabled = it)) } }
                item { SettingSwitch("在线预览", s.settings.onlinePreview) { save(s.settings.copy(onlinePreview = it)) } }
                item {
                    Text("漫画亮度")
                    Slider(value = brightness, onValueChange = { brightness = it },
                        onValueChangeFinished = { save(s.settings.copy(brightness = brightness.roundToInt().coerceIn(1, 3))) },
                        valueRange = 1f..3f, steps = 1)
                    Text(when(brightness.roundToInt()) { 1 -> "1 档 · 50% 亮度"; 2 -> "2 档 · 70% 亮度"; else -> "3 档 · 原图" })
                    Text("仅在深色模式下生效", color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            "关于"->{item{Text("JM-Downloader ALL Version",style=MaterialTheme.typography.titleLarge);Text("Android ${BuildConfig.VERSION_NAME} (Build ${BuildConfig.BUILD_LABEL})\n最低 Android 7.0 · 原生 Material 3\n\n源码：github.com/Parssce-lgtm/JM-Downloader-ALL-Version\n\n仅下载你有权访问和保存的内容。",Modifier.padding(top=16.dp))}}
        }
    }}
    selectedCache?.let { entry ->
        AlertDialog(onDismissRequest = { selectedCache = null }, title = { Text("删除此缓存？") },
            text = { Text(entry.label) },
            confirmButton = { TextButton(onClick = {
                selectedCache = null
                scope.launch {
                    try { withContext(Dispatchers.IO) { store.searchCache.remove(entry.id) } }
                    catch (e: java.io.IOException) { error = e.message ?: "清理失败" }
                }
            }) { Text("删除") } },
            dismissButton = { TextButton(onClick = { selectedCache = null }) { Text("取消") } })
    }
    val message=error?:s.alert
    if(message!=null)AlertDialog(onDismissRequest={error=null;store.change{it.copy(alert=null)}},text={Text(message)},confirmButton={TextButton(onClick={error=null;store.change{it.copy(alert=null)}}){Text("确认")}})
}
@Composable fun SettingSwitch(label: String,value: Boolean,onChange: (Boolean)->Unit){Row(Modifier.fillMaxWidth(),verticalAlignment=Alignment.CenterVertically){Text(label,Modifier.weight(1f));Switch(value,onChange)}}
