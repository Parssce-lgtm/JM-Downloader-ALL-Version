package app.jmdownloader.android

import android.text.format.Formatter
import androidx.compose.foundation.clickable
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.style.TextOverflow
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
    var files by remember {mutableStateOf<List<LocalPDF>>(emptyList())}
    val storage="缓存与下载目录"
    LaunchedEffect(destination,cacheChanges,s.jobs.count{it.phase==Phase.COMPLETED}) {
        if(destination in listOf(storage,"漫画搜索缓存","漫画下载占用")) {
            entries=withContext(Dispatchers.IO){store.searchCache.entries().sortedByDescending{it.bytes}}
            files=withContext(Dispatchers.IO){localPDFs(store).sortedByDescending{it.bytes}}
        }
    }
    fun back(){destination=when(destination){"第三方许可"->"关于";"漫画搜索缓存","漫画下载占用"->storage;""->{onBack();""};else->""}}
    LaunchedEffect(s.settings.platform){user="";password=""}
    fun save(value: Settings){try{store.settings(value)}catch(e:Exception){error=e.message}}
    androidx.activity.compose.BackHandler {back()}
    Scaffold(topBar={TopAppBar(title={Text(tr(destination.ifEmpty{"设置"}))},navigationIcon={IconButton(onClick={back()}){Icon(Icons.AutoMirrored.Outlined.ArrowBack,tr("返回"))}})}){padding->LazyColumn(Modifier.testTag("settingsList").padding(padding).fillMaxSize(),state=key(destination){ rememberLazyListState() },contentPadding=PaddingValues(16.dp),verticalArrangement=Arrangement.spacedBy(if(destination.isEmpty())2.dp else 12.dp)){
        when(destination){
            ""->{
                item{
                    Surface(shape=MaterialTheme.shapes.extraLarge,color=MaterialTheme.colorScheme.primaryContainer,
                        onClick={destination="账号设置"},modifier=Modifier.fillMaxWidth().padding(bottom=14.dp)){
                        Row(Modifier.padding(20.dp),verticalAlignment=Alignment.CenterVertically){
                            Icon(Icons.Outlined.AccountCircle,null,Modifier.size(42.dp))
                            Column(Modifier.weight(1f).padding(horizontal=16.dp)){
                                Text(s.library?.username?:tr("尚未登录"),style=MaterialTheme.typography.titleLarge,maxLines=1)
                                Text(s.settings.platform.label+" · "+tr("账号设置"),style=MaterialTheme.typography.bodyMedium)
                            }
                            Icon(Icons.Outlined.ChevronRight,null)
                        }
                    }
                }
                val actions=listOf("个性化" to Icons.Outlined.Palette, "隐私保护" to Icons.Outlined.Shield,
                    "下载设置" to Icons.Outlined.Downloading,storage to Icons.Outlined.Storage,
                    "黑名单" to Icons.Outlined.Block, "数据管理" to Icons.Outlined.Sync,
                    "API 与代理" to Icons.Outlined.Router,"开发者功能" to Icons.Outlined.Code,"关于" to Icons.Outlined.Info)
                itemsIndexed(actions){i,(label,icon)->
                    if(i==2||i==6)Spacer(Modifier.height(14.dp))
                    val top=if(i in listOf(0,2,6))20.dp else 4.dp
                    val bottom=if(i in listOf(1,5,8))20.dp else 4.dp
                    ListItem(headlineContent={Text(tr(label))},leadingContent={Icon(icon,null,tint=MaterialTheme.colorScheme.primary)},
                        trailingContent={if(label=="关于")Text(BuildConfig.VERSION_NAME) else Icon(Icons.Outlined.ChevronRight,null)},
                        colors=ListItemDefaults.colors(containerColor=MaterialTheme.colorScheme.surfaceContainer),
                        modifier=Modifier.clip(androidx.compose.foundation.shape.RoundedCornerShape(top,top,bottom,bottom)).clickable{destination=label})
                }
            }
            "隐私保护"-> item { PrivacyControls(store,s) }
            "账号设置"->{
                item{Text(tr("切换平台"),style=MaterialTheme.typography.titleMedium);SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()){Platform.entries.forEachIndexed{i,platform->SegmentedButton(selected=s.settings.platform==platform,onClick={save(s.settings.copy(platform=platform))},shape=SegmentedButtonDefaults.itemShape(i,Platform.entries.size)){Text(platform.label)}}}}
                item{HorizontalDivider();Text(s.library?.let{"${it.platform.label} · ${it.username}"}?:tr("尚未登录"),Modifier.padding(top=12.dp));if(s.owner.isNotEmpty())TextButton(onClick={store.logout()}){Text(tr("退出登录"))}}
                item{OutlinedTextField(user,{user=it},label={Text(tr(if(s.settings.platform==Platform.JM)"用户名"else"邮箱"))},singleLine=true,modifier=Modifier.fillMaxWidth())}
                item{OutlinedTextField(password,{password=it},label={Text(tr("密码"))},visualTransformation=PasswordVisualTransformation(),singleLine=true,modifier=Modifier.fillMaxWidth())}
                item{Button(onClick={busy=true;store.login(user,password){success->busy=false;if(success)password=""}},enabled=!busy,modifier=Modifier.fillMaxWidth()){Text(tr(if(busy)"正在登录…"else"登录"))}}
                item{SettingSwitch("记住登录会话",s.settings.remember){save(s.settings.copy(remember=it))}}

            }
            "数据管理" -> item { LibraryTransferControls(store) }
            "API 与代理"->{
                item{Text(tr("仅填写 HTTPS 主机名，多条 API 或图片线路使用英文逗号分隔。线路超时或失败会自动切换。"))}
                item{OutlinedTextField(p.jmHosts,{p=p.copy(jmHosts=it)},label={Text(tr("JM API 主机"))},modifier=Modifier.fillMaxWidth())}
                item{OutlinedTextField(p.imageHost,{p=p.copy(imageHost=it)},label={Text(tr("JM 图片主机"))},modifier=Modifier.fillMaxWidth())}
                item{OutlinedTextField(p.picaHost,{p=p.copy(picaHost=it)},label={Text(tr("PicACG API 主机"))},modifier=Modifier.fillMaxWidth())}
                item{OutlinedTextField(p.proxyHost,{p=p.copy(proxyHost=it)},label={Text(tr("HTTP CONNECT 代理主机（可选）"))},modifier=Modifier.fillMaxWidth())}
                item{OutlinedTextField(p.proxyPort.toString(),{p=p.copy(proxyPort=it.toIntOrNull()?:0)},label={Text(tr("代理端口"))},modifier=Modifier.fillMaxWidth())}
                item{Button(onClick={save(p)}){Text(tr("保存"))}}
                item{TextButton({p=p.copy(jmHosts=Settings().jmHosts,imageHost=Settings().imageHost,picaHost=Settings().picaHost,proxyHost="",proxyPort=7890);save(p)}){Text(tr("恢复默认线路"))}}
                item{Button(enabled=!busy,onClick={
                    busy=true
                    scope.launch{
                        try{
                            val host=p.apiHosts(p.platform).first()
                            error=withContext(Dispatchers.IO){networkClient(p).newCall(okhttp3.Request.Builder().url("https://"+host+"/").head().build()).execute().use {host+" · HTTP "+it.code}}
                        }catch(e:Exception){error=e.message}finally{busy=false}
                    }
                }){Text(tr("检测 API 连接"))}}
            }
            "下载设置"->{item{Text(tr("图片并发")+" · "+s.settings.concurrency);Slider(value=s.settings.concurrency.toFloat(),onValueChange={save(s.settings.copy(concurrency=it.toInt().coerceIn(1,12)))},valueRange=1f..12f,steps=10)};item{SettingSwitch("自动下载收藏",s.settings.autoDownload){save(s.settings.copy(autoDownload=it))}}
                item{SettingSwitch("隐藏已完成任务",s.settings.hideCompleted){store.editSettings{p->p.copy(hideCompleted=it)}}}
                item{SettingSwitch("隐藏已删除任务",s.settings.hideDeleted){v->store.editSettings{it.copy(hideDeleted=v)}}}
                item{FolderPicker(store,false)}
            }
            "黑名单" -> {
                item { OutlinedTextField(p.tagBlacklist, { p = p.copy(tagBlacklist = it) },
                    label = { Text(tr("标签黑名单（逗号或换行分隔）")) }, modifier = Modifier.fillMaxWidth()) }
                item { OutlinedTextField(p.titleBlacklist, { p = p.copy(titleBlacklist = it) },
                    label = { Text(tr("漫画名黑名单（支持模糊屏蔽）")) }, modifier = Modifier.fillMaxWidth()) }
                item { Button(onClick = { save(p) }) { Text(tr("保存")) } }
                item {
                    HorizontalDivider()
                    TextButton(onClick = { blacklistExpanded = !blacklistExpanded }, modifier = Modifier.fillMaxWidth()) {
                        Icon(Icons.Outlined.Block, null)
                        Text(tr("漫画黑名单"), Modifier.weight(1f).padding(horizontal = 12.dp))
                        Text(blocked.size.toString())
                        Icon(if (blacklistExpanded) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,
                            if (blacklistExpanded) "收起" else "展开")
                    }
                }
                if (blacklistExpanded) {
                    if (blocked.isEmpty()) item { Text(tr("暂无漫画"), color = MaterialTheme.colorScheme.onSurfaceVariant) }
                    items(blocked, key = { it.key }) { comic ->
                        Card { Row(Modifier.fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                            if (comic.cover.isNotBlank()) ComicCover(comic, Modifier.size(44.dp, 66.dp))
                            else Icon(Icons.Outlined.MenuBook, null, Modifier.size(44.dp))
                            Column(Modifier.weight(1f).padding(horizontal = 12.dp)) {
                                Text(comic.title, maxLines = 2)
                                Text(if (comic.id.startsWith("file:")) tr("本地 PDF") else "${comic.platform.label} ${comic.id}",
                                    style = MaterialTheme.typography.bodySmall)
                            }
                            TextButton(onClick = { store.restore(comic) }) { Text(tr("移出黑名单")) }
                        } }
                    }
                }
            }
            "个性化"->{
                item{Text(tr("外观"),color=MaterialTheme.colorScheme.primary)}
                items(listOf("跟随系统","浅色","深色")){mode->
                    Row(Modifier.fillMaxWidth().clickable{store.editSettings{it.copy(appearance=mode)}},verticalAlignment=Alignment.CenterVertically){
                        RadioButton(s.settings.appearance==mode,{store.editSettings{it.copy(appearance=mode)}});Text(tr(mode))
                    }
                }
                if(android.os.Build.VERSION.SDK_INT>=31)item{SettingSwitch("动态配色",s.settings.dynamicColors){v->store.editSettings{it.copy(dynamicColors=v)}}}
                item{HorizontalDivider();Text(tr("语言"),Modifier.padding(top=16.dp),color=MaterialTheme.colorScheme.primary)}
                items(appLanguages.keys.toList()){lang->
                    Row(Modifier.fillMaxWidth().clickable{store.editSettings{it.copy(language=lang)}},verticalAlignment=Alignment.CenterVertically){
                        RadioButton(s.settings.language==lang,{store.editSettings{it.copy(language=lang)}});Text(appLanguages.getValue(lang))
                    }
                }
            }
            "漫画下载占用" -> {
                if(files.isEmpty())item{Text(tr("这里还没有 PDF"))}
                items(files.filterNot { it.key in s.shelf.privateKeys },key={it.key}){pdf->
                    ShelfLine(pdf,Formatter.formatShortFileSize(store.context,pdf.bytes),{openPDF(store,pdf.file.path)})
                }
            }
            storage -> {
                item{
                    Surface(shape=MaterialTheme.shapes.extraLarge,color=MaterialTheme.colorScheme.surfaceContainer){
                        Column{listOf("漫画下载占用" to files.sumOf{it.bytes},"漫画搜索缓存" to entries.orEmpty().sumOf{it.bytes}).forEachIndexed{i,(name,size)->
                            if(i==1)HorizontalDivider(Modifier.padding(horizontal=16.dp))
                            ListItem(headlineContent={Text(tr(name))},leadingContent={Icon(if(i==0)Icons.Outlined.PictureAsPdf else Icons.Outlined.Search,null)},
                                trailingContent={Text(Formatter.formatShortFileSize(store.context,size))},
                                colors=ListItemDefaults.colors(containerColor=MaterialTheme.colorScheme.surfaceContainer),
                                modifier=Modifier.clickable{destination=name})
                        }}
                    }
                }
                item { Text(tr("根目录")+"\n"+store.pdfRoot.path, style=MaterialTheme.typography.bodySmall) }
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
                }) { Text(tr(if (coverCleared) "已完成清理！" else "清理封面缓存")) } }
                item { Button(enabled = !clearing, onClick = {
                    clearing = true
                    scope.launch {
                        try { store.online.clear(); onlineCleared = true }
                        catch (e: CancellationException) { throw e }
                        catch (e: Exception) { error = e.message ?: "清理失败" }
                        finally { clearing = false }
                    }
                }) { Text(tr(if (onlineCleared) "已完成清理！" else "清理在线预览缓存")) } }
            }
            "漫画搜索缓存" -> {
                if (entries?.isEmpty() == true) item { Text(tr("暂无缓存"), color = MaterialTheme.colorScheme.onSurfaceVariant) }
                items(entries.orEmpty(), key = { it.id }) { entry ->
                    TextButton(onClick = { selectedCache = entry }, modifier = Modifier.fillMaxWidth()) {
                        Text(entry.label, Modifier.weight(1f), maxLines = 2)
                        Text(Formatter.formatShortFileSize(store.context, entry.bytes))
                        Icon(Icons.Outlined.DeleteOutline,tr("删除此缓存"), Modifier.padding(start = 8.dp))
                    }
                }
            }
            "开发者功能" -> {
                item { SettingSwitch("高级筛选",s.settings.filters){v->store.editSettings{it.copy(filters=v)}} }
                item { SettingSwitch("漫画合集",s.settings.collections){v->store.editSettings{it.copy(collections=v)}} }
                item { SettingSwitch("下载码分享", s.settings.downloadCodeEnabled) { save(s.settings.copy(downloadCodeEnabled = it)) } }
                item { SettingSwitch("在线预览", s.settings.onlinePreview) { save(s.settings.copy(onlinePreview = it)) } }
                item {
                    Text(tr("漫画亮度"))
                    Slider(value = brightness, onValueChange = { brightness = it },
                        onValueChangeFinished = { save(s.settings.copy(brightness = brightness.roundToInt().coerceIn(1, 3))) },
                        valueRange = 1f..3f, steps = 1)
                    Text(tr(when(brightness.roundToInt()) { 1 -> "1 档 · 50% 亮度"; 2 -> "2 档 · 70% 亮度"; else -> "3 档 · 原图" }))
                    Text(tr("仅在深色模式下生效"), color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            "关于"->{item{Text("JM downloader",style=MaterialTheme.typography.titleLarge);Text("Android ${BuildConfig.VERSION_NAME}\nAndroid 10+ · Material 3\n\ngithub.com/Parssce-lgtm/JM-Downloader-ALL-Version",Modifier.padding(top=16.dp))}
                item { TextButton({destination="第三方许可"}){Text(tr("第三方许可"))} }
            }
            "第三方许可" -> item{Text(remember{store.context.assets.open("licenses/Notices.md").bufferedReader().use{it.readText()}})}
        }
    }}
    selectedCache?.let { entry ->
        AlertDialog(onDismissRequest = { selectedCache = null }, title = { Text(tr("删除此缓存？")) },
            text = { Text(entry.label) },
            confirmButton = { TextButton(onClick = {
                selectedCache = null
                scope.launch {
                    try { withContext(Dispatchers.IO) { store.searchCache.remove(entry.id) } }
                    catch (e: java.io.IOException) { error = e.message ?: "清理失败" }
                }
            }) { Text(tr("删除")) } },
            dismissButton = { TextButton(onClick = { selectedCache = null }) { Text(tr("取消")) } })
    }
    val message=error?:s.alert
    if(message!=null)AlertDialog(onDismissRequest={error=null;store.change{it.copy(alert=null)}},text={Text(tr(message))},confirmButton={TextButton(onClick={error=null;store.change{it.copy(alert=null)}}){Text(tr("确认"))}})
}
@Composable fun SettingSwitch(label: String,value: Boolean,onChange: (Boolean)->Unit){Row(Modifier.fillMaxWidth().clickable{onChange(!value)}.padding(vertical=8.dp),verticalAlignment=Alignment.CenterVertically){Text(tr(label),Modifier.weight(1f));Switch(value,onChange)}}
