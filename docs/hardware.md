# Hardware

## Pis - `calisto`, `europa`, `ganymede` (identical)

- Board: Raspberry Pi 5 8GB
- Hats: Pimoroni NVMe Base Gen3 on the bottom. Waveshare PoE HAT (H) on top.
- Power: PoE via RJ45 1Gbps port.
- Storage: 4TB NVMe on NVMe HAT. No SD cards.
- Cooling: active cooler.
- Other Ports: vacant (USB / HDMI / audio).
- OS: NixOS via `nixos-raspberrypi` flake, 16k page-size kernel module.

Implications:
- 1Gbps per Pi is the ceiling (Pi NIC).
- No SD wear concern.
- Vacant USB ports are the HA expansion path (for e.g. Zigbee/Z-Wave/Matter dongles, Coral TPU for Frigate).

## Network

- Switch: Zyxel XMG-108HP, unmanaged, 2.5G (100/1000/2500) + PoE.
  - Wired to: 3x Pis, `marcel-pc`, USG, Ubiquiti U6LR.
  - no VLANs, no SNMP, no port mirroring.
- Router: UniFi USG.
- AP: Ubiquiti U6LR (PoE powered via switch).
- Uplink: Likely behind CGNAT. Public IPv6 and port-forwards not available.

## Other Hosts

- `marcel-pc`
- `marcel-laptop` - roaming / WiFi
- `marcelPi` (Pi4) - legacy service workhorse to be migrated from
- Android phone - roaming / WiFi
