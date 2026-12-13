// lipsync.js — ubah suara jadi bentuk mulut (aa, ih, ou, ee, oh) per 10 ms.
// Dihitung sekali di muka dari salinan berkas audio, jadi jalur suara <audio> tidak disentuh.
export const RATE = 16000, HOP = 160;
const WIN = 512, FREQS = Array.from({ length: 29 }, (_, i) => 200 + i * 100);
// prototipe [F1, F2, bukaan] per viseme, urutan: aa ih ou ee oh
const PROTO = [[750, 1400, 1], [330, 2500, .55], [380, 920, .6], [500, 2150, .75], [540, 1150, .85]];

export function analyze(pcm) {
  const n = Math.ceil(pcm.length / HOP), rms = new Float32Array(n), out = new Float32Array(n * 5);
  const hann = Float32Array.from({ length: WIN }, (_, i) => .5 - .5 * Math.cos(2 * Math.PI * i / (WIN - 1)));
  const buf = new Float32Array(WIN), pow = new Float32Array(FREQS.length);
  for (let f = 0; f < n; f++) {
    let e = 0;
    for (let i = 0; i < WIN; i++) { const x = pcm[f * HOP + i - WIN / 2] || 0; e += x * x; }
    rms[f] = Math.sqrt(e / WIN);
  }
  const ref = Math.max(.02, [...rms].sort((a, b) => a - b)[Math.floor(n * .95)] || 0);   // patokan keras-pelan per klip
  for (let f = 0; f < n; f++) {
    const open = Math.pow(Math.min(1, Math.max(0, (rms[f] / ref - .1) / .8)), .7);
    if (!open) continue;                     // hening: mulut tertutup
    let zc = 0;
    for (let i = 0; i < WIN; i++) {
      const x = pcm[f * HOP + i - WIN / 2] || 0;
      if (i && (x >= 0) !== (buf[i - 1] >= 0)) zc++;
      buf[i] = x;
    }
    if (zc / WIN > .3) { out[f * 5 + 1] = open * .25; continue; }   // desis (s, c, f): mulut hampir rapat
    for (let i = 0; i < WIN; i++) buf[i] *= hann[i];
    for (let k = 0; k < FREQS.length; k++) {                        // Goertzel
      const c = 2 * Math.cos(2 * Math.PI * FREQS[k] / RATE);
      let a = 0, b = 0;
      for (let i = 0; i < WIN; i++) { const s = buf[i] + c * a - b; b = a; a = s; }
      pow[k] = a * a + b * b - c * a * b;
    }
    const centroid = (lo, hi) => {
      let s = 0, w = 0;
      FREQS.forEach((hz, k) => { if (hz >= lo && hz <= hi) { s += hz * pow[k]; w += pow[k]; } });
      return w ? s / w : lo;
    };
    const f1 = centroid(200, 1000), f2 = centroid(900, 3000);
    const d = PROTO.map(([a, b]) => ((f1 - a) / 160) ** 2 + ((f2 - b) / 380) ** 2), min = Math.min(...d);
    const w = d.map(x => Math.exp(min - x)), sum = w.reduce((a, b) => a + b);
    for (let v = 0; v < 5; v++) out[f * 5 + v] = w[v] / sum * open * PROTO[v][2];
  }
  return out;
}

export async function analyzeUrl(url) {
  const data = await (await fetch(url)).arrayBuffer();
  const ctx = new OfflineAudioContext(1, 1, RATE);             // tidak butuh izin autoplay; sekaligus resample
  return analyze((await ctx.decodeAudioData(data)).getChannelData(0));
}
