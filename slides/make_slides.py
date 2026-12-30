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


def honor_line(honors):
    honors = [h.strip().rstrip(".") for h in honors if h and h.strip()]
    if not honors:
        return "in honor of Ohr Temimim students"
    joined = honors[0] if len(honors) == 1 else (
        " and ".join(honors) if len(honors) == 2 else ", ".join(honors[:-1]) + ", and " + honors[-1])
    first = joined.split()[0].lower()
    lead = "" if first in ("in", "dedicated", "l'ilui", "lilui") else "in honor of the "
    return lead + joined[0].lower() + joined[1:] if lead else joined[0].upper() + joined[1:]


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


def combined_slide(d, day, week, month, year=None):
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
        block(dr, honor_line(honors), 456, 566, 68, min_size=36, max_lines=2)
        line_y = 582
        width = 620 if len(cols) == 2 else 1250
        centres = [640, 1280] if len(cols) == 2 else [CX]
        if len(cols) == 2:   # thin gold line between the columns
            dr.line([(CX, 606), (CX, bottom - 6)], fill=GOLD, width=2)
        for (head, msg), cx in zip(cols, centres):
            block(dr, head, 598, 652, 50, min_size=30, color=GOLD, max_lines=1, cx=cx, width=width)
            block(dr, msg or "", 654, bottom, 52, min_size=28, max_lines=3, cx=cx, width=width)
    else:
        block(dr, honor_line(honors), 470, 640, 78, min_size=40, max_lines=2)
        line_y = 662
    im = divider(im, line_y)
    dr = ImageDraw.Draw(im)
    if names:
        joined = names[0] if len(names) == 1 else " and ".join(names) if len(names) == 2 else ", ".join(names[:-1]) + ", and " + names[-1]
        # below the gold ornament, between the leaves (left) and the ribbon (right)
        block(dr, (year or {}).get("title") or "Sponsors of the Year", 950, 986, 36, min_size=26, color=GOLD, max_lines=1, width=960)
        block(dr, joined, 986, 1032, 40, min_size=24, max_lines=1, width=960)
    return im


# ── Hebrew months ────────────────────────────────────────────────────────────
HEB = {"tishrei": "Tishrei", "cheshvan": "Cheshvan", "kislev": "Kislev", "teves": "Teves", "tevet": "Teves",
       "shvat": "Shvat", "shevat": "Shvat", "adar": "Adar", "adar i": "Adar I", "adar ii": "Adar II",
       "nissan": "Nissan", "nisan": "Nissan", "iyar": "Iyar", "sivan": "Sivan", "tammuz": "Tammuz",
       "av": "Av", "elul": "Elul"}


HEB_FIX = {"Adar 1": "Adar I", "Adar 2": "Adar II", "Nisan": "Nissan", "Tevet": "Teves",
           "Shevat": "Shvat", "Tamuz": "Tammuz"}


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


def month_entry(months, name):
    """Sponsor for a Hebrew month; in a leap year "Adar" also covers Adar I and Adar II."""
    if not name:
        return None
    return months.get(name) or (months.get("Adar") if name.startswith("Adar") else None)


# ── data ─────────────────────────────────────────────────────────────────────
def load():
    with open(DATA) as f:
        return json.load(f)


def week_for(day, weeks):
    """weeks: {"MM-DD": {...}} -> the entry whose 7 days (start..start+6) contain day."""
    for k, v in weeks.items():
        m, dd = map(int, k.split("-"))
        for y in (day.year, day.year - 1):
            try:
                s = dt.date(y, m, dd)
            except ValueError:
                continue
            if s <= day <= s + dt.timedelta(days=6):
                return s, v
    return None, None


def slide_for(d, data):
    """The combined slide for date d, from the sponsor data."""
    days, weeks, months = data.get("days", {}), data.get("weeks", {}), data.get("months", {})
    e = days.get(d.strftime("%m-%d"), {})
    s, w = week_for(d, weeks)
    name, hy = heb_month(d)
    m = month_entry(months, name)
    week = (s, w.get("donor", ""), w.get("message", "")) if w else None
    month = (name, hy, m.get("donor", ""), m.get("message", "")) if m else None
    return combined_slide(d, (e.get("donor", ""), e.get("honors", [])), week, month, data.get("year")), week, month


def build(frm, to):
    """One slide per date (YYYY-MM-DD.jpg) with that day's, week's and month's sponsors."""
    data = load()
    os.makedirs(OUT, exist_ok=True)
    n = with_week = with_month = 0
    d = frm
    while d <= to:
        im, week, month = slide_for(d, data)
        im.save(f"{OUT}/{d.isoformat()}.jpg", quality=90)
        n += 1; with_week += bool(week); with_month += bool(month)
        d += dt.timedelta(days=1)
    print(f"made {n} slides in {OUT} ({with_week} include a week sponsor, {with_month} a month sponsor)")


def one(day, out):
    """Render one date to out (written atomically, so the frame never shows half a file)."""
    im, _, _ = slide_for(day, load())
    tmp = out + ".part.jpg"
    im.save(tmp, quality=92)
    os.replace(tmp, out)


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
    if a.sample:
        sample()
    if a.frm and a.to:
        build(dt.date.fromisoformat(a.frm), dt.date.fromisoformat(a.to))
    if not (a.ods or a.sample or (a.frm and a.to) or (a.date and a.out)):
        ap.print_help()
