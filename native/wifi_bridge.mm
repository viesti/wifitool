#include "wifi_bridge.hpp"

#import <AppKit/AppKit.h>
#import <CoreLocation/CoreLocation.h>
#import <CoreWLAN/CoreWLAN.h>
#import <Foundation/Foundation.h>

#include <chrono>
#include <cstdint>
#include <cstdio>
#include <thread>

@interface WifiToolLocationDelegate : NSObject <CLLocationManagerDelegate>
@property(nonatomic, assign) CLAuthorizationStatus status;
@property(nonatomic, assign) BOOL resolved;
@end

@implementation WifiToolLocationDelegate

- (instancetype)initWithStatus:(CLAuthorizationStatus)initialStatus {
  self = [super init];
  if (self) {
    _status = initialStatus;
    _resolved = (initialStatus != kCLAuthorizationStatusNotDetermined);
  }
  return self;
}

- (void)locationManagerDidChangeAuthorization:(CLLocationManager *)manager {
  self.status = [manager authorizationStatus];
  if (self.status != kCLAuthorizationStatusNotDetermined) {
    self.resolved = YES;
  }
}

@end

namespace wifitool {

namespace {

std::string ns_to_std(NSString *s) {
  if (!s) {
    return {};
  }
  const char *utf8 = [s UTF8String];
  return utf8 ? std::string(utf8) : std::string{};
}

AuthStatus map_auth_status(CLAuthorizationStatus status) {
  switch (status) {
  case kCLAuthorizationStatusAuthorizedAlways:
    return AuthStatus::Authorized;
  case kCLAuthorizationStatusDenied:
    return AuthStatus::Denied;
  case kCLAuthorizationStatusRestricted:
    return AuthStatus::Restricted;
  case kCLAuthorizationStatusNotDetermined:
  default:
    return AuthStatus::NotDetermined;
  }
}

std::string format_band(CWChannel *ch) {
  if (!ch) {
    return "?";
  }
  switch (static_cast<long>(ch.channelBand)) {
  case kCWChannelBand2GHz:
    return "2.4GHz";
  case kCWChannelBand5GHz:
    return "5GHz";
  case 3: // kCWChannelBand6GHz
    return "6GHz";
  default:
    return "?";
  }
}

int format_width_mhz(CWChannel *ch) {
  if (!ch) {
    return 0;
  }
  switch (ch.channelWidth) {
  case kCWChannelWidth20MHz:
    return 20;
  case kCWChannelWidth40MHz:
    return 40;
  case kCWChannelWidth80MHz:
    return 80;
  case kCWChannelWidth160MHz:
    return 160;
  default:
    return 0;
  }
}

std::string hex_string(const uint8_t *data, size_t len) {
  std::string out;
  out.reserve(len * 3);
  char buf[4];
  for (size_t i = 0; i < len; ++i) {
    if (i > 0) {
      out.push_back(' ');
    }
    std::snprintf(buf, sizeof(buf), "%02x", data[i]);
    out.append(buf);
  }
  return out;
}

std::string ascii_preview(const uint8_t *data, size_t len) {
  std::string out;
  out.reserve(len);
  for (size_t i = 0; i < len; ++i) {
    uint8_t c = data[i];
    out.push_back((c >= 0x20 && c <= 0x7e) ? static_cast<char>(c) : '.');
  }
  return out;
}

std::string extract_clean_string(const uint8_t *data, size_t len) {
  if (!data || len == 0) {
    return {};
  }
  size_t actual_len = 0;
  while (actual_len < len && data[actual_len] != 0) {
    ++actual_len;
  }
  while (actual_len > 0 &&
         (data[actual_len - 1] == ' ' || data[actual_len - 1] == '\t' ||
          data[actual_len - 1] == '\r' || data[actual_len - 1] == '\n')) {
    --actual_len;
  }
  if (actual_len == 0) {
    return {};
  }
  for (size_t i = 0; i < actual_len; ++i) {
    uint8_t c = data[i];
    if (c < 0x20 || c == 0x7f) {
      return {};
    }
  }
  return std::string(reinterpret_cast<const char *>(data), actual_len);
}

std::string ap_name_from_ie(uint8_t eid, const uint8_t *payload, size_t elen) {
  if (!payload || elen == 0) {
    return {};
  }

  // Cisco CCX AP Name IE (0x85 / 133): 16-byte AP name starting at offset 10
  if (eid == 0x85 && elen >= 26) {
    return extract_clean_string(payload + 10, 16);
  }

  // Vendor-Specific IE (0xDD / 221)
  if (eid == 0xDD && elen >= 4) {
    // Ubiquiti OUI 00:15:6d, subtype 0x01: "Show AP Name in Beacon"
    if (payload[0] == 0x00 && payload[1] == 0x15 && payload[2] == 0x6d &&
        elen > 4 && payload[3] == 0x01) {
      return extract_clean_string(payload + 4, elen - 4);
    }

    // Aruba OUI 00:0b:86
    if (payload[0] == 0x00 && payload[1] == 0x0b && payload[2] == 0x86 &&
        elen > 5 && payload[3] == 0x01 && payload[4] == 0x03) {
      return extract_clean_string(payload + 5, elen - 5);
    }

    // Mist OUI 5c:5b:35
    if (payload[0] == 0x5c && payload[1] == 0x5b && payload[2] == 0x35 &&
        elen > 4 && payload[3] == 0x01) {
      return extract_clean_string(payload + 4, elen - 4);
    }

    // Ruckus OUI 00:13:92
    if (payload[0] == 0x00 && payload[1] == 0x13 && payload[2] == 0x92 &&
        elen > 4 && payload[3] == 0x03) {
      return extract_clean_string(payload + 4, elen - 4);
    }
  }

  return {};
}

void parse_ies(NSData *ie_data, std::vector<InfoElement> &out_ies, std::string &out_ap_name) {
  if (!ie_data || [ie_data length] == 0) {
    return;
  }
  const uint8_t *bytes = static_cast<const uint8_t *>([ie_data bytes]);
  const size_t total_len = static_cast<size_t>([ie_data length]);
  size_t pos = 0;

  while (pos + 2 <= total_len) {
    uint8_t eid = bytes[pos];
    uint8_t elen = bytes[pos + 1];
    if (pos + 2 + elen > total_len) {
      break;
    }
    const uint8_t *payload = bytes + pos + 2;

    InfoElement ie{};
    ie.id = static_cast<int>(eid);
    ie.hex = hex_string(payload, elen);
    ie.ascii = ascii_preview(payload, elen);
    out_ies.push_back(std::move(ie));

    if (out_ap_name.empty()) {
      out_ap_name = ap_name_from_ie(eid, payload, elen);
    }

    pos += 2 + elen;
  }
}

} // namespace

int ensure_location_auth(int timeout_ms) {
  @autoreleasepool {
    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier];
    if (!bundleId || [bundleId length] == 0) {
      return static_cast<int>(AuthStatus::NoAppBundle);
    }

    CLLocationManager *mgr = [[CLLocationManager alloc] init];
    CLAuthorizationStatus current = [mgr authorizationStatus];
    if (current != kCLAuthorizationStatusNotDetermined) {
      return static_cast<int>(map_auth_status(current));
    }

    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];

