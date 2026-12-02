package app.jmdownloader.android

import android.graphics.BitmapFactory
import java.io.File
import java.io.IOException
import java.io.ByteArrayOutputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Interceptor
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody

internal const val DEFAULT_JM_HOSTS = "www.cdngwc.net,www.cdngwc.club,www.cdnhjk.net,www.cdngwc.cc"
private const val LEGACY_JM_HOSTS = "www.cdnhjk.net,www.cdngwc.cc,www.cdngwc.net,www.cdngwc.club"

internal fun migratedJMHosts(value: String) = if (value.isBlank() || value.trim() == LEGACY_JM_HOSTS) DEFAULT_JM_HOSTS else value

internal const val JM_IMAGES = "cdn-msp.jmapiproxy1.cc,cdn-msp.jmapiproxy2.cc,cdn-msp2.jmapiproxy2.cc,cdn-msp3.jmapiproxy2.cc"
internal const val PICA_API = "picaapi.picacomic.com,picaapi.go2778.com"

internal fun hosts(input: String) = input.split(',', '，').map(::validHost).distinct()
internal fun Settings.imageHosts() = hosts(if (imageHost.isBlank() || imageHost == JM_IMAGES.substringBefore(',')) JM_IMAGES else imageHost)
internal fun Settings.apiHosts(platform: Platform) = hosts(
    if (platform == Platform.JM) migratedJMHosts(jmHosts)
    else if (picaHost.isBlank() || picaHost == PICA_API.substringBefore(',')) PICA_API else picaHost
)

internal class RouteHealth {
    @Volatile var preferred: String = ""
        private set
    private val cooldown = ConcurrentHashMap<String, Long>()

    fun order(hosts: List<String>, initial: String = ""): List<String> {
        val cutoff = System.nanoTime() - TimeUnit.SECONDS.toNanos(60)
        val priority = (listOf(preferred, initial).filter { it in hosts } + hosts).distinct()
        return priority.sortedBy { (cooldown[it] ?: Long.MIN_VALUE) >= cutoff }
    }

    fun success(host: String) {
        preferred = host
        cooldown.remove(host)
    }

    fun failure(host: String) { cooldown[host] = System.nanoTime() }
}

internal fun retryableStatus(code: Int) =
    code in listOf(301, 302, 303, 307, 308, 403, 404, 408, 421, 425, 429) || code in 500..599

private val picaStorage = listOf("storage-b.picacomic.com", "s3.picacomic.com", "storage1.diwodiwo.xyz", "storage.tipatipa.xyz")
private val picaImages = listOf("img.picacomic.com", "img.diwodiwo.xyz", "img.tipatipa.xyz")

fun mediaAlternatives(raw: String, platform: Platform, prefs: Settings = Settings()): List<String> {
    val source = raw.toHttpUrl()
    require(source.isHttps && source.username.isEmpty() && source.password.isEmpty()) { "图片地址无效" }
    val path = source.encodedPath
    if (platform == Platform.JM) {
        val configured = prefs.imageHosts()
        if ((!path.startsWith("/media/photos/") && !path.startsWith("/media/albums/")) ||
            source.host !in (configured + hosts(JM_IMAGES))) return listOf(source.toString())
        return configured.map { source.newBuilder().host(it).build().toString() }
    }
    val domain = listOf("picacomic.com", "diwodiwo.xyz", "tipatipa.xyz").firstOrNull { suffix ->
        listOf("storage-b", "s3", "storage1", "storage").any { source.host == "$it.$suffix" }
    }
    if (domain == null && source.host !in picaImages) return listOf(source.toString())
    var normalized = path
    while (normalized.startsWith("/static/static/")) normalized = normalized.removePrefix("/static")
    val transformed = domain != null && normalized.startsWith("/static/tobeimg/")
    val primary = if (transformed) "img.$domain" else source.host
    if (transformed) normalized = normalized.removePrefix("/static/tobeimg")
    if (normalized.startsWith("/static/tobs/")) normalized = "/static/" + normalized.removePrefix("/static/tobs/")
    val alternatives = if (transformed || domain == null) picaImages else picaStorage
    return (listOf(primary) + alternatives).distinct().map {
        source.newBuilder().host(it).encodedPath(normalized).build().toString()
    }
}

internal fun mediaClient(prefs: Settings): OkHttpClient = networkClient(prefs).newBuilder()
    .connectTimeout(7, TimeUnit.SECONDS).readTimeout(10, TimeUnit.SECONDS)
    .callTimeout(35, TimeUnit.SECONDS).build()

internal fun mediaRequest(url: HttpUrl, platform: Platform, prefs: Settings): Request.Builder {
    val builder = Request.Builder().url(url).header("Accept", "image/*")
    return if (platform == Platform.JM) builder.header("X-Requested-With", "com.JMComic3.app")
        .header("Referer", "https://" + prefs.apiHosts(Platform.JM).first())
    else builder.header("User-Agent", "okhttp/3.8.1")
}

