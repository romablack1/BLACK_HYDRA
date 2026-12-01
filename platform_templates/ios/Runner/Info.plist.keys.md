# Required Info.plist entries

`prepare-platforms-ios.sh` merges these keys into Flutter-generated `ios/Runner/Info.plist` without replacing Flutter's bundle metadata:

```xml
<key>CFBundleDisplayName</key>
<string>BLACK HYDRA</string>
<key>NSLocalNetworkUsageDescription</key>
<string>BLACK HYDRA uses your local network to connect to your own computers and provide an explicitly enabled local host node.</string>
<key>NSBonjourServices</key>
<array>
  <string>_http._tcp</string>
  <string>_rfb._tcp</string>
  <string>_ssh._tcp</string>
</array>
<key>NSAppTransportSecurity</key>
<dict>
  <key>NSAllowsLocalNetworking</key>
  <true/>
</dict>
```
