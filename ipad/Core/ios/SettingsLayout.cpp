// settings.layout (round 3, Docs/contracts/commands.md): one tab of the settings pages generated from upstream's
// Tab.cpp at package time (OrcaCoreResources/settings_layout.json, Core/tools/gen_settings_layout.py). The runtime
// lists it names (extruders, ...) come from layout.lists.
#include <boost/filesystem.hpp>
#include <boost/nowide/fstream.hpp>

#include "Core.hpp"
#include "libslic3r/Utils.hpp"

namespace orca {

static json settings_layout(const json &a)
{
    static json layout;
    if (layout.is_null()) {
        boost::nowide::ifstream f((boost::filesystem::path(Slic3r::resources_dir()) / "settings_layout.json").string());
        if (!f) throw CommandError("settings_layout.json is missing from the resources");
        f >> layout;
    }
    const std::string type = a.at("type").get<std::string>();
    if (!layout.contains(type)) throw CommandError("unknown settings tab " + type);
    return {{"type", type}, {"pages", layout[type]}, {"custom_defs", layout.value("custom_defs", json::object())}};
}

static Commands reg_layout({{"settings.layout", settings_layout}});

} // namespace orca
