"""Tests for autolink_match (eTabella 3.0 Auto hyperlink, phase B).

Run (offline, in the image that has PyMuPDF 1.24.11):
    python3 -m unittest discover -s tests -v

Text-level tests need only the standard library. PDF-level tests build their
PDFs with PyMuPDF in a temp dir and are skipped when fitz is not installed.
"""
import os
import random
import shutil
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))

import autolink_match as am  # noqa: E402

try:
    import fitz  # noqa: F401
    HAS_FITZ = True
except ImportError:  # pragma: no cover - local Windows Python has no PyMuPDF
    HAS_FITZ = False


def R(doc_id, tab=None, exhibit=None):
    return {"id": doc_id, "tab": tab, "exhibit": exhibit}


def find(text, refs, **kw):
    index = am.RefIndex(refs)
    matches, counts = am.find_matches(text, index, **kw)
    return matches, counts


def texts(matches):
    return [m["text"] for m in matches]


def targets(matches):
    return [m["target"] for m in matches]


# --------------------------------------------------------------------------
# Rule 2: exhibit lists
# --------------------------------------------------------------------------
class SplitRefPartsTest(unittest.TestCase):
    def test_comma_list_of_full_parts(self):
        self.assertEqual(am.split_ref_parts("R-32, R-29"), ["R-32", "R-29"])

    def test_bare_number_inherits_prefix_and_separator(self):
        self.assertEqual(am.split_ref_parts("R-176, 177"), ["R-176", "R-177"])
        self.assertEqual(am.split_ref_parts("R-176, 177, 178"), ["R-176", "R-177", "R-178"])
        self.assertEqual(am.split_ref_parts("C 5, 6"), ["C 5", "C 6"])
        self.assertEqual(am.split_ref_parts("A3,4"), ["A3", "A4"])

    def test_digit_only_list_stays_bare(self):
        self.assertEqual(am.split_ref_parts("12, 13"), ["12", "13"])

    def test_empty_values(self):
        self.assertEqual(am.split_ref_parts(None), [])
        self.assertEqual(am.split_ref_parts(""), [])
        self.assertEqual(am.split_ref_parts(" , "), [])

    def test_line_breaks_removed_like_2_0(self):
        self.assertEqual(am.split_ref_parts("R-1,\r\n 2"), ["R-1", "R-2"])


# --------------------------------------------------------------------------
# Rule 3: equivalence
# --------------------------------------------------------------------------
class NormalizeRefTest(unittest.TestCase):
    def test_separator_equivalence_and_case(self):
        base = am.normalize_ref("C-12")
        self.assertIsNotNone(base)
        for v in ("C 12", "C\u201312", "C\u201412", "c12", "C\u00a012", "C12", "c-12"):
            self.assertEqual(am.normalize_ref(v), base, v)

    def test_dots_are_significant(self):
        self.assertNotEqual(am.normalize_ref("1.2"), am.normalize_ref("12"))
        self.assertNotEqual(am.normalize_ref("F1020.100"), am.normalize_ref("F1020100"))
        self.assertEqual(am.normalize_ref("F1020.100"), am.normalize_ref("f1020.100"))

    def test_leading_keyword_in_the_value_is_ignored(self):
        self.assertEqual(am.normalize_ref("Exhibit C-49"), am.normalize_ref("C-49"))
        self.assertEqual(am.normalize_ref("Tab 12"), am.normalize_ref("12"))

    def test_unusable_values(self):
        self.assertIsNone(am.normalize_ref(None))
        self.assertIsNone(am.normalize_ref(""))
        self.assertIsNone(am.normalize_ref("--"))


