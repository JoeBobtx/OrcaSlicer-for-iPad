// The project backup (MainFrame's set_backup_interval / set_backup_callback, Plater's EVT_RESTORE_PROJECT): the
// unsaved project is written to the model's backup folder every backup_interval seconds; at start the previous
// session's backup is offered for restoring. Android may end the app in the background, so the app also asks for a
// backup when it goes to the background.
#include <algorithm>
#include <atomic>
#include <chrono>
#include <memory>
#include <set>
#include <thread>

#include <boost/filesystem.hpp>
#include <sys/clonefile.h>

#include "Core.hpp"
#include "Host.hpp"
#include "Plater.hpp"
#include "libslic3r/AppConfig.hpp"
#include "libslic3r/Model.hpp"
#include "libslic3r/Utils.hpp"
#include "libslic3r/miniz_extension.hpp"
#include "libslic3r/Format/bbs_3mf.hpp"
#include "slic3r/GUI/I18N.hpp"

using namespace Slic3r;
namespace fs = boost::filesystem;

namespace orca {

void export_3mf_file(const std::string &path, SaveStrategy strategy, int export_plate_idx);
std::string in_current_container(const std::string &path);
long prefs_seconds(const std::string &text, long other);

namespace {

std::string g_last_backup;   // the previous session's backup folder (app config last_backup_path at start)
unsigned g_backup_revision = ~0u, g_backup_other = ~0u;   // what the last backup holds

// In the backup folder beside upstream's .3mf and origin.txt (keep_saved_project): the project as it was opened or saved
// last, and its name and document
const char *const SAVED_FILE = "origin.3mf";
const char *const INFO_FILE  = "project.json";

// a clone takes no time and no space, and writing to the other file later does not change it
bool copy_project_file(const fs::path &from, const fs::path &to)
{
    boost::system::error_code ec;
    fs::remove(to, ec);
    if (::clonefile(from.c_str(), to.c_str(), 0) == 0) return true;
    fs::copy_file(from, to, ec);
    if (!ec) return true;
    BOOST_LOG_TRIVIAL(error) << "the project's copy for the backup failed: " << ec.message();
    fs::remove(to, ec);
    return false;
}

void write_project_info(Plater &p)
{
    try {
        save_string_file(p.model().get_backup_path() + "/" + INFO_FILE, json{{"name", p.project_name}, {"document", p.project_document}}.dump());
    } catch (const std::exception &e) { BOOST_LOG_TRIVIAL(error) << "the backup's project name was not written: " << e.what(); }
}

// the last session's project was saved and not changed since: no backup, only the project as it was saved
bool has_saved_project(const std::string &origin)
{
    boost::system::error_code ec;
    return origin != "<lock>" && !g_last_backup.empty() && fs::exists(fs::path(g_last_backup) / SAVED_FILE, ec);
}

// nothing (more) to restore from the last session: its folder goes, unless another process has it (see bbs_3mf.cpp for lock
// detail), and this session's is the one to offer next
void drop_last_backup(const std::string &origin)
{
    boost::system::error_code ec;
    if (origin != "<lock>" && !g_last_backup.empty()) fs::remove_all(g_last_backup, ec);
    g_last_backup.clear();
    Core::get().app_config->update_last_backup_dir(Plater::get().model().get_backup_path());
}

// The backup's .3mf holds no meshes. It names a part for each object, 3D/Objects/<name>_<backup id>.model, which a restore
// reads from the backup folder, else from origin.3mf. Upstream writes the part into the folder at some of the edits only
// (not after painting, a rename, a replaced mesh, a copy of a copy), and a project of another program names its parts
// differently. So each backup compares every object with what was written of it last. The state of an object's part:
struct HeldVolume
{
    std::weak_ptr<const TriangleMesh> mesh;   // weak: a new mesh never gets the same control block while this one is kept
    stl_vertex min, max;                      // for a mesh that was changed in place
    uint32_t facets;
    std::vector<uint64_t> paint;

