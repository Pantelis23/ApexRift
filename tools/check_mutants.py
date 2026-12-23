#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Every mutation anchor must match its target file exactly once.

A sed -i pattern (the run_case campaigns) must match exactly as many lines as it is pinned to:
one, or the N its `# lines: N` declares, because sed edits every line it matches. A python
edit's anchor may match more than once only when the edit replaces every match.
Every campaign must contribute at least one checked anchor, or be named in NO_ANCHORS with
the reason it has none.

WHY. The scripts apply a mutant with `text.replace(old, new, 1)`, which takes the FIRST
match. An anchor that matches twice therefore mutates whichever copy comes first in the
file -- and adding a function EARLIER in that file silently moves the mutant somewhere it
was never about. That is not hypothetical: adding bn_add to crypto/bignum.kr for P-256 moved
two long-standing mutants off bn_dbl_mod, and they came back reported as survivors. They
were not survivors; they were pointing at the wrong code.

The campaigns now refuse an ambiguous anchor at runtime, but a campaign takes half an hour
and this takes a second, so drift is caught between runs instead of during one.

REPORTS WHAT IT COULD NOT PARSE. A checker that quietly skips what it does not understand
is worse than no checker -- it reports success over the part it read. Unparsed invocations
are counted and printed, and they fail the run.

Paths resolve relative to THIS FILE: CI runs the gate from the repository root.