# --------------------------------------------------------------------------
# Rule 5: index + ambiguity
# --------------------------------------------------------------------------
class RefIndexTest(unittest.TestCase):
    def test_same_reference_two_documents_is_ambiguous(self):
        idx = am.RefIndex([R("d1", exhibit="C-12"), R("d2", exhibit="c 12")])
        self.assertEqual(idx.ambiguous, [{"ref": "C-12", "ids": ["d1", "d2"]}])

    def test_tab_of_one_document_and_exhibit_of_another_is_ambiguous(self):
        idx = am.RefIndex([R("d1", tab="A3"), R("d2", exhibit="A-3")])
        self.assertEqual(idx.ambiguous, [{"ref": "A3", "ids": ["d1", "d2"]}])

    def test_same_document_twice_is_not_ambiguous(self):
        idx = am.RefIndex([R("d1", tab="A3", exhibit="A3")])
        self.assertEqual(idx.ambiguous, [])

    def test_counts_reference_parts(self):
        idx = am.RefIndex([R("d1", tab="A3", exhibit="R-176, 177")])
        self.assertEqual(idx.n_refs, 3)

    def test_entries_without_id_are_skipped(self):
        idx = am.RefIndex([{"tab": "A3"}, R("", tab="A4"), "junk", R("d1", tab="A5")])
        self.assertEqual(idx.n_refs, 1)
        self.assertGreaterEqual(idx.skipped, 3)


