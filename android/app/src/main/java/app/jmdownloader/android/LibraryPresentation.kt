package app.jmdownloader.android

import android.os.SystemClock
import androidx.compose.animation.core.*
import androidx.compose.foundation.background
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.MenuBook
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.Icon
import kotlinx.coroutines.delay
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.pager.PagerState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

internal data class OnlineCategory(val id: String, val title: String, val comics: List<Comic>)

internal class OnlineComicCategories {
    private var membership = mapOf<String, String>()
    fun update(comics: List<Comic>): List<OnlineCategory> {
        val names = mutableMapOf<String, String>()
        val frequencies = mutableMapOf<String, Int>()
        val tags = comics.associate { comic ->
            comic.key to comic.tags.mapNotNull { raw ->
                val key = TextMatch.normalize(raw)
                if (key.none(Char::isLetter) || key.matches(Regex("(?i)(?:c|comiket|comic market)\\s*[0-9]+[a-z]?")) ||
                    key in setOf("汉化","中文","中国翻译","日文","英文","完结","连载","无标签","未分类")) null
                else key.also { names.putIfAbsent(it, raw) }
            }.distinct().also { values -> values.forEach { frequencies[it] = frequencies.getOrDefault(it, 0) + 1 } }
        }
        val next = mutableMapOf<String, String>()
        val groups = comics.groupBy { comic ->
            val available = tags.getValue(comic.key)
            val key = membership[comic.key]?.takeIf { it in available }
                ?: available.minWithOrNull(compareByDescending<String> { frequencies[it] }.thenBy { it }).orEmpty()
            next[comic.key] = key
            key
        }
        membership = next
        return groups.keys.sortedWith(compareBy<String> { it.isEmpty() }.thenBy { it }).map {
            OnlineCategory(it, names[it] ?: "未分类", groups.getValue(it))
        }
    }
}

@Composable
internal fun Modifier.libraryTopFade(height: Dp): Modifier {
    val density=androidx.compose.ui.platform.LocalDensity.current
    return libraryScrollFade { with(density){ height.roundToPx() } }
}

@Composable
internal fun Modifier.libraryScrollFade(offset:()->Int): Modifier {
    val color = MaterialTheme.colorScheme.background
    return drawWithContent {
        drawContent()
        val distance = offset().toFloat().coerceIn(0f,36.dp.toPx())
        if (distance > 0f) drawRect(Brush.verticalGradient(listOf(color, color.copy(alpha=.45f), Color.Transparent), endY=distance),
            size=androidx.compose.ui.geometry.Size(size.width,distance))
    }
}

@Composable
internal fun LibraryTabs(pager:PagerState,pages:List<Section>,select:(Int)->Unit) {
    androidx.compose.material3.NavigationBar {
        pages.forEachIndexed { number,page->
            NavigationBarItem(
                selected=pager.currentPage==number, onClick={select(number)},
                label={Text(tr(page.label),maxLines=1,overflow=androidx.compose.ui.text.style.TextOverflow.Ellipsis)},
                icon={ Icon(when(page) {
                    Section.PDF->Icons.Outlined.MenuBook
                    Section.DOWNLOADS->Icons.Outlined.Downloading
                    Section.FAVORITES->Icons.Outlined.FavoriteBorder
                    Section.RECOMMENDATIONS->Icons.Outlined.Explore
                },null) })
        }
    }
}

@Composable
internal fun EstimatedSearchPercent(owner: String, query: String?) {
    val value by produceState(3, owner, query) {
        val start = SystemClock.elapsedRealtime()
        while (value < 95) {
            value = (3 + 92 * (1 - kotlin.math.exp(-(SystemClock.elapsedRealtime() - start) / 12000.0))).toInt().coerceIn(3, 95)
            delay(500)
        }
    }
    Text("$value%", style = MaterialTheme.typography.labelSmall)
}

@Composable
internal fun SearchArtwork() {
    val animation = rememberInfiniteTransition(label = "搜索")
    val position by animation.animateFloat(-10f, 10f,
        infiniteRepeatable(tween(900), RepeatMode.Reverse), label = "放大镜")
    Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) {
        Icon(Icons.Outlined.MenuBook, null, Modifier.size(36.dp))
        Icon(Icons.Outlined.Search, null, Modifier.offset(x = position.dp, y = 12.dp).size(23.dp))
    }
}

