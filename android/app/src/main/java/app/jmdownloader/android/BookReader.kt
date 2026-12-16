package app.jmdownloader.android

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.pager.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.*
import java.io.File

import android.graphics.Bitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.ColorMatrix
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import kotlin.math.*

/** Restrict image work to one page at a time and preserve the input page order. */
internal fun processPage(source:Bitmap, prefs:ReaderPrefs):Bitmap {
    if(!prefs.trim && !prefs.enhance) return source
    val w=source.width; val h=source.height
    if(w<4 || h<4) return source
    var left=0;var top=0;var right=w;var bottom=h
    val pixels=IntArray(w*h)
    source.getPixels(pixels,0,w,0,0,w,h)
    if(prefs.trim) {
        fun ink(index:Int):Boolean {
            val p=pixels[index]
            return p ushr 24 > 30 && ((p ushr 16 and 255)+(p ushr 8 and 255)+(p and 255))<714
        }
        while(top<h/4 && (0 until w).none { ink(top*w+it) })top++
        while(bottom>h*3/4 && (0 until w).none { ink((bottom-1)*w+it) })bottom--
        while(left<w/4 && (top until bottom).none { ink(it*w+left) })left++
        while(right>w*3/4 && (top until bottom).none { ink(it*w+right-1) })right--
        left=(left-3).coerceAtLeast(0);top=(top-3).coerceAtLeast(0)
        right=min(w,right+3);bottom=min(h,bottom+3)
    }
    if(prefs.enhance) {
        // Smooth near-uniform paper grain, sharpen larger strokes.
        var prev=pixels.copyOfRange(0,w)
        for(y in 1 until h-1) {
            val row=y*w
            var last=pixels[row]
            for(x in 1 until w-1) {
                val i=row+x
                val p=pixels[i]
                var value=p and -0x1000000
                for (shift in 0..16 step 8) {
                    val c=(p ushr shift) and 255
                    val mean=((last ushr shift and 255)+(pixels[i+1] ushr shift and 255)+
                        (prev[x] ushr shift and 255)+(pixels[i+w] ushr shift and 255))/4
                    val result=if(abs(c-mean)<8) (mean+c)/2 else (c+(c-mean)/3).coerceIn(0,255)
                    value=value or (result shl shift)
                }
                last=p;prev[x]=p;pixels[i]=value
            }
        }
    }
    return Bitmap.createBitmap(pixels,top*w+left,w,right-left,bottom-top,Bitmap.Config.ARGB_8888)
}

