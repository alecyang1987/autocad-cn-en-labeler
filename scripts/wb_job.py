# -*- coding: utf-8 -*-
"""Fill / validate a WBEXP job CSV, or merge a WB_PAIRS table into the dictionary.

Typical use (run by WorkBuddy, no manual terminal needed):
  python scripts/wb_job.py "<drawing>_WB_JOB.csv" --todo
  python scripts/wb_job.py "<drawing>_WB_JOB.csv" --pairs pairs.json
  python scripts/wb_job.py "<drawing>_WB_JOB.csv" --check
  python scripts/wb_job.py "<drawing>_WB_PAIRS.csv" --dict-add --apply

Dictionary: assets/WB_DICT.csv, two columns chinese,english, GBK/CRLF,
editable in Excel.  A pairs table is never added to the dictionary unless
--dict-add is run explicitly.
"""
import argparse
import collections
import csv
import io
import json
import math
import re
import sys
import unicodedata
from pathlib import Path

from safe_io import atomic_write

ASSETS = Path(__file__).resolve().parent.parent / "assets"
HEADER = ["id", "handle", "space", "type", "layer", "chinese", "english", "source",
          "cx", "bottom", "width", "height", "rotation", "top", "scope"]
C_ID, C_HD, C_SPACE, C_TYPE, C_LAYER, C_CN, C_EN, C_SRC = range(8)
C_CX, C_BOT, C_W, C_H, C_ROT, C_TOP, C_SCOPE = range(8, 15)
SOURCES = {"", "table", "ai", "rule", "skip", "approved", "human", "memory", "dict", "terms"}
RULES = [
    (re.compile(r"^建筑面积[:：]\s*(\d+(?:\.\d+)?)\s*m\^U2\^U$"), "Gross Floor Area: {0} m2"),
    (re.compile(r"^本层建筑面积[:：]\s*(\d+(?:\.\d+)?)\s*m\^U2\^U$"), "Gross Floor Area of This Floor: {0} m2"),
    (re.compile(r"^总建筑面积[:：]\s*(\d+(?:\.\d+)?)\s*m\^U2\^U$"), "Total Gross Floor Area: {0} m2"),
    (re.compile(r"^投影占地面积[:：]\s*(\d+(?:\.\d+)?)\s*m\^U2\^U$"), "Projected Site Area: {0} m2"),
    (re.compile(r"^([A-Za-z0-9]+)轴[-－—]([A-Za-z0-9]+)轴立面图$"), "Elevation, Axis {0} to Axis {1}"),
]
SUFFIX_TAIL = re.compile(r"^(.*?)([A-Za-z]{1,2}\d{1,2}[+＋]?)$")


def has_cjk(s):
    return bool(re.search(r"[\u3400-\u9fff\U00020000-\U000323af]", s))


def norm(s):
    s = unicodedata.normalize("NFKC", s or "")
    return re.sub(r"\s+", "", s)


def split_cn_suffix(cn):
    m = SUFFIX_TAIL.match((cn or "").strip())
    if not m:
        return None
    base, suf = m.group(1).strip(), m.group(2).strip()
    if not re.search(r"[\u4e00-\u9fff]", base):
        return None
    return base, suf


def decode_text(raw):
    if raw.startswith(b"\xef\xbb\xbf"):
        enc = "utf-8-sig"
    else:
        enc = "gbk"
    try:
        return raw.decode(enc), enc
    except UnicodeDecodeError as e:
        raise ValueError("not valid %s text: %s" % (enc, e))


def read_job_csv(path):
    raw = Path(path).read_bytes()
    if raw.startswith(b"\xef\xbb\xbf"):
        enc = "utf-8-sig"
    else:
        enc = "gbk"
    try:
        rows = list(csv.reader(io.StringIO(raw.decode(enc)), strict=True))
    except UnicodeDecodeError as e:
        raise ValueError("WB_JOB must be GBK (Excel ANSI CSV): %s" % e)
    return rows, enc


def read_simple_csv(path):
    raw = Path(path).read_bytes()
    text, enc = decode_text(raw)
    rows = list(csv.reader(io.StringIO(text), strict=True))
    return rows, enc


