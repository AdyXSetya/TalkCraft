package com.talkcraft.app

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

class Llm(ctx: Context) {
    private val prefs = ctx.getSharedPreferences("llm", Context.MODE_PRIVATE)
    private val libs = ctx.applicationInfo.nativeLibraryDir
    val model = File(ctx.filesDir, "model.gguf")
    val mmproj = File(ctx.filesDir, "mmproj.gguf")
    private val log = File(ctx.filesDir, "llama.log")
    private var proc: Process? = null
    @Volatile private var startedAt = 0L

    /** Status impor berkas dari pemilih Android (dibaca UI lewat /llm). */
    @Volatile var importing = ""          // "model", "mmproj", atau kosong
    @Volatile var importPct = 0
    @Volatile var importError = ""

    /** Nama asli berkas yang dipilih pengguna (berkas di app selalu bernama model.gguf / mmproj.gguf). */
    fun nameOf(f: File): String = if (f.exists()) prefs.getString(f.name, null) ?: f.name else ""
    fun elapsed(): Long = if (startedAt == 0L) 0 else (System.currentTimeMillis() - startedAt) / 1000

    /** Salin GGUF dari pemilih berkas ke penyimpanan app. Dipanggil dari thread latar. */
    fun importFile(cr: ContentResolver, uri: Uri, name: String, size: Long, forProj: Boolean) {
        val proj = forProj || name.contains("mmproj", true)
        val dest = if (proj) mmproj else model
        val tmp = File(dest.path + ".part")
        importError = ""; importPct = 0; importing = if (proj) "mmproj" else "model"
        try {
            require(!proj || model.exists()) { "Buka model dulu, baru mmproj" }
            require(size <= 0 || model.parentFile!!.usableSpace > size + (200L shl 20)) { "Ruang penyimpanan HP kurang (butuh ${size / 1000000} MB + cadangan)" }
            cr.openInputStream(uri)!!.use { i ->
                tmp.outputStream().use { o ->
                    val buf = ByteArray(1 shl 20); var done = 0L
                    while (true) {
                        val n = i.read(buf); if (n < 0) break
                        o.write(buf, 0, n); done += n
                        if (size > 0) importPct = (done * 100 / size).toInt().coerceIn(0, 100)
                    }
                }
            }
            val magic = tmp.inputStream().use { s -> ByteArray(4).also { s.read(it) } }
            require(String(magic) == "GGUF") { "Bukan berkas .gguf" }
            stop()
            if (!proj) { mmproj.delete(); prefs.edit().remove(mmproj.name).apply() }
            dest.delete(); require(tmp.renameTo(dest)) { "Gagal menyimpan berkas" }
            prefs.edit().putString(dest.name, name).apply()
            start()
        } catch (e: Throwable) {
            tmp.delete()
            importError = e.message ?: e.toString()
        } finally { importing = "" }
    }

    /** Ukuran konteks (token). Bawaan 8192: HP RAM besar sanggup jauh lebih, atur dari UI (Setelan > AI). */
    fun ctxSize(): Int = prefs.getInt("ctx", DEFAULT_CTX).coerceIn(1024, 262144)
    fun setCtx(n: Int) { prefs.edit().putInt("ctx", n.coerceIn(1024, 262144)).apply() }

    @Synchronized fun start() {
        if (!model.exists() || proc?.isAlive == true) return
        val args = mutableListOf("$libs/libllama_server.so", "-m", model.path, "--host", "127.0.0.1",
            "--port", "$PORT", "-c", "${ctxSize()}", "--jinja", "-t", "${threads()}")
        if (mmproj.exists()) args += listOf("--mmproj", mmproj.path)
        startedAt = System.currentTimeMillis()
        val pb = ProcessBuilder(args).directory(File(libs))
        pb.environment()["LD_LIBRARY_PATH"] = libs
        proc = pb.redirectErrorStream(true).redirectOutput(log).start()
    }

    /** Pakai core besar saja (core kecil memperlambat llama.cpp dan berebut dengan RVC). Ganti lewat berkas filesDir/llm_threads.txt. */
    private fun threads(): Int =
        File(model.parent, "llm_threads.txt").takeIf { it.isFile }?.readText()?.trim()?.toIntOrNull()?.coerceIn(1, 16)
            ?: (Runtime.getRuntime().availableProcessors() / 2).coerceIn(2, 4)

    @Synchronized fun stop() { proc?.destroy(); proc?.waitFor(); proc = null }

    fun state(): String = when {
        !model.exists() -> "none"
        proc?.isAlive != true -> "error"
        healthy() -> "ready"
        else -> "loading"
    }

    fun error(): String = if (log.exists()) log.readLines().takeLast(3).joinToString(" ") else ""

    private fun healthy() = try {
        (URL("http://127.0.0.1:$PORT/health").openConnection() as HttpURLConnection)
            .apply { connectTimeout = 500; readTimeout = 500 }.responseCode == 200
    } catch (e: Exception) { false }

    companion object { const val PORT = 8080; const val DEFAULT_CTX = 8192 }
}