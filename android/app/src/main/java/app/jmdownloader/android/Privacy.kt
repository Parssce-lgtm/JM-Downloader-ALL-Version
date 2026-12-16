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

import android.hardware.biometrics.BiometricPrompt
import android.view.WindowManager
import android.os.SystemClock
import android.os.CancellationSignal
import android.app.KeyguardManager
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver

@Suppress("DEPRECATION")
internal fun MainActivity.verifyUser(title:String, done:(Boolean)->Unit) {
    if(!getSystemService(KeyguardManager::class.java).isDeviceSecure) { done(false);return }
    val prompt=BiometricPrompt.Builder(this).setTitle(title).setDeviceCredentialAllowed(true).build()
    prompt.authenticate(CancellationSignal(),mainExecutor,object:BiometricPrompt.AuthenticationCallback(){
        override fun onAuthenticationSucceeded(result:BiometricPrompt.AuthenticationResult){done(true)}
        override fun onAuthenticationError(code:Int, message:CharSequence){done(false)}
    })
}

@Composable internal fun MainActivity.ProtectedApp(store:AppStore,state:AppState) {
    var loaded by remember {mutableStateOf(false)}
    var unlocked by remember {mutableStateOf(false)}
    var busy by remember {mutableStateOf(false)}
    var stopped by remember {mutableLongStateOf(0)}
    val p=state.settings
    val owner=LocalLifecycleOwner.current
    val hide=p.locked || p.shield
    val flags=WindowManager.LayoutParams.FLAG_SECURE
    LaunchedEffect(Unit){store.ready.await();loaded=true}
    DisposableEffect(hide,loaded,p.lockSeconds,p.locked,owner) {
        if(!loaded || hide)window.addFlags(flags) else window.clearFlags(flags)
        val observer=LifecycleEventObserver { _,event->
            if(event==Lifecycle.Event.ON_STOP && !isChangingConfigurations){
                stopped=SystemClock.elapsedRealtime()
                if(p.locked && p.lockSeconds==0)unlocked=false
            }
            if(event==Lifecycle.Event.ON_START && stopped>0) {
                if(p.locked && SystemClock.elapsedRealtime()-stopped>=p.lockSeconds*1000L) unlocked=false
                stopped=0
            }
        }
        owner.lifecycle.addObserver(observer)
        onDispose { owner.lifecycle.removeObserver(observer) }
    }
    fun verify(){
        if(busy)return
        busy=true
        verifyUser(tr("解锁 JM downloader")){success->busy=false;unlocked=success}
    }
    if(!loaded)return
    if(p.locked && !unlocked) {
        LaunchedEffect(Unit){verify()}
        Surface(Modifier.fillMaxSize()){
            Column(verticalArrangement=Arrangement.Center,horizontalAlignment=Alignment.CenterHorizontally){
                Icon(Icons.Outlined.Lock,null,Modifier.size(54.dp),tint=MaterialTheme.colorScheme.primary)
                Text("JM downloader",Modifier.padding(24.dp),style=MaterialTheme.typography.headlineSmall)
                Button({verify()},enabled=!busy){Text(tr("验证身份"))}
            }
        }
    } else {
        LaunchedEffect(p.locked){if(!p.locked)unlocked=true}
        MainScreen(store,state)
    }
}
@Composable internal fun PrivacyControls(store:AppStore,s:AppState) {
    val p=s.settings
    val activity=androidx.activity.compose.LocalActivity.current as MainActivity
    var failed by remember {mutableStateOf(false)}
    Column {
        SettingSwitch("应用锁",p.locked){enable->
            activity.verifyUser(tr("更改应用锁设置")) {ok->
                failed=!ok
                if(ok)store.editSettings{it.copy(locked=enable)}
            }
        }
        if(failed)Text(tr("无法验证身份"),color=MaterialTheme.colorScheme.error)
        if(p.locked){
            Text(tr("自动锁定"),style=MaterialTheme.typography.titleSmall)
            Row(horizontalArrangement=Arrangement.spacedBy(8.dp)){
                listOf(0,60,300).forEach {sec->FilterChip(p.lockSeconds==sec,{store.editSettings{it.copy(lockSeconds=sec)}},
                    label={Text(if(sec==0)"立即" else "${sec/60} min")})}
            }
        }
        SettingSwitch("隐藏后台预览",p.shield || p.locked){store.editSettings{it.copy(shield=it.locked || !it.shield)}}
        Text(tr("启用后同时禁止截屏和录屏。"),style=MaterialTheme.typography.bodySmall)
        SettingSwitch("通知仅显示进度",p.privateNotifications){v->store.editSettings{it.copy(privateNotifications=v)}}
        SettingSwitch("隐私阅读",s.shelf.reader.incognito){v->store.editShelf{it.copy(reader=it.reader.copy(incognito=v))}}
        Text(tr("隐私阅读不会保存新的阅读记录和统计。手动添加的书签仍会保留。"),style=MaterialTheme.typography.bodySmall)
    }
}

