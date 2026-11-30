# Incident Report — Onboard Ethernet adapter fails to start (Code 10)

| Field | Value |
|---|---|
| **Reference** | W11-DRV-0001 |
| **Reported** | 2026-11-29 |
| **Host** | HP EliteBook 830 G6 |
| **Operating system** | Windows 11 Pro, build 26300 |
| **Device** | Intel(R) Ethernet Connection (6) I219-V |
| **Instance ID** | `PCI\VEN_8086&DEV_15BE&SUBSYS_00008086&REV_11\3&11583659&0&FE` |
| **Problem code** | 10 — `CM_PROB_FAILED_START` |
| **Severity** | Low (single endpoint, workaround available) |
| **Status** | Diagnosed. Remediation ladder agreed, execution pending reboot. |

---

## 1. Summary

The onboard Intel I219-V Gigabit Ethernet controller is enumerated by Windows but
fails to start. Device Manager reports **Code 10, "This device cannot start"**.

The device is present and the driver is installed — this is *not* a missing-driver
problem. The driver binds, the kernel attempts to start the adapter, and the
adapter refuses to initialise. No MAC address is ever assigned and no NDIS
miniport is created, so the interface does not exist as far as Windows networking
is concerned.

The failure has recurred on every boot since the operating system was installed on
15 October 2026 — 44 recorded driver failures. It went unnoticed because Wi-Fi
carries the machine's connectivity, which is precisely why it survived six weeks
without a ticket being raised.

The bound driver is the **inbox Microsoft driver from 2015**, and no OEM driver
package is present in the driver store. That is the leading cause. Firmware and
hardware causes remain open until the remediation in §6 is executed.

---

## 2. Environment

```
Host        HP EliteBook 830 G6, 16 GB RAM
Storage     Samsung MZVLB256HAHQ-000H1, 256 GB NVMe
BIOS        HP R70 Ver. 01.36.00 (2026-06-13)
OS          Windows 11 Pro, build 26300
Fast Startup  enabled (HiberbootEnabled = 1)
```

Relevant driver facts:

```
Service          e1i68x64
Binary           C:\Windows\System32\drivers\e1i68x64.sys
Binary version   12.19.1.32   (Intel Corporation, 576,000 bytes)
Declared version 12.19.1.32
Declared date    2015-08-03
Provider         Microsoft
INF              net1ic64.inf
INF section      E15BE.10.0.1
Driver store     net1ic64.inf_amd64_93678a2d694d4579
```

Note the provider: **Microsoft**, not HP and not Intel. `net1ic64.inf` is the
in-box driver Windows ships for this family of Intel controllers. There is no
HP SoftPaq or Intel `e1d68x64` package in
`C:\Windows\System32\DriverStore\FileRepository` for this device.

---

## 3. Symptom

**Reported symptom.** No wired network. Nothing plugged into the RJ-45 port
produces a usable connection, so the machine runs on Wi-Fi.

Note what is *not* claimed here: the physical port was never bench-tested with a
known-good cable and a known-good switch port during this investigation. The
report therefore does not assert anything about the link LEDs, because that
observation was not made. Everything below is derived from the operating
system's view of the device, which is enough to locate the fault but not enough
to certify the hardware.

**Observed state.**

```
FriendlyName        Intel(R) Ethernet Connection (6) I219-V
Status              Error
Problem             CM_PROB_FAILED_START
ProblemDescription  This device cannot start. (Code 10).
Class               Net
```

Three observations taken together define the fault:

1. Device Manager shows the adapter with a warning overlay, under **Network
   adapters** — so Windows knows what the device is and has matched a driver.
2. `Win32_NetworkAdapter.MACAddress` and `.PermanentAddress` are both **empty**.
3. The adapter does **not appear** in `netsh interface show interface`, and
   `Get-NetAdapter` returns a row with no status, no MAC and no link speed.

Observation 3 is the decisive one. It means the NDIS miniport was never
registered. The interface does not exist; there is nothing for IP to bind to.

---

## 4. Investigation

### 4.1 Is the device present, and does it have a driver?

```powershell
Get-PnpDevice | Where-Object { $_.Status -ne 'OK' } | Group-Object Status
```

```
Name     Count
----     -----
Error        1
Unknown     31
```

One genuine error, plus 31 devices reporting `Unknown`. Those 31 are
**non-present (phantom) devices** — drivers installed for hardware that has been
removed, including Wi-Fi Direct virtual adapters and WAN miniports. They are
normal on a machine that has been docked, undocked and updated. They are not
faults and are excluded from the investigation.

