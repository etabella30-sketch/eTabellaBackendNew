
import fitz  # Import the fitz library
import math
import sys
import json
import re
import logging
from datetime import datetime, timedelta
import time
import concurrent.futures
import os
import shutil
import boto3
from botocore.client import Config
import gc
from pydo import Client

def get_date():
    
    # Get the current time with the desired timezone
    date = datetime.now()
    
    # Extract date components
    year = date.year
    month = date.month
    day = date.day

    return f"{year:04d}-{month:02d}-{day:02d}"

lgfile = get_date()

log_dir = f"{os.getenv('ROOT_PATH')}logs/{get_date()}/"
lgfile = get_date()

log_file = os.path.join(log_dir, f'{lgfile}.log')



def hex_to_rgba(hex_color):
    hex_color = hex_color.lstrip('#')
    r = int(hex_color[0:2], 16) / 255.0
    g = int(hex_color[2:4], 16) / 255.0
    b = int(hex_color[4:6], 16) / 255.0
    return (r, g, b)

# Stamp style (Admin > Case > Documents, 2026-12-07): the fonts PyMuPDF has built in, and the 2.0 names mapped to the
# nearest one. Anything else gets the default, Helvetica.
FONTS = {
    'helv': 'helv', 'helvetica': 'helv', 'arial': 'helv', 'verdana': 'helv', 'hebo': 'hebo',
    'tiro': 'tiro', 'times': 'tiro', 'georgia': 'tiro', 'tibo': 'tibo',
    'cour': 'cour', 'courier': 'cour', 'cobo': 'cobo',
}


def font_for(ft):
    return FONTS.get(str(ft or '').strip().lower(), 'helv')


def colour_or_none(value, default):
    """A colour for the stamp: None when transparent ('transparent' or '#rrggbb00'), the colour of '#rrggbb' or
    '#rrggbbaa', and `default` for anything else (as before: short forms such as '#fff' keep the default)."""
    v = str(value or '').strip().lower()
    if v == 'transparent' or (len(v) == 9 and v.startswith('#') and v[7:9] == '00'):
        return None
    if len(v) > 6:
        try:
            return hex_to_rgba(v)
        except ValueError:
            return default
    return default


def rotate_rect(rect, angle, center):
    # Calculate the coordinates of the four corners of the rectangle
    x1, y1, x2, y2 = rect.x0, rect.y0, rect.x1, rect.y1

    # Translate to the origin
    x1 -= center[0]
    y1 -= center[1]
    x2 -= center[0]
    y2 -= center[1]

    # Rotate the coordinates
    x1_rotated = x1 * math.cos(math.radians(angle)) - y1 * math.sin(math.radians(angle))
    y1_rotated = x1 * math.sin(math.radians(angle)) + y1 * math.cos(math.radians(angle))
    x2_rotated = x2 * math.cos(math.radians(angle)) - y2 * math.sin(math.radians(angle))
    y2_rotated = x2 * math.sin(math.radians(angle)) + y2 * math.cos(math.radians(angle))

    # Translate back to the original position
    x1_rotated += center[0]
    y1_rotated += center[1]
    x2_rotated += center[0]
    y2_rotated += center[1]

    # Create a new rotated rectangle
    rotated_rect = fitz.Rect(min(x1_rotated, x2_rotated), min(y1_rotated, y2_rotated), max(x1_rotated, x2_rotated), max(y1_rotated, y2_rotated))

    return rotated_rect


def get_rect(page, text_width, text_height, font_size):
    margin = 5
    rect_height = text_height + 2 * margin
    rect_width = text_width + 2 * margin
    x0 = page.rect.width - rect_width - margin
    y0 = page.rect.height - rect_height - margin
    x1 = x0 + rect_width
    y1 = y0 + rect_height
    return fitz.Rect(x0, y0, x1, y1)

def get_text_dimensions(text, font_size):
    text_width = fitz.get_text_length(text, fontsize=font_size)
    text_height = font_size
    return text_width, text_height




