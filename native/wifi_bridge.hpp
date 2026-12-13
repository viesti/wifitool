#pragma once

#include <cstddef>
#include <string>
#include <vector>

namespace wifitool {

enum class AuthStatus : int {
  Authorized = 0,
  Denied = 1,
  Restricted = 2,
  NotDetermined = 3,
  NoAppBundle = 4,
};

struct InfoElement {
  int id{};
  std::string hex{};
  std::string ascii{};
};

struct InterfaceInfo {
  bool available{};
  bool power_on{};
  std::string name{};
  std::string ssid{};
  std::string bssid{};
  std::string ap_name{};
  long rssi{};
  long noise{};
  double tx_rate{};
  long channel{};
};

struct NetworkInfo {
  std::string ssid{};
  std::string bssid{};
  std::string ap_name{};
  long rssi{};
  long noise{};
  long channel{};
  std::string band{};
  int width_mhz{};
  bool connected{};
  std::vector<InfoElement> ies{};
};

struct ScanResult {
  bool ok{};
  std::string error{};
  InterfaceInfo iface{};
  std::vector<NetworkInfo> networks{};
};

int ensure_location_auth(int timeout_ms);
ScanResult scan_networks();
void sleep_ms(int ms);

} // namespace wifitool
