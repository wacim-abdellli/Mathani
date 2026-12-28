#!/usr/bin/env python3
"""Builds the compact verified Tajweed book-citation table for Mathani.

Joins Quran Lab's public `rulings.jsonl` and `rule_citations.jsonl`
(from https://huggingface.co/datasets/Quran-Lab/quran-tajweed-phonetics)
strictly following `ref/engine.md` ("Where the books state the rule"):
- Only includes `madd`, `qalqalah`, and `shadda` rule IDs (never site classes,
  never tafkheem rules).
- Only keeps the first row (in order of `n`) whose status is `quoted`, `bayt`,
  `on_cited_page`, or `located`; never `candidate`, `not_found`, or `note`.
- Drops `excerpt` when a row carries a `remark` field.
- Preserves exact names, works, editions, volume/page, bayt, and URLs verbatim.
"""

import json
import sys
from pathlib import Path

ALLOWED_STATUSES = {"quoted", "bayt", "on_cited_page", "located"}

# Exact rule IDs allowed for Madd, Qalqalah, and Shadda citations per ref/engine.md
ALLOWED_RULE_IDS = {
    # Madd
    "R180_TABEEI",
    "R180_PAUSAL_GLIDE",
    "R181_BADAL",
    "R121_MADD_EWAD",
    "R184_SILAH_KUBRA",
    "R185_MUTTASIL",
    "R186_MUNFASIL",
    "R187_LAZIM_MUTHAQQAL",
    "R187_R188_LAZIM",
    "R188_AIN_LEEN_LAZIM",
    "R189_AARED",
    "R011_MUQATTAAT",
    # Qalqalah
    "R200_QALQALAH_SUGHRA",
    "R201_QALQALAH_KUBRA",
    "R202_QALQALAH_AKBAR",
    # Shadda (never tafkheem, never R133_R160_IDGHAM_KAMIL at noon-into-ra/lam places)
    "R141_IDGHAM_GHUNNA",
    "R141_IDGHAM_GHUNNA_NAQIS",
    "R142_IDGHAM_BILA_GHUNNA",
    "R160_MUTAMATHILAYN",
    "R170_GHUNNA_MUSHADDADAH",
}


def build(rulings_path: Path, citations_path: Path, out_path: Path) -> None:
    rulings = {}
    with rulings_path.open("r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            row = json.loads(line)
            rid = row.get("rule_id", "")
            if rid in ALLOWED_RULE_IDS:
                rulings[rid] = {
                    "rule_id": rid,
                    "name_ar": row.get("name_ar") or "",
                    "name_en": row.get("name_en") or "",
                }

    by_rule = {}
    with citations_path.open("r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            row = json.loads(line)
            rid = row.get("rule_id", "")
            if rid not in ALLOWED_RULE_IDS:
                continue
            by_rule.setdefault(rid, []).append(row)

    output = {}
    for rid in sorted(ALLOWED_RULE_IDS):
        meta = rulings.get(rid)
        if not meta:
            continue
        rows = sorted(by_rule.get(rid, []), key=lambda r: int(r.get("n", 9999)))
        chosen = None
        for r in rows:
            if r.get("status") in ALLOWED_STATUSES:
                chosen = r
                break
        entry = dict(meta)
        if chosen is not None:
            cit = {
                "status": chosen.get("status"),
                "work": chosen.get("work"),
                "work_ar": chosen.get("work_ar"),
                "author": chosen.get("author"),
                "edition": chosen.get("edition"),
                "volume": chosen.get("volume"),
                "page": chosen.get("page"),
                "bayt": chosen.get("bayt"),
                "url": chosen.get("url"),
            }
            if not chosen.get("remark") and chosen.get("excerpt"):
                cit["excerpt"] = chosen.get("excerpt")
            # Drop null keys to keep bundle compact
            entry["citation"] = {k: v for k, v in cit.items() if v is not None and v != ""}
        output[rid] = entry

    out_path.parent.mkdir(parents=True, exist_ok=True)
    with out_path.open("w", encoding="utf-8") as f:
        json.dump(
            {
                "source": "Quran-Lab/quran-tajweed-phonetics",
                "rules": output,
            },
            f,
            ensure_ascii=False,
            indent=2,
        )
    print(f"Wrote {len(output)} rules to {out_path} ({out_path.stat().st_size} bytes)")


if __name__ == "__main__":
    if len(sys.argv) != 4:
        print("Usage: build_tajweed_citations_table.py <rulings.jsonl> <rule_citations.jsonl> <out.json>")
        sys.exit(2)
    build(Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3]))
