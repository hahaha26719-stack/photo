#!/usr/bin/env python3
"""Build the sponsor slides from a blank template + data (no hand-made pictures).

    template_blank.jpg   the background (logo, gold frame, leaves), no text
    sponsors.json        who sponsors what  (made from the spreadsheet with --import)
    make_slides.py       draws the text onto the template

One slide per date, YYYY-MM-DD.jpg (the frame shows it on that date):
    top     "Parness Hayom / <date> · <Hebrew date> / in honor of <honor>." and a gold line
    middle  that day's Sponsor of the Week and Sponsor of the Month (messages only)
    bottom  the Sponsors of the Year (names), from "year" in sponsors.json

Usage:
    python3 make_slides.py --import "Parness Hayom names 2026.ods"   # spreadsheet -> sponsors.json
    python3 make_slides.py --from 2026-09-01 --to 2027-06-30         # sponsors.json -> out/*.jpg
    python3 make_slides.py --sample                                  # one of each kind -> out/sample_*.jpg
    python3 make_slides.py --date 2026-12-29 --out /tmp/x.jpg        # just one date (used by the frame)

Needs: Pillow, pyluach (Hebrew months); pandas + odfpy only for --import.
"""
import argparse
import datetime as dt
import json
import os
import re
import sys

from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
TEMPLATE = os.path.join(HERE, "template_blank.jpg")
DATA = os.path.join(HERE, "sponsors.json")
OUT = os.path.join(HERE, "out")

NAVY = (20, 32, 60)
GOLD = (176, 138, 62)
CX = 960
TEXT_W = 1300                      # widest a line may be (inside the gold frame)
FONT_DIRS = [os.environ.get("SLIDE_FONT_DIR", ""), "/usr/share/fonts/truetype/liberation2",
             "/usr/share/fonts/truetype/liberation", "/usr/share/fonts/liberation-serif",
             os.path.join(HERE, "fonts")]


def font(size, bold=False):
    names = (["LiberationSerif-Bold.ttf"] if bold else []) + ["LiberationSerif-Regular.ttf", "DejaVuSerif.ttf"]
    for d in FONT_DIRS:
        for n in names:
            p = os.path.join(d, n)
            if d and os.path.exists(p):
                return ImageFont.truetype(p, size)
    sys.exit("No serif font found. Install fonts-liberation2, or set SLIDE_FONT_DIR.")


# ── drawing ──────────────────────────────────────────────────────────────────
def wrap(draw, text, f, width):
    words, lines, cur = text.split(), [], ""
    for w in words:
        t = (cur + " " + w).strip()
        if draw.textlength(t, font=f) <= width or not cur:
            cur = t
        else:
            lines.append(cur)
            cur = w
    return lines + ([cur] if cur else [])


def block(draw, text, top, bottom, size, min_size=34, bold=False, color=NAVY, max_lines=3, cx=CX, width=TEXT_W):
    """Draw text centred between top and bottom; shrink and wrap until it fits."""
    text = " ".join(str(text).split())
    for s in range(size, min_size - 1, -2):
        f = font(s, bold)
        lines = wrap(draw, text, f, width)
        lh = int(s * 1.18)
        if len(lines) <= max_lines and lh * len(lines) <= bottom - top:
            break
    y = top + ((bottom - top) - lh * len(lines)) // 2
    for ln in lines:
        w = draw.textlength(ln, font=f)
        draw.text((cx - w / 2, y), ln, font=f, fill=color)
        y += lh


DIVIDER = os.path.join(HERE, "divider.png")   # the template's thin gold line, as a difference image


def divider(im, cy):
    """Lay the template's thin gold line onto im, centred at height cy."""
    import numpy as np
    d = np.asarray(Image.open(DIVIDER).convert("RGB")).astype(float) - 128
    h, w, _ = d.shape
    x0, y0 = CX - w // 2, int(cy) - h // 2
    a = np.asarray(im).astype(float)
    a[y0:y0 + h, x0:x0 + w] = (a[y0:y0 + h, x0:x0 + w] + d).clip(0, 255)
    return Image.fromarray(a.astype("uint8"))


