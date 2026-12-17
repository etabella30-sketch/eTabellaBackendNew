"""OCR engines. Each turns one upright page image into a text-only PDF page the size of the image (points =
pixels * 72 / dpi), plus the plain text, word count and mean confidence.

- PpOcrEngine: PP-OCRv6 small on ONNX Runtime (owner's choice 12-16). Uses OCRmyPDF 17.15's RapidOCR reader
  (read_page: lines fitted to the ink, table cells split, one thread per engine) and its fpdf2 text renderer, so the
  invisible text is placed word by word the way OCRmyPDF does it. Pinned to ocrmypdf==17.15.1: these are internal
  modules, so tests/test_ocr_engine.py fails loudly if an upgrade moves them.
- TesseractEngine: Tesseract with the fast English model ("Quick" runs, and the fallback when PP-OCRv6 fails).

Phase 0 on 46.202.166.124 (8 vCPU): PP-OCRv6 small 0.46 pages/s, Tesseract fast 2.9 pages/s, with 7 workers.
"""
import csv
import os
import statistics
import subprocess
import tempfile
import time
from dataclasses import asdict, dataclass
from pathlib import Path

import fitz
from PIL import Image

_THREAD_ENV = ('OMP_NUM_THREADS', 'OMP_THREAD_LIMIT', 'OPENBLAS_NUM_THREADS', 'MKL_NUM_THREADS')


def limit_threads():
    """One thread per OCR process: the worker runs one process per core, and ONNX Runtime or OpenCV starting their
    own thread pools pushed the load to 14 on 8 vCPU in Phase 0b."""
    for name in _THREAD_ENV:
        os.environ.setdefault(name, '1')
    try:
        import cv2
        cv2.setNumThreads(1)
    except Exception:  # OpenCV is a RapidOCR dependency; without it there is nothing to limit
        pass


@dataclass
class PageOcr:
    text_pdf: Path | None   # text-only page; None when no text was found
    text: str
    confidence: float | None  # mean word confidence 0-100; None when no words
    words: int
    seconds: float
    engine: str

    def to_json(self):
        d = asdict(self)
        d['text_pdf'] = self.text_pdf.name if self.text_pdf else None
        return d

    @classmethod
    def from_json(cls, d, folder):
        d = dict(d)
        d['text_pdf'] = Path(folder) / d['text_pdf'] if d.get('text_pdf') else None
        return cls(**d)


def render_page(page, dpi, path):
    """Draw the page as displayed (its /Rotate applied) in grey at `dpi`, as a PNG that records its resolution."""
    pix = page.get_pixmap(dpi=dpi, colorspace=fitz.csGRAY, alpha=False)
    pix.set_dpi(dpi, dpi)
    pix.save(str(path))
    return Path(path)


def _load_image(path):
    with Image.open(path) as im:
        img = im.convert('L') if im.mode in ('1', 'L', 'I', 'I;16', 'F') else im.convert('RGB')
        img.load()
    return img


class PpOcrEngine:
    """PP-OCRv6 small (or the model OCRmyPDF picks for a non-Latin script) on CPU."""

    def __init__(self, languages=('eng',), max_side_len=4000, model_dir=None):
        limit_threads()
        from ocrmypdf.exceptions import BadArgsError
        from ocrmypdf.rapidocr.engine import EngineConfig
        from ocrmypdf.rapidocr.languages import rec_model_for_languages
        try:
            rec = rec_model_for_languages(list(languages))
        except BadArgsError as exc:
            raise ValueError(str(exc)) from exc
        self.languages = tuple(languages)
        # max_side_len 4000 keeps a 300 dpi A4 page at full size: cutting it to OCRmyPDF's default 2000 lost
        # 4 points of words and 4 of numbers in Phase 0b
        self._config = EngineConfig(max_side_len=max_side_len, rec=rec,
                                    model_dir=Path(model_dir) if model_dir else None)
        if rec.ocr_version == 'PP-OCRv6':
            self.name = f'ppocrv6-{rec.model_type}'
        else:
            self.name = f'{rec.ocr_version.lower()}-{rec.model_type}-{rec.lang_type}'
        self._fonts = None

    def warm_up(self):
        """Read one made-up A4 page with text now, through the same path as a real page. On 46.202 a reading
        process's first page took 12 s and the next ones 5.5 s (models, text recognition and the text layer all start
        on first use); a reading process calls this when it starts, so every process pays that once, side by side."""
        with tempfile.TemporaryDirectory(prefix='etabella-ocr-warm-') as tmp:
            doc = fitz.open()
            try:
                page = doc.new_page(width=595, height=842)
                for k, line in enumerate(('Warm up page 1 of 1', 'Total due 12.34 on 01/03/2025',
                                          'The parties agree to the terms set out below')):
                    page.insert_text((72, 100 + 24 * k), line, fontsize=12)
                png = render_page(page, 300, Path(tmp) / 'warm.png')
            finally:
                doc.close()
            self.ocr(png, 300, Path(tmp) / 'warm.pdf')

    def _font_manager(self):
        if self._fonts is None:
            import ocrmypdf
            from ocrmypdf.font.multi_font_manager import MultiFontManager
            self._fonts = MultiFontManager(Path(ocrmypdf.__file__).parent / 'data')
        return self._fonts

    def ocr(self, image_path, dpi, out_pdf):
        from ocrmypdf.fpdf_renderer import Fpdf2PdfRenderer
        from ocrmypdf.rapidocr.engine import PageImage, read_page
        from ocrmypdf.rapidocr.output import ocr_tree_to_text
        t0 = time.perf_counter()
        tree = read_page(PageImage(_load_image(image_path), float(dpi)), self._config,
                         language=self.languages[0], page_number=0)
        words = tree.words
        if not words:
            return PageOcr(None, '', None, 0, round(time.perf_counter() - t0, 3), self.name)
        Fpdf2PdfRenderer(page=tree, dpi=float(dpi), multi_font_manager=self._font_manager(),
                         invisible_text=True).render(Path(out_pdf))
        confs = [w.confidence for w in words if w.confidence is not None]
        return PageOcr(Path(out_pdf), ocr_tree_to_text(tree), round(100 * statistics.mean(confs), 1) if confs else None,
                       len(words), round(time.perf_counter() - t0, 3), self.name)


