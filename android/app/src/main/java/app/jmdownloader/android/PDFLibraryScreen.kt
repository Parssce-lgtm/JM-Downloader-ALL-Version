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
    var reader by remember { mutableStateOf<LocalPDF?>(null) }
    var detail by remember { mutableStateOf<LocalPDF?>(null) }
    var selecting by rememberSaveable { mutableStateOf(false) }
    var selected by remember { mutableStateOf<Set<String>>(emptySet()) }
    var deleting by remember { mutableStateOf<List<LocalPDF>>(emptyList()) }
    var deletingNow by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val categories = s.settings.pdfCategories
    val thumbnails = categories || s.settings.thumbnails
    var lastCategoryTap by remember { mutableLongStateOf(-450) }
    val expansions = remember { mutableStateMapOf<String, Boolean>() }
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
    val available = remember(files, blockedKeys, s.pdfBlacklist) {
        files.filterNot { it.key in s.pdfBlacklist || it.asBlacklistComic().key in blockedKeys }
    }
    val marked = remember(files, s.favoritePDFs, s.pinnedPDFs) { markedPDFKeys(files, s.favoritePDFs + s.pinnedPDFs) }
    val visible = remember(available, query, sort) {
        available.filter { runCatching { localMatches(it, query) }.getOrDefault(false) }.sortedWith(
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
            onClick = { if (selecting) toggle(pdf) else reader = pdf },
            onPin = { store.setPDFMarked(listOf(pdf), files, pdf.markKey !in marked) },
            onBlacklist = { store.addPDFToBlacklist(pdf) },
            onShare = { sharePDFs(store, listOf(pdf)) }, onDetail = { detail = pdf },
            onAuthor = { onAuthor(pdf.comic()) }, onDelete = { deleting = listOf(pdf) })
    }
    Box(Modifier.fillMaxSize()) {
        Column {
            Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = { search = !search }) { Icon(Icons.Outlined.Search, null); Text("搜索") }
                Spacer(Modifier.weight(1f))
                if (selecting) TextButton(onClick = { finish() }) { Text("完成") }
                else Box {
                    TextButton(onClick = { menu = true }) { Icon(Icons.Outlined.MoreHoriz, null); Text("更多") }
                    DropdownMenu(menu, { menu = false }) {
                        DropdownMenuItem(text = { Text("导入 PDF") }, onClick = { menu = false; importer.launch(arrayOf("application/pdf")) })
                        DropdownMenuItem(text = { Text("刷新") }, onClick = { menu = false; revision++ })
                        DropdownMenuItem(text = { Text("选择") }, leadingIcon = { Icon(Icons.Outlined.CheckCircle, null) },
                            onClick = { menu = false; selecting = true })
                        DropdownMenuItem(text = { Text("分类") }, leadingIcon = { Icon(if (categories) Icons.Outlined.Check else Icons.Outlined.Circle, null) },
                            onClick = { menu = false; store.settings(s.settings.copy(pdfCategories = !categories)) })
                        DropdownMenuItem(text = { Text("切换预览方式") }, enabled = !categories,
                            onClick = { menu = false; store.settings(s.settings.copy(thumbnails = !s.settings.thumbnails)) })
                        HorizontalDivider()
                        DropdownMenuItem(text = { Text("排序") }, leadingIcon = { Icon(Icons.Outlined.SwapVert, null) },
                            onClick = { menu = false; sortMenu = true })
                    }
                }
            }
            if (search) LibrarySearchField(query, { query = it }, "漫画名、JM 号或 #标签") { search = false }
            val fade = if (listState.firstVisibleItemIndex > 0) 36.dp else with(LocalDensity.current) { listState.firstVisibleItemScrollOffset.toDp().coerceAtMost(36.dp) }
            LazyColumn(Modifier.fillMaxSize().libraryTopFade(fade), state = listState, contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = if (selecting) 110.dp else 20.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (loading) item { Box(Modifier.fillMaxWidth().padding(32.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator(color = MaterialTheme.colorScheme.onSurface) } }
                else if (visible.isEmpty()) item {
                    Column(Modifier.fillMaxWidth().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                        Icon(Icons.Outlined.PictureAsPdf, null, Modifier.size(44.dp)); Text(if (available.isEmpty()) "这里还没有 PDF" else "没有匹配的 PDF", Modifier.padding(12.dp))
                    }
                }
                if (categories) {
                    grouped.forEach { group ->
                        val content = visibleGroups[group.id].orEmpty()
                        if (content.isNotEmpty() || (group.favorite && query.isBlank())) {
                            val expanded = expansions[group.id] == true
                            item(key = "category-${group.id}") {
                                Surface(onClick = {
                                    val now = SystemClock.elapsedRealtime()
                                    if (now - lastCategoryTap >= 450) {
                                        lastCategoryTap = now
                                        expansions[group.id] = !expanded
                                    }
                                }, shape = RoundedCornerShape(24.dp), modifier = Modifier.fillMaxWidth()) {
                                    Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                                        Icon(if (group.favorite) Icons.Outlined.PushPin else Icons.Outlined.FolderOpen, null)
                                        Text(group.name, Modifier.weight(1f).padding(horizontal = 12.dp))
                                        Text("${content.size}", color = MaterialTheme.colorScheme.onSurfaceVariant)
                                        Icon(Icons.Outlined.ChevronRight, if (expanded) "收起" else "展开",
                                            Modifier.rotate(if (expanded) 90f else 0f))
                                    }
                                }
                            }
                            if (expanded) {
                                if (content.isEmpty()) item { Text("暂无置顶", Modifier.padding(12.dp)) }
                                items(content.chunked(3), key = { "row-${group.id}-${it.first().key}" }) { row -> PDFRow(row, true, card) }
                            }
                        }
                    }
                } else {
                    val pinned = visible.filter { it.markKey in marked }
                    val remaining = visible.filterNot { it.markKey in marked }
                    if (pinned.isNotEmpty()) {
                        item { Text("置顶", Modifier.padding(vertical = 8.dp), style = MaterialTheme.typography.titleSmall) }
                        items(pinned.chunked(if (thumbnails) 3 else 1), key = { "pinned-${it.first().key}" }) { PDFRow(it, thumbnails, card) }
                        item { HorizontalDivider(Modifier.padding(vertical = 8.dp)) }
                    }
                    items(remaining.chunked(if (thumbnails) 3 else 1), key = { it.first().key }) { PDFRow(it, thumbnails, card) }
                }
                item { Box(Modifier.fillMaxWidth().padding(20.dp), contentAlignment = Alignment.Center) { Text("${available.size} 个 PDF · 根目录", color = MaterialTheme.colorScheme.onSurfaceVariant) } }
            }
        }
        AnimatedVisibility(selecting, Modifier.align(Alignment.BottomCenter), enter = slideInVertically { it } + fadeIn(), exit = slideOutVertically { it } + fadeOut()) {
            val background = MaterialTheme.colorScheme.background
            Row(Modifier.fillMaxWidth().background(Brush.verticalGradient(listOf(Color.Transparent, background.copy(alpha = .94f))))
                .navigationBarsPadding().padding(start = 20.dp, end = 20.dp, top = 24.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Box {
                    FilledTonalIconButton(onClick = { selectionMenu = true }, enabled = chosen.isNotEmpty()) {
                        Icon(Icons.Outlined.MoreHoriz, "更多")
                    }
                    DropdownMenu(selectionMenu, { selectionMenu = false }) {
                        if (s.settings.downloadCodeEnabled) DropdownMenuItem(text = { Text("分享下载码") }, onClick = {
                            selectionMenu = false
                            try { downloadCode = PDFDownloadCode.share(chosen.map { it.comic() }) }
                            catch (error: Exception) { store.change { it.copy(alert = error.message) } }
                        })
                        DropdownMenuItem(text = { Text("收藏") }, onClick = { selectionMenu = false; store.setPDFMarked(chosen, files, true) })
                        DropdownMenuItem(text = { Text("分享") }, onClick = { selectionMenu = false; sharePDFs(store, chosen) })
                    }
                }
                Box(Modifier.weight(1f), contentAlignment = Alignment.Center) { Text(if (chosen.isEmpty()) "选择项目" else "已选择 ${chosen.size} 部漫画") }
                FilledTonalIconButton(onClick = { deleting = chosen }, enabled = chosen.isNotEmpty()) { Icon(Icons.Outlined.Delete, "删除") }
            }
        }
    }
    if (s.settings.downloadCodeEnabled) downloadCode?.let { DownloadCodeShareDialog(store, it) { downloadCode = null } }
    if (sortMenu) ModalBottomSheet(onDismissRequest = { sortMenu = false }) {
        Row(Modifier.fillMaxWidth().padding(20.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("排序", Modifier.weight(1f))
            Box {
                TextButton(onClick = { sortOptions = true }) { Text(sort); Icon(Icons.Outlined.UnfoldMore, null) }
                DropdownMenu(sortOptions, { sortOptions = false }) {
                    listOf("时间", "页数", "大小").forEach { value -> DropdownMenuItem(text = { Text(value) },
                        leadingIcon = { if (sort == value) Icon(Icons.Outlined.Check, null) }, onClick = { sort = value; sortOptions = false }) }
                }
            }
        }
        TextButton(onClick = { sortMenu = false }, Modifier.fillMaxWidth().padding(16.dp)) { Text("完成") }
    }
    if (deleting.isNotEmpty()) AlertDialog(onDismissRequest = { if (!deletingNow) deleting = emptyList() }, title = { Text("删除源文件？") },
        confirmButton = { TextButton(enabled = !deletingNow, onClick = {
            val targets = deleting.toList(); deletingNow = true
            scope.launch {
                try {
                    val removed = withContext(Dispatchers.IO) {
                        val root = store.pdfRoot.canonicalFile
                        targets.filter { it.file.canonicalFile.parentFile == root && it.file.delete() }.map { it.key }.toSet()
                    }
                    selected -= removed; files = files.filterNot { it.key in removed }
                    if (selecting && selected.isEmpty()) finish()
                    val removedPaths = targets.filter { it.key in removed }.map { it.file.path }.toSet()
                    store.change { state -> state.copy(pinnedPDFs = state.pinnedPDFs - removed, favoritePDFs = state.favoritePDFs - removed,
                        jobs = state.jobs.map { if (it.output in removedPaths && it.phase == Phase.COMPLETED) it.copy(phase = Phase.PAUSED, output = "", done = emptySet(), rendered = 0) else it },
                        alert = if (removed.size < targets.size) "部分文件删除失败，请重试" else state.alert) }
                    store.persist(); deleting = emptyList(); revision++
                } catch (error: CancellationException) { throw error }
                catch (error: Exception) { store.change { it.copy(alert = error.message ?: "删除失败") } }
                finally { deletingNow = false }
            }
        }) { Text(if (deletingNow) "正在删除" else "删除 ${deleting.size} 项", color = MaterialTheme.colorScheme.error) } },
        dismissButton = { TextButton(enabled = !deletingNow, onClick = { deleting = emptyList() }) { Text("取消") } })
    detail?.let { pdf -> ModalBottomSheet(onDismissRequest = { detail = null }) {
        Text(pdf.title, Modifier.padding(20.dp), style = MaterialTheme.typography.titleMedium)
        PDFPageImage(pdf.file, 0, Modifier.fillMaxWidth().heightIn(max = 480.dp), 600)
        Text(pdf.tags.joinToString(" · "), Modifier.padding(20.dp))
    } }
    reader?.let { pdf -> Dialog(onDismissRequest = { reader = null }, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Scaffold(topBar = { TopAppBar(title = { Text(pdf.title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
            navigationIcon = { IconButton(onClick = { reader = null }) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "返回") } }) }) { padding ->
            PDFReaderPages(pdf, Modifier.padding(padding).fillMaxSize()) { reader = null }
        }
    } }
}

@Composable private fun PDFRow(files: List<LocalPDF>, thumbnails: Boolean, card: @Composable (LocalPDF) -> Unit) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        files.forEach { pdf -> key(pdf.key) { Box(Modifier.weight(1f)) { card(pdf) } } }
        repeat((if (thumbnails) 3 else 1) - files.size) { Spacer(Modifier.weight(1f)) }
    }
}
