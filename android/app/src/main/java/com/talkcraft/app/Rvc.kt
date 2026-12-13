package com.talkcraft.app

import ai.onnxruntime.OnnxJavaType
import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.content.Context
import android.util.Log
import org.json.JSONObject
import java.io.File
import java.util.zip.ZipFile
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.nio.FloatBuffer
import java.nio.LongBuffer
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * RVC di HP (port dari app/rvc_onnx.py). Berkas model TIDAK ada di APK. Cara memasukkannya:
 *   - dari UI ("Tambah suara..."): scanImports() menaruhnya di tempat yang sama dengan cara di bawah;
 *   - dari PC lewat push_rvc.bat (adb), ke:
 *       <files>/models/rvc/contentvec.onnx, swift.onnx
 *       <files>/models/voices/<nama>/voice.onnx + meta.json
 * remove() menghapus satu suara dari penyimpanan.
 * Belum didukung dibanding versi PC: index.npy (retrieval), model fp16, audio > 40 detik (dilewati, pakai suara Piper).
 */
class Rvc(ctx: Context) {
    private val assets = ctx.applicationContext.assets
    private val prefs = ctx.getSharedPreferences("rvc", Context.MODE_PRIVATE)
    /** Pakai berkas *_int8.onnx kalau ada (lebih kecil dan biasanya lebih cepat; kualitas harus didengar). Bisa dimatikan dari UI untuk A/B. */
    @Volatile var useInt8 = prefs.getBoolean("int8", true)

    val base = File(ctx.getExternalFilesDir(null) ?: ctx.filesDir, "models")
    val rvcDir = File(base, "rvc")
    val voicesDir = File(base, "voices")
    private val inbox = File(ctx.filesDir, "imports/voices")     // tempat pemilih berkas menaruh salinan sementara
    @Volatile var busy = false                                    // sedang memproses berkas dari pemilih
    @Volatile var importError = ""
    @Volatile var pending: List<String> = emptyList()             // berkas yang masih menunggu pasangannya
    @Volatile var stamp = 0                                       // naik tiap impor; dipakai agar cache kalimat tidak basi
    private val importLock = Any()

    private val env: OrtEnvironment by lazy { OrtEnvironment.getEnvironment() }
    private var emb: Sess? = null
    private var swift: Sess? = null
    private var voice: Voice? = null
    @Volatile var phase = "idle"       // idle | loading | ready | error
    @Volatile var error = ""

    private class Sess(val s: OrtSession)
    private class Voice(val name: String, val s: OrtSession, val sr: Int, val hidden: Int, val version: String)

    /** Jumlah core besar kira-kira (HP big.LITTLE: separuh dari total, 2..4). Core kecil malah memperlambat. */
    private val big = (Runtime.getRuntime().availableProcessors() / 2).coerceIn(2, 4)

    /** Pengaturan uji tanpa build ulang: models/rvc/rvc.cfg, satu baris `kunci=nilai` (voice, emb, spin, xnn, xnn_cv). */
    private fun readCfg(): Map<String, String> =
        File(rvcDir, "rvc.cfg").takeIf { it.isFile }?.readLines()?.mapNotNull {
            val i = it.indexOf('='); if (i > 0) it.substring(0, i).trim() to it.substring(i + 1).trim() else null
        }?.toMap() ?: emptyMap()
    @Volatile private var cfg: Map<String, String> = readCfg()
    @Volatile private var ovVoice: Int? = null      // sementara, dipakai saat tes kecepatan
    @Volatile private var ovSpin: Boolean? = null
    private fun cfgInt(k: String, d: Int) = cfg[k]?.toIntOrNull()?.coerceIn(1, 16) ?: d
    private val embThreads get() = cfgInt("emb", max(2, big - 1))   // contentvec berjalan paralel dengan swift (1 thread)
    private val voiceThreads get() = ovVoice ?: cfgInt("voice", big)
    private val voiceSpin get() = ovSpin ?: (cfg["spin"] == "1")
    private val pool = Executors.newSingleThreadExecutor { r -> Thread(r, "rvc-f0").apply { isDaemon = true } }
    @Volatile var lastTiming = ""
    @Volatile var lastVoiceMs = 0L
    @Volatile var lastAudioMs = 0L

