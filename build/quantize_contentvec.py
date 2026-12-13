"""Quantize contentvec.onnx ke INT8 (dinamis, hanya MatMul) supaya lebih kecil dan lebih cepat di CPU HP.

Pakai (dari folder TalkCraft, tanpa argumen pun jalan; skrip mencari sendiri contentvec.onnx):
  python build/quantize_contentvec.py
Hasil: contentvec_int8.onnx di folder yang sama (app Android otomatis memilihnya kalau ada).
Perlu: python -m pip install onnx onnxruntime
Dengarkan dulu hasilnya. Kalau suara jadi aneh, hapus berkas _int8 dan app kembali ke contentvec.onnx.
"""
import sys, os
from onnxruntime.quantization import quantize_dynamic, QuantType


def find(name, start="."):
    for root, dirs, files in os.walk(start):
        dirs[:] = [d for d in dirs if d not in (".git", ".tools", "node_modules", "runtime", "venv")
                   and root.count(os.sep) - start.count(os.sep) < 5]
        if name in files:
            yield os.path.join(root, name)


src = sys.argv[1] if len(sys.argv) > 1 and os.path.isfile(sys.argv[1]) else None
if not src:
    found = [p for p in find("contentvec.onnx") if "int8" not in p]
    if not found:
        sys.exit("contentvec.onnx tidak ketemu. Jalankan dari folder TalkCraft atau tulis jalurnya: python build/quantize_contentvec.py C:\\jalan\\contentvec.onnx")
    src = found[0]
    print("ketemu:", src)
dst = os.path.join(os.path.dirname(src), "contentvec_int8.onnx")
quantize_dynamic(src, dst, weight_type=QuantType.QInt8, op_types_to_quantize=["MatMul"])
print(f"{os.path.getsize(src)/1e6:.0f} MB -> {os.path.getsize(dst)/1e6:.0f} MB : {dst}")
print('Di HP: Tambah suara... -> pilih contentvec_int8.onnx (cukup sekali; nama harus memuat "contentvec" dan "int8").')
