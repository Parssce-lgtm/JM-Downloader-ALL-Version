package app.jmdownloader.android

import java.io.IOException
import java.net.InetSocketAddress
import java.net.Proxy
import java.util.UUID
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.sync.withLock
import okhttp3.*
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.*

suspend fun Call.result(): Response = suspendCancellableCoroutine { c ->
    c.invokeOnCancellation { cancel() }
    enqueue(object: Callback {
        override fun onFailure(call: Call,e: IOException) { if(c.isActive)c.resumeWithException(NetworkFailure("网络连接失败或超时",e)) }
        override fun onResponse(call: Call,r: Response) { c.resume(r) { _, response, _ -> response.close() } }
    })
}
fun validHost(value: String): String {
    val s=value.trim();require(s.isNotEmpty() && !s.contains(Regex("[/:@?#\\s]"))) { "请填写主机名，不包含协议、路径或账号。" }
    val u="https://$s".toHttpUrl();require(u.host==s.lowercase() && u.port==443);return u.host
}
fun networkClient(p: Settings): OkHttpClient {
    val b=OkHttpClient.Builder().connectTimeout(7,TimeUnit.SECONDS).readTimeout(8,TimeUnit.SECONDS).callTimeout(16,TimeUnit.SECONDS).retryOnConnectionFailure(false).followRedirects(false).followSslRedirects(false)
    if(p.proxyHost.isNotBlank()) { require(!p.proxyHost.contains(Regex("[/@:]")) && p.proxyPort in 1..65535){"代理主机或端口无效"};b.proxy(Proxy(Proxy.Type.HTTP,InetSocketAddress(p.proxyHost,p.proxyPort))) }
    return b.build()
}
class ComicApi(val platform: Platform, val prefs: Settings, val session: Session=Session(), private val client: OkHttpClient=networkClient(prefs), private val testBase: String?=null) {
    private val permits=Semaphore(if(platform==Platform.PICA)3 else prefs.concurrency.coerceIn(1,6))
    private val health = RouteHealth()
    private val hosts = prefs.apiHosts(platform)
    private val loginLock = kotlinx.coroutines.sync.Mutex()
    @Volatile private var credentials: Pair<String, String>? = null
    internal fun rememberCredentials(user: String, password: String) { credentials = user to password }
    private var sessionRevision = 0L

    init {
        // Older releases saved the PicACG token without its issuing hostname.
        if (platform == Platform.PICA && session.host.isEmpty() && session.token.isNotEmpty()) {
            session.host = hosts.first()
        }
    }

    private fun base(host: String) = testBase ?: "https://$host"

    private suspend fun request(path: String, params: Map<String, String> = emptyMap(),
                                form: Map<String, String>? = null, json: JSONObject? = null): JSONObject = permits.withPermit {
        val auth = synchronized(session) { sessionRevision to session.host }
        var failure: Exception = NetworkFailure("无法连接 ${platform.label} API")
        for (host in health.order(hosts, auth.second)) {
            currentCoroutineContext().ensureActive()
            val authenticated = synchronized(session) { session.token.isNotEmpty() || !session.cookies["AVS"].isNullOrEmpty() }
            val needsNewSession = authenticated && synchronized(session) { session.host != host }
            try {
                if (needsNewSession) restore(host, auth.first)
                val response = requestOn(host, path, params, form, json)
                health.success(host)
                return@withPermit response
            } catch (error: SessionExpired) {
                if (form != null || path == "auth/sign-in") throw error
                try {
                    restore(host, auth.first)
                    val response = requestOn(host, path, params, form, json)
                    health.success(host)
                    return@withPermit response
                } catch (retry: NetworkFailure) {
                    health.failure(host)
                    failure = retry
                }
            } catch (error: NetworkFailure) {
                health.failure(host)
                failure = error
            }
        }
        throw failure
    }

    private suspend fun restore(host: String, revision: Long) {
        val (user, password) = credentials ?: throw SessionExpired()
        loginLock.withLock {
            if (synchronized(session) { sessionRevision != revision && session.host == host }) return
            signIn(host, user, password)
        }
    }