    /**
     * contentvec_int8.onnx (hasil build/quantize_contentvec.py) dipakai kalau ada dan INT8 menyala.
     * Kalau hanya INT8 yang ada, dipakai walau INT8 dimatikan (tidak ada pilihan lain).
     */
    private fun contentvecFile(): File {
        val q = File(rvcDir, "contentvec_int8.onnx"); val f = File(rvcDir, "contentvec.onnx")
        return if (q.isFile && (useInt8 || !f.isFile)) q else f
    }

    /** Sama untuk suara: voice_int8.onnx (hasil build/quantize_voice.py) lawan voice.onnx. */
    private fun voiceFile(dir: File): File {
        val q = File(dir, "voice_int8.onnx"); val f = File(dir, "voice.onnx")
        return if (q.isFile && (useInt8 || !f.isFile)) q else f
    }

    fun engineFiles() = contentvecFile().isFile && File(rvcDir, "swift.onnx").isFile
    fun hasEngineInt8() = File(rvcDir, "contentvec_int8.onnx").isFile
    fun hasVoiceInt8(name: String) = File(File(voicesDir, name), "voice_int8.onnx").isFile

    /** Nyalakan/matikan INT8 (A/B di HP). Sesi dilepas, dimuat ulang di latar; cache kalimat tidak berlaku lagi. */
    @Synchronized fun setInt8(on: Boolean) {
        if (on == useInt8) return
        useInt8 = on; prefs.edit().putBoolean("int8", on).apply()
        resetEngine(); stamp++
        if (available()) preload(voices().first())
    }

    fun voices(): List<String> =
        (voicesDir.listFiles() ?: emptyArray()).filter { File(it, "voice.onnx").isFile && File(it, "meta.json").isFile }
            .map { it.name }.sorted()

    fun available() = engineFiles() && voices().isNotEmpty()

    /** Ukuran folder satu suara dalam MB (untuk daftar di UI). */
    fun sizeMb(name: String): Long = File(voicesDir, name).walkTopDown().filter { it.isFile }.sumOf { it.length() } / 1_000_000

    /**
     * Hapus satu suara. Nama harus ada di daftar voices() (jadi tidak bisa keluar dari folder suara).
     * @Synchronized: menunggu konversi/tes yang sedang jalan selesai dulu, supaya sesi tidak ditutup di tengah pemakaian.
     */
    @Synchronized fun remove(name: String) {
        require(name in voices()) { "Suara tidak ditemukan: $name" }
        val wasLoaded = voice?.name == name
        if (wasLoaded) { voice?.s?.close(); voice = null }
        require(File(voicesDir, name).deleteRecursively()) { "Gagal menghapus $name" }
        stamp++                                          // cache kalimat lama tidak berlaku lagi
        if (wasLoaded && available()) preload(voices().first())   // siapkan suara berikutnya, supaya kalimat pertama tidak lambat
    }

    // ---------------------------------------------------------------- impor dari pemilih berkas (Android)
    /** Lepas semua sesi supaya berkas mesin/suara yang baru dipakai pada pemuatan berikutnya. */
    @Synchronized private fun resetEngine() {
        emb?.s?.close(); swift?.s?.close(); voice?.s?.close()
        emb = null; swift = null; voice = null; phase = "idle"; error = ""
    }

    private fun checkMeta(text: String): JSONObject {
        val m = try { JSONObject(text) } catch (e: Exception) { throw IllegalArgumentException("meta.json bukan JSON yang valid") }
        val ver = m.optString("version", "v2")
        require(ver == "v1" || ver == "v2") { "versi RVC '$ver' tidak didukung (hanya v1/v2)" }
        require(m.optInt("f0", 1) != 0) { "model tanpa f0 tidak didukung" }
        require(m.optInt("sr", 0) > 0) { "meta.json tidak punya sr (sample rate)" }
        return m
    }