def remove_old_pagination(page, old_prefix, old_prefix_start, page_number):
    """
    Removes old pagination more carefully to prevent PDF deterioration.
    Uses a white rectangle overlay instead of redaction which can be less destructive.
    
    Args:
        page: The PDF page object
        old_prefix: The prefix of the old page number
        old_prefix_start: Starting number for old pagination
        page_number: Current page number being processed
    """
    if not old_prefix or not old_prefix_start or int(old_prefix_start) <= 0:
        return

    old_start = page_number + int(old_prefix_start)
    search_text = f"{old_prefix}-{old_start}"
    
    # Find all instances of the old page number
    text_instances = page.search_for(search_text)
    
    if text_instances:
        for inst in text_instances:
            # Add some padding to the rectangle
            padding = 2
            rect = fitz.Rect(
                inst.x0 - padding,
                inst.y0 - padding,
                inst.x1 + padding,
                inst.y1 + padding
            )
            
            # Instead of redaction, use a white rectangle overlay
            # This is less destructive to the PDF structure
            page.draw_rect(
                rect,
                color=(1, 1, 1),  # White color
                fill=(1, 1, 1),   # White fill
                overlay=True      # Place on top
            )
            
            
def to_excel_suffix(n: int) -> str:
    # Convert a 1-based index to an Excel-style suffix:
    # 1 -> 'A', 26 -> 'Z', 27 -> 'AA', etc.
    s = ""
    while n > 0:
        n -= 1  # zero-base for modulo
        s = chr(65 + (n % 26)) + s
        n //= 26
    return s
def suffix_to_number(s: str) -> int:
    # Convert an Excel-style suffix to a 1-based index:
    # 'A' -> 1, 'Z' -> 26, 'AA' -> 27, etc.
    num = 0
    for ch in s.upper():
        num = num * 26 + (ord(ch) - 64)
    return num


