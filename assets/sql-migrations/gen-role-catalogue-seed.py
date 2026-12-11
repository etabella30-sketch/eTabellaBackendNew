"""Prints the 185 seed rows of public."PermissionCatalogue" (2026-12-09c_role_catalogue.up.sql).

Reads the CATS array of the admin redesign's RoleEdit.dc.html (the design file, data only) and prints one VALUES row per
permission, in CATS order:
    ('<cKey>', '<cHeading>', '<cGroup>', '<cLabel>', <bSensitive>, <nOrder>, <nPMid or NULL>),
The last row ends without a comma. The rows are pasted into the up script, so the keys there are fixed text; this script
is kept only so the seed can be derived again and compared.

Rules (task brief 2026-12-09 role creation flow, task 1):
  * cKey = <heading prefix>.<snake label>: lower case, apostrophes dropped, every other run of characters that are not
    a-z or 0-9 becomes one '_', no '_' at either end; at most 48 characters; unique.
  * Heading prefixes, in CATS order: case, people, access, docs, reader, work, rt, tr, pres, exp, act, box.
  * nPMid is set only on the rows whose CATS code is one of the 16 legacy permission modules (PermissionModule.cType):
    VC 16, RT 15, PT 5, UL 7, UM 8, PB 13, CP 14, PR 11, ED 10, AM 9, FDW 6, WS 1, CT 2, TS 3, SN 4, EP 12.
  * "Export annotated PDF" becomes key exp.marked_pdf, label "Export PDF with marks" (the UI says Mark, never annotation).
  * Expected totals: 185 rows, 12 headings, 59 sensitive, 16 with nPMid (the script stops when any differs).

Run (Python 3.7 or later; -I keeps the design file's folder off the import path):
    python -I gen-role-catalogue-seed.py "<path to RoleEdit.dc.html>"
"""
import json
import re
import sys

PREFIX = {
    'Case': 'case',
    'People and teams': 'people',
    'Roles and access': 'access',
    'Documents': 'docs',
    'Reader and analysis': 'reader',
    'Workspace': 'work',
    'Realtime': 'rt',
    'Transcripts': 'tr',
    'Presentation': 'pres',
    'Exports and outputs': 'exp',
    'Activity and notifications': 'act',
    'Venue boxes': 'box',
}
PMID = {'VC': 16, 'RT': 15, 'PT': 5, 'UL': 7, 'UM': 8, 'PB': 13, 'CP': 14, 'PR': 11,
        'ED': 10, 'AM': 9, 'FDW': 6, 'WS': 1, 'CT': 2, 'TS': 3, 'SN': 4, 'EP': 12}
RENAMED = {('exp', 'Export annotated PDF'): ('exp.marked_pdf', 'Export PDF with marks')}


def fail(msg):
    sys.stderr.write('gen-role-catalogue-seed: ' + msg + '\n')
    sys.exit(1)


def read_cats(path):
    with open(path, encoding='utf-8', newline='') as f:
        text = f.read()
    m = re.search(r'^\s*var CATS = (\[.*\]);\s*$', text, re.M)
    if not m:
        fail('no "var CATS = [...];" line in ' + path)
    return json.loads(m.group(1))


def snake(label):
    s = label.lower().replace("'", '').replace('’', '')
    return re.sub(r'[^a-z0-9]+', '_', s).strip('_')


def q(s):
    return "'" + s.replace("'", "''") + "'"


def main():
    if len(sys.argv) != 2:
        fail('usage: python -I gen-role-catalogue-seed.py "<path to RoleEdit.dc.html>"')
    cats = read_cats(sys.argv[1])
    rows = []
    for c in cats:
        heading = c['name']
        if heading not in PREFIX:
            fail('unknown heading %r' % heading)
        for g in c['groups']:
            for it in g['items']:
                label, sensitive, code = it['l'], it['s'], it['c']
                if not isinstance(sensitive, bool):
                    fail('item %r: "s" is not true or false' % label)
                if code and code not in PMID:
                    fail('item %r: unknown code %r' % (label, code))
                key = PREFIX[heading] + '.' + snake(label)
                key, label = RENAMED.get((PREFIX[heading], label), (key, label))
                rows.append((key, heading, g['title'], label, sensitive, len(rows) + 1, PMID.get(code) if code else None))

    keys = [r[0] for r in rows]
    if len(rows) != 185:
        fail('%d rows, expected 185' % len(rows))
    if len(set(r[1] for r in rows)) != 12 or [h for h in PREFIX] != list(dict.fromkeys(r[1] for r in rows)):
        fail('the headings are not the 12 expected, in order')
    if sum(1 for r in rows if r[4]) != 59:
        fail('%d sensitive rows, expected 59' % sum(1 for r in rows if r[4]))
    pm = [r[6] for r in rows if r[6] is not None]
    if sorted(pm) != list(range(1, 17)):
        fail('nPMid values %r, expected 1..16 once each' % sorted(pm))
    if len(set(keys)) != len(keys):
        fail('duplicate keys: %r' % sorted(k for k in set(keys) if keys.count(k) > 1))
    bad = [k for k in keys if len(k) > 48 or not re.fullmatch(r'[a-z]+\.[a-z0-9]+(_[a-z0-9]+)*', k)]
    if bad:
        fail('malformed or too long keys: %r' % bad)
    if any('annotat' in r[3].lower() for r in rows):
        fail('a label still says annotat...')
    for k in ('case.view_case', 'tr.publish_transcript', 'rt.stop_session', 'exp.marked_pdf'):
        if k not in keys:
            fail('key %s missing' % k)

    sys.stdout.reconfigure(encoding='utf-8', newline='\n')
    for i, r in enumerate(rows):
        line = '  (%s, %s, %s, %s, %s, %d, %s)' % (q(r[0]), q(r[1]), q(r[2]), q(r[3]), 'true' if r[4] else 'false',
                                                   r[5], 'NULL' if r[6] is None else str(r[6]))
        sys.stdout.write(line + (',' if i < len(rows) - 1 else '') + '\n')


if __name__ == '__main__':
    main()
