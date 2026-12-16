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

import android.graphics.BitmapFactory
import androidx.compose.ui.graphics.asImageBitmap
import java.util.concurrent.ConcurrentHashMap
import android.os.SystemClock
import android.text.format.Formatter

internal fun subscriptionKey(owner:String,author:String)=owner+"\u0000"+author
internal fun Subscription.updated(works:List<Comic>, now:Long):Subscription {
    val distinct=works.distinctBy{it.key}
    // The first check establishes a baseline. Only report works ahead of the first known match.
    val added=if(checked==0L || ids.isEmpty()) emptyList() else distinct.takeWhile{it.key !in ids}
    return copy(ids=(distinct.map{it.key}+ids).distinct().take(2000).toSet(),
        fresh=(added+fresh).distinctBy{it.key}.take(100),checked=now)
}
private val checks=ConcurrentHashMap.newKeySet<String>()
internal fun AppStore.checkSubscriptions(force:Boolean, only:String?=null) {
    val owner=state.value.owner
    if(owner.isBlank() || !checks.add(owner))return
    scope.launch {
        try {
            val list=state.value.shelf.subscriptions.filterKeys{it.startsWith(owner+"\u0000")&&(only==null || it==only)}
            for((key,sub) in list) {
                if(key.substringAfter('\u0000') !in state.value.transfer.authors[owner].orEmpty())continue
                val now=System.currentTimeMillis()
                if(!force && now-sub.checked<3600_000L)continue
                if(state.value.owner!=owner)break
                try{
                    val author=key.substringAfter('\u0000')
                    val works=mutableListOf<Comic>()
                    for(page in 1..5) {
                        val batch=api(owner).works(author,page)
                        works+=batch.comics
                        if(!batch.more || sub.checked==0L || batch.comics.isEmpty() || batch.comics.any{it.key in sub.ids})break
                    }
                    val next=sub.updated(works,now)
                    if(state.value.shelf.subscriptions[key]!=sub||state.value.owner!=owner)continue
                    editShelf{it.copy(subscriptions=it.subscriptions+(key to next))}
                    val s=state.value
                    val unseen=next.fresh.filter{c->c.key !in sub.ids && c.key !in s.blacklistedKeys(owner) &&
                        !TextMatch.blocked(c,s.settings) && s.jobs.none{it.comic.key==c.key && it.phase==Phase.COMPLETED}}
                    if(sub.auto && unseen.isNotEmpty()) {
                        val existing=localPDFs(this@checkSubscriptions).map{it.markKey}.toSet()
                        enqueueBatch(unseen.filterNot{it.key in existing},owner)
                    }
                    if(unseen.isNotEmpty()) {
                        val manager=context.getSystemService(android.app.NotificationManager::class.java)
                        manager.createNotificationChannel(android.app.NotificationChannel("authors",tr("作者更新"),android.app.NotificationManager.IMPORTANCE_DEFAULT))
                        val open=android.app.PendingIntent.getActivity(context,4,android.content.Intent(context,MainActivity::class.java)
                            .setAction("authors").addFlags(android.content.Intent.FLAG_ACTIVITY_CLEAR_TOP or android.content.Intent.FLAG_ACTIVITY_SINGLE_TOP),
                            android.app.PendingIntent.FLAG_IMMUTABLE or android.app.PendingIntent.FLAG_UPDATE_CURRENT)
                        val title=if(s.settings.locked||s.settings.privateNotifications)"JM downloader" else author
                        val notice=androidx.core.app.NotificationCompat.Builder(context,"authors")
                            .setContentTitle(title).setContentText(tr("新作品")+" · "+unseen.size).setSmallIcon(R.drawable.ic_download_complete)
                            .setContentIntent(open).setAutoCancel(true).build()
                        runCatching{manager.notify("authors",key.hashCode(),notice)}
                    }
                    if(force)change{it.copy(alert="$author · ${unseen.size} "+tr("新作品"))}
                }catch(e:CancellationException){throw e}catch(e:Exception){if(force)change{it.copy(alert=e.message)}}
            }
        }finally{checks.remove(owner)}
    }
}
@Composable internal fun AuthorActions(store:AppStore,state:AppState,owner:String,author:String,rows:List<Comic>,close:()->Unit) {
    if(owner.isBlank()||author.isBlank())return
    val authors=state.transfer.authors[owner].orEmpty()
    val key=subscriptionKey(owner,author)
    val sub=state.shelf.subscriptions[key]
    DropdownMenuItem(text={Text(tr(if(author in authors)"取消收藏" else "收藏作者"))},leadingIcon={Icon(Icons.Outlined.StarOutline,null)},onClick={
        store.editTransfer{it.copy(authors=it.authors+(owner to if(author in authors)authors-author else authors+author))}
        if(author in authors)store.editShelf{it.copy(subscriptions=it.subscriptions-key)}
        close()
    })
    DropdownMenuItem(text={Text(tr(if(sub==null)"订阅" else "取消订阅"))},leadingIcon={Icon(Icons.Outlined.NotificationsNone,null)},onClick={
        if(sub==null){
            store.editTransfer{it.copy(authors=it.authors+(owner to (authors+author)))}
            store.editShelf{it.copy(subscriptions=it.subscriptions+(key to Subscription(rows.map{it.key}.toSet(),false,checked=if(rows.isEmpty())0 else System.currentTimeMillis())))}
            if(rows.isEmpty())store.checkSubscriptions(true,key)
        }else store.editShelf{it.copy(subscriptions=it.subscriptions-key)}
        close()
    })
    if(sub!=null) {
        DropdownMenuItem(text={Text(tr("自动下载新作品"))},leadingIcon={Icon(if(sub.auto)Icons.Outlined.CheckCircle else Icons.Outlined.RadioButtonUnchecked,null)},
            onClick={store.editShelf{it.copy(subscriptions=it.subscriptions+(key to sub.copy(auto=!sub.auto)))};close()})
        DropdownMenuItem(text={Text(tr("检查更新"))},onClick={store.checkSubscriptions(true,key);close()})
    }
}