    /** Salin ke tujuan lewat berkas .part; cek ruang dulu karena contentvec besar. */
    private fun place(src: java.io.InputStream, size: Long, dest: File) {
        val dir = dest.parentFile!!.apply { mkdirs() }
        require(size <= 0 || dir.usableSpace > size + (100L shl 20)) { "ruang penyimpanan kurang untuk ${dest.name}" }
        val tmp = File(dir, dest.name + ".part")
        try {
            src.use { i -> tmp.outputStream().use { i.copyTo(it, 1 shl 20) } }
            dest.delete(); require(tmp.renameTo(dest)) { "gagal menyimpan ${dest.name}" }
        } finally { tmp.delete() }
    }

    private fun installVoice(name: String, onnx: java.io.InputStream, size: Long, metaText: String,
                             int8: java.io.InputStream? = null, int8Size: Long = 0) {
        checkMeta(metaText)
        require(size <= 0 || size > 1_000_000) { "voice.onnx terlalu kecil, bukan model RVC" }
        require(int8 == null || int8Size <= 0 || int8Size > 1_000_000) { "voice_int8.onnx terlalu kecil" }
        val dir = File(voicesDir, Server.safeName(name))
        place(onnx, size, File(dir, "voice.onnx"))
        File(dir, "voice_int8.onnx").delete()           // hasil kuantisasi lama tidak cocok dengan model baru
        if (int8 != null) place(int8, int8Size, File(dir, "voice_int8.onnx"))
        File(dir, "meta.json").writeText(metaText)
    }

    private fun importZip(z: File): String {
        ZipFile(z).use { zf ->
            val es = zf.entries().asSequence().filter { !it.isDirectory }.toList()
            val on = es.firstOrNull { it.name.substringAfterLast('/').equals("voice.onnx", true) } ?: throw IllegalArgumentException("zip tidak berisi voice.onnx")
            val mt = es.firstOrNull { it.name.substringAfterLast('/').equals("meta.json", true) } ?: throw IllegalArgumentException("zip tidak berisi meta.json")
            val q = es.firstOrNull { it.name.substringAfterLast('/').equals("voice_int8.onnx", true) }   // opsional (quantize_voice.py)
            val name = z.name.substringBeforeLast('.')
            installVoice(name, zf.getInputStream(on), on.size, zf.getInputStream(mt).readBytes().decodeToString(),
                q?.let { zf.getInputStream(it) }, q?.size ?: 0L)
            return name
        }
    }

