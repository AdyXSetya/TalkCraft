package com.talkcraft.app

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.log2
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin

/** Port murni dari app/rvc_onnx.py (tanpa ONNX, tanpa Android) supaya bisa diuji terhadap numpy. */
object RvcDsp {
    const val SR = 16000
    const val WINDOW = 160
    const val F0_MIN = 50.0
    const val F0_MAX = 1100.0
    private val MEL_MIN = 1127 * ln(1 + F0_MIN / 700)
    private val MEL_MAX = 1127 * ln(1 + F0_MAX / 700)

    // konstanta SWIFT
    const val S_HOP = 256
    const val S_FMIN = 46.875
    const val S_FMAX = 2093.75
    const val S_LOOK = 10
    const val S_LEFT = 11
    const val S_WIN = 1875
    const val S_SIL = 1e-3

    // ------------------------------------------------------------ util
    /** Indeks pantulan ala np.pad(mode="reflect"), termasuk pantulan berulang untuk sinyal pendek. */
    fun reflectIdx(j: Int, n: Int): Int {
        if (n <= 1) return 0
        val period = 2 * (n - 1)
        val m = ((j % period) + period) % period
        return if (m >= n) period - m else m
    }

    fun padReflect(x: FloatArray, padL: Int, padR: Int): FloatArray {
        val n = x.size
        val out = FloatArray(n + padL + padR)
        for (i in out.indices) out[i] = x[reflectIdx(i - padL, n)]
        return out
    }

    /** np.quantile(a, q) dengan interpolasi linear. */
    fun quantile(a: FloatArray, q: Double): Double {
        if (a.isEmpty()) return 0.0
        val s = a.copyOf().also { it.sort() }
        val pos = q * (s.size - 1)
        val lo = floor(pos).toInt()
        val hi = min(lo + 1, s.size - 1)
        val fr = pos - lo
        return s[lo] * (1 - fr) + s[hi] * fr
    }

    /**
     * Resample sinc berjendela (pengganti soxr). Hasilnya sama dengan versi lama, tapi bobot kernel dihitung
     * sekali per "fase" (rasio sample rate selalu pecahan, mis. 22050->16000 = 441/320) lalu dipakai ulang,
     * jadi tidak ada sin/cos per sampel lagi (dulu ~4 juta panggilan untuk kalimat 3 detik).
     */
    fun resample(x: FloatArray, srIn: Int, srOut: Int): FloatArray {
        if (srIn == srOut || x.isEmpty()) return x.copyOf()
        val g = gcd(srIn, srOut)
        val step = srIn / g                     // maju sekian sampel masukan tiap L keluaran
        val L = srOut / g                       // jumlah fase
        val ratio = srIn.toDouble() / srOut
        val nOut = Math.round(x.size / ratio).toInt()
        val cutoff = min(1.0, srOut.toDouble() / srIn) * 0.97      // fraksi Nyquist masukan
        val half = 32.0 / cutoff                                   // setengah lebar kernel (sampel masukan)
        if (L > 4096) return resampleDirect(x, nOut, ratio, cutoff, half)
        val taps = (2 * half).toInt() + 3
        val rMin = IntArray(L)
        val tab = Array(L) { DoubleArray(taps) }
        for (p in 0 until L) {
            val tf = p.toDouble() * step / L                       // posisi pecahan fase p (0 <= tf < step)
            val r0 = floor(tf - half).toInt() + 1
            rMin[p] = r0
            for (j in 0 until taps) {
                val d = tf - (r0 + j)
                val u = d / half
                if (abs(u) >= 1.0) continue
                val w = 0.5 * (1 + cos(PI * u))
                val a = PI * cutoff * d
                val sc = if (abs(a) < 1e-12) 1.0 else sin(a) / a
                tab[p][j] = cutoff * sc * w
            }
        }
        val out = FloatArray(nOut)
        for (n in 0 until nOut) {
            val p = n % L
            val base = (n / L).toLong() * step
            val r0 = rMin[p]
            val w = tab[p]
            var acc = 0.0
            var wsum = 0.0
            for (j in 0 until taps) {
                val k = base + r0 + j
                if (k < 0 || k >= x.size) continue
                val c = w[j]
                acc += x[k.toInt()] * c
                wsum += c
            }
            out[n] = (if (wsum > 1e-9) acc / wsum else acc).toFloat()
        }
        return out
    }

