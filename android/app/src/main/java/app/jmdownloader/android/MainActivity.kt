package app.jmdownloader.android

import android.Manifest
import android.os.Build
import android.os.Bundle
import android.content.Intent
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.foundation.pager.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.platform.LocalContext
import androidx.core.content.FileProvider
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import coil.compose.SubcomposeAsyncImage
import kotlinx.coroutines.launch
import java.io.File

class MainActivity: ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?){super.onCreate(savedInstanceState);setContent{val store=(application as JMApplication).store;val state by store.state.collectAsStateWithLifecycle();JMTheme(state.settings){MainScreen(store,state)}}}
}
internal val LocalComicBrightness = staticCompositionLocalOf { 1f }
@Composable internal fun comicColorFilter(): androidx.compose.ui.graphics.ColorFilter? {
    val level = LocalComicBrightness.current
    return if (level == 1f) null else androidx.compose.ui.graphics.ColorFilter.colorMatrix(
        androidx.compose.ui.graphics.ColorMatrix(floatArrayOf(
            level,0f,0f,0f,0f, 0f,level,0f,0f,0f, 0f,0f,level,0f,0f, 0f,0f,0f,1f,0f)))
}
@Composable fun JMTheme(p: Settings, content: @Composable () -> Unit) {
    val dark = when(p.appearance) { "深色" -> true; "浅色" -> false; else -> isSystemInDarkTheme() }
    val ink = if (dark) Color.White else Color.Black
    val paper = if (dark) Color.Black else Color(0xFFF2F2F7)
    val surface = if (dark) Color(0xFF1C1C1E) else Color.White
    val colors = if (dark) darkColorScheme(primary = ink, onPrimary = paper, secondary = ink,
        onSecondary = paper, background = paper, surface = surface, onSurface = ink, onBackground = ink,
        surfaceTint = Color.Transparent) else lightColorScheme(primary = ink, onPrimary = paper, secondary = ink,
        onSecondary = paper, background = paper, surface = surface, onSurface = ink, onBackground = ink,
        surfaceTint = Color.Transparent)
    val brightness = if (!dark) 1f else when(p.brightness) { 1 -> .5f; 2 -> .7f; else -> 1f }
    MaterialTheme(colorScheme = colors) {
        CompositionLocalProvider(LocalComicBrightness provides brightness, content = content)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable fun MainScreen(store: AppStore,s: AppState){
    val scope = rememberCoroutineScope()
    val pages = Section.entries
    val pager = rememberPagerState(initialPage = Section.FAVORITES.ordinal, pageCount = { pages.size })
    var settings by rememberSaveable { mutableStateOf(false) }
    var cover by remember { mutableStateOf<Comic?>(null) }
    var authorSource by remember { mutableStateOf<Comic?>(null) }
    var preview by remember { mutableStateOf<Comic?>(null) }
    val pdfState = rememberLazyListState()
    val gridStates = Section.entries.associateWith { rememberLazyGridState() }
    val notifications=rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()){}
    LaunchedEffect(Unit){store.ready.await();if(Build.VERSION.SDK_INT>=33)notifications.launch(Manifest.permission.POST_NOTIFICATIONS)}
    if (settings) { SettingsScreen(store, s) { settings = false }; return }
    authorSource?.let { comic ->
        AuthorScreen(store, s, comic, onCover = { cover = it }, onPreview = { preview = it }) { authorSource = null }
        cover?.let { CoverDetails(it) { cover = null } }
        preview?.let { OnlineReaderDialog(store, it) { preview = null } }
        AppAlert(store, s)
        return
    }
    val selected = pages.getOrElse(pager.currentPage) { Section.FAVORITES }
    val f = s.feedback[selected] ?: Feedback()
    Scaffold(
        topBar = {
            Column {
                CenterAlignedTopAppBar(
                    title = { Text("JM downloader", Modifier.testTag("homeTitle").clickable { scope.launch { if (selected == Section.PDF) pdfState.animateScrollToItem(0) else gridStates.getValue(selected).animateScrollToItem(0) } }.padding(horizontal = 24.dp, vertical = 10.dp), fontWeight = FontWeight.Bold) },
                    actions = { IconButton(onClick = { settings = true }) { Icon(Icons.Outlined.Settings, "设置") } }
                )
                LibraryTabs(pager, pages) { page -> scope.launch { pager.animateScrollToPage(page) } }
            }
        },
        bottomBar = {
            if (selected == Section.FAVORITES || selected == Section.RECOMMENDATIONS) {
                Surface(
                    modifier = Modifier.navigationBarsPadding().padding(horizontal = 16.dp, vertical = 8.dp).fillMaxWidth(),
                    shape = RoundedCornerShape(32.dp), tonalElevation = 3.dp
                ) {
                    Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(if (f.busy && selected == Section.RECOMMENDATIONS) "正在搜索" else f.message, Modifier.weight(1f).padding(horizontal = 12.dp), textAlign = androidx.compose.ui.text.style.TextAlign.Center, maxLines = 1,
                            overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium)
                        if (f.busy && selected == Section.RECOMMENDATIONS) EstimatedSearchPercent(s.owner, s.searches[selected]?.query)
                        else if (f.busy) Text("${f.percent}%", style = MaterialTheme.typography.labelSmall)
                    }
                }
            }
        }
    ) { padding ->
        HorizontalPager(pager, Modifier.padding(padding).fillMaxSize(), key = { pages[it].name }) { index ->
            val section = pages[index]
            if (section == Section.PDF) PDFLibraryScreen(store, s, pdfState, onAuthor = { authorSource = it })
            else LibraryScreen(store, s, section, gridStates.getValue(section), active = pager.currentPage == index,
                onCover = { cover = it }, onAuthor = { authorSource = it }, onPreview = { preview = it })
        }
    }
    AppAlert(store, s)
    cover?.let { CoverDetails(it) { cover = null } }
    preview?.let { OnlineReaderDialog(store, it) { preview = null } }
}

