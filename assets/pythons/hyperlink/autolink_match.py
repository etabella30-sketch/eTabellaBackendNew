"""Auto hyperlink text matcher for eTabella 3.0 (phase B).

Finds Tab / Exhibit references in a PDF's text and returns one link per
reference occurrence (one rectangle per text line), ready to be stored in the
same annotation format as 2.0 (et_hyperlink_update_documents).

Pure and importable: no network, no database, no environment access. The only
I/O is reading a PDF with PyMuPDF (fitz), which is imported lazily so the text
functions work without it. Runs on Python 3.8+.

Speed: each page's text is extracted ONCE (rawdict: characters with boxes and
line structure) and every candidate is looked up in dicts built once per run
(RefIndex). page.search_for is never called.

Rules (owner-approved plan, phase B) and the decisions taken where the rules
left a gap are documented next to the code that implements them.
"""
import math
import re

__all__ = [
    "RefIndex",
    "split_ref_parts",
    "split_exhibit_parts",
    "normalize_ref",
    "find_matches",
    "match_pdf",
]

# Characters treated as a hyphen/dash (rule 3: hyphen, en dash, em dash;
# plus the other Unicode dashes, minus sign and soft hyphen).
DASHES = "-\u2010\u2011\u2012\u2013\u2014\u2015\u2212\u00ad"
_LINE_BREAKS = "\n\r\u2028\u2029\x0b\x0c"
_MAX_SEP = 6  # longest separator between two parts of one reference

# Decision (see report): "a 15" (lower-case letter prefix, space, number) is a
# reference only after a keyword or inside braces, so the article "a" does not
# link to tab A15. "A 15", "A-15", "a-15", "a15" are not affected.
SPACED_LOWERCASE_NEEDS_CUE = True

_RUN_RE = re.compile(r"[^\W_]+")
_DASH_CLASS = "[" + re.escape(DASHES) + "]"
_HSPACE = r"[^\S\n]"  # whitespace except a line break

# Rule 7 keywords (Exhibit, Tab, Annex, Exh., Ex.), case-insensitive.
# keyword directly before a reference (may be on the previous line)
_KW_BEFORE_RE = re.compile(
    r"(?<![^\W_])(?:(exhibit|tab|annex)\s{1,4}|(exh\.|ex\.)\s{0,4})$", re.IGNORECASE
)
# keyword at the start of a brace's content
_KW_AT_RE = re.compile(r"\s*(?:(exhibit|tab|annex)\s+|(exh\.|ex\.)\s*)", re.IGNORECASE)
# keyword at the start of a reference VALUE ("Exhibit C-49" -> "C-49")
_KW_VALUE_RE = re.compile(r"^(?:(?:exhibit|tab|annex)\s+|(?:exh|ex)\.\s*)", re.IGNORECASE)

# Rule 9: pin cite right after a reference, on the same line.
_PIN_RE = re.compile(
    r"(?:" + _HSPACE + r"*,)?" + _HSPACE + r"*(?:at" + _HSPACE + r"+)?"
    r"(?P<pw>pp\.?|p\.?|pages?)" + _HSPACE + r"*(?P<p1>\d{1,6})"
    r"(?:" + _HSPACE + r"*" + _DASH_CLASS + _HSPACE + r"*(?P<p2>\d{1,6}))?"
    r"(?![^\W_])",
    re.IGNORECASE,
)
# 2.0 pin cite inside braces: {REF-45}, {REF-45:3}, {REF-45:3/46:10}
# (et_hyperlink_update_documents: redirectpage, redirectline, page2, line2)
_PIN20_RE = re.compile(_DASH_CLASS + r"(\d{1,6})(?::(\d{1,6})(?:/(\d{1,6}):(\d{1,6}))?)?\s*$")
# 2.0 braces mode regex was \{([^}]*)\}; bounded here so a stray "{" cannot
# swallow a page.
_BRACE_RE = re.compile(r"\{([^{}]{1,120})\}")
_BARE_PART_RE = re.compile(r"^\d+(?:\.\d+)*$")
# v2.1 (owner 2026-12-15): "A1-5" is document A1 at page 5, with or without
# braces. The dash touches the reference and the number; more letters, or a
# dot or dash with digits after it, make it something else (not a page).
_DASHPAGE_RE = re.compile(_DASH_CLASS + r"(\d{1,6})(?!\w)(?!" + _DASH_CLASS + r"\d)(?!\.\d)")
# v2.1: what joins several exhibit numbers in one Exhibit No. value (production
# mostly " / "). A slash with no space on either side stays inside the number
# (RE-12/DOC/1); commas are split afterwards by split_ref_parts (rule 2).
_EXHIBIT_SEP_RE = re.compile(r"\s*;\s*|\s+/\s*|\s*/\s+|\s*&\s*|\s+and\s+|\s*\|\s*|\s*[\r\n]+\s*", re.IGNORECASE)
_KINDS = {"T": ("T",), "E": ("E",), "TE": ("T", "E"), "ET": ("T", "E")}


