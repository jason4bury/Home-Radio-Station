<#
.SYNOPSIS
    Home Radio Station - Turn your music into your own radio station for phones and the TV around the house.

.DESCRIPTION
    Plays your own music (folders and playlists) as one live radio stream on the home network. Every
    phone, computer and TV that tunes in hears the same song at the same point, like a real station.
    Phones open a simple page (big Play button, what's on, what's next); the stream itself is
    http://<this PC>:8170/stream.mp3, which also plays on a Chromecast (or a TV with Chromecast built in).

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "Home Radio Station v<version>\" release folders, their zips and
                                        "Home Radio Station.lnk", made by Build.cmd (no exe)
    Settings and stations: %APPDATA%\Home Radio Station

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 or PowerShell 7, on an STA thread (WPF needs it).
#>

#Requires -Version 5.1

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "Home Radio Station v<version>".
$script:AppName     = 'Home Radio Station'
$script:AppVersion  = '1.04'
$script:Description = 'PowerShell/WPF tool for broadcasting your own music as one live radio stream to the phones, computers and TVs on your home network'
$script:Copyright   = 'Copyright (c) 2026 Jason Rhodes'
$script:RepoUrl     = 'https://github.com/jason4bury/Home-Radio-Station'
$script:IsPrivate   = $false   # private tools keep their data in <project>\Data, inside the vault
$script:AppId       = 'jason4bury.Home-Radio-Station'   # taskbar ID; the shortcut made by New-HomeRadioStationShortcut.ps1 uses the same one
$script:DefaultPort = 8170

# The app's one colour, fixed at build time (no colour setting in the app). Change it here only:
# the app, the phone page and (with tools\Make-Icon.ps1 -Colour) the icon all follow it.
# Midnight is very dark, so the dark look uses a lighter midnight blue for buttons and ticks.
$script:AccentColour = '#1F2A44'   # Midnight (chosen at build time; no colour setting in the app)
$script:FillColour   = '#1F2A44'   # behind white text in the light look: 14:1
$script:DarkFill     = '#3A4C7A'   # behind white text in the dark look: 8:1
$script:DarkAccent   = '#9DB0E3'   # links, headings and the progress bar in the dark look
$script:OnAirColour  = '#C62828'   # the ON AIR light (white text on it: 5.6:1)

# ---------------------------------------------------------------------------
#  Where is everything? No exe: this script runs from Source\src\ (while
#  developing) or from a release folder, Builds\Home Radio Station v<version>\ (or
#  wherever the release zip was unpacked), with assets\ beside it.
# ---------------------------------------------------------------------------
# WPF needs an STA thread. Started any other way, restart in Windows PowerShell with -STA.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $ps -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
    return
}

# One taskbar button with the tool's own icon (not PowerShell's), and pinning it pins the tool.
try {
    Add-Type -Namespace 'HomeTool' -Name 'Shell' -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);'
    [void][HomeTool.Shell]::SetCurrentProcessExplicitAppUserModelID($script:AppId)
} catch { Write-Verbose "No taskbar ID: $($_.Exception.Message)" }

$script:ProgramDir = Split-Path -Parent $PSCommandPath
$script:AssetsDir  = @((Join-Path $script:ProgramDir 'assets'), (Join-Path (Split-Path -Parent $script:ProgramDir) 'assets')) |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $script:AssetsDir) { $script:AssetsDir = Join-Path $script:ProgramDir 'assets' }

function Get-DataDir {
    <# Public tools: %APPDATA%\<App Name>. Never inside Source\ (keeps personal data out of git) or a
       release folder (each version has its own). HRS_DATA_DIR overrides it (for tests). #>
    if ($env:HRS_DATA_DIR) { return $env:HRS_DATA_DIR }
    if (-not $script:IsPrivate) { return (Join-Path $env:APPDATA $script:AppName) }
    $up = Split-Path -Parent $script:ProgramDir
    if (@('Source', 'Builds') -contains (Split-Path -Leaf $up)) { return (Join-Path (Split-Path -Parent $up) 'Data') }
    return (Join-Path $script:ProgramDir 'Data')
}
$script:DataDir      = Get-DataDir
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:StationsPath = Join-Path $script:DataDir 'stations.json'
$script:LogPath      = Join-Path $script:DataDir "$($script:AppName).log"
if (-not (Test-Path -LiteralPath $script:DataDir)) { New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null }

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml

# Folder picker: when this tool needs the user to choose a folder, use
#   $dlg = New-Object HomeTools.FolderDialog; $dlg.Description = '...'; if ($dlg.ShowDialog() -eq 'OK') { $dlg.SelectedPath }
# (Windows' own Explorer-style box), never System.Windows.Forms.FolderBrowserDialog.
# ---------------------------------------------------------------------------
#  Home Tools folder picker (shared helper, v1.00)
#
#  Windows' own Explorer-style "Select Folder" box (IFileOpenDialog with
#  FOS_PICKFOLDERS) in place of the old "Browse For Folder" tree.
#
#  HomeTools.FolderDialog has the same members as
#  System.Windows.Forms.FolderBrowserDialog, so a tool swaps
#      New-Object System.Windows.Forms.FolderBrowserDialog
#  for
#      New-Object HomeTools.FolderDialog
#  and keeps the rest of its code (Description, SelectedPath, ShowDialog,
#  Dispose, the "-eq 'OK'" checks).
#
#  - Description becomes the box's title; SelectedPath is where it opens
#    (or the nearest folder above it that still exists).
#  - ShowDialog() / ShowDialog($owner): $owner can be a WinForms form, a WPF
#    window, a window handle or nothing (then the active window owns it).
#  - Returns [System.Windows.Forms.DialogResult] OK / Cancel when WinForms is
#    loaded, or the text 'OK' / 'Cancel' when it isn't (compares the same).
#  - No generic collections, so it compiles in Windows PowerShell 5.1 and
#    PowerShell 7 alike.
#
#  Canonical copy: E:\Created\_shared\Folder-Picker\Folder-Picker.ps1.
#  Tools are single-file builds, so each tool carries its own copy of this block.
# ---------------------------------------------------------------------------
if (-not ('HomeTools.FolderDialog' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
namespace HomeTools {
    [ComImport, Guid("DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7")] internal class FileOpenDialogCom { }
    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IShellItem {
        void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
        void GetParent(out IShellItem ppsi);
        void GetDisplayName(uint sigdnName, [MarshalAs(UnmanagedType.LPWStr)] out string ppszName);
        void GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
        void Compare(IShellItem psi, uint hint, out int piOrder);
    }
    [ComImport, Guid("42f85136-db7e-439c-85f1-e4075d135fc8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IFileOpenDialog {
        [PreserveSig] int Show(IntPtr parent);
        void SetFileTypes(uint cFileTypes, IntPtr rgFilterSpec);
        void SetFileTypeIndex(uint iFileType);
        void GetFileTypeIndex(out uint piFileType);
        void Advise(IntPtr pfde, out uint pdwCookie);
        void Unadvise(uint dwCookie);
        void SetOptions(uint fos);
        void GetOptions(out uint pfos);
        void SetDefaultFolder(IShellItem psi);
        void SetFolder(IShellItem psi);
        void GetFolder(out IShellItem ppsi);
        void GetCurrentSelection(out IShellItem ppsi);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string pszName);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string pszText);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
        void GetResult(out IShellItem ppsi);
    }
    public class FolderDialog : IDisposable {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
        private static extern void SHCreateItemFromParsingName(string pszPath, IntPtr pbc, ref Guid riid, out IShellItem ppv);
        [DllImport("user32.dll")] private static extern IntPtr GetActiveWindow();

        public string Description = "";
        public string SelectedPath = "";
        public string InitialDirectory = "";
        public string OkButtonLabel = "";
        public bool ShowNewFolderButton = true;      // kept for FolderBrowserDialog code; the new box always has New folder
        public bool UseDescriptionForTitle = true;
        public bool AutoUpgradeEnabled = true;      // kept for FolderBrowserDialog code; always the new box
        public object RootFolder;                    // kept for FolderBrowserDialog code; not used
        public object Tag;

        public object ShowDialog() { return ShowDialog(null); }

        public object ShowDialog(object owner) {
            IFileOpenDialog dlg = (IFileOpenDialog)new FileOpenDialogCom();
            try {
                uint options;
                dlg.GetOptions(out options);
                dlg.SetOptions(options | 0x20 | 0x40 | 0x800);   // pick folders, file system only, must exist
                if (!string.IsNullOrEmpty(Description)) { dlg.SetTitle(Description.Replace("\r", " ").Replace("\n", " ")); }
                if (!string.IsNullOrEmpty(OkButtonLabel)) { dlg.SetOkButtonLabel(OkButtonLabel); }
                string start = NearestFolder(string.IsNullOrEmpty(SelectedPath) ? InitialDirectory : SelectedPath);
                if (start != null) {
                    try { Guid g = typeof(IShellItem).GUID; IShellItem item; SHCreateItemFromParsingName(start, IntPtr.Zero, ref g, out item); dlg.SetFolder(item); }
                    catch (Exception) { }
                }
                if (dlg.Show(OwnerHandle(owner)) != 0) { return Result("Cancel"); }
                IShellItem result;
                dlg.GetResult(out result);
                string path;
                result.GetDisplayName(0x80058000, out path);   // SIGDN_FILESYSPATH
                SelectedPath = path;
                return Result("OK");
            } finally { Marshal.ReleaseComObject(dlg); }
        }

        public void Reset() { Description = ""; SelectedPath = ""; InitialDirectory = ""; OkButtonLabel = ""; }
        public void Dispose() { }

        private static string NearestFolder(string path) {
            try {
                string p = string.IsNullOrEmpty(path) ? null : path.Trim().Trim('"');
                while (!string.IsNullOrEmpty(p)) {
                    if (Directory.Exists(p)) { return p; }
                    p = Path.GetDirectoryName(p);
                }
            } catch (Exception) { }
            return null;
        }

        private static IntPtr OwnerHandle(object owner) {
            try {
                if (owner is IntPtr) { return (IntPtr)owner; }
                if (owner != null) {
                    PropertyInfo h = owner.GetType().GetProperty("Handle");
                    if (h != null && h.PropertyType == typeof(IntPtr)) { return (IntPtr)h.GetValue(owner, null); }
                    Type helper = FindType("System.Windows.Interop.WindowInteropHelper");   // WPF window
                    if (helper != null) {
                        object w = Activator.CreateInstance(helper, new object[] { owner });
                        return (IntPtr)helper.GetProperty("Handle").GetValue(w, null);
                    }
                }
            } catch (Exception) { }
            return GetActiveWindow();
        }

        private static object Result(string name) {
            Type t = FindType("System.Windows.Forms.DialogResult");
            if (t != null) { return Enum.Parse(t, name); }
            return name;
        }

        private static Type FindType(string fullName) {
            foreach (Assembly a in AppDomain.CurrentDomain.GetAssemblies()) {
                Type t = a.GetType(fullName, false);
                if (t != null) { return t; }
            }
            return null;
        }
    }
}
'@
}