def add_footer_polygon(doc, start_page, end_page, footer_text,old_prefix,old_prefix_start, font_size):
    # Open the PDF

    # Define the font
        font_name = font_name_cfg
        font = fitz.Font(font_name)  # Create a font object

        batch_start_time = time.time()  # Start time for the batch        
        for page_number in range(start_page, end_page):
            # Get the current page
            # page = doc[page_number]   
            # if old_prefix !='' and old_prefix_start and int(old_prefix_start) > 0:
            #     old_start = page_number + int(old_prefix_start)
                
            #     # sys.stderr.write(f"Step 3 {old_prefix}-{old_start} \n")
            #     text_instances = page.search_for(f"{old_prefix}-{old_start}")
            #     if text_instances:
            #         # print(f"Redacting old pagination '{old_prefix}-{old_start}' from page {old_start}...")
            #         for inst in text_instances:
            #             # Redact old pagination
            #             page.add_redact_annot(inst, fill=(1, 1, 1))
            #             page.apply_redactions()  
            page = doc[page_number]
        
            # Remove old pagination more carefully
            # remove_old_pagination(page, old_prefix, old_prefix_start, page_number)
            
            # Only wrap contents if necessary
            if page.is_wrapped:
                page.wrap_contents()  
            rotation = page.rotation
            margin = font_size/2  # Margin around the text
            if not bIslater:
                text = f"{footer_text}-{page_number + int(startPg)}"
            else:    
                print(f'step 1 ${prefix} {page_number}')
                startIndex = suffix_to_number(startPg)
                print(f'step 1 {prefix} {page_number}')
                newIndex = startIndex + page_number
                print(f'step 1 ${prefix} {startIndex} {newIndex}')
                text = to_excel_suffix(newIndex)
                text = f'{footer_text}-{prefix}{text}'
                print(f'step 1 {text}')
            # text = f"{footer_text}-{page_number + int(startPg)}"
            
            text_dimensions = get_text_dimensions(text, font_size)
            # text_width = font.text_length(text, font_size)  # Width of the text
            # text_height = font_size  # Height of the text            
            text_width, text_height = text_dimensions  # Use precomputed dimensions
            # text_width = text_width + margin
            width, height = text_width + 2 * margin, text_height + 2 * margin
            # width, height = text_width + text_height, text_height + text_height

            x0,y0 = (margin/2) + margin_h,page.rect.height - height-(margin/2) - margin_v
            rect = fitz.Rect(x0 + (margin/2), y0, x0 + width + (margin/2), y0 + height)
            poly_rect = fitz.Rect(x0 + (margin/2), y0 + height - (margin - margin/3), x0 + width + (margin/2), y0 -(margin - margin/3))      

            if pg_position =='BL':
                if rotation == 90:
                    x0,y0 = page.rect.height - (width/2 + height) + (margin + margin_v),page.rect.width -(width/2 + height ) + (margin + margin_h) 
                    rect = fitz.Rect(x0 , y0 , x0 + width , y0 + height)
                    poly_rect = fitz.Rect(x0 -(margin - margin/3), y0, x0 + width -(margin - margin/3), y0 + height)
                if rotation == 180:
                    x0,y0 = page.rect.width -  width - (margin + margin_h),margin +  margin_v
                    rect = fitz.Rect(x0 , y0 - (margin/3), x0 + width , y0 + height - (margin - margin/3) )
                    poly_rect = fitz.Rect(x0 , y0 + height, x0 + width , y0)
                if rotation == 270:
                    x0,y0 = - width/2 + height - (margin -margin_v),(width/2) -(margin - margin_h)
                    rect = fitz.Rect(x0 - (margin - margin/3), y0, x0 + width - (margin - margin/3), y0 + height )
                    poly_rect = fitz.Rect(x0, y0 + height, x0 + width , y0)
                
            if pg_position =='BR':
                x0,y0 = page.rect.width -(width) - (margin + margin_h),page.rect.height - height - (margin + margin_v)
                rect = fitz.Rect(x0 , y0 + (margin/2), x0 + width , y0 + height + (margin/2))
                poly_rect = fitz.Rect(x0 , y0 + height , x0 + width, y0)
            
                if rotation == 90:
                    x0,y0 =page.rect.height-(width/2 + height) + (margin - margin_v),width/2 - (margin - margin_h)
                    rect = fitz.Rect(x0 +(margin - margin/2), y0 , x0 + width +(margin - margin/3), y0 + height)
                    poly_rect = fitz.Rect(x0, y0 + height, x0 + width, y0)
                if rotation == 180:                
                    x0,y0 = margin + margin_h,margin + margin_v
                    rect = fitz.Rect(x0   , y0 - (margin - margin/3), x0 + width , y0 + height- (margin - margin/3))
                    poly_rect = fitz.Rect(x0 , y0 + height , x0 + width , y0 )           
                if rotation == 270:
                    x0,y0 = - width/2 + height/2 + (margin + margin_v),page.rect.width - ((width/2 + height )) + (margin - margin_h)
                    rect = fitz.Rect(x0 -(margin - margin/3), y0 , x0 + width - (margin - margin/3), y0 + height)
                    poly_rect = fitz.Rect(x0, y0 + height, x0 + width , y0)

            if pg_position =='TR':
                x0,y0 = page.rect.width - width  - (margin) - margin_h, (margin) + margin_v
                rect = fitz.Rect(x0 , y0 + (margin/2), x0 + width , y0 + height + (margin/2))
                poly_rect = fitz.Rect(x0 , y0 + height , x0 + width, y0 )
                            
                if rotation == 90:
                    x0,y0 = - width/2 + height - (margin - margin_v),width/2 - (margin - margin_h)
                    rect = fitz.Rect(x0 + (margin/2), y0, x0 + width + (margin/2), y0 + height )
                    poly_rect = fitz.Rect(x0, y0 + height, x0 + width , y0)
                if rotation == 180:
                    x0,y0 = margin  + margin_h,page.rect.height - (height) - (margin + margin_v)
                    rect = fitz.Rect(x0 , y0 - (margin - margin/3), x0 + width , y0 + height - (margin - margin/3))
                    poly_rect = fitz.Rect(x0 , y0 + height, x0 + width , y0 )
                    
                if rotation == 270:
                    x0,y0 = page.rect.height -(width/2+height) + (margin - margin_v) ,page.rect.width -(width/2+height) + (margin -margin_h)
                    rect = fitz.Rect(x0 -(margin - margin/3), y0, x0 + width -(margin - margin/3), y0 + height)
                    poly_rect = fitz.Rect(x0, y0 + height, x0 + width , y0)

            if pg_position =='TL':
                x0,y0 = (margin) + margin_h, (margin) + margin_v
                
                rect = fitz.Rect( x0, y0 + (margin/2) , x0 + width , y0 + height +(margin/2) )
                poly_rect = fitz.Rect( x0 , y0 , x0 + width , y0 + height  )
                
                if rotation == 90:
                    x0,y0 =  -(width/2 - height) - (margin - margin_v), page.rect.width - (width/2 + height ) + (margin - margin_h)
                    rect = fitz.Rect(x0 + (margin - margin/3), y0 , x0 + width + (margin - margin/3), y0 + height)
                    poly_rect = fitz.Rect(x0 , y0 + height , x0 + width , y0)
                if rotation == 180:
                    x0,y0 = page.rect.width -(width+margin) - margin_h,page.rect.height - (height+margin) - margin_v
                    rect = fitz.Rect(x0 , y0 - (margin - margin/3), x0 + width , y0 + height - (margin - margin/3))
                    poly_rect = fitz.Rect(x0 , y0 + height, x0 + width , y0 )
                    
                if rotation == 270:
                    x0,y0 = page.rect.height -(width/2 + height) + (margin- margin_v),(width/2) - (margin -  margin_h)
                    rect = fitz.Rect(x0 -(margin - margin/3), y0 , x0 + width -(margin - margin/3), y0 + height)
                    poly_rect = fitz.Rect(x0, y0 + height , x0 + width , y0 )

            center = ((rect.x0 + rect.x1) / 2, (rect.y0 + rect.y1) / 2)
            poly_center = ((poly_rect.x0 + poly_rect.x1) / 2, (poly_rect.y0 + poly_rect.y1) / 2)
            rotated_rect = rotate_rect(rect, rotation, center)        
            poly_rotated_rect = rotate_rect(poly_rect, rotation, poly_center)       
            points = [
                fitz.Point(poly_rotated_rect[0], poly_rotated_rect[1]), 
                fitz.Point(poly_rotated_rect[2], poly_rotated_rect[1]),
                fitz.Point(poly_rotated_rect[2],poly_rotated_rect[3]), 
                fitz.Point(poly_rotated_rect[0], poly_rotated_rect[3])
            ]
            if border_color is not None or background_color is not None:  # a transparent box draws nothing
                annot = page.draw_rect(poly_rotated_rect, color=border_color, fill=background_color, overlay=True)  # 'Square'

            insert_txt = page.insert_textbox(rotated_rect, text, fontname=font_name, fontsize=font_size, align=fitz.TEXT_ALIGN_CENTER,rotate=rotation,color=text_color)

            
        batch_end_time = time.time()  # End time for the batch
        return batch_end_time - batch_start_time  # Return the time taken for this batch

    
