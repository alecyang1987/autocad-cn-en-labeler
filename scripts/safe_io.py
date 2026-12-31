"""Local, atomic writes. Encode before touching the destination."""
import os
import shutil
import tempfile
from pathlib import Path
from datetime import datetime


def atomic_write(path, data, *, backup=True):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.is_symlink():
        raise ValueError("Refusing to replace a symbolic link: %s" % path)
    fd, name = tempfile.mkstemp(prefix="." + path.name + ".", suffix=".tmp", dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        if backup and path.exists():
            stamp = datetime.now().strftime("%Y%m%d_%H%M%S_%f")
            shutil.copy2(path, path.with_name(path.name + ".bak_" + stamp))
        os.replace(name, path)
    finally:
        if os.path.exists(name):
            os.unlink(name)
