# NVMe Monitor

A native macOS menu bar app that tracks NVMe SSD SMART health and endurance over time — writes, reads, temperature, wear, power cycles — with local history and charts. No cloud, no telemetry: everything lives in a local SQLite database.

## Why

macOS has no built-in way to watch how fast an internal NVMe drive is wearing out or how much has been written to it over time. NVMe Monitor reads the drive's SMART/Health log page directly via IOKit, samples it on a schedule, and keeps a local time series so you can see trends (daily/weekly/monthly/yearly), not just a single snapshot.

## Features

- **Menu bar item** showing a live metric (data written in the last 24 h, temperature, or wear %) with a red warning glyph when the last read failed.
- **Background collection** on a configurable interval (5 min – 24 h, default 60 min).
- **History & charts** for every SMART attribute (writes, reads, temperature, wear, power-on hours, power cycles, unsafe shutdowns, media/error log counts, critical warning flags), bucketed by day/week/month/year.
- **Local SQLite storage** (`~/Library/Application Support/NVMeMonitor/history.sqlite` by default, overridable via `NVME_MONITOR_DB`).
- **Export/import**: CSV export of the full history, standalone `.sqlite` export, and import to merge a previous export back in.
- **Multi-device aware**: discovers every whole-disk NVMe device that exposes the SMART interface (external synthesized/APFS volumes are de-duplicated against their physical parent).

## Screenshots

Populated with synthetic sample data generated via `NVMeProbe seed` — no real device identity or personal file paths.

| Overview | Attribute detail | Settings |
| --- | --- | --- |
| ![Overview](docs/screenshots/overview.png) | ![Attribute detail](docs/screenshots/attribute-detail.png) | ![Settings](docs/screenshots/settings.png) |

## How it works

- `CNVMeSMART` — a small C shim over IOKit that issues the NVMe SMART/Health log page (log page `02h`) read.
- `NVMeCore` — Swift library: device discovery (`DeviceLocator`), SMART decoding (`SMARTReader`), the SQLite-backed history store, series/aggregation logic, CSV/DB import-export, settings.
- `NVMeMonitor` — the SwiftUI menu bar app: menu bar label/menu, a statistics window (overview + per-attribute detail with charts), and a settings window.
- `NVMeProbe` — a headless CLI over the same `NVMeCore` library, useful for scripting, debugging, and self-tests.

## Requirements

- macOS 15+
- Swift 6 toolchain (Xcode or Command Line Tools)
- Apple Silicon or Intel Mac with an internal NVMe SSD

## Build & run

```sh
make run     # swift build -c release, assemble NVMeMonitor.app, ad-hoc sign, open it
```

Other targets:

```sh
make build   # swift build -c release
make app     # assemble build/NVMeMonitor.app (hand-built bundle: no Xcode project on this machine)
make probe   # build the NVMeProbe CLI
```

The app bundle is hand-assembled (`Makefile`'s `app` target) rather than produced by Xcode, and is ad-hoc code-signed — required for the menu bar item and window server access to work.

## NVMeProbe CLI

```sh
.build/release/NVMeProbe <command> [args]

  snapshot                       read SMART for the first NVMe device (no DB access)
  collect                        store one sample per device
  stats                          database path, device/sample counts, first/last sample
  series <attribute> <range>     TSV buckets; range = day|week|month|year
  export-csv <path>              write the whole history as CSV
  export-db <path>               write a standalone copy of the database
  import <path>                  merge a .csv or .sqlite export
  seed --output <new.sqlite> [--days N] [--interval-minutes M]
  selftest                       run aggregation/storage/transfer assertions
```

The database location follows `$NVME_MONITOR_DB`, else `~/Library/Application Support/NVMeMonitor/history.sqlite`.

## Development

```sh
make lint       # swiftlint
make lint-fix   # swiftlint --fix
make selftest   # build NVMeProbe and run its aggregation/storage/transfer self-tests
make clean      # remove .build and build
```

## Privacy

All data (device identity, SMART samples) stays in the local SQLite database. Nothing is sent over the network.