DO NOT RUN THIS WHILE A CAMPAIGN IS RUNNING. The campaigns mutate their target files in
place and restore them at the end, so a check that lands mid-run reads a mutated file and
reports an anchor that "matches 0 times". That is the checker being right about the file in
front of it and wrong about the tree. There is no reliable way to tell a campaign's edit
from an honest one, so this is a note rather than a guard.
"""
import ast
import glob
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# Two invocation shapes exist in this tree:
#   mutate "name" target.kr 'old' 'new'      (rsa, p256 -- more than one target file)
#   mutate "name" 'old' 'new'                (the rest -- one target, held in F=)
# Single quotes cannot nest in bash, so ' delimits the anchors unambiguously.
CALL4 = re.compile(
    # The target may be a .sh too (mutate_phobs.sh's W28 mutants of
    # tools/image-slots.sh and tools/begonia-swap.sh); an unparsed call FAILs.
    r"^[ \t]*mutate\s+\"([^\"]*)\"\s*\\?\s*\n?\s*([\w./-]+\.(?:kr|sh))\s*\\?\s*\n?\s*"
    r"'((?:[^']|\n)*?)'\s*\\?\s*\n?\s*'((?:[^']|\n)*?)'",
    re.M)
# mutate "name" target.kr 'old' 'new' 'old2' 'new2'  -- mutate_phobs.sh's two-edit form,
# for a mutant that MOVES a line (delete it here, insert it there) when the span between
# the two places cannot be one single-quoted anchor. Matched at the end of a CALL4 match
# (never searched on its own, so it cannot backtrack across the file), and both anchors
# are checked: a checker that read only the first would report success over the half it
# skipped.
SECOND_PAIR = re.compile(r"[ \t]*\\?[ \t]*\n?[ \t]*'([^']*)'[ \t]*\\?[ \t]*\n?[ \t]*'([^']*)'")
CALL3 = re.compile(
    r"^[ \t]*mutate\s+\"([^\"]*)\"\s*\\?\s*\n?\s*"
    r"'((?:[^']|\n)*?)'\s*\\?\s*\n?\s*'((?:[^']|\n)*?)'",
    re.M)
# mutate "$F" "name" 'old' 'new'  -- x25519 passes the target as the first argument, by
# variable, because it mutates two files.
CALLV = re.compile(
    r"^[ \t]*mutate\s+\"\$(\w+)\"\s+\"([^\"]*)\"\s*\\?\s*\n?\s*"
    r"'((?:[^']|\n)*?)'\s*\\?\s*\n?\s*'((?:[^']|\n)*?)'",
    re.M)
# An anchor containing an apostrophe cannot be single-quoted in bash, so a few are written
# with double quotes instead. Both forms are real; parsing only one of them would put the
# checker back in the position it exists to prevent -- reporting success over the part it
# happened to read.
CALL3DQ = re.compile(
    r"^[ \t]*mutate\s+\"([^\"]*)\"\s*\\?\s*\n?\s*"
    r"\"((?:[^\"]|\n)*?)\"\s*\\?\s*\n?\s*\"((?:[^\"]|\n)*?)\"",
    re.M)
# mutate <how> "$VAR" "name" 'old' 'new'  -- mutate_health.sh, whose first argument says
# WHICH check must kill the mutant (hltest|order|handset|desktop) and whose second names the
# target by variable. Neither shape above matches it, and the declared-invocation count
# below did not count it either, so all 151 of that campaign's anchors went unread: three
# had drifted into no-ops (found by a full campaign run on 2026-11-24, not by this checker).
CALLK = re.compile(
    r"^[ \t]*mutate\s+(\w+)\s+\"\$(\w+)\"\s+\"([^\"]*)\"\s*\\?\s*\n?\s*"
    r"'((?:[^']|\n)*?)'\s*\\?\s*\n?\s*'((?:[^']|\n)*?)'",
    re.M)
# Its targets are not all .kr (SW is tools/begonia-swap.sh), so a kinded call resolves its
# variable against any $DIR/ assignment -- only names a kinded call actually uses are looked
# up, so a scratch directory variable can never become a target.
# Campaigns whose mutant names start with an id ("T5 [w30] ...").
ID_CAMPAIGNS = ("mutate_phobs.sh",)
KVAR = re.compile(r'^(\w+)="\$DIR/([^"]+)"', re.M)
# The single-target scripts name it in a variable at the top; which variable varies.
FVAR = re.compile(r'^(?:F|SRC)="\$DIR/(.*?)"', re.M)
# Any `NAME="$DIR/path.kr"` assignment, so a target passed by variable can be resolved.
ANYVAR = re.compile(r'^(\w+)="\$DIR/([^"]*\.kr)"', re.M)
# tools/mutate_ui.sh mutates more than .kr: test.sh, .strokes sources, docs, bash tools. Its
# targets are named F_<something>, so a second pattern takes any extension for an F_ name
# only. Widening ANYVAR itself would also catch scratch paths such as UW="$DIR/.uihost" and
# resolve an anchor against a directory.
FANYVAR = re.compile(r'^(F_\w+)="\$DIR/([^"]+)"', re.M)
# SHELL WORDS, READ THE WAY BASH READS THEM. The patterns above find a call and decide its
# shape; the anchor itself is taken from words(), because a lazy '...' pattern stops at the
# first quote of a '"'"' or '\'' splice and checks only the prefix before it (mutate_el0_iso
# M7 lost the four lines it is about that way, and mutate_phobs TW48 its last line).
# words() joins adjacent quoted pieces, removes backslash-newline continuations, and marks a
# word that holds an expansion it cannot know ($x inside "..." or bare) as unreadable.
class Word(str):
    var = None          # NAME when the word is exactly $NAME, ${NAME} or "$NAME"
    dyn = False         # an expansion the checker cannot resolve


def words(text, pos):
    """The words of the simple command starting at text[pos], and where it ends."""
    out, cur, have, dyn, var, i, n = [], [], False, False, None, pos, len(text)

    def flush():
        nonlocal cur, have, dyn, var
        if have:
            w = Word("".join(cur)); w.dyn = dyn; w.var = var
            out.append(w)
        cur, have, dyn, var = [], False, False, None

    def dollar(j, quoted):
        # $NAME / ${NAME}: a whole word that is only this is a variable reference.
        nonlocal dyn, var
        m = re.compile(r"\$(?:\{(\w+)\}|(\w+))").match(text, j)
        if m and not cur:
            end = m.end() + (1 if quoted else 0)
            whole = end >= n or text[end] in " \t\n;|&)"
            if whole and (not quoted or text[m.end()] == '"'):
                var = m.group(1) or m.group(2)
        dyn = True
        return (m.end() if m else j + 1)

    while i < n:
        c = text[i]
        if c == "\\" and i + 1 < n and text[i + 1] == "\n":
            i += 2; continue                       # continuation
        if c in " \t":
            flush(); i += 1; continue
        if c in "\n;&|<>)":
            break
        if c == "#" and not have:
            while i < n and text[i] != "\n":
                i += 1
            break
        have = True
        if c == "'":
            k = text.find("'", i + 1)
            if k < 0:
                return None, n
            cur.append(text[i + 1:k]); i = k + 1
        elif c == '"':
            i += 1
            while i < n and text[i] != '"':
                d = text[i]
                if d == "\\" and i + 1 < n and text[i + 1] in '"\\$`\n':
                    if text[i + 1] != "\n":
                        cur.append(text[i + 1])
                    i += 2
                elif d == "$":
                    i = dollar(i, True)
                elif d == "`":
                    dyn = True; i += 1
                else:
                    cur.append(d); i += 1
            if i >= n:
                return None, n
            i += 1
        elif c == "\\":
            cur.append(text[i + 1:i + 2]); i += 2
        elif c == "$":
            i = dollar(i, False)
        elif c == "`":
            dyn = True; i += 1
        else:
            cur.append(c); i += 1
    flush()
    return out, i


# Any `NAME=path.ext`, `NAME="path.ext"` or `NAME="$DIR/path.ext"` assignment: a target
# passed by variable. Only names a call actually passes are looked up, and the path must be
# a FILE, so a scratch directory (UW="$DIR/.uihost") can never become a target.
PATHVAR = re.compile(r'^(\w+)=("?)(?:\$DIR/)?([\w./-]+\.\w+)\2[ \t]*(?:#.*)?$', re.M)


def path_vars(text):
    out = {}
    for k, _, v in PATHVAR.findall(text):
        f = os.path.join(ROOT, v)
        if os.path.isfile(f):
            out[k] = f
    return out


# CAMPAIGNS WHOSE PATCHER IS NOT `mutate`. Each entry names the patcher functions, which of
# their arguments is the target (an index, or the variable every call uses) and which is the
# anchor, and the line the function must still contain: a signature that moves turns the
# table stale, and a stale table is a FAIL, not a silent misread. Before 2026-12-15 none of
# these 55 anchors was read; a full mutate_preempt run on the SP1 merge found P6 and P8
# patching nothing (SP1 B6 had rewritten the code under them).
#   run_expect_survive is mutate_el0_iso's `run` with a different verdict.
#   mutate_arxsvc_a64's patcher turns a literal \n in the anchor into a newline.
#   mutate_arxsig's `mut` takes the target as a path relative to the repository.
#   mutate_chain's mutate_der patches der.kr next to `mutate`'s chain.kr; its ten calls went
#   unread until a function that patches with an argument became a FAIL unless listed here.
PATCHERS = {
    "mutate_preempt.sh": ({"run": (1, 2)}, 'local name="$1" file="$2" old="$3"', False),
    "mutate_el0_iso.sh": ({"run": (1, 2), "run_expect_survive": (1, 2)},
                          'local name="$1" file="$2" old="$3"', False),
    "mutate_pwrap.sh": ({"run": ("F", 1)}, 'local name="$1" old="$2"', False),
    "mutate_ufs_window.sh": ({"run": ("F", 1)}, 'local name="$1" old="$2" expect="$3"', False),
    "mutate_arxsvc_a64.sh": ({"run": ("F", 1)}, 'local name="$1" old="$2" new="$3" want="$4"', True),
    "mutate_arxsig.sh": ({"mut": (1, 2)}, 'local name="$1" file="$2" old="$3" new="$4"', False),
    "mutate_chain.sh": ({"mutate_der": ("F2", 1)}, 'local name="$1" old="$2" new="$3"', False),
}

# sed -i 's<d>PATTERN<d>REPLACEMENT<d>[g]' FILE -- the run_case campaigns' mutants. A BRE is
# converted only when it is a literal with ^, $, . and * at most; anything else is UNPARSED.
# Every `sed` word is read with words(), and it is an edit when any option word says so: a
# short cluster holding i (-i, -ni, -i.bak, and -i'' which bash reads as -i) or --in-place*.
# A regex over the raw line cannot know where a quoted script ends, so before 2026-12-15
# `sed -e 's/../../' -i "$F"` and `sed -i'' ...` passed with a pattern that matched nothing.
# The command word may be a path (/bin/sed) or a variable ($SED, ${GNU_SED}): the latter's edits are UNPARSED,
# since nothing here knows what the variable runs.
SEDWORD = re.compile(r"(?<![\w./$-])(?:(?:[\w.-]*/)+sed|sed|(\$\{?\w*[Ss][Ee][Dd]\w*\}?))(?=[ \t])")


def sed_edits(ws):
    """True when the words of a sed command make it edit a file in place, None when an option
    word is an expansion nobody can read."""
    skip = False
    for k, w in enumerate(ws[1:], 1):
        if skip:
            skip = False; continue
        if w in ("-e", "-f", "-l", "--expression", "--file", "--line-length"):
            skip = True; continue
        if w.startswith("--in-place"):
            return True
        if w.startswith("-") and not w.startswith("--"):
            if w.dyn:
                return None
            if "i" in w[1:].split("=")[0] and re.match(r"-[A-Za-z]*i", w):
                return True
        elif w.var and k < len(ws) - 1:
            return None                       # $OPTS before the last word may carry -i; the last is the file
    return False
# A sed edits every line its pattern matches, so each one's line count is pinned: exactly 1,
# or the N a trailing `# lines: N` declares. A count that moves is a FAIL either way -- one
# of two intended lines reworded (half the fault gone), or a new line elsewhere caught too.
SEDLINES = re.compile(r"#[ \t]*lines:[ \t]*(\d+)[ \t]*$")
# Edit forms nothing here reads. Each is UNPARSED wherever it appears outside an anchor or a
# heredoc body, rather than passing because the campaign has other anchors.
OTHER_EDITS = re.compile(r"\bperl\b[^\n]*[ \t]-\w*i|\bpython3[ \t]+-c\b|\bed[ \t]+-s\b")
# python3 -c is an edit only when its script writes a file; the others always edit.
WRITES = re.compile(r"\.write(?:_text|_bytes)?\(|open\([^)]*['\"][wa]b?['\"]")
# sed -i lines that are not mutants (mutate_ui's prefreeze rewrites the font record).
SED_NOT_MUTANTS = (("mutate_ui.sh", "sed -i -e 's/^approved: .*$/approved: none/' \\"),)


def bre_to_re(pat, delim):
    out, i = [], 0
    while i < len(pat):
        c = pat[i]
        if c == "\\":
            d = pat[i + 1:i + 2]
            if d == delim or d in r".*[]^$\/&":
                out.append(re.escape(d)); i += 2; continue
            return None                      # \( \| \{ \1 \n ...: not a literal
        if c == "^" and i == 0:
            out.append("^")
        elif c == "$" and i == len(pat) - 1:
            out.append("$")
        elif c == ".":
            out.append(".")
        elif c == "*" and i > 0:
            out.append("*")
        elif c in "[":
            return None
        else:
            out.append(re.escape(c))
        i += 1
    return "".join(out)


def sed_anchor(ws):
    """(regex, target) from a `sed -i 's...' FILE` call's words, or None."""
    if len(ws) != 4 or ws[1] != "-i" or ws[2].dyn or not ws[2].startswith("s") or len(ws[2]) < 2:
        return None
    e = ws[2]; d = e[1]
    parts, cur, i = [], [], 2
    while i < len(e):
        if e[i] == "\\" and i + 1 < len(e):
            cur.append(e[i:i + 2]); i += 2; continue
        if e[i] == d:
            parts.append("".join(cur)); cur = []; i += 1; continue
        cur.append(e[i]); i += 1
    if len(parts) != 2 or "".join(cur) not in ("", "g"):
        return None
    rx = bre_to_re(parts[0], d)
    return (rx, ws[3]) if rx else None


