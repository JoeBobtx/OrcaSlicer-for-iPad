#!/usr/bin/env python3
"""Mock-engine data for the printer selection, generated from upstream (never hand-written):
reads OrcaSlicer's resources/profiles/<Vendor>.json bundles and their machine model files, and
writes JSON shaped like the core's `vendors.list` + `vendors.models` results:
  {"vendors": [{id, name, models: [{id, name, family, technology, nozzles: ["0.4", ...]}]}]}
The real core answers these commands from OrcaCoreResources/profiles itself.

Usage: app-gen-mock-vendors.py <profiles dir> <out.json>
"""
import json, os, sys


def main(src, out):
    vendors = []
    for fn in sorted(os.listdir(src)):
        if not fn.endswith(".json"):
            continue
        vid = fn[:-5]
        try:
            bundle = json.load(open(os.path.join(src, fn), encoding="utf-8"))
        except Exception:
            continue
        models = []
        for m in bundle.get("machine_model_list", []):
            path = os.path.join(src, vid, m.get("sub_path", ""))
            try:
                md = json.load(open(path, encoding="utf-8"))
            except Exception:
                continue
            nozzles = [n for n in str(md.get("nozzle_diameter", "")).split(";") if n]
            models.append({"id": md.get("model_id", m.get("name")), "name": md.get("name", m.get("name")),
                           "family": md.get("family", ""), "technology": md.get("machine_tech", "FFF"),
                           "nozzles": nozzles})
        if models:
            vendors.append({"id": vid, "name": bundle.get("name", vid), "models": models})
    json.dump({"vendors": vendors}, open(out, "w"), ensure_ascii=False, separators=(",", ":"))
    print(f"mock vendors: {len(vendors)} vendors, {sum(len(v['models']) for v in vendors)} models -> {out}")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