    private suspend fun requestOn(host: String, path: String, params: Map<String, String> = emptyMap(),
                                  form: Map<String, String>? = null, json: JSONObject? = null,
                                  useSession: Boolean = true): JSONObject {
        val url = (base(host) + "/" + path.trimStart('/')).toHttpUrl().newBuilder()
            .apply { params.forEach { (key, value) -> addQueryParameter(key, value) } }.build()
        val time = (System.currentTimeMillis() / 1000).toString()
        val builder = Request.Builder().url(url)
        if (platform == Platform.JM) {
            val secret = if (path == "/chapter_view_template") "18comicAPPContent" else ProtocolCrypto.JM_SECRET
            builder.header("token", ProtocolCrypto.md5(time + secret))
                .header("tokenparam", "$time,${synchronized(session) { session.version }}")
                .header("User-Agent", "Mozilla/5.0 (Linux; Android 9) AppleWebKit/537.36 Chrome/91.0.4472.114 Mobile Safari/537.36")
            val cookie = synchronized(session) {
                if (useSession && host == session.host) session.cookies.entries.joinToString("; ") { "${it.key}=${it.value}" } else ""
            }
            if (cookie.isNotEmpty()) builder.header("Cookie", cookie)
            if (form != null) builder.post(FormBody.Builder().apply { form.forEach { (key, value) -> add(key, value) } }.build())
        } else {
            val route = url.encodedPath.removePrefix("/") + (url.encodedQuery?.let { "?$it" } ?: "")
            val nonce = UUID.randomUUID().toString().replace("-", "")
            val method = if (json == null) "GET" else "POST"
            builder.header("api-key", ProtocolCrypto.PICA_KEY).header("accept", "application/vnd.picacomic.com.v1+json")
                .header("app-channel", "3").header("time", time).header("nonce", nonce)
                .header("signature", ProtocolCrypto.picaSignature(route, method, time, nonce))
                .header("app-version", "2.2.1.3.3.4").header("app-build-version", "45")
                .header("app-uuid", "defaultUuid").header("app-platform", "android")
                .header("image-quality", "original").header("User-Agent", "okhttp/3.8.1")
                .header("Content-Type", "application/json; charset=UTF-8")
            val token = synchronized(session) { if (useSession && session.host == host) session.token else "" }
            if (token.isNotEmpty()) builder.header("authorization", token)
            if (json != null) builder.post(json.toString().toRequestBody("application/json; charset=UTF-8".toMediaType()))
        }
        return try {
            client.newCall(builder.build()).result().use { response ->
                val code = response.code
                if (code == 401) throw SessionExpired()
                if (retryableStatus(code)) throw NetworkFailure("${platform.label} HTTP $code")
                if (!response.isSuccessful) throw IOException("${platform.label} 拒绝请求（HTTP $code）")
                val raw = response.body?.string() ?: throw NetworkFailure("接口响应为空")
                if (path == "/chapter_view_template") return@use JSONObject().put("html", raw)
                val envelope = try { JSONObject(raw) }
                catch (error: JSONException) { throw NetworkFailure("接口未返回有效 JSON", error) }
                if (envelope.optInt("code") == 401) throw SessionExpired()
                require(envelope.optInt("code") == 200) { "${platform.label} 拒绝请求（${envelope.optInt("code")}）" }
                val data = envelope.opt("data")
                val decoded = if (platform == Platform.JM && data is String) JSONTokener(ProtocolCrypto.decrypt(data, time)).nextValue() else data
                if (decoded is JSONObject) {
                    if (platform == Platform.JM && useSession) synchronized(session) {
                        if (host == session.host) Cookie.parseAll(url, response.headers).forEach { session.cookies[it.name] = it.value }
                    }
                    return@use decoded
                }
                if (path == "/album") throw DetailUnavailable()
                throw NetworkFailure("接口响应不完整")
            }
        } catch (error: IOException) {
            if (error is java.io.InterruptedIOException || error is java.net.SocketException) {
                currentCoroutineContext().ensureActive()
                throw NetworkFailure("${platform.label} 读取超时或连接断开", error)
            }
            throw error
        }
    }

