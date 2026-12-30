# Sponsor slides

The frame builds each day's slide itself from:

- `template_blank.jpg`: the background (logo, gold frame, leaves), no text
- `sponsors.json`: the sponsors (daily honors, weekly, monthly, yearly)
- `make_slides.py`: draws the text onto the template
- `divider.png`: the thin gold line under the day's honor

Days are matched by their Hebrew date (every year); entries without one use the English date.
Change a sponsor on the frame's web page (Tools → **Edit sponsors**), or edit
`/opt/slideshow/slides/sponsors.json`. The screen updates within a minute.

Install on the frame (as root):

    curl -fsSL https://raw.githubusercontent.com/hahaha26719-stack/photo/main/frame-opt-slideshow/install-slides.sh | bash

Other uses:

    python3 make_slides.py --import "Parness Hayom names 2026.ods"   # spreadsheet -> sponsors.json (keeps "year")
    python3 make_slides.py --date 2026-12-29 --out /tmp/x.jpg        # one slide
    python3 make_slides.py --from 2026-09-01 --to 2027-06-30         # all slides -> out/

`sponsors.json`: days and weeks are keyed `MM-DD` and repeat every year; months
by Hebrew month name ("Adar" also covers Adar I/II); `year.names` is a list.