internal fun List<DownloadTask>.moving(id:String,position:Int):List<DownloadTask> {
    val list=toMutableList()
    val old=list.indexOfFirst { it.id==id }
    if(old<0)return this
    list.add(position.coerceIn(0,list.lastIndex),list.removeAt(old))
    return list
}
internal fun AppStore.prioritize(id:String,position:Int=0){
    change{it.copy(jobs=it.jobs.moving(id,position))};persist()
}
internal fun AppStore.repair(job:DownloadTask) {
    scope.launch {
        if(job.phase in activePhases)return@launch
        val folder=File(context.filesDir,"downloads/"+job.id)
        for(i in job.pages.indices) {
            val f=File(folder,"$i.img")
            if(!f.isFile)continue
            val bmp=BitmapFactory.decodeFile(f.path,BitmapFactory.Options().apply{inSampleSize=4})
            if(bmp==null) f.delete() else bmp.recycle()
        }
        if(state.value.jobs.firstOrNull{it.id==job.id}!=job)return@launch
        updateJob(job.id){it.copy(phase=Phase.PAUSED,done=emptySet(),output="",rendered=0)}
        enqueue(job.comic,false,job.owner)
    }
}
@OptIn(ExperimentalMaterial3Api::class)
@Composable internal fun QueueOrder(store:AppStore,s:AppState,close:()->Unit){
    ModalBottomSheet(onDismissRequest=close){
        Text(tr("调整下载顺序"),Modifier.padding(20.dp),style=MaterialTheme.typography.titleLarge)
        val tasks=s.jobs.filter{it.phase==Phase.QUEUED}
        if(tasks.isEmpty())Text(tr("暂无排队任务"),Modifier.padding(20.dp))
        LazyColumn {itemsIndexed(tasks,key={_,j->j.id}){i,j->
            val current by rememberUpdatedState(s.jobs)
            ListItem(headlineContent={Text(j.comic.title,maxLines=2)},leadingContent={
                Icon(Icons.Outlined.DragHandle,tr("调整下载顺序"),Modifier.size(44.dp).pointerInput(j.id){
                    var distance=0f
                    detectDragGesturesAfterLongPress(onDragStart={distance=0f}){delta,amount->
                        delta.consume();distance+=amount.y
                        if(kotlin.math.abs(distance)>62.dp.toPx()){
                            val queue=current.filter{it.phase==Phase.QUEUED}
                            val move=if(distance>0)1 else -1
                            val next=queue.getOrNull(queue.indexOfFirst{it.id==j.id}+move)
                            if(next!=null)store.prioritize(j.id,current.indexOf(next))
                            distance=0f
                        }
                    }
                })
            },trailingContent={
                Row{
                    IconButton({store.prioritize(j.id,s.jobs.indexOf(tasks[i-1]))},enabled=i>0){Icon(Icons.Outlined.ArrowUpward,tr("上移"))}
                    IconButton({store.prioritize(j.id,s.jobs.indexOf(tasks[i+1]))},enabled=i<tasks.lastIndex){Icon(Icons.Outlined.ArrowDownward,tr("下移"))}
                }
            })
        }}
    }
}

internal class SpeedMeter {
    private val points=java.util.ArrayDeque<Pair<Long,Long>>()
    private var sum=0L
    @Synchronized fun add(bytes:Long,now:Long,remaining:Int):Pair<Long,Long>? {
        sum+=bytes
        points.addLast(now to sum)
        if(points.size>12)points.removeFirst()
        val ms=now-points.first.first
        if(ms<100||points.size<2||remaining<=0)return null
        return (sum-points.first.second)*1000/ms to (ms*remaining/(points.size-1)/1000)
    }
}
@Composable internal fun DownloadPreview(store:AppStore,job:DownloadTask,close:()->Unit) {
    val indexes=job.done.sorted().filter { it in job.pages.indices }
    Dialog(onDismissRequest=close,properties=DialogProperties(usePlatformDefaultWidth=false)){
        Scaffold(topBar={TextButton(close,Modifier.statusBarsPadding()){Text(tr("关闭阅读"))}}){pad->
            LazyColumn(Modifier.padding(pad).fillMaxSize()){
                items(indexes){i->
                    val page by produceState<android.graphics.Bitmap?>(null,job.id,i){
                        value=withContext(Dispatchers.IO){runCatching{decodePage(File(store.context.filesDir,"downloads/${job.id}/$i.img"),job.pages[i],job.comic.platform)}.getOrNull()}
                    }
                    page?.let{Image(it.asImageBitmap(),"${i+1}",Modifier.fillMaxWidth().aspectRatio(it.width.toFloat()/it.height))}
                        ?: Box(Modifier.fillMaxWidth().height(180.dp),contentAlignment=Alignment.Center){Text("${i+1} / ${job.pages.size}")}
                }
            }
        }
    }
}