def unshare_page_contents(doc):
    """Give each page its own /Contents before it is stamped (2026-12-07).

    Some PDFs (PDFsam: production tab A8, 404 blank even pages) point many pages at ONE indirect /Contents object, an
    array of streams. PyMuPDF adds the stamp's stream to that array, so every one of those pages showed every page's
    number. Each such page gets a direct array (or, for a shared stream, a one-element array) of the same streams:
    what the page shows is unchanged, but what is added to it now stays on that page. Returns how many pages changed.
    """
    users = {}
    for pno in range(doc.page_count):
        kind, value = doc.xref_get_key(doc.page_xref(pno), 'Contents')
        if kind == 'xref':
            users.setdefault(int(value.split()[0]), []).append(pno)
    changed = 0
    for xref, pages in users.items():
        if len(pages) < 2:
            continue
        if doc.xref_is_stream(xref):
            own = f'[{xref} 0 R]'
        else:
            own = doc.xref_object(xref, compressed=True).strip()
            if not own.startswith('['):
                continue  # not an array nor a stream: leave the page as it is
        for pno in pages:
            doc.xref_set_key(doc.page_xref(pno), 'Contents', own)
            changed += 1
    return changed


def insert_footer_parallel(pdf_path, footer_text,old_prefix,old_prefix_start, font_size=10, batch_size=10):
    try:
        
        dir_name = os.path.dirname(pdf_path)
        base_name = os.path.basename(pdf_path)
        file_name, file_ext = os.path.splitext(base_name)
        total_start_time = time.time()  
        doc = fitz.open(pdf_path)
        total_pages = len(doc)
        unshared = unshare_page_contents(doc)  # before the pages are stamped in parallel
        if unshared:
            logging.info(f"Gave {unshared} pages their own content (they shared it with other pages).")


        max_workers = os.cpu_count()/2
        cumulative_time = 0  # Initialize cumulative time for "work done"

        with concurrent.futures.ThreadPoolExecutor(max_workers=max_workers) as executor:
            futures = {}
            for start_page in range(0, total_pages, batch_size):
                end_page = min(start_page + batch_size, total_pages)
                future = executor.submit(add_footer_polygon, doc, start_page, end_page, footer_text,old_prefix,old_prefix_start, font_size)
                futures[future] = (start_page, end_page)

            for future in concurrent.futures.as_completed(futures):
                batch_time = future.result()
                start_page, end_page = futures[future]
                cumulative_time += batch_time  # Increment cumulative time

        total_end_time = time.time()  # Wall-clock time for the entire process
        total_time = total_end_time - total_start_time
        if old_prefix and old_prefix !='':
            logging.info(f"PDF Save with clear gurbage.")
            doc.save(output_path,  garbage=4,deflate=True)
            doc.close()
        else:
            logging.info(f"PDF Save without clear gurbage.")
            doc.save(output_path, deflate=True)
            doc.close()
        return True

    except FileNotFoundError:
        error = json.dumps({"code":-1,"err":f"The file '{pdf_path}' does not exist."})
        logging.error(f"The file '{pdf_path}' does not exist.")
        sys.stderr.write(f"{error}")
    except Exception as e:
        logging.error(f"{e}")
        error = json.dumps({"code":-2,"err":f"{e}"})
        sys.stderr.write(f"{error}")
    # P-3: the caller (Node) reads the exit code; a caught error must not look like success.
    return False
        
