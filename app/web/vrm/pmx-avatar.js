// pmx-avatar.js — memuat model MMD (.pmx) dari satu berkas .zip (pmx + tekstur), dibaca di memori.
// Berkas model tidak diubah dan tidak diekstrak ke disk. Koordinat MMD (kidal) -> three.js: z dibalik.
import * as THREE from 'three';
import { PmxPhysics } from './pmx-physics.js';

export const MMD_SCALE = 0.08;          // 1 satuan MMD ~ 8 cm

// ---------- zip (stored + deflate) ----------
export function readZip(buf) {
  const dv = new DataView(buf), u8 = new Uint8Array(buf);
  let e = buf.byteLength - 22;
  while (e >= 0 && dv.getUint32(e, true) !== 0x06054b50) e--;
  if (e < 0) throw new Error('bukan berkas zip');
  const n = dv.getUint16(e + 10, true);
  let o = dv.getUint32(e + 16, true);
  const utf = new TextDecoder('utf-8', { fatal: true });
  let sj = null; try { sj = new TextDecoder('shift-jis'); } catch (x) { /* WebView lama */ }
  const files = [];
  for (let i = 0; i < n; i++) {
    const flag = dv.getUint16(o + 8, true), method = dv.getUint16(o + 10, true), size = dv.getUint32(o + 20, true);
    const nl = dv.getUint16(o + 28, true), xl = dv.getUint16(o + 30, true), cl = dv.getUint16(o + 32, true), lo = dv.getUint32(o + 42, true);
    const raw = u8.subarray(o + 46, o + 46 + nl);
    let name; try { name = utf.decode(raw); } catch (x) { name = (flag & 0x800 || !sj ? new TextDecoder() : sj).decode(raw); }
    files.push({
      name: name.replace(/\\/g, '/'),
      async data() {
        if (flag & 1) throw new Error('zip berkata sandi belum didukung: ekstrak lalu zip ulang tanpa sandi');
        const s = lo + 30 + dv.getUint16(lo + 26, true) + dv.getUint16(lo + 28, true), part = u8.slice(s, s + size);
        if (method === 0) return part;
        if (method !== 8) throw new Error('metode kompresi zip tidak didukung');
        return new Uint8Array(await new Response(new Blob([part]).stream().pipeThrough(new DecompressionStream('deflate-raw'))).arrayBuffer());
      }
    });
    o += 46 + nl + xl + cl;
  }
  return files;
}

