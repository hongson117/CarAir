#!/usr/bin/env python3
"""Fast, zero-dependency Debian 2.0 (.deb) packager & inspector for macOS CI (Theos compatible)."""
import gzip
import io
import lzma
import os
import stat
import sys
import tarfile
import time


def _ar_member(name: str, data: bytes, mtime: int) -> bytes:
    hdr = (
        f"{name:<16}"
        f"{mtime:<12}"
        f"{'0':<6}"
        f"{'0':<6}"
        f"{'100644':<8}"
        f"{len(data):<10}"
        "`\n"
    ).encode("ascii")
    assert len(hdr) == 60, f"Invalid ar header length: {len(hdr)}"
    pad = b"\n" if (len(data) % 2 == 1) else b""
    return hdr + data + pad


def _reset_root(ti: tarfile.TarInfo) -> tarfile.TarInfo:
    ti.uid = 0
    ti.gid = 0
    ti.uname = "root"
    ti.gname = "root"
    return ti


def _build_tar_bytes(root_dir: str, is_control: bool, comp: str, mtime: int) -> bytes:
    raw_tar = io.BytesIO()
    with tarfile.open(fileobj=raw_tar, mode="w", format=tarfile.GNU_FORMAT) as tf:
        if is_control:
            ctrl_dir = os.path.join(root_dir, "DEBIAN")
            for entry in sorted(os.listdir(ctrl_dir)):
                if entry.startswith("._") or entry == ".DS_Store":
                    continue
                full = os.path.join(ctrl_dir, entry)
                arcname = "./" + entry
                ti = tf.gettarinfo(full, arcname=arcname)
                ti.mtime = mtime
                _reset_root(ti)
                if entry in ("postinst", "preinst", "postrm", "prerm", "extrainst_"):
                    ti.mode = (ti.mode & ~0o777) | 0o755
                elif stat.S_ISREG(ti.mode):
                    ti.mode = (ti.mode & ~0o777) | 0o644
                if ti.isfile():
                    with open(full, "rb") as f:
                        tf.addfile(ti, f)
                else:
                    tf.addfile(ti)
        else:
            # Add root directory "./"
            root_ti = tarfile.TarInfo(name="./")
            root_ti.type = tarfile.DIRTYPE
            root_ti.mode = 0o755
            root_ti.mtime = mtime
            _reset_root(root_ti)
            tf.addfile(root_ti)

            for dirpath, dirnames, filenames in os.walk(root_dir, followlinks=False):
                rel_dir = os.path.relpath(dirpath, root_dir)
                if rel_dir == ".":
                    dirnames[:] = sorted(d for d in dirnames if d != "DEBIAN" and not d.startswith("._"))
                else:
                    dirnames[:] = sorted(d for d in dirnames if not d.startswith("._"))
                filenames = sorted(f for f in filenames if not f.startswith("._") and f != ".DS_Store")

                if rel_dir != ".":
                    arc_dir = "./" + rel_dir.replace(os.sep, "/") + "/"
                    dti = tf.gettarinfo(dirpath, arcname=arc_dir)
                    dti.mtime = mtime
                    dti.mode = (dti.mode & ~0o777) | 0o755
                    _reset_root(dti)
                    tf.addfile(dti)

                for fname in filenames:
                    full = os.path.join(dirpath, fname)
                    rel_file = fname if rel_dir == "." else os.path.join(rel_dir, fname)
                    arc_file = "./" + rel_file.replace(os.sep, "/")
                    fti = tf.gettarinfo(full, arcname=arc_file)
                    fti.mtime = mtime
                    _reset_root(fti)
                    if fti.isfile():
                        is_exec = bool(fti.mode & 0o111) or fname.endswith(".dylib") or ("/usr/bin/" in arc_file)
                        fti.mode = (fti.mode & ~0o777) | (0o755 if is_exec else 0o644)
                        with open(full, "rb") as f:
                            tf.addfile(fti, f)
                    else:
                        tf.addfile(fti)

    tar_payload = raw_tar.getvalue()
    if comp == "xz" or comp == "lzma":
        return lzma.compress(tar_payload, preset=6)
    elif comp == "none":
        return tar_payload
    else:
        out = io.BytesIO()
        with gzip.GzipFile(filename="", mode="wb", fileobj=out, compresslevel=9, mtime=mtime) as gz:
            gz.write(tar_payload)
        return out.getvalue()