#region ENGINE
# ---------------------------------------------------------------------------
#  The station itself, in C# so it runs off the window's thread and never
#  freezes it: the music library, Up next, the playout clock, the web server
#  for phones (/, /stream.mp3, /now, /art) and casting to a Chromecast.
# ---------------------------------------------------------------------------
if (-not ('HomeRadio.RadioEngine' -as [type])) {
    # Windows PowerShell 5.1 needs System.Core named for Linq. PowerShell 7 already has it, and naming an
    # assembly there drops its other default ones (System.Collections.Concurrent and so on).
    $refs = @{}; if ($PSVersionTable.PSEdition -ne 'Core') { $refs.ReferencedAssemblies = 'System.Core' }
    Add-Type @refs -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

namespace HomeRadio
{
    public class StationRow
    {
        public string Name { get; set; }
        public string Info { get; set; }
        public int Index { get; set; }
        public string PlayingVisibility { get; set; }
    }

    public class SourceRow
    {
        public string Path { get; set; }
        public string Glyph { get; set; }
    }

    /// <summary>A song in Up next, in the search results or on air.</summary>
    public class Entry
    {
        public long Id { get; set; }
        public string Path { get; set; }
        public string Title { get; set; }
        public string Artist { get; set; }
        public string Album { get; set; }
        public bool Requested { get; set; }
        public string Line { get { return string.IsNullOrEmpty(Artist) ? (Title ?? "") : Artist; } }
        public string RequestedVisibility { get { return Requested ? "Visible" : "Collapsed"; } }
        public override string ToString() { return string.IsNullOrEmpty(Artist) ? Title : Artist + " - " + Title; }
    }

    public class TrackInfo
    {
        public string Title = "", Artist = "", Album = "";
        public double Duration;
        public byte[] Art;
        public string ArtType = "image/jpeg";
    }

    /// <summary>MPEG audio (Layer III) frame headers.</summary>
    public static class Mp3
    {
        static readonly int[] Br1 = { 0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320 };
        static readonly int[] Br2 = { 0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160 };
        static readonly int[] Sr1 = { 44100, 48000, 32000 };

        public static bool Header(byte[] b, int i, int limit, out int len, out int sr, out int spf, out int kbps, out bool mono, out int ver)
        {
            len = sr = spf = kbps = ver = 0; mono = false;
            if (i < 0 || i + 4 > limit) return false;
            if (b[i] != 0xFF || (b[i + 1] & 0xE0) != 0xE0) return false;
            int v = (b[i + 1] >> 3) & 3, layer = (b[i + 1] >> 1) & 3;
            if (v == 1 || layer != 1) return false;
            int bri = (b[i + 2] >> 4) & 15, sri = (b[i + 2] >> 2) & 3, pad = (b[i + 2] >> 1) & 1;
            if (bri == 0 || bri == 15 || sri == 3) return false;
            ver = v;
            kbps = v == 3 ? Br1[bri] : Br2[bri];
            sr = Sr1[sri] / (v == 3 ? 1 : (v == 2 ? 2 : 4));
            spf = v == 3 ? 1152 : 576;
            len = (v == 3 ? 144 : 72) * kbps * 1000 / sr + pad;
            mono = ((b[i + 3] >> 6) & 3) == 3;
            return len > 4;
        }

        /// <summary>The Xing/Info/VBRI frame some encoders put first: it holds no sound.</summary>
        public static bool IsInfoFrame(byte[] f)
        {
            int n = Math.Min(f.Length - 4, 60);
            for (int i = 4; i < n; i++)
            {
                if ((f[i] == 'X' && f[i + 1] == 'i' && f[i + 2] == 'n' && f[i + 3] == 'g') ||
                    (f[i] == 'I' && f[i + 1] == 'n' && f[i + 2] == 'f' && f[i + 3] == 'o') ||
                    (f[i] == 'V' && f[i + 1] == 'B' && f[i + 2] == 'R' && f[i + 3] == 'I')) return true;
            }
            return false;
        }
    }

    /// <summary>Reads MP3 frames one at a time from a file or from ffmpeg, leaving out ID3 and APE tags.</summary>
    public class FrameReader
    {
        readonly Stream s;
        readonly byte[] buf = new byte[1 << 17];
        int start, end;
        bool eof;
        public FrameReader(Stream stream) { s = stream; }

        bool Fill(int need)
        {
            if (end - start >= need) return true;
            if (start > 0) { Buffer.BlockCopy(buf, start, buf, 0, end - start); end -= start; start = 0; }
            while (!eof && end < need && end < buf.Length)
            {
                int r = s.Read(buf, end, buf.Length - end);
                if (r <= 0) { eof = true; break; }
                end += r;
            }
            return end - start >= need;
        }

        void Skip(long n)
        {
            int have = end - start;
            if (n <= have) { start += (int)n; return; }
            n -= have; start = end = 0;
            byte[] junk = new byte[8192];
            while (n > 0)
            {
                int r = s.Read(junk, 0, (int)Math.Min(junk.Length, n));
                if (r <= 0) { eof = true; return; }
                n -= r;
            }
        }

        public byte[] Next(out int sr, out int spf)
        {
            sr = spf = 0;
            while (true)
            {
                if (!Fill(4)) return null;
                if (buf[start] == 'I' && buf[start + 1] == 'D' && buf[start + 2] == '3')
                {
                    if (!Fill(10)) return null;
                    byte[] h = new byte[10];
                    Buffer.BlockCopy(buf, start, h, 0, 10);
                    Skip(Tags.Id3Size(h));
                    continue;
                }
                if (buf[start] == 'T' && buf[start + 1] == 'A' && buf[start + 2] == 'G') { Skip(128); continue; }
                if (buf[start] == 'A' && buf[start + 1] == 'P' && buf[start + 2] == 'E' && Fill(32) &&
                    Encoding.ASCII.GetString(buf, start, 8) == "APETAGEX")
                {
                    int size = buf[start + 12] | buf[start + 13] << 8 | buf[start + 14] << 16 | buf[start + 15] << 24;
                    bool isHeader = (buf[start + 23] & 0x20) != 0;
                    Skip(isHeader ? 32 + (long)size : 32);
                    continue;
                }
                int len, kbps, ver; bool mono;
                if (!Mp3.Header(buf, start, end, out len, out sr, out spf, out kbps, out mono, out ver)) { start++; continue; }
                if (Fill(len + 4))
                {
                    int l2, sr2, spf2, k2, v2; bool m2;
                    int nx = start + len;
                    bool tagNext = buf[nx] == 'I' || buf[nx] == 'T' || buf[nx] == 'A';
                    if (!tagNext && (!Mp3.Header(buf, nx, end, out l2, out sr2, out spf2, out k2, out m2, out v2) || sr2 != sr)) { start++; continue; }
                }
                else if (end - start < len) return null;
                byte[] f = new byte[len];
                Buffer.BlockCopy(buf, start, f, 0, len);
                start += len;
                return f;
            }
        }
    }

    /// <summary>Song details: ID3 tags, the picture, how long it is, or a guess from the file name.</summary>
    public static class Tags
    {
        static readonly string[] ArtNames = { "cover.jpg", "folder.jpg", "front.jpg", "cover.png", "folder.png", "front.png", "albumart.jpg", "cover.jpeg", "folder.jpeg" };

        public static int Id3Size(byte[] h)
        {
            int size = (h[6] & 0x7F) << 21 | (h[7] & 0x7F) << 14 | (h[8] & 0x7F) << 7 | (h[9] & 0x7F);
            return 10 + size + ((h[5] & 0x10) != 0 ? 10 : 0);
        }

        static int ReadFull(Stream s, byte[] b, int n)
        {
            int got = 0;
            while (got < n) { int r = s.Read(b, got, n - got); if (r <= 0) break; got += r; }
            return got;
        }
        static uint BE(byte[] b, int i) { return (uint)(b[i] << 24 | b[i + 1] << 16 | b[i + 2] << 8 | b[i + 3]); }
        static int Syncsafe(byte[] b, int i) { return (b[i] & 0x7F) << 21 | (b[i + 1] & 0x7F) << 14 | (b[i + 2] & 0x7F) << 7 | (b[i + 3] & 0x7F); }
        static bool Is(byte[] b, int i, string t) { for (int k = 0; k < t.Length; k++) if (i + k >= b.Length || b[i + k] != t[k]) return false; return true; }

        static byte[] Unsync(byte[] d, int s, int n)
        {
            List<byte> o = new List<byte>(n);
            for (int i = s; i < s + n; i++) { o.Add(d[i]); if (d[i] == 0xFF && i + 1 < s + n && d[i + 1] == 0) i++; }
            return o.ToArray();
        }

        static string Text(byte[] d, int s, int l)
        {
            if (l < 1) return "";
            int enc = d[s]; s++; l--;
            string r;
            try
            {
                if (enc == 1 || enc == 2)
                {
                    Encoding e = enc == 2 ? Encoding.BigEndianUnicode : Encoding.Unicode;
                    if (l >= 2 && d[s] == 0xFE && d[s + 1] == 0xFF) { e = Encoding.BigEndianUnicode; s += 2; l -= 2; }
                    else if (l >= 2 && d[s] == 0xFF && d[s + 1] == 0xFE) { e = Encoding.Unicode; s += 2; l -= 2; }
                    r = e.GetString(d, s, l & ~1);
                }
                else if (enc == 3) r = Encoding.UTF8.GetString(d, s, l);
                else r = Encoding.GetEncoding(28591).GetString(d, s, l);
            }
            catch { return ""; }
            r = r.Replace("\uFEFF", "").Replace("\uFFFE", "");
            string[] parts = r.Split(new[] { '\0' }, StringSplitOptions.RemoveEmptyEntries);
            return string.Join(" / ", parts.Select(p => p.Trim()).Where(p => p.Length > 0).ToArray());
        }

        static int SkipText(byte[] d, int s, int end, int enc)
        {
            if (enc == 1 || enc == 2) { while (s + 1 < end && !(d[s] == 0 && d[s + 1] == 0)) s += 2; return Math.Min(end, s + 2); }
            while (s < end && d[s] != 0) s++;
            return Math.Min(end, s + 1);
        }

        static void ParseId3(byte[] h, byte[] tag, int got, TrackInfo t, bool wantArt)
        {
            int ver = h[3];
            byte[] d = tag; int n = got;
            if ((h[5] & 0x80) != 0 && ver < 4) { d = Unsync(tag, 0, got); n = d.Length; }
            int p = 0;
            if ((h[5] & 0x40) != 0 && ver >= 3 && n >= 4) p = ver == 4 ? Syncsafe(d, 0) : (int)BE(d, 0) + 4;
            int bestType = -1;
            string band = "";
            while (p + (ver == 2 ? 6 : 10) <= n)
            {
                string id; int size; int flags = 0;
                if (ver == 2) { id = Encoding.ASCII.GetString(d, p, 3); size = d[p + 3] << 16 | d[p + 4] << 8 | d[p + 5]; p += 6; }
                else { id = Encoding.ASCII.GetString(d, p, 4); size = ver == 4 ? Syncsafe(d, p + 4) : (int)BE(d, p + 4); flags = d[p + 9]; p += 10; }
                if (id[0] == '\0' || size <= 0 || p + size > n) break;
                byte[] fd = d; int fs = p, fl = size;
                p += size;
                if (ver == 4)
                {
                    if ((flags & 0x0C) != 0) continue;
                    int off = ((flags & 0x40) != 0 ? 1 : 0) + ((flags & 0x01) != 0 ? 4 : 0);
                    if (off >= fl) continue;
                    if ((flags & 0x02) != 0) { fd = Unsync(d, fs + off, fl - off); fs = 0; fl = fd.Length; }
                    else { fs += off; fl -= off; }
                }
                else if (ver == 3 && (flags & 0xC0) != 0) continue;
                switch (id)
                {
                    case "TIT2": case "TT2": t.Title = Text(fd, fs, fl); break;
                    case "TPE1": case "TP1": t.Artist = Text(fd, fs, fl); break;
                    case "TALB": case "TAL": t.Album = Text(fd, fs, fl); break;
                    case "TPE2": case "TP2": band = Text(fd, fs, fl); break;
                    case "APIC": case "PIC":
                        if (!wantArt || fl < 6) break;
                        {
                            int end = fs + fl, q = fs;
                            int enc = fd[q++];
                            string mime;
                            if (id == "PIC") { mime = Encoding.ASCII.GetString(fd, q, 3).ToUpperInvariant() == "PNG" ? "image/png" : "image/jpeg"; q += 3; }
                            else { int m0 = q; while (q < end && fd[q] != 0) q++; mime = Encoding.ASCII.GetString(fd, m0, q - m0); q++; }
                            if (q >= end) break;
                            int ptype = fd[q++];
                            q = SkipText(fd, q, end, enc);
                            if (q >= end) break;
                            int rank = ptype == 3 ? 2 : (ptype == 0 ? 1 : 0);
                            if (rank <= bestType) break;
                            bestType = rank;
                            t.Art = new byte[end - q];
                            Buffer.BlockCopy(fd, q, t.Art, 0, end - q);
                            t.ArtType = (t.Art.Length > 4 && t.Art[0] == 0x89 && t.Art[1] == 'P') ? "image/png" : (mime.Contains("png") ? "image/png" : "image/jpeg");
                        }
                        break;
                }
            }
            if (t.Artist.Length == 0) t.Artist = band;
        }

        /// <summary>Tags, picture and length of an MP3 (length from its Xing/VBRI header, or worked out from its size).</summary>
        public static TrackInfo Read(string path, bool wantArt)
        {
            TrackInfo t = new TrackInfo();
            if (!path.EndsWith(".mp3", StringComparison.OrdinalIgnoreCase)) { if (wantArt) FolderArt(path, t); return t; }
            try
            {
                using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                {
                    long fileLen = fs.Length;
                    byte[] h = new byte[10];
                    long audioStart = 0;
                    if (ReadFull(fs, h, 10) == 10 && h[0] == 'I' && h[1] == 'D' && h[2] == '3')
                    {
                        int total = Id3Size(h);
                        if (total < 32 * 1024 * 1024 && total <= fileLen)
                        {
                            byte[] tag = new byte[total - 10];
                            int got = ReadFull(fs, tag, tag.Length);
                            try { ParseId3(h, tag, got, t, wantArt); } catch { /* a damaged tag: keep what was read so far */ }
                        }
                        audioStart = total;
                    }
                    fs.Position = audioStart;
                    byte[] a = new byte[16384];
                    int n = ReadFull(fs, a, a.Length);
                    for (int i = 0; i + 4 <= n; i++)
                    {
                        int len, sr, spf, kbps, ver; bool mono;
                        if (!Mp3.Header(a, i, n, out len, out sr, out spf, out kbps, out mono, out ver)) continue;
                        int l2, s2, p2, k2, v2; bool m2;
                        if (i + len + 4 <= n && !Mp3.Header(a, i + len, n, out l2, out s2, out p2, out k2, out m2, out v2)) continue;
                        int xo = i + 4 + (ver == 3 ? (mono ? 17 : 32) : (mono ? 9 : 17));
                        if (xo + 12 <= n && (Is(a, xo, "Xing") || Is(a, xo, "Info")) && (a[xo + 7] & 1) != 0)
                            t.Duration = BE(a, xo + 8) * (double)spf / sr;
                        else if (i + 36 + 18 <= n && Is(a, i + 36, "VBRI"))
                            t.Duration = BE(a, i + 36 + 14) * (double)spf / sr;
                        else
                        {
                            long audioLen = fileLen - audioStart - i;
                            if (fileLen >= 128) { fs.Position = fileLen - 128; byte[] e = new byte[3]; ReadFull(fs, e, 3); if (e[0] == 'T' && e[1] == 'A' && e[2] == 'G') audioLen -= 128; }
                            t.Duration = audioLen * 8.0 / (kbps * 1000.0);
                        }
                        break;
                    }
                }
            }
            catch { /* unreadable file: the song keeps its file-name details */ }
            if (wantArt && t.Art == null) FolderArt(path, t);
            return t;
        }

        /// <summary>cover.jpg, folder.jpg or front.jpg beside the song, when the song has no picture of its own.</summary>
        public static void FolderArt(string path, TrackInfo t)
        {
            try
            {
                string dir = System.IO.Path.GetDirectoryName(path);
                foreach (string name in ArtNames)
                {
                    string p = System.IO.Path.Combine(dir, name);
                    FileInfo fi = new FileInfo(p);
                    if (fi.Exists && fi.Length < 8 * 1024 * 1024)
                    {
                        t.Art = File.ReadAllBytes(p);
                        t.ArtType = name.EndsWith(".png") ? "image/png" : "image/jpeg";
                        return;
                    }
                }
            }
            catch { /* no folder picture that can be read */ }
        }

        /// <summary>A first guess from the file name ("03 - Artist - Title.mp3") and folders (Artist\Album\song).</summary>
        public static void FromName(Entry e)
        {
            string n = System.IO.Path.GetFileNameWithoutExtension(e.Path) ?? "";
            n = Regex.Replace(n, @"^\s*\d{1,3}\s*([-._)]\s*|\s+)", "").Trim();
            int k = n.IndexOf(" - ", StringComparison.Ordinal);
            string album = "", artist = "";
            try
            {
                DirectoryInfo d = new DirectoryInfo(System.IO.Path.GetDirectoryName(e.Path));
                album = d.Name;
                if (d.Parent != null && d.Parent.Parent != null) artist = d.Parent.Name;
            }
            catch { /* odd path: no album or artist from the folders */ }
            if (k > 0) { e.Artist = n.Substring(0, k).Trim(); e.Title = n.Substring(k + 3).Trim(); }
            else { e.Title = n.Length > 0 ? n : System.IO.Path.GetFileName(e.Path); e.Artist = artist; }
            e.Album = album;
        }
    }

    /// <summary>One phone, computer or TV tuned in.</summary>
    public class Listener
    {
        public string Ip, Agent;
        public DateTime Since = DateTime.Now;
        public bool Icy;
        public readonly BlockingCollection<byte[]> Queue = new BlockingCollection<byte[]>(new ConcurrentQueue<byte[]>(), 800);
        public volatile bool Dead;
    }

    /// <summary>The station: library, Up next, playout clock and web server.</summary>
    public class RadioEngine
    {
        // Set by the app.
        public volatile string FfmpegPath = "";
        public volatile string StationName = "Home Radio Station";
        public volatile string AppName = "Home Radio Station";
        public volatile string PageHtml = "<html><body>Home Radio Station</body></html>";
        public byte[] LogoPng;
        public readonly ConcurrentQueue<string> Events = new ConcurrentQueue<string>();
        public const int MetaInt = 16000;
        public const double BurstSeconds = 2.0;
        public const int UpNextSize = 6;

        readonly object gate = new object();
        List<string> library = new List<string>();
        List<string> keys = new List<string>();
        readonly List<int> order = new List<int>();
        int orderPos;
        bool shuffle = true;
        readonly List<Entry> upNext = new List<Entry>();
        long nextId = 1;
        readonly Random rnd = new Random();
        string lastPlayed = "";
        int loadSeq;
        public volatile int UpNextVersion, NowVersion, LibraryVersion;
        public volatile bool Loading;
        public volatile string LoadNote = "";
        public string[] Extensions = { ".mp3" };

        // On air.
        Entry now; TrackInfo nowInfo;
        double trackSent;
        Thread playThread;
        volatile bool onAir, skip;
        Process ffmpeg;
        readonly object procGate = new object();
        readonly Stopwatch clock = new Stopwatch();
        double sent;
        public volatile bool Transcoding;
        readonly object burstGate = new object();
        readonly LinkedList<KeyValuePair<byte[], double>> burst = new LinkedList<KeyValuePair<byte[], double>>();
        double burstSec;
        readonly List<Listener> listeners = new List<Listener>();
        TcpListener server;
        Thread acceptThread;
        public int Port { get; private set; }
        public bool OnAir { get { return onAir; } }
        public int LibraryCount { get { lock (gate) return library.Count; } }

        void Note(string s) { Events.Enqueue(s); while (Events.Count > 200) { string x; Events.TryDequeue(out x); } }

        // ---- The library ----
        public void LoadStation(string name, string[] sources, bool shuffleOn)
        {
            StationName = name;
            Loading = true;
            int my = Interlocked.Increment(ref loadSeq);
            string[] exts = (string[])Extensions.Clone();
            Thread t = new Thread(() =>
            {
                List<string> files = new List<string>();
                List<string> missing = new List<string>();
                HashSet<string> seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                foreach (string src in sources ?? new string[0])
                {
                    if (string.IsNullOrWhiteSpace(src)) continue;
                    if (Directory.Exists(src)) Walk(src, exts, files, seen);
                    else if (File.Exists(src) && Regex.IsMatch(src, @"\.m3u8?$", RegexOptions.IgnoreCase)) ReadPlaylist(src, exts, files, seen);
                    else missing.Add(src);
                }
                files.Sort(StringComparer.OrdinalIgnoreCase);
                List<string> k = files.Select(KeyOf).ToList();
                lock (gate)
                {
                    if (my != loadSeq) return;
                    library = files; keys = k; shuffle = shuffleOn;
                    order.Clear(); orderPos = 0;
                    upNext.RemoveAll(x => !x.Requested);
                    TopUp();
                    LibraryVersion++; UpNextVersion++;
                }
                LoadNote = missing.Count > 0 ? "Not found: " + string.Join("; ", missing.ToArray()) : "";
                Loading = false;
            });
            t.IsBackground = true; t.Name = "Library"; t.Start();
        }

        static string KeyOf(string p)
        {
            string[] parts = p.Split('\\', '/');
            int from = Math.Max(0, parts.Length - 3);
            return string.Join(" ", parts, from, parts.Length - from).ToLowerInvariant();
        }

        static void Walk(string root, string[] exts, List<string> files, HashSet<string> seen)
        {
            Stack<string> dirs = new Stack<string>();
            dirs.Push(root);
            while (dirs.Count > 0)
            {
                string d = dirs.Pop();
                try
                {
                    foreach (string f in Directory.GetFiles(d))
                    {
                        string ext = System.IO.Path.GetExtension(f).ToLowerInvariant();
                        if (Array.IndexOf(exts, ext) >= 0 && seen.Add(f)) files.Add(f);
                    }
                    foreach (string sub in Directory.GetDirectories(d))
                    {
                        string leaf = System.IO.Path.GetFileName(sub);
                        if (leaf.StartsWith("$") || leaf.Equals("System Volume Information", StringComparison.OrdinalIgnoreCase)) continue;
                        try { if ((File.GetAttributes(sub) & FileAttributes.ReparsePoint) != 0) continue; } catch { continue; }
                        dirs.Push(sub);
                    }
                }
                catch { /* folder that cannot be opened: skipped in the scan */ }
            }
        }

        public static List<string> PlaylistFiles(string playlist)
        {
            List<string> o = new List<string>();
            byte[] raw = File.ReadAllBytes(playlist);
            string text;
            try { text = new UTF8Encoding(false, true).GetString(raw); }
            catch { text = Encoding.Default.GetString(raw); }
            string dir = System.IO.Path.GetDirectoryName(playlist);
            foreach (string line0 in text.Split('\n'))
            {
                string line = line0.Trim().Trim('\uFEFF');
                if (line.Length == 0 || line.StartsWith("#") || line.Contains("://")) continue;
                try
                {
                    string p = line.Replace('/', '\\');
                    if (!System.IO.Path.IsPathRooted(p)) p = System.IO.Path.Combine(dir, p);
                    else if (p.StartsWith("\\") && !p.StartsWith("\\\\")) p = System.IO.Path.GetPathRoot(dir).TrimEnd('\\') + p;
                    o.Add(System.IO.Path.GetFullPath(p));
                }
                catch { /* a playlist line that is not a usable path: skipped */ }
            }
            return o;
        }

        static void ReadPlaylist(string pl, string[] exts, List<string> files, HashSet<string> seen)
        {
            try
            {
                foreach (string p in PlaylistFiles(pl))
                {
                    string ext = System.IO.Path.GetExtension(p).ToLowerInvariant();
                    if (Array.IndexOf(exts, ext) >= 0 && File.Exists(p) && seen.Add(p)) files.Add(p);
                }
            }
            catch { /* playlist that cannot be read: no songs from it */ }
        }

        Entry MakeEntry(string path, bool requested)
        {
            Entry e = new Entry { Id = nextId++, Path = path, Requested = requested };
            Tags.FromName(e);
            ThreadPool.QueueUserWorkItem(o =>
            {
                TrackInfo ti = Tags.Read(path, false);
                if (ti.Title.Length > 0) { e.Title = ti.Title; if (ti.Artist.Length > 0) e.Artist = ti.Artist; if (ti.Album.Length > 0) e.Album = ti.Album; UpNextVersion++; }
            });
            return e;
        }

        string NextAutoPath()
        {
            if (library.Count == 0) return null;
            if (orderPos >= order.Count)
            {
                order.Clear();
                for (int i = 0; i < library.Count; i++) order.Add(i);
                if (shuffle)
                {
                    for (int i = order.Count - 1; i > 0; i--) { int j = rnd.Next(i + 1); int x = order[i]; order[i] = order[j]; order[j] = x; }
                    if (order.Count > 1 && string.Equals(library[order[0]], lastPlayed, StringComparison.OrdinalIgnoreCase)) { int x = order[0]; order[0] = order[order.Count - 1]; order[order.Count - 1] = x; }
                }
                orderPos = 0;
            }
            return library[order[orderPos++]];
        }

        void TopUp()
        {
            int guard = 0;
            while (upNext.Count < UpNextSize && library.Count > 0 && guard++ < UpNextSize * 2)
            {
                string p = NextAutoPath();
                if (p == null) break;
                upNext.Add(MakeEntry(p, false));
            }
        }

        Entry TakeNext()
        {
            lock (gate)
            {
                if (Loading && upNext.Count == 0) return null;
                Entry e = null;
                if (upNext.Count > 0) { e = upNext[0]; upNext.RemoveAt(0); }
                TopUp();
                UpNextVersion++;
                return e;
            }
        }

        public Entry[] GetUpNext() { lock (gate) return upNext.ToArray(); }

        public Entry[] Search(string text, int max)
        {
            string[] words = (text ?? "").ToLowerInvariant().Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
            List<Entry> o = new List<Entry>();
            if (words.Length == 0) return o.ToArray();
            List<string> lib, k;
            lock (gate) { lib = library; k = keys; }
            for (int i = 0; i < k.Count && o.Count < max; i++)
            {
                bool all = true;
                foreach (string w in words) if (k[i].IndexOf(w, StringComparison.Ordinal) < 0) { all = false; break; }
                if (!all) continue;
                Entry e = new Entry { Path = lib[i] };
                Tags.FromName(e);
                o.Add(e);
            }
            return o.ToArray();
        }

        /// <summary>Puts a song in Up next, after the other songs people asked for.</summary>
        public void Request(string path)
        {
            lock (gate)
            {
                upNext.RemoveAll(x => !x.Requested && string.Equals(x.Path, path, StringComparison.OrdinalIgnoreCase));   // no second copy later on
                int at = 0;
                while (at < upNext.Count && upNext[at].Requested) at++;
                upNext.Insert(at, MakeEntry(path, true));
                TopUp();
                while (upNext.Count > UpNextSize + 20 && !upNext[upNext.Count - 1].Requested) upNext.RemoveAt(upNext.Count - 1);
                UpNextVersion++;
            }
        }

        public void MoveUp(long id)
        {
            lock (gate)
            {
                int i = upNext.FindIndex(x => x.Id == id);
                if (i <= 0) return;
                Entry e = upNext[i]; upNext.RemoveAt(i); upNext.Insert(i - 1, e);
                e.Requested = true;
                UpNextVersion++;
            }
        }

        public void Remove(long id)
        {
            lock (gate)
            {
                upNext.RemoveAll(x => x.Id == id);
                TopUp();
                UpNextVersion++;
            }
        }

        // ---- What's on ----
        public Entry NowEntry { get { lock (gate) return now; } }
        public string NowTitle { get { lock (gate) return now == null ? "" : now.Title; } }
        public string NowArtist { get { lock (gate) return now == null ? "" : now.Artist ?? ""; } }
        public string NowAlbum { get { lock (gate) return now == null ? "" : now.Album ?? ""; } }
        public double NowElapsed { get { lock (gate) return trackSent; } }
        public double NowDuration { get { lock (gate) return nowInfo == null ? 0 : nowInfo.Duration; } }
        public byte[] NowArt { get { lock (gate) return nowInfo == null ? null : nowInfo.Art; } }
        public string NowArtType { get { lock (gate) return nowInfo == null ? "" : nowInfo.ArtType; } }

        public int ListenerCount { get { lock (burstGate) return listeners.Count(l => !l.Dead); } }
        public string[] ListenerList
        {
            get { lock (burstGate) return listeners.Where(l => !l.Dead).Select(l => l.Ip + "|" + l.Since.ToString("HH:mm") + "|" + l.Agent).ToArray(); }
        }

        // ---- On air and off air ----
        public string GoOnAir(int port, bool thisPcOnly)
        {
            if (onAir) return null;
            try
            {
                server = new TcpListener(thisPcOnly ? IPAddress.Loopback : IPAddress.Any, port);
                server.Start();
            }
            catch (Exception e) { server = null; return e.Message; }
            Port = port;
            onAir = true; skip = false;
            lock (burstGate) { burst.Clear(); burstSec = 0; }
            acceptThread = new Thread(AcceptLoop); acceptThread.IsBackground = true; acceptThread.Name = "Web server"; acceptThread.Start();
            playThread = new Thread(PlayLoop); playThread.IsBackground = true; playThread.Name = "Playout"; playThread.Start();
            return null;
        }

        public void GoOffAir()
        {
            if (!onAir) return;
            onAir = false; skip = true;
            KillFfmpeg();
            try { if (server != null) server.Stop(); } catch { /* already stopped */ }
            server = null;
            lock (burstGate)
            {
                foreach (Listener l in listeners) { l.Dead = true; try { l.Queue.CompleteAdding(); } catch { /* listener already closed */ } }
                listeners.Clear();
                burst.Clear(); burstSec = 0;
            }
            if (playThread != null && !playThread.Join(4000)) { try { typeof(Thread).GetMethod("Abort", Type.EmptyTypes).Invoke(playThread, null); } catch { /* thread already ended; PowerShell 7 has no Thread.Abort, and the background thread stops by itself once onAir is false */ } }
            playThread = null;
            lock (gate) { now = null; nowInfo = null; trackSent = 0; NowVersion++; }
        }

        public void Skip() { skip = true; KillFfmpeg(); }

        void KillFfmpeg()
        {
            lock (procGate)
            {
                if (ffmpeg != null) { try { if (!ffmpeg.HasExited) ffmpeg.Kill(); } catch { /* ffmpeg already ended */ } }
            }
        }

        void PlayLoop()
        {
            clock.Restart(); sent = 0;
            while (onAir)
            {
                Entry e = TakeNext();
                if (e == null) { Thread.Sleep(300); continue; }
                try { PlayOne(e); }
                catch (ThreadAbortException) { return; }
                catch (Exception ex) { Note("Couldn't play " + System.IO.Path.GetFileName(e.Path) + ": " + ex.Message); Thread.Sleep(200); }
            }
        }

        void PlayOne(Entry e)
        {
            if (!File.Exists(e.Path)) { Note("Not found, skipped: " + e.Path); return; }
            TrackInfo info = Tags.Read(e.Path, true);
            if (info.Title.Length > 0) { e.Title = info.Title; if (info.Artist.Length > 0) e.Artist = info.Artist; if (info.Album.Length > 0) e.Album = info.Album; }
            skip = false;
            string ff = FfmpegPath;
            bool useFf = !string.IsNullOrEmpty(ff) && File.Exists(ff);
            bool isMp3 = e.Path.EndsWith(".mp3", StringComparison.OrdinalIgnoreCase);
            if (!useFf && !isMp3) { Note("Needs FFmpeg to play: " + System.IO.Path.GetFileName(e.Path)); return; }
            Transcoding = useFf;
            lock (gate) { now = e; nowInfo = info; trackSent = 0; NowVersion++; }
            lastPlayed = e.Path;
            Stream src = null; Process p = null;
            try
            {
                if (useFf)
                {
                    p = StartFfmpeg(ff, e.Path, info);
                    lock (procGate) ffmpeg = p;
                    src = p.StandardOutput.BaseStream;
                }
                else src = new FileStream(e.Path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 65536);
                FrameReader fr = new FrameReader(src);
                bool first = true;
                int frames = 0;
                while (onAir && !skip)
                {
                    int sr, spf;
                    byte[] f = fr.Next(out sr, out spf);
                    if (f == null) break;
                    if (first) { first = false; if (Mp3.IsInfoFrame(f)) continue; }
                    double dur = (double)spf / sr;
                    Pace();
                    if (skip || !onAir) break;
                    Broadcast(f, dur);
                    sent += dur;
                    lock (gate) trackSent += dur;
                    frames++;
                }
                if (frames == 0 && onAir && !skip) Note("No sound found in " + System.IO.Path.GetFileName(e.Path) + (useFf ? "" : " (FFmpeg can play more kinds of file)"));
            }
            finally
            {
                if (src != null) try { src.Dispose(); } catch { /* best effort clean-up */ }
                if (p != null)
                {
                    lock (procGate) ffmpeg = null;
                    try { if (!p.HasExited) p.Kill(); } catch { /* ffmpeg already ended */ }
                    try { p.Dispose(); } catch { /* best effort clean-up */ }
                }
            }
        }

        Process StartFfmpeg(string ff, string path, TrackInfo info)
        {
            ProcessStartInfo psi = new ProcessStartInfo(ff,
                "-hide_banner -nostats -nostdin -i \"" + path + "\" -map 0:a:0 -vn -map_metadata -1 -ac 2 -ar 44100 -c:a libmp3lame -b:a 192k -write_xing 0 -id3v2_version 0 -write_id3v1 0 -f mp3 pipe:1");
            psi.UseShellExecute = false; psi.CreateNoWindow = true;
            psi.RedirectStandardOutput = true; psi.RedirectStandardError = true;
            Process p = new Process { StartInfo = psi };
            bool needLength = info.Duration <= 0, needTags = info.Title.Length == 0;
            p.ErrorDataReceived += (s, a) =>
            {
                if (a.Data == null) return;
                Match m = Regex.Match(a.Data, @"Duration:\s*(\d+):(\d\d):(\d\d(?:\.\d+)?)");
                if (m.Success && needLength)
                {
                    double secs = int.Parse(m.Groups[1].Value) * 3600 + int.Parse(m.Groups[2].Value) * 60 + double.Parse(m.Groups[3].Value, System.Globalization.CultureInfo.InvariantCulture);
                    lock (gate) { if (nowInfo == info && info.Duration <= 0) { info.Duration = secs; NowVersion++; } }
                    needLength = false;
                }
                if (!needTags) return;
                Match t = Regex.Match(a.Data, @"^\s{4}(title|artist|album)\s*:\s(.+)$", RegexOptions.IgnoreCase);
                if (t.Success)
                {
                    string key = t.Groups[1].Value.ToLowerInvariant(), val = t.Groups[2].Value.Trim();
                    lock (gate)
                    {
                        if (nowInfo != info || now == null) return;
                        if (key == "title" && info.Title.Length == 0) { info.Title = val; now.Title = val; }
                        else if (key == "artist" && info.Artist.Length == 0) { info.Artist = val; now.Artist = val; }
                        else if (key == "album" && info.Album.Length == 0) { info.Album = val; now.Album = val; }
                        NowVersion++;
                    }
                }
                if (a.Data.StartsWith("Output", StringComparison.Ordinal) || a.Data.StartsWith("Stream mapping", StringComparison.Ordinal)) needTags = false;
            };
            p.Start();
            p.BeginErrorReadLine();
            try { p.PriorityClass = ProcessPriorityClass.AboveNormal; } catch { /* normal priority is fine too */ }
            return p;
        }

        void Pace()
        {
            double behind = clock.Elapsed.TotalSeconds - sent;
            if (behind > 3) sent = clock.Elapsed.TotalSeconds;   // far behind (a slow drive): carry on from now
            while (onAir && !skip)
            {
                double ahead = sent - clock.Elapsed.TotalSeconds;
                if (ahead <= 0) break;
                Thread.Sleep(Math.Max(1, Math.Min(20, (int)(ahead * 1000))));
            }
        }

        void Broadcast(byte[] f, double dur)
        {
            lock (burstGate)
            {
                burst.AddLast(new KeyValuePair<byte[], double>(f, dur));
                burstSec += dur;
                while (burstSec > BurstSeconds && burst.Count > 1) { burstSec -= burst.First.Value.Value; burst.RemoveFirst(); }
                for (int i = listeners.Count - 1; i >= 0; i--)
                {
                    Listener l = listeners[i];
                    if (l.Dead || !l.Queue.TryAdd(f)) { l.Dead = true; try { l.Queue.CompleteAdding(); } catch { /* listener already closed */ } listeners.RemoveAt(i); }
                }
            }
        }

        // ---- The web server: home network only, no admin rights or URL reservations needed ----
        public static bool IsHomeNetwork(IPAddress a)
        {
            if (a.IsIPv4MappedToIPv6) a = a.MapToIPv4();
            if (IPAddress.IsLoopback(a)) return true;
            byte[] b = a.GetAddressBytes();
            if (a.AddressFamily == AddressFamily.InterNetworkV6) return a.IsIPv6LinkLocal || a.IsIPv6SiteLocal || (b[0] & 0xFE) == 0xFC;
            return b[0] == 10 || (b[0] == 172 && b[1] >= 16 && b[1] <= 31) || (b[0] == 192 && b[1] == 168) || (b[0] == 169 && b[1] == 254);
        }

        static bool HostLooksRight(string host)
        {
            // Only an address or localhost, so a web site can't reach the page through a made-up name (DNS rebinding).
            if (string.IsNullOrEmpty(host)) return true;
            string h = host.Trim();
            if (h.StartsWith("["))
            {
                int end = h.IndexOf(']');
                if (end < 0) return false;
                h = h.Substring(1, end - 1);
            }
            else
            {
                int colon = h.LastIndexOf(':');
                if (colon > 0 && h.IndexOf(':') == colon) h = h.Substring(0, colon);
            }
            if (h.Equals("localhost", StringComparison.OrdinalIgnoreCase)) return true;
            IPAddress ip;
            return IPAddress.TryParse(h, out ip);
        }

        void AcceptLoop()
        {
            while (onAir)
            {
                try
                {
                    TcpClient c = server.AcceptTcpClient();
                    Thread t = new Thread(Handle);
                    t.IsBackground = true; t.Name = "Request";
                    t.Start(c);
                }
                catch
                {
                    if (!onAir) break;
                    Thread.Sleep(50);
                }
            }
        }

        static void Send(NetworkStream s, int code, string type, byte[] body, bool head, string extra)
        {
            string status = code == 200 ? "OK" : code == 404 ? "Not Found" : code == 403 ? "Forbidden" : code == 503 ? "Service Unavailable" : "Bad Request";
            string h = "HTTP/1.1 " + code + " " + status + "\r\nContent-Type: " + type + "\r\nContent-Length: " + body.Length +
                       "\r\nCache-Control: no-cache, no-store\r\nConnection: close\r\nX-Content-Type-Options: nosniff\r\n" + (extra ?? "") + "\r\n";
            byte[] hb = Encoding.ASCII.GetBytes(h);
            s.Write(hb, 0, hb.Length);
            if (!head && body.Length > 0) s.Write(body, 0, body.Length);
            s.Flush();
        }

        static void SendText(NetworkStream s, int code, string text) { Send(s, code, "text/plain; charset=utf-8", Encoding.UTF8.GetBytes(text), false, null); }

        void Handle(object o)
        {
            TcpClient c = (TcpClient)o;
            try
            {
                c.ReceiveTimeout = 10000;
                c.SendTimeout = 15000;
                c.NoDelay = true;
                IPEndPoint ep = (IPEndPoint)c.Client.RemoteEndPoint;
                IPAddress addr = ep.Address.IsIPv4MappedToIPv6 ? ep.Address.MapToIPv4() : ep.Address;
                NetworkStream s = c.GetStream();
                if (!IsHomeNetwork(addr)) { SendText(s, 403, "Only devices on the same home network can listen."); return; }

                // The request line and headers.
                MemoryStream head = new MemoryStream();
                int b, state = 0;
                while (head.Length < 16384 && (b = s.ReadByte()) >= 0)
                {
                    head.WriteByte((byte)b);
                    state = (b == '\r' || b == '\n') ? (state == 3 && b == '\n' ? 4 : ((state == 0 || state == 2) && b == '\r' ? state + 1 : (state == 1 && b == '\n' ? 2 : 0))) : 0;
                    if (state == 4) break;
                }
                string[] lines = Encoding.ASCII.GetString(head.ToArray()).Split(new[] { "\r\n" }, StringSplitOptions.None);
                string[] first = lines[0].Split(' ');
                if (first.Length < 2) return;
                string method = first[0].ToUpperInvariant();
                string path = first[1];
                int q = path.IndexOf('?');
                if (q >= 0) path = path.Substring(0, q);
                Dictionary<string, string> hd = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                for (int i = 1; i < lines.Length; i++)
                {
                    int k = lines[i].IndexOf(':');
                    if (k > 0) hd[lines[i].Substring(0, k).Trim()] = lines[i].Substring(k + 1).Trim();
                }
                string host; hd.TryGetValue("Host", out host);
                if (!HostLooksRight(host)) { SendText(s, 403, "Open this page by the PC's address, such as http://192.168.1.20:" + Port); return; }
                if (method != "GET" && method != "HEAD") { SendText(s, 400, "Only GET."); return; }
                bool isHead = method == "HEAD";

                switch (path.ToLowerInvariant())
                {
                    case "/":
                    case "/index.html":
                        Send(s, 200, "text/html; charset=utf-8", Encoding.UTF8.GetBytes(PageHtml), isHead, null);
                        break;
                    case "/now":
                        Send(s, 200, "application/json; charset=utf-8", Encoding.UTF8.GetBytes(NowJson()), isHead, "Access-Control-Allow-Origin: *\r\n");
                        break;
                    case "/art":
                        {
                            byte[] art = NowArt;
                            if (art != null) Send(s, 200, NowArtType, art, isHead, null);
                            else if (LogoPng != null) Send(s, 200, "image/png", LogoPng, isHead, null);
                            else SendText(s, 404, "No picture.");
                        }
                        break;
                    case "/logo.png":
                    case "/favicon.ico":
                    case "/apple-touch-icon.png":
                        if (LogoPng != null) Send(s, 200, "image/png", LogoPng, isHead, "Cache-Control: max-age=86400\r\n");
                        else SendText(s, 404, "No picture.");
                        break;
                    case "/stream.mp3":
                    case "/stream":
                    case "/;":
                    case "/live.mp3":
                        {
                            string icy; hd.TryGetValue("Icy-MetaData", out icy);
                            string agent; hd.TryGetValue("User-Agent", out agent);
                            Serve(c, s, addr.ToString(), agent ?? "", icy == "1", isHead);
                        }
                        break;
                    default:
                        SendText(s, 404, "Not found. The station is at /, the stream at /stream.mp3.");
                        break;
                }
            }
            catch { /* the listener went away mid-request */ }
            finally { try { c.Close(); } catch { /* already closed */ } }
        }

        string StreamHeaders(bool icy)
        {
            string name = (StationName ?? "").Replace("\r", "").Replace("\n", "");
            return "HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\nCache-Control: no-cache, no-store\r\nPragma: no-cache\r\n" +
                   "Access-Control-Allow-Origin: *\r\nConnection: close\r\nicy-name: " + name + "\r\nicy-description: " + AppName +
                   "\r\nicy-genre: Various\r\nicy-pub: 0\r\nicy-br: 192\r\n" + (icy ? "icy-metaint: " + MetaInt + "\r\n" : "") + "\r\n";
        }

        void Serve(TcpClient c, NetworkStream s, string ip, string agent, bool icy, bool head)
        {
            if (!onAir) { SendText(s, 503, "Off air."); return; }
            byte[] hb = Encoding.UTF8.GetBytes(StreamHeaders(icy));
            s.Write(hb, 0, hb.Length);
            if (head) { s.Flush(); return; }
            Listener l = new Listener { Ip = ip, Agent = agent.Length > 120 ? agent.Substring(0, 120) : agent, Icy = icy };
            lock (burstGate)
            {
                foreach (KeyValuePair<byte[], double> f in burst) l.Queue.TryAdd(f.Key);
                listeners.Add(l);
            }
            Note("Tuned in: " + ip);
            c.SendTimeout = 20000;
            int untilMeta = MetaInt;
            string lastMeta = null;
            MemoryStream batch = new MemoryStream();
            try
            {
                while (!l.Dead && onAir)
                {
                    byte[] f;
                    if (!l.Queue.TryTake(out f, 1000)) { if (l.Queue.IsCompleted) break; continue; }
                    batch.SetLength(0);
                    do
                    {
                        if (!icy) { batch.Write(f, 0, f.Length); continue; }
                        int off = 0;
                        while (off < f.Length)
                        {
                            int n = Math.Min(untilMeta, f.Length - off);
                            batch.Write(f, off, n); off += n; untilMeta -= n;
                            if (untilMeta == 0) { byte[] m = MetaBlock(ref lastMeta); batch.Write(m, 0, m.Length); untilMeta = MetaInt; }
                        }
                    } while (batch.Length < 32768 && l.Queue.TryTake(out f));
                    s.Write(batch.GetBuffer(), 0, (int)batch.Length);
                }
            }
            catch { /* the listener hung up: normal */ }
            finally
            {
                l.Dead = true;
                lock (burstGate) listeners.Remove(l);
                Note("Tuned out: " + ip);
            }
        }

        byte[] MetaBlock(ref string last)
        {
            string title;
            lock (gate) title = now == null ? StationName : (string.IsNullOrEmpty(now.Artist) ? now.Title : now.Artist + " - " + now.Title);
            title = (title ?? "").Replace("'", "\u2019").Replace("\r", " ").Replace("\n", " ");
            if (title == last) return new byte[] { 0 };
            last = title;
            byte[] t = Encoding.UTF8.GetBytes("StreamTitle='" + title + "';");
            int blocks = Math.Min(255, (t.Length + 15) / 16);
            byte[] o = new byte[1 + blocks * 16];
            o[0] = (byte)blocks;
            Buffer.BlockCopy(t, 0, o, 1, Math.Min(t.Length, blocks * 16));
            return o;
        }

        public static string Js(string s)
        {
            if (s == null) return "\"\"";
            StringBuilder b = new StringBuilder("\"");
            foreach (char ch in s)
            {
                switch (ch)
                {
                    case '"': b.Append("\\\""); break;
                    case '\\': b.Append("\\\\"); break;
                    case '\n': b.Append("\\n"); break;
                    case '\r': break;
                    case '\t': b.Append(' '); break;
                    case '<': b.Append("\\u003c"); break;
                    default: if (ch < 32) b.Append(' '); else b.Append(ch); break;
                }
            }
            return b.Append('"').ToString();
        }

        public string NowJson()
        {
            StringBuilder b = new StringBuilder("{");
            lock (gate)
            {
                b.Append("\"onAir\":").Append(onAir ? "true" : "false");
                b.Append(",\"station\":").Append(Js(StationName));
                b.Append(",\"title\":").Append(Js(now == null ? "" : now.Title));
                b.Append(",\"artist\":").Append(Js(now == null ? "" : now.Artist));
                b.Append(",\"album\":").Append(Js(now == null ? "" : now.Album));
                b.Append(",\"elapsed\":").Append(Math.Round(trackSent, 1).ToString(System.Globalization.CultureInfo.InvariantCulture));
                b.Append(",\"duration\":").Append(Math.Round(nowInfo == null ? 0 : nowInfo.Duration, 1).ToString(System.Globalization.CultureInfo.InvariantCulture));
                b.Append(",\"art\":").Append(NowVersion);
                b.Append(",\"upNext\":[");
                int n = 0;
                foreach (Entry e in upNext)
                {
                    if (n >= 5) break;
                    if (n++ > 0) b.Append(',');
                    b.Append("{\"title\":").Append(Js(e.Title)).Append(",\"artist\":").Append(Js(e.Artist)).Append(",\"requested\":").Append(e.Requested ? "true" : "false").Append('}');
                }
                b.Append(']');
            }
            b.Append(",\"listeners\":").Append(ListenerCount);
            b.Append('}');
            return b.ToString();
        }
    }

    public class CastDevice
    {
        public string Name { get; set; }
        public string Address { get; set; }
        public int Port { get; set; }
        public string Model { get; set; }
        public string Line { get { return string.IsNullOrEmpty(Model) ? Address : Model + "  \u00B7  " + Address; } }
        public override string ToString() { return Name; }
    }

    /// <summary>Chromecasts (and TVs with Chromecast built in): finding them, and playing the station on one
    /// with Google's own Default Media Receiver as a live audio stream.</summary>
    public static class CastClient
    {
        public const string MediaApp = "CC1AD845";
        const string MediaNs = "urn:x-cast:com.google.cast.media";
        const string ConnNs = "urn:x-cast:com.google.cast.tp.connection";
        const string HeartNs = "urn:x-cast:com.google.cast.tp.heartbeat";
        const string RecvNs = "urn:x-cast:com.google.cast.receiver";

        static System.Net.Security.SslStream ssl;
        static TcpClient tcp;
        static readonly object writeLock = new object();
        static int requestId = 1;
        static string appSession;
        static Timer heart;
        public static volatile string Status = "";
        public static volatile string LastError = "";
        public static volatile string DeviceName = "";
        public static volatile bool Busy;
        const int ReachMs = 15000;   // the house time limit for a quick look-up: connect + TLS handshake
        static volatile string PendingLog;

        /// <summary>The device couldn't be reached (refused, no answer, or the handshake failed or timed out).</summary>
        class Unreachable : Exception { public Unreachable(string why) : base(why) { } }

        /// <summary>The last cast failure as one log line (once), or null.</summary>
        public static string TakeLog() { string s = PendingLog; PendingLog = null; return s; }

        public static List<CastDevice> Found;
        public static volatile bool Searching;
        public static void BeginDiscover(int ms)
        {
            Searching = true; Found = null;
            Thread t = new Thread(() =>
            {
                List<CastDevice> r;
                try { r = Discover(ms); } catch { r = new List<CastDevice>(); }
                Found = r; Searching = false;
            });
            t.IsBackground = true; t.Start();
        }

        // ---- Finding them (mDNS, _googlecast._tcp) ----
        public static List<CastDevice> Discover(int ms)
        {
            Dictionary<string, CastDevice> found = new Dictionary<string, CastDevice>();
            Dictionary<string, string> hostIp = new Dictionary<string, string>();
            Dictionary<string, string> instHost = new Dictionary<string, string>();
            Dictionary<string, int> instPort = new Dictionary<string, int>();
            Dictionary<string, Dictionary<string, string>> instTxt = new Dictionary<string, Dictionary<string, string>>();
            List<UdpClient> sockets = new List<UdpClient>();
            foreach (System.Net.NetworkInformation.NetworkInterface ni in System.Net.NetworkInformation.NetworkInterface.GetAllNetworkInterfaces())
            {
                if (ni.OperationalStatus != System.Net.NetworkInformation.OperationalStatus.Up || ni.NetworkInterfaceType == System.Net.NetworkInformation.NetworkInterfaceType.Loopback) continue;
                foreach (System.Net.NetworkInformation.UnicastIPAddressInformation ua in ni.GetIPProperties().UnicastAddresses)
                {
                    if (ua.Address.AddressFamily != AddressFamily.InterNetwork) continue;
                    try
                    {
                        UdpClient u = new UdpClient(new IPEndPoint(ua.Address, 0));
                        u.Client.ReceiveTimeout = 200;
                        byte[] q = Query("_googlecast._tcp.local");
                        u.Send(q, q.Length, new IPEndPoint(IPAddress.Parse("224.0.0.251"), 5353));
                        sockets.Add(u);
                    }
                    catch { /* a network card that cannot search: try the others */ }
                }
            }
            DateTime end = DateTime.Now.AddMilliseconds(ms);
            while (DateTime.Now < end && sockets.Count > 0)
            {
                foreach (UdpClient u in sockets)
                {
                    try
                    {
                        if (u.Available == 0) continue;
                        IPEndPoint from = new IPEndPoint(IPAddress.Any, 0);
                        byte[] b = u.Receive(ref from);
                        Parse(b, from.Address.ToString(), hostIp, instHost, instPort, instTxt);
                    }
                    catch { /* no answer or a bad one: keep listening */ }
                }
                Thread.Sleep(30);
            }
            foreach (UdpClient u in sockets) try { u.Close(); } catch { /* already closed */ }
            foreach (KeyValuePair<string, string> kv in instHost)
            {
                string inst = kv.Key, ip;
                if (!hostIp.TryGetValue(kv.Value.ToLowerInvariant(), out ip)) { if (!hostIp.TryGetValue("from:" + inst, out ip)) continue; }
                Dictionary<string, string> t;
                instTxt.TryGetValue(inst, out t);
                string fn = t != null && t.ContainsKey("fn") ? t["fn"] : inst.Split('.')[0];
                string md = t != null && t.ContainsKey("md") ? t["md"] : "";
                int port = instPort.ContainsKey(inst) ? instPort[inst] : 8009;
                if (!found.ContainsKey(ip + ":" + port)) found[ip + ":" + port] = new CastDevice { Name = fn, Address = ip, Port = port, Model = md };
            }
            return found.Values.OrderBy(d => d.Name).ToList();
        }

        static byte[] Query(string name)
        {
            List<byte> b = new List<byte> { 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0 };
            foreach (string part in name.Split('.')) { b.Add((byte)part.Length); b.AddRange(Encoding.ASCII.GetBytes(part)); }
            b.Add(0); b.Add(0); b.Add(12); b.Add(0); b.Add(1);
            return b.ToArray();
        }

        static string ReadName(byte[] b, ref int pos)
        {
            StringBuilder s = new StringBuilder();
            int p = pos; bool jumped = false; int guard = 0;
            while (p < b.Length && guard++ < 64)
            {
                int len = b[p];
                if (len == 0) { p++; break; }
                if ((len & 0xC0) == 0xC0)
                {
                    int ptr = ((len & 0x3F) << 8) | b[p + 1];
                    if (!jumped) pos = p + 2;
                    jumped = true; p = ptr; continue;
                }
                if (s.Length > 0) s.Append('.');
                s.Append(Encoding.UTF8.GetString(b, p + 1, len));
                p += len + 1;
            }
            if (!jumped) pos = p;
            return s.ToString();
        }

        static void Parse(byte[] b, string fromIp, Dictionary<string, string> hostIp, Dictionary<string, string> instHost,
                          Dictionary<string, int> instPort, Dictionary<string, Dictionary<string, string>> instTxt)
        {
            if (b.Length < 12) return;
            int qd = (b[4] << 8) | b[5], an = (b[6] << 8) | b[7], ns = (b[8] << 8) | b[9], ar = (b[10] << 8) | b[11];
            int pos = 12;
            for (int i = 0; i < qd; i++) { ReadName(b, ref pos); pos += 4; }
            for (int i = 0; i < an + ns + ar && pos < b.Length; i++)
            {
                string name = ReadName(b, ref pos);
                if (pos + 10 > b.Length) return;
                int type = (b[pos] << 8) | b[pos + 1];
                int rdlen = (b[pos + 8] << 8) | b[pos + 9];
                int rd = pos + 10;
                if (rd + rdlen > b.Length) return;
                if (type == 12)
                {
                    int p2 = rd; string inst = ReadName(b, ref p2);
                    if (name.ToLowerInvariant().StartsWith("_googlecast") && !instHost.ContainsKey(inst)) { instHost[inst] = ""; hostIp["from:" + inst] = fromIp; }
                }
                else if (type == 33)
                {
                    int p2 = rd + 6; string target = ReadName(b, ref p2);
                    instHost[name] = target; instPort[name] = (b[rd + 4] << 8) | b[rd + 5];
                    if (!hostIp.ContainsKey("from:" + name)) hostIp["from:" + name] = fromIp;
                }
                else if (type == 16)
                {
                    Dictionary<string, string> t = new Dictionary<string, string>();
                    int p2 = rd;
                    while (p2 < rd + rdlen)
                    {
                        int l = b[p2];
                        string kv = Encoding.UTF8.GetString(b, p2 + 1, Math.Min(l, rd + rdlen - p2 - 1));
                        int eq = kv.IndexOf('=');
                        if (eq > 0) t[kv.Substring(0, eq)] = kv.Substring(eq + 1);
                        p2 += l + 1;
                    }
                    instTxt[name] = t;
                }
                else if (type == 1 && rdlen == 4)
                {
                    hostIp[name.ToLowerInvariant()] = b[rd] + "." + b[rd + 1] + "." + b[rd + 2] + "." + b[rd + 3];
                }
                pos = rd + rdlen;
            }
        }

        // ---- The Cast channel (TLS on port 8009, length-prefixed protobuf CastMessage) ----
        static void Varint(List<byte> o, ulong v) { while (v >= 0x80) { o.Add((byte)(v | 0x80)); v >>= 7; } o.Add((byte)v); }
        static void Field(List<byte> o, int no, string s) { byte[] b = Encoding.UTF8.GetBytes(s); Varint(o, (ulong)((no << 3) | 2)); Varint(o, (ulong)b.Length); o.AddRange(b); }

        static void Send(string source, string dest, string ns, string json)
        {
            List<byte> m = new List<byte>();
            Varint(m, (1 << 3) | 0); Varint(m, 0);
            Field(m, 2, source); Field(m, 3, dest); Field(m, 4, ns);
            Varint(m, (5 << 3) | 0); Varint(m, 0);
            Field(m, 6, json);
            byte[] body = m.ToArray();
            byte[] len = { (byte)(body.Length >> 24), (byte)(body.Length >> 16), (byte)(body.Length >> 8), (byte)body.Length };
            lock (writeLock) { ssl.Write(len); ssl.Write(body); ssl.Flush(); }
        }

        static bool ReadExact(byte[] buf, int n)
        {
            int got = 0;
            while (got < n) { int r = ssl.Read(buf, got, n - got); if (r <= 0) return false; got += r; }
            return true;
        }

        static string[] Read()
        {
            byte[] lb = new byte[4];
            if (!ReadExact(lb, 4)) return null;
            int len = (lb[0] << 24) | (lb[1] << 16) | (lb[2] << 8) | lb[3];
            if (len <= 0 || len > 1 << 20) return null;
            byte[] b = new byte[len];
            if (!ReadExact(b, len)) return null;
            string src = "", ns = "", payload = "";
            int p = 0;
            while (p < b.Length)
            {
                ulong key = 0; int shift = 0;
                while (true) { byte x = b[p++]; key |= (ulong)(x & 0x7F) << shift; if ((x & 0x80) == 0) break; shift += 7; }
                int no = (int)(key >> 3), wt = (int)(key & 7);
                if (wt == 0) { while ((b[p++] & 0x80) != 0) { } continue; }
                if (wt != 2) break;
                ulong l = 0; shift = 0;
                while (true) { byte x = b[p++]; l |= (ulong)(x & 0x7F) << shift; if ((x & 0x80) == 0) break; shift += 7; }
                string s = Encoding.UTF8.GetString(b, p, (int)l);
                p += (int)l;
                if (no == 2) src = s; else if (no == 4) ns = s; else if (no == 6) payload = s;
            }
            return new[] { ns, src, payload };
        }

        /// <summary>Starts playing the station on the device, in the background; Status and LastError say how it went.</summary>
        public static void BeginCast(string name, string ip, int port, string url, string title, string artist, string image)
        {
            Busy = true; LastError = ""; Status = "Connecting"; DeviceName = name;
            Thread t = new Thread(() =>
            {
                try { Cast(ip, port, url, title, artist, image); }
                catch (Unreachable e)
                {
                    LastError = "Couldn't reach " + name + ". Check the TV or speaker is switched on and on the same network as this PC.";
                    PendingLog = "Cast to " + name + " (" + ip + ":" + port + "): couldn't reach it, " + e.Message;
                    Close(); Status = "";
                }
                catch (Exception e)
                {
                    LastError = e.Message;
                    PendingLog = "Cast to " + name + " (" + ip + ":" + port + ") failed: " + e.Message;
                    Close(); Status = "";
                }
                Busy = false;
            });
            t.IsBackground = true; t.Start();
        }

        static void Cast(string ip, int port, string url, string title, string artist, string image)
        {
            Close();
            Status = "Connecting";
            // Reaching the device (connect + TLS handshake) gets 15 s in all, so a TV that takes the
            // connection but never answers can't leave the app stuck on "Connecting".
            DateTime reachBy = DateTime.Now.AddMilliseconds(ReachMs);
            tcp = new TcpClient();
            tcp.SendTimeout = ReachMs; tcp.ReceiveTimeout = ReachMs;
            IAsyncResult ar = tcp.BeginConnect(ip, port, null, null);
            if (!ar.AsyncWaitHandle.WaitOne(ReachMs)) { Close(); throw new Unreachable("no answer to the connection in " + (ReachMs / 1000) + " s"); }
            try { tcp.EndConnect(ar); }
            catch (Exception e) { Close(); throw new Unreachable("connection failed: " + e.Message); }
            ssl = new System.Net.Security.SslStream(tcp.GetStream(), false, (s, c, ch, e) => true);
            ssl.ReadTimeout = ReachMs; ssl.WriteTimeout = ReachMs;
            int left = (int)Math.Max(1, (reachBy - DateTime.Now).TotalMilliseconds);
            IAsyncResult hr = ssl.BeginAuthenticateAsClient(ip, null, null);
            if (!hr.AsyncWaitHandle.WaitOne(left)) { Close(); throw new Unreachable("no answer to the secure (TLS) handshake in " + (ReachMs / 1000) + " s"); }
            try { ssl.EndAuthenticateAsClient(hr); }
            catch (Exception e) { Close(); throw new Unreachable("secure (TLS) handshake failed: " + e.Message); }
            ssl.ReadTimeout = 10000;
            Send("sender-0", "receiver-0", ConnNs, "{\"type\":\"CONNECT\"}");
            Send("sender-0", "receiver-0", RecvNs, "{\"type\":\"LAUNCH\",\"appId\":\"" + MediaApp + "\",\"requestId\":" + (requestId++) + "}");
            DateTime end = DateTime.Now.AddSeconds(20);
            string transport = null;
            while (DateTime.Now < end && transport == null)
            {
                string[] m = Read();
                if (m == null) break;
                if (m[0] == HeartNs && m[2].Contains("\"PING\"")) { Send("sender-0", "receiver-0", HeartNs, "{\"type\":\"PONG\"}"); continue; }
                if (m[0] != RecvNs) continue;
                if (m[2].Contains("LAUNCH_ERROR")) { Close(); throw new InvalidOperationException("The device wouldn't start its media player: " + m[2]); }
                if (!Regex.IsMatch(m[2], "\"appId\"\\s*:\\s*\"" + MediaApp + "\"")) continue;
                if (!m[2].Contains(MediaNs)) continue;
                Match tm = Regex.Match(m[2], "\"transportId\"\\s*:\\s*\"([^\"]+)\"");
                Match sid = Regex.Match(m[2], "\"sessionId\"\\s*:\\s*\"([^\"]+)\"");
                if (tm.Success) { transport = tm.Groups[1].Value; appSession = sid.Success ? sid.Groups[1].Value : null; }
            }
            if (transport == null) { Close(); throw new InvalidOperationException("The device didn't start its media player in time."); }
            Send("sender-0", transport, ConnNs, "{\"type\":\"CONNECT\"}");
            string load = "{\"type\":\"LOAD\",\"requestId\":" + (requestId++) + ",\"sessionId\":" + RadioEngine.Js(appSession) + ",\"autoplay\":true,\"currentTime\":0," +
                          "\"media\":{\"contentId\":" + RadioEngine.Js(url) + ",\"contentUrl\":" + RadioEngine.Js(url) + ",\"streamType\":\"LIVE\",\"contentType\":\"audio/mpeg\"," +
                          "\"metadata\":{\"metadataType\":3,\"title\":" + RadioEngine.Js(title) + ",\"artist\":" + RadioEngine.Js(artist) +
                          ",\"images\":[{\"url\":" + RadioEngine.Js(image) + "}]}}}";
            Send("sender-0", transport, MediaNs, load);
            end = DateTime.Now.AddSeconds(15);
            bool playing = false;
            while (DateTime.Now < end && !playing)
            {
                string[] m = Read();
                if (m == null) break;
                if (m[0] == HeartNs && m[2].Contains("\"PING\"")) { Send("sender-0", "receiver-0", HeartNs, "{\"type\":\"PONG\"}"); continue; }
                if (m[0] != MediaNs) continue;
                if (m[2].Contains("LOAD_FAILED") || m[2].Contains("LOAD_CANCELLED") || m[2].Contains("INVALID_REQUEST"))
                {
                    Close();
                    throw new InvalidOperationException("The device couldn't open the stream. It must reach this PC on the network: see Help (the firewall).");
                }
                if (m[2].Contains("\"playerState\":\"PLAYING\"") || m[2].Contains("\"playerState\":\"BUFFERING\"")) playing = true;
            }
            if (!playing) { Close(); throw new InvalidOperationException("The device didn't start playing the stream. It must reach this PC on the network: see Help (the firewall)."); }
            Status = "Casting";
            ssl.ReadTimeout = Timeout.Infinite;
            Thread rt = new Thread(() =>
            {
                try
                {
                    while (ssl != null)
                    {
                        string[] m = Read();
                        if (m == null) break;
                        if (m[0] == HeartNs && m[2].Contains("\"PING\"")) Send("sender-0", "receiver-0", HeartNs, "{\"type\":\"PONG\"}");
                        if (m[0] == RecvNs && m[2].Contains("RECEIVER_STATUS") && !m[2].Contains(MediaApp)) break;   // something else took over the TV
                        if (m[0] == ConnNs && m[2].Contains("CLOSE")) break;
                    }
                }
                catch { /* the TV closed the connection: casting stops */ }
                if (Status == "Casting") Status = "Stopped";
            });
            rt.IsBackground = true; rt.Start();
            heart = new Timer(o => { try { Send("sender-0", "receiver-0", HeartNs, "{\"type\":\"PING\"}"); } catch { /* a missed heartbeat: the next one tries again */ } }, null, 5000, 5000);
        }

        /// <summary>Stops the station on the device (it goes back to its usual screen) and closes the connection.</summary>
        public static void StopCasting()
        {
            try
            {
                if (ssl != null && appSession != null)
                    Send("sender-0", "receiver-0", RecvNs, "{\"type\":\"STOP\",\"sessionId\":\"" + appSession + "\",\"requestId\":" + (requestId++) + "}");
            }
            catch { /* the TV is already gone */ }
            Status = "";
            Close();
        }

        public static void Close()
        {
            if (heart != null) { heart.Dispose(); heart = null; }
            System.Net.Security.SslStream s = ssl; ssl = null;
            if (s != null) try { s.Close(); } catch { /* already closed */ }
            if (tcp != null) try { tcp.Close(); } catch { /* already closed */ }
            tcp = null;
        }
    }
}
'@
}
#endregion ENGINE


# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
$script:Inv = [Globalization.CultureInfo]::InvariantCulture
$script:Dot = [string][char]0x00B7

function Write-AppLog {
    param([string]$Message)
    try { Add-Content -LiteralPath $script:LogPath -Value ('{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8 }
    catch { Write-Verbose "Couldn't write the log: $($_.Exception.Message)" }
}

function Get-AssetImage {
    <# A frozen image for a WPF Image or window Icon, or $null if the asset is missing. #>
    param([string]$Name)
    $path = Join-Path $script:AssetsDir $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    if ($Name -like '*.ico') { return [Windows.Media.Imaging.BitmapFrame]::Create((New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))), 'None', 'OnLoad') }   # every size of the .ico, so the taskbar and title bar get a sharp, full-size icon
    return (ConvertTo-Image ([IO.File]::ReadAllBytes($path)))
}

function ConvertTo-Image([byte[]]$Bytes, [int]$Width = 0) {
    <# Picture bytes as a frozen WPF image (or $null if they aren't a picture). #>
    if (-not $Bytes -or $Bytes.Length -lt 8) { return $null }
    try {
        $img = New-Object Windows.Media.Imaging.BitmapImage
        $img.BeginInit()
        $img.StreamSource = New-Object IO.MemoryStream (, $Bytes)
        $img.CacheOption = 'OnLoad'
        if ($Width -gt 0) { $img.DecodePixelWidth = $Width }
        $img.EndInit(); $img.Freeze()
        return $img
    } catch { return $null }   # not a picture: the caller shows none
}