# --------------------------------------------------------------------------
# References (rules 2, 3, 5, 6)
# --------------------------------------------------------------------------
def _clean_value(value):
    if value is None:
        return ""
    s = str(value).replace("\r", "").replace("\n", "")  # as 2.0 does
    return s


def split_ref_parts(value):
    """Rule 2: split a Tab / Exhibit value on commas.

    "R-32, R-29" -> ["R-32", "R-29"]; "R-176, 177" -> ["R-176", "R-177"]:
    a part that is only a number takes the letter prefix and separator of the
    part before it (everything before that part's first digit).
    """
    parts = []
    prefix = None
    for raw in _clean_value(value).split(","):
        part = " ".join(raw.split())
        if not part:
            continue
        if prefix and _BARE_PART_RE.match(part):
            part = prefix + part
        parts.append(part)
        prefix = None
        for i, ch in enumerate(part):
            if ch.isdigit():
                head = part[:i]
                if any(c.isalpha() for c in head):
                    prefix = head
                break
    return parts


def split_exhibit_parts(value):
    """v2.1: every exhibit number in one Exhibit No. value.

    "C-12 / CLA-4 / R-7" -> 3; also ";", "&", " and ", "|" and line breaks;
    then commas as rule 2 ("R-176, 177" -> R-176, R-177). "RE-12/DOC/1" stays one.
    """
    if value is None:
        return []
    parts = []
    for chunk in _EXHIBIT_SEP_RE.split(str(value)):
        parts.extend(split_ref_parts(chunk))
    return parts


def _norm_sep(sep, left, right):
    """Normalise the text between two alphanumeric runs of one reference.

    Returns the normal form, or None when the runs cannot belong to one
    reference. Rule 3: between a letter and a digit, space / NBSP / hyphen /
    en dash / em dash / a dash at a line end are equivalent to nothing at all.
    A line break with no dash never joins (see report). Elsewhere a dash is
    kept as "-" and a space as " " (so "12-3" != "123"); other characters
    ("." "/" ...) are kept, which makes dots significant.
    """
    if len(sep) > _MAX_SEP:
        return None
    has_dash = False
    has_break = False
    other = 0
    for ch in sep:
        if ch in DASHES:
            has_dash = True
        elif ch.isspace():
            if ch in _LINE_BREAKS:
                has_break = True
        else:
            other += 1
    if has_break and (other or not has_dash):
        return None
    if not other:
        if left.isdigit() != right.isdigit():
            return ""
        return "-" if has_dash else " "
    if other > 2:
        return None
    return "".join("-" if ch in DASHES else ch for ch in sep if not ch.isspace())


def normalize_ref(value):
    """Rule 3: the lookup key of a reference value, or None if unusable.

    Case-insensitive; "C-12" == "C 12" == "C\u201312" == "c12"; "1.2" != "12".
    A leading keyword in the value ("Exhibit C-49") is ignored.
    """
    s = " ".join(_clean_value(value).split())
    if not s:
        return None
    m = _KW_VALUE_RE.match(s)
    if m and _RUN_RE.search(s, m.end()):
        s = s[m.end():]
    runs = list(_RUN_RE.finditer(s))
    if not runs:
        return None
    out = [runs[0].group().lower()]
    for a, b in zip(runs, runs[1:]):
        ns = _norm_sep(s[a.end():b.start()], s[a.end() - 1], s[b.start()])
        if ns is None:
            return None
        out.append(ns)
        out.append(b.group().lower())
    return "".join(out)


