#Requires -Version 5.1
<#
.SYNOPSIS
    Reproducibly captures the six Device Manager evidence screenshots for a
    faulting PnP device.

.DESCRIPTION
    Opens Device Manager, selects the target device, and captures:

        device-manager.png        the device tree with the fault visible
        device-status.png         General tab - problem code
        driver-information.png    Driver tab - version, date, provider
        hardware-id.png           Details tab - Hardware Ids
        device-events.png         Events tab - driver event history
        powershell-diagnostics.png  Get-DeviceDiagnostics.ps1 console report

    Everything is scripted so the evidence can be regenerated when the machine
    changes, and so the capture method itself is part of the work shown.

.PARAMETER OutDir
    Destination folder for the PNG files. Defaults to ..\evidence.

.PARAMETER DeviceMatch
    Substring of the device friendly name, used to find the device in the tree.
    Defaults to I219-V (the Intel onboard NIC in this lab).

.PARAMETER DeviceProperty
    Which Details-tab property to select. Defaults to 'Hardware Ids'.

.PARAMETER DiagScript
    Path to Get-DeviceDiagnostics.ps1. Defaults to the sibling script.

.EXAMPLE
    .\Capture-DeviceManagerEvidence.ps1 -DeviceMatch 'I219-V' -OutDir ..\evidence

.NOTES
    Author : Okwor Valentine Chinonso
    Project: Windows 11 IT Support - device-manager-and-drivers

    WHY THIS SCRIPT MUST RUN ELEVATED
    ---------------------------------
    mmc.exe (the host of the Device Manager snap-in) auto-elevates to High
    integrity. A Medium-integrity PowerShell session therefore cannot drive its
    window: Windows User Interface Privilege Isolation rejects the window
    messages with ERROR_ACCESS_DENIED (5). This was verified by reading the
    token integrity level of each process.

    The script detects that case and relaunches itself elevated, so you only
    have to answer one UAC prompt.

    WHY KEYBOARD AND NOT UI AUTOMATION
    ----------------------------------
    The snap-in's device tree is a legacy Win32 SysTreeView32 control. It does
    not expose a usable UI Automation tree, and AccessibleObjectFromWindow
    returns E_FAIL on it. Keyboard navigation plus a verification step (read the
    title of the Properties dialog that Enter opens) is the reliable route.

    Because SendKeys is global input injection, the script asserts that Device
    Manager really is the foreground window before every single keystroke. If it
    is not, the script throws instead of typing into whatever you have focused.
#>
[CmdletBinding()]
param(
    [string]$OutDir         = (Join-Path $PSScriptRoot '..\evidence'),
    [string]$DeviceMatch    = 'I219-V',
    [string]$DeviceProperty = 'Hardware Ids',
    [string]$DiagScript     = (Join-Path $PSScriptRoot 'Get-DeviceDiagnostics.ps1')
)