def csv_bytes(rows):
    buf = io.StringIO()
    csv.writer(buf, lineterminator="\r\n").writerows(rows)
    return buf.getvalue().encode("gbk")


def validate(rows):
    if not rows:
        raise ValueError("empty job file")
    head = rows[0]
    legacy = head == HEADER[:-1]
    if head != HEADER and not legacy:
        raise ValueError("header mismatch; re-export using WBEXP")
    body = [r + ["1"] if legacy and len(r) == 14 else r[:] for r in rows[1:] if any(x.strip() for x in r)]
    if not body:
        raise ValueError("job file has no data rows")
    ids, handles, errors = set(), set(), []
    for i, r in enumerate(body, 2):
        if len(r) != 15:
            errors.append("row %d: expected 15 columns" % i); continue
        if any("\n" in x or "\r" in x or "\x00" in x for x in r):
            errors.append("row %d: multiline/NUL fields not supported by CAD" % i)
        hd = r[C_HD].strip().upper()
        ident = r[C_ID].strip()
        if not re.fullmatch(r"[0-9A-F]+", hd) or hd in handles:
            errors.append("row %d: invalid/duplicate handle" % i)
        handles.add(hd)
        if not re.fullmatch(r"[1-9][0-9]*", ident) or ident in ids:
            errors.append("row %d: invalid/duplicate id" % i)
        ids.add(ident)
        if not all(r[j].strip() for j in (C_SPACE, C_TYPE, C_LAYER, C_CN)):
            errors.append("row %d: missing source identity" % i)
        if r[C_SCOPE] not in ("0", "1"):
            errors.append("row %d: scope must be 0 or 1" % i)
        if r[C_SRC] not in SOURCES:
            errors.append("row %d: invalid source" % i)
        if r[C_EN].strip():
            try:
                valid_translation(r[C_EN])
            except (ValueError, UnicodeEncodeError) as e:
                errors.append("row %d: invalid English: %s" % (i, e))
        try:
            nums = [float(v) for v in r[C_CX:C_SCOPE]]
            if not all(math.isfinite(v) for v in nums) or nums[2] <= 0 or nums[3] <= 0:
                raise ValueError
        except ValueError:
            errors.append("row %d: geometry must be finite; width/height positive" % i)
        try:
            csv_bytes([r])
        except UnicodeEncodeError:
            errors.append("row %d: not GBK encodable" % i)
    if errors:
        raise ValueError("\n".join(errors))
    return body


def formula_like(s):
    # Quoting CSV fields is not sufficient to stop spreadsheet formula evaluation.
    text = unicodedata.normalize("NFKC", s).lstrip()
    return bool(text) and text[0] in "=+-@"


def valid_translation(en):
    if (not isinstance(en, str) or not en.strip() or has_cjk(en)
            or any(ord(c) < 32 or ord(c) == 127 for c in en)):
        raise ValueError("translation must be non-empty single-line English")
    if formula_like(en):
        raise ValueError("formula-like English is unsafe for CSV")
    en.encode("gbk")
    return en.strip()


def valid_key(cn):
    if (not isinstance(cn, str) or not cn.strip() or not has_cjk(cn)
            or any(ord(c) < 32 or ord(c) == 127 for c in cn)):
        raise ValueError("Chinese key must be non-empty single-line text containing Chinese")
    if formula_like(cn):
        raise ValueError("formula-like Chinese key is unsafe for CSV")
    cn.encode("gbk")
    return cn.strip()


def same_translation(a, b):
    # Case and repeated whitespace may vary; meaningful word boundaries remain.
    def key(s):
        return " ".join(unicodedata.normalize("NFKC", s).split()).casefold()
    return key(a) == key(b)


def two_column_header(rows, label):
    if not rows or [c.strip().lower() for c in rows[0]] != ["chinese", "english"]:
        raise ValueError("%s header must be exactly chinese,english" % label)