def _needs_cue(key):
    """Rule 6 (+ decision): a reference with no letter (12, 221, 1.2) or no
    digit (A, ABC) is linked only inside braces or right after a keyword."""
    has_alpha = False
    has_digit = False
    for ch in key:
        if ch.isdigit():
            has_digit = True
        elif ch.isalpha():
            has_alpha = True
    return not (has_alpha and has_digit)


class _Entry(object):
    __slots__ = ("display", "ids", "needs_cue")

    def __init__(self, display, needs_cue):
        self.display = display
        self.ids = {}  # id -> [kinds] in insertion order
        self.needs_cue = needs_cue

    def add(self, doc_id, kind):
        kinds = self.ids.setdefault(doc_id, [])
        if kind not in kinds:
            kinds.append(kind)


# The most shared references one file's result names (its count stays exact in counts["ambiguous"]).
SHARED_LIST_MAX = 200


class RefIndex(object):
    """The case's references, built once per run.

    refs: iterable of {"id": <bundledetail id>, "tab": str|None, "exhibit": str|None}.
    Attributes: keys (key -> entry), prefixes (every prefix of every key),
    ambiguous ([{"ref", "ids"}]), n_refs (distinct keys), skipped (unusable
    entries / values).
    """

    def __init__(self, refs, kinds="TE"):
        """kinds (v2.1): "T" tab references only, "E" exhibit numbers only,
        "TE" both (default). Only the chosen kinds are indexed, so a reference
        of the other kind neither links nor makes one ambiguous."""
        if kinds not in _KINDS:
            raise ValueError("kinds must be T, E or TE")
        wanted = _KINDS[kinds]
        self.kinds = "".join(wanted)
        self.keys = {}
        self.skipped = 0
        for ref in refs or ():
            if not isinstance(ref, dict):
                self.skipped += 1
                continue
            doc_id = ref.get("id")
            if doc_id is None or doc_id == "":
                self.skipped += 1
                continue
            doc_id = str(doc_id)
            for kind, field in (("T", "tab"), ("E", "exhibit")):
                if kind not in wanted:
                    continue
                split = split_exhibit_parts if kind == "E" else split_ref_parts
                for part in split(ref.get(field)):
                    key = normalize_ref(part)
                    if not key:
                        self.skipped += 1
                        continue
                    entry = self.keys.get(key)
                    if entry is None:
                        entry = self.keys[key] = _Entry(part, _needs_cue(key))
                    entry.add(doc_id, kind)
        prefixes = set()
        for key in self.keys:
            for i in range(1, len(key) + 1):
                prefixes.add(key[:i])
        self.prefixes = prefixes
        # Rule 5: one reference, two or more documents -> never linked.
        self.ambiguous = [
            {"ref": e.display, "ids": list(e.ids)}
            for e in sorted(self.keys.values(), key=lambda e: e.display.lower())
            if len(e.ids) > 1
        ]

    @property
    def n_refs(self):
        return len(self.keys)


# --------------------------------------------------------------------------
# Text scanning (rules 1, 4, 6, 7, 8, 9, 10, 11)
# --------------------------------------------------------------------------
def _runs(text):
    return [(m.start(), m.end(), m.group().lower()) for m in _RUN_RE.finditer(text)]


def _end_ok(text, end):
    """Rule 4 for the dot: "A1." ends a reference, "A1.2" does not end at A1."""
    return not (end + 1 < len(text) and text[end] == "." and text[end + 1].isdigit())


def _longest_at(text, runs, i, index, limit, blocked):
    """Longest reference key made of runs i..j (j >= i), or None.

    Returns (j, key, weak). weak = joined "a 15"-style (needs a cue).
    """
    keys = index.keys
    prefixes = index.prefixes
    key = runs[i][2]
    if key not in prefixes:
        return None
    best = None
    weak = False
    j = i
    n = len(runs)
    while True:
        if key in keys and _end_ok(text, runs[j][1]):
            best = (j, key, weak)
        if j + 1 >= n:
            break
        ns_, ne_, nk = runs[j + 1]
        if ne_ > limit or (blocked is not None and blocked[j + 1]):
            break
        a_end = runs[j][1]
        sep = text[a_end:ns_]
        ns = _norm_sep(sep, text[a_end - 1], text[ns_])
        if ns is None:
            break
        cand = key + ns + nk
        if cand not in prefixes:
            break
        if ns == "" and SPACED_LOWERCASE_NEEDS_CUE and not any(c in DASHES for c in sep):
            # letter <-> digit joined by whitespace only
            letters = text[runs[j][0]:a_end] if not text[a_end - 1].isdigit() else text[ns_:ne_]
            if not any(c.isupper() for c in letters):
                weak = True
        key = cand
        j += 1
    return best


