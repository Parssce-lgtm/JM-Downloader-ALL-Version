package app.jmdownloader.android

import android.os.SystemClock
import androidx.compose.animation.core.*
import androidx.compose.foundation.background
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.MenuBook
import androidx.compose.material.icons.outlined.Search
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
    val color = MaterialTheme.colorScheme.background
    return drawWithContent {
        drawContent()
        val distance = height.coerceIn(0.dp, 36.dp).toPx()
        if (distance > 0f) drawRect(Brush.verticalGradient(listOf(color, color.copy(alpha=.45f), Color.Transparent), endY=distance),
            size=androidx.compose.ui.geometry.Size(size.width,distance))
    }
}

@Composable
internal fun LibraryTabs(pager: PagerState, pages: List<Section>, select: (Int) -> Unit) {
    var drag by remember { mutableStateOf<Float?>(null) }
    val choose by rememberUpdatedState(select)
    val shape = RoundedCornerShape(50)
    BoxWithConstraints(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp)
        .background(MaterialTheme.colorScheme.onSurface.copy(alpha=.08f), shape)
        .height(40.dp).padding(2.dp).selectableGroup()
        .pointerInput(pages.size) {
            fun position(x: Float) = (x * pages.size / size.width - .5f).coerceIn(0f, pages.lastIndex.toFloat())
            detectHorizontalDragGestures(onDragStart={ drag = position(it.x) }, onDragCancel={ drag = null },
                onDragEnd={ drag?.let { choose(kotlin.math.round(it).toInt()) }; drag = null }) { change, _ ->
                change.consume(); drag = position(change.position.x)
            }
        }) {
        val width = maxWidth / pages.size
        val index = drag ?: (pager.currentPage + pager.currentPageOffsetFraction)
        Box(Modifier.offset(x = width * index).width(width).fillMaxHeight().background(MaterialTheme.colorScheme.surface, shape))
        Row(Modifier.fillMaxSize()) {
            pages.forEachIndexed { number, page ->
                Box(Modifier.weight(1f).fillMaxHeight().selectable(pager.currentPage == number, role=Role.Tab,
                    onClick={ select(number) }), contentAlignment=Alignment.Center) {
                    Text(page.label, maxLines=1, style=MaterialTheme.typography.labelMedium)
                }
            }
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

