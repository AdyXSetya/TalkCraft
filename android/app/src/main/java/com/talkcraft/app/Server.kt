package com.talkcraft.app

import android.content.Context
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.net.URLDecoder
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import kotlin.concurrent.thread

class Server(private val ctx: Context, private val llm: Llm, private val tts: Tts, private val rvc: Rvc,
             private val pick: (String) -> Unit, private val note: (String) -> Unit) {
    private lateinit var socket: ServerSocket
    private val prefs = ctx.getSharedPreferences("ui", Context.MODE_PRIVATE)

    fun start() {
        socket = ServerSocket(PORT, 50, InetAddress.getByName("127.0.0.1"))
        thread { while (!socket.isClosed) try { val s = socket.accept(); thread { handle(s) } } catch (e: Exception) { } }
    }

    fun stop() = socket.close()

    private fun line(i: InputStream): String {
        val b = StringBuilder()
        while (true) { val c = i.read(); if (c < 0 || c == '\n'.code) break; if (c != '\r'.code) b.append(c.toChar()) }
        return b.toString()
    }

    private fun handle(s: Socket) = try {
        s.use {
            val i = s.getInputStream().buffered()
            val first = line(i).split(" ")
            val head = generateSequence { line(i).ifEmpty { null } }
                .associate { it.substringBefore(":").lowercase() to it.substringAfter(":").trim() }
            val len = head["content-length"]?.toLongOrNull() ?: 0L
            val origin0 = head["origin"]
            if (first[0] == "POST" && first[1].substringBefore("?") == "/voice/upload") {
                // Berkas besar (.pth, .onnx) dialirkan ke disk, tidak dimuat ke RAM.
                if (origin0 != null && origin0 != "http://127.0.0.1:$PORT") return@use send(s.getOutputStream(), 403, "{}")
                return@use upload(i, len, first[1].substringAfter("filename=", "").substringBefore("&"), s.getOutputStream())
            }
            if (first[0] == "POST" && first[1].substringBefore("?") == "/avatar/upload") {
                if (origin0 != null && origin0 != "http://127.0.0.1:$PORT") return@use send(s.getOutputStream(), 403, "{}")
                return@use uploadAvatar(i, len, first[1].substringAfter("?", ""), s.getOutputStream())
            }
            val body = ByteArray(len.toInt())
            var n = 0
            while (n < body.size) { val r = i.read(body, n, body.size - n); if (r < 0) break; n += r }
            val origin = head["origin"]
            if (origin != null && origin != "http://127.0.0.1:$PORT") send(s.getOutputStream(), 403, "{}")
            else route(first[0], first[1], body, s.getOutputStream(), head["range"])
        }
    } catch (e: Exception) { }

    private fun send(o: OutputStream, code: Int, data: ByteArray, type: String, extra: String = "") {
        o.write("HTTP/1.1 $code X\r\nContent-Type: $type\r\nContent-Length: ${data.size}\r\n${extra}Connection: close\r\n\r\n".toByteArray())
        o.write(data)
    }

    private fun send(o: OutputStream, code: Int, json: String) = send(o, code, json.toByteArray(), "application/json")

    private fun upload(i: InputStream, len: Long, rawName: String, o: OutputStream) {
        val name = safeName(URLDecoder.decode(rawName, "UTF-8"))
        val dir = File(ctx.filesDir, "imports/voices").apply { mkdirs() }
        val tmp = File(dir, "$name.part")
        try {
            var left = len
            val buf = ByteArray(1 shl 16)
            tmp.outputStream().use { out ->
                while (left > 0) { val r = i.read(buf, 0, minOf(buf.size.toLong(), left).toInt()); if (r < 0) break; out.write(buf, 0, r); left -= r }
            }
            require(left == 0L) { "unggahan terputus" }
            val dest = File(dir, name); dest.delete(); require(tmp.renameTo(dest)) { "gagal menyimpan" }
            note("Tersalin: $name (${dest.length() / 1000000} MB)")
            send(o, 200, JSONObject().put("ok", true).put("name", name).put("size", dest.length()).toString())
        } catch (e: Exception) {
            tmp.delete()
            send(o, 500, JSONObject().put("error", e.message ?: "gagal").toString())
        }
    }

    private fun asset(p: String) = ctx.assets.open(p).use { it.readBytes() }

    /** Berkas avatar VRM + three.js (assets/web/vrm, assets/web/vendor). Dialirkan, tidak dimuat utuh ke RAM (model .vrm belasan MB). */
    private val webTypes = mapOf("js" to "text/javascript; charset=utf-8", "json" to "application/json; charset=utf-8",
        "vrm" to "model/gltf-binary", "zip" to "application/zip", "vrma" to "model/gltf-binary", "bvmd" to "application/octet-stream", "vmd" to "application/octet-stream", "mp3" to "audio/mpeg", "ogg" to "audio/ogg", "wav" to "audio/wav", "m4a" to "audio/mp4", "glb" to "model/gltf-binary", "txt" to "text/plain; charset=utf-8",
        "svg" to "image/svg+xml", "png" to "image/png", "jpg" to "image/jpeg", "jpeg" to "image/jpeg", "webp" to "image/webp",
        "gif" to "image/gif", "avif" to "image/avif", "mp4" to "video/mp4", "webm" to "video/webm")
    private fun serveWeb(o: OutputStream, p: String) {
        val rel = URLDecoder.decode(p, "UTF-8").trimStart('/')
        val type = webTypes[rel.substringAfterLast('.', "").lowercase()]
        if (type == null || rel.split('/').any { it.isEmpty() || it == "." || it == ".." }) return send(o, 404, "{}")
        try {
            ctx.assets.open("web/$rel").use { ins ->
                o.write("HTTP/1.1 200 X\r\nContent-Type: $type\r\nConnection: close\r\n\r\n".toByteArray())
                ins.copyTo(o, 1 shl 16)
            }
        } catch (e: java.io.FileNotFoundException) { send(o, 404, "{}") }
    }

    // ---------- avatar: model VRM + background (bawaan di assets/web, milik pengguna di filesDir/avatar) ----------
    private val avExts = mapOf("model" to setOf("vrm", "zip"), "anim" to setOf("vrma", "bvmd", "vmd", "mp3", "ogg", "wav", "m4a"), "bg" to setOf("png", "jpg", "jpeg", "webp", "gif", "svg", "avif", "mp4", "webm"))
    private val avDirName = mapOf("model" to "models", "anim" to "anims", "bg" to "backgrounds")
    private fun avDir(kind: String) = File(ctx.filesDir, "avatar/${avDirName[kind]}")
    private fun ext(n: String) = n.substringAfterLast('.', "").lowercase()
    private fun enc(n: String) = java.net.URLEncoder.encode(n, "UTF-8").replace("+", "%20")

    private fun avList(): String {
        fun scan(kind: String, builtinDir: String): JSONArray {
            val arr = JSONArray()
            fun add(n: String, builtin: Boolean, size: Long) {
                val e = ext(n); if (e !in avExts[kind]!!) return
                val url = if (builtin) "/$builtinDir/${enc(n)}" else "/avatar/file/${avDirName[kind]}/${enc(n)}"
                arr.put(JSONObject().put("id", (if (builtin) "b:" else "u:") + n).put("name", n.substringBeforeLast('.')).put("file", n)
                    .put("url", url).put("builtin", builtin).put("type", if (e == "mp4" || e == "webm") "video" else "image")
                    .put("size_mb", Math.round(size / 1e5) / 10.0))
            }
            (ctx.assets.list("web/$builtinDir") ?: emptyArray()).sortedBy { it.lowercase() }.forEach { add(it, true, 0) }
            (avDir(kind).listFiles() ?: emptyArray()).filter { it.isFile }.sortedBy { it.name.lowercase() }.forEach { add(it.name, false, it.length()) }
            return arr
        }
        return JSONObject().put("models", scan("model", "vrm")).put("backgrounds", scan("bg", "bg")).put("animations", scan("anim", "anim")).toString()
    }

    private fun serveFile(o: OutputStream, f: File, type: String, range: String?) {
        val len = f.length(); var start = 0L; var end = len - 1; var code = 200
        val m = range?.let { Regex("bytes=(\\d*)-(\\d*)").matchEntire(it.trim()) }
        if (m != null && (m.groupValues[1].isNotEmpty() || m.groupValues[2].isNotEmpty())) {
            val a = m.groupValues[1]; val b = m.groupValues[2]
            if (a.isEmpty()) start = maxOf(0L, len - b.toLong()) else { start = a.toLong(); if (b.isNotEmpty()) end = minOf(end, b.toLong()) }
            if (start > end || start >= len) { o.write("HTTP/1.1 416 X\r\nContent-Range: bytes */$len\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".toByteArray()); return }
            code = 206
        }
        val cr = if (code == 206) "Content-Range: bytes $start-$end/$len\r\n" else ""
        o.write("HTTP/1.1 $code X\r\nContent-Type: $type\r\nAccept-Ranges: bytes\r\nContent-Length: ${end - start + 1}\r\n${cr}Connection: close\r\n\r\n".toByteArray())
        java.io.RandomAccessFile(f, "r").use { raf ->
            raf.seek(start); var left = end - start + 1; val buf = ByteArray(1 shl 16)
            while (left > 0) { val r = raf.read(buf, 0, minOf(buf.size.toLong(), left).toInt()); if (r < 0) break; o.write(buf, 0, r); left -= r }
        }
    }

    private fun serveAvatarFile(o: OutputStream, p: String, range: String?) {
        val parts = URLDecoder.decode(p.removePrefix("/avatar/file/"), "UTF-8").split("/")
        val kind = avDirName.entries.firstOrNull { it.value == parts.getOrNull(0) }?.key
        val type = parts.getOrNull(1)?.let { webTypes[ext(it)] }
        if (parts.size != 2 || kind == null || type == null || ext(parts[1]) !in avExts[kind]!! || parts[1] in setOf("", ".", "..")) return send(o, 404, "{}")
        val f = File(avDir(kind), safeName(parts[1]))
        if (!f.isFile) return send(o, 404, "{}")
        serveFile(o, f, type, range)
    }

    private fun uploadAvatar(i: InputStream, len: Long, query: String, o: OutputStream) {
        fun q(k: String) = query.split("&").firstOrNull { it.startsWith("$k=") }?.substringAfter("=")?.let { URLDecoder.decode(it, "UTF-8") } ?: ""
        val kind = q("kind"); val name = safeName(q("filename"))
        if (kind !in avExts || ext(name) !in avExts[kind]!!) return send(o, 400, JSONObject().put("error", "jenis berkas tidak didukung").toString())
        if (len <= 0 || len > 500L * 1024 * 1024) return send(o, 400, JSONObject().put("error", "ukuran berkas tidak valid (maks 500 MB)").toString())
        val dir = avDir(kind).apply { mkdirs() }
        if (dir.usableSpace < len + 50L * 1024 * 1024) return send(o, 507, JSONObject().put("error", "ruang penyimpanan tidak cukup").toString())
        val tmp = File(dir, "$name.part")
        try {
            var left = len; val buf = ByteArray(1 shl 16)
            tmp.outputStream().use { out -> while (left > 0) { val r = i.read(buf, 0, minOf(buf.size.toLong(), left).toInt()); if (r < 0) break; out.write(buf, 0, r); left -= r } }
            require(left == 0L) { "unggahan terputus" }
            val dest = File(dir, name); dest.delete(); require(tmp.renameTo(dest)) { "gagal menyimpan" }
            send(o, 200, JSONObject().put("ok", true).put("id", "u:$name").put("name", name).toString())
        } catch (e: Exception) { tmp.delete(); send(o, 500, JSONObject().put("error", e.message ?: "gagal").toString()) }
    }

    private fun pickVoice(want: String?): String? {
        val vs = rvc.voices()
        return if (want != null && want in vs) want else vs.firstOrNull()
    }

    /** Cache hasil kalimat yang persis sama (sapaan, jawaban standar). 12 entri terakhir, cukup kecil untuk RAM. */
    private val cache = object : LinkedHashMap<String, ByteArray>(16, 0.75f, true) {
        override fun removeEldestEntry(e: MutableMap.MutableEntry<String, ByteArray>) = size > 12
    }

    private fun speak(o: OutputStream, j: JSONObject) {
        val text = j.optString("text").trim().take(600)
        if (tts.phase != "ready" || text.isEmpty()) return send(o, 503, "suara belum siap".toByteArray(), "text/plain; charset=utf-8")
        val key = "${rvc.stamp}|${tts.current}|${j.optString("voice")}|${j.optInt("pitch", 0)}|$text"
        synchronized(cache) { cache[key] }?.let { return send(o, 200, it, "audio/wav", "X-Tts-Ms: 0\r\nX-Rvc-Ms: 0\r\n") }
        try {
            val t0 = System.currentTimeMillis()
            val (base, sr) = tts.generate(text)
            val t1 = System.currentTimeMillis()
            val voice = pickVoice(j.optString("voice").ifEmpty { null })
            val base_ = base to sr
            var out = base_
            if (voice != null && rvc.engineFiles()) {
                try {
                    val r = rvc.convert(RvcDsp.resample(base, sr, RvcDsp.SR), voice, j.optInt("pitch", 0))
                    if (r != null) out = r
                } catch (e: Throwable) { Log.e(Rvc.TAG, "RVC gagal, pakai suara Piper", e) }
            }
            val ms = "X-Tts-Ms: ${t1 - t0}\r\nX-Rvc-Ms: ${System.currentTimeMillis() - t1}\r\nX-Rvc-Detail: ${rvc.lastTiming}\r\n"
            val wav = Tts.toWav(out.first, out.second)
            if (out !== base_) synchronized(cache) { cache[key] = wav }
            send(o, 200, wav, "audio/wav", ms)
        } catch (e: Throwable) {
            Log.e(Rvc.TAG, "speak gagal", e)
            send(o, 500, (e.message ?: e.toString()).toByteArray(), "text/plain; charset=utf-8")
        }
    }

    private fun route(method: String, url: String, body: ByteArray, o: OutputStream, range: String? = null) {
        val p = url.substringBefore("?")
        val req = { JSONObject(String(body).ifEmpty { "{}" }) }
        when {
            p == "/" -> send(o, 200, asset("index.html"), "text/html; charset=utf-8")
            p.startsWith("/vrm/") || p.startsWith("/vendor/") || p.startsWith("/bg/") -> serveWeb(o, p)
            p == "/avatar/list" -> send(o, 200, avList())
            p.startsWith("/avatar/file/") -> serveAvatarFile(o, p, range)
            p == "/avatar/delete" -> {
                val j = req(); val kind = j.optString("kind"); val name = safeName(j.optString("name"))
                if (kind !in avExts || ext(name) !in avExts[kind]!!) return send(o, 400, JSONObject().put("error", "berkas tidak valid").toString())
                val f = File(avDir(kind), name)
                if (!f.isFile) send(o, 404, JSONObject().put("error", "berkas tidak ada").toString())
                else { f.delete(); send(o, 200, """{"ok":true}""") }
            }
            p == "/lang" -> {
                val list = JSONArray()
                ctx.assets.list("lang")!!.forEach { f ->
                    val m = JSONObject(String(asset("lang/$f"))).optJSONObject("_meta")
                    val code = f.removeSuffix(".json")
                    list.put(JSONObject().put("code", code).put("name", m?.optString("name") ?: code)
                        .put("native", m?.optString("native") ?: code).put("dir", "ltr"))
                }
                send(o, 200, JSONObject().put("languages", list).put("default", "en")
                    .put("current", prefs.getString("lang", "id")).put("theme", prefs.getString("theme", "")).toString())
            }
            p.startsWith("/lang/") && p.substring(6).matches(Regex("[a-zA-Z_-]+")) ->
                send(o, 200, asset("lang/${p.substring(6)}.json"), "application/json; charset=utf-8")
            p == "/app/pref" -> { val j = req(); prefs.edit().putString(j.getString("key"), j.getString("value")).apply(); send(o, 200, """{"ok":true}""") }
            p == "/llm" -> {
                val st = llm.state()
                val fj = { f: File -> if (f.exists()) JSONObject().put("name", llm.nameOf(f)).put("size_mb", f.length() / 1000000) else null }
                val models = JSONArray()
                if (llm.model.exists()) models.put(JSONObject().put("name", "model").put("title", llm.nameOf(llm.model))
                    .put("size_mb", llm.model.length() / 1000000).put("audio", llm.mmproj.exists()))
                val j = JSONObject().put("state", st).put("current", "model").put("models", models)
                    .put("warm", if (st == "ready") "done" else "").put("error", if (st == "error") llm.error() else "")
                    .put("elapsed", llm.elapsed()).put("dir", "penyimpanan aplikasi").put("custom", false)
                    .put("ctx", llm.ctxSize()).put("ctx_user", true).put("mobile", true).put("importing", llm.importing).put("import_pct", llm.importPct).put("import_error", llm.importError)
                fj(llm.model)?.let { j.put("file", it) }
                fj(llm.mmproj)?.let { j.put("mmproj", it) }
                send(o, 200, j.toString())
            }
            p == "/app/folder" -> { req().optString("what").takeIf { it in setOf("llm", "mmproj", "voices", "tts") }?.let(pick); send(o, 200, """{"ok":true,"cancelled":true}""") }
            p == "/llm/ctx" -> { llm.setCtx(req().optInt("ctx", Llm.DEFAULT_CTX)); llm.stop(); llm.start(); send(o, 200, """{"ok":true}""") }
            p == "/llm/restart" || p == "/llm/select" -> { llm.stop(); llm.start(); send(o, 200, """{"ok":true}""") }
            p == "/speak" -> speak(o, req())
            p == "/voice/health" -> {
                val ok = tts.phase == "ready"
                val vs = rvc.voices()
                send(o, if (ok) 200 else 503, JSONObject().put("ok", ok).put("phase", tts.phase).put("error", tts.error)
                    .put("model", pickVoice(null) ?: "-").put("tts", tts.current).put("device", "CPU").put("rvc", rvc.engineFiles() && vs.isNotEmpty()).toString())
            }
            p == "/tts" -> {
                val list = JSONArray(); tts.voices().forEach { list.put(JSONObject().put("name", it.first).put("lang", it.second)) }
                val pend = JSONArray(); tts.pending.forEach { pend.put(it) }
                send(o, 200, JSONObject().put("models", list).put("current", tts.current).put("builtin", Tts.NAME).put("dir", "penyimpanan aplikasi").put("custom", false)
                    .put("mobile", true).put("busy", tts.busy).put("pending", pend).put("import_error", tts.importError).toString())
            }
            p == "/tts/select" -> try {
                tts.select(req().getString("name")); synchronized(cache) { cache.clear() }
                send(o, 200, """{"ok":true}""")
            } catch (e: Exception) { send(o, 400, JSONObject().put("error", e.message ?: "gagal").toString()) }
            p == "/tts/delete" -> try {
                tts.remove(req().getString("name")); synchronized(cache) { cache.clear() }
                send(o, 200, """{"ok":true}""")
            } catch (e: Exception) { send(o, 400, JSONObject().put("error", e.message ?: "gagal").toString()) }
            p == "/voice/delete" -> try {
                rvc.remove(req().getString("name")); synchronized(cache) { cache.clear() }
                send(o, 200, """{"ok":true}""")
            } catch (e: Exception) { send(o, 400, JSONObject().put("error", e.message ?: "gagal").toString()) }
            p == "/rvc/int8" -> try {
                rvc.setInt8(req().getBoolean("on")); synchronized(cache) { cache.clear() }
                send(o, 200, """{"ok":true}""")
            } catch (e: Exception) { send(o, 400, JSONObject().put("error", e.message ?: "gagal").toString()) }
            p == "/voices" -> {
                val list = JSONArray(); rvc.voices().forEach { list.put(JSONObject().put("name", it).put("index", false).put("size_mb", rvc.sizeMb(it)).put("int8", rvc.hasVoiceInt8(it))) }
                send(o, 200, JSONObject().put("dir", rvc.base.absolutePath).put("custom", false).put("voices", list)
                    .put("current", pickVoice(null) ?: "").put("pitch", 0).put("pending", JSONArray(rvc.pending))
                    .put("mobile", true).put("busy", rvc.busy).put("import_error", rvc.importError).put("engine", rvc.engineFiles())
                    .put("engine_error", if (rvc.phase == "error") rvc.error else "")
                    .put("engine_int8", rvc.hasEngineInt8()).put("use_int8", rvc.useInt8).toString())
            }
            p == "/rvc/tune/status" -> {
                val rs = JSONArray(); rvc.tuneResults.forEach { rs.put(JSONObject().put("label", it.label).put("ms", it.ms).put("audio_ms", it.audioMs)) }
                send(o, 200, JSONObject().put("running", rvc.tuneRunning).put("step", rvc.tuneStep).put("total", rvc.tuneTotal)
                    .put("error", rvc.tuneError).put("changed", rvc.tuneChanged).put("best", rvc.tuneBest).put("gain", rvc.tuneGain)
                    .put("rtf", rvc.tuneRtf).put("results", rs).toString())
            }
            p == "/rvc/tune" -> {
                val v = pickVoice(null)
                if (tts.phase != "ready" || v == null || !rvc.engineFiles()) send(o, 400, "RVC atau suara belum siap".toByteArray(), "text/plain; charset=utf-8")
                else {
                    val (a, sr) = tts.generate("Halo, ini tes kecepatan suara.")
                    rvc.tune(RvcDsp.resample(a, sr, RvcDsp.SR), v)
                    send(o, 200, """{"ok":true}""")
                }
            }
            p == "/voice/import" -> send(o, 200, """{"tool":false,"running":false,"results":{},"pending":[],"queue":[],"queued":[]}""")
            p.startsWith("/v1/") || p == "/props" || p == "/health" -> proxy(method, url, body, o)
            else -> send(o, 404, "{}")
        }
    }

    private fun proxy(method: String, url: String, body: ByteArray, o: OutputStream) {
        val up = try { Socket("127.0.0.1", Llm.PORT) } catch (e: Exception) { return send(o, 502, """{"error":"LLM belum siap"}""") }
        up.use {
            val w = up.getOutputStream()
            w.write("$method $url HTTP/1.0\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: ${body.size}\r\n\r\n".toByteArray())
            w.write(body); w.flush()
            val r = up.getInputStream()
            val buf = ByteArray(4096)
            while (true) { val n = r.read(buf); if (n < 0) break; o.write(buf, 0, n); o.flush() }
        }
    }

    companion object {
        const val PORT = 8081
        /** Buang jalur dan karakter aneh dari nama berkas. */
        fun safeName(n: String): String =
            n.substringAfterLast('/').substringAfterLast('\\').replace(Regex("[^A-Za-z0-9._() -]"), "_").trim().trimStart('.').ifEmpty { "berkas" }.take(120)
    }
}