# python3 - [FILE] <<'TAG' ... TAG with a CONSTANT old -- the run_case campaigns' other form.
# Read with ast: `old = '...'` (old, old2, ...), and `for old, new in (('..', '..'), ...)`.
# The target is `p = 'path'` or sys.argv[1]: the first argument of the python3 line, or, for
# a heredoc fed to a shell function (mutate_begonia_journal's `batch "..." "..." <<'PY'`), of
# the `python3 -` line in that function's body. A body whose old is not a constant is a
# patcher (its anchors come from the calls), not a mutant.
HEREDOC = re.compile(r"^(.*)<<(-?)[ \t]*(['\"]?)(\w+)\3.*\n", re.M)


def heredoc_feed(text, line):
    """The words after `python3 -` (or `python3`) that read this heredoc, or None."""
    m = re.search(r"\bpython3 -(.*?)<<", line)
    if m:
        return m.group(1)
    if re.search(r"\bpython3[ \t]*<<", line):
        return ""                                   # the heredoc IS the script, no argv
    f = re.match(r"[ \t]*(\w+)\b", line)
    if not f:
        return None
    b = function_body(text, f.group(1))
    if b is None:
        return None
    m = re.search(r"\bpython3 -([^<\n]*?)(?:\|\||$)", b, re.M)
    return m.group(1) if m else None