# ---- What the stamp shows (redesigned Pagination dialog, owner prototype 2026-12-15) ---------------------------------
# jPagination.label: 'tab' (tab reference only, as before), 'exhibit' (exhibit number only) or 'both'. A long reference
# is wrapped and/or made smaller, never shortened; when it still does not fit the file is not stamped and the script
# exits EXIT_NO_FIT, so Node lists it for review. The rules match the dialog's preview (pagination-label.ts).
LABELS = ('tab', 'exhibit', 'both')
LAYOUTS = ('separate', 'single', 'stack')
CORNERS = ('TL', 'TR', 'BL', 'BR')
SIZE_MIN, SIZE_MAX = 6, 72
LINE_HEIGHT = 1.22
MAX_LINES = 3
BAND_HEIGHT = 68
MARGIN_X = 30
MARGIN_Y = 26
GAP = 25
EXIT_NO_FIT = 3


def flag(value, default):
    """A yes/no setting: true/false, or the text 'true'/'false'; anything else is `default`."""
    if isinstance(value, bool):
        return value
    text = str(value).strip().lower()
    if text == 'true':
        return True
    if text == 'false':
        return False
    return default


def size_or(value, default):
    """A whole text size from 6 to 72 (number or text), else `default`."""
    text = str(value if value is not None else '').strip()
    if text.isdigit() and SIZE_MIN <= int(text) <= SIZE_MAX:
        return int(text)
    return default


def one_line(text):
    return ' '.join(str(text or '').split())


def other_corner(taken):
    return 'BR' if taken == 'TR' else 'TR'


def label_options(style):
    """The stamp settings, each checked: an unknown value gets the default (an unknown label = tab reference only)."""
    style = style if isinstance(style, dict) else {}
    label = style.get('label') if style.get('label') in LABELS else 'tab'
    position = style.get('position') if style.get('position') in CORNERS else 'BR'
    ex_position = style.get('exPosition') if style.get('exPosition') in CORNERS else 'TR'
    if ex_position == position:
        ex_position = other_corner(position)
    return {
        'label': label,
        'layout': style.get('layout') if style.get('layout') in LAYOUTS else 'separate',
        'position': position,
        'exPosition': ex_position,
        'size': size_or(style.get('fs'), 16),
        'exSize': size_or(style.get('exFs'), 14),
        'exPage': flag(style.get('exPage'), False),
        'wrap': flag(style.get('wrap'), True),
        'shrink': flag(style.get('shrink'), True),
        'minSize': size_or(style.get('minFs'), 10),
    }


def label_groups(o, tab, exhibit, number):
    """The references one page shows: a list of (corner, [(text, size), ...]); several items = lines of one block."""
    tab_label = '%s-%s' % (tab, number)
    if o['label'] == 'tab' or not exhibit:
        return [(o['position'], [(tab_label, o['size'])])]
    if o['label'] == 'exhibit':
        return [(o['position'], [('%s-%s' % (exhibit, number), o['size'])])]
    if o['layout'] == 'separate':
        ex_text = '%s-%s' % (exhibit, number) if o['exPage'] else exhibit
        return [(o['position'], [(tab_label, o['size'])]), (o['exPosition'], [(ex_text, o['exSize'])])]
    if o['layout'] == 'stack':
        return [(o['position'], [(exhibit, o['exSize']), (tab_label, o['size'])])]
    return [(o['position'], [('%s / %s-%s' % (tab, exhibit, number), o['size'])])]


