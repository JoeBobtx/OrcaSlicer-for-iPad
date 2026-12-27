#!/usr/bin/env python3
"""Mock-engine data for the settings editor, generated from upstream (never hand-written):
- reads OrcaSlicer's src/libslic3r/PrintConfig.cpp (the PrintConfigDef option definitions);
- writes JSON shaped like the core's `config.schema` result:
  {key: {type, label, full_label, category, tooltip, sidetext, mode, min?, max?, multiline?,
  enum_values?, enum_labels?, default?}}.

The real core answers `config.schema` from PrintConfigDef itself. This only gives the mock
engine (Simulator flow without OrcaCore) the same labels, units, types and defaults.

Usage: app-gen-mock-schema.py <PrintConfig.cpp> <out.json>
"""
import json, re, sys

TYPES = {"coFloat": "float", "coFloats": "floats", "coInt": "int", "coInts": "ints", "coString": "string",
         "coStrings": "strings", "coPercent": "percent", "coPercents": "percents",
         "coFloatOrPercent": "float_or_percent", "coFloatsOrPercents": "floats_or_percents",
         "coPoint": "point", "coPoints": "points", "coPoint3": "point3", "coBool": "bool", "coBools": "bools",
         "coEnum": "enum", "coEnums": "enums"}
MODES = {"comSimple": "simple", "comAdvanced": "advanced", "comExpert": "expert", "comDevelop": "develop"}


def s(lit):
    """The text of an L("…") / _L("…") / "…" literal (adjacent literals joined)."""
    parts = re.findall(r'"((?:[^"\\]|\\.)*)"', lit)
    return "".join(parts).encode().decode("unicode_escape", errors="ignore") if parts else ""


def default_value(expr, typ):
    m = re.search(r"new ConfigOption\w+\s*(?:<[^>]*>)?\s*\((.*)\)\s*\)?\s*;?\s*$", expr)
    inner = m.group(1).strip() if m else ""
    if typ in ("bool",):
        return "1" if "true" in inner else "0"
    if typ in ("string",):
        return s(inner)
    if typ in ("float", "int", "percent", "float_or_percent"):
        num = re.match(r"\s*(-?[\d.]+)", inner)
        if num:
            v = num.group(1)
            return v + ("%" if typ == "percent" or (typ == "float_or_percent" and "true" in inner) else "")
        return None
    if typ in ("floats", "ints", "bools", "percents", "strings", "floats_or_percents"):
        vals = re.findall(r'"((?:[^"\\]|\\.)*)"', inner) if typ == "strings" else re.findall(r"-?[\d.]+|true|false", inner)
        return [("1" if v == "true" else "0" if v == "false" else v) for v in vals] or None
    return None


def main(src, out):
    text = open(src, encoding="utf-8", errors="ignore").read()
    blocks = re.split(r"\n\s*def\s*=\s*this->add(?:_nullable)?\(", text)[1:]
    schema = {}
    for b in blocks:
        head = re.match(r'\s*"([^"]+)"\s*,\s*(co\w+)', b)
        if not head:
            continue
        key, co = head.group(1), head.group(2)
        typ = TYPES.get(co)
        if not typ:
            continue
        body = b.split("\n\n")[0] + "\n"
        o = {"type": typ, "label": "", "full_label": "", "category": "", "tooltip": "", "sidetext": "", "mode": "simple"}
        for field in ("label", "full_label", "category", "tooltip", "sidetext"):
            m = re.search(r"def->%s\s*=\s*(.*?);\s*(?://.*)?\n" % field, body, re.S)
            if m:
                o[field] = s(m.group(1)).replace("Orca Slicer", "OrcaSlicer")   # the app's one name, as Core/src/I18n.cpp
        m = re.search(r"def->mode\s*=\s*(com\w+)", body)
        if m:
            o["mode"] = MODES.get(m.group(1), "simple")
        for field in ("min", "max"):
            m = re.search(r"def->%s\s*=\s*(-?[\d.]+)" % field, body)
            if m:
                o[field] = float(m.group(1))
        if re.search(r"def->multiline\s*=\s*true", body):
            o["multiline"] = True
        if re.search(r"def->is_code\s*=\s*true", body):
            o["is_code"] = True
        ev = re.findall(r'def->enum_values\.push_back\("([^"]*)"\)', body)
        el = [s(x) for x in re.findall(r"def->enum_labels\.push_back\((.*?)\);", body)]
        if ev:
            o["enum_values"] = ev
            o["enum_labels"] = el if len(el) == len(ev) else ev
        m = re.search(r"def->set_default_value\((.*?)\);\s*\n", body, re.S)
        if m:
            d = default_value(m.group(1), typ)
            if d is not None:
                o["default"] = d
        if typ in ("enum", "enums") and "default" not in o and ev:
            o["default"] = ev[0]
        # Defaults written as named constants (INITIAL_LAYER_HEIGHT…) are not evaluated here: the
        # mock starts such numbers at the option's minimum, or 0.
        if "default" not in o:
            num = ("%g" % o["min"]) if "min" in o else "0"
            if typ in ("float", "int", "float_or_percent"):
                o["default"] = num
            elif typ == "percent":
                o["default"] = num + "%"
            elif typ in ("floats", "ints", "floats_or_percents"):
                o["default"] = [num]
            elif typ in ("bool",):
                o["default"] = "0"
            elif typ in ("bools",):
                o["default"] = ["0"]
        schema[key] = o
    json.dump(schema, open(out, "w"), ensure_ascii=False, separators=(",", ":"))
    print(f"mock schema: {len(schema)} options -> {out}")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
