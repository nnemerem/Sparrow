#!/usr/bin/env python3
"""Print a bounded, redacted Supabase CLI log as GitHub workflow annotations.

The input log can contain sensitive command output and is never echoed directly.
Redaction values come from the step environment; response bodies are not requested
or printed by this helper.
"""

import argparse
import os
from pathlib import Path
import re
from urllib.parse import quote


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("log", type=Path)
    parser.add_argument("level", choices=("notice", "warning", "error"))
    parser.add_argument("max_lines", type=int, nargs="?", default=30)
    args = parser.parse_args()
    if args.max_lines < 1:
        parser.error("max_lines must be positive")

    text = args.log.read_text(errors="replace") if args.log.exists() else ""
    for variable in (
        "SUPABASE_ACCESS_TOKEN",
        "SUPABASE_ID",
        "SUPABASE_URL",
        "SUPABASE_ANON_KEY",
        "SUPABASE_SECRET_KEY",
    ):
        value = os.environ.get(variable, "").strip()
        if not value:
            continue
        variants = {value, quote(value, safe="")}
        if variable == "SUPABASE_URL":
            variants.add(value.rstrip("/"))
        for variant in sorted(variants, key=len, reverse=True):
            if variant:
                text = text.replace(variant, "<redacted>")

    text = re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", text)
    lines = text.splitlines()[-args.max_lines :]
    if not lines:
        lines = ["Command produced no output."]
    # GitHub can retain only a few annotations per step. Emit one bounded
    # annotation with escaped newlines so earlier history rows are not lost.
    excerpt = "\n".join(line[:1500] for line in lines)[-12000:]
    safe = excerpt.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    print(f"::{args.level}::{args.log.name}: {safe}")


if __name__ == "__main__":
    main()
