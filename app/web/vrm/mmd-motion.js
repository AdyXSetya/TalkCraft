// mmd-motion.js — membaca gerakan MMD (.bvmd v3.0 dari babylon-mmd, .vmd) lalu memindahkannya ke tulang VRM.
// Tanpa model PMX: gerakan dipetakan ke tulang humanoid VRM (rig ternormalisasi three-vrm).
//  - sumbu: MMD kidal (menghadap -Z) -> VRM tangan kanan (menghadap +Z): z dibalik, kuaternion (-x,-y,z,w)
//  - lengan: MMD berpose-A, VRM berpose-T -> kuaternion dikonjugasi sudut A-pose (opts.armAngle)
//  - kaki: IK dihitung ulang di proporsi VRM (dua-tulang analitik, lutut menekuk ke depan), bukan menyalin sudut
//  - posisi MMD diskalakan ke ukuran tubuh VRM (opts.scale, bawaan dari panjang kaki)
import * as THREE from 'three';

const FPS = 30;
const dec = new TextDecoder('utf-8');
let sjis = null; try { sjis = new TextDecoder('shift-jis'); } catch (e) { /* WebView lama: nama .vmd jatuh ke latin1 */ }

// ============================================================ pembaca berkas
export function parseMotion(buf) {
  const u8 = new Uint8Array(buf);
  if (u8.length < 8) throw new Error('berkas terlalu kecil');
  if (String.fromCharCode(...u8.subarray(0, 4)) === 'BVMD') return parseBvmd(buf);
  if (String.fromCharCode(...u8.subarray(0, 20)) === 'Vocaloid Motion Data') return parseVmd(buf);
  throw new Error('bukan berkas gerakan MMD (.bvmd / .vmd)');
}

function parseBvmd(buf) {
  const dv = new DataView(buf), u8 = new Uint8Array(buf);
  const ver = [u8[4], u8[5], u8[6]];
  if (ver[0] !== 3 || ver[1] !== 0) throw new Error(`BVMD ${ver.join('.')} belum didukung (hanya 3.0.x); gunakan .vmd`);
  const hs = dv.getUint32(8, true), pos = [];
  for (let i = 0; i < 5 && i * 4 < hs; i++) pos.push(dv.getUint32(12 + i * 4, true));
  let o = 0;
  const pad = () => { o += (4 - (o & 3)) & 3; };
  const u32 = () => { const v = dv.getUint32(o, true); o += 4; return v; };
  const str = () => { const n = u32(), s = dec.decode(u8.subarray(o, o + n)); o += n; pad(); return s; };
  const arr = (T, n) => { const b = n * T.BYTES_PER_ELEMENT, a = new T(buf.slice(o, o + b)); o += b; return a; };   // salin = aman dari masalah perataan
  const bones = new Map();
  for (const [idx, mov] of [[0, false], [1, true]]) {
    if (!pos[idx]) continue;
    o = pos[idx];
    const n = u32();
    for (let i = 0; i < n; i++) {
      const name = str(), fc = u32(), f = arr(Uint32Array, fc);
      let p = null, pi = null;
      if (mov) { p = arr(Float32Array, 3 * fc); pi = arr(Uint8Array, 12 * fc); }
      const r = arr(Float32Array, 4 * fc), ri = arr(Uint8Array, 4 * fc);
      arr(Uint8Array, fc); pad();                                  // fisika on/off: diabaikan
      bones.set(name, { f, p, pi, r, ri });
    }
  }
  const morphs = new Map();
  if (pos[2]) {
    o = pos[2];
    const n = u32();
    for (let i = 0; i < n; i++) { const name = str(), fc = u32(); morphs.set(name, { f: arr(Uint32Array, fc), w: arr(Float32Array, fc) }); }
  }
  const ik = new Map();
  if (pos[3]) {
    o = pos[3];
    const fc = u32(), f = arr(Uint32Array, fc);
    arr(Uint8Array, fc); pad();                                    // visible
    const k = u32();
    for (let i = 0; i < k; i++) { const name = str(), on = arr(Uint8Array, fc); pad(); ik.set(name, { f, on }); }
  }
  return finish({ type: 'bvmd', bones, morphs, ik });
}

