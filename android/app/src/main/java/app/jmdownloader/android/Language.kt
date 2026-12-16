package app.jmdownloader.android

import androidx.compose.runtime.staticCompositionLocalOf
import android.content.Context
import org.json.JSONObject

internal val LocalLanguage=staticCompositionLocalOf{"zh-Hans"}
internal val appLanguages=linkedMapOf("zh-Hans" to "简体中文","en" to "English","ru" to "Русский","ja" to "日本語","zh-Hant" to "繁體中文")
internal object Language {
    private val selectedState=androidx.compose.runtime.mutableStateOf("zh-Hans")
    var selected:String
        get()=selectedState.value
        set(value){selectedState.value=value}
    private var words:Map<String,List<String>> = emptyMap()
    fun load(context:Context) {
        val data=JSONObject(context.assets.open("strings.json").bufferedReader().use{it.readText()})
        words=data.keys().asSequence().associateWith{data.getJSONArray(it).strings()}
    }
    fun text(name:String,lang:String):String {
        if(lang=="zh-Hans")return name
        val index=when(lang){"en"->0;"ru"->1;"ja"->2;"zh-Hant"->3;else->return name}
        words[name]?.getOrNull(index)?.let{return it}
        if(name.contains("加载完成，共") || name.startsWith("搜索完成，共")){
            val key=name.substringBefore("，")
            val n=name.filter(Char::isDigit)
            return text(key,lang)+" · "+n
        }
        if(name.contains(" · "))return name.split(" · ").joinToString(" · "){words[it]?.getOrNull(index)?:it}
        return name
    }
}
internal fun tr(name:String)=Language.text(name,Language.selected)

