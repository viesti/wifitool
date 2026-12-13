#pragma once

#include <cstddef>
#include <cstdint>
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

struct InterfaceInfo {
  bool available{};
  bool power_on{};
  std::string name{};
  std::string ssid{};
  std::string bssid{};
  long rssi{};
  long noise{};
  double tx_rate{};
  long channel{};
};

struct NetworkInfo {
  std::string ssid{};
  std::string bssid{};
  long rssi{};
  long noise{};
  long channel{};
  std::string band{};
  int width_mhz{};
  bool connected{};
  std::vector<uint8_t> ie_bytes{};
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
