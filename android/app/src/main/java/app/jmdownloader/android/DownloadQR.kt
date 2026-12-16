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
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.ui.graphics.asImageBitmap
import androidx.core.content.FileProvider
import com.google.zxing.*
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.*

internal fun qrPixels(value:String,side:Int):IntArray {
    require(value.length<=2900)
    val matrix=QRCodeWriter().encode(value,BarcodeFormat.QR_CODE,side,side)
    require(matrix.width==side)
    return IntArray(side*side){ if(matrix[it%side,it/side]) android.graphics.Color.BLACK else android.graphics.Color.WHITE }
}
internal fun qrText(pixels:IntArray,w:Int,h:Int):String {
    val source=RGBLuminanceSource(w,h,pixels)
    return QRCodeReader().decode(BinaryBitmap(HybridBinarizer(source)),mapOf(DecodeHintType.TRY_HARDER to true)).text
}
@Composable internal fun CodeImage(store:AppStore,code:String){
    val image by produceState<Bitmap?>(null,code){
        value=withContext(Dispatchers.Default){runCatching{
            Bitmap.createBitmap(qrPixels(code,720),720,720,Bitmap.Config.ARGB_8888)
        }.getOrNull()}
    }
    val scope=rememberCoroutineScope()
    image?.let{bitmap->
        Image(bitmap.asImageBitmap(),"二维码",Modifier.fillMaxWidth().height(176.dp))
        TextButton({scope.launch{
            val file=File(store.context.cacheDir,"codes/${ProtocolCrypto.md5(code)}.png")
            try{
                withContext(Dispatchers.IO){file.parentFile?.mkdirs();file.outputStream().use{bitmap.compress(Bitmap.CompressFormat.PNG,100,it)}}
                val uri=FileProvider.getUriForFile(store.context,BuildConfig.APPLICATION_ID+".files",file)
                val send=Intent(Intent.ACTION_SEND).setType("image/png").putExtra(Intent.EXTRA_STREAM,uri).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                store.context.startActivity(Intent.createChooser(send,tr("分享二维码")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }catch(e:Exception){store.change{it.copy(alert=e.message)}}
        }}){Text(tr("分享二维码"))}
    }?:if(code.length>2900)Text(tr("下载码过长，请分批生成二维码或分享文本。")) else Unit
}
@Composable internal fun ReadCode(store:AppStore,fill:(String)->Unit,fail:(String)->Unit){
    val context=LocalContext.current
    val scope=rememberCoroutineScope()
    val name=rememberSaveable{java.util.UUID.randomUUID().toString()+".jpg"}
    val file=File(context.cacheDir,"codes/$name")
    fun decode(uri:Uri,own:Boolean=false){
        scope.launch{
            try {
                val code=withContext(Dispatchers.IO){
                    val options=BitmapFactory.Options().apply{inJustDecodeBounds=true}
                    context.contentResolver.openInputStream(uri)?.use{ BitmapFactory.decodeStream(it,null,options) }
                    while(maxOf(options.outWidth,options.outHeight)/options.inSampleSize.coerceAtLeast(1)>2560)options.inSampleSize=2*options.inSampleSize.coerceAtLeast(1)
                    options.inJustDecodeBounds=false
                    val bitmap=requireNotNull(context.contentResolver.openInputStream(uri)?.use{BitmapFactory.decodeStream(it,null,options)})
                    val w=bitmap.width;val h=bitmap.height
                    val pixels=IntArray(w*h)
                    bitmap.getPixels(pixels,0,w,0,0,w,h);bitmap.recycle()
                    qrText(pixels,w,h)
                }
                fill(code)
            }catch(e:Exception){fail(tr("无法识别下载码"))}finally{if(own)file.delete()}
        }
    }
    val pick=rememberLauncherForActivityResult(ActivityResultContracts.GetContent()){uri->if(uri!=null)decode(uri)}
    val camera=rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()){ok->if(ok)decode(Uri.fromFile(file),true)else file.delete()}
    Row(Modifier.horizontalScroll(rememberScrollState())){
        TextButton({try{
            file.parentFile?.mkdirs()
            camera.launch(FileProvider.getUriForFile(context,BuildConfig.APPLICATION_ID+".files",file))
        }catch(e:Exception){fail(tr("相机不可用，请检查权限或从相册选择。"))}}){Text(tr("扫描二维码"))}
        TextButton({pick.launch("image/*")}){Text(tr("从相册识别"))}
    }
}