def new_slide():
    im = Image.open(TEMPLATE).convert("RGB")
    return im, ImageDraw.Draw(im)


def fmt(d):
    return f"{d.strftime('%B')} {d.day}, {d.year}"


_ZW = re.compile(r"[\u200b-\u200f\u2060\ufeff]")
HONOR_WORDS = ("yahrzeit", "yahrteit", "birthday", "birthdays", "anniversary", "bar", "bas")


def clean_honor(t):
    """'(6 Adar l) — Yahrzeit of X 2/15/86' -> 'Yahrzeit of X'"""
    t = _ZW.sub("", str(t or ""))
    if " — " in t:
        t = t.split(" — ", 1)[1]
    t = re.sub(r"\s+\d{1,2}/\d{1,2}/\d{2,4}\s*$", "", t)        # a stray birth date at the end
    t = re.sub(r"^Yahrteit\b", "Yahrzeit", " ".join(t.split()))
    return t.strip().rstrip(".")


def _phrase(h):
    """-> (group, text): group 'honor' (goes after 'in honor of'), 'memory', or 'own'."""
    low = h.lower()
    if low.startswith("in honor of "):
        return "honor", h[12:]
    if low.startswith("in memory of "):
        return "memory", h[13:]
    if low.split()[0] in HONOR_WORDS:
        return "honor", "the " + h[0].lower() + h[1:]
    if low.startswith(("in ", "dedicated", "l'ilui", "lilui")):
        return "own", h[0].lower() + h[1:]
    return "honor", h                               # a bare name


def _and(items):
    return items[0] if len(items) == 1 else " and ".join(items) if len(items) == 2 else ", ".join(items[:-1]) + ", and " + items[-1]


def honor_line(honors):
    seen, hs = set(), []
    for h in honors:
        h = clean_honor(h)
        if h and h.lower() not in seen:
            seen.add(h.lower()); hs.append(h)
    if not hs:
        return "in honor of Ohr Temimim students"
    groups = {"honor": [], "memory": [], "own": []}
    for h in hs:
        g, t = _phrase(h)
        groups[g].append(t)
    parts = []
    if groups["honor"]:
        parts.append("in honor of " + _and(groups["honor"]))
    if groups["memory"]:
        parts.append("in memory of " + _and(groups["memory"]))
    parts += groups["own"]
    return _and(parts) if len(parts) > 1 else parts[0]


def unique_honors(honors):
    seen, out = set(), []
    for h in honors:
        c = clean_honor(h)
        if c and c.lower() not in seen:
            seen.add(c.lower()); out.append(h)
    return out


def fits(text, top, bottom, size, min_size, max_lines, width=TEXT_W):
    """Would block() fit text without overflowing?"""
    dr = ImageDraw.Draw(Image.new("RGB", (8, 8)))
    for sz in range(size, min_size - 1, -2):
        f = font(sz)
        lines = wrap(dr, " ".join(text.split()), f, width)
        if len(lines) <= max_lines and int(sz * 1.18) * len(lines) <= bottom - top:
            return True
    return False


def pages(honors, with_cols):
    """Split a day's honors into as few slides as needed so each one stays readable."""
    hs = unique_honors(honors)
    box = (456, 566, 68, 40, 2) if with_cols else (470, 640, 78, 44, 3)
    if not hs or fits(honor_line(hs), *box):
        return [hs]
    out, cur = [], []
    for h in hs:
        if cur and not fits(honor_line(cur + [h]), *box):
            out.append(cur); cur = []
        cur.append(h)
    return out + [cur]


def day_slide(d, donor, honors):
    im, dr = new_slide()
    block(dr, f"Thank You {donor}" if donor else "Parness Hayom", 360, 500, 104, bold=False, max_lines=1)
    block(dr, f"for sponsoring {fmt(d)}", 540, 620, 66, max_lines=1)
    block(dr, honor_line(honors), 650, 880, 74, max_lines=3)
    return im


