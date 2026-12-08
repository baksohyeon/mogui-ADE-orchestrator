#!/usr/bin/env python3
"""Shared masked-time patterns for the template's write warning hook."""

import re


# The masked-minute value is shared by the colon and Korean hour forms.
MASKED_MINUTE_FRAGMENT = r"(?:[0-5][xX*]|[xX*]{2}|[^\d\s:][xX*])"


def _ko(*codepoints):
    """Build Korean literals from code points so hook output remains English-only."""
    return "".join(chr(c) for c in codepoints)


KO_ABOUT = _ko(0xC57D)
KO_HOUR = _ko(0xC2DC)
KO_MINUTE = _ko(0xBD84)
KO_APPROX_SUFFIXES = "|".join(_ko(*c) for c in ((0xCBE4,), (0xACBD,), (0xBB34, 0xB835), (0xC988, 0xC74C)))
MASKED_CLOCK_RE = re.compile(
    r"(?<![\d:])(?:[01]?\d|2[0-3]):" + MASKED_MINUTE_FRAGMENT + r"(?=$|[\s.,;:!?])"
)
APPROX_CLOCK_RE = re.compile(
    r"(?<!\d)~\s*\d{1,2}:\d{2}|\b(?:about|around|approx\.?)\s+\d{1,2}:\d{2}|"
    + KO_ABOUT
    + r"\s*\d{1,2}:\d{2}"
)
APPROX_HOUR_KO_RE = re.compile(
    r"\d{1,2}"
    + KO_HOUR
    + r"(?:\s?\d{1,2}"
    + KO_MINUTE
    + r")?\s?(?:"
    + KO_APPROX_SUFFIXES
    + r")"
)
TIME_PATTERNS = (MASKED_CLOCK_RE, APPROX_CLOCK_RE, APPROX_HOUR_KO_RE)
