# -*- coding: utf-8 -*-
"""Static checker for WBTRANS.lsp, with a real s-expression reader.

Checked, in order of how much pain each one caused:
  1. file must be pure ASCII          (the plugin once garbled itself)
  2. parens balanced                  (a stray ')' broke autoload)
  3. every called symbol defined      (getfile vs getfiled cost a round trip)
  4. local read before assignment     (WB-StripNumTail read an unset var,
                                       silently killing a whole match step)
  5. no string literal spans lines    (a raw newline inside quotes makes
                                       APPLOAD fail: malformed string on input)
"""
import re
import sys

PATH = sys.argv[1] if len(sys.argv) > 1 else "WBTRANS.lsp"

BUILTIN = set("""
vl-load-com princ strcat substr strlen ascii vl-string->list vl-string-translate
vl-string-search listp consp car cdr cadr caddr caar cdar cddr cadddr cons append
reverse length member assoc nth nthcdr foreach while repeat if cond progn setq
defun lambda and or not null equal eq atom numberp float abs min max open close
read-line write-line itoa atoi rtos angtof strcase getvar setvar getenv setenv
findfile vl-catch-all-apply vl-catch-all-error-p vlax-get-property vlax-invoke
vlax-variant-p vlax-variant-value vlax-3d-point vlax-for vlax-get-acad-object
vl-princ-to-string vl-filename-directory vlax-vla-object->ename vl-position
entget entmod entsel entdel entnext ssget sslength ssname ssadd command textbox
grtext getstring getint getreal getpoint getkword initget getfiled prompt print
princ terpri cos sin atan sqrt expt rem gcd mapcar apply vla-get vla-put vla-add
vla-item vla-delete vla-get-ActiveDocument vla-get-ModelSpace vla-get-Layouts
vla-get-Blocks vla-get-Count vla-get-Name vla-get-Block vla-get-IsXRef
vla-get-Layers vla-AddText vla-put-Layer vla-put-StyleName vla-put-Rotation
vla-put-Alignment vla-put-TextAlignmentPoint vla-put-Color list quote T nil subst
type boundp vl-consp vlax-ename->vla-object
entmake entmakex entmod entupd tblsearch vl-catch-all-error-message vlax-erased-p
numberp zerop fix floatp stringp listp sssetfirst vl-string-subst
vla-get-ObjectID vlax-get chr vl-list->string regapp vl-remove-if vl-remove-if-not
vlax-for vlax-safearray->list vl-file-delete vl-file-rename vl-filename-mktemp vl-filename-base vlax-method-applicable-p distof wcmatch
""".split())


def strip_comments(src):
    out, i, n, instr = [], 0, len(src), False
    while i < n:
        c = src[i]
        if instr:
            out.append(c)
            if c == "\\" and i + 1 < n:
                out.append(src[i + 1])
                i += 2
                continue
            if c == '"':
                instr = False
            i += 1
            continue
        if c == '"':
            instr = True
            out.append(c)
            i += 1
            continue
        if c == ";":
            j = src.find("\n", i)
            if j < 0:
                break
            i = j
            continue
        out.append(c)
        i += 1
    return "".join(out)


def paren_depth(src):
    depth, line, errs, instr, i, n = 0, 1, [], False, 0, len(src)
    while i < n:
        c = src[i]
        if c == "\n":
            line += 1
        if instr:
            if c == "\\":
                i += 2
                continue
            if c == '"':
                instr = False
            i += 1
            continue
        if c == '"':
            instr = True
            i += 1
            continue
        if c == ";":
            j = src.find("\n", i)
            if j < 0:
                break
            i = j
            continue
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth < 0:
                errs.append(line)
        i += 1
    return depth, errs