def week_slide(start, donor, message):
    end = start + dt.timedelta(days=6)
    im, dr = new_slide()
    block(dr, "Sponsor of the Week", 350, 430, 66, color=GOLD, max_lines=1)
    block(dr, donor or "", 428, 508, 64, max_lines=1)
    span = f"{start.strftime('%B')} {start.day} – {end.strftime('%B') + ' ' if end.month != start.month else ''}{end.day}, {end.year}"
    block(dr, f"Week of {span}", 540, 620, 60, max_lines=1)
    block(dr, message or "", 650, 880, 70, max_lines=3)
    return im


def month_slide(heb_name, year_label, donor, message):
    im, dr = new_slide()
    block(dr, "Sponsor of the Month", 350, 430, 66, color=GOLD, max_lines=1)
    block(dr, donor or "", 428, 508, 64, max_lines=1)
    block(dr, f"Month of {heb_name} {year_label}".strip(), 540, 620, 64, max_lines=1)
    block(dr, message or "", 650, 880, 70, max_lines=3)
    return im


def combined_slide(d, day, week, month, year=None, page=None):
    """One slide per date. Top: the day (message only, no donor name) with the English
    and Hebrew date. Middle: that day's week and month sponsors (message only), side by
    side, or one centred. Bottom: the yearly sponsors' names, on every slide.
    day = (donor, honors); week = (start, donor, message) or None;
    month = (name, year, donor, message) or None; year = {"title":..., "names":[...]} or None."""
    im, dr = new_slide()
    honors = day[1]
    cols = []
    if week:
        start, _wd, wm = week
        end = start + dt.timedelta(days=6)
        span = f"{start.strftime('%b')} {start.day} – {end.strftime('%b') + ' ' if end.month != start.month else ''}{end.day}"
        cols.append((f"Sponsor of the Week ({span})", wm))
    if month:
        name, _hy, _md, mm = month
        cols.append((f"Sponsor of the Month of {name}", mm))
    names = [n for n in (year or {}).get("names", []) if n]
    bottom = 856                                # middle section ends above the gold ornament (~y860)

    block(dr, "Parness Hayom", 296, 384, 92, max_lines=1)
    hd = heb_date(d)
    block(dr, f"{fmt(d)}  ·  {hd}" if hd else fmt(d), 386, 452, 54, min_size=36, max_lines=1)
    if cols:
        block(dr, honor_line(honors), 456, 566, 68, min_size=40, max_lines=2)
        line_y = 582
        width = 620 if len(cols) == 2 else 1250
        centres = [640, 1280] if len(cols) == 2 else [CX]
        if len(cols) == 2:   # thin gold line between the columns
            dr.line([(CX, 606), (CX, bottom - 6)], fill=GOLD, width=2)
        for (head, msg), cx in zip(cols, centres):
            block(dr, head, 598, 652, 50, min_size=30, color=GOLD, max_lines=1, cx=cx, width=width)
            block(dr, msg or "", 654, bottom, 52, min_size=28, max_lines=3, cx=cx, width=width)
    else:
        block(dr, honor_line(honors), 470, 640, 78, min_size=44, max_lines=3)
        line_y = 662
    im = divider(im, line_y)
    dr = ImageDraw.Draw(im)
    if page:   # "1 of 2" when a day's honors take more than one slide
        block(dr, f"{page[0]} of {page[1]}", line_y - 18, line_y + 18, 30, min_size=26, color=GOLD, max_lines=1, cx=1530, width=200)
    if names:
        joined = names[0] if len(names) == 1 else " and ".join(names) if len(names) == 2 else ", ".join(names[:-1]) + ", and " + names[-1]
        # below the gold ornament, between the leaves (left) and the ribbon (right)
        block(dr, (year or {}).get("title") or "Sponsors of the Year", 950, 986, 36, min_size=26, color=GOLD, max_lines=1, width=960)
        block(dr, joined, 986, 1032, 40, min_size=24, max_lines=1, width=960)
    return im


