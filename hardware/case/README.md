# 3D-Printed Case (v2)

Slim (**14 mm**), MagSafe-ready enclosure for the **Waveshare ESP32-S3 1.54" e-Paper AIoT board**, generated in **OpenSCAD** with **Claude Opus 5.5** across 7 millimeter-level iterations.

## Preview

| Printed Case (Dashboard) | Printed Case (Splash Screen) |
|---|---|
| ![Printed v2 case showing dashboard](images/v2_printed_dashboard.jpg) | ![Printed v2 case showing splash screen](images/v2_printed_splash.jpg) |

| CAD Preview — Front | CAD Preview — Inside |
|---|---|
| ![CAD preview front](images/preview_v7_front.png) | ![CAD preview inside](images/preview_v7_inside.png) |

## Files

| File | Description |
|---|---|
| [`AIscribe_case_body.stl`](AIscribe_case_body.stl) | Main case body with cutouts for the 1.54" e-paper display, USB-C port, buttons, microSD slot, and acoustic slots |
| [`AIpocketScribe_case_lid.stl`](AIpocketScribe_case_lid.stl) | Back lid with optional space for a MagSafe magnetic ring so the device can snap onto the back of a phone |

## What changed in v2

- **14 mm thick** (down from ~16–17 mm in v1) for a noticeably nicer feel in the hand
- Optional **MagSafe ring mount** on the back lid (note: standard adhesive MagSafe stickers work, though stronger magnets are recommended for a firmer hold)
- Clean front embossing ("AI PocketScribe") and microphone/speaker slots
- Generated in OpenSCAD with Claude Opus 5.5 (7 iterations)

## Printing notes

- Tested on standard FDM 3D printers (PLA or PETG both work well)
- Print the body face-down on a textured build plate for a clean front finish
- Add a MagSafe magnet ring to the back lid if you want phone attachment
