package com.talkcraft.app

import android.content.Context
import com.k2fsa.sherpa.onnx.OfflineTts
import com.k2fsa.sherpa.onnx.OfflineTtsConfig
import com.k2fsa.sherpa.onnx.OfflineTtsModelConfig
import com.k2fsa.sherpa.onnx.OfflineTtsVitsModelConfig
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.concurrent.thread

class Tts(private val ctx: Context) {
    @Volatile var phase = "warming"
    @Volatile var error = ""
    @Volatile var current = NAME
    @Volatile var busy = false            // sedang menyalin / mengonversi suara dari pemilih berkas
    @Volatile var importError = ""
    @Volatile var pending: List<String> = emptyList()   // .onnx yang menunggu pasangan .onnx.json (atau sebaliknya)
    private var engine: OfflineTts? = null
    private val importLock = Any()
    private val prefs = ctx.getSharedPreferences("tts", Context.MODE_PRIVATE)
    private val dir = File(ctx.filesDir, "tts")                   // suara bawaan + espeak-ng-data (dipakai bersama)
    private val userDir = File(ctx.filesDir, "piper")             // suara tambahan: piper/<nama>/{model.onnx,tokens.txt,meta.json}
    private val inbox = File(ctx.filesDir, "imports/tts")

    fun start() = thread {
        try {
            val done = File(dir, ".done")
            if (!done.exists()) { copy("tts", dir); done.createNewFile() }
            val want = prefs.getString("voice", NAME) ?: NAME
            val name = if (want == NAME || File(userDir, "$want/model.onnx").exists()) want else NAME
            engine = build(name); current = name; phase = "ready"
        } catch (e: Throwable) { error = e.toString(); phase = "error" }
    }

    private fun build(name: String): OfflineTts {
        val m = if (name == NAME) File(dir, "$NAME.onnx") else File(userDir, "$name/model.onnx")
        val tok = if (name == NAME) File(dir, "tokens.txt") else File(userDir, "$name/tokens.txt")
        val vits = OfflineTtsVitsModelConfig(model = m.path, tokens = tok.path, dataDir = "$dir/espeak-ng-data")
        return OfflineTts(config = OfflineTtsConfig(model = OfflineTtsModelConfig(vits = vits, numThreads = 2)))
    }

    /** Daftar suara: bawaan dulu, lalu yang ditambahkan pengguna. Pasangan (nama, bahasa). */
    fun voices(): List<Pair<String, String>> {
        val own = userDir.listFiles { f -> File(f, "model.onnx").exists() }?.sortedBy { it.name }?.map {
            it.name to (try { JSONObject(File(it, "meta.json").readText()).optString("lang") } catch (e: Exception) { "" }) } ?: emptyList()
        return listOf(NAME to "Indonesian") + own
    }

    /**
     * Hapus suara tambahan (suara bawaan tidak bisa dihapus). Kalau yang dihapus sedang dipakai,
     * pindah dulu ke suara bawaan (dimuat sekarang, bukan di latar) baru foldernya dihapus.
     */
    fun remove(name: String) = synchronized(importLock) {
        require(name != NAME) { "Suara bawaan tidak bisa dihapus" }
        require(voices().any { it.first == name }) { "Suara tidak ditemukan: $name" }   // nama harus dari daftar, bukan jalur bebas
        if (current == name) require(load(NAME)) { importError.ifEmpty { "Gagal pindah ke suara bawaan" } }
        require(File(userDir, name).deleteRecursively()) { "Gagal menghapus $name" }
    }

    /** Ganti suara dasar. Memuat mesin baru di latar; /speak membalas 503 selama itu. */
    fun select(name: String) {
        require(voices().any { it.first == name }) { "Suara tidak ditemukan: $name" }
        if (name == current && phase == "ready") return
        phase = "warming"
        thread { load(name) }
    }

    private fun load(name: String): Boolean {
        return try {
            val e = build(name)
            synchronized(this) { val old = engine; engine = e; current = name; old?.release() }
            prefs.edit().putString("voice", name).apply(); error = ""; true
        } catch (t: Throwable) { importError = "Gagal memuat $name: ${t.message}"; false }
        finally { phase = if (engine != null) "ready" else "error" }
    }

    /**
     * Cari pasangan <nama>.onnx + <nama>.onnx.json di imports/tts, ubah jadi suara yang bisa dibaca sherpa-onnx.
     * Berkas Piper asli tidak punya metadata sherpa dan tokens.txt, jadi dua-duanya dibuat di sini.
     */
    fun scanImports() = synchronized(importLock) {
        busy = true; importError = ""
        try {
            val files = inbox.listFiles()?.filter { !it.name.endsWith(".part") } ?: emptyList()
            val models = files.filter { it.name.endsWith(".onnx", true) }
            val jsons = files.filter { it.name.endsWith(".json", true) }
            val used = mutableSetOf<File>(); val errs = mutableListOf<String>(); var last: String? = null
            for (m in models) {
                val base = m.name.dropLast(5)
                val j = jsons.firstOrNull { it.name.equals("${m.name}.json", true) || it.name.equals("$base.json", true) } ?: continue
                try { convert(base, m, j); used += m; used += j; last = base }
                catch (e: Throwable) { errs += "${m.name}: ${e.message}"; used += m; used += j }
            }
            used.forEach { it.delete() }
            pending = inbox.listFiles()?.filter { !it.name.endsWith(".part") }?.map { it.name }?.sorted() ?: emptyList()
            if (errs.isNotEmpty()) importError = errs.joinToString("; ")
            last?.let { select(it) }
        } finally { busy = false }
    }