def function_body(text, fname):
    """The body of `fname () {` ... `}` (a multi-line definition), or None."""
    b = re.search(r"^%s ?\(\) ?\{[^\n}]*\n((?:.*\n)*?)\}$" % re.escape(fname), text, re.M)
    return b.group(1) if b else None


def enclosing_function(text, pos):
    """The name and start of the multi-line function definition holding text[pos], or None."""
    best = None
    for m in re.finditer(r"^(\w+) ?\(\) ?\{[^\n}]*$", text[:pos], re.M):
        best = m
    if not best:
        return None, 0
    end = re.compile(r"^\}$", re.M).search(text, best.end())
    if end and end.start() > pos:
        return best.group(1), best.start()
    return None, 0


def heredoc_anchors(body):
    """Read a python edit: (anchors, status). anchors is [(label, text, how, path)], how being
    exact or all, path ("lit", str) or ("argv", n). status: ok, none (no edit of a file read
    here), patcher (the anchor comes from argv or the environment), unparsable, unreadable.

    The anchor is whatever the edit USES: the first argument of s.count(X) or s.replace(X, ..)
    on a string read from a file, resolved to a constant whatever the variable is called
    (mutate_ui's r2 and mutant 45 call theirs `a`). It may match more than once only when
    every replace of it replaces every match (no count argument) and nothing asserts or
    counts it: a replace(X, Y, 1) of a twice-matching X edits whichever copy comes first."""
    try:
        tree = ast.parse(body)
    except SyntaxError:
        return [], "unparsable"
    consts, dyn, vals = {}, set(), {}

    argv = set()                       # names bound from sys.argv or the environment

    def bind(t, v):
        if not isinstance(t, ast.Name):
            return
        vals.setdefault(t.id, []).append(v)
        if isinstance(v, ast.Constant) and isinstance(v.value, str):
            consts.setdefault(t.id, []).append(v.value)
        else:
            dyn.add(t.id)
            if re.search(r"\bsys\.argv\b|\bos\.environ\b", ast.unparse(v)):
                argv.add(t.id)

    for node in ast.walk(tree):
        if isinstance(node, ast.Assign) and len(node.targets) == 1:
            t, v = node.targets[0], node.value
            if isinstance(t, ast.Tuple) and isinstance(v, ast.Tuple) and len(t.elts) == len(v.elts):
                for a, b in zip(t.elts, v.elts):
                    bind(a, b)
            elif isinstance(t, ast.Tuple):
                for a in t.elts:
                    if isinstance(a, ast.Name):
                        dyn.add(a.id)
                        if re.search(r"\bsys\.argv\b|\bos\.environ\b", ast.unparse(v)):
                            argv.add(a.id)
            else:
                bind(t, v)
        if isinstance(node, ast.For) and isinstance(node.target, ast.Tuple) \
                and isinstance(node.iter, (ast.Tuple, ast.List)):
            for k, a in enumerate(node.target.elts):
                if not isinstance(a, ast.Name):
                    continue
                for e in node.iter.elts:
                    if isinstance(e, ast.Tuple) and len(e.elts) > k and isinstance(e.elts[k], ast.Constant) \
                            and isinstance(e.elts[k].value, str):
                        consts.setdefault(a.id, []).append(e.elts[k].value)
                    else:
                        dyn.add(a.id)

    def where(expr, depth=0):
        """("lit", path) / ("argv", n) for the file an expression names, or None."""
        if depth > 4 or expr is None:
            return None
        if isinstance(expr, ast.Constant) and isinstance(expr.value, str):
            return ("lit", expr.value)
        if isinstance(expr, ast.Subscript) and ast.unparse(expr.value) == "sys.argv" \
                and isinstance(expr.slice, ast.Constant):
            return ("argv", expr.slice.value)
        if isinstance(expr, ast.Name):
            for v in vals.get(expr.id, []):
                w = where(v, depth + 1)
                if w:
                    return w
            return None
        if isinstance(expr, ast.Call) and ast.unparse(expr.func) in ("pathlib.Path", "Path") and expr.args:
            return where(expr.args[0], depth + 1)
        return None

    content = {}                       # name -> where() of the file it was read from
    for _ in range(4):
        for name, v in [(n, v) for n, vs in vals.items() for v in vs]:
            if name in content or not isinstance(v, ast.Call) or not isinstance(v.func, ast.Attribute):
                continue
            f = v.func
            if f.attr == "read" and isinstance(f.value, ast.Call) and ast.unparse(f.value.func) in ("open", "io.open") \
                    and f.value.args:
                content[name] = where(f.value.args[0])
            elif f.attr == "read_text":
                content[name] = where(f.value)
            elif f.attr == "replace" and isinstance(f.value, ast.Name) and f.value.id in content:
                content[name] = content[f.value.id]

    uses = {}                          # (var-or-literal key) -> [how-list, path, texts]
    patcher = unreadable = False
    asserted = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Compare) and isinstance(node.left, ast.Call) \
                and isinstance(node.left.func, ast.Attribute) and node.left.func.attr == "count" \
                and node.left.args:
            asserted.add(ast.unparse(node.left.args[0]))
    def read_of(e):
        """where() of the file a receiver holds: a name read from one, or the read itself."""
        if isinstance(e, ast.Name):
            return content.get(e.id, False)
        if isinstance(e, ast.Call) and isinstance(e.func, ast.Attribute):
            f = e.func
            if f.attr == "read" and isinstance(f.value, ast.Call) \
                    and ast.unparse(f.value.func) in ("open", "io.open") and f.value.args:
                return where(f.value.args[0])
            if f.attr == "read_text":
                return where(f.value)
        return False

    for node in ast.walk(tree):
        if not (isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute)
                and node.func.attr in ("count", "replace") and node.args):
            continue
        src = read_of(node.func.value)
        if src is False:
            continue
        a = node.args[0]
        key = ast.unparse(a)
        if isinstance(a, ast.Constant) and isinstance(a.value, str):
            texts = [a.value]
        elif isinstance(a, ast.Name) and a.id in consts and a.id not in dyn:
            texts = consts[a.id]
        elif isinstance(a, ast.Name) and a.id in argv or \
                isinstance(a, ast.Subscript) and re.search(r"\bsys\.argv\b|\bos\.environ\b", ast.unparse(a)):
            # a count alone only reads (mutate_health's cut_heredoc); a replace patches
            patcher = patcher or node.func.attr == "replace"
            continue
        else:
            unreadable = True
            continue
        u = uses.setdefault(key, [[], src, texts])
        if node.func.attr == "count" or len(node.args) > 2 or key in asserted:
            u[0].append("exact")
        else:
            u[0].append("all")
    if patcher:
        return [], "patcher"
    if unreadable:
        return [], "unreadable"
    if not uses:
        # It writes, yet nothing above read an anchor (L[L.index(..)] = .., re.sub, a `with open()`
        # read, slicing): an anchor from argv or the environment is a patcher, anything else an
        # edit this file cannot read. Neither may pass as "no edit here".
        if WRITES.search(body):
            return [], ("patcher" if re.search(r"\bsys\.argv\b|\bos\.environ\b", body) else "unreadable")
        return [], "none"
    out = []
    for key, (hows, path, texts) in uses.items():
        how = "all" if hows and all(h == "all" for h in hows) else "exact"
        for t in texts:
            out.append((key[:30], t, how, path))
    return out, "ok"


