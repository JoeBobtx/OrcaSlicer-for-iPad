// The official colours of a Bambu filament (T70): FilamentPickerDialog "Select Filament" of 2.5.4 without its window.
// EncodedFilament.cpp FilamentColorCodeQuery reads profiles/BBL/filament/filaments_color_codes.json; a filament whose
// name starts with "Bambu" and that the catalogue knows gets the dialog, every other one the plain colour picker.
#include "Core.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <fstream>
#include <map>
#include <memory>
#include <set>
#include <sstream>

#include "libslic3r/AppConfig.hpp"
#include "libslic3r/PresetBundle.hpp"
#include "libslic3r/Utils.hpp"

using namespace Slic3r;

namespace orca {
std::string printer_agent_id();   // FilamentSync.cpp

namespace {

struct Rgba {
    int r = 0, g = 0, b = 0, a = 255;
    std::string hex() const
    {
        char buf[10];
        if (a == 255) snprintf(buf, sizeof buf, "#%02X%02X%02X", r, g, b);
        else snprintf(buf, sizeof buf, "#%02X%02X%02X%02X", r, g, b, a);
        return buf;
    }
};

bool parse(const std::string &s, Rgba &c)
{
    if ((s.size() != 7 && s.size() != 9) || s[0] != '#' || s.find_first_not_of("0123456789abcdefABCDEF", 1) != std::string::npos) return false;
    const unsigned long v = std::stoul(s.substr(1, 6), nullptr, 16);
    c = {int(v >> 16 & 255), int(v >> 8 & 255), int(v & 255), s.size() == 9 ? int(std::stoul(s.substr(7, 2), nullptr, 16)) : 255};
    return true;
}

// EncodedFilament.hpp wxColourToHSV
std::array<double, 4> sort_key(const Rgba &c)
{
    const double r = c.r / 255.0, g = c.g / 255.0, b = c.b / 255.0;
    const double hi = std::max({r, g, b}), delta = hi - std::min({r, g, b});
    double h = 0, s = 0;
    if (delta > 0.00001) {
        if (hi == r) h = 60.0 * std::fmod((g - b) / delta, 6.0);
        else if (hi == g) h = 60.0 * ((b - r) / delta + 2.0);
        else h = 60.0 * ((r - g) / delta + 4.0);
        if (h < 0) h += 360.0;
        s = delta / hi;
    }
    return {h, s, hi, double(c.a)};
}

struct ByHsv { bool operator()(const Rgba &x, const Rgba &y) const { return sort_key(x) < sort_key(y); } };

// EncodedFilament.hpp FilamentColor: how many colours, then the kind, then the colours in HSV order
struct Swatch {
    int kind = 0;   // 0 single, 1 multi, 2 gradient
    std::set<Rgba, ByHsv> colors;
    bool operator<(const Swatch &o) const
    {
        if (colors.size() != o.colors.size()) return colors.size() < o.colors.size();
        if (kind != o.kind) return kind < o.kind;
        return std::lexicographical_compare(colors.begin(), colors.end(), o.colors.begin(), o.colors.end(), ByHsv());
    }
};

struct Code { std::string code; std::map<std::string, std::string> names; };
using Catalogue = std::map<std::string, std::map<Swatch, Code>>;   // Bambu's filament id -> its colours, sorted

json read_json(const std::string &path)
{
    std::ifstream in(path);
    json j = in ? json::parse(in, nullptr, false) : json();
    return j.is_object() ? j : json::object();
}

const Catalogue &catalogue()
{
    static const Catalogue all = [] {
        Catalogue out;
        const json doc = read_json(resources_dir() + "/profiles/BBL/filament/filaments_color_codes.json");
        const json data = doc.value("data", json::array());
        for (const json &e : data) {
            Swatch s;
            const json list = e.value("fila_color", json::array());
            for (const json &c : list)
                if (Rgba rgba; c.is_string() && parse(c.get<std::string>(), rgba)) s.colors.insert(rgba);
            if (s.colors.empty()) continue;
            const std::string kind = e.value("fila_color_type", "");
            s.kind = kind == "多拼色" ? 1 : kind == "渐变色" ? 2 : 0;
            Code code{e.value("fila_color_code", ""), {}};
            const json names = e.value("fila_color_name", json::object());
            for (const auto &n : names.items())
                if (n.value().is_string()) code.names[n.key()] = n.value().get<std::string>();
            out[e.value("fila_id", "")].emplace(std::move(s), std::move(code));   // the first of two equal swatches stays
        }
        return out;
    }();
    return all;
}

// BBLPrinterAgent::from_orca_filament_id; the other agents pass an id through
std::string printer_filament_id(const std::string &orca_id)
{
    if (printer_agent_id() != "bbl") return orca_id;
    static const json ids = read_json(resources_dir() + "/printers/bambu_filament_ids.json").value("filaments", json::object());
    const auto it = ids.find(orca_id);
    return it != ids.end() && it->is_object() ? it->value("bambu_id", orca_id) : orca_id;
}

// FilamentColorCode::GetFilaColorName: the app's language, else English
std::string color_name(const Code &c)
{
    std::string lang = Core::get().app_config->get("language");
    lang = lang.substr(0, lang.find('_'));
    auto it = c.names.find(lang);
    if (it == c.names.end() || it->second.empty()) it = c.names.find("en");
    return it != c.names.end() ? it->second : "Unknown";
}

// PlaterPresetComboBox::get_cur_color_info
Swatch current_swatch(size_t slot)
{
    const auto &cfg = Core::get().preset_bundle->project_config;
    auto text = [&](const char *key) {
        const auto *o = cfg.option<ConfigOptionStrings>(key);
        return o && slot < o->values.size() ? o->values[slot] : std::string();
    };
    std::string list = text("filament_multi_colour");
    if (list.empty()) list = text("filament_colour");
    Swatch s;
    std::istringstream in(list);
    for (std::string c; in >> c;)
        if (Rgba rgba; parse(c, rgba)) s.colors.insert(rgba);
    s.kind = s.colors.size() < 2 ? 0 : text("filament_colour_type") == "0" ? 2 : 1;
    return s;
}

// {slot} -> {official, type, colors: [{code, name, colors[], kind}], current: index or -1}
json official_colors(const json &a)
{
    PresetBundle &b = *Core::get().preset_bundle;
    const size_t slot = a.at("slot");
    if (slot >= b.filament_presets.size()) throw CommandError("bad filament slot");
    const Preset *p = b.filaments.find_preset(b.filament_presets[slot]);
    const std::string type = p ? p->label(false) : b.filament_presets[slot];
    json r = {{"slot", slot}, {"type", type}, {"official", false}, {"colors", json::array()}, {"current", -1}};
    if (type.rfind("Bambu", 0) != 0) return r;
    const auto found = catalogue().find(p ? printer_filament_id(p->filament_id) : "GFA00");
    if (found == catalogue().end() || found->second.empty()) return r;
    r["official"] = true;
    // the dialog marks the colour whose name is the current one's
    const auto now = found->second.find(current_swatch(slot));
    const std::string now_name = now != found->second.end() ? color_name(now->second) : "";
    static const char *kinds[] = {"single", "multi", "gradient"};
    for (const auto &[swatch, code] : found->second) {
        json hex = json::array();
        for (const Rgba &c : swatch.colors) hex.push_back(c.hex());
        const std::string name = color_name(code);
        if (r["current"] == -1 && !now_name.empty() && name == now_name) r["current"] = r["colors"].size();
        r["colors"].push_back({{"code", code.code}, {"name", name}, {"colors", hex}, {"kind", kinds[swatch.kind]}});
    }
    return r;
}

static Commands reg({{"presets.filament_official_colors", official_colors}});

} // namespace
} // namespace orca