// ---------- pmx ----------
export function parsePmx(u8) {
  const dv = new DataView(u8.buffer, u8.byteOffset, u8.byteLength);
  let o = 4;
  if (String.fromCharCode(...u8.subarray(0, 3)) !== 'PMX') throw new Error('bukan berkas .pmx');
  const f32 = () => { const v = dv.getFloat32(o, true); o += 4; return v; };
  const i32 = () => { const v = dv.getInt32(o, true); o += 4; return v; };
  const u8_ = () => u8[o++];
  const u16 = () => { const v = dv.getUint16(o, true); o += 2; return v; };
  f32();
  const ng = u8_(), g = u8.subarray(o, o + ng); o += ng;
  const [enc, uvx, vs, ts, ms, bs] = g;
  const dec = new TextDecoder(enc === 0 ? 'utf-16le' : 'utf-8');
  const text = () => { const n = i32(), s = dec.decode(u8.subarray(o, o + n)); o += n; return s; };
  const idx = sz => { const v = sz === 1 ? dv.getInt8(o) : sz === 2 ? dv.getInt16(o, true) : dv.getInt32(o, true); o += sz; return v; };
  const vidx = () => { const v = vs === 1 ? u8[o] : vs === 2 ? dv.getUint16(o, true) : dv.getInt32(o, true); o += vs; return v; };
  const vec = () => [f32(), f32(), -f32()];
  const name = text(); text(); text(); text();

  const nv = i32();
  const pos = new Float32Array(nv * 3), nor = new Float32Array(nv * 3), uv = new Float32Array(nv * 2);
  const si = new Uint16Array(nv * 4), sw = new Float32Array(nv * 4);
  for (let i = 0; i < nv; i++) {
    pos.set(vec(), 3 * i); nor.set(vec(), 3 * i); uv[2 * i] = f32(); uv[2 * i + 1] = f32();
    o += 16 * uvx;
    const t = u8_(), b = [0, 0, 0, 0], w = [0, 0, 0, 0];
    if (t === 0) { b[0] = idx(bs); w[0] = 1; }
    else if (t === 1 || t === 3) { b[0] = idx(bs); b[1] = idx(bs); w[0] = f32(); w[1] = 1 - w[0]; if (t === 3) o += 36; }
    else { for (let k = 0; k < 4; k++) b[k] = idx(bs); for (let k = 0; k < 4; k++) w[k] = f32(); }
    o += 4;                                                        // skala garis tepi
    const sum = w[0] + w[1] + w[2] + w[3] || 1;
    for (let k = 0; k < 4; k++) { si[4 * i + k] = Math.max(0, b[k]); sw[4 * i + k] = w[k] / sum; }
  }
  const nf = i32(), index = new Uint32Array(nf);
  for (let i = 0; i < nf; i += 3) { const a = vidx(), b = vidx(), c = vidx(); index[i] = a; index[i + 1] = c; index[i + 2] = b; }
  const textures = Array.from({ length: i32() }, () => text().replace(/\\/g, '/'));
  const materials = Array.from({ length: i32() }, () => {
    const name = text(); text();
    const color = [f32(), f32(), f32()], alpha = f32();
    o += 28;                                                       // specular + ambient
    const flags = u8_(); o += 20;                                  // warna + tebal garis tepi
    const tex = idx(ts); idx(ts); u8_();
    if (u8_()) u8_(); else idx(ts);
    text();
    return { name, color, alpha, flags, tex, count: i32() };
  });
  const bones = Array.from({ length: i32() }, () => {
    const b = { name: text() }; text();
    b.pos = vec(); b.parent = idx(bs); b.layer = i32();
    const f = u16();
    if (f & 1) b.tailBone = idx(bs); else b.tailOff = vec();
    if (f & 0x300) b.append = { from: idx(bs), ratio: f32(), rot: !!(f & 0x100), move: !!(f & 0x200) };
    if (f & 0x400) o += 12;
    if (f & 0x800) o += 24;
    if (f & 0x2000) o += 4;
    if (f & 0x20) {
      const ik = b.ik = { target: idx(bs), loop: i32(), angle: f32(), links: [] };
      for (let k = 0, n = i32(); k < n; k++) {
        const l = { bone: idx(bs) };
        if (u8_()) { const a = [f32(), f32(), f32()], c = [f32(), f32(), f32()]; l.min = [-c[0], -c[1], a[2]]; l.max = [-a[0], -a[1], c[2]]; }
        ik.links.push(l);
      }
    }
    return b;
  });
  // morph wajah: hanya vertex (1) dan group (0) yang dipakai; jenis lain dilewati dengan ukuran tetapnya
  const morphs = Array.from({ length: i32() }, () => {
    const mo = { name: text() }; text(); mo.panel = u8_();
    const type = u8_(), n = i32(); mo.type = type;
    if (type === 1) {
      mo.vi = new Uint32Array(n); mo.d = new Float32Array(3 * n);
      for (let i = 0; i < n; i++) { mo.vi[i] = vidx(); mo.d.set(vec(), 3 * i); }
    } else if (type === 0) mo.group = Array.from({ length: n }, () => [idx(g[6]), f32()]);
    else if (type === 8) {                                          // morph material: ubah warna/alfa material saat morph aktif
      mo.mat = Array.from({ length: n }, () => {
        const e = { mat: idx(ms), op: u8_() };
        e.diffuse = [f32(), f32(), f32(), f32()];
        o += 12 + 4 + 12;                                            // specular, shininess, ambient
        e.edge = [f32(), f32(), f32(), f32()]; o += 4;               // warna + tebal garis tepi
        o += 48;                                                     // tekstur, sphere, toon
        return e;
      });
    } else {
      const size = type === 2 ? bs + 28 : type <= 7 ? vs + 16 : type === 8 ? g[4] + 113 : type === 9 ? g[6] + 4 : type === 10 ? g[7] + 25 : -1;
      if (size < 0) throw new Error('jenis morph tidak dikenal');
      o += n * size;
    }
    return mo;
  });
  // fisika bawaan model (rigid body + joint). Gagal baca tidak fatal: model tetap tampil, hanya tanpa fisika.
  let bodies = [], joints = [];
  try {
    for (let k = 0, n = i32(); k < n; k++) {                      // frame tampilan: dilewati
      text(); text(); u8_();
      for (let j = 0, c = i32(); j < c; j++) { const t = u8_(); idx(t === 0 ? bs : g[6]); }
    }
    bodies = Array.from({ length: i32() }, () => {
      const r = { name: text() }; text();
      r.bone = idx(bs); r.group = u8_(); r.mask = u16(); r.shape = u8_();
      r.size = [f32(), f32(), f32()]; r.pos = vec();
      r.rot = [f32(), f32(), f32()];
      r.mass = f32(); r.lin = f32(); r.ang = f32(); f32(); f32(); r.mode = u8_();
      return r;
    });
    joints = Array.from({ length: i32() }, () => {
      text(); text(); u8_();
      const j = { a: idx(g[7]), b: idx(g[7]) };
      j.pos = vec(); o += 12;                                      // rotasi sumbu joint tidak dipakai
      o += 24;                                                     // batas gerak (tidak dipakai)
      j.rotMin = [f32(), f32(), f32()]; j.rotMax = [f32(), f32(), f32()];
      o += 12; j.spring = [f32(), f32(), f32()];                   // pegas putar (pegas gerak dilewati)
      return j;
    });
  } catch (e) { console.warn('fisika model tidak terbaca:', e); bodies = []; joints = []; }
  return { name, pos, nor, uv, si, sw, index, textures, materials, bones, morphs, bodies, joints };
}