    explicit HeldVolume(const ModelVolume &v)
        : mesh(v.mesh_ptr()), min(v.mesh().stats().min), max(v.mesh().stats().max), facets(v.mesh().stats().number_of_facets)
    {
        for (const FacetsAnnotation *f : {&v.supported_facets, &v.seam_facets, &v.mmu_segmentation_facets, &v.fuzzy_skin_facets})
            paint.push_back(f->timestamp());
        for (int slot = 0; slot < int(TEXTURE_DISPLACEMENT_MAX_LAYERS); ++slot) paint.push_back(v.texture_displacement_facet(slot).timestamp());
    }
    bool operator==(const HeldVolume &o) const
    {
        return !mesh.owner_before(o.mesh) && !o.mesh.owner_before(mesh) && min == o.min && max == o.max && facets == o.facets && paint == o.paint;
    }
};
struct HeldObject
{
    std::string part;   // its path in the .3mf (_BBS_3MF_Exporter::_add_model_file_to_archive)
    std::vector<HeldVolume> volumes;

    HeldObject(Model &m, const ModelObject &o) : part("3D/Objects/" + o.name + "_" + std::to_string(m.get_object_backup_id(o)) + ".model")
    {
        for (const ModelVolume *v : o.volumes) volumes.emplace_back(*v);
    }
    bool operator==(const HeldObject &o) const { return part == o.part && volumes == o.volumes; }
};
std::map<size_t, HeldObject> g_held;   // by the object's id
std::string g_held_dir;                // the backup folder this is about

// the project was opened from or saved to origin.3mf: the objects a restore can read from it. Not one that shares a mesh with
// an earlier part: SaveStrategy::ShareMesh leaves that mesh out of its own part
void hold_saved_objects(Model &m, const fs::path &saved)
{
    g_held.clear();
    g_held_dir = m.get_backup_path();
    mz_zip_archive archive;
    mz_zip_zero_struct(&archive);
    if (!open_zip_reader(&archive, saved.string())) return;
    std::set<const TriangleMesh *> seen;
    for (const ModelObject *o : m.objects) {
        bool own = true;
        for (const ModelVolume *v : o->volumes) own &= seen.insert(v->mesh_ptr().get()).second;
        if (!own) continue;
        HeldObject now(m, *o);
        if (mz_zip_reader_locate_file(&archive, now.part.c_str(), nullptr, 0) >= 0) g_held.emplace(o->id().id, std::move(now));   // as the importer looks for it
    }
    close_zip_reader(&archive);
}

// queues the parts of the objects that are not held as they are now; false when there are none
bool write_changed_objects(Model &m)
{
    if (g_held_dir != m.get_backup_path()) {
        g_held.clear();
        g_held_dir = m.get_backup_path();
    }
    bool queued = false;
    for (ModelObject *o : m.objects) {
        if (o->volumes.empty() || o->instances.empty()) continue;   // upstream writes none for these
        HeldObject now(m, *o);
        auto it = g_held.find(o->id().id);
        if (it != g_held.end() && it->second == now) continue;
        Slic3r::save_object_mesh(*o);
        g_held.insert_or_assign(o->id().id, std::move(now));
        queued = true;
    }
    return queued;
}

// the app waits for "backup_done": the backup thread waits 3 seconds before each object's part unless something wakes it
// (_BBS_Backup_Manager::delay_task), and iPadOS gives an app that leaves the screen about 30
std::atomic<bool> g_hurry{false};

long backup_interval()   // 10 when empty or unreadable
{
    const AppConfig &cfg = *Core::get().app_config;
    return cfg.get("backup_switch") == "true" ? prefs_seconds(cfg.get("backup_interval"), 10) : 0;
}

void announce_backup()
{
    g_hurry = false;
    Host::event("backup_done", json::object());
}

// the callback's action 1: Plater::export_3mf(backup_path + "/.3mf", SaveStrategy::Backup) when not up to date. The app
// waits for "backup_done" when it goes to the background
void backup_now()
{
    std::lock_guard<std::recursive_mutex> l(Core::get().mutex);
    Plater &p = Plater::get();
    ScopeGuard done(announce_backup);
    const unsigned revision = p.revision, other = p.other_changes;
    if (!p.dirty || (revision == g_backup_revision && other == g_backup_other)) return;
    try {
        const std::string dir = p.model().get_backup_path();
        if (write_changed_objects(p.model())) {
            // the backup thread writes them, off the engine lock; the .3mf that names them comes after that
            done.reset();
            backup_soon();
            return;
        }
        write_project_info(p);
        export_3mf_file(dir + "/.3mf", SaveStrategy::Backup, -1);
        g_backup_revision = revision;
        g_backup_other    = other;
        if (Core::get().app_config->get_last_backup_dir() != dir) {
            // an unanswered offer held it (backup_init). This is the backup thread, and AppConfig::save() throws anywhere but
            // on the engine thread: done there, and only then is the backup complete
            done.reset();
            Core::get().call_after([dir] {
                ScopeGuard done(announce_backup);
                if (Plater::get().model().get_backup_path() == dir) Core::get().app_config->update_last_backup_dir(dir);
            });
        }
        BOOST_LOG_TRIVIAL(info) << "project backed up to " << p.model().get_backup_path();
    } catch (const std::exception &e) {
        BOOST_LOG_TRIVIAL(error) << "backup failed: " << e.what();
    }
}

} // namespace

// The project was opened from, or saved to, `saved`. A backup holds only the objects changed since then; a restore reads the
// others from the file origin.txt names. On the desktop that is the user's document. Here it is the app's temporary copy,
// which is gone by then, so the backup folder keeps its own.
void keep_saved_project(const std::string &saved)
{
    Plater &p = Plater::get();
    const fs::path dir(p.model().get_backup_path()), part = dir / "origin.part";
    const bool copied = copy_project_file(saved, part);
    boost::system::error_code ec;
    fs::remove(dir / ".3mf", ec);   // now, not when the backup thread comes to it: an older backup never meets the newer file
    if (copied) fs::rename(part, dir / SAVED_FILE, ec);
    else fs::remove(dir / SAVED_FILE, ec);
    hold_saved_objects(p.model(), dir / SAVED_FILE);
    g_backup_revision = g_backup_other = ~0u;
    write_project_info(p);
}

// Preferences: a time in whole seconds, at most a day; `other` for text that is no number
long prefs_seconds(const std::string &text, long other)
{
    try { return std::clamp(std::stol(text), 0L, 86400L); } catch (...) { return other; }
}

// This session's backup folder is the one to offer at the next start. Not while the last session's project waits for
// project.restore: the app may be ended before that is answered (backup_now takes over when there is unsaved work here)
void offer_backup_folder(const std::string &dir)
{
    if (g_last_backup.empty()) Core::get().app_config->update_last_backup_dir(dir);
}

// Core::init: the interval and the callback, and the backup folder of this session
void backup_init()
{
    AppConfig &cfg = *Core::get().app_config;
    g_last_backup = cfg.get_last_backup_dir();
    if (cfg.get("backup_switch").empty()) cfg.set("backup_switch", "true");
    set_backup_interval(backup_interval());
    set_backup_callback([](int action) {
        if (action == 0) {
            // EVT_BACKUP_POST: the backup thread calls this holding its lock; the UI tasks run after it, as the
            // desktop's posted event does
            std::thread([] {
                {
                    std::lock_guard<std::recursive_mutex> l(Core::get().mutex);
                    run_backup_ui_tasks();
                }
                if (!g_hurry) return;
                std::this_thread::sleep_for(std::chrono::milliseconds(50));   // until the backup thread waits
                std::lock_guard<std::recursive_mutex> l(Core::get().mutex);
                set_backup_interval(backup_interval());   // the same one: this wakes it
            }).detach();
        } else if (action == 1)
            backup_now();
    });
    std::string last = g_last_backup, origin;
    if (!has_restore_data(last, origin) && !has_saved_project(origin)) cfg.update_last_backup_dir(Plater::get().model().get_backup_path());
    Plater::get().model().set_need_backup();
}

static Commands reg({
    // EVT_RESTORE_PROJECT: is there an unsaved project of an earlier session? `saved`: a project that was saved and not
    // changed since counts too (`unsaved` false), for the app that iPadOS ended in the background
    {"project.restore_check", [](const json &a) -> json {
        std::string last = g_last_backup, origin;
        if (has_restore_data(last, origin))   // the path was moved to this install's container at init (Core.cpp)
            return {{"available", true}, {"unsaved", true}, {"title", std::string(SLIC3R_APP_FULL_NAME) + " - " + _u8L("Restore")},
                    {"message", _u8L("Previously unsaved items have been detected. Do you want to restore them?")}};
        if (a.value("saved", false) && has_saved_project(origin)) return {{"available", true}, {"unsaved", false}};
        drop_last_backup(origin);
        return {{"available", false}};
    }},
    // load_project(last_backup, originfile) or drop the backup. `document` in the reply: the user's file of this project
    {"project.restore", [](const json &a) -> json {
        std::string last = g_last_backup, origin;
        const bool unsaved = has_restore_data(last, origin);
        if (!a.value("restore", false) || (!unsaved && !has_saved_project(origin))) {
            drop_last_backup(origin);
            return Plater::get().state();
        }
        const fs::path dir(g_last_backup), saved = dir / SAVED_FILE;
        boost::system::error_code ec;
        // the importer reads the objects unchanged since the project was opened or saved from the file origin.txt names
        // (_BBS_3MF_Importer::_extract_from_archive): the copy kept here, or the file itself, moved with the container
        const std::string kept = fs::exists(saved, ec) ? saved.string() : in_current_container(origin);
        if (kept != origin) save_string_file((dir / "origin.txt").string(), kept);
        std::string name = origin.empty() ? std::string() : fs::path(origin).stem().string(), document;
        if (!name.empty() && name[0] == '.') name.clear();   // the app's temporary file, no name of the user's
        try {
            std::string text;
            load_string_file((dir / INFO_FILE).string(), text);
            const json info = json::parse(text);
            name     = info.at("name").get<std::string>();
            document = in_current_container(info.at("document").get<std::string>());
        } catch (...) {}   // a backup of an earlier version has none
        json args = {{"new_project", true}, {"silent", a.value("silent", false)}};
        if (unsaved) args.update({{"paths", json::array({last})}, {"restore_origin", kept}, {"restore_name", name}, {"restore_document", document}});
        else args.update({{"paths", json::array({saved.string()})}, {"reopen", true}, {"recent", document}});   // opened as any project
        if (!name.empty()) args["names"] = json::array({name + ".3mf"});
        Plater &p = Plater::get();
        AppConfig &cfg = *Core::get().app_config;
        json st;
        try {
            // Plater::load_project: a project opened meanwhile is saved or dropped first (Cancel keeps it, and the backup)
            st = Core::get().call("project.load", args);
        } catch (...) {   // not offered again at every start; its folder stays (the importer's "detach")
            g_last_backup.clear();
            cfg.update_last_backup_dir(p.model().get_backup_path());
            throw;
        }
        if (st.value("canceled", false)) return st;
        // a restored folder is this project's own now (Model::load_from): never offered or removed again. A reopened project
        // has a new folder with its own copy. After a failure the message was shown and the project is a new one
        g_last_backup.clear();
        const std::string own = p.model().get_backup_path();
        if (cfg.get_last_backup_dir() != own) cfg.update_last_backup_dir(own);
        if (unsaved)
            backup_soon();
        else if (fs::exists(fs::path(own) / SAVED_FILE, ec)) {
            p.project_path = document.empty() ? own + "/" + SAVED_FILE : document;
            if (fs::path(own) != dir) fs::remove_all(dir, ec);
        }
        st["document"] = p.project_document;
        return st;
    }},
    // through the backup queue: a removal still queued there (after a save) would delete a backup written directly
    {"project.backup_now", [](const json &) -> json { g_hurry = true; backup_soon(); return nullptr; }},
});

} // namespace orca
