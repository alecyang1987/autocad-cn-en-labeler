"""Validate the complete standalone payload before installing to a NEW directory."""
import argparse
import base64
import gzip
import hashlib
import io
import json
import os
import re
import shutil
import tempfile
from pathlib import Path

# Explicit release allowlist; never trust package-supplied paths.
FILES = (
    "SKILL.md", "README.md", "LICENSE", "CHANGELOG.md", ".gitignore", ".gitattributes",
    "assets/WBTRANS.lsp", "assets/WB_DICT.csv", "assets/user-guide-zh.txt",
    "scripts/wb_job.py", "scripts/check_lisp.py", "scripts/safe_io.py",
    "scripts/build_standalone.py", "scripts/bootstrap_block.md", "scripts/install_standalone.py",
    "references/troubleshooting.md", "references/dictionary-maintenance.md",
    "tests/test_regression.py", "docs/CAD_ACCEPTANCE.md", ".github/workflows/test.yml",
)
MAX_FILE = 2_000_000
MAX_PACKAGE = 8_000_000


def decode_package(path):
    path=Path(path)
    if path.stat().st_size>MAX_PACKAGE:
        raise ValueError("package too large")
    text=path.read_text(encoding="utf-8")
    manifests=re.findall(r"^@@MANIFEST\n(.*?)\n@@ENDMANIFEST$",text,re.M|re.S)
    if len(manifests)!=1: raise ValueError("missing/duplicate manifest")
    manifest=json.loads(manifests[0])
    if set(manifest)!=set(FILES): raise ValueError("manifest path allowlist mismatch")
    blocks=re.findall(r"^@@FILE ([^\r\n]+)\n(.*?)^@@END$",text,re.M|re.S)
    if len(blocks)!=len(FILES) or {p for p,_ in blocks}!=set(FILES):
        raise ValueError("unexpected, duplicate or missing file path")
    result={}
    for name,body in blocks:
        spec=manifest[name]
        if not isinstance(spec,dict) or set(spec)!={"size","sha256"} or type(spec["size"]) is not int or not 0<=spec["size"]<=MAX_FILE:
            raise ValueError("invalid manifest metadata")
        compressed=base64.b64decode("".join(body.split()),validate=True)
        with gzip.GzipFile(fileobj=io.BytesIO(compressed)) as stream:
            raw=stream.read(MAX_FILE+1)
        if len(raw)!=spec["size"] or hashlib.sha256(raw).hexdigest()!=spec["sha256"]:
            raise ValueError("size/hash mismatch: "+name)
        result[name]=raw
    return result


def install(path,dest):
    payload=decode_package(path)
    dest=Path(dest).expanduser().absolute()
    if dest.is_symlink() or dest.exists():
        raise FileExistsError("destination already exists; use a new folder or back up/move the old install manually")
    dest.parent.mkdir(parents=True,exist_ok=True)
    stage=Path(tempfile.mkdtemp(prefix=".wb-install-",dir=dest.parent))
    try:
        for name,raw in payload.items():
            target=stage/name
            target.parent.mkdir(parents=True,exist_ok=True)
            target.write_bytes(raw)
        if dest.exists() or dest.is_symlink(): raise FileExistsError("destination appeared during installation")
        os.rename(stage,dest)
    finally:
        if stage.exists(): shutil.rmtree(stage)
    return dest


def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("package",type=Path)
    ap.add_argument("--dest",default="~/.workbuddy/skills/autocad-cn-en-labeler")
    ap.add_argument("--verify-only",action="store_true")
    a=ap.parse_args()
    try:
        if a.verify_only: print("verified %d files"%len(decode_package(a.package)))
        else: print("installed:",install(a.package,a.dest))
    except (OSError,ValueError,TypeError,KeyError) as e:
        ap.exit(1,"ERROR: %s\n"%e)


if __name__=="__main__":
    main()