    suspend fun login(user: String, password: String) {
        var failure = NetworkFailure("没有可用的 API 线路")
        for (host in health.order(hosts, session.host)) {
            try {
                signIn(host, user, password)
                credentials = user to password
                return
            } catch (error: NetworkFailure) {
                health.failure(host)
                failure = error
            }
        }
        throw failure
    }

    private suspend fun signIn(host: String, user: String, password: String) {
        if (platform == Platform.JM) {
            val version = requestOn(host, "/setting", useSession = false).optString("jm3_version")
            if (version.matches(Regex("[0-9]+[.][0-9]+[.][0-9]+"))) synchronized(session) { session.version = version }
            val data = requestOn(host, "/login", form = mapOf("username" to user, "password" to password), useSession = false)
            require(data.optString("uid").isNotEmpty() && data.optString("s").isNotEmpty()) { "登录失败，请检查账号密码" }
            synchronized(session) {
                session.host = host
                session.cookies.clear()
                session.cookies["AVS"] = data.getString("s")
                sessionRevision++
            }
        } else {
            val token = requestOn(host, "auth/sign-in", json = JSONObject().put("email", user).put("password", password),
                useSession = false).getString("token")
            require(token.isNotEmpty()) { "PicACG 登录失败" }
            synchronized(session) {
                session.host = host
                session.token = token
                sessionRevision++
            }
        }
        health.success(host)
    }
    private fun comic(row: JSONObject, folder: String=""): Comic {
        val id=row.optString(if(platform==Platform.JM)"id" else "_id",row.optString("id"));require(if(platform==Platform.JM)id.matches(Regex("[0-9]+")) else id.matches(Regex("[a-fA-F0-9]{24}"))){"无效漫画编号"}
        return Comic(id,row.optString(if(platform==Platform.JM)"name" else "title","未命名漫画"),platform,row.strings("tags"),listOf(folder).filter{it.isNotEmpty()},if(platform==Platform.JM)"https://${prefs.imageHosts().first()}/media/albums/${id}_3x4.jpg" else row.optJSONObject("thumb")?.let(::mediaURL)?:"",platform==Platform.PICA && row.optJSONArray("tags")!=null)
    }
    suspend fun detail(candidate: Comic): Comic {
        val d=if(platform==Platform.JM)request("/album",mapOf("id" to candidate.id)) else request("comics/${candidate.id}").optJSONObject("comic")?:throw DetailUnavailable()
        if(d.optJSONArray("tags")==null)throw DetailUnavailable()
        if(platform==Platform.JM && d.optString("id").isEmpty())d.put("id",candidate.id)
        val c=comic(d);if(c.id!=candidate.id)throw DetailUnavailable();return c.copy(folders=candidate.folders,verified=true,cover=c.cover.ifEmpty{candidate.cover})
    }
    suspend fun favorites(progress: suspend (Int,Int)->Unit): List<Comic> {
        val result=linkedMapOf<String,Comic>();val folders=ArrayDeque<Pair<String,String>>();folders.add("0" to if(platform==Platform.JM)"默认收藏" else "PicACG 收藏");val visited=mutableSetOf<String>();var count=0;var known=0
        while(folders.isNotEmpty()) {
            val (folder,name)=folders.removeFirst();if(!visited.add(folder))continue
            suspend fun load(page: Int): Triple<List<Comic>,Int,List<Pair<String,String>>> {
                val d=if(platform==Platform.JM)request("/favorite",mapOf("folder_id" to folder,"page" to "$page","o" to "mr")) else request("users/favourite",mapOf("s" to "dd","page" to "$page")).getJSONObject("comics")
                val pages=if(platform==Platform.JM)(d.getInt("total")+19)/20 else d.getInt("pages");require(pages in 0..10000){"收藏分页异常"}
                return Triple(d.getJSONArray(if(platform==Platform.JM)"list" else "docs").objects().map{comic(it,name)},pages.coerceAtLeast(1),d.optJSONArray("folder_list")?.objects()?.map{it.optString("FID") to it.getString("name")}?:emptyList())
            }
            val first=load(1);known+=first.second;val seen=mutableSetOf<String>()
            for(index in 1..first.second){val p=if(index==1)first else load(index);val signature=p.first.joinToString{it.id};require((signature.isEmpty()&&first.second==1)||seen.add(signature)&&signature.isNotEmpty()){"收藏分页重复或缺失"};p.first.forEach { c->val old=result[c.key];result[c.key]=if(old==null)c else old.copy(folders=(old.folders+c.folders).distinct()) };p.third.filter{it.first !in visited}.forEach(folders::add);count++;progress(count,known)}
        }
        return result.values.toList()
    }
    suspend fun searchPage(query: String,page: Int=1,tag: Boolean=false,likes: Boolean=false,resolveID: Boolean=true): SearchPage {
        val numeric=query.trim().replace(Regex("(?i)^jm\\s*"),"")
        if(resolveID && isComicID(numeric)) {
            val c=if(page==1)listOf(detail(Comic(numeric,"",platform))) else emptyList();return SearchPage(c,c.size,1,query)
        }
        val d=if(platform==Platform.JM)request("/search",mapOf("search_query" to query,"page" to "$page","main_tag" to if(tag)"3" else "0","o" to if(likes)"tf" else "mr","t" to "a")) else request("comics/advanced-search",mapOf("page" to "$page"),json=JSONObject().put("categories",JSONArray()).put("keyword",query).put("sort",if(likes)"ld" else "dd")).getJSONObject("comics")
        if(platform==Platform.JM && d.optString("redirect_aid").matches(Regex("[0-9]+"))){val c=detail(Comic(d.getString("redirect_aid"),"",platform));return SearchPage(listOf(c),1,1,query)}
        val rows=d.getJSONArray(if(platform==Platform.JM)"content" else "docs").objects().map{comic(it)};val total=d.optInt("total",rows.size);val pages=if(platform==Platform.JM)(total+19)/20 else d.optInt("pages",1)
        return SearchPage(rows,total,pages.coerceAtLeast(1),query)
    }
    private fun isComicID(value: String) = when (platform) {
        Platform.JM -> value.matches(Regex("[0-9]+"))
        Platform.PICA -> value.matches(Regex("[a-fA-F0-9]{24}"))
    }

