#pragma once
// The Device tab's printer page (DevicePage.cpp), for device.state
#include <string>
#include <nlohmann/json.hpp>
#include "libslic3r/PrintConfig.hpp"

namespace orca {
std::string    device_page_url(Slic3r::DynamicPrintConfig &cfg, bool reload);
nlohmann::json device_page_info(const Slic3r::DynamicPrintConfig &cfg);
}
