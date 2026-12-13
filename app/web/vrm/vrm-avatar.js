// vrm-avatar.js — modul VRM mandiri (siap dipindah ke TalkCraft/app/web/)
import * as THREE from 'three';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';
import { OrbitControls } from 'three/addons/controls/OrbitControls.js';
import { VRMLoaderPlugin, VRMUtils } from '@pixiv/three-vrm';
import { VRMAnimationLoaderPlugin, createVRMAnimationClip } from '@pixiv/three-vrm-animation';
import { analyzeUrl } from './lipsync.js';
import { parseMotion, buildClip, sampleRot, samplePos, ikOn } from './mmd-motion.js';
import { loadPmxZip, PmxAnimator } from './pmx-avatar.js';
import { PmxProp } from './pmx-props.js';

export const EMOTIONS = ['neutral', 'happy', 'angry', 'sad', 'relaxed', 'surprised'];
const ALIAS = {
  joy: 'happy', fun: 'happy', senang: 'happy',
  sorrow: 'sad', sedih: 'sad',
  mad: 'angry', marah: 'angry',
  shock: 'surprised', kaget: 'surprised',
  calm: 'relaxed', tenang: 'relaxed'
};
const VISEMES = ['aa', 'ih', 'ou', 'ee', 'oh'];
const VOWEL = { a: 'aa', i: 'ih', u: 'ou', e: 'ee', o: 'oh' };