def multiline_strings(src):
    """Return [(line, text), ...] for string literals containing a raw newline.

    AutoLISP strings are single-line: a line break is written as \\n / \\r.
    A literal newline inside quotes makes APPLOAD reject the whole file with
    "malformed string on input", which the paren/ASCII checks cannot see.
    """
    bad, i, n, instr, line, start, startline = [], 0, len(src), False, 1, 0, 1
    while i < n:
        c = src[i]
        if instr:
            if c == "\\":
                i += 2
                continue
            if c == '"':
                if "\n" in src[start:i + 1]:
                    bad.append((startline, src[start:i + 1].strip()[:70]))
                instr = False
            elif c == "\n":
                line += 1
            i += 1
            continue
        if c == ";":
            j = src.find("\n", i)
            if j < 0:
                break
            i = j
            continue
        if c == '"':
            instr = True
            start, startline = i, line
        elif c == "\n":
            line += 1
        i += 1
    return bad


# ---------------------------------------------------------------- reader
class Str(str):
    """A string literal, kept distinct so it is never treated as a symbol."""


def tokenize(src):
    toks, i, n = [], 0, len(src)
    while i < n:
        c = src[i]
        if c in " \t\r\n":
            i += 1
            continue
        if c == '"':
            j = i + 1
            buf = []
            while j < n:
                if src[j] == "\\" and j + 1 < n:
                    buf.append(src[j + 1])
                    j += 2
                    continue
                if src[j] == '"':
                    break
                buf.append(src[j])
                j += 1
            toks.append(("str", "".join(buf)))
            i = j + 1
            continue
        if c == "(":
            toks.append(("(", None))
            i += 1
            continue
        if c == ")":
            toks.append((")", None))
            i += 1
            continue
        if c == "'":
            toks.append(("quote", None))
            i += 1
            continue
        j = i
        while j < n and src[j] not in ' \t\r\n()";':
            j += 1
        toks.append(("sym", src[i:j]))
        i = j
    return toks


def read(toks, pos=0):
    """Return (form, next_pos). form is a list or ('sym'|'str', text)."""
    kind, val = toks[pos]
    if kind == "(":
        out, pos = [], pos + 1
        while pos < len(toks) and toks[pos][0] != ")":
            f, pos = read(toks, pos)
            out.append(f)
        return out, pos + 1
    if kind == "quote":
        f, pos = read(toks, pos + 1)
        return ["quote", f], pos
    if kind == "str":
        return Str(val), pos + 1
    return val, pos + 1


def walk(form, quoted=False):
    """Yield every sub-form, but never descend into quoted data."""
    if isinstance(form, list):
        if form and is_sym(form[0]) and form[0] == "quote":
            return
        yield form
        for sub in form:
            for x in walk(sub, quoted):
                yield x


def is_sym(f):
    return isinstance(f, str) and not isinstance(f, Str)


def head(f):
    return f[0] if isinstance(f, list) and f and is_sym(f[0]) else None


def assigned_names(body):
    """Set of names that get a value: setq targets and loop variables."""
    names = set()
    for f in walk(body):
        h = head(f)
        if h == "setq":
            # (setq a v1 b v2 ...) - pairs of target/value
            args = f[1:]
            idx = 0
            while idx < len(args):
                if is_sym(args[idx]):
                    names.add(args[idx])
                idx += 2
        elif h in ("foreach", "vlax-for"):
            if len(f) > 1 and is_sym(f[1]):
                names.add(f[1])
    return names


PROTECTED = ("t", "nil", "pi")


def protected_hits(forms):
    """Names a function must never assign: t / nil / pi are constants.

    (setq t 3) does not fail softly - AutoCAD raises
    "; error: the object to bind is invalid: T" and the command stops dead,
    which is exactly how WB-AutoLayers broke a whole WBGO run.
    """
    bad = []
    for f in walk(forms):
        h = head(f)
        if h == "setq":
            args = f[1:]
            for idx in range(0, len(args) - 1, 2):
                if is_sym(args[idx]) and args[idx].lower() in PROTECTED:
                    bad.append("setq " + args[idx])
        elif h in ("foreach", "vlax-for"):
            if len(f) > 1 and is_sym(f[1]) and f[1].lower() in PROTECTED:
                bad.append(h + " " + f[1])
    for name, params, locals_, body in classify_defuns(forms):
        for v in list(params) + list(locals_):
            if v.lower() in PROTECTED:
                bad.append("{} binds {}".format(name, v))
    return bad