class TesseractEngine:
    """Tesseract 5 with the fast model, one thread, writing its own text-only PDF."""

    def __init__(self, lang='eng', tessdata_dir=None, binary='tesseract', timeout=600):
        self.lang = lang
        self.tessdata_dir = tessdata_dir
        self.binary = binary
        self.timeout = timeout
        self.name = 'tesseract-fast'

    def ocr(self, image_path, dpi, out_pdf):
        out_pdf = Path(out_pdf)
        if out_pdf.suffix != '.pdf':
            raise ValueError('output must end in .pdf')
        base = str(out_pdf.with_suffix(''))
        cmd = [self.binary, str(image_path), base, '-l', self.lang, '--psm', '3', '--dpi', str(int(dpi))]
        if self.tessdata_dir:
            cmd += ['--tessdata-dir', str(self.tessdata_dir)]
        cmd += ['-c', 'textonly_pdf=1', 'pdf', 'tsv']
        t0 = time.perf_counter()
        done = subprocess.run(cmd, capture_output=True, text=True, timeout=self.timeout,
                              env=dict(os.environ, OMP_THREAD_LIMIT='1'))
        if done.returncode != 0:
            raise RuntimeError(f'tesseract exit {done.returncode}: {done.stderr.strip()[-300:]}')
        tsv = Path(base + '.tsv')
        lines, confs = {}, []
        with open(tsv, encoding='utf-8', errors='replace', newline='') as f:
            for row in csv.DictReader(f, delimiter='\t', quoting=csv.QUOTE_NONE):
                word = (row.get('text') or '').strip()
                try:
                    conf = float(row.get('conf') or -1)
                except ValueError:
                    conf = -1
                if word and conf >= 0:
                    confs.append(conf)
                    key = (row['page_num'], row['block_num'], row['par_num'], row['line_num'])
                    lines.setdefault(key, []).append(word)
        tsv.unlink(missing_ok=True)
        seconds = round(time.perf_counter() - t0, 3)
        if not confs:
            out_pdf.unlink(missing_ok=True)
            return PageOcr(None, '', None, 0, seconds, self.name)
        text = '\n'.join(' '.join(ws) for ws in lines.values()) + '\n'
        return PageOcr(out_pdf, text, round(statistics.mean(confs), 1), len(confs), seconds, self.name)


@dataclass(frozen=True)
class EngineSpec:
    """How to build an engine; picklable, so each worker process builds its own."""
    kind: str                       # 'ppocr' | 'tesseract'
    languages: tuple = ('eng',)
    max_side_len: int = 4000
    model_dir: str | None = None


_ENGINES = {}


def make_engine(spec):
    """One engine per setting per process (loading the PP-OCRv6 models takes seconds)."""
    if spec not in _ENGINES:
        if spec.kind == 'ppocr':
            _ENGINES[spec] = PpOcrEngine(spec.languages, spec.max_side_len, spec.model_dir)
        elif spec.kind == 'tesseract':
            _ENGINES[spec] = TesseractEngine('+'.join(spec.languages))
        else:
            raise ValueError(f'unknown OCR engine "{spec.kind}"')
    return _ENGINES[spec]