# --------------------------------------------------------------------------
# Rules 1, 3, 4, 5, 6, 7, 9, 10, 11 on plain text
# --------------------------------------------------------------------------
class FindMatchesTest(unittest.TestCase):
    REFS = [R("d1", tab="A3"), R("d2", exhibit="C-12")]

    def test_links_tab_and_exhibit_without_braces(self):
        m, c = find("See A3 and C-12.", self.REFS)
        self.assertEqual(texts(m), ["A3", "C-12"])
        self.assertEqual(targets(m), ["d1", "d2"])
        self.assertEqual([x["kind"] for x in m], ["T", "E"])
        self.assertIsNone(m[0]["toPage"])
        self.assertIsNone(m[0]["toPage2"])
        self.assertEqual(c["links"], 2)

    def test_match_spans_point_into_the_text(self):
        text = "See A3 and C-12."
        m, _ = find(text, self.REFS)
        self.assertEqual(text[m[1]["start"]:m[1]["end"]], "C-12")

    def test_equivalent_separators_and_case(self):
        m, _ = find("C 12, C\u201312, C\u201412, c12, C\u00a012 and c-12", self.REFS)
        self.assertEqual(targets(m), ["d2"] * 6)

    def test_whole_words_only(self):
        m, _ = find("A10 BA1 A1.2 xA1 A1b 1A1", [R("d1", tab="A1")])
        self.assertEqual(m, [])

    def test_sentence_end_dot_still_matches(self):
        text = "see A1. Then"
        m, _ = find(text, [R("d1", tab="A1")])
        self.assertEqual(texts(m), ["A1"])
        self.assertEqual(text[m[0]["end"]], ".")

    def test_dotted_reference_matches_only_the_dotted_ref(self):
        m, _ = find("A1.2 and A1.", [R("d1", tab="A1"), R("d2", tab="A1.2")])
        self.assertEqual(list(zip(texts(m), targets(m))), [("A1.2", "d2"), ("A1", "d1")])

    def test_dots_inside_numbers_are_significant(self):
        m, _ = find("F1020100 and F1020.100", [R("d1", exhibit="F1020.100")])
        self.assertEqual(texts(m), ["F1020.100"])

    def test_ambiguous_reference_is_never_linked_but_counted(self):
        m, c = find("C-12 and c12", [R("d1", exhibit="C-12"), R("d2", exhibit="C 12")])
        self.assertEqual(m, [])
        self.assertEqual(c["ambiguous"], 2)

    def test_bare_number_needs_braces_or_keyword(self):
        refs = [R("d1", tab="12")]
        m, c = find("page 12 of 12, para 12, 12.", refs)
        self.assertEqual(m, [])
        self.assertEqual(c["ambiguous"], 0)
        for text, expect in (
            ("see Tab 12 here", "Tab 12"),
            ("see tab 12 here", "tab 12"),
            ("see Exhibit 12 here", "Exhibit 12"),
            ("see EXHIBIT 12 here", "EXHIBIT 12"),
            ("see Annex 12 here", "Annex 12"),
            ("see Exh. 12 here", "Exh. 12"),
            ("see Ex. 12 here", "Ex. 12"),
            ("see {12} here", "{12}"),
        ):
            m, _ = find(text, refs)
            self.assertEqual(texts(m), [expect], text)
            self.assertEqual(targets(m), ["d1"], text)

    def test_exhibit_value_digits_only_is_bare_too(self):
        m, _ = find("221 and Exhibit 221", [R("d1", exhibit="221")])
        self.assertEqual(texts(m), ["Exhibit 221"])

    def test_leading_word_is_part_of_the_link(self):
        for text, expect in (
            ("(Exhibit C-12),", "Exhibit C-12"),
            ("see Tab A3;", "Tab A3"),
            ("see Exh. C-12", "Exh. C-12"),
            ("see Ex.C-12", "Ex.C-12"),
            ("see Annex C-12", "Annex C-12"),
        ):
            m, _ = find(text, self.REFS)
            self.assertEqual(texts(m), [expect], text)

    def test_keyword_kind_preference_when_one_document_has_both(self):
        refs = [R("d1", tab="A3", exhibit="A3")]
        m, _ = find("Tab A3 and Exhibit A3", refs)
        self.assertEqual([x["kind"] for x in m], ["T", "E"])

    def test_self_links_follow_flag(self):
        m, c = find("C-12 here", self.REFS, file_id="d2", allow_self=True)
        self.assertEqual(targets(m), ["d2"])
        self.assertEqual(c["selfSkipped"], 0)
        m, c = find("C-12 here", self.REFS, file_id="d2", allow_self=False)
        self.assertEqual(m, [])
        self.assertEqual(c["selfSkipped"], 1)

    def test_self_links_are_kept_by_default_like_2_0(self):
        m, _ = find("C-12 here", self.REFS, file_id="d2")
        self.assertEqual(targets(m), ["d2"])

    def test_pin_cites_without_braces(self):
        cases = (
            ("C-12 p. 45 x", "C-12 p. 45", 45, None),
            ("C-12 p 45 x", "C-12 p 45", 45, None),
            ("C-12, p. 45 x", "C-12, p. 45", 45, None),
            ("C-12, p 45 x", "C-12, p 45", 45, None),
            ("C-12 at p 45 x", "C-12 at p 45", 45, None),
            ("C-12 at p. 45 x", "C-12 at p. 45", 45, None),
            ("C-12, at p. 45 x", "C-12, at p. 45", 45, None),
            ("C-12 page 45 x", "C-12 page 45", 45, None),
            ("C-12 pp. 45-47 x", "C-12 pp. 45-47", 45, 47),
            ("C-12 pp 45\u201347 x", "C-12 pp 45\u201347", 45, 47),
            ("Exhibit C-12, pp. 45 - 47.", "Exhibit C-12, pp. 45 - 47", 45, 47),
        )
        for text, expect, p1, p2 in cases:
            m, _ = find(text, self.REFS)
            self.assertEqual(texts(m), [expect], text)
            self.assertEqual((m[0]["toPage"], m[0]["toPage2"]), (p1, p2), text)

    def test_not_a_pin_cite(self):
        for text in ("C-12 pursuant 45", "C-12 at 45", "C-12 p. 45a"):
            m, _ = find(text, self.REFS)
            self.assertEqual(texts(m), ["C-12"], text)
            self.assertIsNone(m[0]["toPage"], text)

    def test_reference_that_looks_like_a_pin_cite_stays_a_reference(self):
        refs = self.REFS + [R("d5", exhibit="P45")]
        m, _ = find("C-12 P45 and C-12 p 45 and C-12 P-45.", refs)
        self.assertEqual(texts(m), ["C-12", "P45", "C-12 p 45", "C-12", "P-45"])
        self.assertEqual(targets(m), ["d2", "d5", "d2", "d2", "d5"])
        self.assertEqual([x["toPage"] for x in m], [None, None, 45, None, None])
        m, _ = find("{C-12, P45}", refs)
        self.assertEqual(texts(m), ["C-12", "P45"])

    def test_pin_cite_must_be_on_the_same_line(self):
        m, _ = find("C-12\np. 45", self.REFS)
        self.assertEqual(texts(m), ["C-12"])
        self.assertIsNone(m[0]["toPage"])

    def test_braces_like_2_0_cover_the_braces(self):
        m, _ = find("see {C-12} and {A3}.", self.REFS)
        self.assertEqual(texts(m), ["{C-12}", "{A3}"])
        self.assertEqual(targets(m), ["d2", "d1"])

    def test_braces_2_0_pin_cites(self):
        m, _ = find("{C-12-45}", self.REFS)
        self.assertEqual(texts(m), ["{C-12-45}"])
        self.assertEqual((m[0]["toPage"], m[0]["toPage2"]), (45, None))
        m, _ = find("{C-12-45:3}", self.REFS)
        self.assertEqual((m[0]["toPage"], m[0]["toLine"]), (45, 3))
        m, _ = find("{C-12-45:3/46:10}", self.REFS)
        self.assertEqual(
            (m[0]["toPage"], m[0]["toLine"], m[0]["toPage2"], m[0]["toLine2"]), (45, 3, 46, 10)
        )
        m, _ = find("{C-12, p. 45}", self.REFS)
        self.assertEqual((texts(m), m[0]["toPage"]), (["{C-12, p. 45}"], 45))
        m, _ = find("{Exhibit C-12}", self.REFS)
        self.assertEqual(texts(m), ["{Exhibit C-12}"])

    def test_braces_with_two_references_link_each(self):
        m, _ = find("{A3 [Exhibit C-12]}", self.REFS)
        self.assertEqual(texts(m), ["A3", "Exhibit C-12"])
        self.assertEqual(targets(m), ["d1", "d2"])

    def test_ambiguous_inside_braces_is_counted_once(self):
        m, c = find("{C-12}", [R("d1", exhibit="C-12"), R("d2", exhibit="C12")])
        self.assertEqual(m, [])
        self.assertEqual(c["ambiguous"], 1)

    def test_reference_broken_at_a_dash_line_end(self):
        text = "The ref C-\n12 continues"
        m, _ = find(text, self.REFS)
        self.assertEqual(texts(m), ["C-12"])
        self.assertEqual(text[m[0]["start"]:m[0]["end"]], "C-\n12")

    def test_line_break_alone_does_not_join_prefix_and_number(self):
        m, _ = find("in Schedule A\n1. Definitions", [R("d1", tab="A1")])
        self.assertEqual(m, [])

    def test_keyword_on_the_previous_line(self):
        m, _ = find("see Exhibit\nC-12 here", self.REFS)
        self.assertEqual(texts(m), ["Exhibit C-12"])

    def test_inherited_exhibit_part_links(self):
        m, _ = find("see R-177 and R 176", [R("d3", exhibit="R-176, 177")])
        self.assertEqual(targets(m), ["d3", "d3"])
        self.assertEqual([x["kind"] for x in m], ["E", "E"])

    def test_letter_only_reference_needs_keyword_or_braces(self):
        refs = [R("d1", tab="A")]
        m, _ = find("a cat. A dog", refs)
        self.assertEqual(m, [])
        m, _ = find("see Annex A and {A}", refs)
        self.assertEqual(texts(m), ["Annex A", "{A}"])

    def test_dotted_number_reference_needs_keyword_or_braces(self):
        refs = [R("d1", tab="1.2")]
        m, _ = find("clause 1.2 says", refs)
        self.assertEqual(m, [])
        m, _ = find("Tab 1.2 says", refs)
        self.assertEqual(texts(m), ["Tab 1.2"])

    def test_spaced_lowercase_prefix_needs_keyword(self):
        refs = [R("d1", tab="A15")]
        m, _ = find("for a 15 day period", refs)
        self.assertEqual(m, [])
        m, _ = find("see A 15 and Tab a 15", refs)
        self.assertEqual(texts(m), ["A 15", "Tab a 15"])

    def test_longest_reference_wins(self):
        refs = [R("d1", exhibit="R-12"), R("d2", exhibit="R-12-3")]
        m, _ = find("R-12-3 and R-12.", refs)
        self.assertEqual(list(zip(texts(m), targets(m))), [("R-12-3", "d2"), ("R-12", "d1")])

    def test_dash_number_after_reference_outside_braces_is_a_page(self):
        # v2.1 (owner 2026-12-15, replaces the phase B rule): "A1-5" = A1 at page 5 without braces too
        m, _ = find("C-12-45 here", self.REFS)
        self.assertEqual(texts(m), ["C-12-45"])
        self.assertEqual(m[0]["toPage"], 45)

    def test_matches_are_in_text_order_and_do_not_overlap(self):
        text = "{C-12} C-12, p. 4 Tab A3 Exhibit C-12"
        m, _ = find(text, self.REFS)
        starts = [x["start"] for x in m]
        self.assertEqual(starts, sorted(starts))
        for a, b in zip(m, m[1:]):
            self.assertLessEqual(a["end"], b["start"])