# ── Hebrew calendar ──────────────────────────────────────────────────────────
HEB = {"tishrei": "Tishrei", "cheshvan": "Cheshvan", "kislev": "Kislev", "teves": "Teves", "tevet": "Teves",
       "shvat": "Shvat", "shevat": "Shvat", "adar": "Adar", "adar i": "Adar I", "adar ii": "Adar II",
       "adar 1": "Adar I", "adar 2": "Adar II", "adar l": "Adar I", "adar ll": "Adar II",
       "nissan": "Nissan", "nisan": "Nissan", "iyar": "Iyar", "sivan": "Sivan", "tammuz": "Tammuz",
       "tamuz": "Tammuz", "av": "Av", "elul": "Elul"}
HEB_FIX = {"Adar 1": "Adar I", "Adar 2": "Adar II", "Nisan": "Nissan", "Tevet": "Teves",
           "Shevat": "Shvat", "Tamuz": "Tammuz"}
NAMED_DAYS = {"lag b'omer": "18 Iyar", "lag baomer": "18 Iyar", "rosh chodesh kislev": "30 Cheshvan"}


def _heb(d):
    try:
        from pyluach import dates
    except ImportError:          # no Hebrew calendar installed: slides still work, without it
        return None
    return dates.GregorianDate(d.year, d.month, d.day).to_heb()


def heb_month(d):
    h = _heb(d)
    return (HEB_FIX.get(h.month_name(), h.month_name()), h.year) if h else (None, None)


def heb_date(d):
    """'23 Kislev 5787' ('' if the Hebrew calendar isn't installed)"""
    h = _heb(d)
    return f"{h.day} {HEB_FIX.get(h.month_name(), h.month_name())} {h.year}" if h else ""


def heb_keys(d):
    """The 'day Month' keys that fall on date d, e.g. ['6 Adar I', '6 Adar'] in a leap year.
    Plain 'Adar' means Adar I in a leap year (as in the 2027 sheet); 'Adar I/II' mean Adar
    in a regular year. A '30th' that a month doesn't have this year moves to the 1st of
    the next month."""
    h = _heb(d)
    if not h:
        return []
    m = HEB_FIX.get(h.month_name(), h.month_name())
    keys = [f"{h.day} {m}"]
    if m == "Adar I":
        keys.append(f"{h.day} Adar")
    if m == "Adar":
        keys += [f"{h.day} Adar I", f"{h.day} Adar II"]
    if h.day == 1:
        p = _heb(d - dt.timedelta(days=1))
        if p.day == 29:                       # last month had no 30th this year
            pm = HEB_FIX.get(p.month_name(), p.month_name())
            keys.append(f"30 {pm}")
            if pm == "Adar I":
                keys.append("30 Adar")
    return keys


def heb_key(text):
    """'6 Adar l' / '(29 Adar 1)' / '11 shvat' / "Lag B'Omer" -> '6 Adar I' etc., or None."""
    t = text.strip().strip("()").strip()
    if t.lower() in NAMED_DAYS:
        return NAMED_DAYS[t.lower()]
    m = re.match(r"^(\d{1,2})\s+([A-Za-z]+(?:\s+(?:I{1,2}|l{1,2}|1|2))?)$", t)
    if not m:
        return None
    mon = HEB.get(m.group(2).lower())
    return f"{int(m.group(1))} {mon}" if mon else None


def month_entry(months, name):
    """Sponsor for a Hebrew month; in a leap year "Adar" also covers Adar I and Adar II."""
    if not name:
        return None
    return months.get(name) or (months.get("Adar") if name.startswith("Adar") else None)


# ── data ─────────────────────────────────────────────────────────────────────
def load():
    with open(DATA) as f:
        return json.load(f)


def honors_for(d, data):
    """Honors for date d, from: this exact date, its Hebrew date (every year), and its
    English month-day (every year)."""
    out = []
    out += data.get("dates", {}).get(d.isoformat(), {}).get("honors", [])
    for k in heb_keys(d):
        out += data.get("heb_days", {}).get(k, {}).get("honors", [])
    out += data.get("days", {}).get(d.strftime("%m-%d"), {}).get("honors", [])
    return unique_honors(out)