    private fun convert(name: String, onnx: File, json: File) {
        require(name != NAME) { "Nama sama dengan suara bawaan, ganti nama berkasnya" }
        val j = try { JSONObject(json.readText()) } catch (e: Exception) { throw IllegalArgumentException("bukan .onnx.json yang valid") }
        val map = j.optJSONObject("phoneme_id_map") ?: throw IllegalArgumentException("bukan .onnx.json Piper (tidak ada phoneme_id_map)")
        require(j.optString("phoneme_type", "espeak") == "espeak") { "hanya suara Piper berbasis espeak yang didukung" }
        val voice = j.optJSONObject("espeak")?.optString("voice").orEmpty()
        require(voice.isNotEmpty()) { "voice espeak tidak tercantum di .onnx.json" }
        val dict = voice.substringBefore('-').substringBefore('_')
        require(File(dir, "espeak-ng-data/${dict}_dict").exists()) { "bahasa '$voice' belum didukung (APK hanya membawa kamus espeak id dan en)" }
        require(onnx.length() > 1_000_000) { ".onnx terlalu kecil, bukan model Piper" }
        val lang = j.optJSONObject("language")?.optString("name_english").orEmpty().ifEmpty { j.optJSONObject("language")?.optString("code").orEmpty() }.ifEmpty { voice }
        val rate = j.optJSONObject("audio")?.optInt("sample_rate", 22050) ?: 22050
        val out = File(userDir, name)
        val tmp = File(userDir, "$name.tmp").apply { deleteRecursively(); mkdirs() }
        try {
            // model.onnx = berkas asli + metadata sherpa di akhir (field metadata_props protobuf; menambah di ujung itu sah)
            File(tmp, "model.onnx").outputStream().use { o ->
                onnx.inputStream().use { it.copyTo(o, 1 shl 20) }
                listOf("model_type" to "vits", "comment" to "piper", "language" to lang, "voice" to voice, "has_espeak" to "1",
                    "n_speakers" to j.optInt("num_speakers", 1).toString(), "sample_rate" to rate.toString())
                    .forEach { (k, v) -> o.write(metaEntry(k, v)) }
            }
            File(tmp, "tokens.txt").writeText(map.keys().asSequence().joinToString("") { "$it ${map.getJSONArray(it).getInt(0)}\n" })
            File(tmp, "meta.json").writeText(JSONObject().put("lang", lang).put("rate", rate).toString())
            out.deleteRecursively(); require(tmp.renameTo(out)) { "gagal menyimpan suara" }
            // uji muat sekali; kalau gagal, buang supaya tidak tersisa suara rusak
            val test = try { build(name) } catch (e: Throwable) { out.deleteRecursively(); throw IllegalArgumentException("model tidak bisa dimuat (${e.message})") }
            test.release()
        } finally { tmp.deleteRecursively() }
    }

    private fun varint(n: Int): ByteArray {
        var v = n; val o = ByteArrayOutputStream()
        while (v >= 0x80) { o.write((v and 0x7f) or 0x80); v = v ushr 7 }
        o.write(v); return o.toByteArray()
    }

    private fun metaEntry(k: String, v: String): ByteArray {
        val kb = k.toByteArray(); val vb = v.toByteArray()
        val body = ByteArrayOutputStream().apply { write(0x0a); write(varint(kb.size)); write(kb); write(0x12); write(varint(vb.size)); write(vb) }.toByteArray()
        return ByteArrayOutputStream().apply { write(0x72); write(varint(body.size)); write(body) }.toByteArray()
    }

    private fun copy(src: String, dst: File) {
        val children = ctx.assets.list(src)!!
        if (children.isEmpty()) ctx.assets.open(src).use { i -> dst.outputStream().use { i.copyTo(it) } }
        else { dst.mkdirs(); children.forEach { copy("$src/$it", File(dst, it)) } }
    }

    @Synchronized fun generate(text: String): Pair<FloatArray, Int> {
        val a = engine!!.generate(text, 0, 1.0f)
        require(a.samples.isNotEmpty()) { "Piper tidak menghasilkan audio untuk teks ini" }
        return trimSilence(a.samples, a.sampleRate) to a.sampleRate
    }

    fun wav(text: String): ByteArray = generate(text).let { toWav(it.first, it.second) }

    companion object {
        const val NAME = "id_ID-news_tts-medium"

        /** Buang hening di awal/akhir (RVC memprosesnya juga, durasi linear). Sisakan 30 ms depan dan 100 ms belakang. */
        fun trimSilence(x: FloatArray, sr: Int, thr: Float = 0.01f): FloatArray {
            var a = 0
            while (a < x.size && kotlin.math.abs(x[a]) < thr) a++
            if (a == x.size) return x                       // semuanya hening: biarkan
            var b = x.size - 1
            while (b > a && kotlin.math.abs(x[b]) < thr) b--
            val from = maxOf(0, a - sr * 30 / 1000)
            val to = minOf(x.size, b + 1 + sr * 100 / 1000)
            return if (from == 0 && to == x.size) x else x.copyOfRange(from, to)
        }

        fun toWav(samples: FloatArray, sampleRate: Int): ByteArray {
            val size = samples.size * 2
            val b = ByteBuffer.allocate(44 + size).order(ByteOrder.LITTLE_ENDIAN)
            b.put("RIFF".toByteArray()).putInt(36 + size).put("WAVEfmt ".toByteArray()).putInt(16)
            b.putShort(1).putShort(1).putInt(sampleRate).putInt(sampleRate * 2).putShort(2).putShort(16)
            b.put("data".toByteArray()).putInt(size)
            samples.forEach { b.putShort((it.coerceIn(-1f, 1f) * 32767).toInt().toShort()) }
            return b.array()
        }
    }
}
