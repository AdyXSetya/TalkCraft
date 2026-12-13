// pmx-physics.js — fisika rambut + pakaian untuk model PMX, UNIVERSAL: tidak ada daftar nama (rambut/rok/jas/pita).
// Semua dibaca dari data fisika yang sudah ada di dalam berkas PMX itu sendiri (rigid body + joint):
//   - tulang yang punya rigid body mode "fisika" (1/2)  -> tulang dinamis (rambut, rok, lengan baju, jas, tali, pita ...)
//   - rigid body mode 0 (mengikuti tulang)               -> penabrak (kepala, badan, lengan, kaki) supaya kain tidak menembus tubuh
//   - batas putar joint                                  -> sudut ayun maksimum tiap tulang
//   - peredaman rigid body                               -> seberapa cepat gerak mereda
//   - grup/mask tabrakan                                 -> siapa boleh menabrak siapa
// Cara kerja: tiap tulang dinamis dianggap rantai pegas (seperti spring bone VRM). Ujung tulang (tip) bergerak dengan
// kelembaman di ruang dunia, ditarik pelan ke posisi pose (hasil animasi/idle), dibatasi panjang tulang, sudut ayun dan
// tabrakan, lalu tulangnya diputar menghadap ujung itu. Model tanpa data fisika dibiarkan apa adanya (tidak ada efek).
import * as THREE from 'three';

const D = Math.PI / 180;
const G = 3.6;               // gravitasi efektif (m/s²): sengaja lebih kecil dari 9.8 agar kain tidak melorot dari pose
const STIFF = 140;           // tarikan ke pose (1/s²): ~1.9 Hz
const MAX_DT = 1 / 30;
const SAMPLES = [0.5, 1];     // titik periksa tabrakan sepanjang tulang (tengah + ujung)
const JUMP = 0.45;           // loncatan akar > 45 cm dalam satu frame = teleport (mis. dance mengulang): reset, jangan melecut

const v1 = new THREE.Vector3(), v2 = new THREE.Vector3(), v3 = new THREE.Vector3(), v4 = new THREE.Vector3();
const hd = new THREE.Vector3(), tg = new THREE.Vector3(), nx = new THREE.Vector3(), rd = new THREE.Vector3(), nd = new THREE.Vector3();
const qw = new THREE.Quaternion(), qp = new THREE.Quaternion(), qd = new THREE.Quaternion(), qa = new THREE.Quaternion();
const pu = new THREE.Vector3(), sc = new THREE.Vector3(), ps = new THREE.Vector3(), eu = new THREE.Euler();

// titik terdekat pada ruas a-b terhadap p; hasil di out, mengembalikan jaraknya
function segDist(p, a, b, out) {
  v4.subVectors(b, a);
  const l2 = v4.lengthSq(), t = l2 > 1e-12 ? Math.min(1, Math.max(0, v3.subVectors(p, a).dot(v4) / l2)) : 0;
  out.copy(a).addScaledVector(v4, t);
  return p.distanceTo(out);
}