def week_for(day, data):
    """The week sponsor whose 7 days (start..start+6) contain day; the latest start wins.
    Weeks: 'weeks' keyed YYYY-MM-DD (that year) or MM-DD (every year), 'heb_weeks' keyed
    by Hebrew date (every year)."""
    best = None
    for back in range(7):
        s = day - dt.timedelta(days=back)
        cands = [data.get("weeks", {}).get(s.isoformat()), data.get("weeks", {}).get(s.strftime("%m-%d"))]
        cands += [data.get("heb_weeks", {}).get(k) for k in heb_keys(s)]
        for w in cands:
            if w:
                return s, w                      # nearest start = latest week
    return best, None


def slide_for(d, data):
    """The slide(s) for date d: one image, or several if the day has many honors."""
    s, w = week_for(d, data)
    name, hy = heb_month(d)
    m = month_entry(data.get("months", {}), name)
    week = (s, w.get("donor", ""), w.get("message", "")) if w else None
    month = (name, hy, m.get("donor", ""), m.get("message", "")) if m else None
    groups = pages(honors_for(d, data), bool(week or month))
    ims = [combined_slide(d, ("", g), week, month, data.get("year"),
                          page=(i + 1, len(groups)) if len(groups) > 1 else None)
           for i, g in enumerate(groups)]
    return ims, week, month


def build(frm, to):
    """Slides for each date: YYYY-MM-DD.jpg (+ YYYY-MM-DD_2.jpg ... for long days)."""
    data = load()
    os.makedirs(OUT, exist_ok=True)
    n = with_week = with_month = multi = 0
    d = frm
    while d <= to:
        ims, week, month = slide_for(d, data)
        for i, im in enumerate(ims):
            im.save(f"{OUT}/{d.isoformat()}{'' if i == 0 else f'_{i + 1}'}.jpg", quality=90)
        n += 1; with_week += bool(week); with_month += bool(month); multi += len(ims) > 1
        d += dt.timedelta(days=1)
    print(f"made slides for {n} days in {OUT} ({with_week} with a week sponsor, {with_month} with a month sponsor, {multi} split over 2+ slides)")


def one(day, out):
    """Render one date. Writes out (and out_2.jpg, ... for long days), atomically, and
    prints the file names in order (the frame shows them in turn)."""
    ims, _, _ = slide_for(day, load())
    base, ext = os.path.splitext(out)
    paths = [out] + [f"{base}_{i + 1}{ext}" for i in range(1, len(ims))]
    for im, p in zip(ims, paths):
        tmp = p + ".part.jpg"
        im.save(tmp, quality=92)
        os.replace(tmp, p)
    for i in range(len(ims) + 1, 10):                       # pages left over from before
        old = f"{base}_{i}{ext}"
        if os.path.exists(old):
            os.remove(old)
    print("\n".join(paths))