    suspend fun search(query: Query, batch: Int, cache: suspend (Comic) -> Unit): SearchBatch = coroutineScope {
        val text = (query as? Query.Text)?.value
        val tags = (query as? Query.Tags)?.values.orEmpty()
        if (text != null) {
            val id = if (platform == Platform.JM) text.trim().replace(Regex("(?i)^jm\\s*"), "") else text.trim()
            if (isComicID(id)) {
                val comics = if (batch == 1) listOf(detail(Comic(id, "", platform)).also { cache(it) }) else emptyList()
                return@coroutineScope SearchBatch(comics, false)
            }
        }

        val multiple = tags.size > 1
        val firstPages = if (multiple) tags.map { tag ->
            async { TextMatch.variants(tag).map { searchPage(it, tag = true, resolveID = false) } }
        }.awaitAll().minBy { group -> group.maxOf { it.total } }.associateBy { it.query } else emptyMap()
        val terms = when {
            text != null -> TextMatch.titleTerms(text)
            multiple -> firstPages.keys.toList()
            else -> TextMatch.variants(tags.single())
        }
        val exact = text?.let(TextMatch::variants).orEmpty().toSet()
        val span = if (multiple) 3 else 1
        val first = (batch - 1) * span + 1
        val last = first + span - 1
        val limit = Semaphore(2)
        val pages = terms.map { term ->
            async {
                limit.withPermit {
                    val sample = firstPages[term]
                    buildList {
                        for (index in first..last) {
                            if (sample != null && index > sample.pages) break
                            val page = if (index == 1 && sample != null) sample
                                else searchPage(term, index, tag = tags.isNotEmpty(), resolveID = false)
                            add(page)
                            if (index >= page.pages) break
                        }
                    }
                }
            }
        }.awaitAll().flatten()
        val candidates = pages.flatMap { page ->
            if (text != null && page.query !in exact) page.comics.filter { TextMatch.titleMatches(it.title, text) }
            else page.comics
        }.distinctBy { it.key }
        val full = candidates.map { candidate ->
            async {
                try { detail(candidate).also { cache(it) } } catch (_: DetailUnavailable) { null }
            }
        }.awaitAll().filterNotNull()
        val matches = full.filter { comic ->
            if (text != null) TextMatch.ordinary(comic, text) else tags.all { TextMatch.hasTag(comic, it) }
        }
        SearchBatch(matches, pages.any { it.pages > last })
    }