    private tailrec fun gcd(a: Int, b: Int): Int = if (b == 0) a else gcd(b, a % b)

    private fun resampleDirect(x: FloatArray, nOut: Int, ratio: Double, cutoff: Double, half: Double): FloatArray {
        val out = FloatArray(nOut)
        for (n in 0 until nOut) {
            val t = n * ratio
            val k0 = max(0, floor(t - half).toInt() + 1)
            val k1 = min(x.size - 1, floor(t + half).toInt())
            var acc = 0.0
            var wsum = 0.0
            for (k in k0..k1) {
                val d = t - k
                val u = d / half
                if (abs(u) >= 1.0) continue
                val w = 0.5 * (1 + cos(PI * u))
                val a = PI * cutoff * d
                val s = if (abs(a) < 1e-12) 1.0 else sin(a) / a
                val c = cutoff * s * w
                acc += x[k] * c
                wsum += c
            }
            out[n] = (if (wsum > 1e-9) acc / wsum else acc).toFloat()
        }
        return out
    }

    // ------------------------------------------------------------ FFT
    private fun fft(re: DoubleArray, im: DoubleArray, inverse: Boolean) {
        val n = re.size
        var j = 0
        for (i in 1 until n) {
            var bit = n shr 1
            while (j and bit != 0) { j = j xor bit; bit = bit shr 1 }
            j = j xor bit
            if (i < j) {
                val tr = re[i]; re[i] = re[j]; re[j] = tr
                val ti = im[i]; im[i] = im[j]; im[j] = ti
            }
        }
        var len = 2
        while (len <= n) {
            val ang = 2 * PI / len * (if (inverse) 1 else -1)
            val wr = cos(ang)
            val wi = sin(ang)
            var i = 0
            while (i < n) {
                var cr = 1.0
                var ci = 0.0
                for (k in 0 until len / 2) {
                    val a = i + k
                    val b = a + len / 2
                    val xr = re[b] * cr - im[b] * ci
                    val xi = re[b] * ci + im[b] * cr
                    re[b] = re[a] - xr; im[b] = im[a] - xi
                    re[a] += xr; im[a] += xi
                    val ncr = cr * wr - ci * wi
                    ci = cr * wi + ci * wr
                    cr = ncr
                }
                i += len
            }
            len = len shl 1
        }
        if (inverse) for (i in 0 until n) { re[i] /= n; im[i] /= n }
    }

    /** Padanan filtfilt(butter(5, 48Hz, highpass)): fase nol, |H|^2 = 1/(1+(fc/f)^(2N)). */
    fun highpass48(x: FloatArray, fc: Double = 48.0, order: Int = 5): FloatArray {
        val n = x.size
        if (n == 0) return x
        val pad = min(n - 1, 4000)
        val xp = if (pad > 0) padReflect(x, pad, pad) else x
        var m = 1
        while (m < xp.size) m = m shl 1
        val re = DoubleArray(m)
        val im = DoubleArray(m)
        for (i in xp.indices) re[i] = xp[i].toDouble()
        fft(re, im, false)
        for (k in 0 until m) {
            val kk = if (k <= m / 2) k else m - k            // spektrum simetris (sinyal nyata)
            val f = kk * SR.toDouble() / m
            val g = if (f > 0) 1.0 / (1.0 + (fc / f).pow(2.0 * order)) else 0.0
            re[k] *= g; im[k] *= g
        }
        fft(re, im, true)
        return FloatArray(n) { re[pad + it].toFloat() }
    }