export class PmxPhysics {
  constructor(model, bodies, joints) {
    this.m = model;
    this.enabled = true;
    const { bones, info } = model, n = bones.length;
    this.isDyn = new Uint8Array(n);
    this.list = [];                                   // tulang dinamis, induk lebih dulu
    this.cols = [];                                   // penabrak
    this.needInit = true;
    if (!bodies?.length) return;

    // ---- batas ayun per tulang dari joint (sisi anak = tubuh dinamis) ----
    const limit = new Map();
    for (const j of joints ?? []) {
      const A = bodies[j.a], B = bodies[j.b]; if (!A || !B) continue;
      const kid = B.mode > 0 ? B : A.mode > 0 ? A : null; if (!kid || kid.bone < 0) continue;
      const lim = Math.max(...j.rotMin.map(Math.abs), ...j.rotMax.map(Math.abs));
      limit.set(kid.bone, Math.max(limit.get(kid.bone) ?? 0, lim));
    }

    const kids = new Map();                           // anak pertama tiap tulang
    info.forEach((b, i) => { if (b.parent >= 0 && !kids.has(b.parent)) kids.set(b.parent, i); });
    const depth = i => { let d = 0; for (let p = info[i].parent; p >= 0 && d < 400; p = info[p].parent) d++; return d; };

    const own = new Map();
    for (const b of bodies) if (b.mode > 0 && b.bone >= 0 && b.bone < n && !own.has(b.bone)) own.set(b.bone, b);

    for (const [i, body] of own) {
      const b = info[i];
      // ujung tulang: tail bone -> offset tail -> anak pertama -> pusat rigid body (digandakan) -> ke bawah
      let t = null;
      if (b.tailBone >= 0 && info[b.tailBone]) t = info[b.tailBone].pos.map((x, k) => x - b.pos[k]);
      else if (b.tailOff) t = b.tailOff;
      const small = a => !a || Math.hypot(...a) < 0.05;
      if (small(t) && kids.has(i)) t = info[kids.get(i)].pos.map((x, k) => x - b.pos[k]);
      if (small(t)) t = body.pos.map((x, k) => (x - b.pos[k]) * 2);
      if (small(t)) t = [0, -0.6, 0];
      const lim = (limit.get(i) ?? 25 * D);
      const rad = body.shape === 1 ? Math.min(...body.size) : body.size[0];
      this.list.push({
        i, bone: bones[i], parent: bones[i].parent, depth: depth(i),
        tip: new THREE.Vector3(...t),
        lim0: Math.max(0.4 * D, Math.min(lim, 60 * D)), lim: 0,
        drag0: 3 + 6 * Math.min(1, Math.max(0, (body.lin + body.ang) / 2)), drag: 0,
        rad, group: body.group, mask: body.mask, cols: [],
        cur: new THREE.Vector3(), vel: new THREE.Vector3(), head: new THREE.Vector3()
      });
      this.isDyn[i] = 1;
    }
    this.list.sort((a, b) => a.depth - b.depth || a.i - b.i);
    this.tune();

    // ---- penabrak: rigid body mode 0 yang menempel pada tulang bukan-dinamis ----
    for (const b of bodies) {
      if (b.mode !== 0 || b.bone < 0 || b.bone >= n || this.isDyn[b.bone]) continue;
      const bi = info[b.bone];
      const q = new THREE.Quaternion().setFromEuler(eu.set(-b.rot[0], -b.rot[1], b.rot[2], 'YXZ'));
      const off = new THREE.Vector3(b.pos[0] - bi.pos[0], b.pos[1] - bi.pos[1], b.pos[2] - bi.pos[2]);
      const half = b.shape === 2 ? b.size[1] / 2 : 0;
      const ax = new THREE.Vector3(0, 1, 0).applyQuaternion(q).multiplyScalar(half);
      this.cols.push({
        bone: bones[b.bone], bi: b.bone, group: b.group, mask: b.mask,
        a: off.clone().sub(ax), b: off.clone().add(ax),
        r: b.shape === 1 ? Math.min(...b.size) : b.size[0],
        wa: new THREE.Vector3(), wb: new THREE.Vector3(), wr: 0
      });
    }
    // jarak "pose rakitan": seberapa dekat kain memang dibuat terhadap badan oleh penciptanya. Hanya ini yang jadi
    // batas keleluasaan; gerak animasi yang menekan badan ke kain tetap mendorong kain keluar sepenuhnya.
    const bp = i => new THREE.Vector3(...info[i].pos);
    const BA = new THREE.Vector3(), BB = new THREE.Vector3(), BP = new THREE.Vector3(), BO = new THREE.Vector3();
    for (const d of this.list) {
      const head = bp(d.i), tip = head.clone().add(d.tip);
      d.rest = [];
      d.cols.length = 0;
      this.cols.forEach((c, k) => {
        if (!((d.mask >> c.group & 1) && (c.mask >> d.group & 1))) return;
        const o = bp(c.bi);
        BA.copy(c.a).add(o); BB.copy(c.b).add(o);
        d.cols.push(k);
        d.rest.push(SAMPLES.map(f => segDist(BP.lerpVectors(head, tip, f), BA, BB, BO)));
      });
    }
  }

  // dorong titik sampel (tengah + ujung tulang) keluar dari penabrak; gerak sampel diterjemahkan ke ujung (/f)
  _collide(d, hd, nx) {
    for (let j = 0; j < d.cols.length; j++) {
      const c = this.cols[d.cols[j]], sc = c.bone.matrixWorld.getMaxScaleOnAxis();
      for (let k = 0; k < SAMPLES.length; k++) {
        const f = SAMPLES[k];
        v1.lerpVectors(hd, nx, f);
        const r = Math.min(c.wr + d.rad * 0.7 * sc, d.rest[j][k] * sc * 0.97);
        const dist = segDist(v1, c.wa, c.wb, v2);
        if (dist >= r) continue;
        if (dist > 1e-6) pu.subVectors(v1, v2).multiplyScalar((r / dist - 1) / f);
        else pu.set(0, r / f, 0);
        nx.add(pu);
      }
    }
  }