    suspend fun authors(comic: Comic): List<String> {
        val detail = if (platform == Platform.JM) request("/album", mapOf("id" to comic.id))
        else request("comics/${comic.id}").getJSONObject("comic")
        return (detail.optJSONArray("author")?.strings() ?: listOf(detail.optString("author")))
            .map(String::trim).filter(String::isNotEmpty).distinct()
    }

    suspend fun works(author: String, page: Int): SearchBatch {
        if (platform == Platform.PICA) {
            val result = searchPage(author, page)
            val verified = result.comics.map { candidate ->
                try { candidate.takeIf { authors(it).any { value -> TextMatch.normalize(value) == TextMatch.normalize(author) } } }
                catch (_: DetailUnavailable) { null }
            }.filterNotNull()
            return SearchBatch(verified, page < result.pages)
        }
        val result = request("/search", mapOf("search_query" to author, "page" to "$page", "main_tag" to "2", "o" to "mr", "t" to "a"))
        val rows = result.getJSONArray("content").objects().map { comic(it) }
        return SearchBatch(rows, page * 20 < result.optInt("total", rows.size))
    }

    private suspend fun paginated(route: String,key: String): List<JSONObject> {
        val all=mutableListOf<JSONObject>();val signatures=mutableSetOf<String>();var n=1;var pages=1
        do{val d=request(route,mapOf("page" to "$n")).getJSONObject(key);pages=d.getInt("pages").coerceAtLeast(1);require(pages<=10000);val rows=d.getJSONArray("docs").objects();val sig=rows.joinToString{it.optString("_id",it.optString("id",it.optString("order")))};require((rows.isEmpty()&&pages==1)||sig.isNotEmpty()&&signatures.add(sig)){"章节分页重复或缺失"};all+=rows;n++}while(n<=pages);return all
    }
    suspend fun manifest(c: Comic): List<Page> {
        val output=mutableListOf<Page>()
        if(platform==Platform.JM){val album=request("/album",mapOf("id" to c.id));val chapters=album.optJSONArray("series")?.objects()?.sortedBy{it.optInt("sort")}?.map{it.optString("id")}.orEmpty().ifEmpty{listOf(c.id)}
            for(id in chapters){val chapter=request("/chapter",mapOf("id" to id));val html=request("/chapter_view_template",mapOf("id" to id,"mode" to "vertical","page" to "0","app_img_shunt" to "1","express" to "off","v" to "${System.currentTimeMillis()/1000}")).getString("html");val scramble=Regex("(?i)(?:scramble[_-]?id)\\s*[\"']?\\s*[:=]\\s*[\"']?(\\d+)").find(html)?.groupValues?.get(1)?.toIntOrNull()?:Int.MAX_VALUE
                chapter.getJSONArray("images").strings().forEach { file->require(!file.contains('/')&&!file.contains(".."));output+=Page("https://${prefs.imageHosts().first()}/media/photos/$id/$file",id,file,scramble) }}
        }else{for(ep in paginated("comics/${c.id}/eps","eps").sortedBy{it.getInt("order")})for(p in paginated("comics/${c.id}/order/${ep.getInt("order")}/pages","pages")){output+=Page(mediaURL(p.getJSONObject("media")),"${ep.getInt("order")}","${output.size}.jpg")}}
        require(output.isNotEmpty()){"漫画没有可下载页面"};return output
    }
    companion object {
        fun mediaURL(m: JSONObject): String { val root=m.getString("fileServer").trimEnd('/').toHttpUrl();require(root.isHttps && root.username.isEmpty() && root.password.isEmpty() && root.query==null && root.fragment==null);val path=m.getString("path").trimStart('/');require(path.isNotEmpty() && path.split('/').none{it==".."});return (root.toString().trimEnd('/')+if(root.encodedPath.trimEnd('/').endsWith("/static"))"/$path" else "/static/$path").replace("/static/static/","/static/") }
    }
}