def _keyword_before(text, start):
    m = _KW_BEFORE_RE.search(text, max(0, start - 16), start)
    if not m:
        return None
    return m.start(), (m.group(1) or m.group(2)).lower()


def _clean_match_text(seg):
    """Matched text for the output: a dash + line break is a hyphenated
    reference (dropped break), any other line break becomes a space."""
    if "\n" not in seg and "\r" not in seg:
        return seg
    out = []
    pending_break = False
    for ch in seg:
        if ch in _LINE_BREAKS:
            pending_break = True
            continue
        if pending_break:
            stripped = "".join(out).rstrip()
            if stripped and stripped[-1] in DASHES:
                out = [stripped]
            else:
                out = [stripped, " "]
            pending_break = False
            if ch.isspace():
                continue
        out.append(ch)
    return "".join(out).strip()


def _choose_kind(kinds, keyword):
    if keyword == "tab" and "T" in kinds:
        return "T"
    if keyword in ("exhibit", "annex", "exh.", "ex.") and "E" in kinds:
        return "E"
    return kinds[0]


class _Scan(object):
    """Scanner state for one text (one page)."""

    def __init__(self, text, index, file_id, allow_self):
        self.text = text
        self.index = index
        self.file_id = file_id
        self.allow_self = allow_self
        self.runs = _runs(text)
        self.matches = []
        self.counts = {"links": 0, "ambiguous": 0, "selfSkipped": 0}
        self.shared = []  # shared references found in this text, first seen first, each once

    def _emit(self, start, end, entry, keyword, pin):
        if len(entry.ids) > 1:
            self.counts["ambiguous"] += 1
            if entry.display not in self.shared:
                self.shared.append(entry.display)
            return
        target, kinds = next(iter(entry.ids.items()))
        if self.file_id is not None and target == self.file_id and not self.allow_self:
            self.counts["selfSkipped"] += 1
            return
        to_page, to_page2, to_line, to_line2 = pin
        self.matches.append({
            "start": start,
            "end": end,
            "target": target,
            "kind": _choose_kind(kinds, keyword),
            "text": _clean_match_text(self.text[start:end]),
            "toPage": to_page,
            "toPage2": to_page2,
            "toLine": to_line,
            "toLine2": to_line2,
        })
        self.counts["links"] += 1

    def _run_at_or_after(self, pos):
        lo, hi = 0, len(self.runs)
        while lo < hi:
            mid = (lo + hi) // 2
            if self.runs[mid][0] < pos:
                lo = mid + 1
            else:
                hi = mid
        return lo

    def _pin_at(self, start, limit, blocked=None):
        """Rule 9 pin cite at start, or None. "P45" / "P-45" is NOT a pin cite
        when it is itself a reference of the case (e.g. exhibit P45); the
        lower-case spaced "p 45" stays a pin cite."""
        pm = _PIN_RE.match(self.text, start, limit)
        if not pm:
            return None
        k = self._run_at_or_after(pm.start("pw"))
        if k < len(self.runs) and self.runs[k][0] == pm.start("pw"):
            found = _longest_at(self.text, self.runs, k, self.index, limit, blocked)
            if found and not found[2] and not self.index.keys[found[1]].needs_cue:
                return None
        return pm

    def scan_braces(self):
        """Rule 8: {REF}, {REF-45}, {Exhibit REF, p. 45} linked as one rect
        over the whole brace group (2.0 rect). Returns consumed spans."""
        text = self.text
        consumed = []
        if "{" not in text:
            return consumed
        for m in _BRACE_RE.finditer(text):
            cs, ce = m.start(1), m.end(1)
            pos = cs
            keyword = None
            km = _KW_AT_RE.match(text, cs, ce)
            if km and km.end() < ce:
                keyword = (km.group(1) or km.group(2)).lower()
                pos = km.end()
            i = self._run_at_or_after(pos)
            if i >= len(self.runs) or self.runs[i][0] >= ce or text[pos:self.runs[i][0]].strip():
                continue
            found = _longest_at(text, self.runs, i, self.index, ce, None)
            if not found:
                continue
            j, key, _weak = found
            ref_end = self.runs[j][1]
            rest = text[ref_end:ce]
            pin = (None, None, None, None)
            if rest.strip():
                pm = _PIN20_RE.match(rest.strip())
                if pm:
                    pin = (int(pm.group(1)),
                           int(pm.group(3)) if pm.group(3) else None,
                           int(pm.group(2)) if pm.group(2) else None,
                           int(pm.group(4)) if pm.group(4) else None)
                else:
                    pm = self._pin_at(ref_end, ce)
                    if not pm or text[pm.end():ce].strip():
                        continue  # not one reference: scanned normally later
                    pin = (int(pm.group("p1")), int(pm.group("p2")) if pm.group("p2") else None, None, None)
            self._emit(m.start(), m.end(), self.index.keys[key], keyword, pin)
            consumed.append((m.start(), m.end()))
        return consumed

    def scan(self):
        consumed = self.scan_braces()
        text = self.text
        runs = self.runs
        n = len(runs)
        blocked = None
        if consumed:
            blocked = [False] * n
            for cs, ce in consumed:
                k = self._run_at_or_after(cs)
                while k < n and runs[k][0] < ce:
                    blocked[k] = True
                    k += 1
        keys = self.index.keys
        prefixes = self.index.prefixes
        tlen = len(text)
        i = 0
        while i < n:
            if (blocked is not None and blocked[i]) or runs[i][2] not in prefixes:
                i += 1
                continue
            found = _longest_at(text, runs, i, self.index, tlen, blocked)
            if not found:
                i += 1
                continue
            j, key, weak = found
            entry = keys[key]
            start = runs[i][0]
            end = runs[j][1]
            kw = _keyword_before(text, start)
            if (entry.needs_cue or weak) and kw is None:
                i += 1
                continue
            keyword = None
            if kw is not None:
                start, keyword = kw
            pin = (None, None, None, None)
            pm = self._pin_at(end, tlen, blocked)
            if pm:
                end = pm.end()
                pin = (int(pm.group("p1")), int(pm.group("p2")) if pm.group("p2") else None, None, None)
            else:
                dm = _DASHPAGE_RE.match(text, end, tlen)
                if dm:
                    end = dm.end()
                    pin = (int(dm.group(1)), None, None, None)
            self._emit(start, end, entry, keyword, pin)
            i = j + 1
            while i < n and runs[i][0] < end:
                i += 1
        self.matches.sort(key=lambda x: x["start"])
        return self.matches, self.counts