def read_dictionary(path):
    rows, _ = read_simple_csv(path)
    two_column_header(rows, "dictionary")
    d = {}
    for i, r in enumerate(rows[1:], 2):
        if not any(x.strip() for x in r):
            continue
        if len(r) != 2:
            raise ValueError("dictionary row %d: expected exactly 2 columns" % i)
        if r[0].strip().startswith("#"):
            # Keep the original comment row when writing back.
            continue
        try:
            cn, en = valid_key(r[0]), valid_translation(r[1])
        except (ValueError, UnicodeEncodeError) as e:
            raise ValueError("dictionary row %d: %s" % (i, e))
        k = norm(cn)
        if k in d and not same_translation(d[k], en):
            raise ValueError("dictionary has conflicting normalized key at row %d: %s" % (i, cn))
        d.setdefault(k, en)
    return rows, d


def load_dictionary(path):
    return read_dictionary(path)[1]


def pairs_from(path):
    def unique_object(items):
        out = {}
        for k, v in items:
            if k in out and out[k] != v:
                raise ValueError("conflicting duplicate JSON key")
            out[k] = v
        return out
    data = json.loads(Path(path).read_text(encoding="utf-8-sig"), object_pairs_hook=unique_object)
    if isinstance(data, dict):
        items = list(data.items())
    elif isinstance(data, list):
        items = []
        for x in data:
            if isinstance(x, dict):
                items.append((x["cn"], x["en"]))
            elif isinstance(x, (list, tuple)) and len(x) == 2:
                items.append(tuple(x))
            else:
                raise ValueError("pairs list entries must contain cn/en")
    else:
        raise ValueError("pairs must be object or list")
    out = {}
    for cn, en in items:
        if not isinstance(cn, str) or not cn.strip():
            raise ValueError("invalid Chinese key in pairs")
        en = valid_translation(en)
        k = norm(cn)
        if k in out and not same_translation(out[k], en):
            raise ValueError("conflicting AI translations for normalized key: %s" % cn)
        out.setdefault(k, en)
    return out