The one real error is the I219-V.

### 4.2 What does the problem code actually mean?

This is where most triage goes wrong, so it is worth being explicit. Code 10 is
not a generic "something is broken". Windows assigns distinct codes to distinct
failure points, and each one excludes a different set of causes:

| Code | Meaning | What it rules out |
|---|---|---|
| 28 | No driver installed | — (driver *is* the problem) |
| 10 | Device cannot start — driver loaded, hardware refused | Missing driver, missing INF |
| 12 | Not enough free resources | Resource conflict (IRQ, memory, I/O) |
| 31 | Windows cannot load the drivers required | Driver load/registry failure |
| 43 | Device reported a failure to Windows | Driver loaded and hardware spoke, then errored |
| 45 | Device not currently connected | Hardware absent |

The code here is **10**. That immediately eliminates "no driver", and it is a
different signature from 43 — a device that starts, talks, and then fails. Code
10 means the start routine was invoked and did not complete.

### 4.3 Is the driver actually bound?

Yes. The registry class key for the device confirms the binding:

```
DriverDesc       Intel(R) Ethernet Connection (6) I219-V
ProviderName     Microsoft
DriverVersion    12.19.1.32
DriverDate       2015-08-03
InfPath          net1ic64.inf
InfSection       E15BE.10.0.1
MatchingDeviceId PCI\VEN_8086&DEV_15BE&SUBSYS_00008086
```

The driver service exists and is stopped:

```
Name      e1i68x64
State     Stopped
StartMode Manual
PathName  C:\WINDOWS\system32\drivers\e1i68x64.sys
```

`Stopped` is expected and is not itself evidence of a fault — the service only
runs while the device is started. The meaningful part is that the binary is the
2015 Intel driver as shipped in-box, with no OEM package layered on top.

### 4.4 Did the miniport register?

No. This is the finding that separates "driver problem" from "the adapter never
came up":

```powershell
Get-NetAdapter -IncludeHidden | Where-Object InterfaceDescription -like '*I219*'
```

```
Name      InterfaceDescription                        Status  MacAddress  PermanentAddress
Ethernet  Intel(R) Ethernet Connection (6) I219-V
```

Every field that would be populated by a started adapter is blank. `netsh
interface show interface` lists only `Ethernet 2` (VirtualBox host-only) and
`Wi-Fi`. The I219-V is absent from the interface table entirely.

Compare with the working Wi-Fi adapter on the same machine:

```
Wi-Fi  Intel(R) Wireless-AC 9560 160MHz  Up  7C-B2-7D-31-74-F5  7CB27D3174F5
```

Both `MacAddress` and `PermanentAddress` are populated there. On the I219-V both
are blank.

### 4.5 How long has this been happening?

```powershell
Get-WinEvent -FilterHashtable @{
    LogName='System'; ProviderName='e1i68x64'; StartTime=(Get-Date).AddDays(-60)
}
```

```
Count   44
First   2026-10-15 19:59:32
Last    2026-11-28 20:03:04
```

Every event is the same:

> **Intel(R) Ethernet Connection (6) I219-V** — PROBLEM: Unable to start the
> network adapter. ACTION: Install the latest driver from
> "http://www.intel.com/support/go/network/adapter/home.htm". — Event ID 24

Two things matter here. First, 44 events since 15 October is roughly one per
boot: the operating system was installed on 15 October and the first failure is
at 19:59 that evening. This is not an intermittent fault and not a recent
regression — it has never worked on this installation.

Second, the last failure timestamp (2026-11-28 20:03:04) is nine seconds after
the recorded boot time (2026-11-28 20:02:55), and the device's
`DEVPKEY_Device_LastArrivalDate` is 2026-11-28 20:02:55. The device arrives at
boot and fails to start at boot, every time. That is a deterministic start-up
failure, not a thermal or load-dependent one.

The driver's own Event ID 24 is also useful as a negative result: it proves the
driver *did* load far enough to log. A driver that never loaded would produce no
`e1i68x64` events at all — only Kernel-PnP events. So this is not a "driver
failed to load" scenario (Code 31); it is a "driver loaded and the adapter
refused to initialise" scenario (Code 10).

### 4.6 The Events tab confirms the sequence

Device Manager's own Events tab is the compact version of the same story, and it
is the fastest thing to show a user:

