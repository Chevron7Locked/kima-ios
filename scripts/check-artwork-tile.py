#!/usr/bin/env python3
"""Kima artwork-tile guardrail: a clipShape(RoundedRectangle) with a hairline strokeBorder
within a few lines is `.kimaArtworkTile(cornerRadius:)` spelled by hand. Covers and card
plates that clip their content call the primitive; the few plates that can't sit in BASELINE
with their reason. Exit 0 = clean, 1 = a new hand-spelled pair. Stdlib-only.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent / "Kima"

# The named owner spells the pair once, on purpose.
EXEMPT = {ROOT / "DesignSystem" / "KimaArtworkTile.swift"}

BASELINE = {
    # Plates the primitive can't draw. A new entry needs its one-line why.
    "DesignSystem/PaletteBackdropGradient.swift":  "clips only the gradient behind the content, not the content",
    "Player/PlayerSharedViews.swift":              "deliberate 0.5pt sleeve frame — documented treatment",
}

CLIP = re.compile(r"clipShape\(RoundedRectangle")
HAIRLINE = re.compile(r"strokeBorder\(KimaColor\.hairline")
WINDOW = 8  # lines after the clip in which the stroke still reads as the pair


def main() -> int:
    offenders = []
    hits = 0
    for path in sorted(ROOT.rglob("*.swift")):
        if path in EXEMPT:
            continue
        rel = str(path.relative_to(ROOT))
        lines = path.read_text(encoding="utf-8").splitlines()
        for i, line in enumerate(lines):
            if not CLIP.search(line):
                continue
            window = lines[i:i + WINDOW + 1]
            stroke = next((j for j in range(1, len(window)) if HAIRLINE.search(window[j])), None)
            if stroke is None:
                continue
            hits += 1
            if rel not in BASELINE:
                offenders.append(f"Kima/{rel}:{i + 1} clipShape + hairline strokeBorder "
                                 f"(+{stroke} lines) — use .kimaArtworkTile(cornerRadius:)")

    for o in offenders:
        print(o)
    if offenders:
        print(f"\nhand-spelled artwork tile: {len(offenders)} new site(s). "
              "The pair has a name — `.kimaArtworkTile()` (Kima/DesignSystem/KimaArtworkTile.swift); "
              "a genuinely non-artwork plate joins BASELINE with its reason.", file=sys.stderr)
        return 1

    print(f"artwork tiles clean: {hits} baselined plate(s), no hand-spelled pairs outside the primitive")
    return 0


if __name__ == "__main__":
    sys.exit(main())