def find_matches(text, index, file_id=None, allow_self=True):
    """Find references in plain text (lines separated by "\\n").

    Returns (matches, counts). A match: {"start", "end" (span in text, keyword
    and pin cite included), "target", "kind" ("T"|"E"), "text", "toPage",
    "toPage2", "toLine", "toLine2"}. counts: links, ambiguous, selfSkipped.

    allow_self: 2.0 never skipped a document's link to itself, so the default
    keeps them; False skips them and counts them in selfSkipped.
    """
    return _Scan(text, index, None if file_id is None else str(file_id), allow_self).scan()


# --------------------------------------------------------------------------
# PDF
# --------------------------------------------------------------------------
def _page_text(page, flags):
    """One extraction per page: text with "\\n" after every line, and for each
    character its box (None for the inserted line ends) and line number."""
    d = page.get_text("rawdict", flags=flags)
    chars = []
    boxes = []
    lines = []
    line_no = 0
    for block in d.get("blocks", ()):
        if block.get("type", 0) != 0:
            continue
        for line in block.get("lines", ()):
            for span in line.get("spans", ()):
                for ch in span.get("chars", ()):
                    c = ch.get("c") or ""
                    box = ch.get("bbox")
                    for cc in c:
                        chars.append(cc)
                        boxes.append(box)
                        lines.append(line_no)
            chars.append("\n")
            boxes.append(None)
            lines.append(line_no)
            line_no += 1
    return "".join(chars), boxes, lines