    /**
     * Proses isi imports/voices: .zip (voice.onnx + meta.json), pasangan <nama>.onnx + <nama>.json,
     * atau berkas mesin (contentvec*.onnx, swift.onnx). .pth/.index ditolak dengan pesan jelas.
     */
    fun scanImports() = synchronized(importLock) {
        busy = true; importError = ""
        val errs = mutableListOf<String>(); var engineChanged = false; var last: String? = null
        try {
            fun left() = inbox.listFiles()?.filter { !it.name.endsWith(".part") } ?: emptyList()
            val all = left()
            for (f in all.filter { it.name.endsWith(".pth", true) }) { errs += "${f.name}: .pth belum bisa dibuka di HP, ubah dulu jadi .onnx + .json"; f.delete() }
            for (f in all.filter { it.name.endsWith(".index", true) }) f.delete()      // index belum dipakai app
            for (z in all.filter { it.name.endsWith(".zip", true) }) {
                try { last = importZip(z) } catch (e: Throwable) { errs += "${z.name}: ${e.message}" }
                z.delete()
            }
            val rest = left()
            val jsons = rest.filter { it.name.endsWith(".json", true) }
            for (m in rest.filter { it.name.endsWith(".onnx", true) }) {
                val ln = m.name.lowercase()
                try {
                    val engine = when {
                        "contentvec" in ln -> if ("int8" in ln) "contentvec_int8.onnx" else "contentvec.onnx"
                        "swift" in ln -> "swift.onnx"
                        else -> null
                    }
                    if (engine != null) {
                        require(m.length() > 100_000) { "berkas terlalu kecil" }
                        place(m.inputStream(), m.length(), File(rvcDir, engine)); engineChanged = true; m.delete(); continue
                    }
                    val base = m.name.dropLast(5)
                    val j = jsons.firstOrNull { it.name.equals("${m.name}.json", true) || it.name.equals("$base.json", true) }
                        ?: (if (ln == "voice.onnx") jsons.firstOrNull { it.name.equals("meta.json", true) } else null) ?: continue
                    val text = j.readText()
                    val name = if (ln == "voice.onnx") (try { JSONObject(text).optString("source").substringBeforeLast('.') } catch (e: Exception) { "" }).ifEmpty { "voice" } else base
                    installVoice(name, m.inputStream(), m.length(), text)
                    last = name; m.delete(); j.delete()
                } catch (e: Throwable) { errs += "${m.name}: ${e.message}"; m.delete() }
            }
            pending = left().map { it.name }.sorted()
            if (errs.isNotEmpty()) importError = errs.joinToString("; ")
            stamp++
            if (engineChanged || last != null) { resetEngine(); if (available()) preload(last ?: voices().first()) }
            Unit
        } finally { busy = false }
    }

    // ---------------------------------------------------------------- mesin bawaan APK
    /** Pasang mesin dari assets/rvc kalau belum ada di HP, lalu panaskan suara pertama. Panggil sekali saat app dibuka. */
    fun installBundled() {
        busy = true                                      // UI menampilkan "memproses" selama menyalin
        kotlin.concurrent.thread {
            synchronized(importLock) {
                try {
                    for (name in listOf("contentvec_int8.onnx", "swift.onnx")) {
                        val dest = File(rvcDir, name)
                        if (dest.isFile) continue        // sudah terpasang / diimpor sendiri oleh pengguna
                        assets.openFd("rvc/$name").use { fd -> place(fd.createInputStream(), fd.length, dest) }
                        stamp++
                    }
                } catch (e: Throwable) {
                    importError = "gagal memasang mesin RVC: ${e.message}"; Log.e(TAG, "installBundled", e)
                } finally { busy = false }
            }
            if (available()) preload(voices().first())
        }
    }

    // ---------------------------------------------------------------- sesi
    private fun open(path: File, threads: Int, xnn: Boolean = false, spin: Boolean = false): OrtSession {
        val o = OrtSession.SessionOptions()
        o.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
        o.setExecutionMode(OrtSession.SessionOptions.ExecutionMode.SEQUENTIAL)
        o.setIntraOpNumThreads(threads)
        o.addConfigEntry("session.intra_op.allow_spinning", if (spin) "1" else "0")
        o.addConfigEntry("session.set_denormal_as_zero", "1")
        if (xnn) try {
            // opsional: buat berkas kosong models/rvc/xnnpack untuk mencoba. Kalau gagal/lambat, hapus berkasnya.
            o.addXnnpack(mapOf("intra_op_num_threads" to threads.toString()))
            o.setIntraOpNumThreads(1)
            Log.i(TAG, "${path.name}: XNNPACK aktif")
        } catch (e: Throwable) { Log.w(TAG, "XNNPACK tidak tersedia, pakai CPU biasa: $e") }
        val s = env.createSession(path.absolutePath, o)
        for ((n, info) in s.inputInfo) {
            val t = (info.info as? ai.onnxruntime.TensorInfo)?.type
            require(t != OnnxJavaType.FLOAT16) { "${path.name}: input $n fp16 belum didukung di HP. Ekspor ulang tanpa --fp16." }
        }
        return s
    }