@Composable
internal fun AppAlert(store: AppStore, state: AppState) {
    val message = state.alert ?: return
    val dismiss = { store.change { it.copy(alert = null) } }
    AlertDialog(onDismissRequest = dismiss, text = { Text(message) },
        confirmButton = { TextButton(onClick = dismiss) { Text("确认") } })
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun CoverDetails(comic: Comic, dismiss: () -> Unit) {
    ModalBottomSheet(onDismissRequest = dismiss) {
        Column(Modifier.verticalScroll(rememberScrollState()).fillMaxWidth().padding(20.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            BoxWithConstraints(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                var ratio by remember(comic.key) { mutableFloatStateOf(2f / 3f) }
                val width = minOf(maxWidth, 420.dp * ratio)
                SubcomposeAsyncImage(model = comic.cover.takeIf(String::isNotBlank), contentDescription = comic.title,
                    modifier = Modifier.width(width).aspectRatio(ratio).clip(RoundedCornerShape(18.dp)),
                    colorFilter = comicColorFilter(), contentScale = ContentScale.Fit,
                    onSuccess = {
                        val size = it.painter.intrinsicSize
                        if (size.width > 0 && size.height > 0) ratio = size.width / size.height
                    }, loading = { CoverPlaceholder() }, error = { CoverPlaceholder() })
            }
            Text(comic.title, style = MaterialTheme.typography.titleMedium)
            Text("${comic.platform.label} ${comic.id}", style = MaterialTheme.typography.bodySmall)
            if (comic.tags.isNotEmpty()) Text(comic.tags.joinToString(" · "))
        }
    }
}

@OptIn(ExperimentalFoundationApi::class,ExperimentalMaterial3Api::class)
@Composable fun LibraryScreen(store: AppStore,s: AppState,section: Section,listState: LazyGridState,active: Boolean,onCover: (Comic)->Unit,
    onAuthor: (Comic) -> Unit, onPreview: (Comic) -> Unit){
    var searchOpen by rememberSaveable(section){mutableStateOf(false)};var input by rememberSaveable(section){mutableStateOf("")};var menu by remember{mutableStateOf(false)};var filter by rememberSaveable{mutableStateOf("普通")};var folder by rememberSaveable{mutableStateOf("")};var folderMenu by remember{mutableStateOf(false)}
    var confirmation by remember{mutableStateOf<Comic?>(null)};var deleting by remember{mutableStateOf<DownloadTask?>(null)}
    val search=s.searches[section];val feedback=s.feedback[section]?:Feedback();val library=s.library;val downloaded=s.jobs.filter{it.owner==s.owner&&it.phase==Phase.COMPLETED}.map{it.comic.key}.toSet();val excluded=s.blacklistedKeys
    LaunchedEffect(active,s.owner){if(active&&s.owner.isNotEmpty()&&section!=Section.DOWNLOADS&&s.feedback[section]==null&&search==null)store.resumeLibrary(section)}
    fun request(c: Comic){if(c.key in excluded)confirmation=c else store.enqueue(c,false)}
    val categorized = when (section) {
        Section.FAVORITES -> s.settings.favoritesCategorized
        Section.RECOMMENDATIONS -> s.settings.recommendationsCategorized
        else -> false
    }
    var selecting by rememberSaveable(section, s.owner) { mutableStateOf("") }
    var selectedKeys by remember(section, s.owner) { mutableStateOf(emptySet<String>()) }
    fun closeSelection() { selecting = ""; selectedKeys = emptySet() }
    androidx.activity.compose.BackHandler(selecting.isNotEmpty()) { closeSelection() }
    var showDownloadedRecommendations by rememberSaveable(s.owner) { mutableStateOf(false) }
    val thumbnails = categorized || s.settings.thumbnails
    var expanded by rememberSaveable(section, s.owner) { mutableStateOf(arrayListOf<String>()) }
    var pasteCode by remember { mutableStateOf(false) }
    if (pasteCode && s.settings.downloadCodeEnabled) DownloadCodeImportDialog(store) { pasteCode = false }
    val rows = if (search != null) search.results else if (section == Section.FAVORITES) {
        library?.favorites.orEmpty().filter { c ->
            when (filter) {
                "已下载" -> c.key in downloaded
                else -> c.key !in downloaded && c.key !in library?.hidden.orEmpty()
            }
        }.filter { folder.isEmpty() || folder in it.folders }
    } else library?.recommendations.orEmpty().filter { showDownloadedRecommendations || it.key !in downloaded }
    val displayed = remember(rows, excluded, section, thumbnails, downloaded, s.settings.tagBlacklist, s.settings.titleBlacklist) {
        rows.distinctBy { it.key }.filterNot {
            it.key in excluded || TextMatch.blocked(it, s.settings) ||
                (section == Section.RECOMMENDATIONS && thumbnails && it.key in downloaded)
        }
    }
    val grouping = remember(section, s.owner) { OnlineComicCategories() }
    val groups = remember(displayed, categorized) { if (categorized) grouping.update(displayed) else emptyList() }
    val jobs = s.visibleJobs.associateBy { it.comic.key }
    fun menuFor(comic: Comic) = buildList {
        if (section == Section.DOWNLOADS) add("详细信息" to { onCover(comic) })
        add("查看作者信息" to { onAuthor(comic) })
        if (s.settings.onlinePreview) add("在线预览" to { onPreview(comic) })
    }
    Column {
        Row(Modifier.fillMaxWidth().padding(horizontal=12.dp),verticalAlignment=Alignment.CenterVertically){
            if(section==Section.DOWNLOADS){Text("漫画下载状态",Modifier.weight(1f),style=MaterialTheme.typography.titleMedium);Text("${s.visibleJobs.size} 个任务",style=MaterialTheme.typography.bodySmall)}
            else{TextButton(onClick={searchOpen=true;input=search?.query.orEmpty()}){Icon(Icons.Outlined.Search,null);Text("搜索")};if(section==Section.FAVORITES)Box{TextButton(onClick={folderMenu=true}){Icon(Icons.Outlined.FolderOpen,null);Text(if(folder.isEmpty())"收藏夹"else folder)};DropdownMenu(folderMenu,{folderMenu=false}){DropdownMenuItem(text={Text("全部收藏夹")},onClick={folder="";folderMenu=false});library?.favorites.orEmpty().flatMap{it.folders}.distinct().forEach{f->DropdownMenuItem(text={Text(f)},onClick={folder=f;folderMenu=false})}}};Spacer(Modifier.weight(1f))}
            Box{IconButton(onClick={menu=true}){Icon(Icons.Outlined.MoreHoriz,"更多")};DropdownMenu(menu,{menu=false}){
                DropdownMenuItem(text={Text(if (section == Section.DOWNLOADS) "选择任务" else "选择漫画")}, onClick={
                    menu = false; selectedKeys = emptySet(); selecting = if (section == Section.DOWNLOADS) "删除" else "下载"
                })
                if (section == Section.FAVORITES) DropdownMenuItem(text={Text("选择拉入黑名单")}, onClick={
                    menu = false; selectedKeys = emptySet(); selecting = "拉入黑名单"
                })
                if(section==Section.DOWNLOADS){DropdownMenuItem(text={Text("全部开始")},onClick={menu=false;store.startAll()});DropdownMenuItem(text={Text("全部暂停")},onClick={menu=false;store.pauseAll()})}
                else{DropdownMenuItem(text={Text("刷新")},onClick={menu=false;store.refresh(section)});if(section==Section.FAVORITES){listOf("已下载").forEach{f->DropdownMenuItem(text={Text(if(filter==f)"关闭查看$f"else"查看$f")},onClick={filter=if(filter==f)"普通"else f;menu=false})}}}
                if (section == Section.RECOMMENDATIONS && !thumbnails) DropdownMenuItem(text = { Text(if (showDownloadedRecommendations) "隐藏已下载" else "查看已下载") }, onClick = { showDownloadedRecommendations = !showDownloadedRecommendations; menu = false })
                if (section != Section.DOWNLOADS) DropdownMenuItem(text = { Text("分类") },
                    leadingIcon = { Icon(if (categorized) Icons.Outlined.CheckCircle else Icons.Outlined.FolderOpen, null) },
                    onClick = {
                        menu = false
                        store.settings(if (section == Section.FAVORITES) s.settings.copy(favoritesCategorized = !categorized)
                            else s.settings.copy(recommendationsCategorized = !categorized))
                    })
                DropdownMenuItem(text = { Text("切换预览方式") }, enabled = !categorized, onClick = {
                    menu = false
                    store.settings(s.settings.copy(thumbnails = !thumbnails))
                })
                if (section == Section.DOWNLOADS && s.settings.downloadCodeEnabled) DropdownMenuItem(text = { Text("粘贴下载码") }, onClick = { menu = false; pasteCode = true })
            }}
        }
        if(search!=null)Row(Modifier.padding(horizontal=20.dp),verticalAlignment=Alignment.CenterVertically){Text("搜索：${search.query}",Modifier.weight(1f),maxLines=1,overflow=TextOverflow.Ellipsis);TextButton(onClick={store.clearSearch(section)}){Text("返回${if(section==Section.FAVORITES)"收藏"else"推荐"}")}}
        if(section==Section.DOWNLOADS)Row(Modifier.fillMaxWidth().padding(horizontal=12.dp)){TextButton(onClick={store.startAll()}){Icon(Icons.Outlined.PlayArrow,null);Text("全部开始")};Spacer(Modifier.weight(1f));TextButton(onClick={store.pauseAll()}){Icon(Icons.Outlined.Pause,null);Text("全部暂停")}}
        val selectables = if (section == Section.DOWNLOADS) s.visibleJobs.map { it.comic } else displayed
        var deleteBatch by remember { mutableStateOf(emptyList<String>()) }
        val toggle: (String) -> Unit = { key -> selectedKeys = if (key in selectedKeys) selectedKeys - key else selectedKeys + key }
        if (selecting.isNotEmpty()) {
            val chosen = selectables.filter { it.key in selectedKeys }
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = { selectedKeys = if (chosen.size == selectables.size) emptySet() else selectables.map { it.key }.toSet() }) {
                    Text(if (chosen.isNotEmpty() && chosen.size == selectables.size) "取消全选" else "全选")
                }
                Text("已选 ${chosen.size}", Modifier.weight(1f))
                TextButton(enabled = chosen.isNotEmpty(), onClick = {
                    when (selecting) {
                        "删除" -> deleteBatch = s.visibleJobs.filter { it.comic.key in selectedKeys }.map { it.id }
                        "下载" -> { store.enqueueBatch(chosen, s.owner); closeSelection() }
                        else -> { store.addToBlacklist(chosen); closeSelection() }
                    }
                }) { Text(selecting) }
                TextButton(onClick = { closeSelection() }) { Text("取消") }
            }
        }
        if (deleteBatch.isNotEmpty()) AlertDialog(onDismissRequest = { deleteBatch = emptyList() },
            title = { Text("删除所选任务？") }, confirmButton = { TextButton(onClick = {
                deleteBatch.forEach(store::delete); deleteBatch = emptyList(); closeSelection()
            }) { Text("删除") } }, dismissButton = { TextButton(onClick = { deleteBatch = emptyList() }) { Text("取消") } })
        if (searchOpen) {
            LibrarySearchField(input, { input = it }, "漫画名、JM 号或 #标签") {
                searchOpen = false
                store.search(section, input)
            }
        }
        val grid: @Composable () -> Unit = {
        LazyVerticalGrid(GridCells.Fixed(if (thumbnails) 3 else 1), Modifier.fillMaxSize().libraryTopFade(if (listState.firstVisibleItemIndex > 0) 36.dp else with(androidx.compose.ui.platform.LocalDensity.current) { listState.firstVisibleItemScrollOffset.toDp() }), state = listState,
            contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            if (section == Section.DOWNLOADS) {
                items(s.visibleJobs, key = { it.id }) { job ->
                    ComicCard(job.comic, job, thumbnails = thumbnails, selection = if (selecting.isEmpty()) null else job.comic.key in selectedKeys,
                        onCover = { if(selecting.isNotEmpty()) toggle(job.comic.key) else onCover(job.comic) },
                        action = {
                            when {
                                job.phase in activePhases -> store.pause(job.id)
                                job.phase == Phase.COMPLETED -> openPDF(store, job.output)
                                else -> request(job.comic)
                            }
                        }, menuItems = menuFor(job.comic) + listOf(
                            "拉入黑名单" to { store.addToBlacklist(job.comic) },
                            "删除任务及下载缓存" to { deleting = job }
                        ))
                }
            } else {
                val comicCell: @Composable (Comic) -> Unit = { comic ->
                    val job = jobs[comic.key]
                    ComicCard(comic, job, thumbnails = thumbnails, selection = if (selecting.isEmpty()) null else comic.key in selectedKeys,
                        onCover = { if (selecting.isNotEmpty()) toggle(comic.key) else onCover(comic) }, action = {
                        when {
                            job?.phase in activePhases -> job?.let { store.pause(it.id) }
                            job?.phase == Phase.COMPLETED -> openPDF(store, job.output)
                            else -> request(comic)
                        }
                    }, menuItems = buildList {
                        add("下载漫画" to { request(comic) })
                        addAll(menuFor(comic))
                        add("拉入黑名单" to { store.addToBlacklist(comic) })
                    })
                }
                if (categorized) {
                    groups.forEach { group ->
                        val open = group.id in expanded
                        item(key = "category:" + group.id, span = { GridItemSpan(maxLineSpan) }) {
                            Surface(onClick = {
                                expanded = ArrayList(if (open) expanded - group.id else expanded + group.id)
                            }, shape = RoundedCornerShape(18.dp)) {
                                Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 12.dp),
                                    verticalAlignment = Alignment.CenterVertically) {
                                    Icon(Icons.Outlined.FolderOpen, null)
                                    Text(group.title, Modifier.weight(1f).padding(horizontal = 12.dp))
                                    Text(group.comics.size.toString())
                                    Icon(if (open) Icons.Outlined.ExpandMore else Icons.Outlined.ChevronRight, if (open) "收起" else "展开")
                                }
                            }
                        }
                        if (open) items(group.comics, key = { it.key }) { comicCell(it) }
                    }
                } else items(displayed, key = { it.key }) { comicCell(it) }
                if (displayed.isEmpty()) item(span = { GridItemSpan(maxLineSpan) }) {
                    Column(Modifier.fillMaxWidth().padding(vertical = 32.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                        if (feedback.busy && section == Section.RECOMMENDATIONS) SearchArtwork()
                        else if (feedback.busy) CircularProgressIndicator(color = MaterialTheme.colorScheme.onSurface)
                        else Icon(if (feedback.network) Icons.Outlined.WifiOff else if (feedback.failure) Icons.Outlined.ErrorOutline
                            else Icons.AutoMirrored.Outlined.MenuBook, null, Modifier.size(44.dp), tint = MaterialTheme.colorScheme.onSurface)
                        Text(if (feedback.busy || feedback.failure || feedback.network) feedback.message
                             else if (s.owner.isEmpty()) "请先在设置中登录" else "这里还没有漫画", Modifier.padding(16.dp))
                        if (!feedback.busy && s.owner.isNotEmpty()) TextButton(onClick = { store.refresh(section) }) { Text("刷新") }
                    }
                }
                if (search?.more == true) {
                    item(key = "load-${search.page}", span = { GridItemSpan(maxLineSpan) }) {
                        if (active && !feedback.busy && !feedback.failure && !feedback.network && search.emptyBatches < 3) {
                            LaunchedEffect(search.page) { store.search(section, search.query, true) }
                        }
                        if (feedback.busy) Box(Modifier.fillMaxWidth().padding(12.dp), contentAlignment = Alignment.Center) {
                            CircularProgressIndicator(Modifier.size(24.dp), color = MaterialTheme.colorScheme.onSurface)
                        } else if (feedback.failure || feedback.network || search.emptyBatches >= 3) TextButton(onClick = { store.search(section, search.query, true) }) { Text(if(search.emptyBatches >= 3) "继续搜索" else "重试") }
                    }
                }
            }
        }
        }
        if (section == Section.DOWNLOADS) grid() else androidx.compose.material3.pulltorefresh.PullToRefreshBox(
            isRefreshing = feedback.busy && search == null, onRefresh = { if (!feedback.busy) store.refresh(section) },
            modifier = Modifier.fillMaxSize()) { grid() }
    }
    confirmation?.let{c->AlertDialog(onDismissRequest={confirmation=null},text={Text("是否下载该漫画？（该漫画已被排除）")},confirmButton={TextButton(onClick={confirmation=null;store.enqueue(c,true)}){Text("确认")}})}
    deleting?.let{job->AlertDialog(onDismissRequest={deleting=null},title={Text("删除任务？")},confirmButton={TextButton(onClick={deleting=null;store.delete(job.id)}){Text("确认",color=MaterialTheme.colorScheme.error)}})}
}