def add_to_dictionary(pairs_path, dictpath, apply):
    if pairs_path.resolve() == dictpath.resolve():
        raise ValueError("pairs input must be separate from dictionary")
    rows, _ = read_simple_csv(pairs_path)
    two_column_header(rows, "pairs table")
    dict_rows, existing = read_dictionary(dictpath)
    candidates, rejected, same, conflicts, invalid = {}, set(), [], [], []
    for i, r in enumerate(rows[1:], 2):
        if not any(x.strip() for x in r):
            continue
        if len(r) != 2:
            # Do not silently discard an unexpected column.
            raise ValueError("pairs row %d: expected exactly 2 columns" % i)
        if r[0].strip().startswith("#"):
            continue
        try:
            cn, en = valid_key(r[0]), valid_translation(r[1])
        except (ValueError, UnicodeEncodeError) as e:
            invalid.append("row %d: %s" % (i, e)); continue
        k = norm(cn)
        if k in existing:
            if same_translation(existing[k], en):
                same.append(cn)
            else:
                conflicts.append((cn, "existing '%s' kept; ignored '%s'" % (existing[k], en)))
            continue
        if k in rejected:
            continue
        if k in candidates:
            old_cn, old_en = candidates[k]
            if same_translation(old_en, en):
                same.append(cn)
            else:
                conflicts.append((cn, "conflicting new translations '%s' / '%s'; neither added" % (old_en, en)))
                rejected.add(k)
                del candidates[k]
            continue
        candidates[k] = (cn, en)
    added = sorted(candidates.values(), key=lambda item: norm(item[0]))
    print("pairs table: %s" % pairs_path)
    print("dictionary : %s" % dictpath)
    print("add %d | same %d | conflict %d | invalid %d" % (len(added), len(same), len(conflicts), len(invalid)))
    for cn, reason in conflicts:
        print("  CONFLICT %s : %s" % (cn, reason))
    for item in invalid:
        print("  SKIP %s" % item)
    if not added:
        print("nothing to add")
        return 0
    # Preserve existing rows (including empty/comment rows). Strict validation
    # above ensures no unexpected data column will be lost.
    new_rows = [r[:] for r in dict_rows]
    for cn, en in added:
        print("  + %s = %s" % (cn, en))
        new_rows.append([cn, en])
    data = csv_bytes(new_rows)
    if not apply:
        print("dry run: dictionary not changed (add --apply to write)")
        return 0
    atomic_write(dictpath, data)
    print("wrote dictionary: %d new entries (backup kept)" % len(added))
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("file", type=Path, help="WB_JOB.csv, or WB_PAIRS.csv when --dict-add is used")
    ap.add_argument("--dict", dest="dictfile", type=Path, default=ASSETS / "WB_DICT.csv")
    ap.add_argument("--pairs", type=Path, help="JSON object/list of translations from WorkBuddy")
    ap.add_argument("--todo", action="store_true", help="fill empty rows from the dictionary")
    ap.add_argument("--check", action="store_true", help="validate only; never fill or write")
    ap.add_argument("--dry", action="store_true", help="simulate fill; never write the job file")
    ap.add_argument("--dict-add", action="store_true", help="merge FILE (a pairs table) into the dictionary")
    ap.add_argument("--apply", action="store_true", help="with --dict-add: really write the dictionary")
    a = ap.parse_args(argv)
    if a.check and (a.pairs or a.todo or a.dry or a.dict_add):
        ap.error("--check cannot be combined with fill/dict-add flags")
    if a.apply and not a.dict_add:
        ap.error("--apply is only valid with --dict-add")
    if a.dict_add and (a.todo or a.dry or a.check or a.pairs):
        ap.error("--dict-add cannot be combined with job flags")
    try:
        if a.dict_add:
            return add_to_dictionary(a.file, a.dictfile, a.apply)
        rows, enc = read_job_csv(a.file)
        body = validate(rows)
        pending = lambda r: r[C_SCOPE] == "1" and not r[C_EN].strip() and r[C_SRC] != "skip"
        print("job table: %s (%s); %d rows" % (a.file, enc, len(body)))
        if a.check:
            if enc != "gbk":
                print("ERROR: CAD requires GBK; rerun normal fill to convert the file before WBIMP", file=sys.stderr)
                return 1
            n = sum(map(pending, body))
            print("check: 0 structural problems; %d untranslated in-scope rows" % n)
            for cn, cnt in collections.Counter(r[C_CN] for r in body if pending(r)).items():
                print("  TODO %s x%d" % (cn, cnt))
            return 1 if n else 0

        if a.file.resolve() == a.dictfile.resolve() or (a.pairs and a.file.resolve() == a.pairs.resolve()):
            raise ValueError("job must be separate from dictionary and AI pairs")
        count = collections.Counter()
        # Always prefill the dictionary and deterministic rules, even --pairs
        # alone. Existing or manually approved English is never overwritten.
        dic = load_dictionary(a.dictfile)
        def resolve(cn):
            hit = dic.get(norm(cn))
            if hit:
                return hit, "table"
            for pat, tpl in RULES:
                m = pat.match(cn.strip())
                if m:
                    return tpl.format(*m.groups()), "rule"
            cs = split_cn_suffix(cn)
            if cs:
                base = dic.get(norm(cs[0]))
                if base:
                    return "%s %s" % (base, cs[1]), "rule"
            return None
        for r in body:
            if not pending(r):
                continue
            hit = resolve(r[C_CN])
            if hit:
                r[C_EN], r[C_SRC] = valid_translation(hit[0]), hit[1]
                count["dict" if hit[1] == "table" else "rule"] += 1

        if a.pairs:
            ai = pairs_from(a.pairs)
            for r in body:
                if pending(r):
                    hit = ai.get(norm(r[C_CN]))
                    if hit:
                        r[C_EN], r[C_SRC] = hit, "ai"
                        count["ai"] += 1

        open_rows = [r for r in body if pending(r)]
        todo = collections.Counter(r[C_CN] for r in open_rows)
        print("filled:", dict(count), "still open:", len(open_rows))
        for cn, n in todo.items():
            print("  %s x%d" % (cn, n))
        if not a.dry:
            validate([HEADER] + body)
            data = csv_bytes([HEADER] + body)
            if count or enc != "gbk" or rows[0] != HEADER:
                atomic_write(a.file, data)
            print("saved: %s" % a.file)
        else:
            print("dry run: no files written")
        return 1 if open_rows else 0
    except (OSError, ValueError, TypeError, KeyError, csv.Error, UnicodeError) as e:
        print("ERROR:", e, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
