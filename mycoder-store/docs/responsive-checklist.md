# Responsive checklist — myCoder site

Device matrix (CSS px). Status updated after every audit/fix round.
Pass criteria per viewport: no element overflows the viewport horizontally
(outside intentional scrollable code/table areas), navigation usable
(links ≥900px, burger below), no clipped hero text, inputs don't trigger
iOS focus zoom on phones (font-size ≥ 16px).

## iPhone
- [x] iPhone SE — 375×667
- [x] iPhone 13/14/15 — 390×844
- [x] iPhone 14/15 Pro — 393×852
- [x] iPhone XR/11 — 414×896
- [x] iPhone Plus/Pro Max — 430×932
- [x] iPhone landscape — 844×390

## Android
- [x] Small Android — 320×640
- [x] Galaxy S — 360×800
- [x] Pixel 7/8 — 412×915
- [x] Galaxy Fold (front) — 280×653

## Tablets
- [x] iPad mini — 744×1133
- [x] iPad — 768×1024
- [x] iPad Pro 11" — 834×1112
- [x] iPad Pro 12.9" — 1024×1366
- [x] Tablet landscape — 1180×820

## Desktop
- [x] Laptop S — 1024×768
- [x] Laptop — 1280×800
- [x] Laptop L — 1440×900
- [x] Desktop FHD — 1920×1080
- [x] QHD — 2560×1440
- [x] Ultrawide — 3440×1440

## Rounds log
- Round 0 (audit, 21 viewports × 8 pages): DONE
  - Phones ≤430px: header overflows — burger off-screen, Buy button
    overflows at 320px (every page). Desktop/tablet clean except the
    decorative hero sweep (clipped by design, false positive).
  - /models phones: group/item heads overflow (title+count+price+chevron).
  - Inputs 14.72px everywhere → iOS focus zoom.
  - Page-enter animation inflates scrollWidth by 72px for 0.65s (masked
    by body overflow-x:hidden; probe settles it).
- Round 1 (header, catalog heads, inputs, hero): DONE — 20/21 viewports
  clean; only Galaxy Fold 280px /models price row still overflowed.
  Header: smaller brand/gaps ≤900px, Buy button hidden ≤480px (drawer
  keeps the CTA). Catalog heads wrap ≤620px. Inputs 16px ≤620px.
  Hero title scales down ≤400px.
- Round 2 (opened states): DONE — models group+item opened, FAQ opened,
  mobile drawer measured at 280/320/375/390/768: all fit. Fold fix:
  price on its own full-width row ≤400px.
- Round 3 (polish): DONE — theme toggle kept at 42px touch target;
  inputs extended to 16px at ≤1024px (iPhone landscape + tablets);
  full audit 21/21 viewports × 8 pages clean locally, then on prod.