def split_reference(text):
    """The pieces a reference may be broken between: after a space, '/' or '-'."""
    return re.findall(r'[^ /-]+[ /-]*|[ /-]+', text) or [text]


def wrap_text(text, size, width, wrap, measure):
    if measure(text, size) <= width:
        return [text]
    if not wrap:
        return None
    lines, current = [], ''
    for part in split_reference(text):
        if measure(part.rstrip(), size) > width:
            return None
        if current and measure((current + part).rstrip(), size) > width:
            lines.append(current.rstrip())
            current = part
        else:
            current += part
    if current:
        lines.append(current.rstrip())
    return lines


def fit_group(items, width, o, measure):
    """The lines [(text, size), ...] of one block within `width`, or None when it does not fit."""
    floor = lambda size: min(o['minSize'], size)
    steps = max([0] + [size - floor(size) for _, size in items]) if o['shrink'] else 0
    for d in range(steps + 1):
        lines, ok = [], True
        for text, size in items:
            s = max(floor(size), size - d)
            wrapped = wrap_text(text, s, width, o['wrap'], measure)
            if not wrapped:
                ok = False
                break
            lines.extend((t, s) for t in wrapped)
        height = sum(s * LINE_HEIGHT for _, s in lines)
        if ok and len(lines) <= MAX_LINES and height <= BAND_HEIGHT:
            return lines
    return None


def fit_labels(groups, page_width, o, measure):
    """[(corner, lines or None)]; two blocks on the same edge (top or bottom) get half the width each."""
    full = page_width - 2 * MARGIN_X
    fitted = []
    for corner, items in groups:
        shared = any(other != corner and other[0] == corner[0] for other, _ in groups)
        fitted.append((corner, fit_group(items, (full - GAP) / 2.0 if shared else full, o, measure)))
    return fitted


def page_number_text(index):
    """The page number part of page `index` (0-based): 12, or with later pages the prefix and letters (5A)."""
    if bIslater:
        return '%s%s' % (prefix, to_excel_suffix(suffix_to_number(startPg) + index))
    return str(index + int(startPg))


def measurer(font_name):
    font = fitz.Font(font_name)
    return lambda text, size: font.text_length(text, fontsize=size)


def tab_fits_as_before(pdf_path, o, tab, font_name):
    """Tab reference only, on one line at its size on every page: the stamp is drawn exactly as before."""
    if o['label'] != 'tab':
        return False
    measure = measurer(font_name)
    try:
        doc = fitz.open(pdf_path)
    except Exception:
        return True  # the stamp as before reports the missing or broken file
    try:
        for pno in range(doc.page_count):
            if measure('%s-%s' % (tab, page_number_text(pno)), o['size']) > doc[pno].rect.width - 2 * MARGIN_X:
                return False
        return True
    finally:
        doc.close()


def draw_block(page, corner, lines, font_name):
    """One block of lines in a corner, as the reader sees the page (its rotation applied), upright."""
    width, height = page.rect.width, page.rect.height
    measure = measurer(font_name)
    total = sum(size * LINE_HEIGHT for _, size in lines)
    top = MARGIN_Y if corner[0] == 'T' else height - MARGIN_Y - total
    derotate = page.derotation_matrix
    for text, size in lines:
        w = measure(text, size)
        x = width - MARGIN_X - w if corner[1] == 'R' else MARGIN_X
        if border_color is not None or background_color is not None:
            box = fitz.Rect(x - 3, top - 1, x + w + 3, top + size * LINE_HEIGHT + 1) * derotate
            page.draw_rect(box.normalize(), color=border_color, fill=background_color, overlay=True)
        point = fitz.Point(x, top + size) * derotate
        page.insert_text(point, text, fontname=font_name, fontsize=size, rotate=page.rotation, color=text_color)
        top += size * LINE_HEIGHT