function parseVmd(buf) {
  const dv = new DataView(buf), u8 = new Uint8Array(buf), len = u8.length;
  const name = (o, n) => {
    let e = o; while (e < o + n && u8[e] !== 0) e++;
    return (sjis || new TextDecoder('latin1')).decode(u8.subarray(o, e));
  };
  let o = 50;                                                      // 30 header + 20 nama model
  const nb = dv.getUint32(o, true); o += 4;
  if (o + nb * 111 > len) throw new Error('VMD rusak (jumlah frame tulang tidak cocok)');
  const raw = new Map();
  for (let i = 0; i < nb; i++, o += 111) {
    const nm = name(o, 15), fr = dv.getUint32(o + 15, true);
    const p = [dv.getFloat32(o + 19, true), dv.getFloat32(o + 23, true), dv.getFloat32(o + 27, true)];
    const r = [dv.getFloat32(o + 31, true), dv.getFloat32(o + 35, true), dv.getFloat32(o + 39, true), dv.getFloat32(o + 43, true)];
    const ip = u8.subarray(o + 47, o + 111);
    if (!raw.has(nm)) raw.set(nm, []);
    raw.get(nm).push({ fr, p, r, ip });
  }
  const bones = new Map();
  for (const [nm, list] of raw) {
    list.sort((a, b) => a.fr - b.fr);
    const n = list.length, f = new Uint32Array(n), p = new Float32Array(3 * n), r = new Float32Array(4 * n);
    const pi = new Uint8Array(12 * n), ri = new Uint8Array(4 * n);
    list.forEach((k, i) => {
      f[i] = k.fr; p.set(k.p, 3 * i); r.set(k.r, 4 * i);
      // tabel VMD 4x4x4: kanal c (0..2 = X,Y,Z; 3 = rotasi) memakai ip[c], ip[4+c], ip[8+c], ip[12+c] = x1,y1,x2,y2 -> disimpan sebagai [x1,x2,y1,y2]
      for (let c = 0; c < 3; c++) pi.set([k.ip[c], k.ip[8 + c], k.ip[4 + c], k.ip[12 + c]], 12 * i + 4 * c);
      ri.set([k.ip[3], k.ip[11], k.ip[7], k.ip[15]], 4 * i);
    });
    bones.set(nm, { f, p, pi, r, ri });
  }
  const morphs = new Map();
  if (o + 4 <= len) {
    const nm = dv.getUint32(o, true); o += 4;
    const raw2 = new Map();
    for (let i = 0; i < nm && o + 23 <= len; i++, o += 23) {
      const n = name(o, 15), l = raw2.get(n) || raw2.set(n, []).get(n);
      l.push([dv.getUint32(o + 15, true), dv.getFloat32(o + 19, true)]);
    }
    for (const [n, l] of raw2) { l.sort((a, b) => a[0] - b[0]); morphs.set(n, { f: Uint32Array.from(l, x => x[0]), w: Float32Array.from(l, x => x[1]) }); }
  }
  const ik = new Map();
  try {                                                            // kamera (61), cahaya (28), bayangan (9), lalu IK/properti; bagian belakang opsional
    for (const sz of [61, 28, 9]) { const c = dv.getUint32(o, true); o += 4 + c * sz; }
    const c = dv.getUint32(o, true); o += 4;
    const ev = [];
    for (let i = 0; i < c; i++) {
      const fr = dv.getUint32(o, true), k = dv.getUint32(o + 5, true); o += 9;
      const st = {};
      for (let j = 0; j < k; j++, o += 21) st[name(o, 20)] = u8[o + 20];
      ev.push([fr, st]);
    }
    ev.sort((a, b) => a[0] - b[0]);
    const names = new Set(ev.flatMap(e => Object.keys(e[1])));
    const f = Uint32Array.from(ev, e => e[0]);
    for (const n of names) {
      let last = 1; ik.set(n, { f, on: Uint8Array.from(ev, e => (last = n in e[1] ? e[1][n] : last)) });
    }
  } catch (e) { /* tanpa blok IK: semua IK dianggap menyala */ }
  return finish({ type: 'vmd', bones, morphs, ik });
}