function Format-Clock([double]$Seconds) {
    <# 1:02:03 or 2:03 #>
    if ($Seconds -lt 0 -or [double]::IsNaN($Seconds)) { $Seconds = 0 }
    $t = [TimeSpan]::FromSeconds([Math]::Floor($Seconds))
    if ($t.TotalHours -ge 1) { return ('{0}:{1:00}:{2:00}' -f [int][Math]::Floor($t.TotalHours), $t.Minutes, $t.Seconds) }
    return ('{0}:{1:00}' -f $t.Minutes, $t.Seconds)
}

function Get-AppSetting {
    <# Settings from settings.json in the data folder, with the defaults for anything unset. #>
    $s = [ordered]@{
        Look        = 'System'   # Light, Dark or System (the same as Windows)
        Port        = $script:DefaultPort
        FFmpeg      = ''         # ffmpeg.exe chosen in Settings; empty = look for it
        UseFFmpeg   = $true      # even out the stream with FFmpeg when it's found
        StartOnAir  = $false     # go on air when the app starts
        Station     = ''         # the station picked last
        CastIp      = ''         # the TV or speaker cast to last: address, port and name
        CastPort    = 8009
        CastName    = ''
        Window      = ''         # where the window was last: left,top,width,height,maximised
    }
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $j = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) {
                if (-not $s.Contains($p.Name)) { continue }
                switch ($p.Name) {
                    { $_ -in 'Port', 'CastPort' } { try { $s[$p.Name] = [int]$p.Value } catch { Write-Verbose 'bad number' } }
                    { $_ -in 'UseFFmpeg', 'StartOnAir' } { $s[$p.Name] = [bool]$p.Value }
                    default { $s[$p.Name] = [string]$p.Value }
                }
            }
        } catch { Write-AppLog "settings.json couldn't be read: $($_.Exception.Message)" }
    }
    if ($s.Port -lt 1024 -or $s.Port -gt 65535) { $s.Port = $script:DefaultPort }
    return $s
}

function Save-AppSetting {
    try {
        ConvertTo-Json -InputObject ([pscustomobject]$script:Settings) -Depth 3 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8
    } catch { Write-AppLog "settings.json couldn't be saved: $($_.Exception.Message)" }
}

function Import-Station {
    <# The stations from stations.json. The first time there are none: the app never picks a music folder by itself. #>
    $list = New-Object Collections.ArrayList
    if (Test-Path -LiteralPath $script:StationsPath) {
        try {
            $j = Get-Content -LiteralPath $script:StationsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($st in @($j)) {
                if (-not $st -or -not ([string]$st.Name).Trim()) { continue }
                [void]$list.Add([pscustomobject]@{ Name = ([string]$st.Name).Trim(); Sources = @(@($st.Sources) | Where-Object { $_ } | ForEach-Object { [string]$_ }); Shuffle = [bool]$st.Shuffle })
            }
        } catch { Write-AppLog "stations.json couldn't be read: $($_.Exception.Message)"; $script:StartWarning = "Your stations (stations.json) couldn't be read, so you start with no stations for now (the file is left as it is until you make one)." }
    }
    return ,$list
}

function Save-Station {
    try {
        $out = @($script:Stations | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Sources = @($_.Sources); Shuffle = [bool]$_.Shuffle } })
        ConvertTo-Json -InputObject $out -Depth 4 | Set-Content -LiteralPath $script:StationsPath -Encoding UTF8
    } catch { Write-AppLog "stations.json couldn't be saved: $($_.Exception.Message)" }
}

function Find-FFmpeg {
    <# ffmpeg.exe: the one chosen in Settings, else on the PATH, else where winget, scoop or Chocolatey put it,
       else a Programs folder at the top of a drive (such as X:\Programs\ffmpeg\bin). #>
    $s = [string]$script:Settings.FFmpeg
    if ($s -and (Test-Path -LiteralPath $s -PathType Leaf)) { return $s }
    $c = Get-Command ffmpeg.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($c) { return $c.Source }
    foreach ($p in @("$env:LOCALAPPDATA\Microsoft\WinGet\Links\ffmpeg.exe", "$env:ProgramFiles\ffmpeg\bin\ffmpeg.exe", "$env:USERPROFILE\scoop\shims\ffmpeg.exe", "$env:ProgramData\chocolatey\bin\ffmpeg.exe")) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    $wg = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
    if (Test-Path -LiteralPath $wg) {
        $hit = Get-ChildItem -LiteralPath $wg -Directory -Filter '*FFmpeg*' -ErrorAction SilentlyContinue | ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Filter 'ffmpeg.exe' -Recurse -ErrorAction SilentlyContinue } | Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    foreach ($d in [IO.DriveInfo]::GetDrives()) {
        if ($d.DriveType -ne 'Fixed' -or -not $d.IsReady) { continue }
        $root = Join-Path $d.RootDirectory.FullName 'Programs'
        if (-not (Test-Path -LiteralPath $root)) { continue }
        foreach ($sub in @(Get-ChildItem -LiteralPath $root -Directory -Filter '*ffmpeg*' -ErrorAction SilentlyContinue)) {
            foreach ($p in @((Join-Path $sub.FullName 'ffmpeg.exe'), (Join-Path $sub.FullName 'bin\ffmpeg.exe'))) { if (Test-Path -LiteralPath $p) { return $p } }
            $deep = Get-ChildItem -LiteralPath $sub.FullName -Filter 'ffmpeg.exe' -Recurse -Depth 3 -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($deep) { return $deep.FullName }
        }
    }
    return $null
}

function Get-LanAddress {
    <# This PC's IPv4 addresses on the home network: the one with a gateway (the router) first. #>
    $list = New-Object System.Collections.ArrayList
    foreach ($nic in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($nic.OperationalStatus -ne 'Up' -or $nic.NetworkInterfaceType -in 'Loopback', 'Tunnel') { continue }
        $p = $nic.GetIPProperties()
        $gw = @($p.GatewayAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' -and $_.Address.ToString() -ne '0.0.0.0' }).Count -gt 0
        foreach ($u in $p.UnicastAddresses) {
            if ($u.Address.AddressFamily -ne 'InterNetwork') { continue }
            if (-not [HomeRadio.RadioEngine]::IsHomeNetwork($u.Address) -or $u.Address.ToString().StartsWith('169.254.')) { continue }
            [void]$list.Add([pscustomobject]@{ Address = $u.Address.ToString(); Name = $nic.Name; Gateway = $gw })
        }
    }
    return @($list | Sort-Object @{ Expression = { -not $_.Gateway } }, Name)
}

# ---------------------------------------------------------------------------
#  Look: Light, Dark or System (follow Windows, the default), used from the next start.
#  The colour is $script:AccentColour at the top; there is no colour setting.
# ---------------------------------------------------------------------------
$script:Settings = Get-AppSetting
$script:StartLook = $script:Settings.Look
function Test-DarkLook {
    switch ($script:Settings.Look) {
        'Dark' { return $true }
        'Light' { return $false }
        default {
            try { return ([int](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) }
            catch { return $false }  # no Windows look setting saved: use the light look
        }
    }
}
$script:Dark = Test-DarkLook
if ($env:HRS_LOOK -eq 'Dark') { $script:Dark = $true } elseif ($env:HRS_LOOK -eq 'Light') { $script:Dark = $false }   # only for screenshots
function Get-Mix([string]$A, [string]$B, [double]$Part) {
    <# Colour A mixed with colour B: Part 0 is all B, 1 is all A. #>
    $ca = [Windows.Media.ColorConverter]::ConvertFromString($A); $cb = [Windows.Media.ColorConverter]::ConvertFromString($B)
    $m = { param($x, $y) [byte][Math]::Round($x * $Part + $y * (1 - $Part)) }
    return '#{0:X2}{1:X2}{2:X2}' -f (& $m $ca.R $cb.R), (& $m $ca.G $cb.G), (& $m $ca.B $cb.B)
}
$script:Palette = if ($script:Dark) {
    @{ Page = '#111520'; Card = '#181D2A'; Line = '#2A3244'; ScrollThumb = '#2A3244'; Ink = '#E6EAF2'; Soft = '#9AA3B5'; AccentInk = '#FFFFFF'
       Field = '#0E121B'; Good = '#5CC79A'; Warn = '#E8A93E'; Bad = '#F07178'; Shade = '#0B0E15'
       Accent = $script:DarkAccent; Fill = $script:DarkFill
       Select = (Get-Mix $script:DarkFill '#181D2A' 0.7); Hover = (Get-Mix $script:DarkFill '#181D2A' 0.35); Band = (Get-Mix $script:DarkFill '#111520' 0.3) }
} else {
    @{ Page = '#F2F4F8'; Card = '#FFFFFF'; Line = '#D5DAE4'; ScrollThumb = '#828B9B'; Ink = '#161B26'; Soft = '#566073'; AccentInk = '#FFFFFF'
       Field = '#FFFFFF'; Good = '#1F7A4D'; Warn = '#9A5B00'; Bad = '#B3261E'; Shade = '#E3E7EF'
       Accent = $script:AccentColour; Fill = $script:FillColour
       Select = (Get-Mix $script:AccentColour '#FFFFFF' 0.16); Hover = (Get-Mix $script:AccentColour '#FFFFFF' 0.07); Band = (Get-Mix $script:AccentColour '#FFFFFF' 0.08) }
}
$script:Palette['OnAir'] = $script:OnAirColour
$script:BrushConv = New-Object Windows.Media.BrushConverter
function Get-Brush([string]$Key) { return $script:BrushConv.ConvertFromString($script:Palette[$Key]) }

function Set-TitleBar([Windows.Window]$Window) {
    <# A dark title bar in the dark look (Windows 10 20H1 and later; older Windows ignores it). #>
    if (-not $script:Dark) { return }
    try {
        if (-not ('HrsDwm' -as [type])) { Add-Type -Namespace '' -Name 'HrsDwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);' }
        $h = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $on = 1; [void][HrsDwm]::DwmSetWindowAttribute($h, 20, [ref]$on, 4)
    } catch { Write-Verbose 'no dark title bar' }
}

function Expand-Xaml([string]$Xaml) {
    <# Puts the look's colours into a window's XAML ({Page}, {Ink} ...) and the shared styles in place of STYLES. #>
    $Xaml = $Xaml.Replace('STYLES', $script:Styles)
    foreach ($k in $script:Palette.Keys) { $Xaml = $Xaml.Replace("{$k}", $script:Palette[$k]) }
    return $Xaml
}

function New-XamlWindow {
    param([Parameter(Mandatory)][string]$Xaml, [Windows.Window]$Owner)
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Expand-Xaml $Xaml))))
    if ($Owner) { $w.Owner = $Owner; $w.Icon = $Owner.Icon }
    elseif ($script:AppIcon) { $w.Icon = $script:AppIcon }
    $w.Add_SourceInitialized({ Set-TitleBar $this })
    return $w
}
$script:AppIcon = Get-AssetImage 'Home-Radio-Station.ico'