# --------------------------------------------------------------------------
# PDF level: rectangles, pages, noText, rotation
# --------------------------------------------------------------------------
LINK_KEYS = {"page", "x0", "y0", "x1", "y1", "target", "kind", "text", "toPage", "toPage2", "toLine", "toLine2"}


@unittest.skipUnless(HAS_FITZ, "PyMuPDF (fitz) not installed")
class MatchPdfTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="autolink-test-")
        self.index = am.RefIndex([R("d1", tab="A3"), R("d2", exhibit="C-12")])

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def make_pdf(self, pages, rotation=0):
        """pages: list of lists of (x, y, text)."""
        doc = fitz.open()
        for lines in pages:
            page = doc.new_page(width=595, height=842)
            for x, y, text in lines:
                page.insert_text((x, y), text, fontsize=11)
            if rotation:
                page.set_rotation(rotation)
        path = os.path.join(self.tmp, "t%d.pdf" % random.randint(0, 10 ** 9))
        doc.save(path)
        doc.close()
        return path

    def search(self, path, pno, needle):
        doc = fitz.open(path)
        try:
            return [fitz.Rect(r) for r in doc[pno].search_for(needle)]
        finally:
            doc.close()

    def assertRectClose(self, link, rect, msg=None):
        got = (link["x0"], link["y0"], link["x1"], link["y1"])
        exp = (rect.x0, rect.y0, rect.x1, rect.y1)
        for g, e in zip(got, exp):
            self.assertAlmostEqual(g, e, delta=0.05, msg="%s got=%s exp=%s" % (msg, got, exp))

    def test_output_shape_and_one_based_pages(self):
        path = self.make_pdf([[(72, 100, "nothing here")], [(72, 100, "see C-12 here")]])
        res = am.match_pdf(path, self.index, file_id="dX")
        self.assertEqual(res["pages"], 2)
        self.assertFalse(res["noText"])
        self.assertEqual(len(res["links"]), 1)
        link = res["links"][0]
        self.assertEqual(set(link), LINK_KEYS)
        self.assertEqual(link["page"], 2)
        self.assertEqual(link["target"], "d2")
        self.assertEqual(link["kind"], "E")
        self.assertEqual(res["counts"]["links"], 1)
        for k in ("links", "ambiguous", "selfSkipped", "noTextPages"):
            self.assertIn(k, res["counts"])

    def test_shared_references_found_are_named_once_in_order(self):
        # the run's report names the shared references FOUND in the files (decision 1), not every shared one of the case
        index = am.RefIndex([R("d1", tab="A3"), R("d2", exhibit="C-12"), R("d3", tab="S1"), R("d4", tab="S1"),
                             R("d5", tab="Q9"), R("d6", tab="Q9"), R("d7", tab="Z5"), R("d8", exhibit="Z5")])
        path = self.make_pdf([[(72, 100, "see {S1} and Tab Q9")], [(72, 100, "again S1 and Tab Q9, and C-12")]])
        res = am.match_pdf(path, index)
        self.assertEqual(res["shared"], ["S1", "Q9"])
        self.assertEqual(res["counts"]["ambiguous"], 4)  # S1 twice, Q9 twice
        self.assertEqual(texts(res["links"]), ["C-12"])

    def test_no_shared_reference_found_gives_an_empty_list(self):
        path = self.make_pdf([[(72, 100, "see C-12 here")]])
        self.assertEqual(am.match_pdf(path, self.index)["shared"], [])

    def test_rect_excludes_surrounding_punctuation_and_includes_keyword(self):
        path = self.make_pdf([[(72, 100, "See (Exhibit C-12), and more")]])
        res = am.match_pdf(path, self.index)
        self.assertEqual(texts(res["links"]), ["Exhibit C-12"])
        self.assertRectClose(res["links"][0], self.search(path, 0, "Exhibit C-12")[0])

    def test_brace_rect_is_the_2_0_rect(self):
        # 2.0 hyperlinking.py: page.search_for(match.group(0)) -> braces included
        path = self.make_pdf([[(72, 100, "and {A3} and {C-12-45} also")]])
        res = am.match_pdf(path, self.index)
        self.assertEqual(texts(res["links"]), ["{A3}", "{C-12-45}"])
        self.assertRectClose(res["links"][0], self.search(path, 0, "{A3}")[0], "A3")
        self.assertRectClose(res["links"][1], self.search(path, 0, "{C-12-45}")[0], "C-12-45")
        self.assertEqual(res["links"][1]["toPage"], 45)

    def test_pin_cite_is_inside_the_rect(self):
        path = self.make_pdf([[(72, 100, "see C-12, p. 45 here")]])
        res = am.match_pdf(path, self.index)
        self.assertEqual(res["links"][0]["toPage"], 45)
        self.assertRectClose(res["links"][0], self.search(path, 0, "C-12, p. 45")[0])

    def test_reference_broken_over_a_line_gives_one_rect_per_line(self):
        path = self.make_pdf([[(72, 100, "The ref C-"), (72, 114, "12 continues here")]])
        res = am.match_pdf(path, self.index)
        links = res["links"]
        self.assertEqual(len(links), 2)
        self.assertEqual(targets(links), ["d2", "d2"])
        self.assertLess(links[0]["y1"], links[1]["y1"])
        # search_for("C-") finds nothing (MuPDF search skips a line-end
        # hyphen), so the expected boxes come from the word list.
        doc = fitz.open(path)
        try:
            words = {w[4]: fitz.Rect(w[:4]) for w in doc[0].get_text("words")}
        finally:
            doc.close()
        self.assertRectClose(links[0], words["C-"], "line 1")
        self.assertRectClose(links[1], words["12"], "line 2")
        self.assertEqual(res["counts"]["links"], 1)

    def test_no_text_pdf(self):
        doc = fitz.open()
        page = doc.new_page()
        page.draw_rect(fitz.Rect(10, 10, 200, 200), color=(0, 0, 0))
        path = os.path.join(self.tmp, "scan.pdf")
        doc.save(path)
        doc.close()
        res = am.match_pdf(path, self.index)
        self.assertEqual(res["pages"], 1)
        self.assertTrue(res["noText"])
        self.assertEqual(res["links"], [])
        self.assertEqual(res["counts"]["noTextPages"], 1)

    def test_partly_scanned_pdf_is_not_no_text(self):
        path = self.make_pdf([[(72, 100, "C-12")], []])
        res = am.match_pdf(path, self.index)
        self.assertFalse(res["noText"])
        self.assertEqual(res["counts"]["noTextPages"], 1)

    def test_self_link_flag_on_pdf(self):
        path = self.make_pdf([[(72, 100, "Exhibit C-12 header")]])
        res = am.match_pdf(path, self.index, file_id="d2", allow_self=False)
        self.assertEqual(res["links"], [])
        self.assertEqual(res["counts"]["selfSkipped"], 1)

    def test_rotated_page_native_and_2_0_rotation(self):
        path = self.make_pdf([[(72, 100, "Rotated {A3} text")]], rotation=90)
        native = am.match_pdf(path, self.index)["links"][0]
        rect = self.search(path, 0, "{A3}")[0]
        self.assertRectClose(native, rect, "native")
        rotated = am.match_pdf(path, self.index, rotate_like_20=True)["links"][0]
        cx, cy = (rect.x0 + rect.x1) / 2, (rect.y0 + rect.y1) / 2
        w, h = rect.width, rect.height
        self.assertRectClose(rotated, fitz.Rect(cx - h / 2, cy - w / 2, cx + h / 2, cy + w / 2), "2.0")


