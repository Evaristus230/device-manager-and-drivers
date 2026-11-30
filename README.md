# Device Manager & Drivers

A hands-on Windows 11 endpoint troubleshooting lab: a real onboard Ethernet
adapter that will not start, diagnosed from Device Manager and PowerShell,
written up the way a service desk would escalate it.

| | |
|---|---|
| **Host** | HP EliteBook 830 G6 |
| **OS** | Windows 11 Pro, build 26300 |
| **Faulting device** | Intel(R) Ethernet Connection (6) I219-V |
| **Problem code** | Code 10 — `CM_PROB_FAILED_START` |
| **Status** | Diagnosed. Remediation ladder defined, fix pending reboot. |
| **Evidence** | 6 screenshots + JSON export + event history |

---

## Why this device matters

Device Manager is the first place a Windows support technician looks when
"the internet is down" turns out to be "the network card is missing". It is also
where most entry-level candidates are weakest: they can read an error icon, but
they cannot explain what the error code means, cannot tell a driver problem from
a hardware problem, and cannot prove which one it is.

This lab exists to close that gap with a genuine fault rather than a simulated
one. The adapter in this machine has failed to start on every boot since the
operating system was installed. Nothing was staged for the write-up.

---

## The symptom

```
Intel(R) Ethernet Connection (6) I219-V
Status  : Error
Problem : CM_PROB_FAILED_START
          This device cannot start. (Code 10).
```

The user-visible symptom is simple: no wired network, no matter what is plugged
into the RJ-45 port. The port's link LEDs stay dark. Wi-Fi works normally, which
is exactly why the fault survived unnoticed for six weeks — the machine was
still usable, so nobody chased it.

That is the first lesson in the write-up: **a working workaround hides an
unresolved fault.**

---

## What is inside

```
device-manager-and-drivers/
├── README.md                      this file
├── incident-report.md             full Symptom → Investigation → Root cause → Fix → Verification → Prevention
├── evidence/
│   ├── device-manager.png         the device tree, fault highlighted
│   ├── device-status.png          General tab: Code 10
│   ├── driver-information.png     Driver tab: version, date, provider
│   ├── hardware-id.png            Details tab: hardware IDs
│   ├── device-events.png          Events tab: driver event history
│   ├── powershell-diagnostics.png scripted diagnostic output
│   ├── powershell-diagnostics.txt raw pnputil output behind the console report
│   ├── setupapi-driver-selection.txt
│   │                              setupapi.dev.log excerpt from the driver-update attempt
│   └── device-diagnostics-*.json  the same report, machine-readable
└── scripts/
    ├── Get-DeviceDiagnostics.ps1  read-only collector, console + JSON
    └── Capture-DeviceManagerEvidence.ps1
                                     reproducible screenshot capture
```

---

## How the evidence was produced

Every screenshot in `evidence/` was captured by a script, not by hand. That
matters for two reasons: the images can be regenerated if the machine changes,
and the capture itself is part of the work being demonstrated.

```powershell
# read-only diagnostic report, printed and exported as JSON
# -RedactHostName is used for the copies committed here
.\scripts\Get-DeviceDiagnostics.ps1 -DeviceMatch 'I219-V' -ExportPath .\evidence -RedactHostName

# opens Device Manager, selects the faulting adapter, captures all six shots
# self-elevates: answer one UAC prompt
.\scripts\Capture-DeviceManagerEvidence.ps1 -OutDir .\evidence
```

Two things in that capture script are worth knowing about, because both cost
real time to discover.

**It has to run elevated.** `mmc.exe` — the process that hosts the Device
Manager snap-in — auto-elevates to High integrity. A Medium-integrity PowerShell
session therefore cannot drive its window at all: User Interface Privilege
Isolation rejects the window messages with `ERROR_ACCESS_DENIED` (5). The script
detects this and relaunches itself elevated.

**It drives MMC by keyboard, not UI Automation.** The snap-in's device tree is a
legacy Win32 `SysTreeView32` control and exposes no usable UI Automation tree.
Because `SendKeys` is global input injection, the script asserts that Device
Manager really is the foreground window before *every* keystroke and throws
rather than typing into whatever else you have focused.

---

