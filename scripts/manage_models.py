#!/usr/bin/env python3
"""Quantize local MLX models or download and quantize Hugging Face models for Naimer Keyboard."""
import argparse
import glob
import json
import os
import shutil
import subprocess
import sys
import tempfile
import mlx.core as mx


def quantize_model(src_dir: str, dst_dir: str, bits: int = 4, group_size: int = 64) -> float:
    cfg_path = os.path.join(src_dir, "config.json")
    if not os.path.isfile(cfg_path):
        raise FileNotFoundError(f"config.json not found in {src_dir}")
    with open(cfg_path, encoding="utf-8") as f:
        cfg = json.load(f)
    src_q = cfg.get("quantization") or {}
    src_g = int(src_q.get("group_size", 64))

    weight_files = sorted(glob.glob(os.path.join(src_dir, "*.safetensors")))
    if not weight_files:
        raise FileNotFoundError(f"No .safetensors files found in {src_dir}")

    raw = {}
    for wf in weight_files:
        raw.update(mx.load(wf))

    out = {}
    for k in sorted(raw):
        if k.endswith(".scales") or k.endswith(".biases"):
            continue
        if k.endswith(".weight"):
            base = k[:-7]
            if base + ".scales" in raw:
                w_q = raw[k]
                sc = raw[base + ".scales"]
                bi = raw[base + ".biases"]
                own = src_q.get(base) if isinstance(src_q.get(base), dict) else {}
                g = int(own.get("group_size", src_g))
                b = w_q.shape[-1] * 32 // (sc.shape[-1] * g)
                w = mx.dequantize(w_q, sc, bi, group_size=g, bits=b).astype(mx.float16)
            else:
                w = raw[k].astype(mx.float16)
            quantizable = (
                (base.endswith("_proj") or base in ("model.embed_tokens", "lm_head"))
                and w.ndim == 2
                and w.shape[1] % group_size == 0
            )
            if quantizable:
                q_w, q_s, q_b = mx.quantize(w, group_size=group_size, bits=bits)
                mx.eval(q_w, q_s, q_b)
                out[base + ".weight"] = q_w
                out[base + ".scales"] = q_s
                out[base + ".biases"] = q_b
            else:
                mx.eval(w)
                out[k] = w
        else:
            v = raw[k].astype(mx.float16)
            mx.eval(v)
            out[k] = v

    parent = os.path.dirname(os.path.abspath(dst_dir))
    os.makedirs(parent, exist_ok=True)
    tmp_dir = dst_dir.rstrip("/") + ".tmp"
    if os.path.exists(tmp_dir):
        shutil.rmtree(tmp_dir)
    os.makedirs(tmp_dir, exist_ok=True)

    try:
        mx.save_safetensors(os.path.join(tmp_dir, "model.safetensors"), out)
        new_cfg = dict(cfg)
        new_cfg["quantization"] = {"group_size": group_size, "bits": bits, "mode": "affine"}
        new_cfg["torch_dtype"] = "float16"
        with open(os.path.join(tmp_dir, "config.json"), "w", encoding="utf-8") as f:
            json.dump(new_cfg, f, indent=2)
        for fn in ("tokenizer.json", "tokenizer_config.json", "special_tokens_map.json"):
            p = os.path.join(src_dir, fn)
            if os.path.isfile(p):
                shutil.copy2(p, os.path.join(tmp_dir, fn))
        if os.path.exists(dst_dir):
            shutil.rmtree(dst_dir)
        os.rename(tmp_dir, dst_dir)
    except Exception:
        shutil.rmtree(tmp_dir, ignore_errors=True)
        raise

    return os.path.getsize(os.path.join(dst_dir, "model.safetensors")) / 1_048_576


def download_and_quantize(repo: str, dst_dir: str, bits: int = 4, group_size: int = 64) -> float:
    cli = shutil.which("hf") or shutil.which("huggingface-cli")
    if not cli:
        raise RuntimeError("Install the Hugging Face CLI first (e.g. brew install huggingface-cli or uv tool install huggingface_hub)")
    with tempfile.TemporaryDirectory(prefix="naimer-dl-") as tmp_dl:
        cmd = [
            cli, "download", repo,
            "--local-dir", tmp_dl,
            "--include", "config.json",
            "--include", "tokenizer.json",
            "--include", "tokenizer_config.json",
            "--include", "special_tokens_map.json",
            "--include", "*.safetensors",
        ]
        res = subprocess.run(cmd, capture_output=True, text=True)
        if res.returncode != 0:
            err = (res.stderr or res.stdout).strip().splitlines()
            raise RuntimeError(err[-1] if err else f"{cli} download failed ({res.returncode})")
        return quantize_model(tmp_dl, dst_dir, bits=bits, group_size=group_size)


def main() -> int:
    ap = argparse.ArgumentParser(description="Naimer Keyboard local model manager")
    sub = ap.add_subparsers(dest="cmd", required=True)

    q = sub.add_parser("quantize", help="Quantize an existing local model directory")
    q.add_argument("--src", required=True)
    q.add_argument("--dst", required=True)
    q.add_argument("--bits", type=int, default=4, choices=(4, 8))
    q.add_argument("--group-size", type=int, default=64)

    d = sub.add_parser("download", help="Download a Hugging Face model and quantize it locally")
    d.add_argument("--repo", required=True)
    d.add_argument("--dst", required=True)
    d.add_argument("--bits", type=int, default=4, choices=(4, 8))
    d.add_argument("--group-size", type=int, default=64)

    args = ap.parse_args()
    try:
        if args.cmd == "quantize":
            mb = quantize_model(args.src, args.dst, bits=args.bits, group_size=args.group_size)
        else:
            mb = download_and_quantize(args.repo, args.dst, bits=args.bits, group_size=args.group_size)
        print(json.dumps({"ok": True, "dst": args.dst, "bits": args.bits, "size_mb": round(mb, 1)}))
        return 0
    except Exception as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