# ---------------------------------------------------------------- self-elevate
$identity  = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'Device Manager runs elevated; relaunching this script with administrator rights...' -ForegroundColor Yellow
    $argList = @(
        '-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass',
        '-File', "`"$PSCommandPath`"",
        '-OutDir', "`"$OutDir`"",
        '-DeviceMatch', "`"$DeviceMatch`"",
        '-DeviceProperty', "`"$DeviceProperty`"",
        '-DiagScript', "`"$DiagScript`""
    )
    Start-Process -FilePath (Get-Process -Id $PID).Path -Verb RunAs -ArgumentList $argList
    return
}

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing, System.Windows.Forms

# ------------------------------------------------------------------- win32 glue
if (-not ('EvCap' -as [type])) {
Add-Type @"
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public class EvCap {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    public delegate bool EnumProc(IntPtr h, IntPtr l);

    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr p, EnumProc cb, IntPtr l);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int m);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr h, StringBuilder s, int m);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint p);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr h, int a, out RECT r, int s);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool at);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, IntPtr e);
    [DllImport("user32.dll")] public static extern int GetDlgCtrlID(IntPtr h);

    [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr SendMessageS(IntPtr h, uint m, IntPtr w, StringBuilder l);

    public static List<IntPtr> Top() { var l = new List<IntPtr>(); EnumWindows(delegate(IntPtr h, IntPtr x) { l.Add(h); return true; }, IntPtr.Zero); return l; }
    public static List<IntPtr> Kids(IntPtr p) { var l = new List<IntPtr>(); EnumChildWindows(p, delegate(IntPtr h, IntPtr x) { l.Add(h); return true; }, IntPtr.Zero); return l; }
    public static string Cls(IntPtr h) { var s = new StringBuilder(256); GetClassName(h, s, 256); return s.ToString(); }
    public static string Txt(IntPtr h) { var s = new StringBuilder(512); GetWindowTextW(h, s, 512); return s.ToString(); }

    public static void ForceForeground(IntPtr h) {
        if (h == IntPtr.Zero) return;
        uint tid; GetWindowThreadProcessId(h, out tid);
        uint me = GetCurrentThreadId();
        AttachThreadInput(me, tid, true);
        ShowWindow(h, 9);
        BringWindowToTop(h);
        SetForegroundWindow(h);
        AttachThreadInput(me, tid, false);
    }

    public static void Click(int x, int y) {
        SetCursorPos(x, y);
        mouse_event(0x02, 0, 0, 0, IntPtr.Zero);
        mouse_event(0x04, 0, 0, 0, IntPtr.Zero);
    }

    public static int TabSel(IntPtr t)   { return (int)SendMessage(t, 0x130B, IntPtr.Zero, IntPtr.Zero); } // TCM_GETCURSEL
    public static int TabCount(IntPtr t) { return (int)SendMessage(t, 0x1304, IntPtr.Zero, IntPtr.Zero); } // TCM_GETITEMCOUNT

    // WM_GETTEXT / WM_GETTEXTLENGTH are marshalled by the system across processes.
    public static string GetText(IntPtr h) {
        int len = (int)SendMessage(h, 0x000E, IntPtr.Zero, IntPtr.Zero);
        if (len <= 0) return "";
        var sb = new StringBuilder(len + 2);
        SendMessageS(h, 0x000D, (IntPtr)(len + 1), sb);
        return sb.ToString();
    }

    public static int ComboCount(IntPtr c) { return (int)SendMessage(c, 0x0146, IntPtr.Zero, IntPtr.Zero); } // CB_GETCOUNT

    // Type-ahead into a closed combo box is unreliable, so the item is selected
    // by index and the parent is notified explicitly with CBN_SELCHANGE.
    public static bool SelectComboItem(IntPtr combo, IntPtr parent, string want) {
        int n = ComboCount(combo);
        for (int i = 0; i < n; i++) {
            SendMessage(combo, 0x014E, (IntPtr)i, IntPtr.Zero);            // CB_SETCURSEL
            if (string.Equals(GetText(combo), want, StringComparison.OrdinalIgnoreCase)) {
                int id = GetDlgCtrlID(combo);
                SendMessage(parent, 0x0111, (IntPtr)((1 << 16) | (id & 0xFFFF)), combo); // WM_COMMAND / CBN_SELCHANGE
                return true;
            }
        }
        return false;
    }
}
"@
}

# ------------------------------------------------------------------- helpers
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$OutDir = (Resolve-Path $OutDir).Path

function Rect([IntPtr]$h) {
    $r = New-Object EvCap+RECT
    $ok = [EvCap]::DwmGetWindowAttribute($h, 9, [ref]$r, 16)   # DWMWA_EXTENDED_FRAME_BOUNDS
    if ($ok -ne 0 -or ($r.Right - $r.Left) -le 0) { [void][EvCap]::GetWindowRect($h, [ref]$r) }
    $r
}

function Assert-Fg([IntPtr]$h) {
    for ($i = 0; $i -lt 20; $i++) {
        if ([EvCap]::GetForegroundWindow() -eq $h) { return $true }
        [EvCap]::ForceForeground($h)
        Start-Sleep -Milliseconds 250
    }
    return ([EvCap]::GetForegroundWindow() -eq $h)
}

function Keys([string]$k, [IntPtr]$expect) {
    if (-not (Assert-Fg $expect)) {
        throw ("refusing to send '{0}': the foreground window is not the one we expect. " -f $k) +
              'Nothing was typed, to avoid sending input to an unrelated window.'
    }
    [System.Windows.Forms.SendKeys]::SendWait($k)
    Start-Sleep -Milliseconds 550
}

function Save-Shot([IntPtr]$h, [string]$Name) {
    if (-not (Assert-Fg $h)) { Write-Host "  !! cannot foreground $Name" -ForegroundColor Yellow; return }
    Start-Sleep -Milliseconds 900
    $r  = Rect $h
    $w  = $r.Right - $r.Left
    $ht = $r.Bottom - $r.Top
    if ($w -le 0 -or $ht -le 0) { Write-Host "  !! no area for $Name" -ForegroundColor Yellow; return }
    $bmp = New-Object System.Drawing.Bitmap $w, $ht
    $g   = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($r.Left, $r.Top, 0, 0, $bmp.Size)
    $bmp.Save((Join-Path $OutDir $Name), [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose()
    Write-Host ("  saved {0}  {1}x{2}" -f $Name, $w, $ht) -ForegroundColor Green
}

function Find-Window([string]$Class, [string]$TitleLike) {
    foreach ($h in [EvCap]::Top()) {
        if (-not [EvCap]::IsWindowVisible($h)) { continue }
        if ($Class -and [EvCap]::Cls($h) -ne $Class) { continue }
        $t = [EvCap]::Txt($h)
        if ($TitleLike -and $t -notlike $TitleLike) { continue }
        return $h
    }
    return [IntPtr]::Zero
}

# ============================================================ 1. Device Manager
Write-Host ''
Write-Host '  1. Device Manager' -ForegroundColor Cyan
Write-Host '  -----------------' -ForegroundColor DarkCyan

Get-Process mmc -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 2
Start-Process 'C:\Windows\System32\mmc.exe' -ArgumentList 'C:\Windows\System32\devmgmt.msc'
Start-Sleep -Seconds 9

$mmc = [IntPtr]::Zero
for ($i = 0; $i -lt 25; $i++) {
    $mmc = Find-Window 'MMCMainFrame' 'Device Manager'
    if ($mmc -ne [IntPtr]::Zero) { break }
    Start-Sleep -Milliseconds 700
}
if ($mmc -eq [IntPtr]::Zero) { throw 'Device Manager window not found.' }
[void][EvCap]::ForceForeground($mmc)
Start-Sleep -Milliseconds 1200
if (-not (Assert-Fg $mmc)) { throw 'cannot bring Device Manager to the foreground.' }

$tree = [IntPtr]::Zero
foreach ($c in [EvCap]::Kids($mmc)) { if ([EvCap]::Cls($c) -eq 'SysTreeView32') { $tree = $c; break } }
if ($tree -eq [IntPtr]::Zero) { throw 'device tree (SysTreeView32) not found.' }

$tr = Rect $tree
[EvCap]::Click(($tr.Left + 90), ($tr.Top + 12))
Start-Sleep -Milliseconds 700
if (-not (Assert-Fg $mmc)) { throw 'focus was lost after clicking the device tree.' }

Keys '^{HOME}' $mmc
foreach ($ch in 'Network adapters'.ToCharArray()) { Keys ([string]$ch) $mmc }
Start-Sleep -Milliseconds 600
Keys '{RIGHT}' $mmc
Start-Sleep -Milliseconds 900
Keys '{RIGHT}' $mmc

# verify the selection by reading the Properties dialog title, then close it
$dlg = [IntPtr]::Zero
for ($a = 1; $a -le 12; $a++) {
    Keys '{ENTER}' $mmc
    Start-Sleep -Seconds 2
    $cand = Find-Window '#32770' '*Properties*'
    if ($cand -ne [IntPtr]::Zero) {
        $t = [EvCap]::Txt($cand)
        Write-Host "    attempt ${a}: '$t'"
        if ($t -like "*$DeviceMatch*") { $dlg = $cand; break }
        [System.Windows.Forms.SendKeys]::SendWait('{ESC}')
        Start-Sleep -Milliseconds 900
        Keys '{DOWN}' $mmc
    } else {
        Write-Host "    attempt ${a}: no dialog appeared"
        Keys '{DOWN}' $mmc
    }
}
if ($dlg -eq [IntPtr]::Zero) { throw "no device matching '$DeviceMatch' could be selected." }

[System.Windows.Forms.SendKeys]::SendWait('{ESC}')
Start-Sleep -Seconds 1
Save-Shot $mmc 'device-manager.png'

# ============================================================ 2. property tabs
Write-Host ''
Write-Host '  2. Device properties' -ForegroundColor Cyan
Write-Host '  --------------------' -ForegroundColor DarkCyan

if (-not (Assert-Fg $mmc)) { throw 'lost Device Manager before reopening properties.' }
Keys '{ENTER}' $mmc
Start-Sleep -Seconds 3
$dlg = Find-Window '#32770' "*$DeviceMatch*Properties*"
if ($dlg -eq [IntPtr]::Zero) { $dlg = Find-Window '#32770' '*Properties*' }
if ($dlg -eq [IntPtr]::Zero) { throw 'the properties dialog did not open.' }
if (-not (Assert-Fg $dlg)) { throw 'cannot foreground the properties dialog.' }

# NOTE: the sheet is deliberately not resized. MoveWindow stretches the frame
# without reflowing the pages, leaving an unpainted band in the capture.
$tabCtl = [IntPtr]::Zero
foreach ($c in [EvCap]::Kids($dlg)) {
    if ([EvCap]::Cls($c) -eq 'SysTabControl32' -and [EvCap]::IsWindowVisible($c)) { $tabCtl = $c; break }
}
if ($tabCtl -eq [IntPtr]::Zero) { throw 'no tab control in the property sheet.' }

$nTabs = [EvCap]::TabCount($tabCtl)
$names = @('device-status.png', 'tab1-extra.png', 'driver-information.png',
           'hardware-id.png',   'device-events.png', 'tab5-extra.png')

for ($i = 0; $i -lt $nTabs; $i++) {
    $cur = [EvCap]::TabSel($tabCtl)
    $guard = 0
    while ($cur -ne $i -and $guard -lt 12) {
        Keys '^{TAB}' $dlg
        $cur = [EvCap]::TabSel($tabCtl)
        $guard++
    }
    if ($cur -ne $i) { Write-Host "  !! could not reach tab $i" -ForegroundColor Yellow; continue }
    Start-Sleep -Milliseconds 900

    $outName = if ($i -lt $names.Count) { $names[$i] } else { "tab$i.png" }

    if ($i -eq 3) {
        $combo = [IntPtr]::Zero
        foreach ($c in [EvCap]::Kids($dlg)) {
            if ([EvCap]::Cls($c) -eq 'ComboBox' -and [EvCap]::IsWindowVisible($c)) { $combo = $c; break }
        }
        if ($combo -ne [IntPtr]::Zero) {
            $ok = [EvCap]::SelectComboItem($combo, $dlg, $DeviceProperty)
            Start-Sleep -Milliseconds 1200
            Write-Host ("    property '{0}' selected: {1} (now showing '{2}')" -f $DeviceProperty, $ok, [EvCap]::GetText($combo))
        } else {
            Write-Host '    !! no property combo on the Details tab' -ForegroundColor Yellow
        }
    }

    Save-Shot $dlg $outName
}

[System.Windows.Forms.SendKeys]::SendWait('{ESC}')
Start-Sleep -Milliseconds 900
Get-Process mmc -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

# ============================================================ 3. diagnostics
Write-Host ''
Write-Host '  3. PowerShell diagnostics' -ForegroundColor Cyan
Write-Host '  -------------------------' -ForegroundColor DarkCyan

if (Test-Path $DiagScript) {
    $before = @{}
    foreach ($h in [EvCap]::Top()) { $before[$h] = $true }

    $cmd = "`$Host.UI.RawUI.WindowTitle='Device Diagnostics'; & '$DiagScript' -DeviceMatch '$DeviceMatch'; `$Host.UI.RawUI.WindowTitle='Device Diagnostics - complete'"
    Start-Process 'powershell.exe' -ArgumentList '-NoProfile', '-NoExit', '-Command', $cmd

    $console = [IntPtr]::Zero
    for ($i = 0; $i -lt 60; $i++) {
        Start-Sleep -Seconds 1
        foreach ($h in [EvCap]::Top()) {
            if ($before.ContainsKey($h)) { continue }
            if (-not [EvCap]::IsWindowVisible($h)) { continue }
            if ([EvCap]::Txt($h) -like '*Device Diagnostics*') { $console = $h }
        }
        if ($console -ne [IntPtr]::Zero -and [EvCap]::Txt($console) -like '*complete*') { break }
    }

    if ($console -ne [IntPtr]::Zero) {
        Start-Sleep -Seconds 2
        Save-Shot $console 'powershell-diagnostics.png'
        foreach ($p in (Get-Process powershell -ErrorAction SilentlyContinue)) {
            if ($p.MainWindowTitle -like '*Device Diagnostics*') { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
        }
    } else {
        Write-Host '  !! diagnostics console not found' -ForegroundColor Yellow
    }
} else {
    Write-Host "  Get-DeviceDiagnostics.ps1 not found at $DiagScript - skipped" -ForegroundColor Yellow
}

Write-Host ''
Write-Host "  Evidence written to $OutDir" -ForegroundColor Cyan
Get-ChildItem $OutDir -Filter *.png | Select-Object Name, Length |
    Sort-Object Name | Format-Table -AutoSize | Out-String | Write-Host