# PYTHON EDITS THAT ARE NOT MUTANTS, by (campaign, enclosing function), with the reason. They
# write files but have no anchor to check here; anything else whose anchor cannot be read is
# UNPARSED, and an entry that no longer matches an edit is a FAIL.
NOT_ANCHORED = {
    # (campaign, function): (how many of its python edits are exempt, why)
    ("mutate_ui.sh", "x7"): (1, "rewrites every CRLF of a copy of the fixture (variant a) or appends "
                                "one (b); the step itself fails when a variant changed nothing (cmp)"),
    ("mutate_ui.sh", "f3_45"): (1, "writes the scratch H1.6 pins; it exits 1 unless each pin line reads "
                                   "`unset` exactly once or already holds a 16-hex pin"),
    ("mutate_ui.sh", "mutate_prefreeze_fontmd"): (1, "its anchor is a line of the PRE-FREEZE record, which "
                                                     "exists only after prefreeze (itself checked: 8 unset "
                                                     "pins); its caller counts the line with grep -cxF first "
                                                     "and reports NO-OP, not a kill, when it is gone"),
    ("mutate_health.sh", "cut_heredoc"): (1, "copies one of test.sh's heredoc readers out to a file; it "
                                             "mutates nothing"),
    ("mutate_tlsconn.sh", "live_chain"): (1, "writes the live-chain script it serves; it mutates nothing"),
}


# CAMPAIGNS WHOSE TARGET MOVES BETWEEN CALLS. Their `mutate` patches whatever file one variable
# names at the moment of the call, and the script reassigns it between groups of mutants
# (mutate_crc32c.sh: F="$FX" ... F="$F0"; mutate_fsck.sh: TGT="$A" ... TGT="$F"). Each 3-argument
# call is resolved against the LAST top-level assignment of that variable above it, so a mutant
# is checked against the file it really patches, not the first one the script names.
CURRENT_TARGET = {
    "mutate_crc32c.sh": "F",
    "mutate_fsck.sh": "TGT",
}
CURVAR = r'^%s="([^"]*)"[ \t]*(?:#.*)?$'

# CAMPAIGNS WHOSE ANCHOR IS A REGULAR EXPRESSION. mutate_fsck.sh patches with
# re.subn(OLD, NEW, text) and asserts the number of matches equals its 4th argument (1 when
# absent), so its anchors are checked the same way: Python's re, the declared count. Its 5th
# argument is the pin; any further words are more (regex, replacement) pairs of the same mutant
# (a MOVE), each of which must match exactly once, and each is checked as an anchor of its own.
REGEX_CAMPAIGNS = ("mutate_fsck.sh",)

# THE ENVIRONMENT-ANCHORED INLINE EDIT: `OLD='...' NEW='...' python3 - FILE <<'PY'` at top level,
# whose script asserts s.count(OLD) == 1 and replaces it (mutate_crc32c.sh's Q1, the crcbench
# empty-loop mutant). The command can span many lines (the anchor is multi-line), so it is read
# from the nearest line above the heredoc that starts with OLD=, and only when bash's words from
# there run without a break up to the heredoc's own `<<`.
ENVEDIT = re.compile(r"^[ \t]*OLD='", re.M)


def env_edit(text, hd_start, hd_line_end):
    """(anchor, target word) of an environment-anchored inline edit whose heredoc line ends at
    hd_line_end, or None."""
    cands = [m.start() for m in ENVEDIT.finditer(text, 0, hd_start + 1)]
    if not cands:
        return None
    start = cands[-1]
    ws, end = words(text, start)
    lt = text.find("<<", hd_start, hd_line_end)
    if ws is None or lt < 0 or text[end:lt].strip() != "":
        return None
    env = {}
    i = 0
    while i < len(ws) and re.match(r"^\w+=", ws[i]):
        k, v = ws[i].split("=", 1)
        if ws[i].dyn:
            return None
        env[k] = v
        i += 1
    rest = ws[i:]
    if "OLD" not in env or len(rest) != 3 or rest[0] != "python3" or rest[1] != "-":
        return None
    return env["OLD"], rest[2]