// ---------- tekstur ----------
function decodeTga(d) {
  const type = d[2], w = d[12] | d[13] << 8, h = d[14] | d[15] << 8, bpp = d[16] >> 3, top = d[17] & 0x20;
  if (![2, 3, 10, 11].includes(type)) return null;
  const out = new Uint8Array(w * h * 4);
  let o = 18 + d[0], p = 0;
  const put = s => {
    const x = p % w, y = (p / w) | 0, q = 4 * ((top ? y : h - 1 - y) * w + x); p++;
    if (bpp === 1) out.set([d[s], d[s], d[s], 255], q);
    else out.set([d[s + 2], d[s + 1], d[s], bpp === 4 ? d[s + 3] : 255], q);
  };
  while (p < w * h && o < d.length) {
    if (type < 9) { put(o); o += bpp; continue; }
    const c = d[o++], n = (c & 127) + 1;
    if (c & 128) { for (let i = 0; i < n; i++) put(o); o += bpp; } else for (let i = 0; i < n; i++, o += bpp) put(o);
  }
  return new ImageData(new Uint8ClampedArray(out.buffer), w, h);
}
async function loadTexture(entry) {
  const data = await entry.data();
  const img = /\.tga$/i.test(entry.name) ? decodeTga(data) : data;
  if (!img) return null;
  const bmp = await createImageBitmap(img instanceof ImageData ? img : new Blob([data]), { premultiplyAlpha: 'none' });
  const t = new THREE.Texture(bmp);
  t.flipY = false; t.colorSpace = THREE.SRGBColorSpace; t.wrapS = t.wrapT = THREE.RepeatWrapping; t.needsUpdate = true;
  return t;
}

// ---------- kacamata ----------
// Lensa dikenali dari nama materialnya; bingkainya sering menumpang di material lain, jadi diambil juga potongan mesh
// lepas yang seluruhnya berada di sekitar lensa (wajah, mata, rambut, kulit tidak pernah ikut).
// Hasil: daftar posisi awal segitiga di index (kosong = model tidak punya kacamata).
function findGlasses(m) {
  const isLens = x => /sun ?glass|glasses|megane|眼鏡|めがね|メガネ|サングラス/i.test(x.name);
  if (!m.materials.some(isLens)) return [];
  const lens = [], lo = [Infinity, Infinity, Infinity], hi = [-Infinity, -Infinity, -Infinity], rest = [];
  let start = 0;
  for (const mt of m.materials) {
    const end = start + mt.count;
    if (isLens(mt)) for (let i = start; i < end; i += 3) {
      lens.push(i);
      for (let k = 0; k < 3; k++) for (let c = 0; c < 3; c++) { const v = m.pos[3 * m.index[i + k] + c]; lo[c] = Math.min(lo[c], v); hi[c] = Math.max(hi[c], v); }
    } else if (!/face|eye|brow|skin|hair|teeth|顔|目|眉|肌|髪|歯|瞳/i.test(mt.name)) rest.push([start, end]);
    start = end;
  }
  const near = v => [0, 1, 2].every(c => m.pos[3 * v + c] >= lo[c] - 0.25 && m.pos[3 * v + c] <= hi[c] + 0.25);
  for (const [a, b] of rest) {                                     // potongan tersambung (vertex seposisi dianggap satu)
    const ids = new Map(), parent = [], root = x => { while (parent[x] !== x) x = parent[x] = parent[parent[x]]; return x; };
    const id = v => {
      const key = m.pos[3 * v] + ',' + m.pos[3 * v + 1] + ',' + m.pos[3 * v + 2];
      if (!ids.has(key)) { ids.set(key, parent.length); parent.push(parent.length); }
      return ids.get(key);
    };
    const tri = [];
    for (let i = a; i < b; i += 3) {
      const x = id(m.index[i]), y = id(m.index[i + 1]), z = id(m.index[i + 2]);
      parent[root(y)] = root(x); parent[root(z)] = root(x); tri.push([i, x]);
    }
    const outside = new Set();
    for (const [i, x] of tri) if (![0, 1, 2].every(k => near(m.index[i + k]))) outside.add(root(x));
    for (const [i, x] of tri) if (!outside.has(root(x))) lens.push(i);
  }
  return lens;
}