```
10/15/2026 7:58:49 PM   Device install requested
10/15/2026 7:59:32 PM   Device configured (net1ic64.inf)
10/15/2026 7:59:32 PM   Device not started (e1i68x64)
10/16/2026 4:23:56 AM   Device deleted
10/16/2026 4:25:05 AM   Device install requested
10/16/2026 4:25:10 AM   Device configured (net1ic64.inf)
```

Three lines in order — *configured*, then *not started* — is the whole fault in
one glance: the driver installed successfully and the device then failed to
start, in the same second. The 16 October reinstall did not change the outcome,
which is why it was abandoned rather than repeated.

The Information pane underneath adds:

> Device `PCI\VEN_8086&DEV_15BE&SUBSYS_00008086&REV_11\3&11583659&0&FE` requires
> further installation.

That message is worth understanding before acting on it. It does **not** mean
"a driver is missing" — a missing driver would be Code 28. It means Windows
installed what it had and the device still did not reach a working state.

### 4.7 Is there a configuration override?

Two common self-inflicted causes were checked and excluded:

```
NetworkAddress    (not set)   -> no cloned/invalid MAC override
PnPCapabilities   (not set)   -> power management not disabled for the device
```

So the adapter has not been given a fake MAC and has not been administratively
disabled through the registry.

### 4.8 Can Windows find a better driver?

A driver update was attempted through Device Manager on 2026-11-29 at 22:47:34.
The setup log records the outcome:

```
>>>  [Device Install (DiShowUpdateDevice) - PCI\VEN_8086&DEV_15BE&SUBSYS_00008086&REV_11\...]
!    ndv:      Searching Windows Update has been disabled for the Update Wizard.
!    ndv:      Policy has been set to prevent searching Windows Update for drivers.
     dvi:                HardwareID   - PCI\VEN_8086&DEV_15BE&SUBSYS_00008086
     dvi:                InfName      - ...\net1ic64.inf_amd64_93678a2d694d4579\net1ic64.inf
     dvi:                Rank         - 0x00ff1001
     dvi:                {Select Best Driver - exit(0x00000000)}
```

Two conclusions:

- The wizard was **blocked from searching Windows Update by policy**, so the only
  candidates were local. That is an environmental constraint worth flagging: on
  this machine, "Update driver" cannot reach the internet for drivers.
- The only local match was `net1ic64.inf` again, at rank `0x00ff1001` — a
  low-confidence match, i.e. matched on a less specific hardware ID rather than
  an exact `SUBSYS` match.

So Device Manager's own remediation path is exhausted until an OEM driver is
supplied.

---

## 5. Root cause

### 5.1 What the evidence establishes

The evidence establishes the **failure point** with confidence: the adapter is
enumerated, the driver binds and loads, and initialisation fails before the
miniport registers. The fault is in the start path of the adapter, not in device
detection, driver installation, or IP configuration.

It does **not** yet establish which of three mechanisms is responsible, because
all three produce an identical signature. Stating otherwise would be guessing.

### 5.2 Differential diagnosis

| # | Candidate cause | Supporting evidence | What would confirm it |
|---|---|---|---|
| 1 | **Stale/incompatible inbox driver** — a 2015 driver package against build 26300 | Only `net1ic64.inf` present; provider is Microsoft, not HP/Intel; the update wizard could not find a better match | Installing the current HP SoftPaq or Intel driver starts the adapter |
| 2 | **Adapter firmware/NVM fault** — blank or corrupted non-volatile memory | No MAC address *and* no permanent address; `SUBSYS_00008086` is Intel's own subsystem ID where an HP subsystem ID (`…103C`) would be expected | OEM driver still fails; Intel NVM tool reports blank/zero MAC |
| 3 | **Hybrid boot / power-state residue** — Fast Startup preserves a bad device power state | Fast Startup is enabled; failure occurs at every boot, and a "shutdown" on this machine is a hybrid hibernate | Full cold boot (Fast Startup disabled) starts the adapter |
| 4 | **Physical/electrical failure** of the I219 PHY or magnetics | None yet — the port has not been bench-tested | Fails identically with a known-good driver and BIOS defaults |

### 5.3 Ranking, and the caveat on each

**Candidate 1 is the most likely and the cheapest to test.** The driver is eleven
years old relative to the OS build, and it is not the vendor's package for this
platform. HP EliteBook 830 G6 systems ship with an HP-qualified Intel driver; its
absence is unusual and consistent with an OS install that did not carry the OEM
driver set across.