function finish(m) {
  let last = 0;
  for (const t of m.bones.values()) if (t.f.length) last = Math.max(last, t.f[t.f.length - 1]);
  m.last = last;
  return m;
}

// ============================================================ pengambilan sampel
// interpolasi MMD: kurva Bezier kubik (0,0)-(x1,y1)-(x2,y2)-(1,1), x = fraksi waktu, y = fraksi nilai
function bez(x1, y1, x2, y2, x) {
  if (x1 === y1 && x2 === y2) return x;
  let lo = 0, hi = 1, s = x;
  for (let i = 0; i < 14; i++) {
    const t = 1 - s, cx = 3 * t * t * s * x1 + 3 * t * s * s * x2 + s * s * s;
    if (cx < x) lo = s; else hi = s;
    s = (lo + hi) / 2;
  }
  const t = 1 - s;
  return 3 * t * t * s * y1 + 3 * t * s * s * y2 + s * s * s;
}
// indeks i dengan f[i] <= frame < f[i+1]; -1 bila sebelum yang pertama
function seg(f, frame) {
  let lo = 0, hi = f.length - 1;
  if (!f.length || frame < f[0]) return -1;
  while (lo < hi) { const m = (lo + hi + 1) >> 1; if (f[m] <= frame) lo = m; else hi = m - 1; }
  return lo;
}
const QA = new THREE.Quaternion(), QB = new THREE.Quaternion();
export function sampleRot(t, frame, out) {
  if (!t || !t.f.length) return out.identity();
  const n = t.f.length, i = Math.max(0, seg(t.f, frame));
  QA.fromArray(t.r, 4 * i);
  if (i >= n - 1 || frame <= t.f[i]) return out.copy(QA);
  QB.fromArray(t.r, 4 * (i + 1));
  const g = (frame - t.f[i]) / (t.f[i + 1] - t.f[i]), k = 4 * (i + 1), a = t.ri;
  return out.copy(QA).slerp(QB, bez(a[k] / 127, a[k + 2] / 127, a[k + 1] / 127, a[k + 3] / 127, g));
}
export function samplePos(t, frame, out) {
  if (!t || !t.p || !t.f.length) return out.set(0, 0, 0);
  const n = t.f.length, i = Math.max(0, seg(t.f, frame));
  if (i >= n - 1 || frame <= t.f[i]) return out.set(t.p[3 * i], t.p[3 * i + 1], t.p[3 * i + 2]);
  const g = (frame - t.f[i]) / (t.f[i + 1] - t.f[i]), a = t.pi, v = [0, 0, 0];
  for (let c = 0; c < 3; c++) {
    const k = 12 * (i + 1) + 4 * c, y = bez(a[k] / 127, a[k + 2] / 127, a[k + 1] / 127, a[k + 3] / 127, g);
    v[c] = t.p[3 * i + c] + (t.p[3 * (i + 1) + c] - t.p[3 * i + c]) * y;
  }
  return out.set(v[0], v[1], v[2]);
}
export function ikOn(m, name, frame) {
  const s = m.ik.get(name); if (!s) return true;
  const i = seg(s.f, frame); return i < 0 ? true : s.on[i] !== 0;
}

// ============================================================ retarget
const FINGERS = [['親指０', 'ThumbMetacarpal'], ['親指１', 'ThumbProximal'], ['親指２', 'ThumbDistal'],
  ['人指１', 'IndexProximal'], ['人指２', 'IndexIntermediate'], ['人指３', 'IndexDistal'],
  ['中指１', 'MiddleProximal'], ['中指２', 'MiddleIntermediate'], ['中指３', 'MiddleDistal'],
  ['薬指１', 'RingProximal'], ['薬指２', 'RingIntermediate'], ['薬指３', 'RingDistal'],
  ['小指１', 'LittleProximal'], ['小指２', 'LittleIntermediate'], ['小指３', 'LittleDistal']];