# EVERY CAMPAIGN IS READ. A campaign that contributes no checked anchor is either a shape this
# file does not parse -- the hole all of the above came through -- or one with no anchor to
# check, and the second kind is named here with its reason. A name here that does contribute,
# or that is not a campaign, is a FAIL too, so the list cannot go stale in either direction.
NO_ANCHORS = {
}


def resolve(target):
    for cand in [os.path.join(ROOT, d, target) for d in
                 ("std", "crypto", "core", "net", "arch/arm64", "krcimg",
                  "boards/begonia", "tests", "tests/fixtures", "tools", "")]:
        if os.path.exists(cand):
            return cand
    return None


def line_at(text, pos):
    return text.count("\n", 0, pos) + 1


def word_target(w, pvars, text=None, pos=0):
    """A target word: $VAR through the script's path assignments, or a literal path. Inside a
    function a name is first looked up among that function's own assignments before pos
    (mutate_ui's `local f="$F_RASTER"`: f names a different file in every function)."""
    if w.var:
        fn, start = enclosing_function(text, pos) if text is not None else (None, 0)
        if fn:
            last = None
            for m in re.finditer(r'(?:^|[ \t])%s=("([^"]*)"|(\S+))' % re.escape(w.var), text[start:pos], re.M):
                last = m.group(2) if m.group(2) is not None else m.group(3)
            if last is not None:
                v = re.fullmatch(r"\$\{?(\w+)\}?", last)
                if v:
                    return pvars.get(v.group(1)), "variable $%s is not assigned a file path" % v.group(1)
                f = os.path.join(ROOT, re.sub(r"^\$DIR/", "", last))
                return (f if os.path.isfile(f) else None), "variable $%s is %s, not a file" % (w.var, last)
        return pvars.get(w.var), "variable $%s is not assigned a file path" % w.var
    if w.dyn:
        return None, "target %r holds an expansion" % str(w)
    f = os.path.join(ROOT, w)
    return (f if os.path.isfile(f) else resolve(w)), "no file %s" % w


