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

import android.text.format.Formatter
import java.text.DateFormat
import java.util.Date

@Composable internal fun ShelfLine(pdf:LocalPDF, caption:String, click:()->Unit, action:@Composable ()->Unit={}) {
    ListItem(headlineContent={Text(pdf.title,maxLines=2,overflow=TextOverflow.Ellipsis)},supportingContent={Text(caption)},
        leadingContent={PDFPageImage(pdf.file,pdf.coverIndex,Modifier.size(44.dp,64.dp).clip(MaterialTheme.shapes.small),132,ContentScale.Crop)},
        trailingContent=action,modifier=Modifier.clickable(onClick=click))
}

@Composable internal fun ShelfHeader(name:String, count:Int, expanded:Boolean, click:()->Unit) {
    Surface(onClick=click,shape=MaterialTheme.shapes.large,color=MaterialTheme.colorScheme.secondaryContainer) {
        Row(Modifier.fillMaxWidth().padding(16.dp),verticalAlignment=Alignment.CenterVertically){
            Icon(Icons.Outlined.History,null)
            Text(tr(name),Modifier.weight(1f).padding(horizontal=12.dp),fontWeight=FontWeight.SemiBold)
            Text(count.toString());Icon(if(expanded)Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,null)
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable internal fun ShelfPanel(store:AppStore,s:AppState,kind:String,all:List<LocalPDF>,visible:List<LocalPDF>,
    selection:List<LocalPDF>,filter:BookFilter,onFilter:(BookFilter)->Unit,open:(LocalPDF,Int)->Unit,
    onDelete:(List<LocalPDF>)->Unit,refresh:()->Unit,close:()->Unit) {
    val activity=androidx.activity.compose.LocalActivity.current as MainActivity
    val scope=rememberCoroutineScope()
    var error by remember {mutableStateOf("")}
    var busy by remember {mutableStateOf(false)}
    fun work(task:suspend ()->Unit) {
        if(busy)return
        busy=true
        scope.launch { try{task()}catch(e:CancellationException){throw e}catch(e:Exception){error=e.message.orEmpty()}finally{busy=false} }
    }
    var name by remember {mutableStateOf("")}
    var selectedGroup by remember {mutableStateOf("")}
    val book=selection.firstOrNull()
    var trash by remember { mutableStateOf<List<File>>(emptyList()) }
    var permanent by remember {mutableStateOf<File?>(null)}
    var duplicates by remember {mutableStateOf<List<List<LocalPDF>>>(emptyList())}
    val bin=remember{ShelfTrash(store.pdfRoot)}
    var authorized by remember {mutableStateOf(false)}
    val inShelf=all.filterNot{it.key in s.shelf.privateKeys}
    val history=visible.mapNotNull { pdf->s.transfer.visit(pdf)?.takeIf{(it.page?:-1)>=2}?.let{pdf to it} }.sortedByDescending{it.second.date}
    LaunchedEffect(kind) {
        when(kind){
            "私密合集","添加至私密合集","移出私密合集" -> activity.verifyUser(tr("验证身份")){ ok->
                if(!ok){store.change{it.copy(alert="无法验证身份")};close()}
                else if(kind=="私密合集") authorized=true
                else {store.editShelf{data->val keys=selection.map{it.key}.toSet()
                    data.copy(privateKeys=if(kind=="添加至私密合集")data.privateKeys+keys else data.privateKeys-keys)};close()}
            }
            "回收站与清理" -> work { trash=withContext(Dispatchers.IO){bin.contents()} }
            "检查重复文件" -> work { duplicates=duplicateGroups(visible) }
        }
    }
    fun remove(file:File,restore:Boolean) = work {
        val result=withContext(Dispatchers.IO){bin.take(file,restore)}
        if(result!=null) {
            store.change { state -> state.copy(jobs=state.jobs.map { j->
                if(j.output==result.path && j.phase==Phase.PAUSED)j.copy(phase=Phase.COMPLETED) else j
            }) };store.persist()
        }
        trash=trash-file;refresh()
    }
    fun read(pdf:LocalPDF){open(pdf,s.transfer.initial(pdf))}
    ModalBottomSheet(onDismissRequest=close,sheetState=rememberModalBottomSheetState(skipPartiallyExpanded=true)) {
        Row(Modifier.fillMaxWidth().padding(start=22.dp,end=12.dp),verticalAlignment=Alignment.CenterVertically) {
            Text(tr(kind),Modifier.weight(1f),style=MaterialTheme.typography.titleLarge)
            IconButton(close){Icon(Icons.Outlined.Close,tr("关闭"))}
        }
        if(busy)LinearProgressIndicator(Modifier.fillMaxWidth())
        if(error.isNotEmpty())Text(error,Modifier.padding(16.dp),color=MaterialTheme.colorScheme.error)
        when(kind){
            "阅读历史" -> LazyColumn(Modifier.fillMaxWidth().heightIn(max=560.dp)){
                item { Row(Modifier.fillMaxWidth().padding(horizontal=14.dp),verticalAlignment=Alignment.CenterVertically) {
                    Text("${history.size}",Modifier.weight(1f))
                    TextButton({store.editTransfer{it.clearHistory(history.map{row->it.recordKey(row.first)}.toSet())}},enabled=history.isNotEmpty()){Text(tr("清空历史"))}
                }}
                val grouped=history.groupBy{DateFormat.getDateInstance().format(Date(((it.second.date+978307200)*1000).toLong()))}
                grouped.forEach{(date,rows)->
                    item{Text(date,Modifier.padding(16.dp),style=MaterialTheme.typography.labelLarge,color=MaterialTheme.colorScheme.primary)}
                    items(rows){(pdf,r)->
                        val page=r.page?:0
                        ShelfLine(pdf,if(readStatus(page,pdf.pages)==ReadStatus.DONE)tr("已读完") else "${page+1} / ${pdf.pages}",{open(pdf,page)}) {
                            Row{
                                IconButton({store.editTransfer{it.visited(pdf.key,pdf.pages-1)}}){Icon(Icons.Outlined.DoneAll,tr("标为已读"))}
                                IconButton({store.editTransfer{it.clearHistory(setOf(it.recordKey(pdf)))}}){Icon(Icons.Outlined.Close,tr("移除"))}
                            }
                        }
                    }
                }
            }
            "阅读统计" -> {
                var monthly by remember{mutableStateOf(true)}
                val month=java.time.YearMonth.now()
                val stats=history.filter{(_,v)->!monthly || v.monthlySeconds.containsKey(month.toString()) ||
                    java.time.YearMonth.from(java.time.Instant.ofEpochMilli(((v.date+978307200)*1000).toLong()).atZone(java.time.ZoneId.systemDefault()))==month}
                val total=stats.sumOf{(_,r)-> if(monthly)r.monthlySeconds[month.toString()]?:0L else r.monthlySeconds.values.sum()}
                val tags=stats.flatMap{it.first.tags}.groupingBy{it}.eachCount().entries.sortedByDescending{it.value}.take(10)
                LazyColumn(Modifier.fillMaxWidth()){
                    item{Row(Modifier.padding(horizontal=16.dp),horizontalArrangement=Arrangement.spacedBy(8.dp)){
                        FilterChip(monthly,{monthly=true},{Text(tr("本月"))})
                        FilterChip(!monthly,{monthly=false},{Text(tr("全部"))})
                    }}
                    item{ListItem(headlineContent={Text(tr("阅读时长"))},trailingContent={Text("${total/60} min")})}
                    item{ListItem(headlineContent={Text(tr("读过的漫画"))},trailingContent={Text("${stats.size}")})}
                    item{ListItem(headlineContent={Text(tr("已读完"))},trailingContent={Text("${stats.count{readStatus(it.second.page,it.first.pages)==ReadStatus.DONE}}")})}
                    item{Text(tr("常读标签"),Modifier.padding(16.dp),color=MaterialTheme.colorScheme.primary)}
                    items(tags){entry->ListItem(headlineContent={Text(entry.key)},trailingContent={Text(entry.value.toString())})}
                }
            }
            "高级筛选" -> {
                var f by remember{mutableStateOf(filter)}
                Column(Modifier.padding(horizontal=20.dp).verticalScroll(rememberScrollState()),verticalArrangement=Arrangement.spacedBy(10.dp)){
                    Row(Modifier.horizontalScroll(rememberScrollState()),horizontalArrangement=Arrangement.spacedBy(6.dp)){
                        ReadStatus.entries.forEach{v->FilterChip(f.status==v,{f=f.copy(status=if(f.status==v)null else v)},{Text(tr(v.label))})}
                    }
                    Row(horizontalArrangement=Arrangement.spacedBy(8.dp)){
                        Platform.entries.forEach{v->FilterChip(f.platform==v,{f=f.copy(platform=if(f.platform==v)null else v)},{Text(tr(v.label))})}
                    }
                    OutlinedTextField(f.writer,{f=f.copy(writer=it)},Modifier.fillMaxWidth(),label={Text(tr("作者"))})
                    OutlinedTextField(f.language,{f=f.copy(language=it)},Modifier.fillMaxWidth(),label={Text(tr("语言"))})
                    Row(horizontalArrangement=Arrangement.spacedBy(8.dp)){
                        OutlinedTextField(f.minMB,{f=f.copy(minMB=it.take(10))},Modifier.weight(1f),label={Text(tr("最小值")+" (MB)")})
                        OutlinedTextField(f.maxMB,{f=f.copy(maxMB=it.take(10))},Modifier.weight(1f),label={Text(tr("最大值")+" (MB)")})
                    }
                    OutlinedTextField(f.include,{f=f.copy(include=it)},Modifier.fillMaxWidth(),label={Text(tr("同时包含"))})
                    OutlinedTextField(f.exclude,{f=f.copy(exclude=it)},Modifier.fillMaxWidth(),label={Text(tr("排除标签"))})
                    Row(horizontalArrangement=Arrangement.spacedBy(8.dp)){
                        OutlinedTextField(f.min,{f=f.copy(min=it.filter(Char::isDigit).take(6))},Modifier.weight(1f),label={Text(tr("最少页数"))})
                        OutlinedTextField(f.max,{f=f.copy(max=it.filter(Char::isDigit).take(6))},Modifier.weight(1f),label={Text(tr("最多页数"))})
                    }
                    Row{TextButton({onFilter(BookFilter());close()}){Text(tr("重置"))}; Spacer(Modifier.weight(1f));Button({onFilter(f);close()}){Text(tr("应用"))}}
                }
            }
            "编辑漫画信息" -> if(book!=null) {
                val original=all.firstOrNull{it.key==book.key}?:book
                val initial=s.shelf.metadata[book.key]?:original.info()
                var info by remember{mutableStateOf(initial)}
                var tags by remember{mutableStateOf(info.tags.joinToString(", "))}
                Column(Modifier.padding(horizontal=20.dp).verticalScroll(rememberScrollState()),verticalArrangement=Arrangement.spacedBy(8.dp)){
                    Row(verticalAlignment=Alignment.CenterVertically){
                        PDFPageImage(original.file,info.cover.coerceIn(0,original.pages-1),Modifier.size(64.dp,92.dp),200)
                        Column(Modifier.weight(1f).padding(start=14.dp)){
                            Text(tr("封面")+" · "+(info.cover+1)+" / "+original.pages)
                            if(original.pages>1)Slider(info.cover.toFloat(),{info=info.copy(cover=it.toInt())},valueRange=0f..(original.pages-1).toFloat())
                        }
                    }
                    OutlinedTextField(info.title,{info=info.copy(title=it)},Modifier.fillMaxWidth(),label={Text(tr("标题"))})
                    OutlinedTextField(info.writer,{info=info.copy(writer=it)},Modifier.fillMaxWidth(),label={Text(tr("作者"))})
                    OutlinedTextField(info.series,{info=info.copy(series=it)},Modifier.fillMaxWidth(),label={Text(tr("系列"))})
                    OutlinedTextField(tags,{tags=it},Modifier.fillMaxWidth(),label={Text(tr("多个标签用逗号分隔"))})
                    Text(tr("只修改书库中的显示信息，源 PDF 不变。"),style=MaterialTheme.typography.bodySmall)
                    Row{TextButton({store.editShelf{it.copy(metadata=it.metadata-book.key)};close()}){Text(tr("恢复原始信息"))};Spacer(Modifier.weight(1f))
                        Button({val updated=info.copy(tags=tags.split(',', '，').map(String::trim).filter(String::isNotBlank))
                            store.editShelf{it.copy(metadata=it.metadata+(book.key to updated))};close()}){Text(tr("保存"))}}
                }
            }
            "漫画合集","加入合集","智能分组" -> {
                val add=kind=="加入合集"
                val smart=kind=="智能分组"
                var mode by remember{mutableIntStateOf(0)}
                val groups=if(smart)visible.groupBy{it.smartGroup(s.shelf.metadata[it.key],mode)}.filter{it.key.isNotBlank()&&(mode==2||it.value.size>1)}
                    else s.transfer.collections.mapValues{(_,ids)->visible.filter{it.markKey in ids||it.key in ids}}
                fun update(label:String){
                    if(label.isBlank())return
                    store.editTransfer{t->
                        val ids=selection.map{it.markKey}.toSet()
                        val old=t.collections[label].orEmpty()
                        val next=if(old.containsAll(ids) && label in t.collections && add)old-ids else old+ids
                        t.copy(collections=t.collections+(label to next))
                    }
                }
                LazyColumn(Modifier.fillMaxWidth().heightIn(max=550.dp)){
                    if(smart)item{
                        Row(Modifier.padding(horizontal=16.dp),horizontalArrangement=Arrangement.spacedBy(8.dp)){
                            listOf("系列","版本","作者").forEachIndexed {i,v-> FilterChip(mode==i,{mode=i;selectedGroup=""},{Text(tr(v))})}
                        }
                    }
                    if(!smart)item{Row(Modifier.padding(12.dp),verticalAlignment=Alignment.CenterVertically){
                        OutlinedTextField(name,{name=it.take(120)},Modifier.weight(1f),label={Text(tr("新建合集"))})
                        IconButton({update(name.trim());name=""},enabled=name.isNotBlank() && name.trim() !in groups){Icon(Icons.Outlined.Add,tr("添加"))}
                    }}
                    if(groups.isEmpty())item{Text(tr("暂无匹配分组"),Modifier.padding(20.dp))}
                    groups.forEach{(label,books)->
                        item{ListItem(headlineContent={Text(tr(label))},leadingContent={
                            Icon(if(add && books.containsAll(selection))Icons.Outlined.CheckCircle else Icons.Outlined.FolderOpen,null)},
                            trailingContent={Row(verticalAlignment=Alignment.CenterVertically){
                                Text("${books.size}")
                                if(!add&&!smart)IconButton({store.editTransfer{it.copy(collections=it.collections-label)}}){Icon(Icons.Outlined.RemoveCircleOutline,tr("移除合集"))}
                            }},modifier=Modifier.clickable{if(add)update(label) else selectedGroup=if(label==selectedGroup)"" else label})}
                        if(label==selectedGroup)items(books){pdf->ShelfLine(pdf,"${pdf.pages}",{read(pdf)})}
                    }
                }
            }
            "私密合集" -> if(authorized) {
                val hidden=all.filter{it.key in s.shelf.privateKeys}
                LazyColumn {
                    item{Text(tr("仅在应用内隐藏，文件管理器中的 PDF 未加密。"),Modifier.padding(16.dp))}
                    items(hidden){pdf->ShelfLine(pdf,pdf.file.name,{read(pdf)}){
                        IconButton({store.editShelf{it.copy(privateKeys=it.privateKeys-pdf.key)}}){Icon(Icons.Outlined.LockOpen,tr("移出私密合集"))}
                    }}
                }
            }
            "回收站与清理" -> LazyColumn{
                item { Text(tr(if(trash.isEmpty()&&!busy)"回收站为空" else "回收站 · 保留 30 天"),Modifier.padding(18.dp)) }
                items(trash){file->ListItem(headlineContent={Text(file.name,maxLines=2,overflow=TextOverflow.Ellipsis)},
                    trailingContent={Row{TextButton({remove(file,true)}){Text(tr("恢复"))};IconButton({permanent=file}){Icon(Icons.Outlined.DeleteForever,tr("永久删除"))}}})}
            }
            "检查重复文件" -> LazyColumn{
                if(duplicates.isEmpty()&&!busy)item{Text(tr("没有重复文件"),Modifier.padding(20.dp))}
                duplicates.forEach{group->
                    item{Text(tr("内容完全相同"),Modifier.padding(16.dp),color=MaterialTheme.colorScheme.primary)}
                    items(group){pdf->ShelfLine(pdf,pdf.key,{read(pdf)}){IconButton({onDelete(listOf(pdf))}){Icon(Icons.Outlined.Delete,tr("移入回收站"))}}}
                }
            }
            "补全缺失信息" -> {
                var result by remember{mutableStateOf("")}
                Text(result.ifBlank{tr("从已登录的平台查询缺失的标题、作者和标签？")},Modifier.padding(18.dp))
                Button({work {
                    val changes=withContext(Dispatchers.IO) {
                        val updates=mutableMapOf<String,BookInfo>()
                        for(pdf in inShelf.filter{it.id.isNotEmpty()}) {
                            ensureActive()
                            val old=s.shelf.metadata[pdf.key]?:pdf.info()
                            if(old.writer.isNotBlank()&&old.tags.isNotEmpty()&&old.title.isNotBlank())continue
                            val c=pdf.comic()
                            val owner=store.ownerFor(c)
                            if(owner.isBlank())continue
                            try{
                                val api=store.api(owner)
                                val detail=api.detail(c)
                                val by=if(old.writer.isBlank())api.authors(detail).joinToString(", ") else old.writer
                                updates[pdf.key]=old.copy(title=if(pdf.key !in s.shelf.metadata)detail.title else old.title,
                                    writer=by,tags=old.tags.ifEmpty{detail.tags})
                            }catch(e:CancellationException){throw e}catch(_:Exception){}
                        }
                        updates
                    }
                    store.editShelf {it.copy(metadata=it.metadata+changes)}
                    result="${changes.size} / ${inShelf.size}"
                }},Modifier.padding(16.dp),enabled=!busy){Text(tr("补全缺失信息"))}
            }
        }
        Spacer(Modifier.height(18.dp))
    }
    permanent?.let {file->AlertDialog(onDismissRequest={permanent=null},title={Text(tr("永久删除？"))},text={Text(file.name)},
        confirmButton={TextButton({permanent=null;remove(file,false)}){Text(tr("永久删除"))}},dismissButton={TextButton({permanent=null}){Text(tr("取消"))}})}
}