const V = (x, y, z) => new THREE.Vector3(x, y, z);
const Z = V(0, 0, 1);

function basisQ(dir, hint) {                                       // kerangka ortonormal: e1 = arah tulang, e2 = hint tegak lurus e1
  const e1 = dir.clone().normalize(), e2 = hint.clone().addScaledVector(e1, -hint.dot(e1));
  if (e2.lengthSq() < 1e-10) e2.set(1, 0, 0).addScaledVector(e1, -e1.x);
  e2.normalize();
  return new THREE.Quaternion().setFromRotationMatrix(new THREE.Matrix4().makeBasis(e1, e2, new THREE.Vector3().crossVectors(e1, e2)));
}

/** rig = { has(name), off(name) -> Vector3 (offset lokal rest, sumbu +Z menghadap), hipsRest: Vector3 }
 *  hasil: { n, fps, quats: {nama: Float32Array(4n)}, hips: Float32Array(3n) } — dalam ruang +Z; pemanggil membalik untuk VRM0. */
export function retarget(m, rig, opts = {}) {
  const armDeg = opts.armAngle ?? 40, mmdLeg = opts.mmdLegLength ?? 7.0;
  const n = (opts.frames ?? m.last + 1), has = rig.has, T = nm => m.bones.get(nm);
  const hipsRest = rig.hipsRest;
  const legOff = {};
  for (const s of ['left', 'right']) {
    const up = rig.off(s + 'UpperLeg'), lo = rig.off(s + 'LowerLeg'), ft = rig.off(s + 'Foot');
    if (up && lo && ft) {
      const L1 = lo.length(), L2 = ft.length();
      legOff[s] = { up, lo, ft, L1, L2, rest1: basisQ(lo, Z).invert(), rest2: basisQ(ft, Z).invert(),
        ankle: hipsRest.clone().add(up).add(lo).add(ft) };
    }
  }
  const any = legOff.left || legOff.right;
  const legLen = any ? (any.ankle.y > 0 ? hipsRest.y - any.ankle.y : any.L1 + any.L2) : 0.75;
  const sc = opts.scale ?? (legLen > 0.05 ? legLen / mmdLeg : 0.1);

  const out = { quats: {}, hips: new Float32Array(3 * n), n, fps: FPS, scale: sc };
  const put = (nm, q, i) => { if (!has(nm)) return; (out.quats[nm] ||= new Float32Array(4 * n)).set([q.x, q.y, q.z, q.w], 4 * i); };

  const q = new THREE.Quaternion(), qa = new THREE.Quaternion(), qb = new THREE.Quaternion();
  const p = new THREE.Vector3();
  const rd = (nm, f, o) => { sampleRot(T(nm), f, o); o.set(-o.x, -o.y, o.z, o.w); return o; };   // MMD -> ruang VRM
  const pd = (nm, f, o) => { samplePos(T(nm), f, o); o.z = -o.z; return o; };
  const th = armDeg * Math.PI / 180;
  const dA = { left: new THREE.Quaternion().setFromAxisAngle(Z, -th), right: new THREE.Quaternion().setFromAxisAngle(Z, th) };

  const Qroot = new THREE.Quaternion(), Qc = new THREE.Quaternion(), Qg = new THREE.Quaternion(), Qlow = new THREE.Quaternion();
  const Qup = new THREE.Quaternion(), Hw = new THREE.Quaternion(), Hp = new THREE.Vector3(), tmp = new THREE.Vector3();
  const Troot = new THREE.Vector3(), Tc = new THREE.Vector3(), Tg = new THREE.Vector3();

  for (let i = 0; i < n; i++) {
    const f = i;
    rd('全ての親', f, Qroot); pd('全ての親', f, Troot);
    rd('センター', f, Qc); pd('センター', f, Tc);
    rd('グルーブ', f, Qg); pd('グルーブ', f, Tg);
    rd('下半身', f, Qlow);
    const Qbody = Qroot.clone().multiply(Qc).multiply(Qg);
    Hw.copy(Qbody).multiply(Qlow);
    // posisi pinggul: akar bergerak di ruang dunia; center/groove di ruang akar
    Hp.copy(hipsRest).addScaledVector(Tc.add(Tg), sc).applyQuaternion(Qroot).addScaledVector(Troot, sc);
    out.hips.set([Hp.x, Hp.y, Hp.z], 3 * i);
    put('hips', Hw, i);

    // batang tubuh: 下半身 hanya menggerakkan pinggul + kaki, jadi tulang belakang dikoreksi dengan kebalikannya
    rd('上半身', f, Qup);
    const spine = Qlow.clone().invert().multiply(Qup);
    const up2 = rd('上半身2', f, new THREE.Quaternion()), neck = rd('首', f, new THREE.Quaternion()), head = rd('頭', f, new THREE.Quaternion());
    if (has('chest')) put('chest', up2, i); else spine.multiply(up2);
    put('spine', spine, i);
    if (has('neck')) { put('neck', neck, i); put('head', head, i); } else put('head', neck.multiply(head), i);

    // lengan + jari: sudut A-pose menggeser kerangka rantai lengan (konjugasi), bahu tidak
    for (const [jp, en, side] of [['左', 'left', 'left'], ['右', 'right', 'right']]) {
      const d = dA[side], di = d.clone().invert();
      put(en + 'Shoulder', rd(jp + '肩', f, q), i);
      // tulang puntir (腕捩/手捩) digabung ke induknya: VRM tidak punya tulang puntir
      put(en + 'UpperArm', qa.copy(rd(jp + '腕', f, q)).multiply(rd(jp + '腕捩', f, qb)).multiply(d), i);
      put(en + 'LowerArm', qa.copy(di).multiply(rd(jp + 'ひじ', f, q)).multiply(rd(jp + '手捩', f, qb)).multiply(d), i);
      put(en + 'Hand', qa.copy(di).multiply(rd(jp + '手首', f, q)).multiply(d), i);
      for (const [fj, fv] of FINGERS) if (T(jp + fj)) put(en + fv, qa.copy(di).multiply(rd(jp + fj, f, q)).multiply(d), i);
    }

    // kaki
    for (const [jp, en] of [['左', 'left'], ['右', 'right']]) {
      const lg = legOff[en]; if (!lg) continue;
      const kFK = rd(jp + '足', f, new THREE.Quaternion()), hFK = rd(jp + 'ひざ', f, new THREE.Quaternion()), aFK = rd(jp + '足首', f, new THREE.Quaternion());
      const useIk = T(jp + '足ＩＫ') && ikOn(m, jp + '足ＩＫ', f);
      if (!useIk) {                                                // FK murni
        put(en + 'UpperLeg', kFK, i); put(en + 'LowerLeg', hFK, i); put(en + 'Foot', aFK, i);
        continue;
      }
      // target pergelangan kaki di ruang dunia
      pd(jp + '足ＩＫ親', f, p); const Tp = p.clone();
      pd(jp + '足ＩＫ', f, p);
      const Tt = lg.ankle.clone().addScaledVector(Tp.add(p), sc).applyQuaternion(Qroot).addScaledVector(Troot, sc);
      const P0 = lg.up.clone().applyQuaternion(Hw).add(Hp);
      const a = Tt.clone().sub(P0);
      let d = a.length();
      const dmax = (lg.L1 + lg.L2) * 0.999, dmin = Math.abs(lg.L1 - lg.L2) + 1e-3;
      const aHat = d > 1e-6 ? a.clone().divideScalar(d) : V(0, -1, 0);
      d = Math.min(dmax, Math.max(dmin, d));
      // bidang tekuk lutut: sumbu depan paha FK, diputar dengan "swing" minimal ke arah target (meniru CCD MMD)
      const thFK = Hw.clone().multiply(kFK);
      const dirFK = lg.lo.clone().normalize().applyQuaternion(thFK);
      const fsw = Z.clone().applyQuaternion(thFK).applyQuaternion(new THREE.Quaternion().setFromUnitVectors(dirFK, aHat));
      let pole = fsw.addScaledVector(aHat, -fsw.dot(aHat));
      if (pole.lengthSq() < 1e-6) pole = Z.clone().applyQuaternion(Hw).addScaledVector(aHat, -Z.clone().applyQuaternion(Hw).dot(aHat));
      if (pole.lengthSq() < 1e-6) pole.set(0, 0, 1);
      pole.normalize();
      const cosA = Math.min(1, Math.max(-1, (lg.L1 * lg.L1 + d * d - lg.L2 * lg.L2) / (2 * lg.L1 * d)));
      const sinA = Math.sqrt(1 - cosA * cosA);
      const u = aHat.clone().multiplyScalar(cosA).addScaledVector(pole, sinA);             // arah paha
      const K = P0.clone().addScaledVector(u, lg.L1);                                      // posisi lutut
      const w = P0.clone().addScaledVector(aHat, d).sub(K).normalize();                    // arah betis
      const thW = basisQ(u, pole).multiply(lg.rest1), lowW = basisQ(w, pole).multiply(lg.rest2);
      const hwInv = Hw.clone().invert();
      put(en + 'UpperLeg', hwInv.multiply(thW), i);
      put(en + 'LowerLeg', thW.clone().invert().multiply(lowW), i);
      if (T(jp + 'つま先ＩＫ') && ikOn(m, jp + 'つま先ＩＫ', f)) {                       // IK ujung kaki menyala: orientasi kaki ikut tulang IK
        const qk = rd(jp + '足ＩＫ', f, new THREE.Quaternion()), qp = rd(jp + '足ＩＫ親', f, new THREE.Quaternion());
        put(en + 'Foot', lowW.clone().invert().multiply(Qroot).multiply(qp).multiply(qk), i);
      } else put(en + 'Foot', aFK, i);
    }
  }
  return out;
}