    @Synchronized private fun load(name: String) {
        if (emb == null) {
            phase = "loading"
            val t0 = System.currentTimeMillis()
            val cv = contentvecFile()
            emb = Sess(open(cv, embThreads, cfg["xnn_cv"] == "1" || File(rvcDir, "xnnpack_cv").exists()))
            swift = Sess(open(File(rvcDir, "swift.onnx"), 1))
            Log.i(TAG, "contentvec: ${cv.name}, thread emb=$embThreads voice=$voiceThreads cfg=$cfg")
            Log.i(TAG, "rvc engine dimuat ${System.currentTimeMillis() - t0} ms")
        }
        if (voice?.name != name) {
            voice?.s?.close(); voice = null
            val dir = File(voicesDir, name)
            val meta = JSONObject(File(dir, "meta.json").readText())
            val ver = meta.optString("version", "v2")
            require((ver == "v1" || ver == "v2") && meta.optInt("f0", 1) != 0) { "$name: hanya model v1/v2 dengan f0" }
            val t0 = System.currentTimeMillis()
            voice = Voice(name, open(voiceFile(dir), voiceThreads, cfg["xnn"] == "1" || File(rvcDir, "xnnpack").exists(), voiceSpin), meta.getInt("sr"), if (ver == "v1") 256 else 768, ver)
            Log.i(TAG, "voice $name (${voiceFile(dir).name}) dimuat ${System.currentTimeMillis() - t0} ms")
        }
        phase = "ready"
    }

    /** Muat mesin di latar belakang supaya kalimat pertama tidak menunggu. */
    fun preload(name: String) = kotlin.concurrent.thread {
        try { load(name) } catch (e: Throwable) { error = e.toString(); phase = "error"; Log.e(TAG, "preload gagal", e) }
    }

    // ---------------------------------------------------------------- util tensor
    private fun f32(a: FloatArray, vararg shape: Long) = OnnxTensor.createTensor(env, FloatBuffer.wrap(a), shape)
    private fun i64(a: LongArray, vararg shape: Long) = OnnxTensor.createTensor(env, LongBuffer.wrap(a), shape)

    private fun flatten(v: Any?, out: ArrayList<Double>) {
        when (v) {
            is FloatArray -> v.forEach { out.add(it.toDouble()) }
            is DoubleArray -> v.forEach { out.add(it) }
            is LongArray -> v.forEach { out.add(it.toDouble()) }
            is IntArray -> v.forEach { out.add(it.toDouble()) }
            is Array<*> -> v.forEach { flatten(it, out) }
            is Number -> out.add(v.toDouble())
        }
    }

    /** Baca tensor apa pun jadi FloatArray. floatBuffer bernilai null kalau tipenya bukan float32 -> pakai jalur umum. */
    private fun readFloats(t: OnnxTensor): FloatArray {
        val b = t.floatBuffer
        if (b != null) return FloatArray(b.remaining()).also { b.get(it) }
        Log.w(TAG, "tensor bertipe ${t.info.type}, dibaca lewat jalur umum")
        val l = ArrayList<Double>()
        flatten(t.value, l)
        return FloatArray(l.size) { l[it].toFloat() }
    }

    private fun swiftRun(s: OrtSession) = RvcDsp.SwiftRun { audio, fmin, fmax ->
        val a = f32(audio, 1, audio.size.toLong())
        val lo = f32(floatArrayOf(fmin))                 // skalar (shape kosong)
        val hi = f32(floatArrayOf(fmax))
        try {
            s.run(mapOf("audio" to a, "fmin" to lo, "fmax" to hi), setOf("pitch", "confidence")).use { r ->
                val p = readFloats(r.get("pitch").get() as OnnxTensor)
                val c = readFloats(r.get("confidence").get() as OnnxTensor)
                DoubleArray(p.size) { p[it].toDouble() } to DoubleArray(c.size) { c[it].toDouble() }
            }
        } finally { a.close(); lo.close(); hi.close() }
    }

