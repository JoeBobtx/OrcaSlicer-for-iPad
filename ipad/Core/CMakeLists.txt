# OrcaCore for iOS: the Android port's C++ core (Core/src, Core/shim, lifted from LucasCoraca/orcaslicer-android
# mobile/core, AGPL-3.0) + the Objective-C++ bridge (Core/Bridge) + the Metal renderer (Core/Metal), built as static
# libraries against round 1's libslic3r build (DepsBuild/slicer-<kind>) and deps prefix (DepsBuild/ios-<kind>).
#
#   Scripts/build-orcacore.sh sim|device     (configures this project, builds, packages the xcframework)
#
# ENGINE_FLAGS: the file written by Scripts/gen-core-flags.py (libslic3r's include dirs, defines and libraries).
cmake_minimum_required(VERSION 3.24)
project(OrcaCore C CXX OBJC OBJCXX)

if (NOT ORCA_SRC)
    get_filename_component(ORCA_SRC "${CMAKE_CURRENT_SOURCE_DIR}/../Vendor/OrcaSlicer" REALPATH)
endif ()
include("${ENGINE_FLAGS}")
find_package(Python3 COMPONENTS Interpreter REQUIRED)
set(CMAKE_CXX_STANDARD ${ORCA_ENGINE_CXX_STANDARD})
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# --- generated sources: upstream GUI / Utils files next to the shims, functions extracted from upstream
include(cmake/AndroidCoreGenerated.cmake)
# iOS: a literal change to an upstream file copied into the build tree (the copy is compiled; Vendor/ stays as it is).
# The configure step fails when the text is not found, so an upstream change is noticed.
function(ios_cut file from to)
    file(READ "${file}" _text)
    string(FIND "${_text}" "${from}" _at)
    if (_at LESS 0)
        message(FATAL_ERROR "${file} changed upstream: update its iOS cut in Core/CMakeLists.txt")
    endif ()
    string(REPLACE "${from}" "${to}" _text "${_text}")
    file(WRITE "${file}.ioscut" "${_text}")
    file(COPY_FILE "${file}.ioscut" "${file}" ONLY_IF_DIFFERENT)
endfunction()
# round 4: gethostuuid() is unavailable on iOS. The machine id falls back to the host name; it only keys the encrypted
# token file, which iOS does not use (tokens go to the Keychain, Core/ios/SecretStore_apple.mm).
ios_cut("${_utils}/OrcaCloudServiceAgent.cpp" "#elif defined(__APPLE__)\n    // gethostuuid()"
        "#elif defined(__APPLE__) && !defined(ORCA_IOS) // iOS: no gethostuuid()\n    // gethostuuid()")