// ---------- rakit ----------
// name = berkas .pmx tertentu di dalam zip (aksesori); tanpa name = pilih karakternya.
// Hasilnya membawa parts: semua .pmx di zip, dan file: yang sedang dimuat.
export async function loadPmxZip(url, name) {
  const res = await fetch(url);
  if (!res.ok) throw new Error('HTTP ' + res.status);
  const files = readZip(await res.arrayBuffer());
  // zip bisa berisi beberapa .pmx (karakter + payung/senjata/aksesori): pilih yang tulang manusianya paling lengkap,
  // seri -> vertex terbanyak. Nama berkas dan letak folder tidak menentukan.
  const HUMAN = ['頭', '首', '上半身', '下半身', '左腕', '右腕', '左ひじ', '右ひじ', '左足', '右足', '左ひざ', '右ひざ'];
  let best = null;
  const pmxFiles = files.filter(x => /\.pmx$/i.test(x.name) && !x.name.startsWith('__MACOSX/'));
  for (const f of name ? pmxFiles.filter(x => x.name === name) : pmxFiles) {
    try {
      const m = parsePmx(await f.data()), names = new Set(m.bones.map(x => x.name));
      const c = { entry: f, m, score: HUMAN.filter(n => names.has(n)).length, nv: m.pos.length };
      if (!best || c.score > best.score || (c.score === best.score && c.nv > best.nv)) best = c;
    } catch (e) { console.warn('pmx dilewati:', f.name, e); }
  }
  if (!best) throw new Error('tidak ada .pmx yang bisa dibaca di dalam zip');
  const { entry, m } = best;
  const dir = entry.name.slice(0, entry.name.lastIndexOf('/') + 1);
  const byName = new Map(files.map(f => [f.name.toLowerCase(), f]));
  const find = p => byName.get((dir + p).toLowerCase()) ?? files.find(f => f.name.toLowerCase().endsWith('/' + p.split('/').pop().toLowerCase()) || f.name.toLowerCase() === p.toLowerCase());
  const missing = [], cache = new Map();
  const texture = async i => {
    if (i < 0 || i >= m.textures.length) return null;
    if (!cache.has(i)) {
      const f = find(m.textures[i]);
      const t = f ? await loadTexture(f).catch(() => null) : null;
      if (!t) missing.push(m.textures[i]);
      cache.set(i, t);
    }
    return cache.get(i);
  };

  const geo = new THREE.BufferGeometry();
  geo.setAttribute('position', new THREE.BufferAttribute(m.pos, 3));
  geo.setAttribute('normal', new THREE.BufferAttribute(m.nor, 3));
  geo.setAttribute('uv', new THREE.BufferAttribute(m.uv, 2));
  geo.setAttribute('skinIndex', new THREE.BufferAttribute(m.si, 4));
  geo.setAttribute('skinWeight', new THREE.BufferAttribute(m.sw, 4));
  geo.setIndex(new THREE.BufferAttribute(m.index, 1));
  const mats = [];
  let start = 0;
  for (const [i, mt] of m.materials.entries()) {
    geo.addGroup(start, mt.count, i); start += mt.count;
    const map = await texture(mt.tex);
    mats.push(new THREE.MeshBasicMaterial({
      map, color: new THREE.Color().setRGB(...mt.color.map(c => (map ? 1 : c)), THREE.SRGBColorSpace),
      opacity: mt.alpha, visible: mt.alpha > 0, transparent: true, alphaTest: 0.02,
      side: mt.flags & 1 ? THREE.DoubleSide : THREE.FrontSide
    }));
  }

  const bones = m.bones.map(b => { const o = new THREE.Bone(); o.name = b.name; return o; });
  const mesh = new THREE.SkinnedMesh(geo, mats);
  mesh.frustumCulled = false;
  m.bones.forEach((b, i) => {
    const p = b.parent >= 0 ? m.bones[b.parent].pos : [0, 0, 0];
    bones[i].position.set(b.pos[0] - p[0], b.pos[1] - p[1], b.pos[2] - p[2]);
    (b.parent >= 0 ? bones[b.parent] : mesh).add(bones[i]);
  });
  const scene = new THREE.Group();
  scene.add(mesh); scene.scale.setScalar(MMD_SCALE);
  scene.updateMatrixWorld(true);
  mesh.bind(new THREE.Skeleton(bones));

  const byBone = new Map(m.bones.map((b, i) => [b.name, bones[i]]));
  // morph diterapkan di CPU hanya pada vertex yang tersentuh (hemat memori dibanding morph target GPU)
  const attr = geo.attributes.position, base = m.pos.slice();
  const morphId = new Map(m.morphs.map((x, i) => [x.name, i]));
  let applied = new Map();
  // Kedip + morph mata lain (senyum ^^, wink, tenang ...) menggeser kelopak dua kali sehingga garis mata tenggelam di balik kulit.
  // Jadi kedip hanya mengerjakan SISA gerak yang belum dilakukan morph mata lain, dihitung per vertex dari data model itu sendiri:
  // proyeksi gerak morph lain pada gerak kedip. Tanpa daftar nama selain nama kedip standar MMD.
  const blink = ['まばたき', '瞬き'].map(n => morphId.get(n)).find(i => i !== undefined && m.morphs[i]?.vi);
  let overlap = null;                                              // morph index -> { k: Uint32Array, p: Float32Array }
  const buildOverlap = () => {
    overlap = new Map();
    const b = m.morphs[blink], at = new Int32Array(m.pos.length / 3).fill(-1);
    b.vi.forEach((v, k) => { at[v] = k; });
    m.morphs.forEach((mo, i) => {
      if (i === blink || mo.panel !== 2 || !mo.vi) return;
      const ks = [], ps = [], js = [];
      mo.vi.forEach((v, j) => {
        const k = at[v]; if (k < 0) return;
        const bx = b.d[3 * k], by = b.d[3 * k + 1], bz = b.d[3 * k + 2], den = bx * bx + by * by + bz * bz;
        if (den < 1e-10) return;
        const p = (mo.d[3 * j] * bx + mo.d[3 * j + 1] * by + mo.d[3 * j + 2] * bz) / den;
        if (p > 0.05) { ks.push(k); ps.push(Math.min(1, p)); js.push(j); }
      });
      if (ks.length) overlap.set(i, { k: Uint32Array.from(ks), p: Float32Array.from(ps), j: Uint32Array.from(js) });
    });
  };
  const setMorphs = weights => {                                   // { nama: 0..1 }
    const w = new Map();
    const add = (i, v, depth) => {
      const mo = m.morphs[i]; if (!mo || v < 0.001 || depth > 3) return;
      if (mo.group) mo.group.forEach(([j, r]) => add(j, v * r, depth + 1));
      else if (mo.vi) w.set(i, (w.get(i) ?? 0) + v);
    };
    for (const [n, v] of Object.entries(weights)) if (morphId.has(n)) add(morphId.get(n), v, 0);
    if (w.size === applied.size && [...w].every(([i, v]) => Math.abs((applied.get(i) ?? -9) - v) < 0.004)) return;
    const a = attr.array;
    for (const i of applied.keys()) for (const v of m.morphs[i].vi) a.set(base.subarray(3 * v, 3 * v + 3), 3 * v);
    let rest = null, sc = null;                                    // sisa kedip per vertex; sc = pengecil total gerak kelopak (null = tidak perlu)
    if (blink !== undefined && [...w.keys()].filter(i => i === blink || m.morphs[i].panel === 2).length > 1) {
      if (!overlap) buildOverlap();
      const nb = m.morphs[blink].vi.length, sum = new Float32Array(nb);
      for (const [i, val] of w) { const o = overlap.get(i); if (o) for (let j = 0; j < o.k.length; j++) sum[o.k[j]] += val * o.p[j]; }
      rest = new Float32Array(nb).fill(w.get(blink) ?? 0);
      for (let k = 0; k < nb; k++) rest[k] = Math.max(0, rest[k] - sum[k]);
      // morph mata yang ditumpuk (senyum + wink + kedip) bisa menutup kelopak lebih dari 100%, lalu kelopak tembus kulit:
      // total gerak ke arah menutup per vertex dibatasi 1 dengan mengecilkan semua morph itu secara proporsional
      for (let k = 0; k < nb; k++) { const t = rest[k] + sum[k]; if (t > 1) { sc ??= new Float32Array(nb).fill(1); sc[k] = 1 / t; rest[k] *= sc[k]; } }
    }
    for (const [i, val] of w) {
      const { vi, d } = m.morphs[i], r = i === blink ? rest : null;
      for (let k = 0; k < vi.length; k++) {
        const x = r ? r[k] : val;
        if (x > 0) for (let c = 0; c < 3; c++) a[3 * vi[k] + c] += d[3 * k + c] * x;
      }
      const o = sc && i !== blink ? overlap.get(i) : null;         // koreksi vertex kelopak yang kelebihan menutup
      if (o) for (let e = 0; e < o.k.length; e++) {
        const f = (1 - sc[o.k[e]]) * val; if (f <= 0) continue;
        const j = o.j[e]; for (let c = 0; c < 3; c++) a[3 * vi[j] + c] -= d[3 * j + c] * f;
      }
    }
    applied = w; attr.needsUpdate = true;
  };
  // pakaian/aksesori: morph material bawaan model (mis. lepas jaket) + sembunyikan material satu per satu
  const outfits = m.morphs.filter(x => x.mat?.some(e => e.op ? e.diffuse[3] > 0 : e.diffuse[3] === 0));
  const glasses = findGlasses(m), full = glasses.length ? m.index.slice() : null;
  const setOutfit = (on = [], hidden = [], noGlasses = false) => {
    if (full) {
      const x = geo.index.array;
      x.set(full);
      if (noGlasses) for (const i of glasses) x.fill(0, i, i + 3);
      geo.index.needsUpdate = true;
    }
    const alpha = m.materials.map(x => x.alpha);
    for (const mo of outfits) {
      if (!on.includes(mo.name)) continue;
      for (const e of mo.mat) for (const i of e.mat < 0 ? alpha.keys() : [e.mat]) alpha[i] = e.op ? alpha[i] + e.diffuse[3] : alpha[i] * e.diffuse[3];
    }
    mats.forEach((x, i) => { x.opacity = Math.min(1, Math.max(0, alpha[i])); x.visible = x.opacity > 0 && !hidden.includes(i); });
  };
  const api = {
    setOutfit, hasGlasses: !!full, outfits: outfits.map(x => x.name), materials: m.materials.map(x => x.name),
    setMorphs, morphNames: m.morphs.map(x => x.name),
    file: entry.name, parts: pmxFiles.map(f => f.name),
    scene, mesh, bones, info: m.bones, rest: bones.map(b => b.position.clone()), missing,
    bone: n => byBone.get(n),
    height: n => byBone.get(n)?.getWorldPosition(new THREE.Vector3()).y,
    dispose() { geo.dispose(); mats.forEach(x => x.dispose()); cache.forEach(t => t?.dispose()); mesh.skeleton.dispose(); }
  };
  api.physics = new PmxPhysics(api, m.bodies, m.joints);          // rambut + pakaian dari data fisika model sendiri
  return api;
}