internal class MediaRoutes {
    private val health = ConcurrentHashMap<List<String>, RouteHealth>()

    private fun candidates(raw: String, platform: Platform, prefs: Settings): Pair<List<HttpUrl>, RouteHealth> {
        val urls = mediaAlternatives(raw, platform, prefs).map { it.toHttpUrl() }
        val hosts = urls.map { it.host }
        val ranking = health.getOrPut(hosts.sorted() + prefs.proxyHost + prefs.proxyPort.toString()) { RouteHealth() }
        return ranking.order(hosts).map { host -> urls.first { it.host == host } } to ranking
    }

    // Coil still owns cover decoding and its two caches. Switch routes before returning a response.
    fun coverInterceptor(settings: () -> Settings) = Interceptor { chain ->
        val request = chain.request()
        val platform = if (request.url.encodedPath.startsWith("/media/albums/")) Platform.JM else Platform.PICA
        val prefs = settings()
        val (urls, ranking) = candidates(request.url.toString(), platform, prefs)
        var failure: IOException = IOException("封面加载失败")
        for (url in urls) {
            if (chain.call().isCanceled()) throw IOException("已取消")
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(20)
            try {
                val response = chain.proceed(mediaRequest(url, platform, prefs).build())
                if (response.isSuccessful) {
                    // Read and validate while still inside the retry loop. A 200 response
                    // with a stalled body or HTML error page is not a working image route.
                    val completed = response.use {
                        val body = it.body ?: throw IOException("封面响应为空")
                        val bytes = ByteArrayOutputStream().use { buffer ->
                            body.byteStream().use { input ->
                                val chunk = ByteArray(16_384)
                                while (true) {
                                    if (chain.call().isCanceled()) throw IOException("已取消")
                                    if (System.nanoTime() >= deadline) throw IOException("封面线路响应过慢")
                                    val count = input.read(chunk)
                                    if (count < 0) break
                                    if (buffer.size() + count > 16 * 1024 * 1024) throw IOException("封面过大")
                                    buffer.write(chunk, 0, count)
                                }
                            }
                            buffer.toByteArray()
                        }
                        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) throw IOException("封面内容无效")
                        it.newBuilder().body(bytes.toResponseBody(body.contentType())).build()
                    }
                    ranking.success(url.host)
                    return@Interceptor completed
                }
                if (response.code != 404 && !retryableStatus(response.code)) return@Interceptor response
                val code = response.code
                response.close()
                if (code != 404) ranking.failure(url.host)
                failure = IOException("封面 HTTP $code")
            } catch (error: IOException) {
                if (chain.call().isCanceled()) throw error
                ranking.failure(url.host)
                failure = error
            }
        }
        throw failure
    }

    suspend fun download(raw: String, platform: Platform, prefs: Settings, client: OkHttpClient, target: File) {
        val (urls, ranking) = candidates(raw, platform, prefs)
        var failure: Exception = NetworkFailure("图片加载失败")
        for (url in urls) {
            currentCoroutineContext().ensureActive()
            try {
                client.newCall(mediaRequest(url, platform, prefs).build()).result().use { response ->
                    if (!response.isSuccessful) {
                        if (response.code == 404 || retryableStatus(response.code)) throw MediaStatus(response.code)
                        throw MediaRejected(response.code)
                    }
                    saveImage(response, target)
                }
                ranking.success(url.host)
                return
            } catch (error: MediaRejected) {
                throw error
            } catch (error: MediaStatus) {
                if (error.code != 404) ranking.failure(url.host)
                failure = error
            } catch (error: NetworkFailure) {
                ranking.failure(url.host)
                failure = error
            } catch (error: IOException) {
                ranking.failure(url.host)
                failure = NetworkFailure("图片读取失败", error)
            }
        }
        throw failure
    }

    private suspend fun saveImage(response: Response, target: File) {
        val body = response.body ?: throw IOException("图片响应为空")
        body.byteStream().use { input ->
            target.outputStream().use { output ->
                val buffer = ByteArray(32_768)
                var bytes = 0L
                while (true) {
                    currentCoroutineContext().ensureActive()
                    val length = input.read(buffer)
                    if (length < 0) break
                    bytes += length
                    if (bytes > 80L * 1024 * 1024) throw MediaRejected(413)
                    output.write(buffer, 0, length)
                }
            }
        }
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(target.path, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) throw IOException("图片内容无效")
    }

    private class MediaStatus(val code: Int) : IOException("图片 HTTP $code")
    private class MediaRejected(code: Int) : IOException("图片 HTTP $code")
}
