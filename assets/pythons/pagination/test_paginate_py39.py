"""paginate.py must run on Python 3.9 (2026-12-07).

The Docker base image (monorepo-base) has Python 3.9.2. Before 3.12 an f-string may not contain a string that uses
its own quote character, e.g. f'{os.getenv('ROOT_PATH')}': that is a SyntaxError on 3.9, so every stamp failed there.
`ast.parse(feature_version=(3, 9))` does not catch this on a newer Python, so this test reads the tokens itself.

Run:  python -m unittest assets/pythons/pagination/test_paginate_py39.py   (needs Python 3.12+ to tokenize f-strings)
"""
import os
import sys
import tokenize
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'paginate.py')


def quote_of(token_text):
    """The quote character of a string or f-string start token (after its prefix letters)."""
    body = token_text.lstrip('rRbBuUfF')
    return body[:3] if body[:3] in ('"""', "'''") else body[:1]


def pre312_fstring_problems(path):
    """Lines where a string inside an f-string reuses a quote of an enclosing f-string (fine only from 3.12)."""
    problems = []
    open_quotes = []
    with open(path, 'rb') as f:
        for tok in tokenize.tokenize(f.readline):
            name = tokenize.tok_name[tok.type]
            if name in ('STRING', 'FSTRING_START') and open_quotes:
                q = quote_of(tok.string)
                if any(q[0] == outer[0] for outer in open_quotes):
                    problems.append(tok.start[0])
            if name == 'FSTRING_START':
                open_quotes.append(quote_of(tok.string))
            elif name == 'FSTRING_END':
                open_quotes.pop()
    return problems


@unittest.skipIf(sys.version_info < (3, 12), 'needs the 3.12 tokenizer (on 3.9 the script itself is the test: it must compile)')
class PaginateRunsOnPython39(unittest.TestCase):

    def test_the_checker_finds_the_old_mistake(self):
        import tempfile
        with tempfile.NamedTemporaryFile('w', suffix='.py', delete=False, encoding='utf-8') as f:
            f.write("import os\nx = f'{os.getenv('A')}b'\ny = f\"{os.getenv('A')}b\"\n")
        try:
            self.assertEqual(pre312_fstring_problems(f.name), [2])
        finally:
            os.unlink(f.name)

    def test_paginate_has_no_fstring_that_needs_python_312(self):
        self.assertEqual(pre312_fstring_problems(SCRIPT), [])


class PaginateCompilesHere(unittest.TestCase):

    def test_paginate_compiles(self):
        with open(SCRIPT, encoding='utf-8') as f:
            compile(f.read(), SCRIPT, 'exec')


if __name__ == '__main__':
    unittest.main()
