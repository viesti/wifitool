#include "wifi_bridge.hpp"

#import <AppKit/AppKit.h>
#import <CoreLocation/CoreLocation.h>
#import <CoreWLAN/CoreWLAN.h>
#import <Foundation/Foundation.h>

#include <chrono>
#include <cstdint>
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

        NSData *ieData = [net informationElementData];
        if (ieData && [ieData length] > 0) {
          const uint8_t *raw = static_cast<const uint8_t *>([ieData bytes]);
          info.ie_bytes.assign(raw, raw + [ieData length]);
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