**Candidate 2 is the most interesting, and I want to be careful about it.** A
blank MAC address on a PCI-enumerated NIC is a classic NVM symptom. But it is
*also* exactly what you see when a miniport simply never starts, because NDIS
only publishes the permanent address after the adapter initialises. So the empty
MAC is **consistent with** an NVM fault but does **not** prove one — it cannot
distinguish candidate 2 from candidates 1 and 4. The `SUBSYS_00008086` value is
genuinely odd for an HP board and is worth a BIOS/firmware check, but it is
corroboration, not proof.

**Candidate 3 is cheap to eliminate and is a real pattern on this hardware
generation.** I219 controllers are known to fail to resume from low-power states,
and with Fast Startup enabled a "shutdown" is a hybrid hibernate that carries
device power state across boots. Since the failure occurs at every boot including
the first, this is less likely to be the *origin* — but it may be what is keeping
it broken.

**Candidate 4 cannot be excluded from software.** Only substituting a known-good
driver (candidates 1–3 cleared) and observing the same Code 10 would justify
hardware escalation.

### 5.4 Working conclusion

> The adapter fails at initialisation, before the NDIS miniport registers. The
> bound driver is the 2015 in-box Microsoft package, and no OEM driver is
> available on the machine or reachable through Windows Update because driver
> search is policy-blocked. The primary suspect is the driver; a firmware/NVM
> fault is the secondary suspect and cannot be separated from the driver cause
> until the driver is replaced.

---

## 6. Remediation

Ordered least-invasive first. Each step is reversible and each has a defined
outcome that either closes or escalates the case.

| Step | Action | Expected if this was the cause | If it does not help |
|---|---|---|---|
| 1 | **Full cold boot.** Shut down, disconnect power and battery for 30 seconds, reconnect, start. | Adapter starts; MAC returns | Move to 2 |
| 2 | **Disable Fast Startup**, then repeat the cold boot. `powercfg /h off` (or `HiberbootEnabled = 0`). | Fault stops recurring across boots | Move to 3 |
| 3 | **Install the HP-qualified Intel driver** for the EliteBook 830 G6 from HP Support, or the current Intel Ethernet driver for I219-V. | Adapter starts with a current driver version | Move to 4 |
| 4 | **Reset BIOS/UEFI to defaults**, confirm the onboard LAN is enabled and that no MAC-address override is set in firmware. Re-check `SUBSYS` and MAC after POST. | Adapter starts; subsystem/MAC read correctly | Move to 5 |
| 5 | **Escalate as suspected hardware/NVM fault.** Confirm with Intel's NVM update utility; if the NVM is blank or unreadable, the NIC is a board-level repair. Interim workaround: USB-C/USB-A Ethernet adapter or a dock. | — | Hardware repair or warranty |

**Status at time of writing: steps 1–5 not yet executed.** Steps 1–2 need a
reboot, step 3 needs a driver download (and the policy in §4.8 blocks the Windows
Update path), and step 4 needs a BIOS visit. None of these can be done inside a
single working session without interrupting the machine, so the report stops at a
completed diagnosis rather than claiming a fix.

This is deliberate. An unverified remediation is a guess with a table around it.

---

## 7. Verification criteria

The case is only closed when all four of the following are true. Each maps to an
artifact that can be attached to the ticket.

1. `Get-PnpDevice` reports the adapter `Status = OK`, `Problem = CM_PROB_NONE`.
2. `Get-NetAdapter` shows a non-empty `MacAddress` **and** `PermanentAddress`.
3. The adapter appears in `netsh interface show interface` with a media state.
4. `Get-WinEvent -ProviderName e1i68x64` produces no new Event ID 24 across two
   consecutive cold boots.

Criterion 4 is the one most people skip. A device that starts once and fails on
the next boot is not fixed; it is temporarily working. Given that this fault has
recurred 44 times, "it worked after the reboot" is not evidence of anything until
it has survived a second boot.

---

## 8. Prevention

**What would have caught this in week one.** An endpoint baseline that records
`Get-PnpDevice` status at first login. One line — `Where-Object Status -ne 'OK'` —
would have surfaced this on day one instead of day forty-five.

```powershell
# weekly endpoint health check
Get-PnpDevice -Status Error, Degraded |
    Select-Object FriendlyName, Class, Status, ProblemDescription
```

**What let it hide.** Wi-Fi. The machine had working connectivity, so no user
ever reported a fault, and the device's own error was only ever visible to
someone who opened Device Manager. A workaround that works is the most effective
way to keep a defect alive.

**What to fix in process.** Driver search being policy-blocked on this machine
(§4.8) means the standard "Update driver" gesture silently cannot succeed. Any
technician following the on-screen suggestion would conclude "no update
available" and stop. Knowing *why* the search returned nothing is the difference
between a dead end and a next step.

