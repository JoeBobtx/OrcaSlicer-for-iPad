// The file types of the open / import pickers: GUI_App.cpp's file_wildcards_by_type (2.5.1, the __APPLE__ table: ModelIO
// loads the USD / glTF / FBX / Alembic / PLY formats), so the app's document pickers offer what the desktop's file
// dialogs offer (Import > Import 3MF/STL/STEP/SVG/OBJ/AMF/DRC..., Open Project, Import Configs, ...).
#include <string>
#include <utility>
#include <vector>

#include "Core.hpp"
#include "slic3r/GUI/I18N.hpp"

namespace orca {
namespace {

struct FileWildcards
{
    const char              *name;
    const char              *title_id;
    std::vector<std::string> file_extensions;
};

// GUI_App.cpp file_wildcards_by_type, in FileType order
const std::vector<FileWildcards> &wildcards()
{
    static const std::vector<FileWildcards> table = {
        {"step", L("STEP files"), {".stp", ".step"}},
        {"stl", L("STL files"), {".stl"}},
        {"obj", L("OBJ files"), {".obj"}},
        {"amf", L("AMF files"), {".amf", ".zip.amf", ".xml"}},
        {"3mf", L("3MF files"), {".3mf"}},
        {"gcode_3mf", L("G-code 3MF files"), {".gcode.3mf"}},
        {"gcode", L("G-code files"), {".gcode"}},
        {"model", L("Supported files"), {".3mf", ".stl", ".oltp", ".stp", ".step", ".svg", ".amf", ".obj", ".gltf", ".glb", ".fbx", ".usd", ".usda", ".usdc", ".usdz", ".abc", ".ply", ".drc"}},
        {"zip", L("ZIP files"), {".zip"}},
        {"project", L("Project files"), {".3mf"}},
        {"gallery", L("Known files"), {".stl", ".obj"}},
        {"ini", L("INI files"), {".ini"}},
        {"svg", L("SVG files"), {".svg"}},
        {"tex", L("Texture"), {".png", ".svg"}},
        {"sl1", L("Masked SLA files"), {".sl1", ".sl1s"}},
        {"drc", L("Draco files"), {".drc"}},
    };
    return table;
}

json entry_json(const FileWildcards &w)
{
    json exts = json::array();
    for (const std::string &e : w.file_extensions) exts.push_back(e);
    return {{"type", w.name}, {"title", Slic3r::GUI::I18N::translate_utf8(w.title_id)}, {"extensions", exts}};
}

// {type?}: one type's title and extensions (file_wildcards(FT_...)), or every type
json file_wildcards(const json &a)
{
    const std::string type = a.value("type", std::string());
    if (type.empty()) {
        json all = json::array();
        for (const FileWildcards &w : wildcards()) all.push_back(entry_json(w));
        return {{"types", all}};
    }
    for (const FileWildcards &w : wildcards())
        if (type == w.name) return entry_json(w);
    throw CommandError("unknown file type " + type);
}

} // namespace

static Commands reg({{"file.wildcards", file_wildcards}});

} // namespace orca