    // ------------------------------------------------------------ interpolasi
    /** np.interp(x, xp, fp, left, right); xp naik. */
    fun interp(x: DoubleArray, xp: DoubleArray, fp: DoubleArray, left: Double? = null, right: Double? = null): DoubleArray {
        val out = DoubleArray(x.size)
        val n = xp.size
        var j = 0
        for (i in x.indices) {
            val v = x[i]
            if (v < xp[0]) { out[i] = left ?: fp[0]; continue }
            if (v > xp[n - 1]) { out[i] = right ?: fp[n - 1]; continue }
            if (v == xp[n - 1]) { out[i] = fp[n - 1]; continue }
            while (j + 1 < n - 1 && xp[j + 1] <= v) j++
            while (j > 0 && xp[j] > v) j--
            val dx = xp[j + 1] - xp[j]
            out[i] = if (dx == 0.0) fp[j] else fp[j] + (fp[j + 1] - fp[j]) * (v - xp[j]) / dx
        }
        return out
    }

    // ------------------------------------------------------------ SWIFT f0
    /** run(audioWindow, fmin, fmax) -> (pitch, confidence) dari swift.onnx. */
    fun interface SwiftRun { fun run(audio: FloatArray, fmin: Float, fmax: Float): Pair<DoubleArray, DoubleArray> }

    private fun swiftRun(run: SwiftRun, audio: FloatArray, fmin: Double, fmax: Double): Pair<DoubleArray, DoubleArray> {
        val (pitch, conf) = run.run(audio, fmin.toFloat(), fmax.toFloat())
        val n = conf.size
        if (audio.size >= S_HOP) {
            for (i in 0 until n) {
                val s = i * S_HOP
                if (s + S_HOP > audio.size) break
                var mx = 0f
                for (k in s until s + S_HOP) mx = max(mx, abs(audio[k]))
                if (mx < S_SIL) conf[i] = 0.0
            }
        } else if (n > 0) {
            var mx = 0f
            for (v in audio) mx = max(mx, abs(v))
            if (mx < S_SIL) conf[0] = 0.0
        }
        return pitch to conf
    }

    data class Track(val ts: DoubleArray, val pitch: DoubleArray, val conf: DoubleArray)

    fun swiftDetect(run: SwiftRun, sig: FloatArray, fminIn: Double, fmaxIn: Double): Track {
        var fmin = max(S_FMIN, fminIn)
        var fmax = min(S_FMAX, fmaxIn)
        if (fmax <= fmin) { fmin = S_FMIN; fmax = S_FMAX }
        val n = max(1, sig.size / S_HOP)
        val P = ArrayList<Double>()
        val C = ArrayList<Double>()
        var start = 0
        while (start < n) {
            val end = min(start + S_WIN, n)
            val left = max(0, start - S_LEFT)
            val from = min(left * S_HOP, sig.size)
            val to = if (end < n) min((end + S_LOOK) * S_HOP, sig.size) else sig.size
            val (p, c) = swiftRun(run, sig.copyOfRange(from, to), fmin, fmax)
            val a = start - left
            val b = min(end - left, p.size)
            for (i in a until b) { P.add(p[i]); C.add(c[i]) }
            start += S_WIN
        }
        val pitch = P.toDoubleArray()
        val conf = C.toDoubleArray()
        return Track(DoubleArray(pitch.size) { it * (S_HOP.toDouble() / SR) }, pitch, conf)
    }