# --------------------------------------------------------------------------
# Rule 12: speed
# --------------------------------------------------------------------------
@unittest.skipUnless(HAS_FITZ, "PyMuPDF (fitz) not installed")
class BenchmarkTest(unittest.TestCase):
    PAGES = 300
    REFS_PER_PAGE = 20
    N_DOCS = 20000
    TARGET_PAGES_PER_SEC = 50.0

    def test_300_pages_20_refs_per_page_20000_documents(self):
        rnd = random.Random(20261215)
        letters = "ABDEFGHJKLMNPQSTUVWXY"  # no C / R: tabs must not collide with exhibits
        refs = []
        for i in range(self.N_DOCS):
            tab = "%s%d" % (letters[i % len(letters)], i // len(letters) + 1)
            exhibit = ("C-%d" if i % 2 == 0 else "R-%d") % (i // 2 + 1)
            refs.append(R("doc-%05d" % i, tab=tab, exhibit=exhibit))

        t0 = time.perf_counter()
        index = am.RefIndex(refs)
        t_index = time.perf_counter() - t0
        self.assertEqual(index.ambiguous, [])

        noise = ("the claimant submits that respondent agreed contract clause pursuant witness "
                 "statement paragraph under terms notice delivery 2019 15 300 dated").split()
        forms = (
            lambda r: "Exhibit %s" % r["exhibit"],
            lambda r: "(%s)," % r["exhibit"],
            lambda r: "{%s}" % r["exhibit"],
            lambda r: "Tab %s" % r["tab"],
            lambda r: "%s." % r["tab"],
            lambda r: "%s, p. %d" % (r["exhibit"], rnd.randint(1, 99)),
            lambda r: "{%s-%d}" % (r["exhibit"], rnd.randint(1, 99)),
            lambda r: "%s at pp %d-%d" % (r["exhibit"], 3, 5),
        )
        doc = fitz.open()
        inserted = 0
        for _ in range(self.PAGES):
            page = doc.new_page(width=595, height=842)
            lines = []
            ref_slots = set(rnd.sample(range(45 * 10), self.REFS_PER_PAGE))
            for ln in range(45):
                words = []
                for k in range(10):
                    if ln * 10 + k in ref_slots:
                        words.append(rnd.choice(forms)(rnd.choice(refs)))
                        inserted += 1
                    else:
                        words.append(rnd.choice(noise))
                lines.append(" ".join(words))
            page.insert_text((40, 50), "\n".join(lines), fontsize=8)
        tmp = tempfile.mkdtemp(prefix="autolink-bench-")
        try:
            path = os.path.join(tmp, "bench.pdf")
            doc.save(path)
            doc.close()
            t0 = time.perf_counter()
            res = am.match_pdf(path, index, file_id="doc-00000")
            dt = time.perf_counter() - t0
        finally:
            shutil.rmtree(tmp, ignore_errors=True)
        pps = self.PAGES / dt
        sys.stderr.write(
            "\nBENCHMARK: %d pages, %d refs inserted, %d docs (%d keys): index %.2fs, match %.2fs = %.1f pages/s, %d links\n"
            % (self.PAGES, inserted, self.N_DOCS, index.n_refs, t_index, dt, pps, res["counts"]["links"])
        )
        self.assertEqual(res["pages"], self.PAGES)
        self.assertEqual(res["counts"]["links"], inserted)
        self.assertEqual(res["counts"]["ambiguous"], 0)
        self.assertGreaterEqual(pps, self.TARGET_PAGES_PER_SEC)


class LinkByKindTest(unittest.TestCase):
    """v2.1 (owner 2026-12-15): link by tab references, exhibit numbers, or both."""

    REFS = [R("d1", tab="A3"), R("d2", exhibit="A-3"), R("d3", tab="B7"), R("d4", exhibit="C-12")]

    def test_both_by_default_and_a_shared_reference_is_ambiguous(self):
        matches, _ = find(" see B7 and C-12 and A3 ", self.REFS)
        self.assertEqual([(m["text"], m["target"]) for m in matches], [("B7", "d3"), ("C-12", "d4")])

    def test_tabs_only_links_no_exhibit_number(self):
        idx = am.RefIndex(self.REFS, kinds="T")
        matches, _ = am.find_matches(" see B7 and C-12 and A3 ", idx)
        self.assertEqual([(m["text"], m["target"], m["kind"]) for m in matches], [("B7", "d3", "T"), ("A3", "d1", "T")])
        self.assertEqual(idx.ambiguous, [])

    def test_exhibits_only_links_no_tab(self):
        idx = am.RefIndex(self.REFS, kinds="E")
        matches, _ = am.find_matches(" see B7 and C-12 and A3 ", idx)
        self.assertEqual([(m["text"], m["target"], m["kind"]) for m in matches], [("C-12", "d4", "E"), ("A3", "d2", "E")])

    def test_unknown_kinds_value_is_refused(self):
        with self.assertRaises(ValueError):
            am.RefIndex(self.REFS, kinds="X")


class SeveralExhibitNumbersTest(unittest.TestCase):
    """v2.1: every exhibit number of a document links to it (production joins them with " / " mostly)."""

    def parts(self, value):
        return am.split_exhibit_parts(value)

    def test_separators(self):
        self.assertEqual(self.parts("C-12 / CLA-4 / R-7"), ["C-12", "CLA-4", "R-7"])
        self.assertEqual(self.parts("C-12; R-4"), ["C-12", "R-4"])
        self.assertEqual(self.parts("C-12 & R-4"), ["C-12", "R-4"])
        self.assertEqual(self.parts("C-12 and R-4"), ["C-12", "R-4"])
        self.assertEqual(self.parts("C-12\nR-4"), ["C-12", "R-4"])
        self.assertEqual(self.parts("C-12 | R-4"), ["C-12", "R-4"])
        self.assertEqual(self.parts("R-176, 177"), ["R-176", "R-177"])

    def test_a_slash_without_spaces_stays_in_the_number(self):
        self.assertEqual(self.parts("RE-12/DOC/1/AB-12"), ["RE-12/DOC/1/AB-12"])
        self.assertEqual(self.parts("C-1/2 / R-4"), ["C-1/2", "R-4"])

    def test_each_exhibit_number_and_the_tab_link_the_same_document(self):
        matches, _ = find(" C-12 then CLA-4 then R-7 then A3 ", [R("d1", tab="A3", exhibit="C-12 / CLA-4 / R-7")])
        self.assertEqual([(m["text"], m["target"]) for m in matches],
                         [("C-12", "d1"), ("CLA-4", "d1"), ("R-7", "d1"), ("A3", "d1")])

    def test_tab_values_are_split_as_before(self):
        self.assertEqual(am.RefIndex([R("d1", tab="A / 1")]).n_refs, 1)


class DashPageTest(unittest.TestCase):
    """v2.1 (owner 2026-12-15): "A1-5" goes to document A1 at page 5, with or without braces."""

    REFS = [R("d1", tab="A1"), R("d15", tab="A15"), R("dc", tab="C"), R("dx", exhibit="C-12"), R("dk", exhibit="CLA-45")]

    def one(self, text):
        matches, _ = find(text, self.REFS)
        self.assertEqual(len(matches), 1, matches)
        m = matches[0]
        return m["text"], m["target"], m["toPage"]

    def test_bare_dash_page(self):
        self.assertEqual(self.one(" see A1-5 here "), ("A1-5", "d1", 5))

    def test_after_a_keyword(self):
        self.assertEqual(self.one(" see Tab A1-5 here "), ("Tab A1-5", "d1", 5))

    def test_in_braces_as_before(self):
        self.assertEqual(self.one(" see {A1-5} here "), ("{A1-5}", "d1", 5))

    def test_an_exact_reference_wins(self):
        self.assertEqual(self.one(" see C-12 here "), ("C-12", "dx", None))

    def test_a_dash_page_after_an_exhibit_number(self):
        self.assertEqual(self.one(" see CLA-45-1 here "), ("CLA-45-1", "dk", 1))

    def test_spaces_around_the_dash_are_not_a_page(self):
        self.assertEqual(self.one(" see A1 - 5 here "), ("A1", "d1", None))

    def test_more_after_the_number_is_not_a_page(self):
        self.assertEqual(self.one(" see A1-5a here ")[2], None)
        self.assertEqual(self.one(" see A1-5.2 here ")[2], None)

    def test_page_keyword_still_works(self):
        self.assertEqual(self.one(" see A1, p. 5 here "), ("A1, p. 5", "d1", 5))


if __name__ == "__main__":
    unittest.main()