# round 4: no account details in the core's log (the iPad's log is pulled for diagnosis): the agent's lines stay, without
# the user id, username or response bodies
set(_ocsa "${_utils}/OrcaCloudServiceAgent.cpp")
ios_cut("${_ocsa}" "<< http_code << \" body=\" << response;" "<< http_code << \" (iOS: body not logged)\";")
ios_cut("${_ocsa}" "<< \" user_id=\" << (user_id_copy.empty() ? \"-\" : user_id_copy)" "<< \" (iOS: user id not logged)\"")
ios_cut("${_ocsa}" "<< \" response_body=\" << truncated_response;" "<< \" (iOS: response body not logged)\";")
ios_cut("${_ocsa}" "\"OrcaCloudServiceAgent: set_user_session - user_id=\" << user_id << \", username=\" << username;" "\"OrcaCloudServiceAgent: set_user_session (iOS: user details not logged)\";")
ios_cut("${_ocsa}" "\"get_shared_bundle: response: \" << response_body;" "\"get_shared_bundle: response received (iOS: body not logged)\";")
# second audit: SimplyPrint's tokens are kept in the Keychain (CloudHosts.cpp), not in a plain simplyprint_oauth.json
ios_cut("${_utils}/SimplyPrint.cpp" "void SimplyPrint::load_oauth_credential()\n{" "#if 0 // iOS: CloudHosts.cpp\nvoid SimplyPrint::load_oauth_credential()\n{")
ios_cut("${_utils}/SimplyPrint.cpp" "wxString SimplyPrint::get_test_ok_msg() const" "#endif\n\nwxString SimplyPrint::get_test_ok_msg() const")
ios_cut("${_utils}/SimplyPrint.cpp" "boost::format(\"SimplyPrint: Got token info: %1%\") % body;" "\"SimplyPrint: token info received (iOS: body not logged)\";")
ios_cut("${_utils}/SimplyPrint.cpp" "% r.error_message % body;" "% r.error_message % \"not logged\";")
ios_cut("${_utils}/SimplyPrint.cpp" "    boost::nowide::remove(cred_file.c_str());\n" "    boost::nowide::remove(cred_file.c_str());\n    ios_forget_simplyprint();\n")
ios_cut("${_utils}/SimplyPrint.cpp" "namespace Slic3r {\n" "namespace Slic3r {\nvoid ios_forget_simplyprint();   // CloudHosts.cpp\n")
# round 4: the sign-in loopback (and SimplyPrint's) listens on 127.0.0.1 only, not on every interface of the iPad
# CURL 8: upstream compares the major and the minor version apart ("8.24" fails ">= 7 and >= 32"), which would pick the
# old progress callback with the new one's function. And a printer's key stays on the printer (RedirectGuard.hpp).
ios_cut("${_utils}/Http.cpp" "#if LIBCURL_VERSION_MAJOR >= 7 && LIBCURL_VERSION_MINOR >= 48" "#if LIBCURL_VERSION_NUM >= 0x073000")
ios_cut("${_utils}/Http.cpp" "#if LIBCURL_VERSION_MAJOR >= 7 && LIBCURL_VERSION_MINOR >= 32" "#if LIBCURL_VERSION_NUM >= 0x072000")
ios_cut("${_utils}/Http.cpp" "namespace orca { void ios_tls_setup(" "#include \"RedirectGuard.hpp\"\nnamespace orca { void ios_tls_setup(")
ios_cut("${_utils}/Http.cpp" "	::curl_slist *headerlist;\n" "	::curl_slist *headerlist;\n	::orca::RedirectGuard redirect_guard; // iOS\n")
ios_cut("${_utils}/Http.cpp" "	CURLcode res = ::curl_easy_perform(curl);\n" "	redirect_guard.watch(curl, headerlist); // iOS\n	CURLcode res = ::curl_easy_perform(curl);\n")
ios_cut("${_utils}/Http.cpp" "			if (cancel.load()) {\n				// The abort comes from the request"
    "			if (! redirect_guard.blocked().empty()) { // iOS
				if (errorfn) { errorfn(std::move(buffer), redirect_guard.blocked(), 0); }
			} else if (cancel.load()) {\n				// The abort comes from the request")

ios_cut("${CMAKE_CURRENT_BINARY_DIR}/upstream/slic3r/GUI/HttpServer.hpp" "acceptor(io_service, {boost::asio::ip::tcp::v4(), server.port})"
        "acceptor(io_service, {boost::asio::ip::make_address_v4(\"127.0.0.1\"), server.port}) /* iOS: loopback only */")
# iOS: the loopback takes Orca Cloud's sign-in code only (checked against its state). Upstream's older redirect with the
# tokens in the address belongs to Bambu's network plugin, which the iPad does not have; it had no such check.
ios_cut("${CMAKE_CURRENT_BINARY_DIR}/upstream/slic3r/GUI/HttpServer.cpp" "if (boost::contains(url, \"access_token\")) {"
        "if (false && boost::contains(url, \"access_token\")) { // iOS: off")
# iOS (v2.5.0-rc): LibVGCodeWrapper calls 3DScene.cpp's adjust_color_for_rendering (Core/ios/stubs/RenderColors.cpp)
set(_adjust_color_inc "${CMAKE_CURRENT_BINARY_DIR}/upstream/slic3r/GUI/AdjustColor.inc")
add_custom_command(OUTPUT "${_adjust_color_inc}"
    COMMAND ${Python3_EXECUTABLE} "${CMAKE_CURRENT_SOURCE_DIR}/tools/extract_functions.py" "${ORCA_SRC}/src/slic3r/GUI/3DScene.cpp" - -
            "${_adjust_color_inc}" adjust_color_for_rendering
    DEPENDS "${ORCA_SRC}/src/slic3r/GUI/3DScene.cpp" "${CMAKE_CURRENT_SOURCE_DIR}/tools/extract_functions.py"
    VERBATIM)
list(APPEND ORCA_EXTRACTED_INCS "${_adjust_color_inc}")
# round 6: the object list's setting categories (GUI_Factories.cpp SettingsFactory's tables and get_all_visible_options)
set(_objsettings_inc "${CMAKE_CURRENT_BINARY_DIR}/upstream/slic3r/GUI/ObjSettings.inc")
add_custom_command(OUTPUT "${_objsettings_inc}"
    COMMAND ${Python3_EXECUTABLE} "${CMAKE_CURRENT_SOURCE_DIR}/tools/extract_functions.py" "${ORCA_SRC}/src/slic3r/GUI/GUI_Factories.cpp"
            SettingsFactory SettingsFactory "${_objsettings_inc}" "var OBJECT_CATEGORY_SETTINGS" "var PART_CATEGORY_SETTINGS" get_all_visible_options
    DEPENDS "${ORCA_SRC}/src/slic3r/GUI/GUI_Factories.cpp" "${CMAKE_CURRENT_SOURCE_DIR}/tools/extract_functions.py"
    VERBATIM)
list(APPEND ORCA_EXTRACTED_INCS "${_objsettings_inc}")
add_custom_target(orcacore_extracted DEPENDS ${ORCA_EXTRACTED_INCS})

# Round 2 exclusions (stubbed in Core/ios/stubs):
# network / CURL (rounds 3-4), processes, ImGui. T78: the Python plugin host is compiled (Plugins, PluginsUi, slic3r/plugin).
set(ORCA_IOS_EXCLUDED_CORE Jni Host Updates)
# round 4: Cloud, CloudShims compiled; round 6 (T44): ProjectInfo compiled (Project tab); (T43): NetworkTest, Troubleshoot
# round 6 (T25): WebDialogs compiled for Preset Bundle / Export Preset Bundle / Flushing
# round 6 (T25): SpeedDial compiled (Speed Dial)
# round 6 (T19): Guide compiled, its profile data feeds the filament wizard (filaments.set.*)
# round 3: upstream's print host clients compiled unchanged (Utils/Http over CURL, PrintHost and its 16 types)
set(ORCA_IOS_KEPT_UPSTREAM ConfigManipulation LibVGCodeWrapper TickCode Shortcuts KeyChord ConfigValueFormatter
    TextureLibrary BuildCommit ASCIIFolding FileHelp
    Http PrintHost OctoPrint Duet UltiMaker FlashAir AstroBox Repetier MKS ESP3D CrealityPrint Obico Flashforge ElegooLink
    CrealityHostDiscovery   # round 6 (T45): CrealityPrint's Browse scan (mDNS + /info), over orcacore_mdns
    Moonraker SimplyPrint Bonjour TCPConsole SerialMessage SerialMessageType
    HttpServer    # SimplyPrint's OAuth sign-in answers on a local HTTP server (and url_get_param)
    OrcaCloudServiceAgent NetworkAgent BBLNetworkPlugin FileTransferUtils CloudDeleteQueue   # round 4: Orca Cloud (Cloud.cpp)
    WebHosting PluginPermissionValidation PluginsDialog PluginsConfigDialog TerminalDialog ProcessRunner PostProcessor)   # T78: the Plugins dialogs (web pages), shown by Plugins.cpp
set(_kept_upstream "")
foreach (_s ${_upstream_sources})
    get_filename_component(_stem "${_s}" NAME_WE)
    if (_stem IN_LIST ORCA_IOS_KEPT_UPSTREAM)
        list(APPEND _kept_upstream "${_s}")
    endif ()
endforeach ()

# T78: the Python plugin system (slic3r/plugin), compiled from upstream as the Android core does it: copied next to the
# shims so that its relative includes ("../GUI/...") reach the stand-ins. CPython 3.12 is BeeWare's iOS build
# (BUILDING.md); GeneratedConfig.hpp names no bundled root (the resources hold it) and no uv (iOS starts no processes).
set(ORCA_PYTHON_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../DepsBuild/PythonIOS/Python.xcframework" CACHE PATH "BeeWare's Python.xcframework")
if (CMAKE_OSX_SYSROOT MATCHES "[Ss]imulator")
    set(ORCA_PYTHON_SLICE "${ORCA_PYTHON_ROOT}/ios-arm64_x86_64-simulator")
else ()
    set(ORCA_PYTHON_SLICE "${ORCA_PYTHON_ROOT}/ios-arm64")
endif ()
if (NOT EXISTS "${ORCA_PYTHON_SLICE}/include/python3.12/Python.h")
    message(FATAL_ERROR "no CPython for iOS in ${ORCA_PYTHON_SLICE} (see BUILDING.md)")
endif ()
file(GLOB_RECURSE _plugin_files RELATIVE "${ORCA_SRC}/src/slic3r/plugin" "${ORCA_SRC}/src/slic3r/plugin/*")
set(_plugin_sources "")
foreach (_f ${_plugin_files})
    # a stand-in in shim/slic3r/plugin replaces the file (and its .cpp, the app's version is in src/)
    get_filename_component(_stem "${_f}" NAME_WLE)
    get_filename_component(_dir "${_f}" DIRECTORY)
    if (EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/shim/slic3r/plugin/${_f}" OR EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/shim/slic3r/plugin/${_dir}/${_stem}.hpp")
        continue()
    endif ()
    configure_file("${ORCA_SRC}/src/slic3r/plugin/${_f}" "${CMAKE_CURRENT_BINARY_DIR}/upstream/slic3r/plugin/${_f}" COPYONLY)
    if (_f MATCHES "\\.cpp$")
        list(APPEND _plugin_sources "${CMAKE_CURRENT_BINARY_DIR}/upstream/slic3r/plugin/${_f}")
    endif ()
endforeach ()
set(_bundled_python_root "")
set(ORCA_BUNDLED_UV_EXECUTABLE_CONFIG "")
set(ORCA_UPDATER_SIG_KEY_B64 "")
set(ORCA_UPDATER_SIG_KEY_AVAILABLE 0)
configure_file("${ORCA_SRC}/src/slic3r/GeneratedConfig.hpp.in" "${CMAKE_CURRENT_BINARY_DIR}/upstream/GeneratedConfig.hpp" @ONLY)

set(_nullgl "${CMAKE_CURRENT_SOURCE_DIR}/ios/nullgl")
set(_compat "${CMAKE_CURRENT_SOURCE_DIR}/ios/compat")
add_compile_options(-w -fvisibility=hidden -fvisibility-inlines-hidden)

# --- third-party pieces from upstream's deps_src (pure C/C++; imgui's GL backend is not used)
add_library(orcacore_imgui STATIC "${ORCA_SRC}/deps_src/imguizmo/ImGuizmo.cpp" "${ORCA_SRC}/deps_src/imgui/imgui.cpp" "${ORCA_SRC}/deps_src/imgui/imgui_draw.cpp"
    "${ORCA_SRC}/deps_src/imgui/imgui_tables.cpp" "${ORCA_SRC}/deps_src/imgui/imgui_widgets.cpp"
    "${ORCA_SRC}/deps_src/imgui/imgui_demo.cpp")   # imgui.cpp's metrics window calls ShowFontAtlas
target_include_directories(orcacore_imgui PUBLIC "${ORCA_SRC}/deps_src/imgui" "${ORCA_SRC}/deps_src/imguizmo")
target_include_directories(orcacore_imgui SYSTEM PRIVATE ${ORCA_ENGINE_SYSTEM_INCLUDES})
target_compile_definitions(orcacore_imgui PRIVATE ${ORCA_ENGINE_DEFINES})
file(GLOB _md4c_sources "${ORCA_SRC}/deps_src/md4c/src/*.c")
add_library(orcacore_md4c STATIC ${_md4c_sources})
target_include_directories(orcacore_md4c PUBLIC "${ORCA_SRC}/deps_src/md4c/src")
# round 6 (T45): 2.5.1's vendored mDNS (mjansson/mdns, public domain, + CrealityPrint's cxmdns wrapper, AGPL) for the
# CrealityPrint Browse scan. Linked into the package (package-orcacore.sh) and the link check, never into orcacore_tests:
# the tests define cxnet::syncDiscoveryService themselves, so a test can never send an mDNS query onto the LAN.
add_library(orcacore_mdns STATIC "${ORCA_SRC}/deps_src/mdns/mdns.c" "${ORCA_SRC}/deps_src/mdns/cxmdns.cpp")
target_include_directories(orcacore_mdns PUBLIC "${ORCA_SRC}/deps_src/mdns")

# libvgcode: its data and layer logic; its GL calls compile against the null GL headers. The Metal backend
# (Core/Metal/VGCodeMetal.mm) draws from the viewer's data.
file(GLOB _vgcode_sources "${ORCA_SRC}/src/libvgcode/src/*.cpp")
add_library(orcacore_vgcode STATIC ${_vgcode_sources})
target_include_directories(orcacore_vgcode PUBLIC "${ORCA_SRC}/src/libvgcode/include" "${ORCA_SRC}/src" PRIVATE "${_nullgl}")
target_compile_definitions(orcacore_vgcode PRIVATE ENABLE_OPENGL_ES ORCA_VGCODE_DATA_ONLY)

# T72: libslic3r/CAD (the Design tool's document, sketches and OCCT geometry). The engine archive is built without it
# (SLIC3R_CAD=OFF), so it is compiled here, with SolveSpace's constraint solver as OrcaSlicer pins it (deps/SLVS; the
# source list and options are those of its CMakeLists.txt.in).
set(_slvs "${CMAKE_CURRENT_SOURCE_DIR}/../Vendor/SolveSpaceLib/libslvs")
add_library(orcacore_slvs STATIC "${_slvs}/constrainteq.cpp" "${_slvs}/entity.cpp" "${_slvs}/expr.cpp" "${_slvs}/system.cpp"
    "${_slvs}/util.cpp" "${_slvs}/platform/unixutil.cpp" "${_slvs}/lib.cpp" "${_slvs}/SolveSpaceSystem.cpp")
target_include_directories(orcacore_slvs PUBLIC "${_slvs}/include" PRIVATE "${_slvs}")
target_compile_definitions(orcacore_slvs PRIVATE LIBRARY)
target_compile_options(orcacore_slvs PRIVATE -w -fno-strict-aliasing)
file(GLOB _cad_sources "${ORCA_SRC}/src/libslic3r/CAD/*.cpp")
add_library(orcacore_cad STATIC ${_cad_sources})
target_include_directories(orcacore_cad PRIVATE "${ORCA_SRC}/src" "${ORCA_SRC}/src/libslic3r" ${ORCA_ENGINE_INCLUDES})
target_include_directories(orcacore_cad SYSTEM PRIVATE ${ORCA_ENGINE_SYSTEM_INCLUDES})
target_compile_definitions(orcacore_cad PRIVATE ${ORCA_ENGINE_DEFINES} SLIC3R_CAD=1)
target_link_libraries(orcacore_cad PUBLIC orcacore_slvs)

# --- the core
file(GLOB _core_sources CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/src/*.cpp")
set(_core_kept "")
foreach (_s ${_core_sources})
    get_filename_component(_stem "${_s}" NAME_WE)
    if (NOT _stem IN_LIST ORCA_IOS_EXCLUDED_CORE)
        list(APPEND _core_kept "${_s}")
    endif ()
endforeach ()
file(GLOB _ios_sources CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/ios/*.mm" "${CMAKE_CURRENT_SOURCE_DIR}/ios/*.cpp"
    "${CMAKE_CURRENT_SOURCE_DIR}/ios/stubs/*.cpp" "${CMAKE_CURRENT_SOURCE_DIR}/Bridge/*.mm" "${CMAKE_CURRENT_SOURCE_DIR}/Metal/*.mm")
# T78: importlib looks for the extension modules' frameworks (lib-dynload/*.fwork) next to sys.executable, which upstream
# leaves empty: on iOS it is the app's own program.
ios_cut("${CMAKE_CURRENT_BINARY_DIR}/upstream/slic3r/plugin/PythonInterpreter.cpp" "        BOOST_LOG_TRIVIAL(debug) << \"Program name set successfully\";"
    "        PyConfig_SetBytesString(&config, &config.executable, boost::dll::program_location().string().c_str());\n        BOOST_LOG_TRIVIAL(debug) << \"Program name set successfully\";")
# T78: a plugin may edit the exported G-code; post-processing scripts are programs of their own, which iOS does not start
set(_postproc "${CMAKE_CURRENT_BINARY_DIR}/upstream/slic3r/GUI/PostProcessor.cpp")
ios_cut("${_postproc}" "#include <slic3r/Utils/BoostProcessCompat.hpp>

namespace process = boost::process;" "")
ios_cut("${_postproc}" "    process::ipstream istd_err;
    process::child child(shell, \"-c\", command, process::std_err > istd_err);

    std_err.clear();
    std::string line;

    while (child.running() && std::getline(istd_err, line)) {
        std_err.append(line);
        std_err.push_back('\\n');
    }

    child.wait();
    return child.exit_code();" "    std_err = \"iOS: no other programs\";
    return 1;")
ios_cut("${_postproc}" "= post_process != nullptr && !post_process->values.empty();" "= false; // iOS: left out, with a notice on the plate (PlateWarnings.cpp)")
# T78: the permission question is the app's message dialog (no wxHtmlWindow)
set(_audit "${CMAKE_CURRENT_BINARY_DIR}/upstream/slic3r/plugin/PluginAuditManager.cpp")
ios_cut("${_audit}" "class PermissionDialog : public GUI::MsgDialog
{"
    "class PermissionDialog : public GUI::MessageDialog
{
public:
    PermissionDialog(const PermissionMessage& message, const wxString& title, bool show_tip)
        : MessageDialog(nullptr, message.text, title, wxYES_NO | wxICON_WARNING)
    {
        if (show_tip)
            show_dsa_button(_L(\"Don't show this tip again\"));
    }
};
#if 0
class PermissionDialog : public GUI::MsgDialog
{")
ios_cut("${_audit}" "    wxHtmlWindow* m_html = nullptr;
    wxSize m_content_dip;
};"
    "    wxHtmlWindow* m_html = nullptr;
    wxSize m_content_dip;
};
#endif")
# audit 5: a plug-in may read the data folder, but not the user's printer presets (API keys and passwords: a "machine"
# folder anywhere under user/, a bundle's too, and in upstream's own copies of it) nor a print service's old session file
ios_cut("${_audit}" "        scope = suffix;

    std::lock_guard<std::mutex> lock(m_mutex);
    if (m_denied_path_keywords.empty())"
    "        scope = suffix;

    if (!suffix.empty()) { // iOS
        std::vector<std::string> parts;
        for (const auto& component : suffix)
            if (const std::string name = ascii_lower(component.string()); !name.empty() && name != \".\")
                parts.push_back(name);
        if (!parts.empty()) {
            if ((parts[0] == \"user\" || parts[0].rfind(\"user_backup\", 0) == 0) &&
                std::find(parts.begin() + 1, parts.end(), \"machine\") != parts.end())
                return true;
            if (parts[0].rfind(\"filament_preset_migration_\", 0) == 0 || parts.back() == \"3dprinteros_api_cred.json\" ||
                parts.back() == \"simplyprint_oauth.json\")
                return true;
        }
    }

    std::lock_guard<std::mutex> lock(m_mutex);
    if (m_denied_path_keywords.empty())")
add_library(orcacore STATIC ${_core_kept} ${_kept_upstream} ${_plugin_sources} ${_ios_sources})
# round 5b: the build time for core.info (the app's build stamp), rewritten on every build
add_custom_target(orcacore_build_stamp
    COMMAND ${CMAKE_COMMAND} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/build_stamp.cpp -P ${CMAKE_CURRENT_SOURCE_DIR}/cmake/build_stamp.cmake
    BYPRODUCTS ${CMAKE_CURRENT_BINARY_DIR}/build_stamp.cpp
    COMMENT "core build stamp")
target_sources(orcacore PRIVATE ${CMAKE_CURRENT_BINARY_DIR}/build_stamp.cpp)
add_dependencies(orcacore orcacore_build_stamp)
# T72: the desktop's sketch tool, compiled as it is against stand-ins for the canvas, the camera and GL (cadshim/, shim/)
target_sources(orcacore PRIVATE "${ORCA_SRC}/src/slic3r/GUI/CAD/DesignSketchTool.cpp")
set_source_files_properties("${ORCA_SRC}/src/slic3r/GUI/CAD/DesignSketchTool.cpp" "${CMAKE_CURRENT_SOURCE_DIR}/src/CadSketch.cpp"
    PROPERTIES INCLUDE_DIRECTORIES "${CMAKE_CURRENT_SOURCE_DIR}/cadshim;${ORCA_SRC}/deps_src" COMPILE_DEFINITIONS "SLIC3R_CAD=1")
target_include_directories(orcacore PRIVATE
    "${CMAKE_CURRENT_BINARY_DIR}/upstream"        # shims first: wx/*.h, slic3r/GUI/*.hpp stand-ins
    "${CMAKE_CURRENT_SOURCE_DIR}/src"
    "${CMAKE_CURRENT_SOURCE_DIR}/Bridge/include"
    "${CMAKE_CURRENT_SOURCE_DIR}/Metal"
    "${ORCA_SRC}/src"
    "${ORCA_SRC}/src/libslic3r"
    "${ORCA_SRC}/deps_src/md4c/src"
    "${ORCA_SRC}/deps_src/mdns"
    "${_utils}"
    "${_nullgl}"
    "${_compat}"
    ${ORCA_ENGINE_INCLUDES})
target_include_directories(orcacore SYSTEM PRIVATE ${ORCA_ENGINE_SYSTEM_INCLUDES} "${ORCA_SRC}/deps_src/pybind11/include" "${ORCA_PYTHON_SLICE}/include/python3.12")
target_compile_definitions(orcacore PRIVATE ${ORCA_ENGINE_DEFINES} ORCA_MOBILE_CORE=1 ORCA_IOS=1 PYBIND11_HAS_SUBINTERPRETER_SUPPORT=0)
target_link_libraries(orcacore PUBLIC orcacore_imgui orcacore_md4c orcacore_vgcode orcacore_cad)
set_source_files_properties(${_ios_sources} PROPERTIES COMPILE_OPTIONS "-fobjc-arc")
add_dependencies(orcacore orcacore_extracted orcacore_git_hash)

# --- a link check: every symbol the core needs must resolve (a static library never reports missing ones)
add_executable(orcacore_linkcheck ios/linkcheck/main.mm)
target_include_directories(orcacore_linkcheck PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/Bridge/include")
target_compile_options(orcacore_linkcheck PRIVATE -fobjc-arc)
# -force_load as separate linker arguments: "-Wl,-force_load,<path>" breaks on a path with spaces;
# LINKER: makes CMake quote the path
target_link_options(orcacore_linkcheck PRIVATE "LINKER:-force_load,$<TARGET_FILE:orcacore>" "LINKER:-force_load,$<TARGET_FILE:orcacore_mdns>")
target_link_libraries(orcacore_linkcheck PRIVATE orcacore orcacore_mdns ${ORCA_ENGINE_LIBS}
    c++ iconv z expat "-framework Foundation" "-framework Metal" "-framework QuartzCore" "-framework CoreGraphics"
    "-framework ModelIO" "-framework Accelerate" "-framework CoreFoundation" "-framework Security" "-framework UIKit"
    "-framework ImageIO" "-framework CoreText")
target_link_options(orcacore_linkcheck PRIVATE "SHELL:-F\"${ORCA_PYTHON_SLICE}\" -framework Python")
set_target_properties(orcacore_linkcheck PROPERTIES MACOSX_BUNDLE OFF XCODE_ATTRIBUTE_CODE_SIGNING_ALLOWED NO)

# the bridge is the library's public API: OCCore and the OCError* keys keep default visibility, because the packaged
# library prelinks the core with `ld -r`, which turns hidden symbols into local ones (everything else stays hidden)
set_property(SOURCE "${CMAKE_CURRENT_SOURCE_DIR}/Bridge/OCCore.mm" APPEND PROPERTY COMPILE_OPTIONS "-fvisibility=default")

# --- OrcaCoreTests: the iPad Simulator test host (Core/Tests, run by Scripts/run-core-tests.sh)
add_executable(orcacore_tests MACOSX_BUNDLE Tests/main.mm Tests/ArrangeReference.cpp)   # round 6 T30: 2.5.1 arrange reference
target_include_directories(orcacore_tests PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/Bridge/include")
# round 5a: the slice job's crash-path test installs its own event sink (orca::Host, Core/src/Host.hpp)
target_include_directories(orcacore_tests PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src" $<TARGET_PROPERTY:orcacore,INCLUDE_DIRECTORIES>)
target_compile_options(orcacore_tests PRIVATE -fobjc-arc)
# the arrange reference uses Core/Plater as the library sees them: the same defines (class layouts)
set_source_files_properties(Tests/ArrangeReference.cpp PROPERTIES COMPILE_DEFINITIONS "${ORCA_ENGINE_DEFINES};ORCA_MOBILE_CORE=1;ORCA_IOS=1")
# -force_load as separate linker arguments: "-Wl,-force_load,<path>" breaks on a path with spaces;
# LINKER: makes CMake quote the path
target_link_options(orcacore_tests PRIVATE "LINKER:-force_load,$<TARGET_FILE:orcacore>")
target_link_libraries(orcacore_tests PRIVATE orcacore ${ORCA_ENGINE_LIBS}
    c++ iconv z expat "-framework Foundation" "-framework Metal" "-framework QuartzCore" "-framework CoreGraphics"
    "-framework ModelIO" "-framework Accelerate" "-framework CoreFoundation" "-framework Security" "-framework UIKit"
    "-framework ImageIO" "-framework CoreText")
target_link_options(orcacore_tests PRIVATE "SHELL:-F\"${ORCA_PYTHON_SLICE}\" -framework Python" "LINKER:-rpath,@executable_path/Frameworks")
# round 4: the Simulator's Keychain needs an application identifier; Simulator apps carry their entitlements in a
# __TEXT,__entitlements section (as Xcode links them), the signature stays ad hoc (run-core-tests.sh)
if (CMAKE_OSX_SYSROOT MATCHES "[Ss]imulator")
    target_link_options(orcacore_tests PRIVATE "LINKER:-sectcreate,__TEXT,__entitlements,${CMAKE_CURRENT_SOURCE_DIR}/Tests/Simulator.entitlements")
endif ()
set_target_properties(orcacore_tests PROPERTIES OUTPUT_NAME OrcaCoreTests
    MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/Tests/Info.plist.in")

# --- shaders: OrcaCore.metallib (device) or OrcaCore-simulator.metallib (Simulator); the renderer picks its own
if (CMAKE_OSX_SYSROOT MATCHES "[Ss]imulator")
    set(_metal_sdk iphonesimulator)
    set(_metallib_name OrcaCore-simulator.metallib)
    set(_metal_min -mios-simulator-version-min=${CMAKE_OSX_DEPLOYMENT_TARGET})
else ()
    set(_metal_sdk iphoneos)
    set(_metallib_name OrcaCore.metallib)
    set(_metal_min -mios-version-min=${CMAKE_OSX_DEPLOYMENT_TARGET})
endif ()
set(_metal_src "${CMAKE_CURRENT_SOURCE_DIR}/Shaders/OrcaCore.metal")
configure_file("${_metal_src}" "${CMAKE_CURRENT_BINARY_DIR}/OrcaCore.metal" COPYONLY)
execute_process(COMMAND xcrun -sdk ${_metal_sdk} metal --version RESULT_VARIABLE _metal_rc OUTPUT_QUIET ERROR_QUIET)
if (NOT _metal_rc EQUAL 0)
    message(WARNING "No Metal Toolchain (xcodebuild -downloadComponent MetalToolchain): shipping OrcaCore.metal, compiled at runtime")
    return()
endif ()
add_custom_command(OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/${_metallib_name}"
    COMMAND xcrun -sdk ${_metal_sdk} metal ${_metal_min} -c "${_metal_src}" -o "${CMAKE_CURRENT_BINARY_DIR}/OrcaCore.air"
    COMMAND xcrun -sdk ${_metal_sdk} metallib "${CMAKE_CURRENT_BINARY_DIR}/OrcaCore.air" -o "${CMAKE_CURRENT_BINARY_DIR}/${_metallib_name}"
    DEPENDS "${_metal_src}")
add_custom_target(orcacore_metallib ALL DEPENDS "${CMAKE_CURRENT_BINARY_DIR}/${_metallib_name}")
add_dependencies(orcacore_linkcheck orcacore_metallib)
add_dependencies(orcacore_tests orcacore_metallib)
