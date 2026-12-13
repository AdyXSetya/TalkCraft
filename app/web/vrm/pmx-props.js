// pmx-props.js — menempatkan .pmx tambahan (payung, senjata, aksesori) terhadap karakter.
// Dance umumnya tidak menggerakkan benda ini, jadi posisinya mengikuti tulang karakter. Berkas model tidak diubah.
import * as THREE from 'three';
import { MMD_SCALE } from './pmx-avatar.js';

const BONE = { rh: '右', lh: '左' };
const q = new THREE.Quaternion(), p = new THREE.Vector3();

export class PmxProp {
  constructor(model, body, mode) {
    this.model = model; this.body = body;
    const geo = model.mesh.geometry;
    geo.computeBoundingBox();
    const box = geo.boundingBox, size = box.getSize(new THREE.Vector3());
    // titik pegang: tulang gagang bila model punya, selain itu titik nol model
    const h = model.info.find(b => /handle|grip|持|柄|グリップ/i.test(b.name));
    this.grip = new THREE.Vector3(...(h ? h.pos : [0, 0, 0]));
    this.center = box.getCenter(new THREE.Vector3());
    // sumbu panjang benda, dari titik pegang ke ujung yang lebih jauh
    const a = size.x > size.y && size.x > size.z ? 'x' : size.y > size.z ? 'y' : 'z';
    this.tip = new THREE.Vector3();
    this.tip[a] = box.max[a] - this.grip[a] > this.grip[a] - box.min[a] ? 1 : -1;
    this.belowFloor = box.min.y < -0.5;   // dibuat di sekitar titik pegang, bukan sudah terpasang di badan
    this.setMode(mode);
  }

  setMode(mode) {
    if (mode === 'auto' || !mode) mode = this.belowFloor ? 'rhHang' : 'orig';
    this.mode = mode;
    const { body, model } = this, at = n => { const i = body.info.findIndex(b => b.name === n); return i < 0 ? null : new THREE.Vector3(...body.info[i].pos); };
    this.anchor = null;
    model.bones.forEach((b, i) => { b.quaternion.identity(); b.position.copy(model.rest[i]); });
    model.scene.position.set(0, 0, 0); model.scene.quaternion.identity();
    const side = BONE[mode.slice(0, 2)];
    if (side) {
      const wrist = at(side + '手首'), mid = at(side + '中指１'), index = at(side + '人指１'), little = at(side + '小指１');
      if (!wrist) return;
      const finger = mid ? mid.clone().sub(wrist) : new THREE.Vector3(0, -1, 0);
      const knuckle = index && little ? index.sub(little) : new THREE.Vector3(0, 0, 1);
      this.anchor = body.bone(side + '手首');
      this.offset = finger.clone().multiplyScalar(0.7);                       // tengah telapak
      this.turn = new THREE.Quaternion().setFromUnitVectors(this.tip, (mode.endsWith('Hang') ? finger : knuckle).normalize());
      this.pivot = this.grip;
    } else if (mode === 'back') {
      const bone = body.bone('上半身2') ?? body.bone('上半身');
      if (!bone) return;
      this.anchor = bone;
      this.offset = new THREE.Vector3(0, 0, -1.6);
      this.turn = new THREE.Quaternion().setFromUnitVectors(this.tip, new THREE.Vector3(0.55, -1, 0).normalize());
      this.pivot = this.center;
    }
  }

  update(dt, wind) {
    const { model, body } = this, s = model.scene;
    if (this.anchor) {
      this.anchor.updateWorldMatrix(true, false);
      this.anchor.getWorldQuaternion(q);
      s.quaternion.copy(q).multiply(this.turn);
      s.position.copy(this.offset).applyMatrix4(this.anchor.matrixWorld)
        .sub(p.copy(this.pivot).multiplyScalar(MMD_SCALE).applyQuaternion(s.quaternion));
    } else {
      // posisi asli: tulang bernama sama ikut karakter (mis. kacamata / topi dengan tulang 頭)
      model.info.forEach((info, i) => {
        const b = body.bone(info.name); if (!b) return;
        const j = body.bones.indexOf(b);
        model.bones[i].quaternion.copy(b.quaternion);
        model.bones[i].position.copy(b.position).sub(body.rest[j]).add(model.rest[i]);
      });
    }
    if (model.physics) { model.physics.enabled = body.physics.enabled; model.physics.step(dt, { wind }); }
  }
}