    fun repairSubharmonics(pitch: DoubleArray, conf: DoubleArray, framePeriod: Double = S_HOP.toDouble() / SR): Pair<DoubleArray, BooleanArray> {
        val out = pitch.copyOf()
        val rep = BooleanArray(pitch.size)
        fun ok(v: Double) = v.isFinite() && v > 0
        var i = 1
        while (i < pitch.size - 1) {
            if (!ok(pitch[i - 1]) || !ok(pitch[i])) { i++; continue }
            if (conf[i - 1] < 0.5 || !(conf[i] >= 0.3 && conf[i] < 0.95)) { i++; continue }
            val ratio = pitch[i - 1] / pitch[i]
            val factor = if (abs(log2(ratio / 2.0)) <= abs(log2(ratio / 3.0))) 2.0 else 3.0
            if (abs(1200 * log2(ratio / factor)) > 100) { i++; continue }
            var j = i
            while (j < pitch.size && (j - i) * framePeriod < 1.0) {
                if (!ok(pitch[j]) || !(conf[j] >= 0.3 && conf[j] < 0.95)) break
                val prev = if (j == i) pitch[i - 1] else pitch[j - 1] * factor
                if (abs(1200 * log2(pitch[j] * factor / prev)) > 100) break
                j++
            }
            if (j > i && j < pitch.size && ok(pitch[j]) && conf[j] >= 0.5) {
                val retErr = abs(1200 * log2(pitch[j] / (pitch[j - 1] * factor)))
                val ancErr = abs(1200 * log2(pitch[j] / pitch[i - 1]))
                if (retErr <= 100 && ancErr <= 150) {
                    for (k in i until j) { out[k] *= factor; rep[k] = true }
                    i = j + 1
                    continue
                }
            }
            i++
        }
        return out to rep
    }

    /** f0 (Hz, 0 = tak bersuara) pada grid 10 ms sepanjang pLen. */
    fun swiftF0(run: SwiftRun, audio: FloatArray, pLen: Int, f0Min: Double = F0_MIN, f0Max: Double = F0_MAX, thred: Double = 0.5): DoubleArray {
        if (pLen <= 0) return DoubleArray(0)
        val tr = swiftDetect(run, audio, f0Min, f0Max)
        if (tr.ts.isEmpty()) return DoubleArray(pLen)
        val tgt = DoubleArray(pLen) { it * (WINDOW.toDouble() / SR) }
        val (corr, rep) = repairSubharmonics(tr.pitch, tr.conf)
        val pitch = DoubleArray(tr.pitch.size)
        val conf = DoubleArray(tr.conf.size)
        for (i in pitch.indices) {
            val r = rep[i] && corr[i] >= f0Min && corr[i] <= f0Max
            pitch[i] = if (r) corr[i] else tr.pitch[i]
            conf[i] = if (r) max(tr.conf[i], thred) else tr.conf[i]
        }
        val confI = interp(tgt, tr.ts, conf, 0.0, 0.0)
        val vIdx = pitch.indices.filter { conf[it] >= thred && pitch[it].isFinite() && pitch[it] > 0 }
        if (vIdx.isEmpty()) return DoubleArray(pLen)
        val xs = DoubleArray(vIdx.size) { tr.ts[vIdx[it]] }
        val ys = DoubleArray(vIdx.size) { log2(pitch[vIdx[it]]) }
        val f0 = interp(tgt, xs, ys)
        for (i in f0.indices) f0[i] = if (confI[i] < thred) 0.0 else 2.0.pow(f0[i])
        return f0
    }

    /** Mengembalikan (pitch kasar 1..255 int64, f0 float32) ala coarse_f0. */
    fun coarseF0(f0In: DoubleArray, semitones: Double): Pair<LongArray, FloatArray> {
        val k = 2.0.pow(semitones / 12.0)
        val coarse = LongArray(f0In.size)
        val f0 = FloatArray(f0In.size)
        for (i in f0In.indices) {
            val f = f0In[i] * k
            f0[i] = f.toFloat()
            var mel = 1127 * ln(1 + f / 700)
            if (mel > 0) mel = (mel - MEL_MIN) * 254 / (MEL_MAX - MEL_MIN) + 1
            if (mel <= 1) mel = 1.0
            if (mel > 255) mel = 255.0
            coarse[i] = Math.rint(mel).toLong()
        }
        return coarse to f0
    }
}