def classify_defuns(forms):
    out = []
    for f in forms:
        if head(f) == "defun" and len(f) >= 3:
            name = f[1]
            args = f[2]
            params, locals_ = [], []
            if isinstance(args, list):
                params = [a for a in args if is_sym(a)]
            else:
                # (defun name (a b / c d) ...) is parsed as a list already
                params = []
            # split on the "/" marker which reads as a symbol
            if "/" in params:
                k = params.index("/")
                locals_ = params[k + 1:]
                params = params[:k]
            body = f[3] if len(f) > 3 else []
            out.append((name, params, locals_, body))
    return out


def main():
    raw = open(PATH, "rb").read()
    try:
        src = raw.decode("ascii")
    except UnicodeDecodeError:
        bad = [i + 1 for i, l in enumerate(raw.split(b"\n")) if any(b > 127 for b in l)]
        print("FAIL pure ASCII: non-ascii on lines", bad[:10])
        return 1
    print("OK   pure ASCII            ({} bytes)".format(len(src)))

    depth, errs = paren_depth(src)
    ok = depth == 0 and not errs
    print("{} paren balance          depth={} extra-close-lines={}".format(
        "OK  " if ok else "FAIL", depth, errs[:5]))

    multi = multiline_strings(src)
    print("{} strings single-line    {}".format(
        "OK  " if not multi else "FAIL",
        "(none span lines)" if not multi else multi[:5]))

    code = strip_comments(src)
    forms, pos = [], 0
    toks = tokenize(code)
    while pos < len(toks):
        f, pos = read(toks, pos)
        forms.append(f)

    defined = set()
    for f in forms:
        if head(f) == "defun" and len(f) > 1 and is_sym(f[1]):
            defined.add(f[1])

    # collect calls, skipping places where a list head is an expression,
    # not a function name:  defun arg lists and cond clause tests
    arglists = set()
    for f in walk(forms):
        if head(f) == "defun" and len(f) > 2 and isinstance(f[2], list):
            arglists.add(id(f[2]))
        if head(f) == "cond":
            for clause in f[1:]:
                if isinstance(clause, list) and clause:
                    arglists.add(id(clause))

    called = set()
    for f in walk(forms):
        if id(f) in arglists:
            continue
        h = head(f)
        if h:
            called.add(h)
    # a leading number or a bare variable in head position is data, not a call
    def looks_like_call(sym):
        if sym in BUILTIN or sym in defined:
            return True
        return bool(re.fullmatch(r"[A-Za-z][A-Za-z0-9_:\->?*<>=+/%]*", sym))

    unknown = sorted(c for c in called
                     if looks_like_call(c) and c not in defined and c not in BUILTIN)
    print("{} undefined calls        {}".format(
        "OK  " if not unknown else "FAIL", unknown if unknown else "(none)"))

    problems = []
    for name, params, locals_, body in classify_defuns(forms):
        assigned = assigned_names(body)
        for v in locals_:
            if v in assigned:
                continue
            if re.search(r"(?<![A-Za-z0-9_:\-])" + re.escape(v) + r"(?![A-Za-z0-9_:\-])",
                         str(body)):
                problems.append((name, v))
    if problems:
        print("FAIL local read before assignment")
        for n, v in problems:
            print("       {} : '{}' is used but never assigned".format(n, v))
    else:
        print("OK   all locals assigned  ({} functions)".format(len(defined)))

    prot = protected_hits(forms)
    print("{} protected symbols      {}".format(
        "OK  " if not prot else "FAIL", prot if prot else "(t / nil / pi untouched)"))

    print("\ncommands:", sorted(d for d in defined if d.lower().startswith("c:")))
    return 0 if (ok and not problems and not unknown and not prot and not multi) else 1


if __name__ == "__main__":
    sys.exit(main())