    // ---------------------------------------------------------------- konversi
    /** audio16: mono 16 kHz. null = tidak bisa diproses (terlalu panjang), pakai audio asli. */
    @Synchronized fun convert(audio16: FloatArray, voiceName: String, semitones: Int): Pair<FloatArray, Int>? {
        load(voiceName)
        val v = voice!!
        val sr = RvcDsp.SR
        val W = RvcDsp.WINDOW
        if (audio16.size + W > 41 * sr) return null
        var audio = audio16
        var mx = 0f
        for (x in audio) mx = max(mx, abs(x))
        mx /= 0.95f
        if (mx > 1f) audio = FloatArray(audio.size) { audio[it] / mx }
        audio = RvcDsp.highpass48(audio)

        val tPad = PAD_SAMPLES                       // 0,2 dtk (dulu 1 dtk = ~40% kerja terbuang)
        val tPadTgt = (tPad / W) * (v.sr / 100)      // padding yang sama di sample rate keluaran
        val apad = RvcDsp.padReflect(audio, tPad, tPad)
        val pLen = apad.size / W
        val q = RvcDsp.quantile(FloatArray(apad.size) { abs(apad[it]) }, 0.999).toFloat()
        val xn = if (q > 0f) FloatArray(apad.size) { apad[it] / q } else apad
        val t0 = System.currentTimeMillis()
        var tF0 = 0L
        // f0 (swift) dan contentvec tidak saling bergantung -> jalan bersamaan
        val sw = swift!!.s
        val f0Job: Future<DoubleArray> = pool.submit<DoubleArray> {
            val a = System.currentTimeMillis()
            RvcDsp.swiftF0(swiftRun(sw), xn, pLen).also { tF0 = System.currentTimeMillis() - a }
        }

        // contentvec -> fitur [1,T,hidden]; tiap frame digandakan (50 -> 100 frame/dtk)
        val wav = f32(apad, 1, apad.size.toLong())
        val want = if (v.version == "v1") "feats256" else "feats"
        val (feats, t50) = try {
            emb!!.s.run(mapOf("wav" to wav), setOf(want)).use { r ->
                val t = r.get(want).get() as OnnxTensor
                readFloats(t) to t.info.shape[1].toInt()
            }
        } finally { wav.close() }
        val h = v.hidden
        val n = min(apad.size / W, t50 * 2)
        val phone = FloatArray(n * h)
        for (t in 0 until n) System.arraycopy(feats, (t / 2) * h, phone, t * h, h)
        val t1 = System.currentTimeMillis()
        val f0 = f0Job.get()
        val (pitchC, pitchF) = RvcDsp.coarseF0(f0, semitones.toDouble())
        val t2 = System.currentTimeMillis()

        val inputs = HashMap<String, OnnxTensor>()
        val names = v.s.inputNames
        try {
            inputs["phone"] = f32(phone, 1, n.toLong(), h.toLong())
            inputs["phone_lengths"] = i64(longArrayOf(n.toLong()), 1)
            inputs["sid"] = i64(longArrayOf(0), 1)
            if ("rate" in names) inputs["rate"] = f32(floatArrayOf(1f), 1)
            inputs["pitch"] = i64(pitchC.copyOf(n), 1, n.toLong())
            inputs["nsff0"] = f32(pitchF.copyOf(n), 1, n.toLong())
            val feed = inputs.filterKeys { it in names }
            val out = v.s.run(feed).use { r -> readFloats(r.get(0) as OnnxTensor) }
            val hop = v.sr / 100
            val body = out.copyOf(min(out.size, n * hop))
            val cut = if (body.size > 2 * tPadTgt) body.copyOfRange(tPadTgt, body.size - tPadTgt) else body
            var m = 0f
            for (x in cut) m = max(m, abs(x))
            m /= 0.99f
            val res = if (m > 1f) FloatArray(cut.size) { cut[it] / m } else cut
            val tv = System.currentTimeMillis() - t2
            lastVoiceMs = tv; lastAudioMs = audio16.size * 1000L / sr
            lastTiming = "f0=$tF0 cv=${t1 - t0} wait=${t2 - t1} voice=$tv"
            Log.i(TAG, "rvc: f0 $tF0 ms (paralel), contentvec ${t1 - t0} ms, tunggu f0 ${t2 - t1} ms, voice $tv ms, audio ${audio16.size * 1000 / sr} ms")
            return res to v.sr
        } finally { inputs.values.forEach { it.close() } }
    }

