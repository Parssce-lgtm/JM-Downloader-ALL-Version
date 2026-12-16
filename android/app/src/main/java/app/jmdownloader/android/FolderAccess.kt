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

import android.content.Intent
import android.content.ContentResolver
import android.net.Uri
import android.provider.DocumentsContract
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts

private class UserFolder(val resolver:ContentResolver, value:String){
    private val tree=Uri.parse(value)
    private val root=DocumentsContract.getTreeDocumentId(tree)
    private fun uri(id:String)=DocumentsContract.buildDocumentUriUsingTree(tree,id)
    fun find(name:String):Uri? {
        val items=DocumentsContract.buildChildDocumentsUriUsingTree(tree,root)
        requireNotNull(resolver.query(items,arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID,DocumentsContract.Document.COLUMN_DISPLAY_NAME),null,null,null)).use{c->
            while(c.moveToNext())if(c.getString(1)==name)return uri(c.getString(0))
        }
        return null
    }
    fun create(name:String,type:String):Uri = requireNotNull(DocumentsContract.createDocument(resolver,uri(root),type,name))
}

internal suspend fun AppStore.exportCopy(pdf:File) {
    val target=state.value.shelf.exportUri
    if(target.isEmpty())return
    withContext(Dispatchers.IO){
        val resolver=context.contentResolver
        try{
            val folder=UserFolder(resolver,target)
            val dest=folder.create(pdf.name,"application/pdf")
            requireNotNull(resolver.openOutputStream(dest,"w")).use{out->pdf.inputStream().use{it.copyTo(out)}}
        }catch(e:Exception){change{it.copy(alert="PDF 已保存在本机，复制到所选目录失败")}}
    }
}
internal fun AppState.syncName():String {
    val jm=settings.platform==Platform.JM
    val platform=if(jm)"jmcomic" else "picacg"
    val username=library?.username.orEmpty()
    val account=if(jm || username.isEmpty())username else "picacg:$username"
    return "JM-Library-syncFolder."+ProtocolCrypto.digest("SHA-256","$platform:$account".toByteArray()).take(24)+".json"
}
private suspend fun AppStore.synchronize()=withContext(Dispatchers.IO) {
    val snapshot=state.value
    val resolver=context.contentResolver
    val folder=UserFolder(resolver,snapshot.shelf.syncUri)
    val name=snapshot.syncName()
    val remote=folder.find(name)
    val text=remote?.let{uri->requireNotNull(resolver.openInputStream(uri)).use{stream->
        val bytes=java.io.ByteArrayOutputStream()
        val buffer=ByteArray(32768)
        while(true){
            val n=stream.read(buffer);if(n<0)break
            require(bytes.size()+n<=LibraryTransfer.limit){"备份文件过大"}
            bytes.write(buffer,0,n)
        }
        bytes.toByteArray().decodeToString(throwOnInvalidSequence=true)
    }}
    change{state->
        require(state.syncName()==name && state.shelf.syncUri==snapshot.shelf.syncUri)
        if(text!=null)LibraryTransfer.merge(state,text,false) else state
    }
    flush()
    val current=state.value
    require(current.syncName()==name)
    val data=LibraryTransfer.encode(current).toByteArray()
    val dest=remote?:folder.create(name,"application/json")
    requireNotNull(resolver.openOutputStream(dest,"wt")).use{it.write(data)}
}

@Composable internal fun FolderPicker(store:AppStore,sync:Boolean) {
    val s by store.state.collectAsState()
    val scope=rememberCoroutineScope()
    var busy by remember{mutableStateOf(false)}
    var message by remember{mutableStateOf("")}
    val value=if(sync)s.shelf.syncUri else s.shelf.exportUri
    val picker=rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()){uri->
        if(uri!=null)try{
            store.context.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            store.editShelf{if(sync) it.copy(syncUri=uri.toString()) else it.copy(exportUri=uri.toString())}
        }catch(e:Exception){message=e.message.orEmpty()}
    }
    Column(verticalArrangement=Arrangement.spacedBy(6.dp)) {
        Text(tr(if(sync)"文件夹同步" else "下载目录"),style=MaterialTheme.typography.titleMedium)
        Text(tr(if(sync)"在两台设备选择同一文件夹，合并阅读进度、书签和合集，不同步删除。" else "本机保留阅读副本，下载完成后另存到所选文件夹。"),style=MaterialTheme.typography.bodySmall)
        if(value.isNotEmpty())Text(Uri.decode(Uri.parse(value).lastPathSegment.orEmpty()),color=MaterialTheme.colorScheme.primary)
        Row(Modifier.horizontalScroll(rememberScrollState()),horizontalArrangement=Arrangement.spacedBy(6.dp)){
            OutlinedButton({picker.launch(null)}){Text(tr("选择文件夹"))}
            if(value.isNotBlank()){
                if(sync)Button({busy=true;scope.launch{try{store.synchronize();message=tr("同步完成")}catch(e:Exception){message=e.message.orEmpty()}finally{busy=false}}},enabled=!busy){Text(tr("立即同步"))}
                TextButton({store.editShelf{if(sync)it.copy(syncUri="") else it.copy(exportUri="")};message=""},enabled=!busy){Text(tr("断开同步"))}
            }
        }
        if(message.isNotEmpty())Text(tr(message))
    }
}