// ---------- gerakan (.vmd / .bvmd) langsung ke tulang PMX: posisi + rotasi, 付与 (append), lalu IK (CCD) ----------
const QI = new THREE.Quaternion(), qt = new THREE.Quaternion(), qk = new THREE.Quaternion(), eu = new THREE.Euler();
const vt = new THREE.Vector3(), ve = new THREE.Vector3(), vg = new THREE.Vector3(), vl = new THREE.Vector3(), ax = new THREE.Vector3();

export class PmxAnimator {
  constructor(model, motion, sampler) {
    this.m = model; this.motion = motion; this.s = sampler;
    this.order = model.info.map((b, i) => i).sort((a, b) => model.info[a].layer - model.info[b].layer || a - b);
    this.anim = model.bones.map(() => new THREE.Quaternion());      // rotasi sebelum IK (sumber 付与)
    this.duration = motion.last / 30;
  }

  apply(time) {
    const { m, motion, s } = this, frame = Math.min(time * 30, motion.last);
    m.bones.forEach((bone, i) => {
      const t = motion.bones.get(m.info[i].name);
      s.sampleRot(t, frame, bone.quaternion); bone.quaternion.x *= -1; bone.quaternion.y *= -1;
      s.samplePos(t, frame, vt); vt.z = -vt.z;
      bone.position.copy(m.rest[i]).add(vt);
    });
    for (const i of this.order) {
      const b = m.info[i], bone = m.bones[i], a = b.append;
      if (a && a.from >= 0 && a.from !== i) {
        if (a.rot) {
          qt.copy(this.anim[a.from]);
          if (a.ratio < 0) qt.invert();
          qk.copy(QI).slerp(qt, Math.min(1, Math.abs(a.ratio)));
          bone.quaternion.multiply(qk);
        }
        if (a.move) bone.position.addScaledVector(vt.copy(m.bones[a.from].position).sub(m.rest[a.from]), a.ratio);
      }
      this.anim[i].copy(bone.quaternion);
      if (b.ik && s.ikOn(motion, b.name, frame) && motion.bones.has(b.name)) this._ik(i, b.ik);
    }
  }