// ============================================================ VRM -> rig + AnimationClip
const OFF_BONES = ['leftUpperLeg', 'leftLowerLeg', 'leftFoot', 'rightUpperLeg', 'rightLowerLeg', 'rightFoot'];

export function buildClip(m, vrm, opts = {}) {
  const hum = vrm.humanoid, v0 = vrm.meta?.metaVersion === '0';
  const node = nm => hum.getNormalizedBoneNode(nm);
  const fl = v => (v0 ? V(-v.x, v.y, -v.z) : v.clone());            // VRM0 menghadap -Z di rig: bekerja di ruang +Z lalu balik lagi
  const offs = {};
  for (const b of OFF_BONES) { const nd = node(b); offs[b] = nd ? fl(nd.position) : null; }
  const hn = node('hips');
  const rig = { has: nm => !!node(nm), off: nm => offs[nm], hipsRest: fl(opts.restHips ?? hn?.position ?? V(0, 0.9, 0)) };
  const r = retarget(m, rig, opts);
  const times = new Float32Array(r.n); for (let i = 0; i < r.n; i++) times[i] = i / r.fps;
  const tracks = [];
  for (const [nm, vals] of Object.entries(r.quats)) {
    if (v0) for (let i = 0; i < vals.length; i += 4) { vals[i] = -vals[i]; vals[i + 2] = -vals[i + 2]; }
    tracks.push(new THREE.QuaternionKeyframeTrack(`${node(nm).name}.quaternion`, times, vals));
  }
  if (hn) {
    if (v0) for (let i = 0; i < r.hips.length; i += 3) { r.hips[i] = -r.hips[i]; r.hips[i + 2] = -r.hips[i + 2]; }
    tracks.push(new THREE.VectorKeyframeTrack(`${hn.name}.position`, times, r.hips));
  }
  const clip = new THREE.AnimationClip(opts.name || 'dance', (r.n - 1) / r.fps, tracks);
  clip.userData = { scale: r.scale, frames: r.n };
  return clip;
}
