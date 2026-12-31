import csv
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from wb_job import HEADER
from safe_io import atomic_write
from install_standalone import decode_package, install, FILES


def write_csv(path, rows, enc="gbk"):
    with path.open("w", encoding=enc, newline="") as f:
        csv.writer(f, lineterminator="\r\n").writerows(rows)


def row(cn="办公室", en="", source="", scope="1", handle="AB", ident="1"):
    return [ident, handle, "ModelSpace", "AcDbText", "ROOM", cn, en, source, "0", "0", "10", "2", "0", "2", scope]


class JobTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.d = Path(self.tmp.name)
        self.job = self.d / "example_WB_JOB.csv"
        self.dic = self.d / "dict.csv"
        self.pairs = self.d / "pairs.json"
        write_csv(self.dic, [["chinese", "english"], ["办公室", "Office"], ["平面图", "Plan"], ["餐厅", "Dining Room"]])
        write_csv(self.job, [HEADER, row()])

    def runjob(self, *args):
        return subprocess.run([sys.executable, str(ROOT / "scripts/wb_job.py"), str(self.job),
            "--dict", str(self.dic), *args], capture_output=True, text=True, encoding="utf-8",
            env=dict(os.environ, PYTHONIOENCODING="utf-8"))

    def get(self):
        return list(csv.reader(io.StringIO(self.job.read_text(encoding="gbk"))))[1:]

    def putpairs(self, pairs):
        self.pairs.write_text(json.dumps(pairs, ensure_ascii=False), encoding="utf-8")

    def test_todo_fills_from_two_column_dictionary(self):
        r = self.runjob("--todo")
        self.assertEqual(r.returncode, 0, r.stderr)
        got = self.get()[0]
        self.assertEqual((got[6], got[7]), ("Office", "table"))
        self.assertFalse(self.job.read_bytes().startswith(b"\xef\xbb\xbf"))
        self.assertIn(b"\r\n", self.job.read_bytes())
        self.assertEqual(len(list(self.d.glob("example_WB_JOB.csv.bak_*"))), 1)

    def test_check_readonly_unfilled_and_complete(self):
        old = self.job.read_bytes()
        self.assertEqual(self.runjob("--check").returncode, 1)
        self.assertEqual(self.job.read_bytes(), old)
        write_csv(self.job, [HEADER, row(en="Office")]); before = self.job.read_bytes()
        self.assertEqual(self.runjob("--check").returncode, 0)
        self.assertEqual(self.job.read_bytes(), before)

    def test_dry_readonly(self):
        before = self.job.read_bytes()
        self.assertEqual(self.runjob("--todo", "--dry").returncode, 0)
        self.assertEqual(before, self.job.read_bytes())

    def test_ai_pairs_fill_only_missing(self):
        write_csv(self.job, [HEADER, row(cn="办公室"), row(cn="新房间", handle="AC", ident="2")])
        self.putpairs({"办公室": "Wrong", "新房间": "New Room"})
        r = self.runjob("--todo", "--pairs", str(self.pairs))
        self.assertEqual(r.returncode, 0, r.stderr)
        rows = self.get()
        self.assertEqual((rows[0][6], rows[0][7]), ("Office", "table"))
        self.assertEqual((rows[1][6], rows[1][7]), ("New Room", "ai"))

    def test_pairs_alone_always_respects_dictionary(self):
        write_csv(self.job,[HEADER,row(),row(cn="新房间",handle="AC",ident="2")])
        self.putpairs({"办公室":"Wrong","新房间":"New Room"})
        r=self.runjob("--pairs",str(self.pairs))
        self.assertEqual(r.returncode,0,r.stderr)
        self.assertEqual([v[6:8] for v in self.get()],[["Office","table"],["New Room","ai"]])

    def test_existing_manual_translation_preserved(self):
        write_csv(self.job,[HEADER,row(en="Design Office",source="human")])
        self.putpairs({"办公室":"Other"})
        before=self.job.read_bytes()
        self.assertEqual(self.runjob("--pairs",str(self.pairs)).returncode,0)
        self.assertEqual(self.job.read_bytes(),before)

    def test_ai_conflicting_normalized_keys_rejected(self):
        self.putpairs({"新 房间":"Alpha Room","新房间":"Beta Room"})
        before=self.job.read_bytes()
        r=self.runjob("--pairs",str(self.pairs))
        self.assertNotEqual(r.returncode,0)
        self.assertIn("conflicting AI",r.stderr)
        self.assertEqual(self.job.read_bytes(),before)

    def test_formula_like_translation_rejected(self):
        for value in ("=1+1"," +1+1","@SUM(1)","＝1+1"):
            with self.subTest(value=value):
                self.putpairs({"办公室":value})
                before=self.job.read_bytes()
                self.assertNotEqual(self.runjob("--pairs",str(self.pairs)).returncode,0)
                self.assertEqual(self.job.read_bytes(),before)
        write_csv(self.job,[HEADER,row(en="=1+1")])
        self.assertNotEqual(self.runjob("--check").returncode,0)

    def test_unencodable_pairs_preserve_job(self):
        self.putpairs({"办公室": "Office 😀"})
        before = self.job.read_bytes()
        self.assertNotEqual(self.runjob("--pairs", str(self.pairs)).returncode, 0)
        self.assertEqual(before, self.job.read_bytes())

    def test_suffix_and_rule(self):
        write_csv(self.job, [HEADER, row(cn="餐厅A1"), row(cn="建筑面积：45m^U2^U", handle="AC", ident="2")])
        r = self.runjob("--todo")
        self.assertEqual(r.returncode, 0, r.stderr)
        rows = self.get()
        self.assertEqual(rows[0][6], "Dining Room A1")
        self.assertEqual(rows[1][6], "Gross Floor Area: 45 m2")

    def test_skipped_and_out_scope_not_filled(self):
        write_csv(self.job, [HEADER, row(scope="0"), row(source="skip", handle="AC", ident="2")])
        before = self.job.read_bytes()
        self.assertEqual(self.runjob("--todo").returncode, 0)
        self.assertEqual(self.job.read_bytes(), before)

    def test_validation_rejects_bad_table(self):
        bad = [
            [["wrong"] + HEADER[1:], row()],
            [HEADER, row(scope="xyz")],
            [HEADER, ["1", "AB"]],
            [HEADER, row(handle="NOPE")],
            [HEADER, row(), row(handle="ab", ident="2")],
            [HEADER, row()[:8] + ["nan"] + row()[9:]],
            [HEADER, row()[:10] + ["-2"] + row()[11:]],
            [HEADER, row()[:7] + ["unknown"] + row()[8:]],
        ]
        for rows in bad:
            with self.subTest(rows=rows):
                write_csv(self.job, rows)
                before = self.job.read_bytes()
                self.assertNotEqual(self.runjob("--todo").returncode, 0)
                self.assertNotEqual(self.runjob("--check").returncode, 0)
                self.assertEqual(before, self.job.read_bytes())

    def test_legacy_header_and_utf8_bom_conversion(self):
        write_csv(self.job, [HEADER[:-1], row()[:-1]])
        self.assertEqual(self.runjob("--todo").returncode, 0)
        self.assertEqual(self.get()[0][-1], "1")
        write_csv(self.job, [HEADER, row(en="Office")], enc="utf-8-sig")
        before = self.job.read_bytes()
        self.assertNotEqual(self.runjob("--check").returncode, 0)
        self.assertEqual(self.job.read_bytes(), before)
        self.assertEqual(self.runjob("--todo").returncode, 0)
        self.assertFalse(self.job.read_bytes().startswith(b"\xef\xbb\xbf"))
        self.assertEqual(self.runjob("--check").returncode, 0)

    def test_bad_dictionary_header(self):
        write_csv(self.dic, [["type", "chinese", "english"], ["word", "办公室", "Office"]])
        self.assertNotEqual(self.runjob("--todo").returncode, 0)


class DictAddTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup)
        self.d = Path(self.tmp.name)
        self.dic = self.d / "dict.csv"
        self.pairs = self.d / "example_WB_PAIRS.csv"
        write_csv(self.dic, [["chinese", "english"], ["办公室", "Office"], ["餐厅", "Canteen"]])

    def puts(self, rows):
        write_csv(self.pairs, [["chinese", "english"], *rows])

    def runadd(self, *args):
        return subprocess.run([sys.executable, str(ROOT / "scripts/wb_job.py"), str(self.pairs),
            "--dict-add", "--dict", str(self.dic), *args], capture_output=True, text=True, encoding="utf-8",
            env=dict(os.environ, PYTHONIOENCODING="utf-8"))

    def test_dry_run_then_apply(self):
        self.puts([["新房间", "New Room"], ["办公室", "Office"], ["餐厅", "Dining Room"], ["  ", "bad"], ["说明：", "Notes:"]])
        before = self.dic.read_bytes()
        r = self.runadd()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("add 2", r.stdout); self.assertIn("same 1", r.stdout); self.assertIn("conflict 1", r.stdout)
        self.assertIn("invalid 1", r.stdout)
        self.assertEqual(self.dic.read_bytes(), before)
        r = self.runadd("--apply")
        self.assertEqual(r.returncode, 0, r.stderr)
        rows = list(csv.reader(io.StringIO(self.dic.read_bytes().decode("gbk"))))
        self.assertEqual(rows[0], ["chinese", "english"])
        self.assertIn(["新房间", "New Room"], rows)
        self.assertIn(["说明：", "Notes:"], rows)
        self.assertIn(["餐厅", "Canteen"], rows)
        self.assertNotIn(["餐厅", "Dining Room"], rows)
        self.assertFalse(self.dic.read_bytes().startswith(b"\xef\xbb\xbf"))
        self.assertEqual(len(list(self.d.glob("dict.csv.bak_*"))), 1)
        after = self.dic.read_bytes()
        r = self.runadd("--apply")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("add 0", r.stdout)
        self.assertEqual(self.dic.read_bytes(), after)

    def test_new_normalized_conflict_excludes_both(self):
        self.puts([["新 房间","Alpha Room"],["新房间","Beta Room"],["新房间","Alpha Room"],["新诊室","New Clinic"]])
        old=self.dic.read_bytes()
        r=self.runadd()
        self.assertEqual(r.returncode,0,r.stderr)
        self.assertIn("conflict 1",r.stdout)
        self.assertIn("add 1",r.stdout)
        self.assertEqual(self.dic.read_bytes(),old)
        self.assertEqual(self.runadd("--apply").returncode,0)
        text=self.dic.read_text(encoding="gbk")
        self.assertIn("New Clinic",text)
        self.assertNotIn("Alpha Room",text)
        self.assertNotIn("Beta Room",text)
        self.assertEqual(next(self.d.glob("dict.csv.bak_*")).read_bytes(),old)

    def test_new_same_normalized_key_deduplicated(self):
        self.puts([["新 房间","New Room"],["新房间","New Room"]])
        r=self.runadd("--apply")
        self.assertEqual(r.returncode,0,r.stderr)
        self.assertIn("add 1",r.stdout)
        self.assertIn("same 1",r.stdout)
        self.assertEqual(self.dic.read_text(encoding="gbk").count("New Room"),1)

    def test_invalid_existing_dictionary_never_rewritten(self):
        self.puts([["新房间","New Room"]])
        samples=[
            [["chinese","english","note"],["办公室","Office","keep"]],
            [["chinese","english"],["办公室","Office","keep"]],
            [["chinese","english"],["仅中文"]],
            [["chinese","english"],["办 公室","Office"],["办公室","Wrong"]],
        ]
        for rows in samples:
            with self.subTest(rows=rows):
                write_csv(self.dic,rows)
                old=self.dic.read_bytes()
                r=self.runadd("--apply")
                self.assertNotEqual(r.returncode,0)
                self.assertNotIn("Traceback",r.stderr)
                self.assertEqual(self.dic.read_bytes(),old)

    def test_three_column_pairs_rejected_before_writing(self):
        write_csv(self.pairs,[["chinese","english"],["新房间","New Room","extra"]])
        before=self.dic.read_bytes()
        r=self.runadd("--apply")
        self.assertNotEqual(r.returncode,0)
        self.assertEqual(self.dic.read_bytes(),before)

    def test_formula_like_candidates_not_added(self):
        self.puts([["新房间","=1+1"],["=危险键","Unsafe Key"],["新诊室","New Clinic"]])
        r=self.runadd("--apply")
        self.assertEqual(r.returncode,0,r.stderr)
        self.assertIn("invalid 2",r.stdout)
        text=self.dic.read_text(encoding="gbk")
        self.assertNotIn("=1+1",text)
        self.assertNotIn("Unsafe Key",text)
        self.assertIn("New Clinic",text)

    def test_bad_pairs_header_and_utf8_dictionary(self):
        write_csv(self.pairs, [["no", "chinese", "english"], ["1", "新房间", "New Room"]])
        r = self.runadd("--apply")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("header", r.stderr)
        write_csv(self.pairs, [["chinese", "english"], ["新房间", "New Room"]])
        write_csv(self.dic, [["chinese", "english"], ["办公室", "Office"]], enc="utf-8-sig")
        r = self.runadd("--apply")
        self.assertEqual(r.returncode, 0, r.stderr)
        rows = list(csv.reader(io.StringIO(self.dic.read_bytes().decode("gbk"))))
        self.assertEqual(rows[0], ["chinese", "english"])


class IntegrityTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup)
        self.d = Path(self.tmp.name)

    def test_release_assets(self):
        expected = set(FILES)
        for rel in ("assets/WBTRANS.lsp", "assets/WB_DICT.csv", "assets/user-guide-zh.txt",
                    "scripts/wb_job.py", "scripts/check_lisp.py", "scripts/safe_io.py"):
            self.assertIn(rel, expected)
            self.assertTrue((ROOT / rel).is_file())
        for gone in ("assets/WB_MEMORY.csv", "assets/WB_TERMS.csv", "scripts/wb_promote.py",
                     "scripts/wb_mem_seed.py", "scripts/make_checklist.py", "scripts/apply_checklist.py",
                     "scripts/ai_fill.py", "scripts/first_run_check.py"):
            self.assertNotIn(gone, expected)
            self.assertFalse((ROOT / gone).exists())
        raw = (ROOT / "assets/WB_DICT.csv").read_bytes()
        self.assertFalse(raw.startswith(b"\xef\xbb\xbf"))
        self.assertIn(b"\r\n", raw)
        rows = list(csv.reader(io.StringIO(raw.decode("gbk"))))
        self.assertEqual(rows[0], ["chinese", "english"])
        self.assertTrue(all(len(r) == 2 and r[0] and r[1] for r in rows[1:]))
        self.assertGreaterEqual(len(rows) - 1, 30)

    def test_atomic_write_encodes_before_open(self):
        p = self.d / "file.csv"; p.write_bytes(b"original")
        with self.assertRaises(UnicodeEncodeError):
            atomic_write(p, "😀".encode("gbk"))
        self.assertEqual(p.read_bytes(), b"original")
        atomic_write(p, b"new")
        self.assertEqual(p.read_bytes(), b"new")
        self.assertEqual(next(self.d.glob("file.csv.bak_*")).read_bytes(), b"original")

    def test_build_and_install(self):
        md = self.d / "package.md"
        r = subprocess.run([sys.executable, str(ROOT / "scripts/build_standalone.py"), "--skill", str(ROOT), "--out", str(md)], capture_output=True)
        self.assertEqual(r.returncode, 0, r.stderr.decode(errors="replace"))
        self.assertEqual(decode_package(md), {p: (ROOT / p).read_bytes() for p in FILES})
        dest = self.d / "installed"; install(md, dest)
        self.assertEqual((dest / "LICENSE").read_bytes(), (ROOT / "LICENSE").read_bytes())
        with self.assertRaises(FileExistsError):
            install(md, dest)
        text = md.read_text(encoding="utf-8")
        evil = self.d / "evil.md"
        evil.write_text(text.replace("\n@@FILE SKILL.md\n", "\n@@FILE ../outside.txt\n", 1), encoding="utf-8")
        with self.assertRaises(ValueError):
            install(evil, self.d / "evil_target")
        self.assertFalse((self.d / "evil_target").exists())
        tampered = re.sub(r'("sha256": ")[0-9a-f]{64}', r'\g<1>' + "0" * 64, text, count=1)
        evil.write_text(tampered, encoding="utf-8")
        with self.assertRaises(ValueError):
            decode_package(evil)

    def test_check_lisp_catches_multiline_string(self):
        src = (ROOT / "assets/WBTRANS.lsp").read_bytes()
        broken = self.d / "broken.lsp"
        self.assertIn(b'(princ "\\n', src)
        broken.write_bytes(src.replace(b'(princ "\\n', b'(princ "\n', 1))
        r = subprocess.run([sys.executable, str(ROOT / "scripts/check_lisp.py"), str(broken)], capture_output=True)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn(b"FAIL strings single-line", r.stdout)
        r = subprocess.run([sys.executable, str(ROOT / "scripts/check_lisp.py"), str(ROOT / "assets/WBTRANS.lsp")], capture_output=True)
        self.assertEqual(r.returncode, 0, r.stdout.decode(errors="replace"))
        self.assertIn(b"OK   strings single-line", r.stdout)

    def test_pairs_source_contract_static(self):
        src=(ROOT/"assets/WBTRANS.lsp").read_text(encoding="ascii")
        pairs=src.split("(defun WB-SavePairs ",1)[1].split("(WB-LoadLayerFilter)",1)[0]
        self.assertIn("WB-PairsFromRecords records",pairs)
        self.assertNotIn("WB-CollectOwned",pairs)
        self.assertNotIn("WB-EntByHandle",pairs)
        self.assertIn("WB-CommitCSV temp path",pairs)
        self.assertNotIn('(open path "w")',pairs)
        self.assertIn("WB-WritePairsTemp temp sorted",pairs)
        self.assertNotIn("WB-ListPairs",src)
        self.assertNotIn("(if lat (setq skiphs",src)
        self.assertIn("(eq isx :vlax-false)",src)
        self.assertIsNone(re.search(r"\b[A-Z][0-9]{3,}[A-Z][0-9]+-[A-Z][0-9]{4}",src))

    def test_lisp_static_only_two_commands(self):
        r = subprocess.run([sys.executable, str(ROOT / "scripts/check_lisp.py"), str(ROOT / "assets/WBTRANS.lsp")], capture_output=True)
        self.assertEqual(r.returncode, 0, r.stdout.decode(errors="replace"))
        src = (ROOT / "assets/WBTRANS.lsp").read_bytes()
        self.assertEqual(len(re.findall(rb"\(defun c:", src)), 2)
        cmds = set(re.findall(rb"\(defun (c:WB[A-Z]+)", src))
        self.assertEqual(cmds, {b"c:WBEXP", b"c:WBIMP"})
        for gone in (b"c:WBTRANS", b"c:WBONE", b"c:WBLAYER", b"c:WBLAYERALL", b"c:WBENOFF",
                     b"c:WBCOLOR", b"c:WBDICT", b"c:WBOPT", b"c:WBDIAG", b"c:WBWHY",
                     b"c:WBCHECK", b"c:WBGO", b"c:WBLIST"):
            self.assertNotIn(gone, src)
        self.assertIn(b"(defun WB-SavePairs", src)
        self.assertIn(b"(WB-SavePairs records)", src)
        self.assertIn(b'(write-line "chinese,english" fp)', src)
        for gone in (b"WB_MEMORY.csv", b"WB-MemLoad", b"WB-MemMerge"):
            self.assertNotIn(gone, src)


if __name__ == "__main__":
    unittest.main()