  _ik(goalIndex, ik) {
    const { m } = this, goal = m.bones[goalIndex], eff = m.bones[ik.target];
    const links = ik.links.map(l => ({ ...l, o: m.bones[l.bone] }));
    for (const l of links) if (l.min) l.o.quaternion.setFromEuler(eu.set((l.min[0] + l.max[0]) / 2 * 0.1, 0, 0));   // tekuk awal: CCD tidak terkunci lurus
    goal.updateWorldMatrix(true, false); goal.getWorldPosition(vg);
    const max = Math.min(ik.loop, 40);
    for (let n = 0; n < max; n++) {
      for (const l of links) {
        l.o.updateWorldMatrix(true, false);
        eff.updateWorldMatrix(true, false);
        l.o.getWorldPosition(vl); eff.getWorldPosition(ve);
        l.o.getWorldQuaternion(qt).invert();
        ve.sub(vl).applyQuaternion(qt).normalize();
        vt.copy(vg).sub(vl).applyQuaternion(qt).normalize();
        const angle = Math.min(Math.acos(Math.min(1, Math.max(-1, ve.dot(vt)))), ik.angle * (links.indexOf(l) + 1));
        if (angle < 1e-4) continue;
        ax.crossVectors(ve, vt);
        if (ax.lengthSq() < 1e-10) continue;
        l.o.quaternion.multiply(qk.setFromAxisAngle(ax.normalize(), angle));
        if (l.min) {                                                // lutut: hanya berputar di sumbu X, dalam batas
          const q = l.o.quaternion;
          let x = 2 * Math.atan2(q.x, q.w);
          if (x > Math.PI) x -= 2 * Math.PI; else if (x < -Math.PI) x += 2 * Math.PI;
          const sign = x < 0 ? -1 : 1, total = 2 * Math.acos(Math.min(1, Math.abs(q.w)));
          x = Math.min(l.max[0], Math.max(l.min[0], sign * total));
          q.setFromEuler(eu.set(x, 0, 0));
        }
      }
      eff.updateWorldMatrix(true, false);
      if (eff.getWorldPosition(ve).distanceToSquared(vg) < 1e-6) break;
    }
  }

  // bobot morph (mulut/ekspresi) yang tersimpan di berkas dance
  morphs(time) {
    const out = {}, frame = time * 30;
    for (const [n, t] of this.motion.morphs) {
      const f = t.f, last = f.length - 1; if (last < 0) continue;
      let lo = 0, hi = last;
      while (lo < hi) { const md = (lo + hi + 1) >> 1; if (f[md] <= frame) lo = md; else hi = md - 1; }
      const v = lo === last || frame <= f[lo] ? t.w[lo] : t.w[lo] + (t.w[lo + 1] - t.w[lo]) * (frame - f[lo]) / (f[lo + 1] - f[lo]);
      if (v > 0.001) out[n] = v;
    }
    return out;
  }

  reset() { this.m.bones.forEach((b, i) => { b.quaternion.identity(); b.position.copy(this.m.rest[i]); }); }
}