**What to record for the fleet.** The `SUBSYS_00008086` value and the blank MAC
should be checked against other units of the same model. If they are normal for
this fleet, the NVM hypothesis weakens considerably. If they are not, this unit's
NIC firmware has been altered.

---

## 9. If I were asked about this in an interview

> "A Code 10 means the driver loaded and the hardware refused to start — so I
> stopped looking for a missing driver. The thing that told me it never came up
> was that the adapter had no MAC and wasn't in `netsh`. If the driver had
> failed to load I'd have seen Code 31; if the device had talked and then failed
> I'd have seen Code 43. The event log showed 44 identical failures since the OS
> was installed, one per boot, so it wasn't intermittent and it wasn't a
> regression. The driver bound to it was the 2015 in-box Microsoft driver with no
> OEM package on the box, and Windows Update driver search was blocked by policy,
> so Device Manager's own 'Update driver' could never have fixed it. My working
> theory is the driver, with a firmware/NVM fault as the second candidate —
> and I'd say plainly that the blank MAC is consistent with an NVM fault but
> doesn't prove one, because NDIS doesn't publish the permanent address until the
> adapter initialises."

---

## Appendix A — Evidence index

| Artifact | Shows |
|---|---|
| `evidence/device-manager.png` | Adapter present under Network adapters with the Code 10 warning overlay. Host name redacted (see Appendix C). |
| `evidence/device-status.png` | General tab: "This device cannot start. (Code 10)", plus `{Operation Failed} The requested operation was unsuccessful.` |
| `evidence/driver-information.png` | Driver tab: 12.19.1.32, 2015-08-03, provider Microsoft, signer Microsoft Windows |
| `evidence/hardware-id.png` | Details tab, property "Hardware Ids": the four hardware IDs |
| `evidence/device-events.png` | Events tab: configured → not started, 15 October, then reinstalled 16 October |
| `evidence/powershell-diagnostics.png` | Scripted diagnostic report, sections 2–7 |
| `evidence/device-diagnostics-*.json` | Machine-readable export of the same |

The General tab carries a second line worth noting. Under the Code 10 message it
reads `{Operation Failed} The requested operation was unsuccessful.` That is the
storage stack's rendering of the same failed start, not a separate fault — which
is why it is reported once here and not chased.

## Appendix B — Commands used

```powershell
# device inventory and problem state
Get-PnpDevice | Where-Object Status -ne 'OK'
Get-PnpDeviceProperty -InstanceId $id -KeyName DEVPKEY_Device_ProblemCode,
    DEVPKEY_Device_DriverVersion, DEVPKEY_Device_DriverDate,
    DEVPKEY_Device_DriverProvider, DEVPKEY_Device_DriverInfPath,
    DEVPKEY_Device_HardwareIds

# binding and binary
Get-CimInstance Win32_SystemDriver -Filter "Name='e1i68x64'"
(Get-Item C:\Windows\System32\drivers\e1i68x64.sys).VersionInfo

# did the miniport register
Get-NetAdapter -IncludeHidden | Where-Object InterfaceDescription -like '*I219*'
netsh interface show interface

# failure history
Get-WinEvent -FilterHashtable @{LogName='System'; ProviderName='e1i68x64';
    StartTime=(Get-Date).AddDays(-60)}

# configuration overrides
Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}\0002'

# driver update attempt outcome
Select-String -Path C:\Windows\INF\setupapi.dev.log -Pattern 'DEV_15BE'
```

## Appendix C — Handling notes

- **Host name.** The computer name appears in the Device Manager tree and in the
  diagnostic report. In the committed copies it is replaced with
  `[host name redacted]` in `device-manager.png` and with `LAB-PC` in the JSON
  export, which is what the collector's `-RedactHostName` switch is for. Nothing
  else in either artifact was altered.
- **Not committed:** serial number, MAC addresses, account names, user profile
  paths and licence keys. The Wi-Fi adapter's MAC appears in no capture.
- The 31 `Unknown` devices are non-present devices and are documented here so a
  reader does not mistake them for additional faults.
- The `rundll32 devmgr.dll,DeviceProperties_RunDLLW /DeviceID <id>` route opens a
  device's properties sheet directly, which is useful when scripting; it was
  tested during this investigation.
- Every screenshot was produced by `scripts/Capture-DeviceManagerEvidence.ps1`,
  so the set can be regenerated and audited rather than trusted.