  // panjang tulang tetap + sudut ayun dari arah pose (rd) dibatasi lim
  _fit(hd, rd, nx, len, lim) {
    nd.subVectors(nx, hd);
    if (nd.lengthSq() < 1e-12) nd.copy(rd); else nd.normalize();
    const ang = Math.acos(Math.min(1, Math.max(-1, rd.dot(nd))));
    if (ang > lim) {
      v1.crossVectors(rd, nd);
      if (v1.lengthSq() > 1e-12) nd.copy(rd).applyQuaternion(qa.setFromAxisAngle(v1.normalize(), lim));
      else nd.copy(rd);
    }
    nx.copy(hd).addScaledVector(nd, len);
  }

  // setelan pengguna: swing = pengali sudut ayun maksimum (0 = hampir kaku), damp = pengali peredaman (besar = cepat mereda). 1 = bawaan model.
  tune(swing = 1, damp = 1) {
    this.swing = swing; this.damp = damp;
    for (const d of this.list) {
      d.lim = Math.max(0.2 * D, Math.min(d.lim0 * swing, 60 * D));
      d.drag = d.drag0 * damp;
    }
  }

  get count() { return this.list.length; }
  get active() { return this.enabled && this.list.length > 0; }
  reset() { this.needInit = true; }

  // dipanggil tiap frame SETELAH pose (animasi/idle) diterapkan ke tulang dan SEBELUM render
  step(dt, o = {}) {
    if (!this.active) return;
    const root = this.m.scene;
    dt = Math.min(Math.max(dt, 1e-3), MAX_DT);
    root.updateMatrixWorld(true);                      // pose murni, belum ada fisika

    for (const c of this.cols) {                       // penabrak ke ruang dunia
      const mw = c.bone.matrixWorld;
      c.wa.copy(c.a).applyMatrix4(mw); c.wb.copy(c.b).applyMatrix4(mw);
      c.wr = c.r * mw.getMaxScaleOnAxis();
    }

    const t = (o.t ?? performance.now() / 1000), wind = o.wind ?? 0;
    const wx = Math.sin(t * 0.37) * 0.8 + Math.sin(t * 0.9 + 1) * 0.35, wz = Math.cos(t * 0.29 + 2) * 0.6;
    const gust = wind * (0.55 + 0.45 * Math.sin(t * 0.63));
    const pin = this.needInit; this.needInit = false;

    for (const d of this.list) {
      const bone = d.bone, mw = bone.matrixWorld;
      hd.setFromMatrixPosition(mw);
      tg.copy(d.tip).applyMatrix4(mw);                 // ujung pada pose
      if (pin || d.head.distanceToSquared(hd) > JUMP * JUMP) { d.cur.copy(tg); d.vel.set(0, 0, 0); }
      d.head.copy(hd);

      // gaya: tarikan ke pose, gravitasi, angin tipis, lalu peredaman
      nx.copy(d.cur);
      v1.subVectors(tg, d.cur).multiplyScalar(STIFF);
      v1.y -= G;
      v1.x += wx * gust * 0.8; v1.z += wz * gust * 0.8;
      d.vel.addScaledVector(v1, dt).multiplyScalar(Math.exp(-d.drag * dt));
      nx.addScaledVector(d.vel, dt);

      // kendala: tabrakan -> panjang tetap -> batas ayun, diulang; putaran terakhir tabrakan menang atas batas ayun
      const len = tg.distanceTo(hd);
      rd.subVectors(tg, hd).normalize();
      for (let it = 0; it < 3; it++) { this._collide(d, hd, nx); this._fit(hd, rd, nx, len, d.lim); }
      this._collide(d, hd, nx); this._fit(hd, rd, nx, len, Math.PI);
      nd.subVectors(nx, hd).normalize();
      // kecepatan baru = campuran gerak murni (v2) dan gerak setelah dikoreksi tabrakan/batas ayun, lalu diredam sekali lagi.
      // Tanpa ini koreksi yang berebut tiap frame (batas ayun kecil vs tabrakan badan) terbaca sebagai kecepatan -> kain memantul/bergetar.
      v2.copy(d.vel); d.vel.subVectors(nx, d.cur).divideScalar(dt).lerp(v2, 0.6).multiplyScalar(Math.exp(-d.drag * dt));
      d.cur.copy(nx);

      // putar tulang: dari arah pose ke arah baru, di ruang dunia, lalu ke ruang lokal
      mw.decompose(ps, qw, sc);
      qd.setFromUnitVectors(rd, nd);
      qw.premultiply(qd);
      if (bone.parent) { bone.parent.matrixWorld.decompose(ps, qp, sc); qp.invert(); qw.premultiply(qp); }
      bone.quaternion.copy(qw);
      bone.updateMatrixWorld(true);                    // anak-anaknya (rantai) ikut
    }
  }
}