@Composable internal fun readerFilter(p:ReaderPrefs):ColorFilter {
    val k=LocalComicBrightness.current*p.contrast
    val b=128f*(1-p.contrast)*LocalComicBrightness.current
    return ColorFilter.colorMatrix(ColorMatrix(floatArrayOf(k,0f,0f,0f,b, 0f,k,0f,0f,b, 0f,0f,k,0f,b, 0f,0f,0f,1f,0f)))
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable internal fun BookReader(store:AppStore,key:String,title:String,count:Int,initial:Int,
    onBack:()->Unit, pageContent:@Composable (Int,Modifier,Boolean,ReaderPrefs)->Unit) {
    val state by store.state.collectAsState()
    val prefs=state.shelf.reader
    var index by rememberSaveable(key){mutableIntStateOf(initial.coerceIn(0,count-1))}
    var chrome by rememberSaveable {mutableStateOf(true)}
    var menu by remember {mutableStateOf(false)}
    var panel by remember {mutableStateOf("")}
    var auto by remember {mutableStateOf(false)}
    var target by remember {mutableIntStateOf(-1)}
    var scrub by remember {mutableIntStateOf(-1)}
    val landscape=LocalConfiguration.current.orientation==android.content.res.Configuration.ORIENTATION_LANDSCAPE
    val spread=landscape && prefs.spread
    val step=if(spread) 2 else 1
    val window=(LocalView.current.parent as? DialogWindowProvider)?.window
    val lifecycle=LocalLifecycleOwner.current
    val privateReading by rememberUpdatedState(prefs.incognito)
    fun save(seconds:Long=0) {
        if(privateReading || index !in 2 until count) return
        store.editTransfer { it.visited(key,index,seconds) }
    }
    DisposableEffect(window,chrome){
        val bars=window?.let{ WindowCompat.getInsetsController(it,it.decorView) }
        if(!chrome) bars?.hide(WindowInsetsCompat.Type.systemBars())
        onDispose { bars?.show(WindowInsetsCompat.Type.systemBars()) }
    }
    LaunchedEffect(key,lifecycle,prefs.incognito){
        lifecycle.lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED){
            if(!prefs.incognito) {
                var last=android.os.SystemClock.elapsedRealtime()
                try { while(true){delay(15000);val now=android.os.SystemClock.elapsedRealtime(); save((now-last)/1000);last=now} }
                finally { save((android.os.SystemClock.elapsedRealtime()-last)/1000) }
            }
        }
    }
    DisposableEffect(key){onDispose{ save() }}
    BackHandler { if(!chrome) chrome=true else onBack() }
    fun edit(p:ReaderPrefs){store.editShelf { it.copy(reader=p) }}
    val notes=state.transfer.reading[key]?.notes.orEmpty()
    Scaffold(containerColor=MaterialTheme.colorScheme.surface, contentWindowInsets=WindowInsets(0),
        topBar={ if(chrome) TopAppBar(
            navigationIcon={IconButton(onBack){Icon(Icons.AutoMirrored.Outlined.ArrowBack,tr("返回"))}},
            title={Column{Text(title,maxLines=1,overflow=TextOverflow.Ellipsis,style=MaterialTheme.typography.titleMedium)
                Text("${index+1} / $count",style=MaterialTheme.typography.labelMedium,color=MaterialTheme.colorScheme.primary)}},
            actions={Box {
                IconButton({menu=true}){Icon(Icons.Outlined.MoreVert,tr("更多"))}
                DropdownMenu(menu,{menu=false}){
                    DropdownMenuItem(text={Text(tr("页数记忆"))},leadingIcon={Icon(if(state.transfer.rememberPage) Icons.Outlined.CheckCircle else Icons.Outlined.RadioButtonUnchecked,null)},
                        onClick={menu=false;store.editTransfer { it.copy(rememberPage=!it.rememberPage) }})
                    for((name,icon) in listOf("页数定位" to Icons.Outlined.Numbers,"书签" to Icons.Outlined.Bookmarks,
                        "阅读设置" to Icons.Outlined.Tune,"沉浸式阅读" to Icons.Outlined.Fullscreen)) {
                        DropdownMenuItem(text={Text(tr(name))},leadingIcon={Icon(icon,null)},onClick={menu=false
                            if(name=="沉浸式阅读")chrome=false else {auto=false;panel=name}})
                    }
                    if(prefs.mode==0)DropdownMenuItem(text={Text(tr(if(auto)"暂停滚动" else "自动滚动"))},
                        leadingIcon={Icon(if(auto) Icons.Outlined.Pause else Icons.Outlined.PlayArrow,null)},onClick={menu=false;auto=!auto})
                    HorizontalDivider()
                    DropdownMenuItem(text={Text(tr("关闭阅读"))},leadingIcon={Icon(Icons.Outlined.Close,null)},onClick=onBack)
                }
            }}) }
    ){padding->
        val screen=Modifier.padding(padding).fillMaxSize().then(if(chrome)Modifier.navigationBarsPadding() else Modifier)
        Box(screen.pointerInput(chrome){detectTapGestures(onDoubleTap={p->
            if(p.x in size.width*.22f..size.width*.78f && p.y in size.height*.24f..size.height*.76f) chrome=!chrome
        })}){
            key(prefs.mode,step) {
                val rows=(count+step-1)/step
                val first=remember {index/step}
                val row:@Composable (Int,Boolean)->Unit={ i, fit->
                    Row(if(fit) Modifier.fillMaxSize() else Modifier.fillMaxWidth(),verticalAlignment=Alignment.Top) {
                        val left=i*step
                        for(offset in 0 until step) {
                            val n=left+if(prefs.mode==2 && left+1<count) step-offset-1 else offset
                            if(n<count) pageContent(n,Modifier.weight(1f),fit,prefs)
                            else Spacer(Modifier.weight(1f))
                        }
                    }
                }
                if(prefs.mode==0) {
                    val list=rememberLazyListState(first)
                    LaunchedEffect(list){snapshotFlow { list.dominantPage() }.collect { page ->
                        if(page!=null && page!=index/step && target<0)index=page*step
                    }}
                    LaunchedEffect(target){if(target>=0){list.scrollToItem(target/step);index=target;target=-1}}
                    val density=LocalDensity.current.density
                    LaunchedEffect(auto,prefs.speed,menu){
                        if(auto && !menu) lifecycle.lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED){
                            try {var t=withFrameNanos { it };while(isActive) {
                                val now=withFrameNanos { it }
                                if(!list.canScrollForward){auto=false;break}
                                list.scrollBy((now-t).coerceAtMost(100000000L)*prefs.speed*density/1e9f);t=now
                            }} finally {auto=false}
                        }
                    }
                    LazyColumn(Modifier.fillMaxSize().libraryTopFade(if(chrome) 22.dp else 0.dp).testTag("pdfContinuousReader"),state=list){
                        items(rows) { row(it,false) }
                    }
                }else{
                    val pager=rememberPagerState(first){rows}
                    LaunchedEffect(pager){snapshotFlow{pager.settledPage}.collect{if(it!=index/step && target<0) index=it*step}}
                    LaunchedEffect(target){if(target>=0){pager.scrollToPage(target/step);index=target;target=-1}}
                    HorizontalPager(pager, Modifier.fillMaxSize(),reverseLayout=prefs.mode==2){row(it,true)}
                }
            }
            if(chrome) DismissStrip(onBack)
            if(prefs.scrub && count>1) {
                Box(Modifier.align(Alignment.CenterEnd).width(32.dp).fillMaxHeight(.88f).pointerInput(count) {
                    fun number(y:Float)=(y/size.height*count).toInt().coerceIn(0,count-1)
                    detectDragGesturesAfterLongPress(onDragStart={auto=false;scrub=number(it.y)},
                        onDragCancel={scrub=-1},onDragEnd={target=scrub;scrub=-1}){change,_->change.consume();scrub=number(change.position.y)}
                })
                if(scrub>=0) Surface(Modifier.align(Alignment.CenterEnd).padding(end=44.dp).width(140.dp),shape=MaterialTheme.shapes.large,tonalElevation=8.dp,shadowElevation=4.dp){
                    Column(Modifier.padding(12.dp),horizontalAlignment=Alignment.CenterHorizontally){
                        pageContent(scrub,Modifier.fillMaxWidth().height(152.dp),true,prefs)
                        Text("${scrub+1} / $count",Modifier.padding(top=8.dp),maxLines=1,style=MaterialTheme.typography.labelLarge)
                    }
                }
            }
            if(auto) FilledTonalIconButton({auto=false},Modifier.align(Alignment.BottomCenter).padding(18.dp)){Icon(Icons.Outlined.Pause,tr("暂停滚动"))}
        }
    }
    if(panel.isNotEmpty())ModalBottomSheet(onDismissRequest={panel=""}){
        Text(tr(panel),Modifier.padding(horizontal=24.dp,vertical=8.dp),style=MaterialTheme.typography.titleLarge)
        when(panel){
            "页数定位" -> {
                val pages=rememberLazyListState(index)
                LazyColumn(Modifier.heightIn(max=420.dp),state=pages){items(count){n->
                    ListItem(headlineContent={Text("${n+1} / $count")},leadingContent={if(n==index)Icon(Icons.Outlined.Check,null)},
                        trailingContent={if(n in notes) Icon(Icons.Outlined.Bookmark,null)}, modifier=Modifier.clickable{target=n;panel=""})
                }}
            }
            "书签" -> {
                var note by remember(index){mutableStateOf(notes[index].orEmpty())}
                OutlinedTextField(note,{note=it.take(300)},Modifier.fillMaxWidth().padding(horizontal=20.dp),label={Text(tr("书签备注"))},placeholder={Text("${index+1} / $count")})
                Button({store.editTransfer{it.withBookmark(key,index,note.trim())};panel=""}, Modifier.padding(horizontal=20.dp,vertical=8.dp)){
                    Text(tr(if(index in notes)"保存" else "添加书签"))
                }
                LazyColumn(Modifier.heightIn(max=360.dp)){items(notes.keys.filter{it in 0 until count}.sorted()){n->
                    ListItem(headlineContent={Text(notes[n].orEmpty().ifBlank{"${n+1} / $count"})},leadingContent={Text("${n+1}")},
                        trailingContent={IconButton({store.editTransfer{it.withBookmark(key,n,null)}}){Icon(Icons.Outlined.DeleteOutline,tr("删除书签"))}},
                        modifier=Modifier.clickable{target=n;panel=""})
                }}
            }
            else -> Column(Modifier.padding(horizontal=22.dp).verticalScroll(rememberScrollState())) {
                listOf("连续滚动","从左向右","从右向左").forEachIndexed { i,name->
                    Row(Modifier.fillMaxWidth().clickable{edit(prefs.copy(mode=i))},verticalAlignment=Alignment.CenterVertically){
                        RadioButton(prefs.mode==i,{edit(prefs.copy(mode=i))});Text(tr(name))
                    }
                }
                SettingSwitch("横屏双页",prefs.spread){edit(prefs.copy(spread=it))}
                SettingSwitch("长按右侧滑动选页",prefs.scrub){edit(prefs.copy(scrub=it))}
                SettingSwitch("自动去白边",prefs.trim){edit(prefs.copy(trim=it))}
                SettingSwitch("降噪与锐化",prefs.enhance){edit(prefs.copy(enhance=it))}
                SettingSwitch("隐私阅读",prefs.incognito){edit(prefs.copy(incognito=it))}
                Text(tr("对比度"));Slider(prefs.contrast,{edit(prefs.copy(contrast=it))},valueRange=.6f..1.6f)
                Text(tr("自动滚动速度"));Slider(prefs.speed,{edit(prefs.copy(speed=it))},valueRange=10f..200f)
                TextButton({edit(ReaderPrefs(incognito=prefs.incognito))}){Text(tr("重置"))}
            }
        }
    }
}
internal fun LazyListState.dominantPage():Int? {
    val layout=layoutInfo
    if(!canScrollForward && canScrollBackward)return layout.visibleItemsInfo.lastOrNull()?.index
    return layout.visibleItemsInfo.maxByOrNull {
        minOf(it.offset+it.size,layout.viewportEndOffset)-maxOf(it.offset,layout.viewportStartOffset)
    }?.index
}