def import_names(txt):
    """names_YYYY.txt (typed from 'Names Organized') -> sponsors.json, keeping 'year'."""
    data = load() if os.path.exists(DATA) else {}
    out = {"months": {}, "weeks": {}, "heb_weeks": {}, "heb_days": {}, "days": {},
           "dates": {k: v for k, v in data.get("dates", {}).items()},
           "unassigned": [], "ads": [], "year": data.get("year", {"title": "Sponsors of the Year", "names": []})}
    # the 2026 English-date entries (Sep-Dec 2026) stay as one-time dates
    for k, v in data.get("days", {}).items():
        if re.match(r"^(09|10|11|12)-\d\d$", k) and v.get("honors"):
            out["dates"].setdefault(f"2026-{k}", {"honors": v["honors"]})
    unplaced = []
    for raw in open(txt, encoding="utf-8"):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        kind, rest = line.split(None, 1) if " " in line else (line, "")
        key, _, text = rest.partition("|")
        key, text = key.strip(), text.strip()
        if kind == "month":
            out["months"][HEB.get(key.lower(), key)] = {"donor": "", "message": text}
        elif kind == "week":
            hk = heb_key(key)
            if hk:
                out["heb_weeks"][hk] = {"donor": "", "message": text}
            else:
                out["weeks"][key[-5:]] = {"donor": "", "message": text}
        elif kind == "any":
            out["unassigned"].append(text)
        elif kind == "ad":
            out["ads"].append(text)
        elif kind == "day":
            label = text.split(" — ", 1)[0] if " — " in text else ""
            hk = heb_key(label) if label else None
            if hk:
                lst = out["heb_days"].setdefault(hk, {"honors": []})["honors"]
            else:                                  # no Hebrew date: same English date every year
                lst = out["days"].setdefault(key[5:], {"honors": []})["honors"]
                if label:
                    unplaced.append((key, text))
            h = clean_honor(text)
            if h.lower() not in [clean_honor(x).lower() for x in lst]:
                lst.append(h)
    with open(DATA, "w") as f:
        json.dump(out, f, indent=1, ensure_ascii=False)
    print(f"sponsors.json: {len(out['heb_days'])} Hebrew dates, {len(out['days'])} English dates, "
          f"{len(out['dates'])} one-time dates, {len(out['weeks'])} weeks, {len(out['months'])} months, "
          f"{len(out['unassigned'])} without a date, {len(out['ads'])} ads")
    for k, t in unplaced:
        print("  couldn't read the Hebrew date, kept on the English date:", k, "|", t)


def sample():
    os.makedirs(OUT, exist_ok=True)
    day_slide(dt.date(2026, 12, 18), "Mr. and Mrs. Sample Donor", ["Yahrzeit of Sample ben Sample"]).save(f"{OUT}/sample_day.jpg", quality=90)
    week_slide(dt.date(2026, 12, 6), "Rabbi and Mrs. Sample", "In honor of the sample family").save(f"{OUT}/sample_week.jpg", quality=90)
    month_slide("Kislev", 5787, "Mr. Sample Sponsor", "In memory of Sample ben Sample").save(f"{OUT}/sample_month.jpg", quality=90)
    combined_slide(dt.date(2026, 12, 8), ("Mr. and Mrs. Sample Donor", ["Yahrzeit of Sample ben Sample"]),
                   (dt.date(2026, 12, 6), "Rabbi and Mrs. Sample", "In honor of the sample family"),
                   ("Kislev", 5787, "Mr. Sample Sponsor", "In memory of Sample ben Sample"),
                   {"names": ["Mr. and Mrs. Sample Yearly", "Mr. and Mrs. Second Sample"]}).save(f"{OUT}/sample_combined.jpg", quality=90)
    print("made out/sample_day.jpg, sample_week.jpg, sample_month.jpg, sample_combined.jpg")


# ── spreadsheet import ───────────────────────────────────────────────────────
MONTHS = {m.lower(): i for i, m in enumerate(
    ["january", "february", "march", "april", "may", "june", "july", "august",
     "september", "october", "november", "december"], 1)}
MON3 = {k[:3]: v for k, v in MONTHS.items()}


def _norm(s):
    return re.sub(r"[^a-z0-9]", "", str(s).lower())


def _md(v):
    """'Sep 8' / 'April 25' / a date cell -> 'MM-DD'."""
    if hasattr(v, "month"):
        return f"{v.month:02d}-{v.day:02d}"
    m = re.match(r"^\s*([A-Za-z]+)\.?\s+(\d{1,2})", str(v))
    if m and m.group(1).lower()[:3] in MON3:
        return f"{MON3[m.group(1).lower()[:3]]:02d}-{int(m.group(2)):02d}"
    return None


