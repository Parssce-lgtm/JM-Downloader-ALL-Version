package app.jmdownloader.android

import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.*
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.*
import java.io.File

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PDFLibraryScreen(store: AppStore, s: AppState, listState: LazyListState, onAuthor: (Comic) -> Unit) {
    var files by remember { mutableStateOf<List<LocalPDF>>(emptyList()) }
    var loading by remember { mutableStateOf(true) }
    var query by rememberSaveable { mutableStateOf("") }
    var search by rememberSaveable { mutableStateOf(false) }
    var sort by rememberSaveable { mutableStateOf("时间") }
    var menu by remember { mutableStateOf(false) }
    var sortMenu by remember { mutableStateOf(false) }
    var sortOptions by remember { mutableStateOf(false) }
    var revision by remember { mutableIntStateOf(0) }
    var readerKey by rememberSaveable { mutableStateOf<String?>(null) }
    var start by rememberSaveable { mutableIntStateOf(0) }
    var panel by remember { mutableStateOf("") }
    var editing by remember { mutableStateOf<List<LocalPDF>>(emptyList()) }
    var filter by remember {mutableStateOf(BookFilter())}
    var unfolding by rememberSaveable {mutableStateOf(false)}
    fun read(pdf:LocalPDF,page:Int=s.transfer.initial(pdf)){start=page;readerKey=pdf.key;panel=""}
    fun show(value:String,books:List<LocalPDF> = emptyList()){editing=books;panel=value;menu=false}
    LaunchedEffect(s.settings.filters){if(!s.settings.filters)filter=BookFilter()}
    var detail by remember { mutableStateOf<LocalPDF?>(null) }
    var selecting by rememberSaveable { mutableStateOf(false) }
    var selected by remember { mutableStateOf<Set<String>>(emptySet()) }
    var deleting by remember { mutableStateOf<List<LocalPDF>>(emptyList()) }
    var deletingNow by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val categories = s.settings.pdfCategories
    val thumbnails = categories || s.settings.thumbnails
    var lastCategoryTap by remember { mutableLongStateOf(-450) }
    var expansions by rememberSaveable { mutableStateOf<List<String>>(emptyList()) }
    var selectionMenu by remember { mutableStateOf(false) }
    var downloadCode by remember { mutableStateOf<PDFDownloadCode.Share?>(null) }
    LaunchedEffect(revision, s.jobs.filter { it.phase == Phase.COMPLETED }.map { it.output }) {
        try {
            files = withContext(Dispatchers.IO) { localPDFs(store) }
            selected = selected.intersect(files.map { it.key }.toSet())
        } catch (error: CancellationException) { throw error }
        catch (error: Exception) { store.change { it.copy(alert = error.message ?: "读取失败") } }
        finally { loading = false }
    }
    val importer = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        scope.launch {
            withContext(Dispatchers.IO) {
                uris.forEach { uri ->
                    try {
                        val name = store.context.contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)
                            ?.use { if (it.moveToFirst()) it.getString(0) else null } ?: "导入.pdf"
                        val stem = ProtocolCrypto.safeName(name.substringBeforeLast('.'))
                        var file = File(store.pdfRoot, "$stem.pdf"); var count = 1
                        while (file.exists()) file = File(store.pdfRoot, "$stem (${count++}).pdf")
                        val temporary = File(store.pdfRoot, ".import-${java.util.UUID.randomUUID()}.part")
                        try {
                            store.context.contentResolver.openInputStream(uri)?.use { input -> temporary.outputStream().use { input.copyTo(it) } }
                                ?: error("无法读取文件")
                            ParcelFileDescriptor.open(temporary, ParcelFileDescriptor.MODE_READ_ONLY).use { fd -> PdfRenderer(fd).use { require(it.pageCount > 0) } }
                            check(temporary.renameTo(file))
                        } finally { temporary.delete() }
                    } catch (error: CancellationException) { throw error }
                    catch (error: Exception) { store.change { it.copy(alert = "导入失败：${error.message}") } }
                }
            }
            revision++
        }
    }
    val blockedKeys = remember(s.libraries, s.owner, s.pdfBlacklist) { s.blacklistedKeys(s.owner) }
    val available = remember(files, blockedKeys, s.pdfBlacklist,s.shelf.privateKeys,s.shelf.metadata,s.settings.tagBlacklist,s.settings.titleBlacklist) {
        files.filterNot { it.key in s.shelf.privateKeys || it.key in s.pdfBlacklist || it.asBlacklistComic().key in blockedKeys }
            .map { it.withInfo(s.shelf.metadata[it.key]) }.filterNot { TextMatch.blocked(it.comic(),s.settings) }
    }
    val unfinished=remember(available,s.transfer.reading){available.mapNotNull{pdf->
        s.transfer.visit(pdf)?.takeIf{canContinue(it.page,pdf.pages)}?.let{pdf to it}
    }.sortedByDescending{it.second.date}}
    val activity=androidx.activity.compose.LocalActivity.current as MainActivity
    LaunchedEffect(loading,activity.route){
        if(!loading && activity.route=="resume"){
            unfinished.firstOrNull()?.let{(pdf,visit)-> read(pdf,visit.page?:0)}
            activity.route=""
        }
    }
    val marked = remember(files, s.favoritePDFs, s.pinnedPDFs) { markedPDFKeys(files, s.favoritePDFs + s.pinnedPDFs) }
    val visible = remember(available, query, sort, filter, s.settings.filters, s.transfer.reading,s.shelf.metadata) {
        available.filter { (!s.settings.filters || filter.accepts(it,s.transfer.visit(it),s.shelf.metadata[it.key])) && runCatching { localMatches(it, query) }.getOrDefault(false) }.sortedWith(
            when (sort) {
                "页数" -> compareByDescending<LocalPDF> { it.pages }
                "大小" -> compareByDescending { it.bytes }
                else -> compareByDescending { it.date }
            }.thenBy { it.file.name })
    }
    val grouped = remember(available, marked) { pdfCategories(available, marked) }
    val membership = remember(grouped) { grouped.flatMap { group -> group.files.map { it.markKey to group.id } }.toMap() }
    val visibleGroups = remember(visible, grouped) { visible.distinctBy { it.markKey }.groupBy { membership[it.markKey] } }
    val chosen = available.filter { it.key in selected }
    fun toggle(pdf: LocalPDF) { selected = if (pdf.key in selected) selected - pdf.key else selected + pdf.key }
    fun finish() { selecting = false; selected = emptySet() }
    BackHandler(selecting) { finish() }
    val card: @Composable (LocalPDF) -> Unit = { pdf ->
        PDFCard(pdf, thumbnails, selecting, pdf.key in selected, pdf.markKey in marked,
            onClick = { if (selecting) toggle(pdf) else read(pdf) },
            onPin = { store.setPDFMarked(listOf(pdf), files, pdf.markKey !in marked) },
            onBlacklist = { store.addPDFToBlacklist(pdf) },
            onShare = { sharePDFs(store, listOf(pdf)) }, onDetail = { detail = pdf },
            edit={show("编辑漫画信息",listOf(pdf))},privateBook={show("添加至私密合集",listOf(pdf))},
            collection=if(s.settings.collections) ({show("加入合集",listOf(pdf))}) else null,
            onAuthor = { onAuthor(pdf.comic()) }, onDelete = { deleting = listOf(pdf) })
    }
    Box(Modifier.fillMaxSize()) {
        Column {
            Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = { search = !search }) { Icon(Icons.Outlined.Search, null); Text(tr("搜索")) }
                Spacer(Modifier.weight(1f))
                if (selecting) TextButton(onClick = { finish() }) { Text(tr("完成")) }
                else Box {
                    TextButton(onClick = { menu = true }) { Icon(Icons.Outlined.MoreVert, null); Text(tr("更多")) }
                    DropdownMenu(menu, { menu = false }) {
                        DropdownMenuItem(text={Text(tr("阅读历史"))},leadingIcon={Icon(Icons.Outlined.History,null)},onClick={show("阅读历史")})
                        DropdownMenuItem(text={Text(tr("随机阅读"))},enabled=visible.isNotEmpty(),leadingIcon={Icon(Icons.Outlined.Shuffle,null)},onClick={menu=false;visible.randomOrNull()?.let{read(it)}})
                        if(s.settings.filters)DropdownMenuItem(text={Text(tr("高级筛选"))},leadingIcon={Icon(Icons.Outlined.FilterList,null)},onClick={show("高级筛选")})
                        if(s.settings.collections)DropdownMenuItem(text={Text(tr("漫画合集"))},leadingIcon={Icon(Icons.Outlined.CollectionsBookmark,null)},onClick={show("漫画合集")})
                        DropdownMenuItem(text={Text(tr("书库管理"))},leadingIcon={Icon(Icons.Outlined.LocalLibrary,null)},onClick={show("书库管理")})
                        HorizontalDivider()
                        DropdownMenuItem(text = { Text(tr("导入 PDF")) }, onClick = { menu = false; importer.launch(arrayOf("application/pdf")) })
                        DropdownMenuItem(text = { Text(tr("刷新")) }, onClick = { menu = false; revision++ })
                        DropdownMenuItem(text = { Text(tr("选择")) }, leadingIcon = { Icon(Icons.Outlined.CheckCircle, null) },
                            onClick = { menu = false; selecting = true })
                        DropdownMenuItem(text = { Text(tr("分类")) }, leadingIcon = { Icon(if (categories) Icons.Outlined.Check else Icons.Outlined.Circle, null) },
                            onClick = { menu = false; store.settings(s.settings.copy(pdfCategories = !categories)) })
                        DropdownMenuItem(text = { Text(tr("切换预览方式")) }, enabled = !categories,
                            onClick = { menu = false; store.settings(s.settings.copy(thumbnails = !s.settings.thumbnails)) })
                        HorizontalDivider()
                        DropdownMenuItem(text = { Text(tr("排序")) }, leadingIcon = { Icon(Icons.Outlined.SwapVert, null) },
                            onClick = { menu = false; sortMenu = true })
                    }
                }
            }
            if (search) LibrarySearchField(query, { query = it }, "漫画名、JM 号或 #标签") { search = false }
            if(filter!=BookFilter())InputChip(true,{filter=BookFilter()},{Text(tr("高级筛选"))},modifier=Modifier.padding(horizontal=16.dp),trailingIcon={Icon(Icons.Outlined.Clear,null)})
            LazyColumn(Modifier.fillMaxSize().libraryScrollFade {if(listState.firstVisibleItemIndex>0) Int.MAX_VALUE else listState.firstVisibleItemScrollOffset}, state = listState, contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = if (selecting) 110.dp else 20.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (!loading && query.isBlank() && !selecting && unfinished.isNotEmpty() && filter==BookFilter()) {
                    item("resume"){ShelfHeader("继续阅读",unfinished.size,unfolding){unfolding=!unfolding}}
                    if(unfolding)items(unfinished,key={"continue-"+it.first.key}){(pdf,visit)->
                        ShelfLine(pdf,"${(visit.page?:0)+1} / ${pdf.pages}",{read(pdf,visit.page?:0)}) {
                            IconButton({store.editTransfer{it.visited(pdf.key,pdf.pages-1)}}){Icon(Icons.Outlined.DoneAll,tr("标为已读"))}
                        }
                    }
                }
                if (loading) item { Box(Modifier.fillMaxWidth().padding(32.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator(color = MaterialTheme.colorScheme.onSurface) } }
                else if (visible.isEmpty()) item {
                    Column(Modifier.fillMaxWidth().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                        Icon(Icons.Outlined.PictureAsPdf, null, Modifier.size(44.dp)); Text(tr(if (available.isEmpty()) "这里还没有 PDF" else "没有匹配的 PDF"), Modifier.padding(12.dp))
                    }
                }
                if (categories) {
                    grouped.forEach { group ->
                        val content = visibleGroups[group.id].orEmpty()
                        if (content.isNotEmpty() || (group.favorite && query.isBlank())) {
                            val expanded = group.id in expansions
                            item(key = "category-${group.id}") {
                                Surface(onClick = {
                                    val now = SystemClock.elapsedRealtime()
                                    if (now - lastCategoryTap >= 450) {
                                        lastCategoryTap = now
                                        expansions=ArrayList(if(expanded)expansions-group.id else expansions+group.id)
                                    }
                                }, color=MaterialTheme.colorScheme.surfaceContainer, shape = MaterialTheme.shapes.large, modifier = Modifier.fillMaxWidth().padding(bottom=if(group.favorite)8.dp else 0.dp)) {
                                    Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                                        Icon(if (group.favorite) Icons.Outlined.PushPin else Icons.Outlined.FolderOpen, null)
                                        Text(if(group.favorite || group.id=="other")tr(group.name) else group.name, Modifier.weight(1f).padding(horizontal = 12.dp))
                                        Text("${content.size}", color = MaterialTheme.colorScheme.onSurfaceVariant)
                                        Icon(Icons.Outlined.ChevronRight, if (expanded) "收起" else "展开",
                                            Modifier.rotate(if (expanded) 90f else 0f))
                                    }
                                }
                            }
                            if (expanded) {
                                if (content.isEmpty()) item { Text(tr("暂无置顶"), Modifier.padding(12.dp)) }
                                items(content.chunked(3), key = { "row-${group.id}-${it.first().key}" }) { row -> PDFRow(row, true, card) }
                            }
                        }
                    }
                } else {
                    val pinned = visible.filter { it.markKey in marked }
                    val remaining = visible.filterNot { it.markKey in marked }
                    if (pinned.isNotEmpty()) {
                        item { Text(tr("置顶"), Modifier.padding(vertical = 8.dp), style = MaterialTheme.typography.titleSmall) }
                        items(pinned.chunked(if (thumbnails) 3 else 1), key = { "pinned-${it.first().key}" }) { PDFRow(it, thumbnails, card) }
                        item { HorizontalDivider(Modifier.padding(vertical = 8.dp)) }
                    }
                    items(remaining.chunked(if (thumbnails) 3 else 1), key = { it.first().key }) { PDFRow(it, thumbnails, card) }
                }
                item { Box(Modifier.fillMaxWidth().padding(20.dp), contentAlignment = Alignment.Center) { Text("${available.size} PDF · "+tr("根目录"), color = MaterialTheme.colorScheme.onSurfaceVariant) } }
            }
        }
        AnimatedVisibility(selecting, Modifier.align(Alignment.BottomCenter), enter = slideInVertically { it } + fadeIn(), exit = slideOutVertically { it } + fadeOut()) {
            val background = MaterialTheme.colorScheme.background
            Row(Modifier.fillMaxWidth().background(Brush.verticalGradient(listOf(Color.Transparent, background.copy(alpha = .94f))))
                .navigationBarsPadding().padding(start = 20.dp, end = 20.dp, top = 24.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Box {
                    FilledTonalIconButton(onClick = { selectionMenu = true }, enabled = chosen.isNotEmpty()) {
                        Icon(Icons.Outlined.MoreHoriz,tr("更多"))
                    }
                    DropdownMenu(selectionMenu, { selectionMenu = false }) {
                        if (s.settings.downloadCodeEnabled) DropdownMenuItem(text = { Text(tr("分享下载码")) }, onClick = {
                            selectionMenu = false
                            try { downloadCode = PDFDownloadCode.share(chosen.map { it.comic() }) }
                            catch (error: Exception) { store.change { it.copy(alert = error.message) } }
                        })
                        if(s.settings.collections)DropdownMenuItem(text={Text(tr("加入合集"))},onClick={selectionMenu=false;show("加入合集",chosen)})
                        DropdownMenuItem(text = { Text(tr("置顶")) }, onClick = { selectionMenu = false; store.setPDFMarked(chosen, files, true) })
                        DropdownMenuItem(text = { Text(tr("分享")) }, onClick = { selectionMenu = false; sharePDFs(store, chosen) })
                    }
                }
                Box(Modifier.weight(1f), contentAlignment = Alignment.Center) { Text(if(chosen.isEmpty())tr("选择项目") else tr("已选")+" · "+chosen.size) }
                FilledTonalIconButton(onClick = { deleting = chosen }, enabled = chosen.isNotEmpty()) { Icon(Icons.Outlined.Delete,tr("删除")) }
            }
        }
    }
    if (s.settings.downloadCodeEnabled) downloadCode?.let { DownloadCodeShareDialog(store, it) { downloadCode = null } }
    if (sortMenu) ModalBottomSheet(onDismissRequest = { sortMenu = false }) {
        Row(Modifier.fillMaxWidth().padding(20.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(tr("排序"), Modifier.weight(1f))
            Box {
                TextButton(onClick = { sortOptions = true }) { Text(tr(sort)); Icon(Icons.Outlined.UnfoldMore, null) }
                DropdownMenu(sortOptions, { sortOptions = false }) {
                    listOf("时间", "页数", "大小").forEach { value -> DropdownMenuItem(text = { Text(tr(value)) },
                        leadingIcon = { if (sort == value) Icon(Icons.Outlined.Check, null) }, onClick = { sort = value; sortOptions = false }) }
                }
            }
        }
        TextButton(onClick = { sortMenu = false }, Modifier.fillMaxWidth().padding(16.dp)) { Text(tr("完成")) }
    }
    if (deleting.isNotEmpty()) AlertDialog(onDismissRequest = { if (!deletingNow) deleting = emptyList() }, title = { Text(tr("移入回收站，30 天内可恢复。")) },
        confirmButton = { TextButton(enabled = !deletingNow, onClick = {
            val targets = deleting.toList(); deletingNow = true
            scope.launch {
                try {
                    val removed = withContext(Dispatchers.IO) {
                        val root = store.pdfRoot.canonicalFile
                        targets.filter { it.file.canonicalFile.parentFile == root && ShelfTrash(root).move(it.file) }.map { it.key }.toSet()
                    }
                    selected -= removed; files = files.filterNot { it.key in removed }
                    if (selecting && selected.isEmpty()) finish()
                    val removedPaths = targets.filter { it.key in removed }.map { it.file.path }.toSet()
                    store.change { state -> state.copy(pinnedPDFs = state.pinnedPDFs - removed, favoritePDFs = state.favoritePDFs - removed,
                        jobs = state.jobs.map { if (it.output in removedPaths && it.phase == Phase.COMPLETED) it.copy(phase = Phase.PAUSED, done = emptySet(), rendered = 0) else it },
                        alert = if (removed.size < targets.size) "部分文件删除失败，请重试" else state.alert) }
                    store.persist(); deleting = emptyList(); revision++
                } catch (error: CancellationException) { throw error }
                catch (error: Exception) { store.change { it.copy(alert = error.message ?: "删除失败") } }
                finally { deletingNow = false }
            }
        }) { Text(if(deletingNow)tr("正在删除") else tr("删除")+" · "+deleting.size, color = MaterialTheme.colorScheme.error) } },
        dismissButton = { TextButton(enabled = !deletingNow, onClick = { deleting = emptyList() }) { Text(tr("取消")) } })
    detail?.let { pdf -> ModalBottomSheet(onDismissRequest = { detail = null }) {
        Text(pdf.title, Modifier.padding(20.dp), style = MaterialTheme.typography.titleMedium)
        PDFPageImage(pdf.file, pdf.coverIndex, Modifier.fillMaxWidth().heightIn(max = 480.dp), 600)
        Text(pdf.tags.joinToString(" · "), Modifier.padding(20.dp))
    } }
    if(panel=="书库管理")ModalBottomSheet(onDismissRequest={panel=""}){
        listOf("阅读统计" to Icons.Outlined.Insights,"智能分组" to Icons.Outlined.AutoAwesome,
            "私密合集" to Icons.Outlined.Lock,"补全缺失信息" to Icons.Outlined.ManageSearch,
            "检查重复文件" to Icons.Outlined.FindInPage,"回收站与清理" to Icons.Outlined.DeleteOutline).forEach{(name,icon)->
            ListItem(headlineContent={Text(tr(name))},leadingContent={Icon(icon,null)},modifier=Modifier.clickable{show(name)})
        }
    } else if(panel.isNotBlank()) key(panel) {
        ShelfPanel(store,s,panel,files,available,editing,filter,{filter=it},{pdf,n->read(pdf,n)},
            {panel="";deleting=it},{revision++},{panel=""})
    }
    readerKey?.let { name->files.firstOrNull{it.key==name}?.let {pdf->PDFBook(store,pdf.withInfo(s.shelf.metadata[name]),start){readerKey=null}} }
}

@Composable private fun PDFRow(files: List<LocalPDF>, thumbnails: Boolean, card: @Composable (LocalPDF) -> Unit) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        files.forEach { pdf -> key(pdf.key) { Box(Modifier.weight(1f)) { card(pdf) } } }
        repeat((if (thumbnails) 3 else 1) - files.size) { Spacer(Modifier.weight(1f)) }
    }
}