def main():
    total = 0
    bad = []
    unparsed = []
    per = {}
    used_na = {}
    scripts = sorted(glob.glob(os.path.join(ROOT, "tools/mutate_*.sh")))
    for script in scripts:
        text = open(script).read()
        name = os.path.basename(script)
        # The `mutate () {` definition is not an invocation.
        # SHAPE-INDEPENDENT: every line that starts (after blanks) with the word
        # `mutate` and is not the function's own definition. A count tied to one
        # shape is what let mutate_health.sh's 151 calls and mutate_ui.sh:3381's
        # indented call go unread; any shape the patterns miss is now UNPARSED.
        declared = len(re.findall(r"^[ \t]*mutate[ \t]+(?!\(\))", text, re.M))
        fm = FVAR.search(text)
        default = os.path.join(ROOT, fm.group(1)) if fm else None
        vars_ = {k: os.path.join(ROOT, v) for k, v in ANYVAR.findall(text)}
        vars_.update({k: os.path.join(ROOT, v) for k, v in FANYVAR.findall(text)})
        pvars = path_vars(text)

        seen = set()
        calls = []          # (mutant, target, anchor, how): how is exact, all, or a sed line count
        bad_here = []
        spans = []          # text already read as a call or a heredoc body: never an edit form

        # Heredocs first: their bodies are python, not shell, and are read below.
        docs = []
        for m in HEREDOC.finditer(text):
            t = re.compile(r"^%s%s$" % ("\t*" if m.group(2) else "", re.escape(m.group(4))), re.M).search(text, m.end())
            if t:
                docs.append((m, text[m.end():t.start()]))
                spans.append((m.end(), t.end()))

        def inside(pos):
            return any(a <= pos < b for a, b in spans)

        def word(m, k, label):
            # The anchor is the k-th word of the command, read as bash reads it.
            ws, end = words(text, m.start())
            spans.append((m.start(), end))
            if ws is None or len(ws) <= k or ws[k].dyn:
                bad_here.append("line %d (%s): the anchor is not a literal shell word"
                                % (line_at(text, m.start()), label[:40]))
                return None
            return str(ws[k])

        def add(mname, path, old, how="exact"):
            if old is not None:
                calls.append((mname, path, old, how))

        curvar = CURRENT_TARGET.get(name)

        def target3(pos):
            # A 3-argument call's target: the script's default, or for a CURRENT_TARGET campaign
            # the last top-level assignment of its variable above the call.
            if not curvar:
                return default
            last = None
            for a in re.finditer(CURVAR % re.escape(curvar), text[:pos], re.M):
                if enclosing_function(text, a.start())[0] is None:
                    last = a.group(1)
            if last is None:
                return None
            v = re.fullmatch(r"\$\{?(\w+)\}?", last)
            if v:
                return vars_.get(v.group(1)) or pvars.get(v.group(1))
            f = os.path.join(ROOT, re.sub(r"^\$DIR/", "", last))
            return f if os.path.isfile(f) else None

        def how3(m):
            # A REGEX_CAMPAIGNS call is checked as a regex, with the count its 4th argument declares.
            if name not in REGEX_CAMPAIGNS:
                return "exact"
            ws, _ = words(text, m.start())
            cnt = 1
            if ws is not None and len(ws) > 4 and re.fullmatch(r"\d+", ws[4]):
                cnt = int(ws[4])
            return ("re", cnt)

        kvars = dict(KVAR.findall(text))
        for m in CALLK.finditer(text):
            seen.add(m.start())
            v = kvars.get(m.group(2))
            add(m.group(3), os.path.join(ROOT, v) if v else None, word(m, 4, m.group(3)))
        for m in CALLV.finditer(text):
            seen.add(m.start())
            add(m.group(2), vars_.get(m.group(1)), word(m, 3, m.group(2)))
        for m in CALL4.finditer(text):
            if m.start() in seen:
                continue
            seen.add(m.start())
            add(m.group(1), resolve(m.group(2)), word(m, 3, m.group(1)))
            m2 = SECOND_PAIR.match(text, m.end())
            if m2:
                add(m.group(1) + " (second edit)", resolve(m.group(2)), word(m, 5, m.group(1)))
                declared += 1
        for m in CALL3.finditer(text):
            if m.start() in seen:
                continue
            seen.add(m.start())
            add(m.group(1), target3(m.start()), word(m, 2, m.group(1)), how3(m))
            if name in REGEX_CAMPAIGNS:
                ws, _ = words(text, m.start())
                more = ws[6:] if ws is not None else []
                if len(more) % 2:
                    bad_here.append("line %d (%s): an odd number of further pattern words"
                                    % (line_at(text, m.start()), m.group(1)[:40]))
                for i in range(0, len(more) - 1, 2):
                    declared += 1
                    if more[i].dyn:
                        bad_here.append("line %d (%s): further pattern %d is not a literal shell word"
                                        % (line_at(text, m.start()), m.group(1)[:40], i // 2 + 2))
                        continue
                    add("edit %d of %s" % (i // 2 + 2, m.group(1)), target3(m.start()), str(more[i]), ("re", 1))
        for m in CALL3DQ.finditer(text):
            if m.start() in seen:
                continue
            add(m.group(1), target3(m.start()), word(m, 2, m.group(1)), how3(m))

        # The other patchers: EVERY line that starts with a listed patcher's name (or that
        # name and a _suffix) is a call, whatever its shape, so a shape not read is UNPARSED.
        funcs, sig, unescape = PATCHERS.get(name, ({}, None, False))
        if funcs:
            first = next(iter(funcs))
            body = function_body(text, first)
            if body is None or sig not in body:
                bad_here.append("the table's signature for %s() is stale: %s" % (first, sig))
            for f in funcs:
                if f == first:
                    continue
                b = function_body(text, f)
                if b is None or ('%s "$name" "$@"' % first) not in b:
                    bad_here.append("%s() no longer hands its call to %s()" % (f, first))
            alt = "|".join(re.escape(f) for f in funcs)
            for m in re.finditer(r"^[ \t]*((?:%s)(?:_\w+)?)\b(?![ \t]*\(\))" % alt, text, re.M):
                if inside(m.start()):
                    continue
                declared += 1
                f = m.group(1)
                ws, end = words(text, m.start())
                spans.append((m.start(), end))
                if f not in funcs or ws is None or len(ws) < 2:
                    continue                                    # counted, not parsed: UNPARSED
                ti, oi = funcs[f]
                args = ws[1:]
                if len(args) <= oi or (isinstance(ti, int) and len(args) <= ti) or args[oi].dyn:
                    continue
                if isinstance(ti, int):
                    path, why = word_target(args[ti], pvars, text, m.start())
                else:
                    path, why = pvars.get(ti), "variable $%s is not assigned a file path" % ti
                old = str(args[oi])
                if unescape:
                    old = old.replace("\\n", "\n")
                if path is None:
                    bad_here.append("line %d (%s): %s" % (line_at(text, m.start()), args[0][:40], why))
                    declared -= 1                               # reported, not also UNPARSED
                    continue
                add(str(args[0]), path, old)

        if len(calls) != declared:
            unparsed.append("%s: %d of %d invocations parsed" % (name, len(calls), declared))

        # sed -i edits, wherever they stand on a line (after `&&`, `then` ...).
        for m in SEDWORD.finditer(text):
            ls = text.rfind("\n", 0, m.start()) + 1
            le = text.find("\n", m.start())
            line = text[ls:le if le >= 0 else None]
            if inside(m.start()) or line.lstrip().startswith("#"):
                continue
            ws, end = words(text, m.start())
            edit = sed_edits(ws) if ws else None
            if edit is False:
                continue
            if m.group(1):
                spans.append((m.start(), end))
                unparsed.append("%s: line %d: a sed edit through a variable (%s) this file cannot read"
                                % (name, line_at(text, m.start()), m.group(1)))
                continue
            if any(name == sn and line.strip() == st for sn, st in SED_NOT_MUTANTS):
                continue
            spans.append((m.start(), end))
            sa = sed_anchor(ws) if ws else None
            ln = line_at(text, m.start())
            if not sa:
                unparsed.append("%s: line %d: a sed -i edit this file cannot read" % (name, ln))
                continue
            path, why = word_target(ws[3], pvars, text, m.start())
            if path is None:
                bad.append("%s: line %d (sed): %s" % (name, ln, why))
                continue
            k = SEDLINES.search(line)
            if k and int(k.group(1)) < 1:
                bad.append("%s: line %d: `# lines: %s` -- a pin below 1 would bless a sed that changes "
                           "nothing" % (name, ln, k.group(1)))
                continue
            calls.append(("sed at line %d" % ln, path, sa[0], int(k.group(1)) if k else 1))

        # python edits.
        for m, body in docs:
            feed = heredoc_feed(text, m.group(0))
            if feed is None:
                continue
            found, status = heredoc_anchors(body)
            ln = line_at(text, m.start())
            fn, _ = enclosing_function(text, m.start())
            if status in ("unparsable", "unreadable", "patcher") and (name, fn) in NOT_ANCHORED:
                used_na[(name, fn)] = used_na.get((name, fn), 0) + 1
                continue
            if status == "unreadable" or status == "unparsable" and \
                    (".replace(" in body or ".count(" in body or WRITES.search(body)):
                unparsed.append("%s: line %d: a python edit whose anchor cannot be read" % (name, ln))
                continue
            if status == "unparsable":
                continue
            if status == "patcher" and fn is None:
                ee = env_edit(text, m.start(), m.end())
                if ee is not None:
                    path, why = word_target(ee[1], pvars, text, m.start())
                    if path is None:
                        bad.append("%s: line %d (inline edit): %s" % (name, ln, why))
                    else:
                        calls.append(("inline edit at line %d" % ln, path, ee[0], "exact"))
                    continue
            if status == "patcher":
                # A function that patches with an anchor from its arguments: its calls are read
                # only if it is `mutate` or listed in PATCHERS. Any other is a FAIL, so a new
                # patcher in a campaign that already has anchors cannot go unread.
                if fn != "mutate" and fn not in funcs:
                    bad.append("%s: line %d: %s patches with an anchor from its arguments, and "
                               "nothing reads its calls (list it in PATCHERS)"
                               % (name, ln, ("%s()" % fn) if fn else "a python edit outside any function"))
                continue
            if status != "ok":
                continue
            fw, _ = words(feed, 0)
            for label, o, how, where_ in found:
                if where_ is None:
                    path, why = None, "no target (the file read is neither a literal nor an argv entry)"
                elif where_[0] == "lit":
                    path, why = word_target(Word(where_[1]), pvars)
                elif fw and len(fw) >= where_[1] >= 1:
                    path, why = word_target(fw[where_[1] - 1], pvars, text, m.start())
                else:
                    path, why = None, "sys.argv[%d] has no word on the python3 line" % where_[1]
                if path is None:
                    bad.append("%s: line %d (python edit): %s" % (name, ln, why))
                    continue
                calls.append(("python edit at line %d (%s)" % (ln, label), path, o, how))

        # Edit forms nothing above reads.
        for m in OTHER_EDITS.finditer(text):
            ls = text.rfind("\n", 0, m.start()) + 1
            if inside(m.start()) or text[ls:m.start()].lstrip().startswith("#"):
                continue
            if m.group(0).startswith("python3"):
                ws, _ = words(text, m.start())
                if not ws or len(ws) < 3 or not WRITES.search(ws[2]):
                    continue
            unparsed.append("%s: line %d: an edit form this file cannot read (%s)"
                            % (name, line_at(text, m.start()), m.group(0)[:20]))

        bad.extend("%s: %s" % (name, b) for b in bad_here)
        per[name] = len(calls)
        for mname, path, old, how in calls:
            total += 1
            if path is None or not os.path.isfile(path):
                bad.append("%s: \"%s\" -> no target file" % (name, mname[:40]))
                continue
            src = open(path).read()
            if isinstance(how, tuple):
                try:
                    n = sum(1 for _ in re.finditer(old, src))
                except re.error as e:
                    bad.append("%s: \"%s\" is not a valid regex: %s" % (name, mname[:50], e))
                    continue
                if n != how[1]:
                    bad.append("%s: \"%s\" matches %s %d times, %d declared"
                               % (name, mname[:50], os.path.basename(path), n, how[1]))
                continue
            if isinstance(how, int):
                n = sum(1 for l in src.split("\n") if re.search(old, l))
                if n != how:
                    bad.append("%s: \"%s\" matches %d lines of %s, %d expected%s"
                               % (name, mname[:50], n, os.path.basename(path), how,
                                  "" if how != 1 else " (declare `# lines: N` if more are meant)"))
                continue
            n = src.count(old)
            if n != 1 and not (how == "all" and n > 1):
                bad.append("%s: \"%s\" matches %s %d times"
                           % (name, mname[:50], os.path.basename(path), n))

    for name, n in sorted(per.items()):
        if n == 0 and name not in NO_ANCHORS:
            bad.append("%s: no anchor read -- a shape this checker does not parse, or a campaign "
                       "with nothing to check that belongs in NO_ANCHORS with its reason" % name)
        if n and name in NO_ANCHORS:
            bad.append("%s: listed in NO_ANCHORS but %d anchors were read" % (name, n))
    for k, (want, _) in NOT_ANCHORED.items():
        got = used_na.get(k, 0)
        if got == 0:
            bad.append("NOT_ANCHORED names %s() in %s, which no longer has such an edit" % (k[1], k[0]))
        elif got != want:
            bad.append("NOT_ANCHORED exempts %d edit(s) in %s() of %s, and it now holds %d: a new "
                       "edit there would ride the exemption" % (want, k[1], k[0], got))
    for name in NO_ANCHORS:
        if name not in per:
            bad.append("NO_ANCHORS names %s, which is not a campaign" % name)

    # MUTANT IDS ARE UNIQUE in the campaigns that name their mutants by id (tx-wedge
    # review M-5): their tallies and every review cite "T5", so two of them is an
    # ambiguity no row would notice.
    for idc in ID_CAMPAIGNS:
        path = os.path.join(ROOT, "tools", idc)
        if not os.path.exists(path):
            continue
        ids = re.findall(r'^mutate "([^ "]+) ', open(path).read(), re.M)
        dups = sorted(set(x for x in ids if ids.count(x) > 1))
        if dups:
            bad.append("%s: duplicate mutant ids: %s" % (idc, " ".join(dups)))

    for u in unparsed:
        print("  UNPARSED " + u)
    for b in bad:
        print("  " + b)
    if bad or unparsed:
        print("=== mutation anchors: FAIL ===")
        return 1
    print("  PASS: %d anchors across %d campaigns (%d with none, by NO_ANCHORS), each matching "
          "its target exactly once (a sed pattern: its pinned line count)"
          % (total, len(scripts), len(NO_ANCHORS)))
    print("=== mutation anchors: PASS ===")
    return 0


if __name__ == "__main__":
    sys.exit(main())