## The five-minute version

1. The adapter is present in Device Manager but reports **Code 10**, not Code 28.
   The driver is installed. The hardware is refusing to start.
2. The driver bound to it is the **inbox Microsoft driver from 2015**
   (`net1ic64.inf`, v12.19.1.32) — not an HP or Intel OEM package.
3. There is **no MAC address** and the adapter is **absent from
   `netsh interface show interface`**. The NDIS miniport never registered.
4. The driver has logged **Event ID 24, "Unable to start the network adapter"**
   on every boot since 15 October 2026 — 44 occurrences.
5. A driver update attempt through Device Manager found **no better match**,
   because no OEM driver exists in the driver store.

Full reasoning, including the differential diagnosis and what each alternative
would have looked like: [`incident-report.md`](incident-report.md).

---

## Evidence

Six captures, all produced by the script in [`scripts/`](scripts/). Full-size
originals are in [`evidence/`](evidence/).

### The device tree

![Device Manager with Network adapters expanded, showing Intel(R) Ethernet Connection (6) I219-V selected with a yellow warning overlay, alongside the working Wireless-AC 9560 and VirtualBox adapters](evidence/device-manager.png)

The adapter enumerates and is named correctly, so Windows matched a driver to it.
That rules out "unknown device" before any other investigation starts. The
working Wi-Fi adapter two rows below is the reason nobody noticed.

### General tab — the problem code

![Device properties General tab reading "This device cannot start. (Code 10)" with the detail "{Operation Failed} The requested operation was unsuccessful."](evidence/device-status.png)

Code 10, not 28. The driver is installed; the hardware refused to start.

### Driver tab — what is actually bound

![Driver tab showing Driver Provider Microsoft, Driver Date 3/8/2015, Driver Version 12.19.1.32](evidence/driver-information.png)

Provider **Microsoft**, date **2015**. This is the in-box driver, not an HP or
Intel package — the single most actionable fact in the whole investigation.

### Details tab — the hardware IDs

![Details tab with the property Hardware Ids selected, listing four PCI IDs beginning PCI\VEN_8086&DEV_15BE](evidence/hardware-id.png)

`VEN_8086` is Intel, `DEV_15BE` is the I219-V. These IDs are what you paste into
a vendor driver search when Device Manager's own update path comes back empty.

### Events tab — the sequence

![Events tab listing Device install requested, Device configured (net1ic64.inf), Device not started (e1i68x64) within the same second on 10/15/2026](evidence/device-events.png)

*Configured*, then *not started*, in the same second. The driver installed
successfully and the device failed immediately afterwards.

### Scripted diagnostics

![PowerShell console showing a structured diagnostic report with sections for target device, bound driver, hardware IDs, failure history, network binding and a verdict](evidence/powershell-diagnostics.png)

The same facts collected by [`scripts/Get-DeviceDiagnostics.ps1`](scripts/Get-DeviceDiagnostics.ps1),
which also exports them as JSON so the result can be diffed between machines.

---

## What this demonstrates

| Skill | Where to look |
|---|---|
| Reading Device Manager problem codes and knowing what they exclude | `incident-report.md` §4 |
| Distinguishing driver faults from hardware faults with evidence | `incident-report.md` §4–5 |
| Reading hardware IDs and mapping them to a vendor/device pair | `evidence/hardware-id.png` |
| Correlating Event Viewer history with a device state | `evidence/device-events.png` |
| Scripted evidence collection instead of manual screenshots | `scripts/` |
| Writing an escalation a second-line engineer can act on | `incident-report.md` §7 |

---

## Scope and honesty notes

- The remediation in this lab is **incomplete at the time of writing**. The
  diagnosis is evidenced; the fix requires an elevated session and a reboot,
  and its outcome is recorded in §6 of the incident report rather than assumed.
- Machine name, serial number, MAC address and user paths are deliberately
  excluded from the committed evidence. The host name is redacted in the
  Device Manager capture and replaced with `LAB-PC` in the JSON export; nothing
  else in either artifact was altered.
- This is a lab machine. No production system was touched.

---

*Part of the [Windows 11 IT Support](https://github.com/Evaristus230/windows-11-it-support) lab series.*
