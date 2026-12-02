# drivers

Three thin Python drivers. Each one prints a single JSON line per reading to stdout and keeps no state and no business rules. The hub starts and supervises them.

| Driver | Library | Reads |
| --- | --- | --- |
| `ble_bridge/` | bleak | BLE transport for the ELM327 (OBD) adapter |
| `bluetti/` | bluetti-bt-lib | Charge, input and output power |
| `starlink/` | starlink-grpc-tools | Link state, latency, obstruction, GPS |

Managed with uv and a lockfile.