# Shared styles: rounded buttons (normal, accent and round), slim scroll bars (as the Home Launcher's),
# text boxes, tick boxes, round choice buttons, drop-down lists, list rows, menus, sliders and progress bars.
$script:Styles = @'
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Padding" Value="14,6"/><Setter Property="Margin" Value="0,0,8,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Background" Value="{Select}"/><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Accent" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="{Fill}"/><Setter Property="Foreground" Value="{AccentInk}"/><Setter Property="BorderBrush" Value="{Fill}"/><Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderThickness="0" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Opacity" Value="0.7"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Small" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="10,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="SmallAccent" TargetType="Button" BasedOn="{StaticResource Accent}">
      <Setter Property="Padding" Value="10,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="Round" TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Width" Value="40"/><Setter Property="Height" Value="40"/>
      <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="15"/><Setter Property="Margin" Value="3,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="Transparent" CornerRadius="20" RenderTransformOrigin="0.5,0.5"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Background" Value="{Select}"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.92" ScaleY="0.92"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BigRound" TargetType="Button" BasedOn="{StaticResource Round}">
      <Setter Property="Width" Value="52"/><Setter Property="Height" Value="52"/><Setter Property="FontSize" Value="20"/><Setter Property="Foreground" Value="{AccentInk}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{Fill}" CornerRadius="26" RenderTransformOrigin="0.5,0.5"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Opacity" Value="0.7"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.94" ScaleY="0.94"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BuThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Border x:Name="T" CornerRadius="4" Background="{ScrollThumb}"/>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="T" Property="Background" Value="{Soft}"/></Trigger>
          <Trigger Property="IsDragging" Value="True"><Setter TargetName="T" Property="Background" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BuPage" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Background" Value="Transparent"/>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Vertical">
          <Setter Property="Width" Value="12"/><Setter Property="MinWidth" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True" Width="6" HorizontalAlignment="Center" Margin="0,3">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageUpCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageDownCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Width" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
        <Trigger Property="Orientation" Value="Horizontal">
          <Setter Property="Height" Value="12"/><Setter Property="MinHeight" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" Height="6" VerticalAlignment="Center" Margin="3,0">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageLeftCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageRightCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Height" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style x:Key="SlFill" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Border Height="4" CornerRadius="2" Background="{Accent}"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="SlThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Ellipse x:Name="E" Width="14" Height="14" Fill="{Accent}" Stroke="{Card}" StrokeThickness="2"/>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="E" Property="Width" Value="16"/><Setter TargetName="E" Property="Height" Value="16"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="Slider">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="IsMoveToPointEnabled" Value="True"/><Setter Property="Focusable" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Slider">
        <Grid Height="20" Background="Transparent">
          <Border Height="4" CornerRadius="2" Background="{Line}" VerticalAlignment="Center"/>
          <Track x:Name="PART_Track">
            <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource SlFill}" Command="Slider.DecreaseLarge"/></Track.DecreaseRepeatButton>
            <Track.Thumb><Thumb Style="{StaticResource SlThumb}"/></Track.Thumb>
            <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="Slider.IncreaseLarge"/></Track.IncreaseRepeatButton>
          </Track>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ProgressBar">
      <Setter Property="Height" Value="4"/><Setter Property="Minimum" Value="0"/><Setter Property="Maximum" Value="100"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ProgressBar">
        <Grid>
          <Border x:Name="PART_Track" CornerRadius="2" Background="{Line}"/>
          <Border x:Name="PART_Indicator" CornerRadius="2" Background="{Accent}" HorizontalAlignment="Left"/>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="{Field}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="CaretBrush" Value="{Ink}"/><Setter Property="Padding" Value="8,0"/><Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ComboToggle" TargetType="ToggleButton">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ToggleButton">
        <Border x:Name="B" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6">
          <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,10,0"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Height" Value="32"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBox">
        <Grid>
          <ToggleButton Style="{StaticResource ComboToggle}" Focusable="False" ClickMode="Press"
                        IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"/>
          <ContentPresenter Content="{TemplateBinding SelectionBoxItem}" Margin="10,0,28,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
          <Popup IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
            <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4" Margin="0,4,0,0"
                    MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}">
              <ScrollViewer MaxHeight="420" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
            </Border>
          </Popup>
        </Grid>
        <ControlTemplate.Triggers><Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger></ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBoxItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="4"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ListBoxItem">
      <Setter Property="Padding" Value="0"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="6" Margin="0,0,0,2"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="RadioButton">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Margin" Value="0,8,0,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RadioButton">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Ring" Width="18" Height="18" CornerRadius="9" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <Ellipse x:Name="Dot" Width="8" Height="8" Fill="{AccentInk}" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Ring" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Ring" Property="Background" Value="{Fill}"/><Setter TargetName="Ring" Property="BorderBrush" Value="{Fill}"/>
            <Setter TargetName="Dot" Property="Visibility" Value="Visible"/>
          </Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Box" Width="18" Height="18" CornerRadius="4" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <TextBlock x:Name="Tick" Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="11" Foreground="{AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Box" Property="Background" Value="{Fill}"/><Setter TargetName="Box" Property="BorderBrush" Value="{Fill}"/>
            <Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
          </Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ContextMenu">
      <Setter Property="Background" Value="{Card}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ContextMenu">
        <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4"><StackPanel IsItemsHost="True"/></Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="MenuItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="MenuItem">
        <Border x:Name="Bd" Background="Transparent" CornerRadius="4" Padding="12,6"><ContentPresenter ContentSource="Header"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="Bd" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="Bd" Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="Separator">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Separator"><Border Height="1" Background="{Line}" Margin="6,4"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="8"/>
    </Style>
    <Style x:Key="Section" TargetType="TextBlock">
      <Setter Property="FontSize" Value="13"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Foreground" Value="{Accent}"/><Setter Property="Margin" Value="0,18,0,6"/>
    </Style>
    <Style TargetType="ToolTip">
      <Setter Property="Background" Value="{Card}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
    </Style>
'@

#region MESSAGES
# ---------------------------------------------------------------------------
#  Messages and questions in the app's own look (not Windows' grey MessageBox)
# ---------------------------------------------------------------------------
$script:MessageXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="520" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock x:Name="MsgText" TextWrapping="Wrap" LineHeight="21"/>
    <CheckBox x:Name="MsgCheck" Margin="0,16,0,0" Visibility="Collapsed"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="MsgYes" Style="{StaticResource Accent}" MinWidth="84" IsDefault="True"/>
      <Button x:Name="MsgNo" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@

function Show-AppMessage {
    <# A message, or a question (with -NoText: $true for the first button). #>
    param([Parameter(Mandatory)][string]$Text, [string]$Title = $script:AppName, [string]$YesText = 'OK', [string]$NoText, [string]$CheckText,
          [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    if (-not $Owner) { $w.WindowStartupLocation = 'CenterScreen' }
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText
    if ($NoText) { $no.Content = $NoText } else { $no.Visibility = 'Collapsed'; $yes.Margin = '0'; $yes.IsCancel = $true }
    $script:MsgAnswer = $false; $script:MsgChecked = $false
    $chk = $w.FindName('MsgCheck')
    if ($CheckText) { $chk.Content = $CheckText; $chk.Visibility = 'Visible' }
    $yes.Add_Click({ $script:MsgAnswer = $true; $script:MsgChecked = [bool]$chk.IsChecked; [Windows.Window]::GetWindow($this).Close() })
    $no.Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
    return $script:MsgAnswer
}
#endregion MESSAGES

#region ABOUT-BOX
# ---------------------------------------------------------------------------
#  About box (house style): logo, name, version, the one-line description,
#  the copyright and MIT licence, the repo link and where settings live.
# ---------------------------------------------------------------------------
$script:AboutXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="WidthAndHeight" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="13" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22" MaxWidth="500">
    <StackPanel Orientation="Horizontal">
      <Image x:Name="AboutLogo" Width="64" Height="64" Margin="0,0,16,0" RenderOptions.BitmapScalingMode="HighQuality"/>
      <StackPanel VerticalAlignment="Center">
        <TextBlock x:Name="AboutName" FontSize="20" FontWeight="SemiBold" TextWrapping="Wrap"/>
        <TextBlock x:Name="AboutVersion" Foreground="{Soft}"/>
      </StackPanel>
    </StackPanel>
    <TextBlock x:Name="AboutDescription" TextWrapping="Wrap" Margin="0,14,0,0"/>
    <TextBlock x:Name="AboutData" TextWrapping="Wrap" Margin="0,10,0,0" Foreground="{Soft}"/>
    <TextBlock Margin="0,10,0,0"><Hyperlink x:Name="AboutRepo" Foreground="{Accent}"><Run x:Name="AboutRepoText"/></Hyperlink></TextBlock>
    <TextBlock x:Name="AboutCopyright" Margin="0,4,0,0" Foreground="{Soft}"/>
    <TextBlock x:Name="AboutCredit" Margin="0,4,0,0" Foreground="{Soft}" TextWrapping="Wrap"/>
    <Button x:Name="AboutClose" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,16,0,0" IsDefault="True" IsCancel="True"/>
  </StackPanel>
</Window>
'@

function Show-About {
    param([Windows.Window]$Owner)
    $w = New-XamlWindow $script:AboutXaml $Owner
    $w.Title = "About $script:AppName"
    $w.FindName('AboutLogo').Source       = Get-AssetImage 'Home-Radio-Station.png'
    $w.FindName('AboutName').Text         = $script:AppName
    $w.FindName('AboutVersion').Text      = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text  = "$script:Description."
    $w.FindName('AboutData').Text         = "Your settings and stations: $script:DataDir"
    $w.FindName('AboutRepoText').Text     = $script:RepoUrl
    $w.FindName('AboutRepo').NavigateUri  = [Uri]$script:RepoUrl
    $w.FindName('AboutRepo').Add_RequestNavigate({ param($s, $e) Start-Process $e.Uri.AbsoluteUri; $e.Handled = $true })
    $w.FindName('AboutCopyright').Text    = "$script:Copyright  $script:Dot  MIT licence"
    $w.FindName('AboutCredit').Text       = 'Uses FFmpeg, if you have it, to even out the stream. Chromecast is a trademark of Google LLC.'
    $w.FindName('AboutClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}
#endregion ABOUT-BOX

# ---------------------------------------------------------------------------
#  Help
# ---------------------------------------------------------------------------
$script:HelpText = @'
=== Getting started
## What it does
Home Radio Station turns your own music into a radio station for your house. Your PC plays the songs as one live stream on your home network, and every phone, tablet, computer and TV that tunes in hears the same song at the same moment, like a real station. Nothing goes on the internet and nothing is paid for.
## Going on air
- Pick a station on the left and press Go on air. The bar at the top shows the song on air, how far through it is, the ON AIR light and how many are listening.
- Press Off air to stop. Closing the app takes the station off air too.
- Skip ends the song on air and plays the next one in Up next.

=== Listening
## On a phone, tablet or computer
While you're on air, the top right shows the station's address, such as http://192.168.1.20:8170. Type it into the web browser on a phone or another computer (Copy puts it on the clipboard so you can send it to yourself). A page opens with a big Play button, the song on air with its picture, and what's next. It keeps itself up to date.
## In a music app
Music apps that play internet radio (VLC, foobar2000, Winamp and the like) can tune in too: give them the stream, the same address with /stream.mp3 on the end (Copy stream link puts it on the clipboard). They show the song's name as it changes.
## On this PC
Listen here plays the station on this PC.
## On the TV
Cast to TV finds the Chromecasts on your network: TVs with Chromecast built in (such as Sony and Philips Android or Google TVs), Chromecast sticks and Google or Nest speakers.
- Pick one and press Play on it: the TV plays the station with its name and picture.
- Stop casting puts it back to its usual screen.
- If yours isn't listed, type its address (in the Google Home app: the device, Settings, Device information) and press Add.
- Look again searches the network for Chromecasts again.

=== Stations
## What a station is
A station is a name and the music it plays: one or more folders (with all the folders inside them) and playlists (.m3u or .m3u8). Shuffle plays them in a mixed-up order, without repeating a song until every song has played; with Shuffle off they play in order, folder by folder.
## Making and changing stations
- The first time, there are no stations: Choose a music folder... makes your first one from the folder you pick (the app never picks one for you).
- New station makes another (such as Christmas, Party or Dad's 60s): give it a name, then Add folder or Add playlist; Remove folder or playlist takes the picked one off the station (nothing is deleted).
- Edit changes the one picked; Remove takes it away (your music isn't touched).
- Click a station to change to it: the song on air finishes, then the new station's songs follow.
## Up next
Up next shows the songs coming. Phones show Up next too.
- Find a song (type part of a song, artist, album or file name; Clear empties the box) and press Add, or double-click it: it goes after any other songs added, ahead of the station's own choices, and is marked Added.
- The up arrow moves a song up; the cross takes it out.

=== Firewall
## If phones can't tune in
The station listens on port 8170 (Settings can change it). It doesn't need admin rights, but your firewall has to let the phones and the TV reach it. Home Radio Station never changes firewall settings itself.
- ESET: the first time you go on air ESET may ask whether to allow Windows PowerShell to accept connections: choose Allow. If it didn't ask, open ESET, Setup, Network protection, Firewall, Configure (the gear), Rules, Add: name it Home Radio Station, Direction In, Action Allow, Protocol TCP, Local port 8170, and in Remote, the Local subnet (your home network). Make sure your home network is a trusted (home or office) network in ESET's Network protection.
- Windows Firewall: when Windows asks whether to let Windows PowerShell on private networks, tick Private networks and press Allow. (Started from PowerShell 7, it asks about PowerShell 7 instead: allow that.)
- Other security programs work the same way: allow incoming TCP on port 8170 from your local network.
Then try the address on a phone again. The PC and the phone must be on the same network (not a guest Wi-Fi).
## Only your home network
The page and the stream only answer phones, computers and TVs on your home network (addresses such as 192.168.x.x or 10.x.x.x); anything else is turned away. Nobody needs a password, so don't forward the port on your router.

=== More
## FFmpeg (optional, but smoother)
If FFmpeg (a free program) is on this PC, Home Radio Station uses it to make every song the same kind of MP3 (192k, 44.1 kHz stereo) as it goes, so the stream is smooth for every player and FLAC, M4A, OGG, OPUS, WAV and WMA files can be on the station too.
- Without it, MP3 files are sent as they are (their tags are left out); most players are fine with that.
- It finds FFmpeg on its own (on the PATH, or where winget, scoop or Chocolatey put it, or in a Programs folder); Settings can point at it.
- To get it: winget install Gyan.FFmpeg.
## Settings
- The port (8170 unless something else uses it).
- Where FFmpeg is and whether to use it.
- Going on air when the app starts (tick Go on air when the app starts to put the picked station on air as soon as the app opens).
- The look: Light, Dark or the same as Windows (used from the next start).
- Settings stays open after Save; Close shuts it.
## Keyboard
- F1: this Help.
- Esc in the song box empties it. Enter in the song box adds the first song found.
## Where your settings are kept
Your settings and stations are kept on this PC in %APPDATA%\Home Radio Station (settings.json and stations.json). About shows the full path. Your music is only read, never changed or moved.
'@

function Show-Help {
    <# Help, one page per topic (buttons along the top). -Topic opens a page, such as More. #>
    param([string]$Topic = 'Getting started', $Owner = $script:Window)
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1100" Height="880" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14.5" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Margin="24,18,24,16">
    <WrapPanel x:Name="HelpTabs" DockPanel.Dock="Top" Margin="0,0,0,14"/>
    <Button x:Name="HelpClose" DockPanel.Dock="Bottom" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,14,0,0" IsCancel="True" IsDefault="True"/>
    <Border BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="0,10,0,0">
      <ScrollViewer x:Name="HelpScroll" VerticalScrollBarVisibility="Auto"><StackPanel x:Name="HelpHost" Margin="0,0,14,0" MaxWidth="880" HorizontalAlignment="Left"/></ScrollViewer>
    </Border>
  </DockPanel>
</Window>
'@
    $w = New-XamlWindow $x $Owner
    $w.Title = "$script:AppName Help"
    $pages = [ordered]@{}
    $name = ''
    foreach ($line in ($script:HelpText -split "`r?`n")) {
        if ($line -match '^=== (.+)$') { $name = $Matches[1]; $pages[$name] = New-Object System.Collections.Generic.List[string]; continue }
        if ($name) { $pages[$name].Add($line) }
    }
    $state = @{ Window = $w; Pages = $pages; Host = $w.FindName('HelpHost'); Scroll = $w.FindName('HelpScroll'); Tabs = $w.FindName('HelpTabs'); Buttons = @{} }
    $state.Show = {
        param($st, [string]$Page)
        $hostPanel = $st.Host
        $hostPanel.Children.Clear()
        foreach ($k in $st.Buttons.Keys) {
            $b = $st.Buttons[$k]
            if ($k -eq $Page) { $b.Style = $st.Window.FindResource('Accent') } else { $b.ClearValue([Windows.FrameworkElement]::StyleProperty) }
        }
        $title = New-Object Windows.Controls.TextBlock
        $title.Text = $Page; $title.FontSize = 22; $title.FontWeight = 'SemiBold'; $title.Margin = '0,0,0,4'
        [void]$hostPanel.Children.Add($title)
        foreach ($line in $st.Pages[$Page]) {
            if (-not $line.Trim()) { continue }
            $tb = New-Object Windows.Controls.TextBlock
            $tb.TextWrapping = 'Wrap'; $tb.LineHeight = 22
            if ($line -match '^## (.+)$') {
                $tb.Text = $Matches[1]; $tb.FontWeight = 'SemiBold'; $tb.FontSize = 16; $tb.Foreground = Get-Brush 'Accent'; $tb.Margin = '0,16,0,6'
                [void]$hostPanel.Children.Add($tb); continue
            }
            $mark = ''
            if ($line -match '^(\d+)\. (.+)$') { $mark = "$($Matches[1])."; $line = $Matches[2] }
            elseif ($line -match '^- (.+)$') { $mark = [string][char]0x2022; $line = $Matches[1] }
            if ($mark) {
                $row = New-Object Windows.Controls.DockPanel
                $row.Margin = '6,2,0,4'
                $m = New-Object Windows.Controls.TextBlock
                $m.Text = $mark; $m.Width = 26; $m.Foreground = Get-Brush 'Accent'; $m.FontWeight = 'SemiBold'; $m.LineHeight = 22
                [Windows.Controls.DockPanel]::SetDock($m, 'Left')
                $tb.Text = $line
                [void]$row.Children.Add($m); [void]$row.Children.Add($tb)
                [void]$hostPanel.Children.Add($row); continue
            }
            $tb.Text = $line; $tb.Margin = '0,0,0,6'
            [void]$hostPanel.Children.Add($tb)
        }
        $st.Scroll.ScrollToTop()
    }
    foreach ($p in $pages.Keys) {
        $b = New-Object Windows.Controls.Button
        $b.Content = $p; $b.Margin = '0,0,8,8'; $b.MinWidth = 90; $b.Tag = @{ St = $state; Page = $p }
        $b.Add_Click({ & $this.Tag.St.Show $this.Tag.St $this.Tag.Page })
        $state.Buttons[$p] = $b
        [void]$state.Tabs.Children.Add($b)
    }
    if (-not $pages.Contains($Topic)) { $Topic = @($pages.Keys)[0] }
    & $state.Show $state $Topic
    $w.FindName('HelpClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}

#region PHONE-PAGE
# ---------------------------------------------------------------------------
#  The page phones open: big Play/Stop, the song on air, Up next. It asks /now
#  every few seconds. Colours: the app's own, light or dark as the phone is.
# ---------------------------------------------------------------------------
$script:PageTemplate = @'
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>__NAME__</title><link rel="icon" href="/logo.png"><link rel="apple-touch-icon" href="/logo.png"><meta name="theme-color" content="__ACCENT__">
<style>
:root{--top:__ACCENT__;--fill:__ACCENT__;--hi:__ACCENT__;--page:#f2f4f8;--card:#fff;--ink:#161b26;--soft:#566073;--line:#d5dae4}
@media (prefers-color-scheme:dark){:root{--fill:__DARKFILL__;--hi:__DARKACCENT__;--page:#111520;--card:#181d2a;--ink:#e6eaf2;--soft:#9aa3b5;--line:#2a3244}}
*{box-sizing:border-box}body{margin:0;font-family:system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;background:var(--page);color:var(--ink)}
header{background:var(--top);color:#fff;padding:14px 18px;display:flex;align-items:center;gap:12px}
header img{width:38px;height:38px;border-radius:9px}header .n{font-weight:600;font-size:18px}header .s{font-size:13px;opacity:.85}
.badge{margin-left:auto;background:__ONAIR__;color:#fff;font-weight:700;font-size:12px;letter-spacing:.08em;padding:5px 10px;border-radius:6px}
.badge.off{background:#6b7280}
main{max-width:520px;margin:0 auto;padding:18px}
.art{width:100%;aspect-ratio:1/1;border-radius:16px;background:var(--fill) center/cover no-repeat;box-shadow:0 6px 24px rgba(0,0,0,.2)}
h1{font-size:23px;margin:16px 0 3px;line-height:1.25}.by{color:var(--soft);margin:0}
.bar{height:5px;background:var(--line);border-radius:3px;margin:14px 0 5px;overflow:hidden}.bar i{display:block;height:100%;width:0;background:var(--hi)}
.times{display:flex;justify-content:space-between;font-size:12px;color:var(--soft)}
button.play{display:flex;align-items:center;justify-content:center;gap:12px;width:100%;margin:18px 0 6px;padding:18px;border:0;border-radius:16px;background:var(--fill);color:#fff;font-size:21px;font-weight:600;cursor:pointer}
button.play:active{opacity:.8}button.play svg{width:28px;height:28px;fill:#fff}
.note{font-size:13px;color:var(--soft);text-align:center;min-height:18px}
h2{font-size:13px;color:var(--hi);margin:24px 0 8px;text-transform:uppercase;letter-spacing:.07em}
ol{list-style:none;padding:0;margin:0;background:var(--card);border:1px solid var(--line);border-radius:12px}
li{padding:10px 14px;border-top:1px solid var(--line)}li:first-child{border-top:0}
li b{display:block;font-weight:600}li span{font-size:13px;color:var(--soft)}
footer{font-size:12px;color:var(--soft);text-align:center;margin:24px 0 10px;line-height:1.6;word-break:break-all}
</style></head><body>
<header><img src="/logo.png" alt=""><div><div class="n" id="st">__NAME__</div><div class="s" id="ls">Home Radio Station</div></div><div class="badge" id="badge">ON AIR</div></header>
<main>
<div class="art" id="art"></div>
<h1 id="t">Tuning in...</h1><p class="by" id="a"></p>
<div class="bar"><i id="pb"></i></div><div class="times"><span id="el">0:00</span><span id="du"></span></div>
<button class="play" id="play"><svg viewBox="0 0 24 24"><path id="ic" d="M8 5v14l11-7z"/></svg><span id="pl">Play</span></button>
<div class="note" id="note"></div>
<h2>Up next</h2><ol id="next"></ol>
<footer>Everyone listening hears the same song at the same time.<br>For a music app: <span id="url"></span></footer>
</main>
<audio id="au" preload="none"></audio>
<script>
var au=document.getElementById('au'),playing=false,d=null,got=Date.now(),lastArt=-1;
function $(i){return document.getElementById(i)}
function fmt(s){s=Math.max(0,Math.floor(s));var m=Math.floor(s/60),x=s%60;return m+':'+(x<10?'0':'')+x}
function esc(s){return String(s||'').replace(/[&<>"]/g,function(c){return{'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]})}
$('url').textContent=location.origin+'/stream.mp3';
function setBtn(){$('ic').setAttribute('d',playing?'M6 6h12v12H6z':'M8 5v14l11-7z');$('pl').textContent=playing?'Stop':'Play';}
$('play').onclick=function(){
 if(playing){au.pause();au.removeAttribute('src');au.load();playing=false;$('note').textContent='';}
 else{au.src='/stream.mp3?t='+Date.now();playing=true;$('note').textContent='Tuning in...';var p=au.play();
  if(p&&p.catch)p.catch(function(){playing=false;setBtn();$('note').textContent='Press Play again to start.';});}
 setBtn();};
au.addEventListener('playing',function(){$('note').textContent='';});
au.addEventListener('error',function(){if(playing){playing=false;setBtn();$('note').textContent='The station stopped. Press Play to tune in again.';}});
function show(){if(!d)return;var e=d.elapsed+(Date.now()-got)/1000;
 if(d.duration>0){e=Math.min(e,d.duration);$('pb').style.width=(100*e/d.duration)+'%';$('du').textContent=fmt(d.duration);}else{$('pb').style.width='0';$('du').textContent='';}
 $('el').textContent=fmt(e);}
function load(){fetch('/now',{cache:'no-store'}).then(function(r){return r.json()}).then(function(j){d=j;got=Date.now();
 $('st').textContent=j.station;document.title=j.station;$('badge').className='badge'+(j.onAir?'':' off');$('badge').textContent=j.onAir?'ON AIR':'OFF AIR';
 $('t').textContent=j.title||'Starting...';$('a').textContent=[j.artist,j.album].filter(Boolean).join(' \u00b7 ');
 $('ls').textContent=j.listeners==1?'1 listening':j.listeners+' listening';
 if(j.art!==lastArt){lastArt=j.art;$('art').style.backgroundImage='url(/art?v='+j.art+')';
  if('mediaSession' in navigator){try{navigator.mediaSession.metadata=new MediaMetadata({title:j.title,artist:j.artist,album:j.album||j.station,artwork:[{src:'/art?v='+j.art,sizes:'512x512'}]});}catch(x){}}}
 var h='';for(var i=0;i<j.upNext.length;i++){var u=j.upNext[i];h+='<li><b>'+esc(u.title)+'</b><span>'+esc(u.artist)+(u.requested?' \u00b7 added':'')+'</span></li>';}
 $('next').innerHTML=h||'<li><span>Nothing lined up yet.</span></li>';show();
}).catch(function(){$('badge').className='badge off';$('badge').textContent='OFF AIR';$('t').textContent="Can't reach the station";$('a').textContent='Is Home Radio Station on air on the PC?';});}
load();setInterval(load,4000);setInterval(show,1000);
</script></body></html>
'@

function Get-PageHtml([string]$Name) {
    $n = [Net.WebUtility]::HtmlEncode($Name)
    return $script:PageTemplate.Replace('__NAME__', $n).Replace('__ACCENT__', $script:AccentColour).Replace('__DARKFILL__', $script:DarkFill).Replace('__DARKACCENT__', $script:DarkAccent).Replace('__ONAIR__', $script:OnAirColour)
}
#endregion PHONE-PAGE

#region FORMS
# ---------------------------------------------------------------------------
#  A station: its name, its folders and playlists, and Shuffle.
# ---------------------------------------------------------------------------
$script:StationXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="680" SizeToContent="Height" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,8,22,16">
    <TextBlock Text="Name" Style="{StaticResource Section}"/>
    <DockPanel>
      <Button x:Name="EdNameClear" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Empty the box"/>
      <TextBox x:Name="EdName" Height="32" MaxLength="60" ToolTip="What phones and the TV show, such as Christmas or Party"/>
    </DockPanel>
    <TextBlock Text="Its music: folders and playlists" Style="{StaticResource Section}"/>
    <Border Style="{StaticResource Card}" Height="190">
      <Grid>
        <ListBox x:Name="EdSources" BorderThickness="0" Background="Transparent" Padding="4" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
          <ListBox.ItemTemplate><DataTemplate>
            <DockPanel>
              <TextBlock DockPanel.Dock="Left" Text="{Binding Glyph}" FontFamily="Segoe MDL2 Assets" Foreground="{Accent}" VerticalAlignment="Center" Margin="0,1,10,0"/>
              <TextBlock Text="{Binding Path}" TextTrimming="CharacterEllipsis" ToolTip="{Binding Path}"/>
            </DockPanel>
          </DataTemplate></ListBox.ItemTemplate>
        </ListBox>
        <TextBlock x:Name="EdEmpty" Text="Add a folder of music or a playlist." Foreground="{Soft}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
      </Grid>
    </Border>
    <WrapPanel Margin="0,8,0,0">
      <Button x:Name="EdAddFolder" Content="Add folder" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="All the music in a folder and the folders inside it"/>
      <Button x:Name="EdAddList" Content="Add playlist" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="The songs in an .m3u or .m3u8 playlist"/>
      <Button x:Name="EdRemove" Content="Remove folder or playlist" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="Take the picked one off this station (nothing is deleted)"/>
    </WrapPanel>
    <CheckBox x:Name="EdShuffle" Content="Shuffle (a mixed-up order; no song plays twice until they all have)" Margin="0,10,0,0"/>
    <DockPanel Margin="0,20,0,0">
      <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
        <Button x:Name="EdSave" Content="Save" Style="{StaticResource Accent}" MinWidth="90" IsDefault="True"/>
        <Button x:Name="EdCancel" Content="Cancel" MinWidth="90" Margin="0" IsCancel="True"/>
      </StackPanel>
      <TextBlock x:Name="EdMessage" VerticalAlignment="Center" TextWrapping="Wrap" Margin="0,0,12,0"/>
    </DockPanel>
  </StackPanel>
</Window>
'@

function Show-StationEditor {
    <# New station (Index -1) or change one. True when saved. #>
    param([int]$Index = -1)
    $w = New-XamlWindow $script:StationXaml $script:Window
    $w.Title = if ($Index -ge 0) { 'Edit station' } else { 'New station' }
    $f = @{}
    foreach ($n in 'EdName', 'EdNameClear', 'EdSources', 'EdEmpty', 'EdAddFolder', 'EdAddList', 'EdRemove', 'EdShuffle', 'EdSave', 'EdCancel', 'EdMessage') { $f[$n] = $w.FindName($n) }
    $items = New-Object Collections.ObjectModel.ObservableCollection[object]
    $addItem = { param([string]$Path) [void]$items.Add([HomeRadio.SourceRow]@{ Path = $Path; Glyph = $(if ($Path -match '\.m3u8?$') { [string][char]0xE8FD } else { [string][char]0xE8B7 }) }) }
    if ($Index -ge 0) {
        $st = $script:Stations[$Index]
        $f.EdName.Text = $st.Name
        foreach ($p in @($st.Sources)) { & $addItem $p }
        $f.EdShuffle.IsChecked = [bool]$st.Shuffle
    } else { $f.EdShuffle.IsChecked = $true }
    $f.EdSources.ItemsSource = $items
    $say = { param([string]$Text, [string]$Tone = 'Bad') $f.EdMessage.Foreground = Get-Brush $Tone; $f.EdMessage.Text = $Text }
    $state = {
        $f.EdEmpty.Visibility = if ($items.Count) { 'Collapsed' } else { 'Visible' }
        $f.EdRemove.IsEnabled = [bool]$f.EdSources.SelectedItem
        $f.EdNameClear.IsEnabled = [bool]$f.EdName.Text
    }
    & $state
    $f.EdName.Add_TextChanged({ & $state; $f.EdMessage.Text = '' })
    $f.EdNameClear.Add_Click({ $f.EdName.Clear(); [void]$f.EdName.Focus() })
    $f.EdSources.Add_SelectionChanged({ & $state })
    $has = { param([string]$P) foreach ($i in $items) { if ($i.Path -eq $P) { return $true } }; return $false }
    $f.EdAddFolder.Add_Click({
            $dlg = New-Object HomeTools.FolderDialog
            $dlg.Description = 'Pick a folder of music for this station'
            if ($items.Count) { $dlg.SelectedPath = $items[$items.Count - 1].Path }
            if ($dlg.ShowDialog($w) -eq 'OK' -and $dlg.SelectedPath) {
                if (& $has $dlg.SelectedPath) { & $say 'That folder is on this station already.' 'Warn'; return }
                & $addItem $dlg.SelectedPath; & $state; $f.EdMessage.Text = ''
            }
        })
    $f.EdAddList.Add_Click({
            $dlg = New-Object Microsoft.Win32.OpenFileDialog
            $dlg.Title = 'Pick a playlist for this station'
            $dlg.Filter = 'Playlists (*.m3u;*.m3u8)|*.m3u;*.m3u8'
            $dlg.Multiselect = $true
            if ($dlg.ShowDialog($w)) {
                foreach ($p in $dlg.FileNames) { if (-not (& $has $p)) { & $addItem $p } }
                & $state; $f.EdMessage.Text = ''
            }
        })
    $f.EdRemove.Add_Click({ $sel = $f.EdSources.SelectedItem; if ($sel) { [void]$items.Remove($sel); & $state } })
    $f.EdCancel.Add_Click({ $w.Close() })
    $script:EditorSaved = $false
    $f.EdSave.Add_Click({
            $name = $f.EdName.Text.Trim()
            if (-not $name) { & $say 'Give the station a name.'; return }
            for ($i = 0; $i -lt $script:Stations.Count; $i++) {
                if ($i -ne $Index -and $script:Stations[$i].Name -eq $name) { & $say 'Another station has that name.'; return }
            }
            if (-not $items.Count) { & $say 'Add a folder or a playlist.'; return }
            $obj = [pscustomobject]@{ Name = $name; Sources = @($items | ForEach-Object { $_.Path }); Shuffle = [bool]$f.EdShuffle.IsChecked }
            if ($Index -ge 0) { $script:Stations[$Index] = $obj } else { [void]$script:Stations.Add($obj) }
            Save-Station
            $script:EditorSaved = $true
            $w.Close()
        })
    [void]$w.ShowDialog()
    return $script:EditorSaved
}

# ---------------------------------------------------------------------------
#  Settings: stays open after Save (house rule); Cancel becomes Close.
# ---------------------------------------------------------------------------
$script:SettingsXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="680" SizeToContent="Height" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,8,22,16">
    <TextBlock Text="The station's port" Style="{StaticResource Section}"/>
    <DockPanel>
      <Button x:Name="StPortClear" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Empty the box (back to 8170)"/>
      <TextBox x:Name="StPort" Height="32" Width="120" HorizontalAlignment="Left" MaxLength="5"/>
    </DockPanel>
    <TextBlock Text="Phones open http://&lt;this PC&gt;:&lt;port&gt;. 8170 is fine unless something else uses it. Your firewall must let the port in: see Help." Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="0,6,0,0"/>
    <TextBlock Text="FFmpeg" Style="{StaticResource Section}"/>
    <DockPanel>
      <Button x:Name="StFfBrowse" DockPanel.Dock="Right" Content="Browse" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Pick ffmpeg.exe"/>
      <Button x:Name="StFfClear" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Empty the box (look for FFmpeg by itself)"/>
      <TextBox x:Name="StFf" Height="32"/>
    </DockPanel>
    <TextBlock x:Name="StFfInfo" Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="0,6,0,0"/>
    <CheckBox x:Name="StUseFf" Content="Use FFmpeg to make every song the same kind of MP3 (smoother, and plays FLAC, M4A and more)" Margin="0,10,0,0"/>
    <TextBlock Text="Starting" Style="{StaticResource Section}"/>
    <CheckBox x:Name="StOnAir" Content="Go on air when the app starts"/>
    <TextBlock Text="Look" Style="{StaticResource Section}"/>
    <StackPanel Orientation="Horizontal">
      <RadioButton x:Name="StLight" Content="Light" GroupName="Look" Margin="0,4,22,0"/>
      <RadioButton x:Name="StDark" Content="Dark" GroupName="Look" Margin="0,4,22,0"/>
      <RadioButton x:Name="StSystem" Content="The same as Windows" GroupName="Look" Margin="0,4,0,0"/>
    </StackPanel>
    <TextBlock Text="The look is used the next time the app starts." Foreground="{Soft}" FontSize="12" Margin="0,10,0,0"/>
    <DockPanel Margin="0,20,0,0">
      <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
        <Button x:Name="BtnSave" Content="Save" Style="{StaticResource Accent}" MinWidth="90" IsDefault="True"/>
        <Button x:Name="BtnCancel" Content="Cancel" MinWidth="90" Margin="0" IsCancel="True"/>
      </StackPanel>
      <TextBlock x:Name="StMessage" VerticalAlignment="Center" TextWrapping="Wrap" Margin="0,0,12,0"/>
    </DockPanel>
  </StackPanel>
</Window>
'@

function Show-Settings {
    $w = New-XamlWindow $script:SettingsXaml $script:Window
    $w.Title = 'Settings'
    $f = @{}
    foreach ($n in 'StPort', 'StPortClear', 'StFf', 'StFfClear', 'StFfBrowse', 'StFfInfo', 'StUseFf', 'StOnAir', 'StLight', 'StDark', 'StSystem', 'StMessage', 'BtnSave', 'BtnCancel') { $f[$n] = $w.FindName($n) }
    $f.StPort.Text = [string]$script:Settings.Port
    $f.StFf.Text = [string]$script:Settings.FFmpeg
    $f.StUseFf.IsChecked = [bool]$script:Settings.UseFFmpeg
    $f.StOnAir.IsChecked = [bool]$script:Settings.StartOnAir
    switch ($script:Settings.Look) { 'Dark' { $f.StDark.IsChecked = $true } 'Light' { $f.StLight.IsChecked = $true } default { $f.StSystem.IsChecked = $true } }
    $say = { param([string]$Text, [string]$Tone = 'Good') $f.StMessage.Foreground = Get-Brush $Tone; $f.StMessage.Text = $Text }
    $info = {
        $t = $f.StFf.Text.Trim().Trim('"')
        $f.StFfClear.IsEnabled = [bool]$f.StFf.Text
        $f.StPortClear.IsEnabled = [bool]$f.StPort.Text
        if ($t) {
            if (Test-Path -LiteralPath $t -PathType Leaf) { $f.StFfInfo.Foreground = Get-Brush 'Soft'; $f.StFfInfo.Text = 'This FFmpeg is used.' }
            else { $f.StFfInfo.Foreground = Get-Brush 'Bad'; $f.StFfInfo.Text = "There's no file there: pick ffmpeg.exe with Browse." }
        } else {
            $found = Find-FFmpeg
            if ($found) { $f.StFfInfo.Foreground = Get-Brush 'Soft'; $f.StFfInfo.Text = "Empty, so it looks for FFmpeg by itself. Found: $found" }
            else { $f.StFfInfo.Foreground = Get-Brush 'Warn'; $f.StFfInfo.Text = "FFmpeg wasn't found, so MP3 files are sent as they are. It's free: winget install Gyan.FFmpeg (then start the app again)." }
        }
    }
    & $info
    $f.StFf.Add_TextChanged({ & $info; $f.StMessage.Text = '' })
    $f.StPort.Add_TextChanged({ & $info; $f.StMessage.Text = '' })
    $f.StPortClear.Add_Click({ $f.StPort.Clear(); [void]$f.StPort.Focus() })
    $f.StFfClear.Add_Click({ $f.StFf.Clear(); [void]$f.StFf.Focus() })
    $f.StFfBrowse.Add_Click({
            $dlg = New-Object Microsoft.Win32.OpenFileDialog
            $dlg.Title = 'Find ffmpeg.exe'
            $dlg.Filter = 'ffmpeg.exe|ffmpeg.exe|Programs (*.exe)|*.exe'
            if ($dlg.ShowDialog($w)) { $f.StFf.Text = $dlg.FileName }
        })
    foreach ($c in $f.StUseFf, $f.StOnAir, $f.StLight, $f.StDark, $f.StSystem) { $c.Add_Click({ $f.StMessage.Text = '' }) }
    $f.BtnCancel.Add_Click({ $w.Close() })
    $f.BtnSave.Add_Click({
            Invoke-Safely {
                $pt = $f.StPort.Text.Trim()
                $port = $script:DefaultPort
                if ($pt -and (-not [int]::TryParse($pt, [ref]$port) -or $port -lt 1024 -or $port -gt 65535)) { & $say 'The port must be a number from 1024 to 65535.' 'Bad'; return }
                $ff = $f.StFf.Text.Trim().Trim('"')
                if ($ff -and -not (Test-Path -LiteralPath $ff -PathType Leaf)) { & $say "FFmpeg isn't at that path." 'Bad'; return }
                $oldPort = $script:Settings.Port
                $oldFf = "$($script:Settings.FFmpeg)|$($script:Settings.UseFFmpeg)"
                $script:Settings.Port = $port
                $script:Settings.FFmpeg = $ff
                $script:Settings.UseFFmpeg = [bool]$f.StUseFf.IsChecked
                $script:Settings.StartOnAir = [bool]$f.StOnAir.IsChecked
                $script:Settings.Look = if ($f.StDark.IsChecked) { 'Dark' } elseif ($f.StLight.IsChecked) { 'Light' } else { 'System' }
                Save-AppSetting
                $msg = 'Saved.'
                if ($oldFf -ne "$($script:Settings.FFmpeg)|$($script:Settings.UseFFmpeg)") { Set-FFmpeg; Start-Station -Quiet; $msg += ' FFmpeg is used from the next song.' }
                if ($port -ne $oldPort -and $script:Engine.OnAir) { $msg += ' The new port is used the next time you go on air.' }
                if ($script:Settings.Look -ne $script:StartLook) { $msg += ' The new look is used the next time the app starts.' }
                & $say $msg
                $f.BtnCancel.Content = 'Close'
                Update-Summary
                Update-AirUi
            }
        })
    [void]$w.ShowDialog()
}

# ---------------------------------------------------------------------------
#  Cast to TV: find the Chromecasts, play the station on one, stop it.
# ---------------------------------------------------------------------------
$script:CastXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="600" SizeToContent="Height" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,8,22,16">
    <TextBlock Text="TVs and speakers on your network" Style="{StaticResource Section}"/>
    <Border Style="{StaticResource Card}" Height="210">
      <Grid>
        <ListBox x:Name="CsList" BorderThickness="0" Background="Transparent" Padding="4" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
          <ListBox.ItemTemplate><DataTemplate>
            <DockPanel>
              <TextBlock DockPanel.Dock="Left" Text="&#xEC15;" FontFamily="Segoe MDL2 Assets" FontSize="18" Foreground="{Accent}" VerticalAlignment="Center" Margin="0,0,12,0"/>
              <StackPanel>
                <TextBlock Text="{Binding Name}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
                <TextBlock Text="{Binding Line}" Foreground="{Soft}" FontSize="12.5" TextTrimming="CharacterEllipsis"/>
              </StackPanel>
            </DockPanel>
          </DataTemplate></ListBox.ItemTemplate>
        </ListBox>
        <TextBlock x:Name="CsEmpty" Foreground="{Soft}" HorizontalAlignment="Center" VerticalAlignment="Center" TextWrapping="Wrap" TextAlignment="Center" Margin="20"/>
      </Grid>
    </Border>
    <DockPanel Margin="0,10,0,0">
      <TextBlock DockPanel.Dock="Left" Text="Not listed? Its address:" Foreground="{Soft}" FontSize="12.5" VerticalAlignment="Center" Margin="0,0,8,0"/>
      <Button x:Name="CsAdd" DockPanel.Dock="Right" Content="Add" Style="{StaticResource Small}" Margin="6,0,0,0"/>
      <Button x:Name="CsIpClear" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Empty the box"/>
      <TextBox x:Name="CsIp" Height="30" ToolTip="Its address on your network, such as 192.168.1.50 (in the Google Home app: the device, Settings, Device information)"/>
    </DockPanel>
    <TextBlock x:Name="CsStatus" TextWrapping="Wrap" Margin="0,14,0,0" Foreground="{Soft}"/>
    <DockPanel Margin="0,18,0,0">
      <Button x:Name="CsSearch" DockPanel.Dock="Left" Content="Look again" Style="{StaticResource Small}"/>
      <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" HorizontalAlignment="Right">
        <Button x:Name="CsPlay" Content="Play on it" Style="{StaticResource Accent}" MinWidth="100" IsDefault="True"/>
        <Button x:Name="CsStop" Content="Stop casting" MinWidth="100"/>
        <Button x:Name="CsClose" Content="Close" MinWidth="90" Margin="0" IsCancel="True"/>
      </StackPanel>
    </DockPanel>
  </StackPanel>
</Window>
'@

function Show-Cast {
    $w = New-XamlWindow $script:CastXaml $script:Window
    $w.Title = 'Cast to TV'
    $c = @{}
    foreach ($n in 'CsList', 'CsEmpty', 'CsIp', 'CsIpClear', 'CsAdd', 'CsStatus', 'CsSearch', 'CsPlay', 'CsStop', 'CsClose') { $c[$n] = $w.FindName($n) }
    $devices = New-Object Collections.ObjectModel.ObservableCollection[object]
    $c.CsList.ItemsSource = $devices
    $addDev = {
        param([string]$Ip, [int]$Port, [string]$Name, [string]$Model)
        foreach ($d in $devices) { if ($d.Address -eq $Ip -and $d.Port -eq $Port) { if ($Model -and -not $d.Model) { $d.Model = $Model; $d.Name = $Name }; return $d } }
        $d = New-Object HomeRadio.CastDevice
        $d.Address = $Ip; $d.Port = $Port; $d.Name = $Name; $d.Model = $Model
        [void]$devices.Add($d)
        return $d
    }
    if ($script:Settings.CastIp) { $c.CsList.SelectedItem = & $addDev $script:Settings.CastIp ([int]$script:Settings.CastPort) $(if ($script:Settings.CastName) { $script:Settings.CastName } else { $script:Settings.CastIp }) 'Used last time' }
    $look = {
        [HomeRadio.CastClient]::BeginDiscover(3000)
        $c.CsEmpty.Text = 'Looking for TVs and speakers...'
        $c.CsSearch.IsEnabled = $false
    }
    $state = {
        $c.CsEmpty.Visibility = if ($devices.Count) { 'Collapsed' } else { 'Visible' }
        $busy = [HomeRadio.CastClient]::Busy
        $c.CsPlay.IsEnabled = [bool]$c.CsList.SelectedItem -and -not $busy
        $c.CsStop.IsEnabled = [HomeRadio.CastClient]::Status -in 'Casting', 'Connecting' -and -not $busy
        $c.CsIpClear.IsEnabled = [bool]$c.CsIp.Text
        $st = [HomeRadio.CastClient]::Status
        if ([HomeRadio.CastClient]::LastError) { $c.CsStatus.Foreground = Get-Brush 'Bad'; $c.CsStatus.Text = [HomeRadio.CastClient]::LastError }
        elseif ($busy) { $c.CsStatus.Foreground = Get-Brush 'Soft'; $c.CsStatus.Text = "Starting the station on $([HomeRadio.CastClient]::DeviceName)..." }
        elseif ($st -eq 'Casting') { $c.CsStatus.Foreground = Get-Brush 'Good'; $c.CsStatus.Text = "Playing on $([HomeRadio.CastClient]::DeviceName)." }
        elseif (-not $script:Engine.OnAir) { $c.CsStatus.Foreground = Get-Brush 'Soft'; $c.CsStatus.Text = 'Go on air first: Play on it starts the station on the TV.' }
        else { $c.CsStatus.Foreground = Get-Brush 'Soft'; $c.CsStatus.Text = 'Pick a TV or speaker and press Play on it.' }
    }
    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(300)
    $timer.Add_Tick({
            try {
                if (-not $c.CsSearch.IsEnabled -and -not [HomeRadio.CastClient]::Searching) {
                    $found = @([HomeRadio.CastClient]::Found)
                    foreach ($d in $found) { [void](& $addDev $d.Address $d.Port $d.Name $d.Model) }
                    $c.CsSearch.IsEnabled = $true
                    $c.CsEmpty.Text = "None found. The TV must be on and on the same network as this PC; or type its address below."
                    if (-not $c.CsList.SelectedItem -and $devices.Count) { $c.CsList.SelectedIndex = 0 }
                    $c.CsList.Items.Refresh()
                }
                & $state
            } catch { Write-AppLog "Cast window: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)" }
        })
    $c.CsList.Add_SelectionChanged({ & $state })
    $c.CsIp.Add_TextChanged({ & $state; $c.CsIp.ClearValue([Windows.Controls.Control]::BorderBrushProperty) })
    $c.CsIpClear.Add_Click({ $c.CsIp.Clear(); [void]$c.CsIp.Focus() })
    $c.CsAdd.Add_Click({
            $ip = $c.CsIp.Text.Trim()
            $a = $null
            if (-not [Net.IPAddress]::TryParse($ip, [ref]$a)) { $c.CsIp.BorderBrush = Get-Brush 'Bad'; return }
            $c.CsList.SelectedItem = & $addDev $ip 8009 $ip 'Typed in'
            $c.CsIp.Text = ''
        })
    $c.CsSearch.Add_Click({ & $look })
    $c.CsPlay.Add_Click({
            $d = $c.CsList.SelectedItem
            if (-not $d) { return }
            if (-not $script:Engine.OnAir) {
                if (-not (Show-AppMessage "The station is off air. Go on air and play it on $($d.Name)?" -Title 'Cast to TV' -YesText 'Go on air' -NoText 'Cancel' -Owner $w)) { return }
                Invoke-Safely { Start-OnAir }
                if (-not $script:Engine.OnAir) { return }
            }
            $ip = Get-StationIp
            if ($ip -eq '127.0.0.1') { Show-AppMessage "This PC isn't on a home network, so the TV can't reach the station." -Owner $w | Out-Null; return }
            $base = "http://$($ip):$($script:Engine.Port)"
            [HomeRadio.CastClient]::BeginCast($d.Name, $d.Address, $d.Port, "$base/stream.mp3", $script:Engine.StationName, $script:AppName, "$base/logo.png")
            $script:Settings.CastIp = $d.Address; $script:Settings.CastPort = $d.Port; $script:Settings.CastName = $d.Name
            Save-AppSetting
            Write-AppLog "Casting to $($d.Name) ($($d.Address)): $base/stream.mp3"
            & $state
        })
    $c.CsStop.Add_Click({ [HomeRadio.CastClient]::StopCasting(); & $state; Set-Status 'Stopped casting.' })
    $c.CsClose.Add_Click({ $w.Close() })
    $w.Add_Closed({ $timer.Stop() })
    & $look
    & $state
    $timer.Start()
    if ($env:HRS_CAST_TEST) { $w.Add_ContentRendered({ . $env:HRS_CAST_TEST }) }
    try { [void]$w.ShowDialog() } finally { $timer.Stop() }
}
#endregion FORMS

#region SCREEN
# ---------------------------------------------------------------------------
#  Main window: what's on air, the stations, Up next and finding songs
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1520" Height="1010" MinWidth="1200" MinHeight="760" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI" FontSize="14" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
    <Style x:Key="RowItem" TargetType="ListBoxItem">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="12,8,6,8"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="StationItem" TargetType="ListBoxItem">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" CornerRadius="8" Padding="10,9" Margin="0,0,0,3"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
  </Window.Resources>
  <DockPanel x:Name="Root" Background="{Page}">
    <!-- Top: name and the main buttons -->
    <Border DockPanel.Dock="Top" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="18,12">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnAir" Style="{StaticResource Accent}" MinWidth="150" ToolTip="Start or stop the station">
            <StackPanel Orientation="Horizontal"><TextBlock x:Name="TxtAirGlyph" Text="&#xE768;" FontFamily="Segoe MDL2 Assets" FontSize="12" VerticalAlignment="Center" Margin="0,1,8,0"/><TextBlock x:Name="TxtAir" Text="Go on air"/></StackPanel>
          </Button>
          <Button x:Name="BtnListen" ToolTip="Play the station on this PC">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE767;" FontFamily="Segoe MDL2 Assets" FontSize="12" VerticalAlignment="Center" Margin="0,1,8,0"/><TextBlock x:Name="TxtListen" Text="Listen here"/></StackPanel>
          </Button>
          <Button x:Name="BtnCast" Margin="0" ToolTip="Play the station on a TV or speaker with Chromecast">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xEC15;" FontFamily="Segoe MDL2 Assets" FontSize="12" VerticalAlignment="Center" Margin="0,1,8,0"/><TextBlock x:Name="TxtCast" Text="Cast to TV"/></StackPanel>
          </Button>
        </StackPanel>
        <StackPanel Orientation="Horizontal">
          <Image x:Name="ImgLogo" Width="36" Height="36" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
          <StackPanel VerticalAlignment="Center">
            <TextBlock Text="Home Radio Station" FontSize="20" FontWeight="SemiBold"/>
            <TextBlock x:Name="TxtSummary" Foreground="{Soft}" FontSize="12"/>
          </StackPanel>
        </StackPanel>
      </DockPanel>
    </Border>

    <!-- Bottom: status and buttons -->
    <Border DockPanel.Dock="Bottom" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="18,8">
      <DockPanel VerticalAlignment="Center">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnSettings" Content="Settings" Style="{StaticResource Small}"/>
          <Button x:Name="BtnHelp" Content="Help" Style="{StaticResource Small}" ToolTip="F1"/>
          <Button x:Name="BtnAbout" Content="About" Style="{StaticResource Small}" Margin="0"/>
        </StackPanel>
        <TextBlock x:Name="TxtStatus" VerticalAlignment="Center" TextTrimming="CharacterEllipsis" Foreground="{Soft}" Margin="0,0,16,0"/>
      </DockPanel>
    </Border>

    <!-- On air now -->
    <Border DockPanel.Dock="Top" Style="{StaticResource Card}" Margin="16,14,16,0" Padding="16">
      <Grid>
        <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="380"/></Grid.ColumnDefinitions>
        <Grid Width="132" Height="132" Margin="0,0,18,0" VerticalAlignment="Top">
          <Border CornerRadius="8" Background="{Fill}"><TextBlock Text="&#xE93E;" FontFamily="Segoe MDL2 Assets" FontSize="48" Foreground="{AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
          <Border CornerRadius="8" x:Name="NowCover" Visibility="Collapsed"><Border.Background><ImageBrush x:Name="NowCoverBrush" Stretch="UniformToFill"/></Border.Background></Border>
        </Grid>
        <StackPanel Grid.Column="1" VerticalAlignment="Center">
          <StackPanel Orientation="Horizontal">
            <Border x:Name="BdgAir" CornerRadius="5" Padding="9,2,9,3" Background="{Soft}" VerticalAlignment="Center">
              <TextBlock x:Name="TxtBadge" Text="OFF AIR" Foreground="#FFFFFF" FontSize="11.5" FontWeight="Bold"/>
            </Border>
            <TextBlock x:Name="TxtStation" Foreground="{Soft}" FontSize="13" VerticalAlignment="Center" Margin="10,0,0,0"/>
          </StackPanel>
          <TextBlock x:Name="TxtNowTitle" Text="Off air" FontSize="23" FontWeight="SemiBold" TextTrimming="CharacterEllipsis" Margin="0,8,0,0"/>
          <TextBlock x:Name="TxtNowArtist" Foreground="{Soft}" FontSize="14" TextTrimming="CharacterEllipsis" Margin="0,2,0,0" Text="Press Go on air to start the station"/>
          <DockPanel Margin="0,12,0,0">
            <Button x:Name="BtnSkip" DockPanel.Dock="Right" Style="{StaticResource Small}" Margin="14,0,0,0" ToolTip="End this song and play the next one">
              <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE893;" FontFamily="Segoe MDL2 Assets" FontSize="11" VerticalAlignment="Center" Margin="0,1,7,0"/><TextBlock Text="Skip"/></StackPanel>
            </Button>
            <TextBlock x:Name="TxtPos" DockPanel.Dock="Left" Width="46" Foreground="{Soft}" FontSize="12.5" VerticalAlignment="Center" Text="0:00"/>
            <TextBlock x:Name="TxtLen" DockPanel.Dock="Right" Width="46" TextAlignment="Right" Foreground="{Soft}" FontSize="12.5" VerticalAlignment="Center"/>
            <ProgressBar x:Name="PrgSong" Height="5" Margin="6,0" VerticalAlignment="Center"/>
          </DockPanel>
        </StackPanel>
        <Border Grid.Column="2" Background="{Band}" CornerRadius="8" Padding="14,12" Margin="18,0,0,0" VerticalAlignment="Center">
          <StackPanel>
            <TextBlock Text="On phones and computers" Foreground="{Accent}" FontSize="12.5" FontWeight="SemiBold"/>
            <TextBlock x:Name="TxtLink" FontSize="17" FontWeight="SemiBold" Margin="0,4,0,0" TextTrimming="CharacterEllipsis"/>
            <StackPanel Orientation="Horizontal" Margin="0,8,0,0">
              <Button x:Name="BtnCopy" Content="Copy" Style="{StaticResource Small}" ToolTip="Copy the address"/>
              <Button x:Name="BtnOpen" Content="Open" Style="{StaticResource Small}" ToolTip="Open the phone page on this PC"/>
              <Button x:Name="BtnCopyStream" Content="Copy stream link" Style="{StaticResource Small}" Margin="0" ToolTip="Copy the address music apps use (/stream.mp3)"/>
            </StackPanel>
            <StackPanel Orientation="Horizontal" Margin="0,10,0,0">
              <TextBlock Text="&#xE716;" FontFamily="Segoe MDL2 Assets" FontSize="13" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,1,8,0"/>
              <TextBlock x:Name="TxtListeners" Foreground="{Soft}" FontSize="13" Text="Nobody listening" VerticalAlignment="Center"/>
            </StackPanel>
            <TextBlock x:Name="TxtCasting" Foreground="{Good}" FontSize="12.5" Margin="0,4,0,0" TextTrimming="CharacterEllipsis" Visibility="Collapsed"/>
          </StackPanel>
        </Border>
      </Grid>
    </Border>

    <!-- Stations, Up next, Find a song -->
    <Grid Margin="16,14,16,14">
      <Grid.ColumnDefinitions><ColumnDefinition Width="300"/><ColumnDefinition Width="14"/><ColumnDefinition Width="*"/><ColumnDefinition Width="14"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
      <Border Style="{StaticResource Card}">
        <DockPanel Margin="12">
          <TextBlock DockPanel.Dock="Top" Text="Stations" FontSize="16" FontWeight="SemiBold" Margin="4,0,0,8"/>
          <WrapPanel DockPanel.Dock="Bottom" Margin="2,8,0,0">
            <Button x:Name="BtnNewStation" Content="New station" Style="{StaticResource SmallAccent}" Margin="0,0,6,0"/>
            <Button x:Name="BtnEditStation" Content="Edit" Style="{StaticResource Small}" Margin="0,0,6,0"/>
            <Button x:Name="BtnRemoveStation" Content="Remove" Style="{StaticResource Small}" Margin="0"/>
          </WrapPanel>
          <StackPanel x:Name="PnlNoStations" VerticalAlignment="Center" Margin="8,0,8,0" Visibility="Collapsed">
            <TextBlock Text="&#xE8D6;" FontFamily="Segoe MDL2 Assets" FontSize="34" Foreground="{Accent}" HorizontalAlignment="Center"/>
            <TextBlock Text="No stations yet" FontSize="16" FontWeight="SemiBold" HorizontalAlignment="Center" Margin="0,10,0,0"/>
            <TextBlock Text="Choose a folder of music to make your first station. Only the folders you pick are played." Foreground="{Soft}" TextWrapping="Wrap" TextAlignment="Center" Margin="0,6,0,14"/>
            <Button x:Name="BtnFirstFolder" Content="Choose a music folder..." Style="{StaticResource Accent}" HorizontalAlignment="Center" ToolTip="Pick a folder of music: it becomes your first station"/>
          </StackPanel>
          <ListBox x:Name="LstStations" BorderThickness="0" Background="Transparent" ItemContainerStyle="{StaticResource StationItem}" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
            <ListBox.ItemTemplate><DataTemplate>
              <DockPanel>
                <TextBlock DockPanel.Dock="Right" Text="&#xE995;" FontFamily="Segoe MDL2 Assets" Foreground="{Accent}" VerticalAlignment="Center" Visibility="{Binding PlayingVisibility}" ToolTip="On air"/>
                <StackPanel>
                  <TextBlock Text="{Binding Name}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
                  <TextBlock Text="{Binding Info}" Foreground="{Soft}" FontSize="12.5" TextTrimming="CharacterEllipsis" Margin="0,1,0,0"/>
                </StackPanel>
              </DockPanel>
            </DataTemplate></ListBox.ItemTemplate>
          </ListBox>
        </DockPanel>
      </Border>

      <Border Grid.Column="2" Style="{StaticResource Card}">
        <DockPanel Margin="12">
          <StackPanel DockPanel.Dock="Top" Margin="4,0,0,8">
            <TextBlock Text="Up next" FontSize="16" FontWeight="SemiBold"/>
            <TextBlock Text="Songs you add play first, then the station's own." Foreground="{Soft}" FontSize="12.5" Margin="0,2,0,0"/>
          </StackPanel>
          <Grid>
            <ListBox x:Name="LstNext" BorderThickness="0" Background="Transparent" ItemContainerStyle="{StaticResource RowItem}" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
              <ListBox.ItemTemplate><DataTemplate>
                <DockPanel>
                  <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
                    <Button Uid="Up" Style="{StaticResource Round}" Width="32" Height="32" FontSize="12" Content="&#xE74A;" ToolTip="Move up" Margin="2,0"/>
                    <Button Uid="Remove" Style="{StaticResource Round}" Width="32" Height="32" FontSize="11" Content="&#xE711;" ToolTip="Take it out of Up next" Margin="2,0"/>
                  </StackPanel>
                  <StackPanel VerticalAlignment="Center">
                    <DockPanel>
                      <Border DockPanel.Dock="Left" Background="{Fill}" CornerRadius="8" Padding="7,0,7,1" Margin="0,0,8,0" VerticalAlignment="Center" Visibility="{Binding RequestedVisibility}">
                        <TextBlock Text="Added" Foreground="{AccentInk}" FontSize="11" FontWeight="SemiBold"/>
                      </Border>
                      <TextBlock Text="{Binding Title}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
                    </DockPanel>
                    <TextBlock Text="{Binding Line}" Foreground="{Soft}" FontSize="12.5" TextTrimming="CharacterEllipsis" Margin="0,2,0,0"/>
                  </StackPanel>
                </DockPanel>
              </DataTemplate></ListBox.ItemTemplate>
            </ListBox>
            <TextBlock x:Name="TxtNextEmpty" Foreground="{Soft}" HorizontalAlignment="Center" VerticalAlignment="Center" TextWrapping="Wrap" TextAlignment="Center" Margin="20" Visibility="Collapsed"/>
          </Grid>
        </DockPanel>
      </Border>

      <Border Grid.Column="4" Style="{StaticResource Card}">
        <DockPanel Margin="12">
          <TextBlock DockPanel.Dock="Top" Text="Find a song" FontSize="16" FontWeight="SemiBold" Margin="4,0,0,8"/>
          <DockPanel DockPanel.Dock="Top" Margin="0,0,0,6">
            <Button x:Name="BtnClearFind" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" IsEnabled="False" ToolTip="Empty the box (Esc)"/>
            <Grid>
              <TextBox x:Name="TxtFind" Height="32" ToolTip="Part of a song, artist, album or file name"/>
              <StackPanel x:Name="TxtFindHint" Orientation="Horizontal" Margin="11,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False">
                <TextBlock Text="&#xE721;" FontFamily="Segoe MDL2 Assets" FontSize="12" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,1,8,0"/>
                <TextBlock Text="Song, artist or album" Foreground="{Soft}" VerticalAlignment="Center"/>
              </StackPanel>
            </Grid>
          </DockPanel>
          <TextBlock x:Name="TxtFindInfo" DockPanel.Dock="Top" Foreground="{Soft}" FontSize="12.5" Margin="4,0,0,6"/>
          <ListBox x:Name="LstFound" BorderThickness="0" Background="Transparent" ItemContainerStyle="{StaticResource RowItem}" ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                   VirtualizingPanel.IsVirtualizing="True" VirtualizingPanel.ScrollUnit="Pixel">
            <ListBox.ItemTemplate><DataTemplate>
              <DockPanel ToolTip="{Binding Path}">
                <Button DockPanel.Dock="Right" Uid="Add" Content="Add" Style="{StaticResource Small}" Margin="8,0,0,0" VerticalAlignment="Center" ToolTip="Put it in Up next"/>
                <StackPanel VerticalAlignment="Center">
                  <TextBlock Text="{Binding Title}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
                  <TextBlock Text="{Binding Line}" Foreground="{Soft}" FontSize="12.5" TextTrimming="CharacterEllipsis" Margin="0,2,0,0"/>
                </StackPanel>
              </DockPanel>
            </DataTemplate></ListBox.ItemTemplate>
          </ListBox>
        </DockPanel>
      </Border>
    </Grid>
  </DockPanel>
</Window>
'@

function Set-Status([string]$Text, [string]$Tone = 'Soft') {
    $ui = $script:UI
    if (-not $ui) { return }
    $ui.TxtStatus.Text = $Text
    $ui.TxtStatus.Foreground = Get-Brush $Tone
    $ui.TxtStatus.ToolTip = $Text
}

function Invoke-Safely([scriptblock]$Action) {
    try { & $Action }
    catch {
        Write-AppLog "Error: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"
        [void](Show-AppMessage "Something went wrong:`n`n$($_.Exception.Message)")
    }
}

function Get-StationIp {
    if ($env:HRS_SHOW_IP) { return $env:HRS_SHOW_IP }   # only for README screenshots
    $a = @(Get-LanAddress)
    if ($a.Count) { return $a[0].Address }
    return '127.0.0.1'
}

function Set-FFmpeg {
    <# Hands FFmpeg (or nothing) to the station, and which kinds of file it can play. #>
    $script:FFmpegPath = if ($script:Settings.UseFFmpeg) { Find-FFmpeg } else { $null }
    $script:Engine.FfmpegPath = if ($script:FFmpegPath) { $script:FFmpegPath } else { '' }
    $script:Engine.Extensions = if ($script:FFmpegPath) { [string[]]@('.mp3', '.flac', '.m4a', '.aac', '.ogg', '.oga', '.opus', '.wav', '.wma', '.aif', '.aiff', '.ape', '.wv', '.mpc') } else { [string[]]@('.mp3') }
}

function Get-StationInfo($St) {
    $folders = @($St.Sources | Where-Object { $_ -notmatch '\.m3u8?$' }).Count
    $lists = @($St.Sources).Count - $folders
    $bits = @()
    if ($folders) { $bits += "$folders $(if ($folders -eq 1) { 'folder' } else { 'folders' })" }
    if ($lists) { $bits += "$lists $(if ($lists -eq 1) { 'playlist' } else { 'playlists' })" }
    $bits += $(if ($St.Shuffle) { 'shuffle' } else { 'in order' })
    return ($bits -join " $script:Dot ")
}

function Update-StationList {
    $ui = $script:UI
    $rows = New-Object Collections.ObjectModel.ObservableCollection[object]
    $pick = $null
    for ($i = 0; $i -lt $script:Stations.Count; $i++) {
        $st = $script:Stations[$i]
        $r = New-Object HomeRadio.StationRow
        $r.Name = $st.Name; $r.Info = Get-StationInfo $st; $r.Index = $i
        $r.PlayingVisibility = if ($script:Engine.OnAir -and $st.Name -eq $script:Current) { 'Visible' } else { 'Collapsed' }
        [void]$rows.Add($r)
        if ($st.Name -eq $script:Current) { $pick = $r }
    }
    $script:Loading = $true
    $ui.LstStations.ItemsSource = $rows
    $ui.LstStations.SelectedItem = $pick
    $script:Loading = $false
    $none = -not $script:Stations.Count
    $ui.PnlNoStations.Visibility = if ($none) { 'Visible' } else { 'Collapsed' }
    $ui.LstStations.Visibility = if ($none) { 'Collapsed' } else { 'Visible' }
    $ui.BtnEditStation.IsEnabled = -not $none
    $ui.BtnRemoveStation.IsEnabled = -not $none
}

function Get-CurrentStation {
    foreach ($st in $script:Stations) { if ($st.Name -eq $script:Current) { return $st } }
    if ($script:Stations.Count) { return $script:Stations[0] }
    return $null
}

function Start-Station {
    <# Loads the picked station's songs (in the background). The song on air carries on. #>
    param([switch]$Quiet)
    $st = Get-CurrentStation
    if (-not $st) {
        # No stations: nothing to play, and no folder is picked for you.
        $script:Current = ''
        $script:Settings.Station = ''
        $script:Engine.PageHtml = Get-PageHtml $script:AppName
        $script:Engine.LoadStation('', [string[]]@(), $false)
        $script:WasLoading = $false
        Update-StationList
        Update-Summary
        return
    }
    $script:Current = $st.Name
    $script:Settings.Station = $st.Name
    $script:Engine.PageHtml = Get-PageHtml $st.Name
    $script:Engine.LoadStation($st.Name, [string[]]@($st.Sources), [bool]$st.Shuffle)
    $script:WasLoading = $true
    if (-not $Quiet) { Set-Status "Finding the songs for $($st.Name)..." }
    Update-StationList
    Update-Summary
}

function Update-Summary {
    $ui = $script:UI
    $n = $script:Engine.LibraryCount
    $songs = if ($script:Engine.Loading) { 'finding songs...' } else { '{0:N0} {1}' -f $n, $(if ($n -eq 1) { 'song' } else { 'songs' }) }
    $ff = if ($script:FFmpegPath) { 'FFmpeg evens out the stream' } elseif ($script:Settings.UseFFmpeg) { "MP3s sent as they are (FFmpeg not found)" } else { 'MP3s sent as they are' }
    $ui.TxtSummary.Text = if (-not $script:Current) { "No station yet $script:Dot $ff" } else { "$($script:Current) $script:Dot $songs $script:Dot $ff" }
}

function Update-AirUi {
    $ui = $script:UI
    $on = $script:Engine.OnAir
    $ui.TxtAir.Text = if ($on) { 'Off air' } else { 'Go on air' }
    $ui.TxtAirGlyph.Text = if ($on) { [string][char]0xE71A } else { [string][char]0xE768 }
    $ui.BdgAir.Background = if ($on) { Get-Brush 'OnAir' } else { Get-Brush 'Soft' }
    $ui.TxtBadge.Text = if ($on) { 'ON AIR' } else { 'OFF AIR' }
    $ui.BtnSkip.IsEnabled = $on
    $ui.BtnListen.IsEnabled = $on
    $port = if ($on) { $script:Engine.Port } else { $script:Settings.Port }
    $script:Link = "http://$(Get-StationIp):$port"
    $ui.TxtLink.Text = $script:Link
    $ui.TxtLink.Opacity = if ($on) { 1.0 } else { 0.55 }
    $ui.TxtLink.ToolTip = if ($on) { 'Type this into the web browser on a phone or another computer' } else { 'The address phones use once you go on air' }
    foreach ($b in $ui.BtnCopy, $ui.BtnOpen, $ui.BtnCopyStream) { $b.IsEnabled = $on }
    if (-not $on) {
        $ui.TxtNowTitle.Text = 'Off air'
        $ui.TxtNowArtist.Text = 'Press Go on air to start the station'
        $ui.PrgSong.Value = 0; $ui.TxtPos.Text = '0:00'; $ui.TxtLen.Text = ''
        $ui.NowCover.Visibility = 'Collapsed'
        $ui.TxtListeners.Text = 'Nobody listening'
        $script:NowSeen = -1
    }
    $ui.TxtStation.Text = $script:Current
    Update-StationList
    Update-AirButton
}

function Update-AirButton {
    <# Go on air only once a station has songs; Off air always works. #>
    $e = $script:Engine
    $script:UI.BtnAir.IsEnabled = $e.OnAir -or ([bool]$script:Current -and -not $e.Loading -and $e.LibraryCount -gt 0)
}

function Start-OnAir {
    if ($script:Engine.OnAir) { return }
    if (-not $script:Current -or $script:Engine.LibraryCount -eq 0) { Set-Status 'Choose a folder of music for a station first.' 'Warn'; return }
    $port = [int]$script:Settings.Port
    $err = $script:Engine.GoOnAir($port, [bool]$env:HRS_THIS_PC_ONLY)
    if ($err) {
        Write-AppLog "Couldn't go on air on port ${port}: $err"
        $hint = if ($err -match 'only one usage|in use|normally permitted') { " Something else is using port ${port}: pick another in Settings, such as $($port + 1)." } else { '' }
        Set-Status "Couldn't go on air: $err$hint" 'Bad'
        return
    }
    Write-AppLog "On air: $($script:Current) on port $port$(if ($script:FFmpegPath) { " with FFmpeg $($script:FFmpegPath)" })"
    Update-AirUi
    Set-Status "On air. Phones and computers: open $script:Link in the web browser." 'Good'
}

function Stop-OnAir([string]$Why = 'Off air.') {
    if (-not $script:Engine.OnAir) { return }
    Stop-Listening
    if ([HomeRadio.CastClient]::Status -in 'Casting', 'Connecting') { [HomeRadio.CastClient]::StopCasting() }
    $script:Engine.GoOffAir()
    Write-AppLog $Why
    Update-AirUi
    Set-Status $Why
}

# Listen here: Windows' own media player plays the stream from this PC. Windows PowerShell 5.1 uses
# Windows' media player (WinRT). PowerShell 7 can't load WinRT types, so there WPF's MediaPlayer plays it.
$script:WinRtPlayer = $PSVersionTable.PSEdition -ne 'Core'
if ($script:WinRtPlayer) {
    $null = [Windows.Media.Playback.MediaPlayer, Windows.Media.Playback, ContentType = WindowsRuntime]
    $null = [Windows.Media.Core.MediaSource, Windows.Media.Core, ContentType = WindowsRuntime]
}
$script:Player = $null
function Start-Listening {
    if (-not $script:Engine.OnAir) { return }
    $url = "http://127.0.0.1:$($script:Engine.Port)/stream.mp3?t=$([DateTime]::Now.Ticks)"
    if (-not $script:WinRtPlayer) {
        if (-not $script:Player) { $script:Player = New-Object System.Windows.Media.MediaPlayer }
        $script:Player.Open([Uri]$url)
        $script:Player.Play()
        $script:Listening = $true
        $script:UI.TxtListen.Text = 'Stop listening'
        return
    }
    if (-not $script:Player) {
        $script:Player = New-Object Windows.Media.Playback.MediaPlayer
        try { $script:Player.AudioCategory = [Windows.Media.Playback.MediaPlayerAudioCategory]::Media } catch { Write-Verbose 'no audio category' }
    }
    $script:Player.Source = [Windows.Media.Core.MediaSource]::CreateFromUri([Uri]$url)
    $script:Player.Play()
    $script:Listening = $true
    $script:UI.TxtListen.Text = 'Stop listening'
}
function Stop-Listening {
    if ($script:Player) {
        try { if ($script:WinRtPlayer) { $script:Player.Pause(); $script:Player.Source = $null } else { $script:Player.Stop(); $script:Player.Close() } } catch { Write-Verbose 'stopped' }
    }
    $script:Listening = $false
    if ($script:UI) { $script:UI.TxtListen.Text = 'Listen here' }
}

function Update-UpNext {
    $ui = $script:UI
    $items = @($script:Engine.GetUpNext())
    $ui.LstNext.ItemsSource = $items
    $ui.TxtNextEmpty.Visibility = if ($items.Count) { 'Collapsed' } else { 'Visible' }
    $ui.TxtNextEmpty.Text = if (-not $script:Current) { 'Make a station first: Choose a music folder... on the left.' } elseif ($script:Engine.Loading) { 'Finding the songs...' } elseif ($script:Engine.LibraryCount -eq 0) { "This station has no songs yet. Edit it and add a folder of music$(if (-not $script:FFmpegPath) { ' (MP3 files, or install FFmpeg for other kinds)' })." } else { '' }
}

function Update-Find {
    $ui = $script:UI
    $t = $ui.TxtFind.Text.Trim()
    $ui.TxtFindHint.Visibility = if ($ui.TxtFind.Text) { 'Collapsed' } else { 'Visible' }
    $ui.BtnClearFind.IsEnabled = [bool]$ui.TxtFind.Text
    if (-not $script:Current) { $ui.LstFound.ItemsSource = $null; $ui.TxtFindInfo.Text = 'Make a station first, then find songs on it here.'; return }
    if (-not $t) { $ui.LstFound.ItemsSource = $null; $ui.TxtFindInfo.Text = '{0:N0} songs on {1}. Type to find one.' -f $script:Engine.LibraryCount, $script:Current; return }
    $max = 300
    $found = @($script:Engine.Search($t, $max + 1))
    $ui.LstFound.ItemsSource = @($found | Select-Object -First $max)
    $ui.TxtFindInfo.Text = if (-not $found.Count) { "Nothing on $($script:Current) matches." } elseif ($found.Count -gt $max) { "The first $max found: type more to narrow it down." } else { "$($found.Count) found. Add (or double-click) puts one in Up next." }
}

function Add-Request($Entry) {
    if (-not $Entry) { return }
    $script:Engine.Request($Entry.Path)
    Update-UpNext
    $what = if ($Entry.Artist) { "$($Entry.Title) ($($Entry.Artist))" } else { $Entry.Title }
    Set-Status "Added to Up next: $what"
}

function Update-NowPlaying {
    $ui = $script:UI
    $e = $script:Engine
    if (-not $e.OnAir) { return }
    if ($script:NowSeen -ne $e.NowVersion) {
        $script:NowSeen = $e.NowVersion
        $title = $e.NowTitle
        $ui.TxtNowTitle.Text = if ($title) { $title } elseif ($e.Loading) { 'Finding the songs...' } else { 'Starting...' }
        $ui.TxtNowArtist.Text = (@($e.NowArtist, $e.NowAlbum) | Where-Object { $_ }) -join " $script:Dot "
        $img = ConvertTo-Image $e.NowArt 300
        if ($img) { $ui.NowCoverBrush.ImageSource = $img; $ui.NowCover.Visibility = 'Visible' } else { $ui.NowCover.Visibility = 'Collapsed' }
    }
    $len = $e.NowDuration; $pos = $e.NowElapsed
    $ui.TxtPos.Text = Format-Clock $pos
    $ui.TxtLen.Text = if ($len -gt 0) { Format-Clock $len } else { '' }
    $ui.PrgSong.Value = if ($len -gt 0) { [Math]::Min(100, 100 * $pos / $len) } else { 0 }
    $n = $e.ListenerCount
    $ui.TxtListeners.Text = if ($n -eq 0) { 'Nobody listening yet' } elseif ($n -eq 1) { '1 listening' } else { "$n listening" }
    $who = @($e.ListenerList | ForEach-Object { $p = $_ -split '\|', 3; "$($p[0]) since $($p[1])" })
    $ui.TxtListeners.ToolTip = if ($who.Count) { $who -join "`n" } else { $null }
}

function Invoke-Tick {
    $e = $script:Engine
    $m = $null
    while ($e.Events.TryDequeue([ref]$m)) {
        Write-AppLog $m
        if ($m -match '^(Couldn''t|Needs|No sound|Not found)') { Set-Status $m 'Warn' }
    }
    if ($script:WasLoading -and -not $e.Loading) {
        $script:WasLoading = $false
        Update-Summary
        Update-Find
        $n = $e.LibraryCount
        if ($e.LoadNote) { Set-Status "$($script:Current): $($e.LoadNote)" 'Warn' }
        elseif ($n -eq 0) { Set-Status "No songs found for $($script:Current). Edit it to add a folder of music." 'Warn' }
        elseif (-not $e.OnAir) { Set-Status ('{0}: {1:N0} songs ready. Press Go on air.' -f $script:Current, $n) }
        else { Set-Status ('{0}: {1:N0} songs. Its songs play after the one on air.' -f $script:Current, $n) 'Good' }
    }
    Update-AirButton
    if ($script:NextSeen -ne $e.UpNextVersion) { $script:NextSeen = $e.UpNextVersion; Update-UpNext }
    Update-NowPlaying
    # Casting
    $cs = [HomeRadio.CastClient]::Status
    $castLog = [HomeRadio.CastClient]::TakeLog()
    if ($castLog) { Write-AppLog $castLog }
    $ui = $script:UI
    if ($cs -eq 'Casting') { $ui.TxtCasting.Text = "Playing on $([HomeRadio.CastClient]::DeviceName)"; $ui.TxtCasting.Visibility = 'Visible'; $ui.TxtCast.Text = 'Casting' }
    else { $ui.TxtCasting.Visibility = 'Collapsed'; $ui.TxtCast.Text = 'Cast to TV' }
    if ($script:CastWas -eq 'Casting' -and $cs -ne 'Casting') { Set-Status "$([HomeRadio.CastClient]::DeviceName) stopped playing the station." }
    $script:CastWas = $cs
    if ($script:Listening -and $script:Player -and $script:WinRtPlayer) {
        try { if ($script:Player.PlaybackSession.PlaybackState -eq 'None' -and $null -eq $script:Player.Source) { Stop-Listening } } catch { Write-Verbose 'player state' }
    }
}

function Get-RowFromSource($Source) {
    $o = $Source
    while ($o -and -not ($o -is [Windows.Controls.ListBoxItem])) {
        if ($o -is [Windows.Media.Visual] -or $o -is [Windows.Media.Media3D.Visual3D]) { $o = [Windows.Media.VisualTreeHelper]::GetParent($o) } else { $o = $o.Parent }
    }
    return $o
}
#endregion SCREEN

# ---------------------------------------------------------------------------
#  Start
# ---------------------------------------------------------------------------
try {
    $window = New-XamlWindow $mainXaml
    $script:Window = $window
    $window.Title = "$script:AppName v$script:AppVersion"   # name and version, so the title bar always shows which build is running
    $area = [Windows.SystemParameters]::WorkArea
    $window.Width  = [Math]::Min($area.Width, 1520)
    $window.Height = [Math]::Min($area.Height, 1010)
    $saved = @("$($script:Settings.Window)" -split ',' | Where-Object { $_ -ne '' })
    if ($saved.Count -ge 4) {
        $l = [double]$saved[0]; $tp = [double]$saved[1]; $wd = [double]$saved[2]; $ht = [double]$saved[3]
        $vs = [Windows.SystemParameters]::VirtualScreenWidth; $vh = [Windows.SystemParameters]::VirtualScreenHeight
        $vl = [Windows.SystemParameters]::VirtualScreenLeft; $vt = [Windows.SystemParameters]::VirtualScreenTop
        if ($wd -ge $window.MinWidth -and $ht -ge $window.MinHeight -and $l -ge $vl - 50 -and $tp -ge $vt - 50 -and $l + 200 -le $vl + $vs -and $tp + 100 -le $vt + $vh) {
            $window.WindowStartupLocation = 'Manual'; $window.Left = $l; $window.Top = $tp; $window.Width = $wd; $window.Height = $ht
            if ($saved.Count -ge 5 -and $saved[4] -eq '1') { $window.WindowState = 'Maximized' }
        }
    }
    if ($script:AppIcon) { $window.Icon = $script:AppIcon }
    $ui = @{}
    foreach ($n in 'ImgLogo', 'TxtSummary', 'BtnAir', 'TxtAir', 'TxtAirGlyph', 'BtnListen', 'TxtListen', 'BtnCast', 'TxtCast', 'BtnSettings', 'BtnHelp', 'BtnAbout', 'TxtStatus',
                   'NowCover', 'NowCoverBrush', 'BdgAir', 'TxtBadge', 'TxtStation', 'TxtNowTitle', 'TxtNowArtist', 'BtnSkip', 'TxtPos', 'TxtLen', 'PrgSong',
                   'TxtLink', 'BtnCopy', 'BtnOpen', 'BtnCopyStream', 'TxtListeners', 'TxtCasting',
                   'LstStations', 'PnlNoStations', 'BtnFirstFolder', 'BtnNewStation', 'BtnEditStation', 'BtnRemoveStation', 'LstNext', 'TxtNextEmpty',
                   'BtnClearFind', 'TxtFind', 'TxtFindHint', 'TxtFindInfo', 'LstFound') { $ui[$n] = $window.FindName($n) }
    $script:UI = $ui
    $ui.ImgLogo.Source = Get-AssetImage 'Home-Radio-Station.png'

    # The station engine.
    $script:Engine = New-Object HomeRadio.RadioEngine
    $script:Engine.AppName = $script:AppName
    try { $script:Engine.LogoPng = [IO.File]::ReadAllBytes((Join-Path $script:AssetsDir 'Home-Radio-Station.png')) } catch { Write-Verbose 'no logo for the page' }
    Set-FFmpeg
    $script:Stations = Import-Station
    $script:Current = [string]$script:Settings.Station
    if (-not @($script:Stations | Where-Object { $_.Name -eq $script:Current }).Count) { $script:Current = if ($script:Stations.Count) { $script:Stations[0].Name } else { '' } }
    $script:NowSeen = -1; $script:NextSeen = -1; $script:CastWas = ''; $script:Listening = $false

    # Top bar.
    $ui.BtnAir.Add_Click({ Invoke-Safely { if ($script:Engine.OnAir) { Stop-OnAir } else { Start-OnAir } } })
    $ui.BtnListen.Add_Click({ Invoke-Safely { if ($script:Listening) { Stop-Listening; Set-Status 'Stopped listening on this PC.' } else { Start-Listening; Set-Status 'Listening on this PC (a couple of seconds behind, like any radio).' } } })
    $ui.BtnCast.Add_Click({ Invoke-Safely { Show-Cast } })
    $ui.BtnSettings.Add_Click({ Invoke-Safely { Show-Settings } })
    $ui.BtnHelp.Add_Click({ Show-Help })
    $ui.BtnAbout.Add_Click({ Show-About $window })

    # On air now.
    $ui.BtnSkip.Add_Click({ Invoke-Safely { $was = $script:Engine.NowTitle; $script:Engine.Skip(); Set-Status "Skipped $was." } })
    $ui.BtnCopy.Add_Click({ [Windows.Clipboard]::SetText($script:Link); Set-Status "Copied $script:Link" })
    $ui.BtnCopyStream.Add_Click({ [Windows.Clipboard]::SetText("$script:Link/stream.mp3"); Set-Status "Copied $script:Link/stream.mp3 (for music apps such as VLC)." })
    $ui.BtnOpen.Add_Click({ Start-Process $script:Link })

    # Stations.
    $ui.LstStations.Add_SelectionChanged({
            if ($script:Loading) { return }
            $r = $ui.LstStations.SelectedItem
            if (-not $r -or $r.Name -eq $script:Current) { return }
            $script:Current = $r.Name
            Invoke-Safely { Start-Station; Save-AppSetting; $ui.TxtStation.Text = $script:Current }
        })
    $ui.BtnFirstFolder.Add_Click({
            Invoke-Safely {
                $dlg = New-Object HomeTools.FolderDialog
                $dlg.Description = 'Pick a folder of music for your first station'
                if ($dlg.ShowDialog($window) -ne 'OK' -or -not $dlg.SelectedPath) { return }
                $path = $dlg.SelectedPath
                $name = Split-Path -Leaf $path.TrimEnd('\')
                if (-not $name -or $name -match ':$') { $name = 'My station' }
                [void]$script:Stations.Add([pscustomobject]@{ Name = $name; Sources = @($path); Shuffle = $true })
                Save-Station
                $script:Current = $name
                Start-Station; Save-AppSetting
            }
        })
    $ui.BtnNewStation.Add_Click({
            Invoke-Safely {
                if (Show-StationEditor) {
                    $script:Current = $script:Stations[$script:Stations.Count - 1].Name
                    Start-Station; Save-AppSetting
                }
            }
        })
    $ui.BtnEditStation.Add_Click({
            Invoke-Safely {
                $r = $ui.LstStations.SelectedItem
                if (-not $r) { return }
                if (Show-StationEditor $r.Index) {
                    $script:Current = $script:Stations[$r.Index].Name
                    Start-Station; Save-AppSetting
                }
            }
        })
    $ui.LstStations.Add_MouseDoubleClick({ param($s, $e) $o = Get-RowFromSource $e.OriginalSource; if ($o) { $ui.BtnEditStation.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent))) } })
    $ui.BtnRemoveStation.Add_Click({
            $r = $ui.LstStations.SelectedItem
            if (-not $r) { return }
            if (-not (Show-AppMessage "Remove the station $($r.Name)?`n`nYour music isn't touched: only the station goes." -Title 'Remove station' -YesText 'Remove it' -NoText 'Cancel')) { return }
            Invoke-Safely {
                $script:Stations.RemoveAt($r.Index)
                Save-Station
                if ($r.Name -eq $script:Current) {
                    if (-not $script:Stations.Count) { Stop-OnAir 'Off air: no stations left.' }
                    $script:Current = if ($script:Stations.Count) { $script:Stations[0].Name } else { '' }
                    Start-Station
                }
                Update-StationList; Save-AppSetting
                Set-Status "Removed the station $($r.Name)."
            }
        })

    # Up next: the buttons on each row.
    $ui.LstNext.AddHandler([Windows.Controls.Button]::ClickEvent, [Windows.RoutedEventHandler] {
            param($s, $e)
            $b = $e.OriginalSource
            if (-not ($b -is [Windows.Controls.Button])) { return }
            $row = $b.DataContext
            if (-not ($row -is [HomeRadio.Entry])) { return }
            $e.Handled = $true
            Invoke-Safely {
                switch ($b.Uid) {
                    'Up' { $script:Engine.MoveUp($row.Id) }
                    'Remove' { $script:Engine.Remove($row.Id); Set-Status "Took $($row.Title) out of Up next." }
                }
                Update-UpNext
            }
        })

    # Find a song.
    $findTimer = New-Object Windows.Threading.DispatcherTimer
    $findTimer.Interval = [TimeSpan]::FromMilliseconds(250)
    $findTimer.Add_Tick({ $findTimer.Stop(); Invoke-Safely { Update-Find } })
    $ui.TxtFind.Add_TextChanged({ $ui.TxtFindHint.Visibility = if ($ui.TxtFind.Text) { 'Collapsed' } else { 'Visible' }; $ui.BtnClearFind.IsEnabled = [bool]$ui.TxtFind.Text; $findTimer.Stop(); $findTimer.Start() })
    $ui.TxtFind.Add_PreviewKeyDown({
            param($s, $e)
            if ($e.Key -eq 'Escape') { $e.Handled = $true; $ui.TxtFind.Clear() }
            elseif ($e.Key -eq 'Enter') { $e.Handled = $true; $findTimer.Stop(); Invoke-Safely { Update-Find; $first = @($ui.LstFound.ItemsSource) | Select-Object -First 1; if ($first) { Add-Request $first } } }
        })
    $ui.BtnClearFind.Add_Click({ $ui.TxtFind.Clear(); [void]$ui.TxtFind.Focus() })
    $ui.LstFound.AddHandler([Windows.Controls.Button]::ClickEvent, [Windows.RoutedEventHandler] {
            param($s, $e)
            $b = $e.OriginalSource
            if (-not ($b -is [Windows.Controls.Button]) -or $b.Uid -ne 'Add') { return }
            $e.Handled = $true
            Invoke-Safely { Add-Request $b.DataContext }
        })
    $ui.LstFound.Add_MouseDoubleClick({
            param($s, $e)
            if ($e.OriginalSource -is [Windows.Controls.Button]) { return }
            $o = Get-RowFromSource $e.OriginalSource
            if ($o -and $o.DataContext) { Invoke-Safely { Add-Request $o.DataContext } }
        })

    $window.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'F1') { $e.Handled = $true; Show-Help } })

    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(400)
    $timer.Add_Tick({ try { Invoke-Tick } catch { Write-AppLog "Tick: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)" } })

    $window.Add_ContentRendered({
            Invoke-Safely {
                Start-Station -Quiet
                Update-AirUi
                Update-Find
                Update-UpNext
                $timer.Start()
                if ($script:StartWarning) { Set-Status $script:StartWarning 'Bad' }
                elseif (-not $script:Current) { Set-Status 'Welcome. Choose a music folder (on the left) to make your first station.' }
                elseif ($script:Settings.StartOnAir) { Start-OnAir }
                else { Set-Status "Finding the songs for $($script:Current)..." }
                if ($env:HRS_TEST_HOOK) { . $env:HRS_TEST_HOOK }
            }
        })
    $window.Add_Closing({
            $timer.Stop()
            try { Stop-Listening } catch { Write-Verbose 'player' }
            try { if ([HomeRadio.CastClient]::Status -in 'Casting', 'Connecting') { [HomeRadio.CastClient]::StopCasting() } } catch { Write-Verbose 'cast' }
            try { $script:Engine.GoOffAir() } catch { Write-AppLog "Off air on close: $($_.Exception.Message)" }
            $b = $window.RestoreBounds
            if ($b.Width -gt 0 -and $b.Height -gt 0) {
                $script:Settings.Window = '{0},{1},{2},{3},{4}' -f [int]$b.Left, [int]$b.Top, [int]$b.Width, [int]$b.Height, $(if ($window.WindowState -eq 'Maximized') { 1 } else { 0 })
            }
            Save-AppSetting
        })
    Write-AppLog "Started v$script:AppVersion from $script:ProgramDir"
    [void]$window.ShowDialog()
    Write-AppLog 'Closed.'
} catch {
    $inner = $_.Exception.InnerException
    $where = if ($inner -and $inner.ErrorRecord) { $inner.ErrorRecord.InvocationInfo.PositionMessage + ' ' + $inner.ErrorRecord.ScriptStackTrace } else { $_.InvocationInfo.PositionMessage }
    Write-AppLog "Error: $($where) $($_.Exception.Message)"
    [void](Show-AppMessage "$script:AppName couldn't start:`n`n$($_.Exception.Message)`n`nDetails are in $script:LogPath" -Owner $null)
    exit 1
}