    // ---------------------------------------------------------------- tes kecepatan otomatis
    class TuneResult(val label: String, val voice: Int, val spin: Boolean, val ms: Long, val audioMs: Long)
    @Volatile var tuneRunning = false
    @Volatile var tuneStep = 0
    @Volatile var tuneTotal = 0
    @Volatile var tuneError = ""
    @Volatile var tuneResults: List<TuneResult> = emptyList()
    @Volatile var tuneBest = ""
    @Volatile var tuneChanged = false
    @Volatile var tuneGain = 0
    @Volatile var tuneRtf = ""

    /** Coba beberapa kombinasi thread/spin untuk generator, simpan yang tercepat ke rvc.cfg. sample16 = kalimat pendek 16 kHz. */
    fun tune(sample16: FloatArray, voiceName: String) {
        if (tuneRunning) return
        tuneRunning = true; tuneError = ""; tuneResults = emptyList(); tuneBest = ""; tuneChanged = false; tuneStep = 0; tuneTotal = 0
        kotlin.concurrent.thread {
            try { runTune(sample16, voiceName) }
            catch (e: Throwable) { tuneError = e.message ?: e.toString(); Log.e(TAG, "tune gagal", e) }
            finally { ovVoice = null; ovSpin = null; tuneRunning = false }
        }
    }

    @Synchronized private fun runTune(sample: FloatArray, name: String) {
        val cores = Runtime.getRuntime().availableProcessors()
        val cand = listOf(big to false, big to true, 3 to false, 3 to true, 6 to false, 6 to true).filter { it.first <= cores }.distinct()
        tuneTotal = cand.size
        val res = ArrayList<TuneResult>()
        for ((th, sp) in cand) {
            ovVoice = th; ovSpin = sp
            voice?.s?.close(); voice = null                  // paksa muat ulang dengan opsi baru
            convert(sample, name, 0)                         // pemanasan
            convert(sample, name, 0) ?: error("audio uji terlalu panjang")
            res.add(TuneResult("voice=$th spin=${if (sp) 1 else 0}", th, sp, lastVoiceMs, lastAudioMs))
            tuneResults = res.toList(); tuneStep = res.size
            Log.i(TAG, "tune ${res.last().label}: ${lastVoiceMs} ms untuk ${lastAudioMs} ms audio")
        }
        val base = res.first()
        val best = res.minByOrNull { it.ms }!!
        val use = if (best.ms < base.ms * 0.95) best else base          // selisih < 5% dianggap noise
        tuneChanged = use !== base
        tuneBest = use.label
        tuneGain = ((1.0 - use.ms.toDouble() / base.ms) * 100).toInt()
        tuneRtf = "%.2f".format(use.ms.toDouble() / use.audioMs)
        val merged = LinkedHashMap(cfg)
        merged["voice"] = use.voice.toString(); merged["spin"] = if (use.spin) "1" else "0"
        File(rvcDir, "rvc.cfg").writeText(merged.entries.joinToString("\n") { "${it.key}=${it.value}" } + "\n")
        cfg = readCfg()
        ovVoice = null; ovSpin = null
        voice?.s?.close(); voice = null; load(name)           // muat ulang dengan pengaturan terpilih
    }

    companion object { const val TAG = "TalkCraft"; const val PAD_SAMPLES = 3200 }
}