internal val activePhases = setOf(Phase.DOWNLOADING, Phase.EXPORTING, Phase.PREPARING, Phase.QUEUED)

@Composable
internal fun LibrarySearchField(value: String, change: (String) -> Unit, hint: String, submit: () -> Unit) {
    OutlinedTextField(value, change, modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp),
        placeholder = { Text(hint) }, leadingIcon = { Icon(Icons.Outlined.Search, null) },
        trailingIcon = { TextButton(onClick = submit) { Text("搜索") } }, singleLine = true,
        shape = RoundedCornerShape(50),
        colors = OutlinedTextFieldDefaults.colors(
            focusedBorderColor = MaterialTheme.colorScheme.onSurface,
            unfocusedBorderColor = MaterialTheme.colorScheme.onSurfaceVariant
        ))
}

@Composable
internal fun ComicCover(comic: Comic, modifier: Modifier, scale: ContentScale = ContentScale.Fit) {
    SubcomposeAsyncImage(model = comic.cover.takeIf(String::isNotEmpty), contentDescription = comic.title,
        modifier = modifier, contentScale = scale, colorFilter = comicColorFilter(), loading = { CoverPlaceholder() }, error = { CoverPlaceholder() })
}

@Composable
private fun CoverPlaceholder() {
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Icon(Icons.AutoMirrored.Outlined.MenuBook, null, Modifier.size(22.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun ComicCard(c: Comic, job: DownloadTask? = null, dim: Boolean = false, thumbnails: Boolean = false,
              onCover: () -> Unit, action: () -> Unit, menuItems: List<Pair<String, () -> Unit>>, selection: Boolean? = null) {
    var menu by remember { mutableStateOf(false) }
    val icon = when (job?.phase) {
        in activePhases -> Icons.Outlined.PauseCircle
        Phase.COMPLETED -> Icons.Outlined.PictureAsPdf
        Phase.PAUSED, Phase.FAILED -> Icons.Outlined.PlayCircle
        else -> Icons.Outlined.Download
    }
    val actionLabel = when {
        job == null -> "下载"
        job.phase in activePhases -> "暂停下载"
        job.phase == Phase.COMPLETED -> "查看 PDF"
        else -> "继续下载"
    }
    val ink = MaterialTheme.colorScheme.onSurface
    val progress = if(job?.phase == Phase.COMPLETED) 1f else job?.fraction ?: 0f
    Card(Modifier.fillMaxWidth().alpha(if (dim) 0.35f else 1f)
        .combinedClickable(onClick = onCover, onLongClick = { if (selection == null) menu = true }), shape = RoundedCornerShape(20.dp)) {
        if (thumbnails) {
            Box(Modifier.fillMaxWidth().aspectRatio(2f / 3f)) {
                ComicCover(c, Modifier.matchParentSize().padding(4.dp))
                if (selection != null) Icon(if (selection) Icons.Outlined.CheckCircle else Icons.Outlined.RadioButtonUnchecked, "选择", Modifier.align(Alignment.BottomEnd).padding(6.dp))
                else if (job != null) Surface(Modifier.align(Alignment.BottomEnd).padding(4.dp), shape = RoundedCornerShape(50)) {
                    Box(contentAlignment = Alignment.Center) {
                        if (job != null && job.phase != Phase.COMPLETED) {
                            CircularProgressIndicator(progress = { progress }, modifier = Modifier.size(36.dp), color = ink, strokeWidth = 2.dp)
                        }
                        IconButton(onClick = action, modifier = Modifier.size(40.dp)) { Icon(icon, actionLabel, tint = ink) }
                    }
                }
            }
        } else {
            Row(Modifier.padding(12.dp).heightIn(min = 76.dp), verticalAlignment = Alignment.CenterVertically) {
                ComicCover(c, Modifier.size(52.dp, 76.dp))
                Column(Modifier.weight(1f).padding(start = 12.dp)) {
                    Text(c.title, maxLines = 2, overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.SemiBold)
                    if (job != null) {
                        LinearProgressIndicator(progress = { progress }, modifier = Modifier.fillMaxWidth().padding(top = 8.dp),
                            color = ink, trackColor = ink.copy(alpha = 0.14f))
                        Row(Modifier.fillMaxWidth()) {
                            Text(job.phase.label, Modifier.weight(1f), style = MaterialTheme.typography.bodySmall)
                            Text(job.label, style = MaterialTheme.typography.bodySmall)
                        }
                    } else Text(c.reason.ifEmpty { "${c.platform.label} ${c.id}" }, maxLines = 1,
                        overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall)
                }
                if (selection == null) IconButton(onClick = action) { Icon(icon, actionLabel, tint = ink) }
                else Icon(if (selection) Icons.Outlined.CheckCircle else Icons.Outlined.RadioButtonUnchecked, "选择")
            }
        }
        DropdownMenu(menu, { menu = false }) {
            menuItems.forEach { (label, callback) ->
                DropdownMenuItem(text = { Text(label) }, onClick = { menu = false; callback() })
            }
        }
    }
}
fun openPDF(store: AppStore,path: String){try{val file=File(path);require(file.exists());val uri=FileProvider.getUriForFile(store.context,"${BuildConfig.APPLICATION_ID}.files",file);store.context.startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(uri,"application/pdf").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK))}catch(_:Exception){store.change{it.copy(alert="可在顶部的 PDF 预览中阅读已保存的漫画。")}}}