// Tag HANYA dengan kurung ganda supaya aman dari teks LLM biasa ([1], [catatan], markdown, *aksi*):
//   [[sad]]  -> emosi (nama harus ada di EMOTIONS/ALIAS; tag tak dikenal dibuang dari teks & diabaikan)
//   {{pose}} -> pose (opsional; pose yang tak ada jatuh ke idle)
// Kurung tunggal [..] / {..} dibiarkan apa adanya sebagai teks.
const EMO_TAG = /\[\[\s*([\w-]+)\s*\]\]/g;
const POSE_TAG = /\{\{\s*([\w-]+)\s*\}\}/g;
export function parseTurn(line) {
  let emotion = null, pose = null;
  let text = line
    .replace(POSE_TAG, (_, a) => { pose ??= a.toLowerCase(); return ''; })
    .replace(EMO_TAG, (_, a) => {
      const e = a.toLowerCase(), k = ALIAS[e] || e;
      if (EMOTIONS.includes(k)) emotion ??= k;
      return '';
    })
    .replace(/["“”]/g, '').replace(/\s+/g, ' ').trim();
  return { text, emotion: emotion || 'neutral', pose };
}
export const parseLines = t => t.split('\n').map(parseTurn).filter(x => x.text || x.pose);
export const parseTagged = parseLines;

const MORPH_GAIN = { 'はぅ': 3 };   // nama morph -> pengali bobot dari berkas gerakan (khusus model PMX)

export class VRMAvatar {
  constructor(canvas) {
    this.r = new THREE.WebGLRenderer({ canvas, antialias: true, alpha: true });
    this.r.setPixelRatio(Math.min(devicePixelRatio, 2));
    this.scene = new THREE.Scene();
    this.cam = new THREE.PerspectiveCamera(30, 1, 0.1, 20);
    this.cam.position.set(0, 1.05, 3.4);
    this.ctl = new OrbitControls(this.cam, canvas);
    this.ctl.target.set(0, 0.9, 0);

    const l = new THREE.DirectionalLight(0xffffff, Math.PI);
    l.position.set(1, 2, 1.5);
    this.scene.add(l, new THREE.AmbientLight(0xffffff, 0.65));

    this.clock = new THREE.Clock();
    this.vrm = null;
    this.baseHipsY = 0;
    this.emotion = 'neutral';
    this.emoW = {};
    this.mouth = {};
    this.blinkT = 2;

    this.poses = {
      idle: {
        bones: {
          leftUpperArm: [6, 0, 72], rightUpperArm: [6, 0, -72],
          leftLowerArm: [0, -14, 0], rightLowerArm: [0, 14, 0],
          leftHand: [0, 0, 6], rightHand: [0, 0, -6]
        }
      }
    };
    this.emoPose = {
      neutral: 'idle'
    };

    this.gaze = new THREE.Object3D();
    this.scene.add(this.gaze);
    this.gazeOff = new THREE.Vector3();
    this.gazeNext = 0;
    this.level = 0;

    this.speakFn = t => this.speakBrowser(t);
    this.buf = '';
    this.queue = Promise.resolve();
    this.poseName = 'idle';
    this.target = {};
    this.cur = {};
    this.idleOn = true;
    this.autoIdle = true;   // ganti-ganti idle/idle2/idle3 otomatis
    this.idleT = 8;
    this.poseTime = 0;

    this.analyser = null;
    this.simVowels = null;
    this.speaking = false;

    this.camGoal = null;      // {pos, target}: kamera meluncur halus ke sini (frame())
    this.framing = 'half';
    this._resize();
    addEventListener('resize', () => this._resize());
    if (typeof ResizeObserver !== 'undefined') new ResizeObserver(() => this._resize()).observe(canvas);  // panel bisa diseret
    this.resume();
  }

  pause() { this.r.setAnimationLoop(null); this.music?.pause(); }   // panel disembunyikan: hentikan render (hemat CPU/GPU) + musik
  resume() {
    this.clock.getDelta(); this.r.setAnimationLoop(() => this._tick());
    if (this.music?.paused && !this.music.ended) this.music.play().catch(() => {});
  }

  _resize() {
    const c = this.r.domElement, w = c.clientWidth, h = c.clientHeight;
    if (!w || !h) return;     // tab/panel tersembunyi: jangan hitung aspect 0
    this.r.setSize(w, h, false);
    this.cam.aspect = w / h;
    this.cam.updateProjectionMatrix();
  }

  // fisika rambut + pakaian model PMX (dari data rigid body model itu sendiri); model VRM memakai spring bone bawaannya
  setPhysics(on) {
    this.physicsOn = !!on;
    if (this.pmx) { this.pmx.physics.enabled = this.physicsOn; this.pmx.physics.reset(); }
  }
  setPhysicsTune(swing = 1, damp = 1) {                 // dipakai juga untuk model berikutnya yang dimuat
    this.physTune = [swing, damp];
    this.pmx?.physics.tune(swing, damp);
  }

  // isi zip PMX. cfg = { main: tampilkan karakter, extra: { berkas: mode tempel }, outfit: [morph], hide: [material] }
  async setParts(cfg) {
    const pmx = this.pmx; if (!pmx) return;
    this.parts = cfg;
    pmx.setOutfit(cfg.outfit, cfg.hide, cfg.noGlasses);
    if (cfg.main === false) pmx.mesh.layers.disable(0); else pmx.mesh.layers.enable(0);   // hanya mesh: tulang tetap bergerak
    const props = this.props ??= new Map();
    for (const [file, prop] of props) if (!(file in cfg.extra)) { this.scene.remove(prop.model.scene); prop.model.dispose(); props.delete(file); }
    for (const [file, mode] of Object.entries(cfg.extra)) {
      if (props.has(file)) { props.get(file).setMode(mode); continue; }
      const model = await loadPmxZip(this.pmxUrl, file);
      // selama memuat: model diganti, centang dilepas, atau sudah dimuat panggilan lain
      if (pmx !== this.pmx || !(file in this.parts.extra) || props.has(file)) { model.dispose(); continue; }
      props.set(file, new PmxProp(model, pmx, this.parts.extra[file]));
      this.scene.add(model.scene);
    }
  }

  _dropModel() {
    this.stopAnim();
    for (const p of this.props?.values() ?? []) { this.scene.remove(p.model.scene); p.model.dispose(); }
    this.props?.clear(); this.parts = null;
    if (this.vrm) { this.scene.remove(this.vrm.scene); VRMUtils.deepDispose(this.vrm.scene); this.vrm = null; }
    if (this.pmx) { this.scene.remove(this.pmx.scene); this.pmx.dispose(); this.pmx = null; }
  }

  async load(url) {
    if (/\.zip$/i.test(url)) {          // model MMD: .pmx + tekstur dalam satu zip
      const pmx = await loadPmxZip(url);
      this._dropModel();
      this.scene.add(pmx.scene); this.pmx = pmx; this.pmxUrl = url;
      pmx.physics.enabled = this.physicsOn !== false;
      if (this.physTune) pmx.physics.tune(...this.physTune);
      this._idlePmx(10);                       // langsung pose diam, jangan terlihat A-pose
      this.headY = (pmx.height('頭') ?? 1.3) + 0.08; this.hipsY = pmx.height('下半身') ?? this.headY * 0.55;
      this.frame(this.framing, true);
      if (pmx.missing.length) console.warn('tekstur tidak ada di zip:', pmx.missing.join(', '));
      return [];
    }
    const loader = new GLTFLoader();
    loader.register(p => new VRMLoaderPlugin(p));
    const gltf = await loader.loadAsync(url);
    this._dropModel();
    VRMUtils.removeUnnecessaryVertices(gltf.scene);
    VRMUtils.combineSkeletons?.(gltf.scene);
    const vrm = gltf.userData.vrm;
    VRMUtils.rotateVRM0(vrm);
    vrm.scene.traverse(o => { o.frustumCulled = false; });   // dance berpindah jauh: jangan sampai mesh terpangkas
    this.scene.add(vrm.scene);
    this.vrm = vrm;
    this._xn = null;
    this.mixer = null;
    this.restHips = vrm.humanoid.getNormalizedBoneNode('hips')?.position.clone();
    const hipsNode = vrm.humanoid.getNormalizedBoneNode('hips');
    this.baseHipsY = hipsNode ? hipsNode.position.y : 0;
    this.setPose(this.poseName, true);
    this._measure();
    this.frame(this.framing, true);
    if (vrm.lookAt) vrm.lookAt.target = this.gaze;
    return Object.keys(vrm.expressionManager?.expressionMap ?? {});
  }

  setPosesData(data) {
    const copy = JSON.parse(JSON.stringify(data));
    if (copy._emotionPose) {
      Object.assign(this.emoPose, copy._emotionPose);
      delete copy._emotionPose;
    }
    Object.assign(this.poses, copy);
    this.setPose(this.poseName);
  }

  async loadPoses(url) {
    const res = await fetch(url);
    const data = await res.json();
    this.setPosesData(data);
  }

  setPose(name, snap = false) {
    if (!this.poses[name]) name = 'idle';
    this.poseName = name;
    this.poseTime = 0;
    this.idleT = 7 + Math.random() * 6;
    const src = this.poses[name]?.bones ?? {};
    this.target = Object.fromEntries(Object.entries(src).map(([k, v]) => [k, [...v]]));
    if (snap && this.vrm) this._applyPose(10);
  }

  setBone(bone, vec) {
    this.target[bone] = [...vec];
  }

  savePose(name) {
    this.poses[name] = {
      bones: Object.fromEntries(Object.entries(this.target).map(([k, v]) => [k, [...v]]))
    };
    this.poseName = name;
  }

  // Mulut mengikuti elemen <audio> yang diputar halaman; posisi dibaca dari currentTime agar tetap sinkron.
  lipsync(el, url) {
    const lip = this.lip = { el, frames: null };
    analyzeUrl(url).then(f => { lip.frames = f; }).catch(e => console.warn('lipsync:', e));
  }

  stopLipsync(el) { if (this.lip?.el === el) this.lip = null; }

  // Putar gerakan .vrma atau MMD (.bvmd / .vmd). Selesai / stop: pose terakhir dipertahankan lalu meluncur halus kembali ke idle.
  async playAnim(url, loop = false, onEnd, musicUrl) {
    const vrm = this.vrm, pmx = this.pmx; if (!vrm && !pmx) return;
    const mmd = /\.(bvmd|vmd)$/i.test(url);
    if (pmx && !mmd) throw new Error('model PMX hanya bisa memakai gerakan .vmd / .bvmd');
    const ticket = this.animTicket = (this.animTicket || 0) + 1;
    let anim;
    if (mmd) {
      const res = await fetch(url);
      if (!res.ok) throw new Error('HTTP ' + res.status);
      anim = parseMotion(await res.arrayBuffer());
    } else {
      const loader = new GLTFLoader();
      loader.register(p => new VRMAnimationLoaderPlugin(p));
      anim = (await loader.loadAsync(url)).userData.vrmAnimations?.[0];
    }
    if (ticket !== this.animTicket || vrm !== this.vrm || pmx !== this.pmx) return;   // sudah diganti saat memuat
    if (!anim) throw new Error('bukan file VRMA');
    // musik opsional: tunggu siap dulu supaya gerakan dan lagu mulai bersamaan. Gagal dimuat = dance tanpa suara.
    let music = null;
    if (musicUrl) {
      music = new Audio(); music.preload = 'auto';
      await new Promise(res => { music.oncanplaythrough = res; music.onerror = () => { music = null; res(); }; setTimeout(res, 8000); music.src = musicUrl; music.load(); });
      if (ticket !== this.animTicket || vrm !== this.vrm || pmx !== this.pmx) return;
    }
    const back = this.animBack ?? this.framing;
    this.stopAnim(false);
    this.animBack = back; this.onAnimEnd = onEnd;
    if (pmx) {                                 // PMX: gerakan diterapkan langsung per frame (lihat _tickPmx)
      this.pa = { a: new PmxAnimator(pmx, anim, { sampleRot, samplePos, ikOn }), t: 0, loop };
      this.music = music; this.follow = { x: 0, z: 0 };
      this.frame('full');
      music?.play().catch(e => console.warn('musik:', e));
      return;
    }
    this.mixer = new THREE.AnimationMixer(vrm.scene);
    const clip = mmd ? buildClip(anim, vrm, { restHips: this.restHips }) : createVRMAnimationClip(anim, vrm);
    const act = this.mixer.clipAction(clip);
    this.follow = mmd ? { x: 0, z: 0 } : null;   // dance MMD berpindah tempat: kamera ikut
    act.setLoop(loop ? THREE.LoopRepeat : THREE.LoopOnce); act.clampWhenFinished = true;
    this.mixer.addEventListener('finished', () => this.stopAnim());
    this.mixer.addEventListener('loop', () => { if (this.music) { this.music.currentTime = 0; this.music.play().catch(() => {}); } });
    this.music = music; this.act = act;
    music?.play().catch(e => console.warn('musik:', e));
    act.fadeIn(0.3).play();
    this.frame('full');
  }

  stopAnim(final = true) {
    if (final) this.animTicket = (this.animTicket || 0) + 1;
    if (this.pa) {
      this.pa = null;                          // pose terakhir meluncur halus ke idle (_idlePmx)
      this.music?.pause(); this.music = null;
      this._followTo(0, 0); this.follow = null;
      if (final) { this.frame(this.animBack ?? 'half'); this.animBack = null; this.onAnimEnd?.(); }
      return;
    }
    if (!this.mixer) return;
    const h = this.vrm.humanoid, keep = [];
    for (const name of Object.keys(h.humanBones)) {
      const n = h.getNormalizedBoneNode(name);
      if (n) { keep.push([n, n.quaternion.clone(), n.position.clone()]); this.cur[name] = 1; }
    }
    this.music?.pause(); this.music = this.act = null;
    this.mixer.stopAllAction(); this.mixer = null;
    this._followTo(0, 0); this.follow = null;
    for (const [n, q, p] of keep) { n.quaternion.copy(q); n.position.copy(p); }
    if (final) { this.frame(this.animBack ?? 'half'); this.animBack = null; this.onAnimEnd?.(); }
  }

  // geser kamera (dan sasaran orbit) mengikuti pinggul; putaran/zoom pengguna tetap berlaku
  _followTo(x, z) {
    const f = this.follow; if (!f) return;
    const dx = x - f.x, dz = z - f.z; f.x = x; f.z = z;
    for (const v of [this.cam.position, this.ctl.target, this.camGoal?.pos, this.camGoal?.target]) if (v) { v.x += dx; v.z += dz; }
  }

  setEmotion(e) {
    const key = e.toLowerCase();
    this.emotion = EMOTIONS.includes(key) ? key : (ALIAS[key] || 'neutral');
  }

  async speakAudio(src) {
    this.ac ??= new AudioContext();
    await this.ac.resume();
    const buf = src instanceof ArrayBuffer ? src
      : src instanceof Blob ? await src.arrayBuffer()
      : await (await fetch(src)).arrayBuffer();
    const audio = await this.ac.decodeAudioData(buf);
    const node = this.ac.createBufferSource();
    node.buffer = audio;
    this.analyser = this.ac.createAnalyser();
    this.analyser.fftSize = 1024;
    node.connect(this.analyser);
    this.analyser.connect(this.ac.destination);
    this.speaking = true;
    node.start();
    await new Promise(r => (node.onended = r));
    this.speaking = false;
    this.analyser = null;
  }

  speakBrowser(text, lang = 'id-ID') {
    return new Promise(res => {
      const u = new SpeechSynthesisUtterance(text);
      u.lang = lang;
      const v = [...text.toLowerCase()].filter(c => VOWEL[c]).map(c => VOWEL[c]);
      u.onstart = () => { this.speaking = true; this.simVowels = v; this.simT = 0; this.simI = 0; };
      u.onend = u.onerror = () => { this.speaking = false; this.simVowels = null; res(); };
      speechSynthesis.cancel();
      speechSynthesis.speak(u);
    });
  }

  feed(chunk) {
    this.buf += chunk;
    let i;
    while ((i = this.buf.indexOf('\n')) >= 0) {
      const l = this.buf.slice(0, i);
      this.buf = this.buf.slice(i + 1);
      this._enqueue(l);
    }
  }

  flush() {
    if (this.buf.trim()) this._enqueue(this.buf);
    this.buf = '';
    this.queue = this.queue
      .then(() => new Promise(r => setTimeout(r, 1200)))
      .then(() => {
        if (!this.buf) {
          this.setEmotion('neutral');
          this.setPose('idle');
        }
      });
    return this.queue;
  }

  say(text) {
    this.feed(text + '\n');
    return this.flush();
  }

  _enqueue(line) {
    const t = parseTurn(line);
    if (t.text || t.pose) {
      this.queue = this.queue.then(() => this._play(t)).catch(console.error);
    }
  }

  async _play(t) {
    this.setEmotion(t.emotion);
    const p = t.pose && this.poses[t.pose] ? t.pose : this.emoPose[t.emotion];
    if (p) this.setPose(p);
    if (t.text) await this.speakFn(t.text);
  }

  // Ukur tinggi kepala/pinggang model supaya framing 'half'/'full' pas di model berukuran apa pun.
  _measure() {
    const h = this.vrm.humanoid, v = new THREE.Vector3();
    const y = n => { const b = h.getNormalizedBoneNode(n); return b ? b.getWorldPosition(v).y : null; };
    this.headY = y('head') ?? 1.45;
    this.hipsY = y('hips') ?? this.headY * 0.55;
  }

  // mode 'half' = dari pinggang ke atas (gaya VTuber live), 'full' = seluruh badan. snap=true: langsung, tanpa meluncur.
  frame(mode = this.framing, snap = false) {
    this.framing = mode;
    const head = this.headY ?? 1.45, hips = this.hipsY ?? 0.8;
    const top = head + (mode === 'full' ? 0.22 : 0.2);
    const bottom = mode === 'full' ? -0.05 : hips - 0.02;
    const H = top - bottom, aspect = this.cam.aspect || 1;
    const half = Math.tan(THREE.MathUtils.degToRad(this.cam.fov / 2));
    const need = Math.max(H, (mode === 'full' ? 0.9 : 0.72) / aspect);   // di panel sempit, lebar badan jadi penentu
    const dist = need / (2 * half) * 1.04;
    const cy = (top + bottom) / 2;
    this.camGoal = { pos: new THREE.Vector3(0, cy + 0.05, dist), target: new THREE.Vector3(0, cy, 0) };
    if (snap) this._applyCamGoal(1);
  }

  _applyCamGoal(k) {
    const g = this.camGoal; if (!g) return;
    this.cam.position.lerp(g.pos, k); this.ctl.target.lerp(g.target, k);
    if (k >= 1 || (this.cam.position.distanceTo(g.pos) < 1e-3 && this.ctl.target.distanceTo(g.target) < 1e-3)) this.camGoal = null;
  }

  resetCam() { this.frame(this.framing); }

  mirrorLR() {
    const o = {};
    for (const [b, d] of Object.entries(this.target)) {
      o[b] = [...d];
      if (b.startsWith('left')) o['right' + b.slice(4)] = [d[0], -d[1], -d[2]];
    }
    this.target = o;
  }

  // Konvensi Three.js VRM (setelah rotateVRM0, karakter menghadap +Z):
  // - upperLeg: +X = angkat paha ke DEPAN, -X = tarik paha ke BELAKANG
  // - lowerLeg: -X = tekuk lutut ke BELAKANG (anatomis), +X = lurus/hiperekstensi
  // - foot: +X = ujung kaki menunduk (plantar), -X = ujung kaki naik (dorsi)
  // - spine/chest/head: +X = membungkuk/menunduk ke DEPAN, -X = mendongak ke BELAKANG
  _proceduralMotion(t, pt) {
    const m = {};
    let hipDy = 0;
    const add = (bone, x, y, z) => {
      m[bone] ??= [0, 0, 0];
      m[bone][0] += x; m[bone][1] += y; m[bone][2] += z;
    };

    switch (this.poseName) {
      // (gerak prosedural pose lain dipangkas; hanya idle)
    }
    return { m, hipDy };
  }

  _idleCycle(dt) {
    const SET = ['idle', 'idle2', 'idle3'];
    if (!this.autoIdle || !SET.includes(this.poseName)) return;
    if ((this.level ?? 0) > 0.05) return;           // jangan ganti saat sedang bicara
    this.idleT -= dt;
    if (this.idleT > 0) return;
    const rest = SET.filter(n => n !== this.poseName && this.poses[n]);
    if (rest.length) this.setPose(rest[Math.floor(Math.random() * rest.length)]);
    else this.idleT = 8;
  }

  _applyPose(dt) {
    this.poseTime += dt;
    const k = 1 - Math.exp(-dt * 8);
    const t = performance.now() / 1000;
    const h = this.vrm.humanoid;
    const eu = new THREE.Euler();
    const q = new THREE.Quaternion();

    const L = this.level ?? 0;
    const w = (f, p = 0) => Math.sin(t * f + p);
    const br = w(1.5);
    const sway = w(0.45) * 1.5 + w(0.23, 1) * 1.0;

    const idle = !this.idleOn ? {} : {
      hips: [0, sway * 0.5, sway * 0.8],
      spine: [br * 1.0 + L * 1.2, -sway * 0.4, -sway * 0.6],
      chest: [br * 1.4, w(0.31) * 1.0, -sway * 0.4],
      upperChest: [br * 0.8, 0, 0],
      neck: [w(0.8, 0.5) * 1.2, w(0.37) * 2.5, w(0.5) * 1.0],
      head: [w(0.7) * 1.5 + Math.sin(t * 5) * L * 4, w(0.37, 0.6) * 3, w(0.5, 1) * 1.2 + sway * 0.3],
      leftShoulder: [0, 0, br * 1.0],
      rightShoulder: [0, 0, -br * 1.0],
      leftUpperArm: [w(0.9) * 1.2, 0, sway * 0.6 + br * 0.4],
      rightUpperArm: [w(0.9, 1) * 1.2, 0, sway * 0.6 - br * 0.4],
      leftLowerArm: [0, 0, w(0.7, 2) * 1.2],
      rightLowerArm: [0, 0, w(0.7, 3) * -1.2]
    };

    const { m: proc, hipDy } = this._proceduralMotion(t, this.poseTime);

    const hipsNode = h.getNormalizedBoneNode('hips');
    if (hipsNode && this.restHips) hipsNode.position.lerp(this.restHips, k);

    if (this.vrm.lookAt && this.gaze) {
      if (t > this.gazeNext) {
        this.gazeNext = t + 0.6 + Math.random() * 2.5;
        this.gazeOff.set((Math.random() - 0.5) * 0.35, (Math.random() - 0.5) * 0.2, 0);
      }
      this.gaze.position.copy(this.cam.position).add(this.gazeOff);
    }

    const names = new Set([
      ...Object.keys(this.target ?? {}),
      ...Object.keys(idle),
      ...Object.keys(proc),
      ...Object.keys(this.cur)
    ]);

    for (const b of names) {
      const node = h.getNormalizedBoneNode(b);
      if (!node) continue;
      const d = this.target?.[b] ?? [0, 0, 0];
      const o = idle[b] ?? [0, 0, 0];
      const p = proc[b] ?? [0, 0, 0];
      const r = Math.PI / 180;
      eu.set((d[0] + o[0] + p[0]) * r, (d[1] + o[1] + p[1]) * r, (d[2] + o[2] + p[2]) * r);
      q.setFromEuler(eu);
      node.quaternion.slerp(q, k);
      this.cur[b] = 1;
    }
  }

  _mouthTargets(dt) {
    const t = Object.fromEntries(VISEMES.map(k => [k, 0]));
    const lip = this.lip;
    if (lip) {
      if (lip.frames && !lip.el.paused && !lip.el.ended) {
        const i = Math.floor((lip.el.currentTime + 0.04) * 100) * 5;   // +40 ms: mengimbangi penghalusan
        VISEMES.forEach((k, v) => { t[k] = lip.frames[i + v] || 0; });
      }
    } else if (this.analyser) {
      const d = new Uint8Array(this.analyser.frequencyBinCount);
      this.analyser.getByteFrequencyData(d);
      const band = (a, b) => d.slice(a, b).reduce((s, x) => s + x, 0) / ((b - a) * 255);
      const lo = band(2, 12), mid = band(12, 30), hi = band(30, 80);
      const vol = Math.min(1, (lo + mid + hi) * 2.2);
      t.aa = vol * 0.9;
      t.oh = Math.min(1, lo * 2) * 0.5;
      t.ou = Math.min(1, lo * 1.5) * 0.3;
      t.ih = Math.min(1, hi * 4) * 0.5;
      t.ee = Math.min(1, hi * 3) * 0.3;
    } else if (this.simVowels?.length) {
      this.simT += dt;
      if (this.simT > 0.13) {
        this.simT = 0;
        this.simI = (this.simI + 1) % this.simVowels.length;
      }
      t[this.simVowels[this.simI]] = 0.55 + 0.3 * Math.abs(Math.sin(this.simT * 25));
    }
    return t;
  }

  _tickPmx(dt) {
    const p = this.pa, mu = this.music, dur = p.a.duration;
    const synced = mu && !mu.paused && !mu.ended && mu.currentTime < dur;   // ada musik: jam audio jadi acuan
    p.t = synced ? mu.currentTime : p.t + dt;
    if (p.t >= dur) {
      if (!p.loop) return this.stopAnim();
      p.t = 0; if (mu) { mu.currentTime = 0; mu.play().catch(() => {}); }
    }
    p.a.apply(p.t);
    const c = this.pmx.bone('下半身');
    if (c) { const v = c.getWorldPosition(this._hp ??= new THREE.Vector3()); this._followTo(v.x, v.z); }
  }

  // pose diam model PMX: model MMD tersimpan berpose-A, jadi lengan diturunkan (sudut dihitung dari model itu sendiri)
  _idlePmx(dt) {
    const p = this.pmx, k = 1 - Math.exp(-dt * 8), t = performance.now() / 1000, D = Math.PI / 180;
    const w = (f, o = 0) => (this.idleOn ? Math.sin(t * f + o) : 0);
    const br = w(1.5), sway = w(0.45) + w(0.23, 1) * 0.6, L = this.level ?? 0;
    const pose = {
      '上半身': [br * 0.8 + L, -sway * 0.6, -sway * 0.7], '上半身2': [br * 1.2, w(0.31), 0],
      '首': [w(0.8, 0.5), w(0.37) * 2.5, w(0.5)], '頭': [w(0.7) * 1.5 + w(5) * L * 4, w(0.37, 0.6) * 3, w(0.5, 1) + sway * 0.4]
    };
    for (const [side, sg] of [['左', -1], ['右', 1]]) {
      const arm = p.bone(side + '腕'), fore = p.bone(side + 'ひじ');
      const rest = arm && fore && fore.parent ? p.rest[p.bones.indexOf(fore)] : null;
      let off = null;                          // arah lengan atas saat rest, diukur dari tegak lurus ke bawah
      if (rest) {
        const a = p.info[p.bones.indexOf(arm)].pos, e = p.info[p.bones.indexOf(fore)].pos;
        off = Math.atan2(Math.abs(e[0] - a[0]), a[1] - e[1]) / D;
      }
      const down = off === null ? 0 : Math.max(0, off - 17);
      pose[side + '腕'] = [w(0.9, sg) * 1.2, 0, sg * (down - br * 0.8) - sway * 0.6];
      pose[side + 'ひじ'] = [0, sg * 8, sg * (2 + w(0.7, 2 + sg))];
      pose[side + '手首'] = [0, 0, sg * 4];
      pose[side + '肩'] = [0, 0, -sg * br];
    }
    const eu = new THREE.Euler(), q = new THREE.Quaternion();
    const ph = p.physics?.active ? p.physics.isDyn : null;       // tulang dinamis: pose murni, fisika menyusul di step()
    p.bones.forEach((b, i) => {
      if (ph?.[i]) { b.quaternion.identity(); b.position.copy(p.rest[i]); return; }
      const r = pose[p.info[i].name];
      if (r) q.setFromEuler(eu.set(r[0] * D, r[1] * D, r[2] * D)); else q.identity();
      b.quaternion.slerp(q, k); b.position.lerp(p.rest[i], k);
    });
  }

  // wajah model PMX: kedip, mulut mengikuti suara, emosi; saat dance ditambah morph dari berkas gerakan
  _facePmx(dt) {
    const k = 1 - Math.exp(-dt * 10), mt = this._mouthTargets(dt);
    this.level += (Math.max(...Object.values(mt)) - this.level) * 0.2;
    const w = this.pa ? this.pa.a.morphs(this.pa.t) : {};
    // Morph ekspresi mata bernama sama bisa beda kekuatannya antar model: di Kobo, はぅ (><) baru jadi penuh mendekati 1,0,
    // sedangkan gerakan sering ditulis untuk model lain dengan bobot ~0,7. Bobotnya diperkuat (maks 1,0) agar bentuknya terbentuk; pengali besar supaya masa peralihan (kelopak sudah menutup tapi garis >< belum muncul) sesingkat mungkin.
    for (const [n, g] of Object.entries(MORPH_GAIN)) if (w[n]) w[n] = Math.min(1, w[n] * g);
    const set = (n, v) => { if (v > (w[n] ?? 0)) w[n] = v; };
    const KANA = { aa: 'あ', ih: 'い', ou: 'う', ee: 'え', oh: 'お' };
    for (const v of VISEMES) {
      this.mouth[v] = (this.mouth[v] ?? 0) + (mt[v] - (this.mouth[v] ?? 0)) * (this.lip ? 1 - Math.exp(-dt * 28) : Math.min(1, k * 1.6));
      set(KANA[v], this.mouth[v]);
    }
    const FACE = { happy: ['にこり', 'にやり'], angry: ['怒り'], sad: ['困る'], relaxed: ['なごみ', 'にこり'], surprised: ['びっくり'] };
    for (const [e, names] of Object.entries(FACE)) {
      this.emoW[e] = (this.emoW[e] ?? 0) + ((e === this.emotion ? 0.8 : 0) - (this.emoW[e] ?? 0)) * k;
      const n = names.find(x => this.pmx.morphNames.includes(x));
      if (n) set(n, this.emoW[e]);
    }
    this.blinkT -= dt;
    set('まばたき', Math.max(0, this.blinkT < 0 ? 1 - Math.abs(this.blinkT + 0.08) / 0.08 : 0));
    if (this.blinkT < -0.16) this.blinkT = 2 + Math.random() * 3;
    this.pmx.setMorphs(w);
  }

  _tick() {
    const dt = this.clock.getDelta(), vrm = this.vrm;
    this._applyCamGoal(1 - Math.exp(-dt * 6));
    this.ctl.update();
    if (this.pa) this._tickPmx(dt);
    if (this.pmx) {
      if (!this.pa) this._idlePmx(dt);
      this._facePmx(dt);
      this.pmx.physics?.step(dt, { wind: this.idleOn ? 1 : 0 });
      for (const p of this.props?.values() ?? []) p.update(dt, this.idleOn ? 1 : 0);
    }
    if (vrm) {
      const mu = this.music;                   // jam audio jadi acuan: koreksi bila gerakan melenceng > 80 ms
      if (mu && !mu.paused && !mu.ended && mu.currentTime < this.act.getClip().duration && Math.abs(this.act.time - mu.currentTime) > 0.08) this.act.time = mu.currentTime;
      this.mixer?.update(dt);                 // sebelum ekspresi, supaya lipsync tetap menang
      const em = vrm.expressionManager, k = 1 - Math.exp(-dt * 10);
      const mt = this._mouthTargets(dt);
      this.level += (Math.max(...Object.values(mt)) - this.level) * 0.2;

      for (const v of VISEMES) {
        this.mouth[v] = (this.mouth[v] ?? 0) + (mt[v] - (this.mouth[v] ?? 0)) * (this.lip ? 1 - Math.exp(-dt * 28) : Math.min(1, k * 1.6));
        em.setValue(v, this.mouth[v]);
      }
      // Nama ekspresi di model bisa beda huruf besar/kecil (mis. 'Surprised'): cocokkan tanpa peduli kapital
      this._xn ??= Object.fromEntries(Object.keys(em.expressionMap ?? {}).map(x => [x.toLowerCase(), x]));
      for (const e of EMOTIONS.slice(1)) {
        const goal = e === this.emotion ? (this.lip ? 0.55 : 0.85) : 0;
        this.emoW[e] = (this.emoW[e] ?? 0) + (goal - (this.emoW[e] ?? 0)) * k;
        const name = this._xn[e];
        if (name) em.setValue(name, this.emoW[e]);
      }

      this.blinkT -= dt;
      const ph = this.blinkT < 0 ? 1 - Math.abs(this.blinkT + 0.08) / 0.08 : 0;
      em.setValue('blink', Math.max(0, ph));
      if (this.blinkT < -0.16) this.blinkT = 2 + Math.random() * 3;

      if (!this.mixer) { this._idleCycle(dt); this._applyPose(dt); }
      vrm.update(dt);
      const hips = this.mixer && this.follow && vrm.humanoid.getRawBoneNode('hips');
      if (hips) { const p = hips.getWorldPosition(this._hp ??= new THREE.Vector3()); this._followTo(p.x, p.z); }
    }
    this.r.render(this.scene, this.cam);
  }
}
