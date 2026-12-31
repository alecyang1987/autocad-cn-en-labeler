"""Build reproducible standalone markdown, with a fixed file list and SHA-256 manifest."""
import argparse
import base64
import gzip
import hashlib
import json
from pathlib import Path
from install_standalone import FILES, decode_package
from safe_io import atomic_write


def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--skill",required=True,type=Path)
    ap.add_argument("--out",required=True,type=Path)
    a=ap.parse_args()
    root=a.skill.resolve()
    files={name:(root/name).read_bytes() for name in FILES}
    if a.out.resolve() in {(root/name).resolve() for name in FILES}:
        ap.error("output would overwrite a source file")
    text=files["SKILL.md"].decode("utf-8")
    if not text.startswith("---\n"): ap.error("missing SKILL frontmatter")
    end=text.index("\n---",3)+4
    fm=text[:end]
    boot=files["scripts/bootstrap_block.md"].decode("utf-8").replace("{{INSTALLER}}",files["scripts/install_standalone.py"].decode("utf-8"))
    manifest={name:{"size":len(raw),"sha256":hashlib.sha256(raw).hexdigest()} for name,raw in files.items()}
    parts=[fm,"\n\n",boot,"\n\n",text[end:], "\n@@MANIFEST\n",json.dumps(manifest,sort_keys=True,indent=2),"\n@@ENDMANIFEST\n"]
    for name,raw in files.items():
        data=base64.b64encode(gzip.compress(raw,compresslevel=9,mtime=0)).decode()
        parts.extend(["\n@@FILE "+name+"\n","\n".join(data[i:i+100] for i in range(0,len(data),100)),"\n@@END\n"])
    atomic_write(a.out,"".join(parts).encode("utf-8"),backup=False)
    if decode_package(a.out)!=files: raise SystemExit("generated package verification failed")
    print("verified",len(files),"files:",a.out)


if __name__=="__main__":
    main()