def _span_rects(text, boxes, lines, start, end):
    """Union of the character boxes of text[start:end], one rect per line
    (whitespace not counted)."""
    rects = []
    cur_line = None
    cur = None
    for k in range(start, end):
        box = boxes[k]
        if box is None or text[k].isspace():
            continue
        ln = lines[k]
        if ln != cur_line:
            if cur is not None:
                rects.append(cur)
            cur_line = ln
            cur = [box[0], box[1], box[2], box[3]]
        else:
            if box[0] < cur[0]:
                cur[0] = box[0]
            if box[1] < cur[1]:
                cur[1] = box[1]
            if box[2] > cur[2]:
                cur[2] = box[2]
            if box[3] > cur[3]:
                cur[3] = box[3]
    if cur is not None:
        rects.append(cur)
    return rects


def _rotate_like_20(rect, angle):
    """hyperlinking.py rotate_rect(): rotate the rect about its own centre."""
    x0, y0, x1, y1 = rect
    cx = (x0 + x1) / 2
    cy = (y0 + y1) / 2
    rad = math.radians(angle)
    cos_a = math.cos(rad)
    sin_a = math.sin(rad)
    ax, ay, bx, by = x0 - cx, y0 - cy, x1 - cx, y1 - cy
    ax2 = ax * cos_a - ay * sin_a + cx
    ay2 = ax * sin_a + ay * cos_a + cy
    bx2 = bx * cos_a - by * sin_a + cx
    by2 = bx * sin_a + by * cos_a + cy
    return [min(ax2, bx2), min(ay2, by2), max(ax2, bx2), max(ay2, by2)]


def match_pdf(path, index, file_id=None, allow_self=True, rotate_like_20=False):
    """Match one PDF file against the run's RefIndex.

    Returns {"pages", "noText", "links", "counts", "shared"}; shared = the shared references found, each once. Each link:
    {"page" (1-based), "x0", "y0", "x1", "y1" (PyMuPDF points, top-left
    origin, unrotated page space, rounded to 2 decimals like 2.0), "target",
    "kind", "text", "toPage", "toPage2", "toLine", "toLine2"}. A reference that
    runs over a line end gives one link per line (same target).

    rotate_like_20: apply 2.0 hyperlinking.py's rotate_rect on rotated pages
    (2.0 braces mode did; 2.0 deep scan did not).
    Raises on a file that cannot be opened (the worker turns that into an
    error reply).
    """
    import fitz  # PyMuPDF, lazily: the text functions do not need it

    flags = fitz.TEXT_PRESERVE_LIGATURES | fitz.TEXT_PRESERVE_WHITESPACE | fitz.TEXT_MEDIABOX_CLIP
    fid = None if file_id is None else str(file_id)
    links = []
    counts = {"links": 0, "ambiguous": 0, "selfSkipped": 0, "noTextPages": 0, "pageErrors": 0}
    shared, shared_seen = [], set()
    any_text = False
    doc = fitz.open(path, filetype="pdf")
    try:
        if doc.needs_pass:
            raise ValueError("encrypted PDF")
        n_pages = doc.page_count
        if n_pages < 1:
            raise ValueError("PDF has no pages")  # e.g. not a PDF at all
        for pno in range(n_pages):
            try:
                page = doc.load_page(pno)
                text, boxes, lines = _page_text(page, flags)
                rotation = page.rotation if rotate_like_20 else 0
            except Exception:  # one bad page must not lose the file
                counts["pageErrors"] += 1
                continue
            if not text.strip():
                counts["noTextPages"] += 1
                continue
            any_text = True
            scan = _Scan(text, index, fid, allow_self)
            matches, page_counts = scan.scan()
            for key in ("links", "ambiguous", "selfSkipped"):
                counts[key] += page_counts[key]
            for ref in scan.shared:
                if ref not in shared_seen and len(shared) < SHARED_LIST_MAX:
                    shared_seen.add(ref)
                    shared.append(ref)
            for m in matches:
                for r in _span_rects(text, boxes, lines, m["start"], m["end"]):
                    if rotation:
                        r = _rotate_like_20(r, rotation)
                    links.append({
                        "page": pno + 1,
                        "x0": round(r[0], 2),
                        "y0": round(r[1], 2),
                        "x1": round(r[2], 2),
                        "y1": round(r[3], 2),
                        "target": m["target"],
                        "kind": m["kind"],
                        "text": m["text"],
                        "toPage": m["toPage"],
                        "toPage2": m["toPage2"],
                        "toLine": m["toLine"],
                        "toLine2": m["toLine2"],
                    })
    finally:
        doc.close()
    return {"pages": n_pages, "noText": not any_text, "links": links, "counts": counts, "shared": shared}