    WifiToolLocationDelegate *delegate =
        [[WifiToolLocationDelegate alloc] initWithStatus:current];
    mgr.delegate = delegate;

    [mgr requestWhenInUseAuthorization];
    [mgr startUpdatingLocation];

    NSDate *deadline =
        [NSDate dateWithTimeIntervalSinceNow:(static_cast<double>(timeout_ms) / 1000.0)];
    while (!delegate.resolved && [[NSDate date] compare:deadline] == NSOrderedAscending) {
      NSDate *slice = [NSDate dateWithTimeIntervalSinceNow:0.05];
      [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:slice];
    }

    [mgr stopUpdatingLocation];
    mgr.delegate = nil;

    return static_cast<int>(map_auth_status(delegate.status));
  }
}

ScanResult scan_networks() {
  @autoreleasepool {
    ScanResult res{};
    CWInterface *iface = [[CWWiFiClient sharedWiFiClient] interface];
    if (!iface) {
      res.ok = false;
      res.error = "No Wi-Fi interface found";
      return res;
    }

    res.iface.available = true;
    res.iface.power_on = [iface powerOn];
    res.iface.name = ns_to_std([iface interfaceName]);
    res.iface.ssid = ns_to_std([iface ssid]);
    res.iface.bssid = ns_to_std([iface bssid]);
    res.iface.rssi = [iface rssiValue];
    res.iface.noise = [iface noiseMeasurement];
    res.iface.tx_rate = [iface transmitRate];
    CWChannel *ifaceChannel = [iface wlanChannel];
    res.iface.channel = ifaceChannel ? static_cast<long>(ifaceChannel.channelNumber) : 0;

    if (!res.iface.power_on) {
      res.ok = false;
      res.error = "Wi-Fi interface is powered off";
      return res;
    }

    NSError *err = nil;
    NSSet<CWNetwork *> *nets = [iface scanForNetworksWithName:nil error:&err];
    if (err != nil) {
      res.ok = false;
      res.error = ns_to_std([err localizedDescription]);
      return res;
    }

    res.ok = true;
    if (nets) {
      res.networks.reserve([nets count]);
      for (CWNetwork *net in nets) {
        NetworkInfo info{};
        info.ssid = ns_to_std([net ssid]);
        info.bssid = ns_to_std([net bssid]);
        info.rssi = [net rssiValue];
        info.noise = [net noiseMeasurement];

        CWChannel *ch = [net wlanChannel];
        info.channel = ch ? static_cast<long>(ch.channelNumber) : 0;
        info.band = format_band(ch);
        info.width_mhz = format_width_mhz(ch);

        if (!info.bssid.empty() && !res.iface.bssid.empty()) {
          info.connected = (info.bssid == res.iface.bssid);
        } else if (!info.ssid.empty() && !res.iface.ssid.empty()) {
          info.connected = (info.ssid == res.iface.ssid && info.channel == res.iface.channel);
        } else {
          info.connected = false;
        }

        parse_ies([net informationElementData], info.ies, info.ap_name);
        if (info.connected && !info.ap_name.empty() && res.iface.ap_name.empty()) {
          res.iface.ap_name = info.ap_name;
        }

        res.networks.push_back(std::move(info));
      }
    }

    return res;
  }
}

void sleep_ms(int ms) {
  if (ms > 0) {
    std::this_thread::sleep_for(std::chrono::milliseconds(ms));
  }
}

} // namespace wifitool