def inspect_deb(deb_path: str) -> int:
    with open(deb_path, "rb") as f:
        blob = f.read()
    if not blob.startswith(b"!<arch>\n"):
        sys.stderr.write(f"dpkg-deb: error: '{deb_path}' is not a Debian format archive\n")
        return 2
    pos = 8
    while pos + 60 <= len(blob):
        hdr = blob[pos : pos + 60]
        name = hdr[:16].decode("ascii", errors="replace").strip().rstrip("/")
        size = int(hdr[48:58].decode("ascii").strip())
        data = blob[pos + 60 : pos + 60 + size]
        pos += 60 + size + (size % 2)
        if name.startswith("control.tar"):
            if name.endswith(".gz"):
                raw = gzip.decompress(data)
            elif name.endswith(".xz") or name.endswith(".lzma"):
                raw = lzma.decompress(data)
            else:
                raw = data
            with tarfile.open(fileobj=io.BytesIO(raw), mode="r:") as tf:
                for m in tf.getmembers():
                    if m.name.rstrip("/").endswith("control"):
                        ctrl = tf.extractfile(m).read().decode("utf-8", errors="replace")
                        print(ctrl.rstrip())
                        return 0
    return 1


def main() -> int:
    args = sys.argv[1:]
    comp = "xz"
    mode = None
    positional = []

    i = 0
    while i < len(args):
        a = args[i]
        if a in ("-b", "--build"):
            mode = "build"
        elif a in ("-I", "--info", "-f", "--field"):
            mode = "info"
        elif a.startswith("-Z"):
            if len(a) > 2:
                comp = a[2:]
            elif i + 1 < len(args):
                i += 1
                comp = args[i]
        elif a.startswith("-z") or a in ("--root-owner-group", "--nocheck"):
            pass
        elif a.startswith("-"):
            pass
        else:
            positional.append(a)
        i += 1

    if mode == "info" and positional:
        return inspect_deb(positional[0])

    if mode == "build" and len(positional) >= 2:
        src_dir, out_deb = positional[0], positional[1]
        if os.path.isdir(out_deb):
            # Read Package, Version, Architecture from DEBIAN/control
            pkg, ver, arch = "pkg", "1.0", "all"
            with open(os.path.join(src_dir, "DEBIAN", "control"), "r", encoding="utf-8") as cf:
                for line in cf:
                    low = line.lower()
                    if low.startswith("package:"):
                        pkg = line.split(":", 1)[1].strip()
                    elif low.startswith("version:"):
                        ver = line.split(":", 1)[1].strip()
                    elif low.startswith("architecture:"):
                        arch = line.split(":", 1)[1].strip()
            out_deb = os.path.join(out_deb, f"{pkg}_{ver}_{arch}.deb")

        mtime = int(time.time())
        ctrl_bytes = _build_tar_bytes(src_dir, is_control=True, comp="gzip", mtime=mtime)
        data_comp = "xz" if comp in ("xz", "lzma") else ("none" if comp == "none" else "gzip")
        data_ext = ".xz" if data_comp == "xz" else ("" if data_comp == "none" else ".gz")
        data_bytes = _build_tar_bytes(src_dir, is_control=False, comp=data_comp, mtime=mtime)

        os.makedirs(os.path.dirname(os.path.abspath(out_deb)), exist_ok=True)
        with open(out_deb, "wb") as out:
            out.write(b"!<arch>\n")
            out.write(_ar_member("debian-binary", b"2.0\n", mtime))
            out.write(_ar_member("control.tar.gz", ctrl_bytes, mtime))
            out.write(_ar_member(f"data.tar{data_ext}", data_bytes, mtime))
        print(f"dpkg-deb: building package in '{out_deb}'.")
        return 0

    sys.stderr.write(f"Unsupported dpkg-deb invocation: {args}\n")
    return 1


if __name__ == "__main__":
    sys.exit(main())