def insert_labels(pdf_path, o, tab, exhibit, font_name):
    """Stamps every page with its references. 'ok', 'no-fit' (nothing written) or 'error'."""
    doc = None
    try:
        doc = fitz.open(pdf_path)
        measure = measurer(font_name)
        plan = []
        for pno in range(doc.page_count):
            fitted = fit_labels(label_groups(o, tab, exhibit, page_number_text(pno)), doc[pno].rect.width, o, measure)
            for corner, lines in fitted:
                if lines is None:
                    logging.error('Reference does not fit at %s on page %d' % (corner, pno + 1))
                    return 'no-fit'
            plan.append(fitted)
        unshared = unshare_page_contents(doc)
        if unshared:
            logging.info(f"Gave {unshared} pages their own content (they shared it with other pages).")
        for pno, fitted in enumerate(plan):
            page = doc[pno]
            if not page.is_wrapped:
                page.wrap_contents()
            for corner, lines in fitted:
                draw_block(page, corner, lines, font_name)
        doc.save(output_path, deflate=True)
        return 'ok'
    except Exception as e:
        logging.error(f"{e}")
        sys.stderr.write(json.dumps({"code": -2, "err": f"{e}"}))
        return 'error'
    finally:
        if doc is not None:
            doc.close()


footer_text = ""  # Your footer text
old_prefix = ""
old_prefix_start = ""
font_size = 24
pg_position ='TL'
margin_v = 0
margin_h = 0
text_color=(1.0, 0.49411764705882355, 0.38823529411764707,1.0)
background_color = hex_to_rgba('#ffffff')   
border_color = hex_to_rgba('#ffffff')
font_name_cfg = 'helv'

jsonData_str = sys.argv[1]
data = json.loads(jsonData_str)

download_path = (f'{data["input"]}')  # Path to download PDF
output_path = (f'{data["output"]}')   # Path for processed PDF

if sys.argv[2]:
    log_dir= f'{log_dir}{sys.argv[2]}/files'
    log_file = f'{log_dir}/{data["nID"]}.log' 

    # Ensure the log directory exists
os.makedirs(log_dir, exist_ok=True)
logging.basicConfig(
    filename=log_file,  # Specify the log file name
    level=logging.INFO,   # Set the logging level (e.g., INFO, WARNING, ERROR)
    format='%(asctime)s [%(levelname)s]: %(message)s'  # Define log message format
)

prefix =''
bIslater=False
# for data in jsonData:   
if "cRefpage" in data and "cTab" in data and data["cRefpage"] and len(data["cRefpage"]) > 0 and len(data["cTab"]) > 0:        
    jPagination = data["jPagination"]
    footer_text = data["cTab"]  # Your footer text
    # old_prefix = data["cPTab"]  # Your footer text
    # old_prefix_start = data["nPStart"]
    font_size = int(jPagination["fs"])
    pg_position =jPagination["position"]
    margin_v = 0
    margin_h = 25
    # the number itself is never transparent; the box and its border may be (2026-12-07)
    text_color = colour_or_none(jPagination.get("fc"), text_color) or text_color
    background_color = colour_or_none(jPagination.get("bc"), background_color)
    border_color = colour_or_none(jPagination.get("cb"), border_color)
    font_name_cfg = font_for(jPagination.get("ft"))
    if data.get('bislater', False) and data['bislater'] and data['bislater'] == True:  
        bIslater =data['bislater']      
        startPg = data['suffix']
        prefix = data['prefix']
    else:
        startPg = int(data["cRefpage"].split('-')[0])    
    logging.info(f'Pagination start {data["cPath"]}')
    label_opts = label_options(jPagination)
    exhibit_text = one_line(data.get('cExhibit')) if label_opts['label'] != 'tab' else ''
    if tab_fits_as_before(download_path, label_opts, footer_text, font_name_cfg):
        stamped = insert_footer_parallel(download_path, footer_text,old_prefix,old_prefix_start, font_size)
    else:
        outcome = insert_labels(download_path, label_opts, one_line(footer_text), exhibit_text, font_name_cfg)
        if outcome == 'no-fit':
            logging.error(f'Pagination not done, a reference does not fit {data["cPath"]}')
            sys.exit(EXIT_NO_FIT)
        stamped = outcome == 'ok'
    logging.info(f'Pagination end {data["cPath"]}')
    output_file_key = data["cPath"]
    # P-3: exit 1 unless a non-empty stamped PDF was written, so Node records the file as failed.
    if not stamped or not os.path.isfile(output_path) or os.path.getsize(output_path) == 0:
        logging.error(f'Pagination failed {data["cPath"]}')
        sys.exit(1)
else:
    logging.warning(f"Pagination not done parameters not proper")
    error = json.dumps({"code":-1,"err":'Pagination not done parameters not proper'})
    sys.stdout.write(error)
    sys.exit(2)
