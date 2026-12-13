package com.talkcraft.app

import android.app.Activity
import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.OpenableColumns
import android.webkit.ValueCallback
import android.webkit.PermissionRequest
import android.webkit.WebChromeClient
import android.os.Bundle
import android.view.WindowManager
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Toast
import java.io.File
import kotlin.concurrent.thread

class MainActivity : Activity() {
    private lateinit var llm: Llm
    private lateinit var server: Server
    private lateinit var tts: Tts
    private lateinit var rvc: Rvc
    private var mic: PermissionRequest? = null
    private var chooser: ValueCallback<Array<Uri>>? = null
    private var importKind = ""
    private var pickProj = false

    private fun allowMic(r: PermissionRequest) {
        val audio = PermissionRequest.RESOURCE_AUDIO_CAPTURE
        if (r.origin.toString().trimEnd('/') != "http://127.0.0.1:${Server.PORT}" || audio !in r.resources) return r.deny()
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) r.grant(arrayOf(audio))
        else { mic = r; requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), 2) }
    }

    override fun onRequestPermissionsResult(code: Int, p: Array<String>, res: IntArray) {
        val r = mic ?: return
        mic = null
        if (res.firstOrNull() == PackageManager.PERMISSION_GRANTED) r.grant(arrayOf(PermissionRequest.RESOURCE_AUDIO_CAPTURE))
        else r.deny()
    }

    override fun onCreate(b: Bundle?) {
        super.onCreate(b)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        llm = Llm(this)
        tts = Tts(applicationContext)
        tts.start()
        rvc = Rvc(applicationContext)
        rvc.voices().firstOrNull()?.let { if (rvc.engineFiles()) rvc.preload(it) }
        server = Server(this, llm, tts, rvc, pick = { what -> runOnUiThread { when (what) { "llm" -> pickModel(false); "mmproj" -> pickModel(true); else -> pickImport(what) } } },
            note = { msg -> runOnUiThread { Toast.makeText(this, msg, Toast.LENGTH_LONG).show() } })
        server.start()
        llm.start()
        setContentView(WebView(this).apply {
            fitsSystemWindows = true
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            settings.mediaPlaybackRequiresUserGesture = false
            webViewClient = WebViewClient()
            webChromeClient = object : WebChromeClient() {
                override fun onPermissionRequest(r: PermissionRequest) = runOnUiThread { allowMic(r) }

                // Pemilih berkas sistem untuk <input type=file> (tombol "Tambah suara", dll).
                // Selalu */* karena .pth/.onnx/.index tidak punya tipe MIME; penyaringan ekstensi dilakukan halaman web.
                override fun onShowFileChooser(w: WebView, cb: ValueCallback<Array<Uri>>, p: WebChromeClient.FileChooserParams): Boolean {
                    chooser?.onReceiveValue(null)
                    chooser = cb
                    val i = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
                        .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, p.mode == WebChromeClient.FileChooserParams.MODE_OPEN_MULTIPLE)
                    return try { startActivityForResult(i, REQ_CHOOSER); true }
                    catch (e: Exception) { chooser = null; cb.onReceiveValue(null); false }
                }
            }
            loadUrl("http://127.0.0.1:${Server.PORT}/")
        })
    }

    private fun pickModel(proj: Boolean) {
        pickProj = proj
        startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*"), REQ_MODEL)
    }

    /** Tombol folder suara / TTS: pilih satu atau beberapa berkas, disalin ke filesDir/imports/<jenis>/. */
    private fun pickImport(kind: String) {
        importKind = kind
        startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
            .setType("*/*").putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true), REQ_IMPORT)
    }

    private fun nameOf(uri: Uri): String =
        (contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null } ?: uri.lastPathSegment ?: "berkas")

    override fun onActivityResult(req: Int, res: Int, data: Intent?) {
        when (req) {
            REQ_CHOOSER -> {
                chooser?.onReceiveValue(if (res == RESULT_OK) WebChromeClient.FileChooserParams.parseResult(res, data) else null)
                chooser = null
            }
            REQ_IMPORT -> {
                if (res != RESULT_OK || data == null) return
                val uris = data.clipData?.let { c -> (0 until c.itemCount).map { c.getItemAt(it).uri } } ?: listOfNotNull(data.data)
                if (uris.isEmpty()) return
                val kind = importKind
                if (kind == "tts") tts.busy = true else if (kind == "voices") rvc.busy = true   // supaya UI langsung menampilkan "memproses"
                Toast.makeText(this, "Menyalin ${uris.size} berkas...", Toast.LENGTH_SHORT).show()
                thread {
                    val ok = mutableListOf<String>(); val bad = mutableListOf<String>()
                    for (u in uris) {
                        val name = Server.safeName(nameOf(u))
                        try {
                            val dir = File(filesDir, "imports/$kind").apply { mkdirs() }
                            val tmp = File(dir, "$name.part")
                            contentResolver.openInputStream(u)!!.use { i -> tmp.outputStream().use { i.copyTo(it, 1 shl 20) } }
                            val dest = File(dir, name); dest.delete(); require(tmp.renameTo(dest)) { "gagal menyimpan" }
                            ok += "$name (${dest.length() / 1000000} MB)"
                        } catch (e: Exception) { bad += "$name: ${e.message}" }
                    }
                    when (kind) { "tts" -> tts.scanImports(); "voices" -> rvc.scanImports() }   // pasangkan berkas lalu pasang
                    val msg = (if (ok.isNotEmpty()) "Tersalin: ${ok.joinToString(", ")}" else "") +
                        (if (bad.isNotEmpty()) "\nGagal: ${bad.joinToString("; ")}" else "")
                    runOnUiThread { Toast.makeText(this, msg, Toast.LENGTH_LONG).show() }
                }
            }
            REQ_MODEL -> importModel(data?.data ?: return)
        }
    }

    private fun importModel(uri: Uri) {
        val proj = pickProj
        thread {
            var name = "model.gguf"; var size = -1L
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use {
                if (it.moveToFirst()) { it.getString(0)?.let { n -> name = n }; if (!it.isNull(1)) size = it.getLong(1) }
            }
            llm.importFile(contentResolver, uri, name, size, proj)   // progres dan error tampil di kartu model lewat /llm
        }
    }

    override fun onDestroy() { server.stop(); llm.stop(); super.onDestroy() }

    companion object { const val REQ_MODEL = 1; const val REQ_CHOOSER = 3; const val REQ_IMPORT = 4 }
}