def do_import(ods):
    import pandas as pd
    x = pd.ExcelFile(ods, engine="odf")
    names = pd.read_excel(x, sheet_name="Names_organized", header=None)
    # donor names: newest yearly sheet, matched by the message text
    yearly = [s for s in x.sheet_names if re.match(r"^\d{4}", s)]
    newest = max(yearly, key=lambda s: int(s[:4]))
    cal = pd.read_excel(x, sheet_name=newest, header=None)
    hdr = [str(h).strip().lower() for h in cal.iloc[0]]
    col = lambda name: hdr.index(name) if name in hdr else None
    cl, ct, cf, ch, cm = col("last name"), col("title"), col("first name"), col("her name"), col("message")
    donors = {}
    for _, r in cal.iloc[1:].iterrows():
        msg = r[cm] if cm is not None else None
        if not isinstance(msg, str) or not msg.strip():
            continue
        parts = [r[c] for c in (ct, cf) if c is not None and isinstance(r[c], str) and r[c].strip()]
        last = r[cl] if cl is not None and isinstance(r[cl], str) else ""
        donor = " ".join(p.strip() for p in parts + [last.strip()]).strip()
        if donor:
            donors[_norm(msg)] = re.sub(r"\s+", " ", donor)

    out = {"months": {}, "weeks": {}, "days": {}}
    section, cur_month = None, None
    for _, r in names.iterrows():
        a, b, c = r[0], r[1], r[2]
        sa = str(a).strip() if not (isinstance(a, float)) else ""
        if sa.lower() == "month of":
            section = "months"; continue
        if sa.lower() == "week of":
            section = "weeks"; continue
        if sa.lower() in MONTHS:
            section, cur_month = "days", MONTHS[sa.lower()]
        if section == "months" and sa and isinstance(b, str):
            name = HEB.get(sa.lower(), sa)
            out["months"][name] = {"donor": donors.get(_norm(b), ""), "message": b.strip()}
        elif section == "weeks" and isinstance(b, str):
            k = _md(a)
            if k:
                out["weeks"][k] = {"donor": donors.get(_norm(b), ""), "message": b.strip()}
        elif section == "days" and cur_month and isinstance(c, str):
            try:
                day = int(float(b))
            except (TypeError, ValueError):
                continue
            k = f"{cur_month:02d}-{day:02d}"
            e = out["days"].setdefault(k, {"donor": "", "honors": []})
            e["honors"].append(c.strip())
            if not e["donor"]:
                e["donor"] = donors.get(_norm(c), "")
        elif sa and not isinstance(b, str) and section in ("months", "weeks"):
            section = None if sa.lower() not in MONTHS else section
    if os.path.exists(DATA):          # keep the yearly sponsors typed in by hand
        with open(DATA) as f:
            out["year"] = json.load(f).get("year", {"title": "Sponsors of the Year", "names": []})
    with open(DATA, "w") as f:
        json.dump(out, f, indent=1, ensure_ascii=False)
    n_d = sum(1 for v in out["days"].values() if v["donor"])
    print(f"sponsors.json: {len(out['months'])} months, {len(out['weeks'])} weeks, {len(out['days'])} days "
          f"(donor names found: {sum(1 for v in out['months'].values() if v['donor'])} months, "
          f"{sum(1 for v in out['weeks'].values() if v['donor'])} weeks, {n_d} days) from sheets Names_organized + {newest}")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--import", dest="ods")
    ap.add_argument("--names", help="names_YYYY.txt -> sponsors.json")
    ap.add_argument("--from", dest="frm")
    ap.add_argument("--to")
    ap.add_argument("--sample", action="store_true")
    ap.add_argument("--date", help="render just this date (YYYY-MM-DD) ...")
    ap.add_argument("--out", help="... to this file")
    ap.add_argument("--data", help="sponsor data file (default: sponsors.json next to this script)")
    a = ap.parse_args()
    if a.data:
        DATA = a.data
    if a.date and a.out:
        one(dt.date.fromisoformat(a.date), a.out)
        sys.exit(0)
    if a.ods:
        do_import(a.ods)
    if a.names:
        import_names(a.names)
    if a.sample:
        sample()
    if a.frm and a.to:
        build(dt.date.fromisoformat(a.frm), dt.date.fromisoformat(a.to))
    if not (a.ods or a.names or a.sample or (a.frm and a.to) or (a.date and a.out)):
        ap.print_help()
