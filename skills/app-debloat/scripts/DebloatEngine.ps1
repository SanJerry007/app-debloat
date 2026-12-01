#Requires -Version 5.1
# DebloatEngine.ps1: manifest-driven neutralization engine for app-debloat.
# Copyright (c) 2026 SanJerry007. MIT License, https://github.com/SanJerry007/app-debloat (keep this notice in copies).
#
# Dot-source it to get New-AppScript (the build step). A per-app script is the template with this
# file inlined, so users download one file. Nothing here runs on load; Invoke-AppDebloat is the entry.
# Reference: reference/manifest.md (schema, action types, journal, modes, exit codes).

$script:AdEngineVersion = '1.9.0'
$script:AdEngineSource = $PSCommandPath
$script:Ad = $null

# ------------------------------------------------------------------ small helpers
function AdGet($o, [string]$n, $d = $null) {
    if ($null -eq $o) { return $d }
    if ($o -is [System.Collections.IDictionary]) { if ($o.Contains($n)) { return $o[$n] }; return $d }
    $pp = $o.PSObject.Properties[$n]
    if ($pp) { return $pp.Value }
    $d
}
# -NoCount prints the line without counting it as a warning: known failures are counted apart.
function Say([string]$tag, [string]$msg, [switch]$NoCount) {
    $color = @{ DO = 'Yellow'; OK = 'Green'; SKIP = 'DarkGray'; WARN = 'Magenta'; FAIL = 'Red'; INFO = 'Gray'; CONFLICT = 'Red'; INACTIVE = 'DarkCyan'; PEND = 'Cyan' }[$tag]
    if ($script:Ad -and -not $NoCount) {
        if ($tag -eq 'WARN') { $script:Ad.Warnings++; $script:Ad.WarnLines.Add($msg) }
        if ($tag -eq 'FAIL') { $script:Ad.Failures++; $script:Ad.FailLines.Add($msg) }
        if ($tag -eq 'CONFLICT') { $script:Ad.Conflicts++ }
    }
    Write-Host ('[{0,-4}] {1}' -f $tag, $msg) -ForegroundColor $color
}
function Invoke-AdNative([string]$exe, [string[]]$argv, [switch]$NoThrow) {
    # Native stderr must not become a terminating error under ErrorActionPreference=Stop.
    $ErrorActionPreference = 'Continue'
    $out = & $exe @argv 2>&1 | ForEach-Object { "$_" }
    $code = $LASTEXITCODE
    if ($code -and -not $NoThrow) { throw "$exe exit $code`: $($out -join ' ')" }
    if ($NoThrow) { return [pscustomobject]@{ Code = $code; Out = ($out -join ' '); Lines = @($out | Where-Object { $null -ne $_ }) } }
    $out
}
# Output lines of a native command, plus 'exit N' when it failed. Never throws (used for read-only diagnostics).
function Get-AdNativeLines([string]$exe, [string[]]$argv) {
    $r = Invoke-AdNative $exe $argv -NoThrow
    $r.Lines; if ($r.Code) { "exit $($r.Code)" }
}
# A failure handed back instead of thrown. Start-Transcript logs every thrown error as TerminatingError, even one
# that is caught, so an expected failure (a known failure) must not be thrown: auto.log then shows only real errors.
# Invoke-AdItem and hook Apply blocks may return it; the caller handles it exactly like a thrown error.
function New-AdFailure([string]$msg, [int]$code = 0) {
    $cat = if ($code -eq 5) { [Management.Automation.ErrorCategory]::PermissionDenied } else { [Management.Automation.ErrorCategory]::NotSpecified }
    [pscustomobject]@{ AdFailure = (New-Object Management.Automation.ErrorRecord((New-Object Exception $msg), 'AppDebloatFailure', $cat, $null)) }
}
function Get-AdFailure($r) {
    foreach ($x in @($r)) { if ($null -ne $x -and $x.PSObject.Properties['AdFailure']) { return $x.AdFailure } }
    $null
}
function Test-AdIsAdmin {
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}
function Get-AdSha256([string]$path) {
    try { (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash } catch { $null }
}
function Test-AdSame($a, $b) { (@($a) -join "`n") -eq (@($b) -join "`n") }

# Exactly one mode switch per run. Returns the mode, or $null after printing why (the caller exits 2).
function Resolve-AdMode([switch]$Apply, [switch]$Install, [switch]$Uninstall, [switch]$Auto) {
    $on = @(); if ($Apply) { $on += '-Apply' }; if ($Install) { $on += '-Install' }; if ($Uninstall) { $on += '-Uninstall' }; if ($Auto) { $on += '-Auto' }
    if ($on.Count -gt 1) {
        Write-Host ('[FAIL] {0} cannot be combined: pass at most one mode switch. Nothing was changed.' -f ($on -join ' and ')) -ForegroundColor Red
        return $null
    }
    if ($Uninstall) { 'Uninstall' } elseif ($Auto) { 'Auto' } elseif ($Install) { 'Install' } elseif ($Apply) { 'Apply' } else { 'Plan' }
}

# ------------------------------------------------------------------ paths and safety
function Expand-AdPath([string]$p) {
    if ([string]::IsNullOrWhiteSpace($p)) { throw 'empty path in manifest' }
    $s = $p
    if ($script:Ad.Root) { $s = $s.Replace('{root}', $script:Ad.Root) }
    if ($script:Ad.Ver)  { $s = $s.Replace('{ver}', $script:Ad.Ver) }
    foreach ($k in $script:Ad.Vars.Keys) { $s = $s.Replace("{$k}", $script:Ad.Vars[$k]) }
    $s = [Environment]::ExpandEnvironmentVariables($s)
    if ($s -match '\{[A-Za-z]+\}' -or $s -match '%[^%\\]+%') { throw "unresolved token in path '$p' -> '$s'" }
    $s
}
function Resolve-AdTargets([string]$pattern) {
    $p = Expand-AdPath $pattern
    if ($p -notmatch '[\*\?]') { return $p }
    Resolve-Path -Path $p -ErrorAction SilentlyContinue | ForEach-Object { $_.ProviderPath }
}
function Get-AdNormal([string]$p) { ([IO.Path]::GetFullPath($p)).TrimEnd('\') }
function Test-AdUnder([string]$p, [string]$base, [switch]$OrEqual) {
    $p.StartsWith($base + '\', 'OrdinalIgnoreCase') -or ($OrEqual -and $p -ieq $base)
}
function Initialize-AdNative {
    if ('AppDebloat.XmlScan' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;
namespace AppDebloat {
    public static class FinalPath {
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr sa, uint disposition, uint flags, IntPtr template);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern uint GetFinalPathNameByHandleW(SafeFileHandle h, StringBuilder buf, uint size, uint flags);
        // Real path of an existing file or folder, every junction, symlink and subst resolved.
        public static string Get(string path) {
            // access 0 (query only), share read/write/delete, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS (folders)
            using (SafeFileHandle h = CreateFileW(path, 0, 7, IntPtr.Zero, 3, 0x02000000, IntPtr.Zero)) {
                if (h.IsInvalid) { throw new Win32Exception(Marshal.GetLastWin32Error(), "cannot open " + path); }
                StringBuilder sb = new StringBuilder(1024);
                uint n = GetFinalPathNameByHandleW(h, sb, (uint)sb.Capacity, 0);
                if (n >= sb.Capacity) { sb = new StringBuilder((int)n + 1); n = GetFinalPathNameByHandleW(h, sb, (uint)sb.Capacity, 0); }
                if (n == 0) { throw new Win32Exception(Marshal.GetLastWin32Error(), "cannot resolve " + path); }
                string s = sb.ToString();
                if (s.StartsWith(@"\\?\UNC\")) { return @"\\" + s.Substring(8); }
                if (s.StartsWith(@"\\?\")) { return s.Substring(4); }
                return s;
            }
        }
    }
    public static class Modules {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct MODULEENTRY32W {
            public uint dwSize, th32ModuleID, th32ProcessID, GlblcntUsage, ProccntUsage;
            public IntPtr modBaseAddr; public uint modBaseSize; public IntPtr hModule;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string szModule;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string szExePath;
        }
        [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr CreateToolhelp32Snapshot(uint f, uint pid);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool Module32FirstW(IntPtr h, ref MODULEENTRY32W e);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool Module32NextW(IntPtr h, ref MODULEENTRY32W e);
        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
        [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool QueryFullProcessImageNameW(IntPtr h, uint flags, StringBuilder buf, ref uint size);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetProcessInformation(IntPtr h, int cls, out uint info, uint size);
        // Full paths of every module of pid, 32-bit modules of WOW64 processes included
        // (TH32CS_SNAPMODULE | TH32CS_SNAPMODULE32). null when the process cannot be inspected; err holds the reason.
        public static string[] List(int pid, out int err) {
            err = 0; IntPtr snap = new IntPtr(-1);
            for (int i = 0; i < 8; i++) {
                snap = CreateToolhelp32Snapshot(0x8 | 0x10, (uint)pid);
                if (snap != new IntPtr(-1)) break;
                // 24 = ERROR_BAD_LENGTH, 299 = ERROR_PARTIAL_COPY (the loader list changed while it was read): retry
                err = Marshal.GetLastWin32Error(); if (err != 24 && err != 299) return null;
                System.Threading.Thread.Sleep(50);
            }
            if (snap == new IntPtr(-1)) return null;
            err = 0; System.Collections.Generic.List<string> list = new System.Collections.Generic.List<string>();
            try {
                MODULEENTRY32W e = new MODULEENTRY32W(); e.dwSize = (uint)Marshal.SizeOf(typeof(MODULEENTRY32W));
                if (Module32FirstW(snap, ref e)) { do { list.Add(e.szExePath); } while (Module32NextW(snap, ref e)); }
                else { err = Marshal.GetLastWin32Error(); if (err != 18) { return null; } err = 0; }   // 18 = no more files: empty list
            } finally { CloseHandle(snap); }
            return list.ToArray();
        }
        // Module paths that lie under one of the prefixes (case-insensitive), plus, in shortNames, the paths written
        // with an 8.3 component ('~') that the caller must resolve before comparing.
        public static string[] Under(string[] mods, string[] prefixes, out string[] shortNames) {
            System.Collections.Generic.List<string> hit = new System.Collections.Generic.List<string>(), tilde = new System.Collections.Generic.List<string>();
            foreach (string m in mods) {
                if (m == null) continue;
                bool h = false;
                foreach (string p in prefixes) { if (m.StartsWith(p + "\\", StringComparison.OrdinalIgnoreCase)) { h = true; break; } }
                if (h) hit.Add(m); else if (m.IndexOf('~') >= 0) tilde.Add(m);
            }
            shortNames = tilde.ToArray(); return hit.ToArray();
        }
        // Image path with query-limited access (works for most processes of other users), or null.
        public static string ImagePath(int pid) {
            IntPtr h = OpenProcess(0x1000, false, (uint)pid); if (h == IntPtr.Zero) return null;
            try { StringBuilder sb = new StringBuilder(1024); uint n = (uint)sb.Capacity; return QueryFullProcessImageNameW(h, 0, sb, ref n) ? sb.ToString() : null; }
            finally { CloseHandle(h); }
        }
        // 1 protected (PP or PPL), 0 not protected, -1 unknown.
        public static int Protection(int pid) {
            IntPtr h = OpenProcess(0x1000, false, (uint)pid); if (h == IntPtr.Zero) return -1;
            try { uint lvl; if (!GetProcessInformation(h, 7, out lvl, 4)) return -1; return lvl == 0xFFFFFFFE ? 0 : 1; }   // 7 = ProcessProtectionLevelInfo
            catch (EntryPointNotFoundException) { return -1; }
            finally { CloseHandle(h); }
        }
    }
    // Surgical JSON edits: locate the value a JSON pointer names and replace, insert or remove only that span, so
    // the rest of the file stays byte for byte as the vendor wrote it.
    public class JsonLoc {
        public bool Found; public int ValStart = -1, ValEnd = -1, MemberStart = -1;
        public int Depth;              // segments resolved
        public int ParentOpen = -1;    // index of the '{' of the deepest resolved object when not found
        public bool ParentIsObject;
    }
    public static class JsonPtr {
        static int Ws(string s, int i) { while (i < s.Length && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n')) i++; return i; }
        static void Expect(string s, int i, char c) { if (i >= s.Length || s[i] != c) throw new FormatException("JSON: expected '" + c + "' at offset " + i); }
        static int SkipString(string s, int i) {
            Expect(s, i, '"'); i++;
            while (i < s.Length) { char c = s[i]; if (c == '\\') { i += 2; continue; } if (c == '"') return i + 1; i++; }
            throw new FormatException("JSON: unterminated string");
        }
        static string ReadString(string s, int i, out int end) {
            end = SkipString(s, i); StringBuilder sb = new StringBuilder();
            for (int j = i + 1; j < end - 1; j++) {
                char c = s[j];
                if (c != '\\') { sb.Append(c); continue; }
                char n = s[++j];
                switch (n) {
                    case 'b': sb.Append('\b'); break; case 'f': sb.Append('\f'); break; case 'n': sb.Append('\n'); break;
                    case 'r': sb.Append('\r'); break; case 't': sb.Append('\t'); break;
                    case 'u': sb.Append((char)Convert.ToInt32(s.Substring(j + 1, 4), 16)); j += 4; break;
                    default: sb.Append(n); break;
                }
            }
            return sb.ToString();
        }
        static int SkipValue(string s, int i) {
            i = Ws(s, i); if (i >= s.Length) throw new FormatException("JSON: value expected at end of text");
            char c = s[i];
            if (c == '"') return SkipString(s, i);
            if (c == '{' || c == '[') {
                char close = c == '{' ? '}' : ']'; i = Ws(s, i + 1);
                if (i < s.Length && s[i] == close) return i + 1;
                while (true) {
                    if (c == '{') { i = Ws(s, i); i = SkipString(s, i); i = Ws(s, i); Expect(s, i, ':'); i++; }
                    i = Ws(s, SkipValue(s, i));
                    if (i < s.Length && s[i] == ',') { i++; continue; }
                    Expect(s, i, close); return i + 1;
                }
            }
            int k = i; while (k < s.Length && ",}] \t\r\n".IndexOf(s[k]) < 0) k++;
            if (k == i) throw new FormatException("JSON: bad value at offset " + i);
            return k;
        }
        public static JsonLoc Find(string s, string[] segs) {
            JsonLoc r = new JsonLoc(); int vs = Ws(s, 0), ms = -1;
            for (int d = 0; d < segs.Length; d++) {
                int i = Ws(s, vs);
                if (i >= s.Length) throw new FormatException("JSON: empty document");
                if (s[i] == '{') {
                    int open = i, hitV = -1, hitM = -1; i = Ws(s, i + 1);
                    if (s[i] != '}') {
                        while (true) {
                            i = Ws(s, i); int ks = i, ke; string key = ReadString(s, i, out ke);
                            i = Ws(s, ke); Expect(s, i, ':'); int v = Ws(s, i + 1); int ve = SkipValue(s, v);
                            if (key == segs[d]) { hitV = v; hitM = ks; }       // the last duplicate wins, as in most parsers
                            i = Ws(s, ve); if (s[i] == ',') { i++; continue; } Expect(s, i, '}'); break;
                        }
                    }
                    if (hitV < 0) { r.Depth = d; r.ParentOpen = open; r.ParentIsObject = true; return r; }
                    vs = hitV; ms = hitM;
                } else if (s[i] == '[') {
                    int idx; if (!int.TryParse(segs[d], out idx) || idx < 0) { r.Depth = d; return r; }
                    i = Ws(s, i + 1); int n = 0, hit = -1;
                    if (s[i] != ']') {
                        while (true) {
                            int v = Ws(s, i); int ve = SkipValue(s, v);
                            if (n == idx) hit = v; n++;
                            i = Ws(s, ve); if (s[i] == ',') { i++; continue; } Expect(s, i, ']'); break;
                        }
                    }
                    if (hit < 0) { r.Depth = d; return r; }
                    vs = hit; ms = -1;
                } else { r.Depth = d; return r; }
            }
            r.Found = true; r.Depth = segs.Length; r.ValStart = vs; r.ValEnd = SkipValue(s, vs); r.MemberStart = ms;
            return r;
        }
        public static string Quote(string v) {
            StringBuilder sb = new StringBuilder("\"");
            foreach (char c in v) {
                if (c == '"') sb.Append("\\\""); else if (c == '\\') sb.Append("\\\\");
                else if (c < 0x20) sb.Append("\\u" + ((int)c).ToString("x4")); else sb.Append(c);
            }
            return sb.Append('"').ToString();
        }
        // Canonical text of one JSON value: no whitespace outside strings, strings re-quoted with minimal escapes.
        public static string Canon(string s) {
            StringBuilder sb = new StringBuilder(); int i = 0;
            while (i < s.Length) {
                char c = s[i];
                if (c == ' ' || c == '\t' || c == '\r' || c == '\n') { i++; continue; }
                if (c == '"') { int e; sb.Append(Quote(ReadString(s, i, out e))); i = e; continue; }
                sb.Append(c); i++;
            }
            return sb.ToString();
        }
        // Span [start, end) to cut so that the member at memberStart..valEnd disappears with one adjacent comma: the
        // exact inverse of an insert of "key":value, right after '{'.
        public static int[] MemberCut(string s, int memberStart, int valEnd) {
            int j = Ws(s, valEnd);
            if (j < s.Length && s[j] == ',') return new int[] { memberStart, j + 1 };
            int k = memberStart - 1; while (k >= 0 && (s[k] == ' ' || s[k] == '\t' || s[k] == '\r' || s[k] == '\n')) k--;
            if (k >= 0 && s[k] == ',') return new int[] { k, valEnd };
            return new int[] { memberStart, valEnd };
        }
        public static bool IsEmptyObject(string s, int open) { int j = Ws(s, open + 1); return j < s.Length && s[j] == '}'; }
    }
    // Byte helpers for vendor edits: exact pattern search, concatenation and comparison without PowerShell loops.
    public static class Bytes {
        // Offsets of every occurrence of needle, overlapping ones included, at most max + 1 (so a caller sees "more
        // than max").
        public static int[] FindAll(byte[] hay, byte[] needle, int max) {
            System.Collections.Generic.List<int> r = new System.Collections.Generic.List<int>();
            if (needle.Length == 0) return r.ToArray();
            int last = hay.Length - needle.Length, i = 0;
            while (i <= last) {
                i = Array.IndexOf(hay, needle[0], i, last - i + 1); if (i < 0) break;
                int j = 1; while (j < needle.Length && hay[i + j] == needle[j]) j++;
                if (j == needle.Length) { r.Add(i); if (r.Count > max) break; }
                i++;
            }
            return r.ToArray();
        }
        public static byte[] Concat(byte[][] parts) {
            long n = 0; foreach (byte[] p in parts) n += p.Length;
            byte[] o = new byte[n]; long k = 0;
            foreach (byte[] p in parts) { Buffer.BlockCopy(p, 0, o, (int)k, p.Length); k += p.Length; }
            return o;
        }
        public static byte[] Slice(byte[] b, long start, long len) { byte[] o = new byte[len]; Buffer.BlockCopy(b, (int)start, o, 0, (int)len); return o; }
        // True when b equals a[start .. start + b.Length).
        public static bool EqualAt(byte[] a, int start, byte[] b) {
            if (start + b.Length != a.Length) return false;
            for (int i = 0; i < b.Length; i++) if (a[start + i] != b[i]) return false;
            return true;
        }
    }
    // Start tags of an XML text with the span of every attribute, so xml-attr-set changes only the matched tags and
    // leaves every other byte as written. Comments, CDATA, processing instructions, declarations and end tags are
    // skipped; a start tag that is not well-formed XML (an attribute without a quoted value) is an error, never a guess.
    public class XmlAttr { public string Name; public int Start, NameStart, ValStart, ValEnd, End; public char Quote; }
    public class XmlTag { public string Name; public int Start, NameEnd, End; public System.Collections.Generic.List<XmlAttr> Attrs = new System.Collections.Generic.List<XmlAttr>(); }
    public static class XmlScan {
        static bool NameStart(char c) { return char.IsLetter(c) || c == '_' || c == ':'; }
        static bool NameChar(char c) { return char.IsLetterOrDigit(c) || c == '_' || c == ':' || c == '.' || c == '-'; }
        static bool Ws(char c) { return c == ' ' || c == '\t' || c == '\r' || c == '\n'; }
        static int Skip(string s, int i, string close) { int e = s.IndexOf(close, i, StringComparison.Ordinal); return e < 0 ? -1 : e + close.Length; }
        public static XmlTag[] StartTags(string s) {
            System.Collections.Generic.List<XmlTag> r = new System.Collections.Generic.List<XmlTag>();
            int i = 0, n = s.Length;
            while (true) {
                i = s.IndexOf('<', i); if (i < 0 || i + 1 >= n) break;
                if (string.CompareOrdinal(s, i, "<!--", 0, 4) == 0) { i = Skip(s, i + 4, "-->"); if (i < 0) break; continue; }
                if (string.CompareOrdinal(s, i, "<![CDATA[", 0, 9) == 0) { i = Skip(s, i + 9, "]]>"); if (i < 0) break; continue; }
                char c = s[i + 1];
                if (c == '?') { i = Skip(s, i + 2, "?>"); if (i < 0) break; continue; }
                if (c == '!' || c == '/') { i = Skip(s, i + 2, ">"); if (i < 0) break; continue; }
                if (!NameStart(c)) { i++; continue; }
                XmlTag t = new XmlTag(); t.Start = i; int j = i + 1;
                while (j < n && NameChar(s[j])) j++;
                t.Name = s.Substring(i + 1, j - i - 1); t.NameEnd = j;
                while (true) {
                    int ws = j; while (j < n && Ws(s[j])) j++;
                    if (j >= n) throw new FormatException("XML: unterminated start tag at offset " + i);
                    if (s[j] == '>') { t.End = j + 1; break; }
                    if (s[j] == '/' && j + 1 < n && s[j + 1] == '>') { t.End = j + 2; break; }
                    if (j == ws || !NameStart(s[j])) throw new FormatException("XML: unexpected character in the start tag at offset " + i);
                    XmlAttr a = new XmlAttr(); a.Start = ws; a.NameStart = j;
                    while (j < n && NameChar(s[j])) j++;
                    a.Name = s.Substring(a.NameStart, j - a.NameStart);
                    int k = j; while (k < n && Ws(s[k])) k++;
                    if (k >= n || s[k] != '=') throw new FormatException("XML: attribute " + a.Name + " without a value at offset " + a.NameStart);
                    k++; while (k < n && Ws(s[k])) k++;
                    if (k >= n || (s[k] != '"' && s[k] != '\'')) throw new FormatException("XML: attribute " + a.Name + " without a quoted value at offset " + a.NameStart);
                    a.Quote = s[k]; int e = s.IndexOf(a.Quote, k + 1);
                    if (e < 0) throw new FormatException("XML: unterminated value of " + a.Name + " at offset " + a.NameStart);
                    a.ValStart = k + 1; a.ValEnd = e; j = e + 1; a.End = j;
                    t.Attrs.Add(a);
                }
                r.Add(t); i = t.End;
            }
            return r.ToArray();
        }
    }
}
'@
}
# Real path of $p: the nearest existing ancestor is resolved by handle, the missing rest is appended.
function Get-AdRealPath([string]$p) {
    Initialize-AdNative
    $cur = Get-AdNormal $p; $rest = @()
    while ($true) {
        $open = if ($cur -match '^[A-Za-z]:$') { "$cur\" } else { $cur }
        if (Test-Path -LiteralPath $open) { break }
        $parent = [IO.Path]::GetDirectoryName($open)
        if (-not $parent -or $parent.TrimEnd('\') -eq $cur) { throw "no existing ancestor of $p" }
        $rest = @([IO.Path]::GetFileName($cur)) + $rest
        $cur = $parent.TrimEnd('\')
    }
    $real = ([AppDebloat.FinalPath]::Get($open)).TrimEnd('\')
    foreach ($r in $rest) { $real = "$real\$r" }
    $real
}
function Initialize-AdForbidden {
    $list = New-Object System.Collections.Generic.List[string]
    $sd = if ($env:SystemDrive) { $env:SystemDrive } else { 'C:' }
    foreach ($v in @($env:SystemRoot, "$env:SystemRoot\System32", "$env:SystemRoot\SysWOW64", $env:ProgramFiles,
                     ${env:ProgramFiles(x86)}, $env:ProgramW6432, $env:ProgramData, "$sd\Users", $env:USERPROFILE,
                     $env:PUBLIC, $env:APPDATA, $env:LOCALAPPDATA, "$env:LOCALAPPDATA\Programs", "$env:USERPROFILE\AppData",
                     "$env:USERPROFILE\AppData\LocalLow", "$env:USERPROFILE\Desktop", "$env:USERPROFILE\Documents",
                     $env:TEMP, "$env:CommonProgramFiles", "${env:CommonProgramFiles(x86)}")) {
        if ($v -and $v -notmatch '^\\?$') {
            try { $list.Add((Get-AdNormal $v)) } catch { }
            try { if (Test-Path -LiteralPath $v) { $list.Add((Get-AdRealPath $v)) } } catch { }
        }
    }
    $script:Ad.Forbidden = $list
}
function Get-AdBaseRefusal([string]$b) {
    if ([string]::IsNullOrWhiteSpace($b)) { return 'empty' }
    $n = Get-AdNormal $b
    if ($n -match '^[A-Za-z]:$' -or $n.StartsWith('\\')) { return 'drive root or UNC path' }
    foreach ($f in $script:Ad.Forbidden) {
        if ($n -ieq $f) { return "system location $f" }
        if ($f.StartsWith($n + '\', 'OrdinalIgnoreCase')) { return "ancestor of system location $f" }
    }
    if ((Test-Path -LiteralPath $n) -and ((Get-Item -LiteralPath $n -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) { return 'reparse point' }
    $null
}
# A base (install root or allowedRoots entry) is checked twice: as written and as its real path, so a junction
# anywhere above it cannot point the engine at a system location. Returns the real path.
function Add-AdBase([string]$lexical, [string]$label) {
    $why = Get-AdBaseRefusal $lexical
    if ($why) { throw "$label '$lexical' refused: $why" }
    try { $real = Get-AdRealPath $lexical } catch { throw "$label '$lexical' refused: cannot resolve its real path ($($_.Exception.Message))" }
    $why = Get-AdBaseRefusal $real
    if ($why) { throw "$label '$lexical' refused: its real path $real is a $why" }
    $script:Ad.Bases.Add($lexical); $script:Ad.RealBases[$lexical] = $real
    $real
}
# Returns $null when the path may be changed, else the reason it may not.
# -EditInPlace: the caller edits the file's content (ini-set, json-set, preboot-file-edit, the vendor edit types, a
# hook editing a settings file), which core.preserve files allow and core.files never do.
function Get-AdPathRefusal([string]$path, [switch]$AllowCoreAncestor, [switch]$NoTouch, [switch]$EditInPlace) {
    if ([string]::IsNullOrWhiteSpace($path)) { return 'empty path' }
    try { $full = Get-AdNormal $path } catch { return "invalid path '$path'" }
    if ($full -match '^[A-Za-z]:$' -or $full.StartsWith('\\')) { return "drive root or UNC path: $full" }
    foreach ($f in $script:Ad.Forbidden) { if ($full -ieq $f) { return "system location: $full" } }
    $base = $null
    foreach ($b in $script:Ad.Bases) {
        # An allowedRoots entry may itself be the target (e.g. a per-user staging folder to lock); the install root may not.
        if (Test-AdUnder $full $b -OrEqual:($b -ne $script:Ad.Root)) { $base = $b; break }
    }
    if (-not $base) { return "outside the install root and allowedRoots: $full" }
    $cur = $full
    while ($cur.Length -gt $base.Length) {
        if (Test-Path -LiteralPath $cur) {
            if ((Get-Item -LiteralPath $cur -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { return "reparse point on the way: $cur" }
        }
        $cur = [IO.Path]::GetDirectoryName($cur)
    }
    # The lexical checks above cannot see a junction above the base; the real path can.
    try { $real = Get-AdRealPath $full } catch { return "cannot resolve the real path of ${full}: $($_.Exception.Message)" }
    $rb = $script:Ad.RealBases[$base]
    if (-not $rb) { return "no resolved real path for base $base" }
    if (-not (Test-AdUnder $real $rb -OrEqual:($base -ne $script:Ad.Root))) { return "real path $real leaves its root $rb" }
    foreach ($f in $script:Ad.Forbidden) { if ($real -ieq $f) { return "system location: $real" } }
    if ($NoTouch) { return $null }   # e.g. a firewall rule: the file itself is not changed
    foreach ($c in $script:Ad.CoreFiles) {
        if ($full -ieq $c) { return "core-function contract protects $c" }
        if (-not $AllowCoreAncestor -and $c.StartsWith($full + '\', 'OrdinalIgnoreCase')) { return "contains core file $c" }
    }
    foreach ($c in $script:Ad.PreserveFiles) {
        if ($full -ieq $c) { if (-not $EditInPlace) { return "core.preserve protects $c (only ini-set, json-set, preboot-file-edit, a vendor edit type or a hook may edit it in place)" } }
        elseif (-not $AllowCoreAncestor -and $c.StartsWith($full + '\', 'OrdinalIgnoreCase')) { return "contains preserved file $c" }
    }
    if ($script:Ad.OutOfProcessOnly -and $script:Ad.Root -and (Test-AdUnder $full $script:Ad.Root)) {
        return 'riskTier out-of-process-only forbids changes inside the install root'
    }
    $null
}
function Assert-AdPathSafe([string]$path, [switch]$AllowCoreAncestor, [switch]$NoTouch, [switch]$EditInPlace) {
    $r = Get-AdPathRefusal $path -AllowCoreAncestor:$AllowCoreAncestor -NoTouch:$NoTouch -EditInPlace:$EditInPlace
    if ($r) { throw "refused path: $r" }
}
# Stops processes by exact full path. A process of that name whose path cannot be read is an error, not a non-match.
function Stop-AdProcessByPath([string]$path) {
    $leaf = [IO.Path]::GetFileName($path)
    $l = $leaf.ToLowerInvariant()
    if ($script:Ad.CoreProcs -contains $l -and $script:Ad.Restartable -notcontains $l) { throw "refusing to stop core process $leaf (list it in core.restartable if the app relaunches it)" }
    $stem = [IO.Path]::GetFileNameWithoutExtension($leaf)
    $ids = @()
    foreach ($p in @(Get-Process -ErrorAction Stop | Where-Object { $_.ProcessName -ieq $stem })) {
        $pp = $null; try { $pp = $p.Path } catch { }
        if (-not $pp) { throw "cannot read the path of running $leaf (PID $($p.Id)); not stopping or replacing it blind" }
        if ($pp -ieq $path) { $ids += $p.Id }
    }
    foreach ($id in $ids) { Stop-Process -Id $id -Force -ErrorAction Stop }
    if ($ids) {
        Start-Sleep -Milliseconds 400
        $left = @(Get-Process -ErrorAction Stop | Where-Object { $ids -contains $_.Id })
        if ($left) { throw "$leaf (PID $($left[0].Id)) is still running after Stop-Process" }
    }
}
# Running processes whose image is exactly one of $paths: a list of 'name (PID n)'. A process of that name whose
# path cannot be read counts as running (unknown is never read as "not running").
function Get-AdRunningByPath([string[]]$paths) {
    Initialize-AdNative
    $out = @()
    foreach ($path in @($paths | Where-Object { $_ })) {
        $stem = [IO.Path]::GetFileNameWithoutExtension($path)
        foreach ($p in @(Get-Process -ErrorAction Stop | Where-Object { $_.ProcessName -ieq $stem })) {
            $pp = [AppDebloat.Modules]::ImagePath($p.Id)
            if (-not $pp) { $out += "$($p.ProcessName) (PID $($p.Id), path unreadable)" }
            elseif ($pp -ieq $path) { $out += "$($p.ProcessName) (PID $($p.Id))" }
        }
    }
    $out
}
# Kernel-side minimal processes: they hold no user-mode modules, so a refused snapshot of them hides nothing.
$script:AdMinimalProcs = @('System', 'Idle', 'Registry', 'Memory Compression', 'Secure System', 'vmmem', 'vmmemWSL')
# Isolated security processes (VBS trustlets, refused with error 998) and VM memory processes (vmmem*, refused with
# error 5): they run outside the normal user-mode loader and cannot load the app's DLLs.
$script:AdIsolatedProcs = @('LsaIso', 'NgcIso')
# Why an uninspectable process cannot hold the app's code, or $null. The image must be unknown or under System32,
# so an app process that merely borrows one of these names is never exempted.
function Get-AdExemptReason($p) {
    $sys = Get-AdNormal (Join-Path $env:SystemRoot 'System32')
    if ($p.Image -and -not (Test-AdUnder $p.Image $sys)) { return $null }
    if ($script:AdIsolatedProcs -contains $p.Name) { return 'isolated security process (VBS trustlet)' }
    if ($p.Name -like 'vmmem*') { return 'VM memory process' }
    if ($p.Err -eq 998 -and $p.Image) { return 'isolated process under System32 (error 998)' }
    $null
}
# Process-name patterns (from -IgnoreUninspectable and the manifest's checkLoadedExempt) that the loaded-module
# check skips when they cannot be inspected. A process that can be inspected is always checked.
function Test-AdIgnoredUninspectable($p) {
    if (-not $script:Ad) { return $null }
    foreach ($x in @($script:Ad.IgnoreUninspectable)) { if ($p.Name -like $x.Pattern) { return $x.Source } }
    $null
}
# True only when the process seen with start time $start is provably gone: no process has PID $id any more, it has
# exited, or the PID now belongs to a process that started at another time. Anything unreadable is no proof ($false).
function Test-AdProcessGone([int]$id, $start) {
    $q = $null
    try { $q = [Diagnostics.Process]::GetProcessById($id) } catch { return ($_.Exception.GetBaseException() -is [ArgumentException]) }
    try {
        $ex = $false; try { $ex = $q.HasExited } catch { }
        if ($ex) { return $true }
        if ($null -ne $start) { $now = $null; try { $now = $q.StartTime } catch { }; if ($null -ne $now -and $now -ne $start) { return $true } }
        $false
    } finally { $q.Dispose() }
}
# One record per running process: Name, Id, Session, Image, Modules (full paths, or $null when it could not be
# inspected), Err, Protected. Cached per run; -Fresh takes a new snapshot (used right before a folder is replaced).
# A snapshot refused with error 87 or 18 means the process exited meanwhile (scripts/list_modules.ps1), and 299 that
# survives the retries is also what an exited process still held open by another handle reports. Such a process is
# left out when Test-AdProcessGone proves it gone, and stays uninspectable while it still runs.
function Get-AdModuleMap([switch]$Fresh) {
    if (-not $Fresh -and $script:Ad -and $script:Ad.ModMap) { return $script:Ad.ModMap }
    Initialize-AdNative
    if (Test-AdIsAdmin) { try { [Diagnostics.Process]::EnterDebugMode() } catch { } }   # this process's own token only
    $map = New-Object System.Collections.Generic.List[object]
    foreach ($p in [Diagnostics.Process]::GetProcesses()) {
        try {
            $id = $p.Id; if ($id -le 4) { continue }
            $st = $null; try { $st = $p.StartTime } catch { }
            $err = 0; $mods = [AppDebloat.Modules]::List($id, [ref]$err)
            if ($null -eq $mods -and @(87, 18, 299) -contains $err -and (Test-AdProcessGone $id $st)) { continue }
            $sess = -1; try { $sess = $p.SessionId } catch { }
            $prot = if ($null -eq $mods) { [AppDebloat.Modules]::Protection($id) } else { 0 }
            $map.Add([pscustomobject]@{ Name = $p.ProcessName; Id = $id; Session = $sess; Image = [AppDebloat.Modules]::ImagePath($id); Modules = $mods; Err = $err; Protected = ($prot -eq 1) })
        } finally { $p.Dispose() }
    }
    if ($script:Ad) { $script:Ad.ModMap = $map }
    $map
}
# Which processes have a module loaded from under $dir, matched by full module path (case-insensitive prefix on the
# written and on the real path of $dir). Returns @{ Hits; Unknown }. A process that could not be inspected goes to
# Unknown (one that exited during the snapshot is not in the map at all, see Get-AdModuleMap), never to "not
# loaded", except kernel minimal processes and protected (PP/PPL) processes whose image lies
# outside the install root: those load only DLLs signed for their protection level, never the app's own files.
# Processes whose image is in $ExcludeImages are left out (they are stopped before the change). Exempt holds the
# isolated and VM processes that were skipped, Ignored the uninspectable ones skipped by -IgnoreUninspectable or
# checkLoadedExempt; Write-AdModuleExemptions prints both.
function Get-AdLoadedUnder([string]$dir, [string[]]$ExcludeImages = @(), [switch]$Fresh) {
    $pre = @((Get-AdNormal $dir)); try { $r = Get-AdRealPath $dir; if ($pre -notcontains $r) { $pre += $r } } catch { }
    $root = if ($script:Ad) { $script:Ad.Root } else { $null }
    $hits = New-Object System.Collections.Generic.List[string]; $unknown = New-Object System.Collections.Generic.List[string]
    $exempt = New-Object System.Collections.Generic.List[string]; $ignored = New-Object System.Collections.Generic.List[string]
    foreach ($p in (Get-AdModuleMap -Fresh:$Fresh)) {
        if ($p.Image -and @($ExcludeImages | Where-Object { $_ -ieq $p.Image }).Count) { continue }
        if ($null -eq $p.Modules) {
            if ($p.Session -eq 0 -and -not $p.Image -and $script:AdMinimalProcs -contains $p.Name) { continue }
            if ($p.Image -and $p.Protected -and -not ($root -and (Test-AdUnder $p.Image $root -OrEqual))) { continue }
            $why = Get-AdExemptReason $p
            if ($why) { $exempt.Add("$($p.Name) (PID $($p.Id), error $($p.Err): $why)"); continue }
            $src = Test-AdIgnoredUninspectable $p
            if ($src) { $ignored.Add("$($p.Name) (PID $($p.Id), error $($p.Err), by $src)"); continue }
            $unknown.Add("$($p.Name) (PID $($p.Id), error $($p.Err))"); continue
        }
        $short = $null
        foreach ($mp in [AppDebloat.Modules]::Under([string[]]$p.Modules, [string[]]$pre, [ref]$short)) { $hits.Add("$($p.Name) (PID $($p.Id)): $mp") }
        foreach ($mp in @($short)) {
            if (-not $mp) { continue }
            $real = $null; try { $real = Get-AdRealPath $mp } catch { }
            if ($real -and @($pre | Where-Object { Test-AdUnder $real $_ }).Count) { $hits.Add("$($p.Name) (PID $($p.Id)): $mp") }
        }
    }
    @{ Hits = $hits; Unknown = $unknown; Exempt = $exempt; Ignored = $ignored }
}
# Prints which uninspectable processes the module check skipped, once per distinct line per run.
function Write-AdModuleExemptions($lu) {
    foreach ($pair in @(@('exempted (cannot load app code)', $lu.Exempt), @('skipped by choice (uninspectable)', $lu.Ignored))) {
        if (-not @($pair[1]).Count) { continue }
        $line = "loaded-module check $($pair[0]): $(@($pair[1]) -join '; ')"
        if ($script:Ad.Shown.ContainsKey($line)) { continue }
        $script:Ad.Shown[$line] = 1; Say 'INFO' $line
    }
}
# The service, or $null only when the query succeeded and found none. A failed query throws.
function Get-AdService([string]$name) {
    Get-CimInstance -ClassName Win32_Service -Filter ("Name='{0}'" -f ($name -replace "'", "''")) -ErrorAction Stop | Select-Object -First 1
}
# Every scheduled task, from one enumeration: a per-name query reports a miss as an error record, which shows up in
# transcripts and auto.log as a TerminatingError. Any error from the enumeration throws (a failed query is never
# read as absence). Cached while the plan is built ($script:Ad.TaskCacheOn), never across a change.
function Get-AdAllTasks {
    if ($script:Ad -and $script:Ad.TaskCacheOn -and $null -ne $script:Ad.TaskCache) { return $script:Ad.TaskCache }
    $ev = $null
    $all = @(Get-ScheduledTask -ErrorAction SilentlyContinue -ErrorVariable ev)
    if (@($ev).Count) { throw "scheduled task query failed: $(@($ev)[0].Exception.Message)" }
    if ($script:Ad -and $script:Ad.TaskCacheOn) { $script:Ad.TaskCache = $all }
    $all
}
# Scheduled tasks whose folder matches $path and whose name matches $name (wildcards, unless -Exact). -Recurse also
# matches every subfolder of $path. Empty only when none exist.
function Get-AdTasks([string]$path, [string]$name, [switch]$Recurse, [switch]$Exact) {
    if ($Exact) { $path = [WildcardPattern]::Escape($path); $name = [WildcardPattern]::Escape($name) }
    $pp = if ($Recurse) { "$path*" } else { $path }
    @(Get-AdAllTasks | Where-Object { $_.TaskPath -like $pp -and $_.TaskName -like $name })
}
# A task folder as Get-ScheduledTask writes it: leading and trailing backslash.
function Get-AdTaskFolder([string]$p) {
    $p = $p.Trim(); if (-not $p.StartsWith('\')) { $p = '\' + $p }; if (-not $p.EndsWith('\')) { $p += '\' }; $p
}
# Why a recursive taskPath is too broad, or $null: it must start with at least three literal characters and must not
# be able to reach the Windows task folders.
function Get-AdTaskPathRefusal([string]$tp) {
    $f = Get-AdTaskFolder $tp
    if ($f -notmatch '^\\([^\\\*\?\[]+)') { return "taskPath '$tp' must start with a literal vendor folder name, not a wildcard" }
    $head = $Matches[1]
    if ($head.Length -lt 3) { return "taskPath '$tp' must start with at least three literal characters" }
    if ('Microsoft' -like "$head*" -or $head -like 'Microsoft*') { return "taskPath '$tp' could reach \Microsoft\ (Windows tasks)" }
    $null
}
function Get-AdTaskIdentity($t) {
    (@($t.Actions) | ForEach-Object { "$(AdGet $_ 'Execute')|$(AdGet $_ 'Arguments')|$(AdGet $_ 'ClassId')" }) -join ';'
}
# The task list a past elevated enumeration saved for this app: %ProgramData%\AppDebloat\<id>\elevated-tasks.json,
# written by scripts/elevated_readonly.ps1 -Key <id>. Read once per run. Rows = $null when there is no such file.
# Accepts a bare array of rows or {captured_at, tasks: [rows]}; a row names its task as path + name (TaskPath +
# TaskName, or full_path).
function Get-AdSavedTasks {
    if ($null -ne $script:Ad.SavedTasks) { return $script:Ad.SavedTasks }
    $r = @{ Rows = $null; When = $null; Error = $null; Path = (Join-Path $script:Ad.StateDir 'elevated-tasks.json') }
    if (Test-Path -LiteralPath $r.Path -PathType Leaf) {
        try {
            $j = [IO.File]::ReadAllText($r.Path) | ConvertFrom-Json
            $list = if ($j -is [array]) { $j } else { AdGet $j 'tasks' @() }
            $rows = New-Object System.Collections.Generic.List[object]
            foreach ($t in @($list)) {
                if ($null -eq $t) { continue }
                $p = AdGet $t 'path' (AdGet $t 'TaskPath'); $n = AdGet $t 'name' (AdGet $t 'TaskName')
                $fp = AdGet $t 'full_path'
                if (-not $n -and $fp) { $i = "$fp".LastIndexOf('\'); $p = "$fp".Substring(0, $i + 1); $n = "$fp".Substring($i + 1) }
                if (-not $n) { continue }
                $rows.Add([pscustomobject]@{ Path = (Get-AdTaskFolder "$p"); Name = "$n" })
            }
            $r.Rows = $rows.ToArray()
            $dt = [datetime]::MinValue; $ca = AdGet $j 'captured_at'
            $r.When = if ($ca -and [datetime]::TryParse("$ca", [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$dt)) { $dt.ToLocalTime() } else { (Get-Item -LiteralPath $r.Path).LastWriteTime }
        } catch {
            # ConvertFrom-Json appends the document text after the offset; keep only the reason.
            $why = (@("$($_.Exception.Message)" -split '\r?\n')[0] -replace '\s*\(\d+\):.*$', '')
            $r.Rows = $null; $r.Error = "$($r.Path): $($why.Substring(0, [Math]::Min(200, $why.Length)))"
        }
    }
    $script:Ad.SavedTasks = $r
    $r
}
# Suffix for a task-search line. Without elevation Get-ScheduledTask cannot see tasks that only SYSTEM or
# Administrators may read, so a non-elevated search says so, and adds the count of the saved elevated enumeration
# for the same search when one exists. Empty when elevated.
function Get-AdTaskSearchNote([string]$folder, [string]$name, [bool]$recurse) {
    if ($script:Ad.IsAdmin) { return '' }
    $s = ' (not elevated: SYSTEM tasks are invisible)'
    $saved = Get-AdSavedTasks
    if ($saved.Error) { return "$s; last elevated enumeration unreadable: $($saved.Error)" }
    if ($null -eq $saved.Rows) { return $s }
    $pp = if ($recurse) { "$folder*" } else { $folder }
    $hit = @($saved.Rows | Where-Object { $_.Path -like $pp -and $_.Name -like $name -and $_.Name -notlike "$($script:Ad.Prefix)Debloat-*" -and $_.Path -notlike '\Microsoft\*' })
    "$s; last elevated enumeration ($($saved.When.ToString('yyyy-MM-dd HH:mm'))): $($hit.Count) match$(if ($hit.Count -ne 1) { 'es' })" +
        $(if ($hit.Count) { " ($((@($hit | ForEach-Object { "$($_.Path)$($_.Name)" }) | Select-Object -First 5) -join ', '))" } else { '' })
}
# Firewall rules with this display name. A miss is not an error record (SilentlyContinue); any other error throws.
function Get-AdFirewallRules([string]$displayName) {
    $ev = $null
    $r = @(Get-NetFirewallRule -DisplayName $displayName -ErrorAction SilentlyContinue -ErrorVariable ev)
    foreach ($e in @($ev)) { if ("$($e.CategoryInfo.Category)" -ne 'ObjectNotFound') { throw "firewall rule query failed: $($e.Exception.Message)" } }
    $r
}
# The display name of the rule firewall-block-program makes for program $p of action $id.
function Get-AdFirewallRuleName([string]$id, [string]$p) {
    "AppDebloat $($script:Ad.AppId) $id $([IO.Path]::GetFileName($p)) $((Get-AdSha256Text $p.ToLowerInvariant()).Substring(0, 8))"
}
function Set-AdPlaceholder([string]$path, [ValidateSet('Directory', 'File')]$kind) {
    Assert-AdPathSafe $path
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force -Confirm:$false }
    New-Item -ItemType $kind -Path $path -Force | Out-Null
    if ($kind -eq 'File') { (Get-Item -LiteralPath $path -Force).IsReadOnly = $true }
}

# Names that are never IFEO-blocked or killed: shared by Windows or by many vendors.
$script:AdGenericNames = @('explorer.exe', 'svchost.exe', 'ctfmon.exe', 'rundll32.exe', 'regsvr32.exe', 'msiexec.exe', 'cmd.exe',
    'powershell.exe', 'pwsh.exe', 'conhost.exe', 'dllhost.exe', 'taskhostw.exe', 'sihost.exe', 'wscript.exe', 'cscript.exe',
    'mshta.exe', 'update.exe', 'updater.exe', 'setup.exe', 'install.exe', 'installer.exe', 'uninstall.exe', 'uninst.exe',
    'crashpad_handler.exe', 'crashreporter.exe', 'electron.exe', 'node.exe', 'chrome.exe', 'msedge.exe', 'msedgewebview2.exe',
    'java.exe', 'javaw.exe', 'python.exe', 'helper.exe', 'launcher.exe', 'service.exe', 'winlogon.exe', 'lsass.exe',
    'services.exe', 'smss.exe', 'csrss.exe', 'wininit.exe', 'searchhost.exe', 'startmenuexperiencehost.exe', 'textinputhost.exe')

# ------------------------------------------------------------------ ACL (exact deny entries only)
$script:AdDenyWriteRights = [int]([Security.AccessControl.FileSystemRights]'WriteData, AppendData, WriteExtendedAttributes, WriteAttributes')
function Get-AdDenyRights([string]$path, [string]$sid, [int]$inheritance) {
    $sec = (Get-Item -LiteralPath $path -Force).GetAccessControl('Access')
    $sum = 0
    foreach ($r in $sec.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier])) {
        if ("$($r.AccessControlType)" -eq 'Deny' -and $r.IdentityReference.Value -eq $sid -and [int]$r.InheritanceFlags -eq $inheritance -and [int]$r.PropagationFlags -eq 0) {
            $sum = $sum -bor [int]$r.FileSystemRights
        }
    }
    $sum
}
# Adds, or with -Remove takes away, exactly $rights from the explicit deny entry of $sid with these inheritance flags.
# Other entries, and other rights in the same entry, are left as they are.
function Set-AdDenyAce([string]$path, [string]$sid, [int]$rights, [int]$inheritance, [switch]$Remove) {
    $item = Get-Item -LiteralPath $path -Force
    $sec = $item.GetAccessControl('Access')
    $id = New-Object Security.Principal.SecurityIdentifier $sid
    $mk = { param($r) New-Object Security.AccessControl.FileSystemAccessRule($id, [Security.AccessControl.FileSystemRights]$r,
                [Security.AccessControl.InheritanceFlags]$inheritance, [Security.AccessControl.PropagationFlags]::None, [Security.AccessControl.AccessControlType]::Deny) }
    if ($Remove) {
        foreach ($r in @($sec.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier]))) {
            if ("$($r.AccessControlType)" -ne 'Deny' -or $r.IdentityReference.Value -ne $sid -or [int]$r.InheritanceFlags -ne $inheritance -or [int]$r.PropagationFlags -ne 0) { continue }
            if (-not ([int]$r.FileSystemRights -band $rights)) { continue }
            [void]$sec.RemoveAccessRuleSpecific($r)
            $restRights = [int]$r.FileSystemRights -band (-bnot $rights)
            if ($restRights) { $sec.AddAccessRule((& $mk $restRights)) }
        }
    } else { $sec.AddAccessRule((& $mk $rights)) }
    $item.SetAccessControl($sec)
}
# rights "write+protect" also denies these, so the denied user can neither delete the folder's content (a placeholder
# included) nor strip the entry or take ownership.
$script:AdDenyProtectRights = [int]([Security.AccessControl.FileSystemRights]'Delete, DeleteSubdirectoriesAndFiles, ChangePermissions, TakeOwnership')
# Why "write+protect" may not be used on $path for $sid, or $null. The owner of an object keeps an implicit WRITE_DAC
# that no deny entry takes away, and only an enabled SID counts as owner. An Administrators owner therefore lets the
# elevated tool (Administrators enabled) lift and undo exactly its own rights, while the user's filtered token
# (Administrators deny-only) cannot. An owner that is the denied SID could strip the entry; a SYSTEM, TrustedInstaller
# or other owner would lock the elevated tool out of its own entry, since the deny binds the user SID it carries.
function Get-AdProtectRefusal([string]$path, [string]$sid) {
    $own = $null; try { $own = (Get-Item -LiteralPath $path -Force).GetAccessControl('Owner').GetOwner([Security.Principal.SecurityIdentifier]).Value } catch { }
    if (-not $own) { return "rights write+protect on ${path}: its owner cannot be read" }
    if ($own -eq $sid) { return "rights write+protect on ${path}: its owner is the denied SID $sid, which keeps WRITE_DAC and could strip the entry; use rights write" }
    if ($own -ne 'S-1-5-32-544') { return "rights write+protect on ${path}: its owner is $own; only an Administrators (S-1-5-32-544) owner keeps the entry out of the user's reach while the elevated tool can still lift and undo it; use rights write" }
    $null
}
# Every right the tool added for one acl journal entry: the first line's addedRights plus the latest after.rights
# (a later line, written when the tool re-adds rights or a rebuilt manifest asks for more, carries the full set).
function Get-AdAclAdded($e) { [int](AdGet (AdGet $e 'original') 'addedRights' 0) -bor [int](AdGet (AdGet $e 'after') 'rights' 0) }
# Deny entries this tool put on a parent or ancestor folder of $path (active acl: journal entries) bind the elevated
# token too, which carries the same user SID, so the engine could not create or remove its own placeholder inside such
# a folder. Enter-AdAclLift takes away exactly the journaled rights that are present (after a note journal line that
# names them) and returns what it took; Exit-AdAclLift, called from a finally block, puts the same rights back.
function Enter-AdAclLift([string]$path, [string]$actionId, [string]$key) {
    $full = Get-AdNormal $path; $lifts = @()
    foreach ($je in @($script:Ad.Journal.Values)) {
        if ((AdGet $je 'prim') -ne 'acl') { continue }
        $jd = AdGet $je 'data'; $ap = [string](AdGet $jd 'path')
        if (-not $ap -or -not (Test-AdUnder $full (Get-AdNormal $ap)) -or -not (Test-Path -LiteralPath $ap -PathType Container)) { continue }
        $sid = [string](AdGet $jd 'sid'); $inh = [int](AdGet $jd 'inheritance' 0)
        $have = (Get-AdDenyRights $ap $sid $inh) -band (Get-AdAclAdded $je)
        if ($have) { $lifts += [pscustomobject]@{ Path = $ap; Sid = $sid; Inh = $inh; Rights = $have } }
    }
    if (-not $lifts.Count) { return @() }
    $names = @($lifts | ForEach-Object { "acl:$($_.Path)|$($_.Sid) rights $($_.Rights)" })
    Add-AdJournalLine ([ordered]@{ kind = 'note'; ts = (Get-Date -Format s); app = $script:Ad.AppId; actionId = $actionId; key = $key
                                   note = 'own deny entries lifted for the moment to create or remove this placeholder, then put back'; lifted = $names })
    Say 'INFO' "lifting own deny entr$(if ($lifts.Count -gt 1) { 'ies' } else { 'y' }) for the moment to change ${path}: $($names -join '; ')"
    $done = @()
    try { foreach ($l in $lifts) { Set-AdDenyAce $l.Path $l.Sid $l.Rights $l.Inh -Remove; $done += $l } }
    catch { Exit-AdAclLift $done; throw }
    , $done
}
function Exit-AdAclLift($lifts) {
    $bad = @()
    foreach ($l in @($lifts)) {
        if ($null -eq $l) { continue }
        try { Set-AdDenyAce $l.Path $l.Sid $l.Rights $l.Inh } catch { $bad += "$($l.Path) for $($l.Sid): $($_.Exception.Message)" }
    }
    if ($bad.Count) { throw "could not put back own deny entr$(if ($bad.Count -gt 1) { 'ies' } else { 'y' }) ($($bad -join '; ')); the acl-deny-write action re-adds them on its next run" }
}

# ------------------------------------------------------------------ registry
function Open-AdHive([string]$hive, $view = 64) {
    $h = switch ($hive) { 'HKLM' { [Microsoft.Win32.RegistryHive]::LocalMachine } 'HKCU' { [Microsoft.Win32.RegistryHive]::CurrentUser } default { throw "unsupported hive '$hive'" } }
    $v = if ("$view" -eq '32') { [Microsoft.Win32.RegistryView]::Registry32 } else { [Microsoft.Win32.RegistryView]::Registry64 }
    [Microsoft.Win32.RegistryKey]::OpenBaseKey($h, $v)
}
function Split-AdRegPath([string]$p) {
    if ($p -match '^(HKLM|HKEY_LOCAL_MACHINE|HKLM:)\\(.+)$') { return @('HKLM', $Matches[2].TrimEnd('\')) }
    if ($p -match '^(HKCU|HKEY_CURRENT_USER|HKCU:)\\(.+)$') { return @('HKCU', $Matches[2].TrimEnd('\')) }
    throw "registry path must start with HKLM\ or HKCU\: $p"
}
# Binary (and None) data travels as a lowercase hex string: in the manifest, the journal and every comparison.
# ConvertTo-AdHex accepts '03 00 00 00', '03,00', '03-00' or 'hex:0300' and throws on anything that is not whole bytes.
function ConvertTo-AdHex($v) {
    # A journal from engine 1.5 or older holds the bytes as numbers; AdGet hands a one-byte array back as a bare number.
    if (($v -is [array] -and $v -isnot [byte[]]) -or $v -is [int] -or $v -is [long]) { $v = [byte[]]@($v) }
    if ($v -is [byte[]]) { return ([BitConverter]::ToString($v) -replace '-', '').ToLowerInvariant() }
    $s = ("$v" -replace '^(?i)hex:', '' -replace '[\s,\-]', '').ToLowerInvariant()
    if ($s -notmatch '^([0-9a-f]{2})*$') { throw "not a hex byte string: '$v'" }
    $s
}
function ConvertFrom-AdHex($v) {
    $s = ConvertTo-AdHex $v; $b = New-Object byte[] ($s.Length / 2)
    for ($i = 0; $i -lt $b.Length; $i++) { $b[$i] = [Convert]::ToByte($s.Substring(2 * $i, 2), 16) }
    , $b
}
function Get-AdRegValue([string]$hive, $view, [string]$sub, [string]$name) {
    $b = Open-AdHive $hive $view; $k = $b.OpenSubKey($sub)
    $r = @{ keyExisted = [bool]$k; exists = $false; value = $null; kind = $null }
    if ($k) {
        if ($k.GetValueNames() -contains $name) {
            $r.exists = $true
            $r.kind = "$($k.GetValueKind($name))"
            $r.value = $k.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            if ($r.value -is [byte[]]) { $r.value = ConvertTo-AdHex $r.value }
        }
        $k.Close()
    }
    $b.Close(); $r
}
function Set-AdRegValue([string]$hive, $view, [string]$sub, [string]$name, $value, [string]$kind) {
    $b = Open-AdHive $hive $view; $k = $b.CreateSubKey($sub)
    try {
        $rk = [Microsoft.Win32.RegistryValueKind]$kind
        if ($kind -eq 'Binary' -or $kind -eq 'None') { $v = ConvertFrom-AdHex $value }
        else { $v = switch ($kind) { 'DWord' { [int]$value } 'QWord' { [long]$value } 'MultiString' { [string[]]@($value) } default { [string]$value } } }
        $k.SetValue($name, $v, $rk)
    } finally { $k.Close(); $b.Close() }
}
# Registry data as a summary for plan, journal and undo messages: its kind and size, never the text or bytes (a Run
# value's command line can carry a token); only a DWord or QWord number is printed. The data itself stays in 'original'.
function Format-AdRegData($kind, $value) {
    switch ("$kind") {
        { @('DWord', 'QWord') -contains $_ } { return "$kind $value" }
        'MultiString' { return "MultiString, $(@($value | Where-Object { $null -ne $_ }).Count) string(s)" }
        { @('Binary', 'None') -contains $_ } { return "$kind, $(if ($value -is [string]) { [int]($value.Length / 2) } else { @($value | Where-Object { $null -ne $_ }).Count }) byte(s)" }
    }
    "$kind, $("$value".Length) chars"
}
function Test-AdRegKey([string]$hive, $view, [string]$sub) {
    $b = Open-AdHive $hive $view; $k = $b.OpenSubKey($sub); $ok = [bool]$k; if ($k) { $k.Close() }; $b.Close(); $ok
}
function Get-AdRegSubKeys([string]$hive, $view, [string]$sub) {
    $b = Open-AdHive $hive $view; $k = $b.OpenSubKey($sub); $n = @()
    if ($k) { $n = @($k.GetSubKeyNames()); $k.Close() }
    $b.Close(); $n
}
$script:AdRegShallow = @('software', 'software\classes', 'software\classes\clsid', 'software\classes\wow6432node',
    'software\classes\wow6432node\clsid', 'software\microsoft', 'software\wow6432node', 'system', 'system\currentcontrolset',
    'system\currentcontrolset\services', 'software\microsoft\windows\currentversion', 'software\microsoft\windows\currentversion\run')
function Get-AdRegKeyRefusal([string]$sub) {
    $s = $sub.Trim('\').ToLowerInvariant()
    if (($s -split '\\').Count -lt 3) { return "registry key too shallow: $sub" }
    if ($script:AdRegShallow -contains $s) { return "registry key is a shared root: $sub" }
    if ($s -like 'system\currentcontrolset\services\*') { return 'use service-disable for services, never delete them' }
    $null
}
# Every existing key that $sub names: a segment may hold * and ? (matched against the subkey names one level down).
function Resolve-AdRegKeys([string]$hive, $view, [string]$sub) {
    $cur = @('')
    foreach ($seg in $sub.Trim('\').Split('\')) {
        $next = @()
        foreach ($c in $cur) {
            if ($seg -match '[\*\?]') {
                $p = $seg.Replace('[', '`[').Replace(']', '`]')
                foreach ($n in (Get-AdRegSubKeys $hive $view $c)) { if ($n -like $p) { $next += $(if ($c) { "$c\$n" } else { $n }) } }
            } else { $next += $(if ($c) { "$c\$seg" } else { $seg }) }
        }
        $cur = $next; if (-not $cur.Count) { return }
    }
    foreach ($c in $cur) { if (Test-AdRegKey $hive $view $c) { $c } }
}
# Values that are shared by every app (or by Windows itself) are never deleted, whatever the manifest says. The
# patterns match the end of the key path, so the same refusals hold in any registry view.
$script:AdRegValueProtected = @(
    @('(^|\\)system\\(currentcontrolset|controlset\d{3})(\\|$)', 'values under SYSTEM\CurrentControlSet are never deleted (services: use service-disable)'),
    @('\\microsoft\\windows nt\\currentversion\\(winlogon|windows)$', 'Winlogon and Windows NT\CurrentVersion\Windows values (Shell, Userinit, AppInit_DLLs) are shared by every app'),
    @('\\explorer\\(user )?shell folders$', 'shell folder values locate the user''s known folders'))
$script:AdEnvProtected = @('path', 'pathext', 'temp', 'tmp', 'psmodulepath', 'comspec', 'windir')
# A Run, RunOnce or RunServices key (also under Policies\Explorer). Its values start programs at logon, so only a value
# that starts a program under the install root or an allowedRoots entry may be deleted.
$script:AdRunKeyPattern = '(?i)(^|\\)microsoft\\windows\\currentversion\\(policies\\explorer\\)?run(once|services|servicesonce)?$'
# Why the value $name of key $sub (current data $cur from Get-AdRegValue) may not be deleted, or $null.
function Get-AdRegValueRefusal([string]$sub, [string]$name, $cur) {
    $s = $sub.Trim('\').ToLowerInvariant()
    if (($s -split '\\').Count -lt 2 -and $s -ne 'environment') { return "registry key too shallow: $sub" }
    if (-not $name) { return 'the default value is never deleted (use reg-set or reg-delete-key)' }
    foreach ($p in $script:AdRegValueProtected) { if ($s -match $p[0]) { return $p[1] } }
    if ($s -match '(^|\\)environment$' -and $script:AdEnvProtected -contains $name.ToLowerInvariant()) { return "environment variable $name is shared by every program" }
    if ($cur.kind -eq 'Unknown') { return "its data kind cannot be journaled, so it could not be restored" }
    if ($s -notmatch $script:AdRunKeyPattern) { return $null }
    $exe = if (@('String', 'ExpandString') -contains $cur.kind) { Get-AdCommandExe ([string]$cur.value) } else { $null }
    if (-not $exe -or -not [IO.Path]::IsPathRooted($exe)) { return "Run value $name ($(Format-AdRegData $cur.kind $cur.value)$(if ($exe -match '(?i)\.exe$') { ", program $exe" })) names no full program path; only a value that starts a program under the install root or an allowedRoots entry is deleted" }
    try { $full = Get-AdNormal $exe } catch { return "Run value $name names an invalid path '$exe'" }
    foreach ($b in $script:Ad.Bases) { if (Test-AdUnder $full $b -OrEqual) { return $null } }
    $real = $null; try { $real = Get-AdRealPath $full } catch { }
    if ($real) { foreach ($rb in @($script:Ad.RealBases.Values)) { if (Test-AdUnder $real $rb -OrEqual) { return $null } } }
    "Run value $name starts $full, which is outside the install root and allowedRoots"
}
# Where browser-ext-block writes and reads. Policy and UserPolicy: the machine (HKLM) and user (HKCU) policy keys the
# browser reads. External: the keys through which an installer registers an extension for side-loading (removeExternal).
function New-AdBrowserSpec([string]$label, [string]$policy, [string]$vendor) {
    @{ Label = $label; Policy = @('HKLM', 64, "SOFTWARE\Policies\$policy"); UserPolicy = @('HKCU', 64, "Software\Policies\$policy")
       External = @(@('HKLM', 64, "SOFTWARE\$vendor\Extensions"), @('HKLM', 32, "SOFTWARE\$vendor\Extensions"), @('HKCU', 64, "Software\$vendor\Extensions")) }
}
$script:AdBrowsers = [ordered]@{ chrome = (New-AdBrowserSpec 'Chrome' 'Google\Chrome' 'Google\Chrome'); edge = (New-AdBrowserSpec 'Edge' 'Microsoft\Edge' 'Microsoft\Edge') }
# The shallowest key on the way to $sub that does not exist (what CreateSubKey would create), or $null.
function Get-AdRegMissingFrom([string]$hive, $view, [string]$sub) {
    $path = ''
    foreach ($seg in $sub.Trim('\').Split('\')) { $path = if ($path) { "$path\$seg" } else { $seg }; if (-not (Test-AdRegKey $hive $view $path)) { return $path } }
    $null
}
# Deletes $leaf and then each parent up to and including $top, while the key is empty; stops at the first key that
# holds anything. Used only for keys the journal shows the tool created.
function Remove-AdEmptyRegKeys([string]$hive, $view, [string]$leaf, [string]$top) {
    if (-not $top -or -not ($leaf -ieq $top -or $leaf.StartsWith("$top\", 'OrdinalIgnoreCase'))) { return }
    $cur = $leaf
    while ($true) {
        $b = Open-AdHive $hive $view
        try {
            $k = $b.OpenSubKey($cur)
            if ($k) { $empty = ($k.ValueCount -eq 0 -and $k.SubKeyCount -eq 0); $k.Close(); if (-not $empty) { return }; $b.DeleteSubKey($cur, $false) }
        } finally { $b.Close() }
        if ($cur -ieq $top) { return }
        $cur = $cur.Substring(0, $cur.LastIndexOf('\'))
    }
}

# ------------------------------------------------------------------ INI editor (self-contained: copied into pre-logon tasks)
# $Triples: array of @(section, key, value); value $null removes the key. Returns @{ Diff; Original } where
# Original holds triples with the values found before the edit ($null = was absent). Writes only when $Write.
# A BOM decides the encoding; without one, $Encoding (utf-8, utf-16le, or a code page name or number such as gbk
# or 936) is used, else byte-preserving Latin-1 (safe for ASCII keys and values in any single-byte or UTF-8 file).
# $DropEmpty: sections whose header is removed when no key is left in them (undo of a section the tool created).
function Update-AdIni([string]$Path, $Triples, [bool]$Write, [string]$Encoding = '', [string[]]$DropEmpty = @()) {
    $raw = [IO.File]::ReadAllBytes($Path); $skip = 0
    if ($raw.Length -ge 2 -and $raw[0] -eq 0xFF -and $raw[1] -eq 0xFE) { $enc = [Text.Encoding]::Unicode; $skip = 2 }
    elseif ($raw.Length -ge 3 -and $raw[0] -eq 0xEF -and $raw[1] -eq 0xBB -and $raw[2] -eq 0xBF) { $enc = New-Object Text.UTF8Encoding $false; $skip = 3 }
    elseif ($Encoding -and $Encoding -ne 'auto') {
        $enc = switch ($Encoding) { 'utf-8' { New-Object Text.UTF8Encoding $false, $true } 'utf-16le' { [Text.Encoding]::Unicode }
                                    default { $cp = 0; if ([int]::TryParse($Encoding, [ref]$cp)) { [Text.Encoding]::GetEncoding($cp) } else { [Text.Encoding]::GetEncoding($Encoding) } } }
    }
    else { $enc = [Text.Encoding]::GetEncoding(28591) }
    $text = $enc.GetString($raw, $skip, $raw.Length - $skip)
    $nl = if ($text -match "`r`n") { "`r`n" } else { "`n" }
    $want = @{}; $order = New-Object System.Collections.Generic.List[string]
    foreach ($t in @($Triples)) {
        $sec = [string]$t[0]; if (-not $want.ContainsKey($sec)) { $want[$sec] = [ordered]@{}; $order.Add($sec) }
        $want[$sec][[string]$t[1]] = $t[2]
    }
    $orig = @{}; foreach ($sec in $order) { foreach ($k in $want[$sec].Keys) { $orig["$sec|$k"] = $null } }
    $out = New-Object System.Collections.Generic.List[string]; $diff = New-Object System.Collections.Generic.List[string]
    $seen = @{}; $secSeen = @{}; $cur = $null
    $flush = {
        if ($null -ne $cur -and $want.ContainsKey($cur)) {
            $blank = 0; while ($out.Count -gt 0 -and $out[$out.Count - 1].Trim() -eq '') { $out.RemoveAt($out.Count - 1); $blank++ }
            foreach ($k in $want[$cur].Keys) {
                $v = $want[$cur][$k]
                if ($null -ne $v -and -not $seen.ContainsKey("$cur|$k")) { $out.Add("$k=$v"); $diff.Add("[$cur] +$k=$v"); $seen["$cur|$k"] = 1 }
            }
            for ($i = 0; $i -lt $blank; $i++) { $out.Add('') }
        }
    }
    foreach ($ln in [regex]::Split($text, '\r?\n')) {
        $s = $ln.Trim()
        if ($s -match '^\[(.+)\]$') { . $flush; $cur = $Matches[1]; $secSeen[$cur] = 1; $out.Add($ln); continue }
        if ($null -ne $cur -and $want.ContainsKey($cur) -and $s -match '^([^=;#]+?)\s*=(.*)$' -and $want[$cur].Contains($Matches[1])) {
            $k = $Matches[1]; $v = $Matches[2]; $w = $want[$cur][$k]
            if (-not $seen.ContainsKey("$cur|$k")) { $orig["$cur|$k"] = $v }
            $seen["$cur|$k"] = 1
            if ($null -eq $w) { $diff.Add("[$cur] -$k"); continue }
            if ($v -ne [string]$w) { $diff.Add("[$cur] $k $v->$w"); $ln = "$k=$w" }
        }
        $out.Add($ln)
    }
    . $flush
    for ($i = $out.Count - 1; $i -ge 0; $i--) {
        if ($out[$i].Trim() -notmatch '^\[(.+)\]$' -or $DropEmpty -notcontains $Matches[1]) { continue }
        $name = $Matches[1]
        $j = $i + 1; while ($j -lt $out.Count -and $out[$j].Trim() -eq '') { $j++ }
        if ($j -ge $out.Count -or $out[$j].Trim() -match '^\[.+\]$') { $diff.Add("-[$name]"); $out.RemoveAt($i) }
    }
    # New sections go before the file's trailing newline, so the file keeps ending the way it did.
    $tail = 0; while ($out.Count -gt 1 -and $out[$out.Count - 1] -eq '') { $out.RemoveAt($out.Count - 1); $tail++ }
    foreach ($sec in $order) {
        if ($secSeen.ContainsKey($sec)) { continue }
        $adds = @($want[$sec].Keys | Where-Object { $null -ne $want[$sec][$_] })
        if ($adds) { $out.Add("[$sec]"); foreach ($k in $adds) { $out.Add("$k=$($want[$sec][$k])"); $diff.Add("[$sec] +$k=$($want[$sec][$k])") } }
    }
    for ($i = 0; $i -lt $tail; $i++) { $out.Add('') }
    if ($Write -and $diff.Count) {
        $f = Get-Item -LiteralPath $Path -Force; if ($f.IsReadOnly) { $f.IsReadOnly = $false }
        $body = $enc.GetBytes(($out -join $nl))
        $pre = [byte[]]@(); if ($skip -eq 2) { $pre = [byte[]](0xFF, 0xFE) } elseif ($skip -eq 3) { $pre = [byte[]](0xEF, 0xBB, 0xBF) }
        $tmp = "$Path.adtmp"
        [IO.File]::WriteAllBytes($tmp, [byte[]]($pre + $body))
        [IO.File]::Replace($tmp, $Path, [NullString]::Value)
    }
    $o = @(); foreach ($key in $orig.Keys) { $i = $key.IndexOf('|'); $o += , @($key.Substring(0, $i), $key.Substring($i + 1), $orig[$key]) }
    @{ Diff = @($diff); Original = $o; Sections = @($secSeen.Keys) }
}

# ------------------------------------------------------------------ JSON settings (json-set)
# Text of a JSON file with its encoding: a BOM decides, otherwise strict UTF-8 (anything else is refused).
function Read-AdTextFile([string]$path) {
    $raw = [IO.File]::ReadAllBytes($path); $skip = 0; $pre = [byte[]]@()
    if ($raw.Length -ge 3 -and $raw[0] -eq 0xEF -and $raw[1] -eq 0xBB -and $raw[2] -eq 0xBF) { $enc = New-Object Text.UTF8Encoding $false, $true; $skip = 3 }
    elseif ($raw.Length -ge 2 -and $raw[0] -eq 0xFF -and $raw[1] -eq 0xFE) { $enc = [Text.Encoding]::Unicode; $skip = 2 }
    else { $enc = New-Object Text.UTF8Encoding $false, $true }
    if ($skip) { $pre = [byte[]]$raw[0..($skip - 1)] }
    try { $text = $enc.GetString($raw, $skip, $raw.Length - $skip) } catch { throw "$path is not valid UTF-8 or UTF-16 text" }
    @{ Text = $text; Enc = $enc; Pre = $pre }
}
# Writes through a temp file and [IO.File]::Replace, keeping the original BOM and encoding.
function Write-AdTextFile([string]$path, [string]$text, $doc) {
    $f = Get-Item -LiteralPath $path -Force; if ($f.IsReadOnly) { $f.IsReadOnly = $false }
    $tmp = "$path.adtmp"
    [IO.File]::WriteAllBytes($tmp, [byte[]]($doc.Pre + $doc.Enc.GetBytes($text)))
    [IO.File]::Replace($tmp, $path, [NullString]::Value)
}
function ConvertFrom-AdJsonPointer([string]$ptr) {
    if (-not $ptr -or -not $ptr.StartsWith('/')) { throw "JSON pointer must start with '/': '$ptr'" }
    return , ([string[]]@($ptr.Substring(1).Split('/') | ForEach-Object { $_.Replace('~1', '/').Replace('~0', '~') }))
}
# onlyWhenNotRunning entries of an action as full paths (tokens expanded).
function Get-AdOwnerPaths($a) { @(@(AdGet $a 'onlyWhenNotRunning' @()) | Where-Object { $_ } | ForEach-Object { Get-AdNormal (Expand-AdPath $_) }) }
# Canonical JSON text of a manifest value (strings re-quoted with minimal escapes, no whitespace).
function ConvertTo-AdJsonCanon($v) {
    Initialize-AdNative
    [AppDebloat.JsonPtr]::Canon((ConvertTo-Json -InputObject $v -Compress -Depth 20))
}
# The member text the tool inserts when segs[$depth..] are missing: "seg":{"next":...value}.
function New-AdJsonMember([string[]]$segs, [int]$depth, [string]$canon) {
    $v = $canon
    for ($i = $segs.Count - 1; $i -gt $depth; $i--) { $v = '{' + [AppDebloat.JsonPtr]::Quote($segs[$i]) + ':' + $v + '}' }
    @{ Key = [AppDebloat.JsonPtr]::Quote($segs[$depth]); Value = $v }
}

# ------------------------------------------------------------------ vendor edits
# file-text-append, xml-attr-set, file-text-replace, asar-edit and byte-patch edit a vendor file in place. Each pins
# the analysed original by sha256 (expectSha256): a file is edited only while it holds one of those originals or a
# state the tool itself wrote over one (several actions may chain on one file); anything else is drift and FAILs.
# The new bytes are computed in memory, the state before the edit is kept in backup\ under its sha256 (hash-checked),
# the journal line is written, and only then is the file replaced through a temp file and [IO.File]::Replace.
$script:AdVeditTypes = @('file-text-append', 'xml-attr-set', 'file-text-replace', 'asar-edit', 'byte-patch')
$script:AdStubKinds = @('empty-html', 'empty-png', 'empty', 'noop-exe')
function Get-AdShaBytes([byte[]]$b) {
    $s = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($s.ComputeHash($b)).Replace('-', '') } finally { $s.Dispose() }
}
function Get-AdShort([string]$sha) { if ($sha) { $sha.Substring(0, [Math]::Min(8, $sha.Length)).ToLowerInvariant() } else { 'none' } }
function Get-AdClip($s) { $t = ("$s" -replace '\s+', ' ').Trim(); if ($t.Length -gt 60) { $t.Substring(0, 57) + '...' } else { $t } }
# Encoding by manifest name (utf-8, utf-16le, or a code page name or number such as gbk or 936); invalid bytes throw.
function Get-AdEncodingByName([string]$name) {
    if ($name -eq 'utf-8') { return (New-Object Text.UTF8Encoding $false, $true) }
    if ($name -eq 'utf-16le') { return (New-Object Text.UnicodeEncoding $false, $false, $true) }
    $cp = 0
    if ([int]::TryParse($name, [ref]$cp)) { return [Text.Encoding]::GetEncoding($cp, [Text.EncoderFallback]::ExceptionFallback, [Text.DecoderFallback]::ExceptionFallback) }
    [Text.Encoding]::GetEncoding($name, [Text.EncoderFallback]::ExceptionFallback, [Text.DecoderFallback]::ExceptionFallback)
}
# Text of a vendor file and how to write it back: a BOM decides, then the action's encoding, then strict UTF-8, and
# otherwise Latin-1, which keeps every byte (added text must then be ASCII). The text must encode back to exactly the
# bytes it came from, so an edit never changes a byte it does not touch. Nl is the file's newline style.
function ConvertFrom-AdVendorText([byte[]]$raw, [string]$encoding, [string]$what) {
    Initialize-AdNative
    $skip = 0; $latin = $false
    if ($raw.Length -ge 3 -and $raw[0] -eq 0xEF -and $raw[1] -eq 0xBB -and $raw[2] -eq 0xBF) { $enc = New-Object Text.UTF8Encoding $false, $true; $skip = 3; $name = 'UTF-8 with BOM' }
    elseif ($raw.Length -ge 2 -and $raw[0] -eq 0xFF -and $raw[1] -eq 0xFE) { $enc = New-Object Text.UnicodeEncoding $false, $false, $true; $skip = 2; $name = 'UTF-16LE with BOM' }
    elseif ($raw.Length -ge 2 -and $raw[0] -eq 0xFE -and $raw[1] -eq 0xFF) { $enc = New-Object Text.UnicodeEncoding $true, $false, $true; $skip = 2; $name = 'UTF-16BE with BOM' }
    elseif ($encoding -and $encoding -ne 'auto') { $enc = Get-AdEncodingByName $encoding; $name = $encoding }
    else {
        $enc = New-Object Text.UTF8Encoding $false, $true; $name = 'UTF-8'
        try { [void]$enc.GetString($raw) } catch { $enc = [Text.Encoding]::GetEncoding(28591); $name = 'Latin-1, bytes kept'; $latin = $true }
    }
    try { $text = $enc.GetString($raw, $skip, $raw.Length - $skip) } catch { throw "$what does not decode as $name; set the action's encoding" }
    if (-not [AppDebloat.Bytes]::EqualAt($raw, $skip, $enc.GetBytes($text))) { throw "$what does not encode back to the same bytes as $name; set the action's encoding" }
    $pre = [byte[]]@(); if ($skip) { $pre = [AppDebloat.Bytes]::Slice($raw, 0, $skip) }
    $nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    @{ Text = $text; Enc = $enc; Pre = $pre; Name = $name; Latin1 = $latin; Nl = $nl }
}
function ConvertTo-AdVendorBytes([string]$text, $doc) { [AppDebloat.Bytes]::Concat([byte[][]]@($doc.Pre, $doc.Enc.GetBytes($text))) }
function Assert-AdAsciiForLatin1($doc, [string]$s, [string]$what) {
    if ($doc.Latin1 -and $s -match '[^\x00-\x7F]') { throw "$what is not UTF-8 and the action sets no encoding, so only ASCII text can be written into it" }
}
# Comment style that marks an appended block: the action's 'comment', else the file extension (css, js, html).
function Get-AdCommentStyle([string]$name, $given) {
    if ($given) { return [string]$given }
    switch -Regex ([IO.Path]::GetExtension($name).ToLowerInvariant()) { '^\.css$' { 'css' } '^\.[mc]?js$' { 'js' } '^\.html?$' { 'html' } default { $null } }
}
function Get-AdVeditMarks([string]$style, [string]$id) {
    $tag = "AppDebloat:$($script:Ad.AppId):$id"
    if ($style -eq 'html') { return @("<!-- $tag begin -->", "<!-- $tag end -->") }
    @("/* $tag begin */", "/* $tag end */")
}
function Get-AdOrdinalCount([string]$s, [string]$f) {
    $n = 0; $i = 0
    while (($i = $s.IndexOf($f, $i, [StringComparison]::Ordinal)) -ge 0) { $n++; $i += $f.Length }
    $n
}
# One text edit: 'append' (a block between marker comments at the end, in the file's newline style), or 'find'
# (literal, ordinal) or 'regex' replaced by 'replace', where the number of matches must equal 'count' (default 1).
function Invoke-AdTextEdit([string]$text, $e, $doc, [string]$name, [string]$id, [string]$what) {
    $ap = AdGet $e 'append'
    if ($null -ne $ap) {
        $style = Get-AdCommentStyle $name (AdGet $e 'comment')
        if (-not $style) { throw "$what`: the action must say which comment style marks the block (comment: css, js or html)" }
        $m = Get-AdVeditMarks $style $id
        $ins = $m[0] + $doc.Nl + (("$ap" -replace "`r`n", "`n") -replace "`n", $doc.Nl) + $doc.Nl + $m[1] + $doc.Nl
        Assert-AdAsciiForLatin1 $doc $ins $what
        $sep = if ($text.Length -and -not $text.EndsWith("`n", [StringComparison]::Ordinal)) { $doc.Nl } else { '' }
        return $text + $sep + $ins
    }
    $count = [int](AdGet $e 'count' 1); $rep = [string](AdGet $e 'replace' '')
    Assert-AdAsciiForLatin1 $doc $rep $what
    $f = AdGet $e 'find'
    if ($null -ne $f) {
        $n = Get-AdOrdinalCount $text ([string]$f)
        if ($n -ne $count) { throw "$what holds '$(Get-AdClip $f)' $n time(s), not $count; not edited (re-run the ad sweep)" }
        return $text.Replace([string]$f, $rep)
    }
    $rx = [regex]::new([string](AdGet $e 'regex'), [Text.RegularExpressions.RegexOptions]::None, [TimeSpan]::FromSeconds(10))
    $n = $rx.Matches($text).Count
    if ($n -ne $count) { throw "$what matches /$(Get-AdClip (AdGet $e 'regex'))/ $n time(s), not $count; not edited (re-run the ad sweep)" }
    $rx.Replace($text, $rep)
}
function ConvertTo-AdXmlValue([string]$v, [string]$q) {
    $v = $v.Replace('&', '&amp;').Replace('<', '&lt;')
    if ($q -eq "'") { return $v.Replace("'", '&apos;') }
    $v.Replace('"', '&quot;')
}
# xml-attr-set: the start tags whose attribute match.attr (any case) holds match.value exactly, optionally only
# elements named match.tag, must number 'count'. In each, 'set' values replace the value between the existing quotes
# (the attribute keeps its spelling) or add name="value" after the last attribute; 'remove' cuts the attribute with
# the whitespace before it. Nothing outside those tags changes.
function Invoke-AdXmlAttrEdit([string]$text, $op, $doc, [string]$what) {
    Initialize-AdNative
    try { $tags = [AppDebloat.XmlScan]::StartTags($text) } catch { throw "$what`: $($_.Exception.GetBaseException().Message)" }
    $m = AdGet $op 'match'; $ma = [string](AdGet $m 'attr'); $mv = [string](AdGet $m 'value'); $mt = [string](AdGet $m 'tag' '')
    $hits = @(foreach ($t in $tags) {
        if ($mt -and $t.Name -ine $mt) { continue }
        foreach ($x in $t.Attrs) { if ($x.Name -ieq $ma -and $text.Substring($x.ValStart, $x.ValEnd - $x.ValStart) -ceq $mv) { $t; break } }
    })
    $count = [int](AdGet $op 'count' 1)
    if ($hits.Count -ne $count) { throw "$what has $($hits.Count) start tag(s)$(if ($mt) { " <$mt>" }) with $ma=""$mv"", not $count; not edited (re-run the ad sweep)" }
    $pairs = @(); $set = AdGet $op 'set'
    if ($set) { foreach ($p in $set.PSObject.Properties) { $pairs += , @($p.Name, [string]$p.Value); Assert-AdAsciiForLatin1 $doc ([string]$p.Value) $what } }
    $remove = @(AdGet $op 'remove' @())
    $sb = New-Object Text.StringBuilder $text
    for ($i = $hits.Count - 1; $i -ge 0; $i--) {
        $t = $hits[$i]; $ops = @(); $add = ''
        foreach ($p in $pairs) {
            $x = @($t.Attrs | Where-Object { $_.Name -ieq $p[0] })[0]
            if ($x) { $ops += , @($x.ValStart, $x.ValEnd, (ConvertTo-AdXmlValue $p[1] ([string]$x.Quote))) }
            else { $add += " $($p[0])=""$(ConvertTo-AdXmlValue $p[1] '"')""" }
        }
        foreach ($r in $remove) { foreach ($x in @($t.Attrs | Where-Object { $_.Name -ieq $r })) { $ops += , @($x.Start, $x.End, '') } }
        if ($add) { $at = if ($t.Attrs.Count) { $t.Attrs[$t.Attrs.Count - 1].End } else { $t.NameEnd }; $ops += , @($at, $at, $add) }
        # Right to left, so earlier spans stay valid; an insertion after the last attribute goes before its removal.
        foreach ($o in @($ops | Sort-Object -Property @{ Expression = { $_[0] } }, @{ Expression = { $_[1] - $_[0] } } -Descending)) {
            [void]$sb.Remove($o[0], $o[1] - $o[0]); [void]$sb.Insert($o[0], $o[2])
        }
    }
    $sb.ToString()
}

# ASAR: uint32 4 and uint32 H (the size of the header pickle), then the header pickle (uint32 payload size, uint32
# string length, the JSON header in UTF-8, zero padding to 4 bytes), then the file data; header offsets count from
# 8 + H. An edited entry's new bytes are appended after the data and only its offset, size and integrity change, so
# every other entry keeps its bytes and its offset; the unpacked folder next to the archive is never touched.
function Read-AdAsarHeader([byte[]]$raw, [string]$what) {
    if ($raw.Length -lt 16 -or [BitConverter]::ToUInt32($raw, 0) -ne 4) { throw "$what is not an asar archive" }
    $h = [long][BitConverter]::ToUInt32($raw, 4); $pay = [long][BitConverter]::ToUInt32($raw, 8); $len = [long][BitConverter]::ToUInt32($raw, 12)
    if ($pay -ne $h - 4 -or $len -gt $pay - 4 -or 8 + $h -gt $raw.Length) { throw "$what has a damaged asar header" }
    try { $hdr = (New-Object Text.UTF8Encoding $false, $true).GetString($raw, 16, [int]$len) } catch { throw "$what has an asar header that is not UTF-8" }
    @{ Header = $hdr; DataStart = 8 + $h; DataLen = $raw.Length - (8 + $h) }
}
function New-AdAsarHeaderBytes([string]$hdr) {
    $s = (New-Object Text.UTF8Encoding $false).GetBytes($hdr)
    $pay = 4 + $s.Length + ((4 - ($s.Length % 4)) % 4)
    $o = New-Object byte[] (12 + $pay)
    [BitConverter]::GetBytes([uint32]4).CopyTo($o, 0); [BitConverter]::GetBytes([uint32](4 + $pay)).CopyTo($o, 4)
    [BitConverter]::GetBytes([uint32]$pay).CopyTo($o, 8); [BitConverter]::GetBytes([uint32]$s.Length).CopyTo($o, 12)
    [Buffer]::BlockCopy($s, 0, $o, 16, $s.Length)
    , $o
}
function Get-AdJsonMember([string]$obj, [string[]]$segs) {
    $l = [AppDebloat.JsonPtr]::Find($obj, $segs)
    if ($l.Found) { return @{ Start = $l.ValStart; End = $l.ValEnd; Text = $obj.Substring($l.ValStart, $l.ValEnd - $l.ValStart) } }
    $null
}
function Get-AdAsarEntry([string]$hdr, [string]$entry, [string]$what) {
    $segs = @(); foreach ($p in $entry.Split('/')) { $segs += 'files'; $segs += $p }
    try { $l = [AppDebloat.JsonPtr]::Find($hdr, [string[]]$segs) } catch { throw "$what has an asar header the engine cannot read: $($_.Exception.GetBaseException().Message)" }
    if (-not $l.Found) { throw "$what has no entry $entry" }
    $obj = $hdr.Substring($l.ValStart, $l.ValEnd - $l.ValStart)
    if (-not $obj.StartsWith('{')) { throw "$entry in $what is not a file entry" }
    if (Get-AdJsonMember $obj @('files')) { throw "$entry in $what is a folder" }
    if (Get-AdJsonMember $obj @('link')) { throw "$entry in $what is a link" }
    $u = Get-AdJsonMember $obj @('unpacked')
    if ($u -and $u.Text -eq 'true') { throw "$entry in $what is stored unpacked, in $([IO.Path]::GetFileName($what)).unpacked\; edit that file with file-text-replace or file-text-append instead" }
    $off = Get-AdJsonMember $obj @('offset'); $size = Get-AdJsonMember $obj @('size')
    if (-not $off -or -not $size) { throw "$entry in $what has no offset or size" }
    @{ Start = $l.ValStart; End = $l.ValEnd; Obj = $obj; Offset = [long]($off.Text.Trim('"')); Size = [long]$size.Text }
}
# The integrity blocks of one file as @electron/asar writes them: SHA256 of each blockSize piece, and of the last
# piece even when it is empty.
function Get-AdAsarBlocks([byte[]]$b, [long]$bs) {
    $sha = [Security.Cryptography.SHA256]::Create(); $out = @()
    try {
        $i = 0L
        while ($i + $bs -le $b.Length) { $out += [BitConverter]::ToString($sha.ComputeHash($b, [int]$i, [int]$bs)).Replace('-', '').ToLowerInvariant(); $i += $bs }
        $out += [BitConverter]::ToString($sha.ComputeHash($b, [int]$i, [int]($b.Length - $i))).Replace('-', '').ToLowerInvariant()
    } finally { $sha.Dispose() }
    $out
}
function Invoke-AdAsarEdit($op, [byte[]]$raw, [string]$what, [string]$id, [switch]$Assemble) {
    Initialize-AdNative
    $h = Read-AdAsarHeader $raw $what
    $hdr = $h.Header; $tail = New-Object System.Collections.Generic.List[byte[]]; $tailLen = 0L; $done = @()
    $order = @(); $by = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)   # entry names are case-sensitive
    foreach ($e in @(AdGet $op 'edits' @())) { $n = [string](AdGet $e 'entry'); if (-not $by.ContainsKey($n)) { $by[$n] = @(); $order += $n }; $by[$n] = @($by[$n]) + @(, $e) }
    foreach ($n in $order) {
        $en = Get-AdAsarEntry $hdr $n $what
        if ($en.Offset -lt 0 -or $en.Offset + $en.Size -gt $h.DataLen) { throw "$n in $what lies outside the archive data" }
        $cur = [AppDebloat.Bytes]::Slice($raw, $h.DataStart + $en.Offset, $en.Size)
        $doc = ConvertFrom-AdVendorText $cur '' "$what!$n"
        $text = $doc.Text
        foreach ($e in $by[$n]) { $text = Invoke-AdTextEdit $text $e $doc $n $id "$what!$n" }
        if ($text -ceq $doc.Text) { continue }
        $nb = ConvertTo-AdVendorBytes $text $doc
        $obj = $en.Obj
        if (Get-AdJsonMember $obj @('integrity')) {
            $alg = Get-AdJsonMember $obj @('integrity', 'algorithm')
            if ($alg -and $alg.Text.Trim('"') -ne 'SHA256') { throw "$n in $what has integrity algorithm $($alg.Text); only SHA256 is supported" }
            $bsm = Get-AdJsonMember $obj @('integrity', 'blockSize'); $bs = if ($bsm) { [long]$bsm.Text } else { 4194304L }
            $hm = Get-AdJsonMember $obj @('integrity', 'hash')
            if ($hm) { $obj = $obj.Substring(0, $hm.Start) + '"' + (Get-AdShaBytes $nb).ToLowerInvariant() + '"' + $obj.Substring($hm.End) }
            $bm = Get-AdJsonMember $obj @('integrity', 'blocks')
            if ($bm) { $obj = $obj.Substring(0, $bm.Start) + '[' + ((@(Get-AdAsarBlocks $nb $bs) | ForEach-Object { '"' + $_ + '"' }) -join ',') + ']' + $obj.Substring($bm.End) }
        }
        $sm = Get-AdJsonMember $obj @('size'); $obj = $obj.Substring(0, $sm.Start) + "$($nb.Length)" + $obj.Substring($sm.End)
        $om = Get-AdJsonMember $obj @('offset'); $obj = $obj.Substring(0, $om.Start) + '"' + "$($h.DataLen + $tailLen)" + '"' + $obj.Substring($om.End)
        $hdr = $hdr.Substring(0, $en.Start) + $obj + $hdr.Substring($en.End)
        $tail.Add($nb); $tailLen += $nb.Length; $done += $n
    }
    $u8 = New-Object Text.UTF8Encoding $false
    $hb = Get-AdShaBytes $u8.GetBytes($h.Header); $ha = Get-AdShaBytes $u8.GetBytes($hdr)
    $r = @{ Changed = [bool]$done.Count; HeaderBefore = $hb.ToLowerInvariant(); HeaderAfter = $ha.ToLowerInvariant()
            Note = "entr$(if ($done.Count -eq 1) { 'y' } else { 'ies' }) $($done -join ', '); header sha256 $(Get-AdShort $hb) -> $(Get-AdShort $ha) (an exe that pins the header needs a byte-patch of that value: scripts/ui_pin_map.py)" }
    if (-not $done.Count) { $r.Note = 'already in effect' }
    if ($Assemble -and $done.Count) {
        $parts = New-Object System.Collections.Generic.List[byte[]]
        $parts.Add((New-AdAsarHeaderBytes $hdr)); $parts.Add([AppDebloat.Bytes]::Slice($raw, $h.DataStart, $h.DataLen))
        foreach ($t in $tail) { $parts.Add($t) }
        $r.Bytes = [AppDebloat.Bytes]::Concat($parts.ToArray())
    }
    $r
}
# The bytes one vendor edit makes of $raw (the file's current content): @{ Bytes; Changed; Note }. Throws, naming the
# reason, when the edit does not apply exactly (another match count, a missing entry, an undecodable file).
function Invoke-AdVeditCompute($d, [byte[]]$raw, [string]$id, [switch]$Assemble) {
    Initialize-AdNative
    $op = AdGet $d 'op'; $what = [string](AdGet $d 'path'); $type = [string](AdGet $d 'type')
    if ($type -eq 'byte-patch') {
        $find = ConvertFrom-AdHex (AdGet $op 'find'); $rep = ConvertFrom-AdHex (AdGet $op 'replace'); $count = [int](AdGet $op 'count' 1)
        $offs = [AppDebloat.Bytes]::FindAll($raw, $find, $count)
        # Two sites that share bytes cannot both be patched as written: the second write would cut into the first.
        for ($k = 0; $k + 1 -lt $offs.Count; $k++) {
            if ($offs[$k + 1] -lt $offs[$k] + $find.Length) { throw ("{0} holds the byte pattern at 0x{1:X} and 0x{2:X}, and these overlap; not patched (lengthen find so each site matches once)" -f $what, $offs[$k], $offs[$k + 1]) }
        }
        if ($offs.Count -ne $count) { throw "$what holds the byte pattern $(if ($offs.Count -gt $count) { "more than $count" } else { $offs.Count }) time(s), not $count; not patched (re-run the analysis)" }
        $new = [byte[]]$raw.Clone()
        foreach ($o in $offs) { [Buffer]::BlockCopy($rep, 0, $new, $o, $rep.Length) }
        $pe = ($raw.Length -gt 64 -and $raw[0] -eq 0x4D -and $raw[1] -eq 0x5A)
        return @{ Bytes = $new; Changed = $true; Note = "$count site(s) at $((@($offs) | ForEach-Object { '0x{0:X}' -f $_ }) -join ', ')$(if ($pe) { '; PE file: its Authenticode signature becomes invalid' })" }
    }
    if ($type -eq 'asar-edit') { return (Invoke-AdAsarEdit $op $raw $what $id -Assemble:$Assemble) }
    $doc = ConvertFrom-AdVendorText $raw ([string](AdGet $op 'encoding' '')) $what
    switch ($type) {
        'file-text-append' {
            $text = Invoke-AdTextEdit $doc.Text @{ append = (AdGet $op 'text'); comment = (AdGet $op 'comment') } $doc $what $id $what
            $note = "a $(Get-AdCommentStyle $what (AdGet $op 'comment')) block between AppDebloat markers at the end"
        }
        'file-text-replace' {
            $text = Invoke-AdTextEdit $doc.Text $op $doc $what $id $what
            $note = "$([int](AdGet $op 'count' 1)) match(es) of $(if ($null -ne (AdGet $op 'find')) { "'$(Get-AdClip (AdGet $op 'find'))'" } else { "/$(Get-AdClip (AdGet $op 'regex'))/" })"
        }
        'xml-attr-set' {
            $text = Invoke-AdXmlAttrEdit $doc.Text $op $doc $what
            $mm = AdGet $op 'match'
            $note = "$([int](AdGet $op 'count' 1)) tag(s) with $(AdGet $mm 'attr')=""$(AdGet $mm 'value')"""
        }
        default { throw "unknown vendor edit type $type" }
    }
    if ($text -ceq $doc.Text) { return @{ Changed = $false; Note = 'already in effect' } }
    @{ Bytes = (ConvertTo-AdVendorBytes $text $doc); Changed = $true; Note = "$note ($($doc.Name))" }
}
# One vendor edit as compact JSON, the same whether its op comes from the manifest or back from the journal.
function Get-AdOpKey($op) {
    if ($null -eq $op) { return '' }
    ConvertTo-Json -InputObject (ConvertTo-Json -InputObject $op -Compress -Depth 10 | ConvertFrom-Json) -Compress -Depth 10
}
# Where $sha stands for this file in the journal: the chain of the tool's own edits that ends in it (newest first,
# each found by its after-state, then its base), and the state under the chain. Status: 'applied' (this action is in
# the chain with the same type and op), 'changed' (in the chain, journaled with another type or op), 'fresh' ($sha is
# an analysed original), 'ontop' (a tool write over an analysed original) or 'drift'. Without $type the op is not
# compared (undo only needs the chain).
function Get-AdVeditState([string]$path, [string]$sha, [string]$id, [string[]]$expect, [string]$type, $op) {
    $byAfter = @{}
    foreach ($e in @($script:Ad.Journal.Values)) {
        if ((AdGet $e 'prim') -ne 'vedit' -or [string](AdGet (AdGet $e 'data') 'path') -ine $path) { continue }
        $as = [string](AdGet (AdGet $e 'after') 'sha256'); if ($as) { $byAfter[$as] = $e }
    }
    $chain = @(); $s = $sha; $seen = @{}; $mine = $null
    while ($s -and $byAfter.ContainsKey($s) -and -not $seen.ContainsKey($s)) {
        $seen[$s] = 1; $e = $byAfter[$s]; $chain += [string](AdGet $e 'actionId')
        if ([string](AdGet $e 'actionId') -eq $id) { $mine = $e }
        $s = [string](AdGet (AdGet (AdGet $e 'data') 'base') 'sha256')
    }
    $same = $true
    if ($mine -and $type) { $jd = AdGet $mine 'data'; $same = ([string](AdGet $jd 'type') -eq $type) -and ((Get-AdOpKey (AdGet $jd 'op')) -ceq (Get-AdOpKey $op)) }
    $status = if ($mine) { if ($same) { 'applied' } else { 'changed' } } elseif (@($expect) -contains $sha) { 'fresh' } elseif ($chain.Count -and @($expect) -contains $s) { 'ontop' } else { 'drift' }
    @{ Status = $status; Chain = $chain; Root = $s; Entry = $mine }
}
# A rebuilt manifest changed an edit the file carries. As the newest edit of the file it is planned again from the
# bytes under its old write (backup\, hash-checked), on that base; under another edit of the tool it is a FAIL.
# Returns @{ Raw; Sha; State } for that base.
function Get-AdVeditRebase([string]$path, $st, [string]$id, [string[]]$expect) {
    $head = @($st.Chain)[0]
    if ($head -ne $id) { throw "edit $id of $path changed since it was applied and $head sits on top; run -Uninstall, then -Apply" }
    $base = AdGet (AdGet $st.Entry 'data') 'base'; $bsha = [string](AdGet $base 'sha256'); $bk = [string](AdGet $base 'backup')
    $raw = $null
    if ($bk -and (Test-Path -LiteralPath $bk -PathType Leaf)) { $raw = [IO.File]::ReadAllBytes($bk) }
    if ($null -eq $raw -or (Get-AdShaBytes $raw) -ne $bsha) { throw "edit $id of $path changed since it was applied, and the backup of the state under it (sha256 $(Get-AdShort $bsha)) is missing or damaged; nothing was written. Run -Uninstall, then -Apply" }
    $bst = Get-AdVeditState $path $bsha $id $expect
    if (@('fresh', 'ontop') -notcontains $bst.Status) { throw "edit $id of ${path} changed since it was applied; $(Get-AdDriftText $path $bsha)" }
    @{ Raw = $raw; Sha = $bsha; State = $bst }
}
function Get-AdDriftText([string]$path, [string]$sha) {
    "drift: $path sha256 $(Get-AdShort $sha) is neither the analysed original (expectSha256) nor the tool's last write over one; nothing was written. Re-run the ad sweep on this build and update expectSha256"
}
# ---- version tolerance: learned pins and anchor re-pinning
# A vendor edit whose file holds a sha256 the manifest does not pin (a new build) is tried again on that build: when
# every anchor matches exactly its count and the post-checks pass, the new sha256 is accepted into learned-pins.json in
# the state folder (journaled as a note) and the edit runs. A byte-patch re-pins only with allowRepin: true.
function Get-AdLearnedPath { Join-Path $script:Ad.StateDir 'learned-pins.json' }
function Read-AdLearnedPins {
    $h = @{}
    $f = Get-AdLearnedPath
    if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { return $h }
    try { $j = [IO.File]::ReadAllText($f) | ConvertFrom-Json } catch { Say 'WARN' "learned-pins.json cannot be read ($($_.Exception.Message)); builds re-pinned earlier count as new until it is fixed"; return $h }
    foreach ($p in $j.PSObject.Properties) { $h[$p.Name] = @($p.Value) }
    $h
}
# The pins of one vendor edit or stub: the manifest's expectSha256 plus the builds re-pinned on this machine.
function Get-AdExpect($a) {
    $id = AdGet $a 'id'
    $e = @(@(AdGet $a 'expectSha256' @()) | ForEach-Object { "$_".ToUpperInvariant() })
    if ($script:Ad.LearnedPins -and $script:Ad.LearnedPins.ContainsKey($id)) { $e += @($script:Ad.LearnedPins[$id] | ForEach-Object { "$(AdGet $_ 'sha256')".ToUpperInvariant() }) }
    @($e | Where-Object { $_ } | Select-Object -Unique)
}
function Save-AdLearnedPin([string]$id, [string]$path, [string]$sha, [string]$checks) {
    if (-not (Test-Path -LiteralPath $script:Ad.StateDir)) { Protect-AdStateDir }
    $all = Read-AdLearnedPins
    $list = @(); if ($all.ContainsKey($id)) { $list = @($all[$id]) }
    if (@($list | Where-Object { "$(AdGet $_ 'sha256')" -eq $sha }).Count) { return }
    Add-AdJournalLine ([ordered]@{ kind = 'note'; ts = (Get-Date -Format s); app = $script:Ad.AppId; actionId = $id; key = "repin:$path|$id"
                                   desc = "Re-pinned $path for a new build (sha256 $(Get-AdShort $sha)): $checks"; version = $script:Ad.Version
                                   data = @{ path = $path; sha256 = $sha; checks = $checks } })
    $all[$id] = @($list) + @([pscustomobject][ordered]@{ sha256 = $sha; path = $path; version = $script:Ad.Version; ts = (Get-Date -Format s); checks = $checks })
    $o = [ordered]@{}; foreach ($k in @($all.Keys | Sort-Object)) { $o[$k] = @($all[$k]) }
    $tmp = "$(Get-AdLearnedPath).adtmp"
    [IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject $o -Depth 5), (New-Object Text.UTF8Encoding $false))
    Move-Item -LiteralPath $tmp -Destination (Get-AdLearnedPath) -Force
    $script:Ad.LearnedPins = $all
}
# The same anchors on a new build. @{ Ok; Reason; Checks }. Post-checks: asar read-back (header, offsets, integrity,
# text of each edited entry), XML well-formed, and node --check for JavaScript when node is on PATH (skipped and said
# so otherwise, and not applied when the original build fails it too).
function Test-AdVeditRepin($a, [string]$type, [string]$f, [byte[]]$raw, $op, [string]$id) {
    if (AdGet $a 'buildPinned' $false) { return @{ Ok = $false; Reason = 'buildPinned: never re-pinned (it runs only on a pinned sha256)' } }
    if ($type -eq 'byte-patch' -and -not (AdGet $a 'allowRepin' $false)) { return @{ Ok = $false; Reason = 'a byte-patch is never re-pinned automatically (check the new build, then set allowRepin: true)' } }
    try { $r = Invoke-AdVeditCompute @{ path = $f; type = $type; op = $op } $raw $id -Assemble } catch { return @{ Ok = $false; Reason = "anchors do not match the new build: $($_.Exception.Message)" } }
    if (-not $r.Changed) { return @{ Ok = $true; Checks = 'no byte changes' } }
    $new = [byte[]]$r.Bytes; $js = @()
    $checks = @($(if ($type -eq 'file-text-append') { 'append-only edit, file decodes' } else { 'anchors matched exactly' }))
    if ($type -eq 'byte-patch') { $checks = @("byte pattern matched exactly $([int](AdGet $op 'count' 1)) time(s)") }
    if ($type -eq 'asar-edit') {
        try {
            $h = Read-AdAsarHeader $new $f; $h0 = Read-AdAsarHeader $raw $f
            foreach ($n in @(@(AdGet $op 'edits' @()) | ForEach-Object { [string](AdGet $_ 'entry') } | Select-Object -Unique)) {
                $en = Get-AdAsarEntry $h.Header $n $f
                if ($en.Offset -lt 0 -or $en.Offset + $en.Size -gt $h.DataLen) { throw "$n lies outside the archive data" }
                $b = [AppDebloat.Bytes]::Slice($new, $h.DataStart + $en.Offset, $en.Size)
                $hm = Get-AdJsonMember $en.Obj @('integrity', 'hash')
                if ($hm -and $hm.Text.Trim('"') -ne (Get-AdShaBytes $b).ToLowerInvariant()) { throw "$n has an integrity hash that does not match its bytes" }
                [void](ConvertFrom-AdVendorText $b '' "$f!$n")
                if ($n -match '\.[mc]?js$') { $e0 = Get-AdAsarEntry $h0.Header $n $f; $js += , @($n, [AppDebloat.Bytes]::Slice($raw, $h0.DataStart + $e0.Offset, $e0.Size), $b) }
            }
            $checks += 'asar read-back ok'
        } catch { return @{ Ok = $false; Reason = "asar read-back failed: $($_.Exception.Message)" } }
    } elseif ($f -match '\.[mc]?js$') { $js += , @([IO.Path]::GetFileName($f), $raw, $new) }
    if ($type -eq 'xml-attr-set' -or $f -match '\.xml$') {
        try {
            $doc = ConvertFrom-AdVendorText $new ([string](AdGet $op 'encoding' '')) $f
            $rs = New-Object Xml.XmlReaderSettings; $rs.DtdProcessing = [Xml.DtdProcessing]::Ignore; $rs.XmlResolver = $null
            $rd = [Xml.XmlReader]::Create((New-Object IO.StringReader $doc.Text), $rs)
            try { while ($rd.Read()) { } } finally { $rd.Dispose() }
            $checks += 'xml well-formed'
        } catch { return @{ Ok = $false; Reason = "the edited XML is not well-formed: $($_.Exception.GetBaseException().Message)" } }
    }
    if ($js.Count) {
        $node = @(Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue)[0]
        if (-not $node) { $checks += 'JS syntax check skipped: node not found' }
        else {
            foreach ($j in $js) {
                $ext = [IO.Path]::GetExtension($j[0]); $ok = @()
                foreach ($b in @($j[1], $j[2])) {
                    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("ad-repin-" + [guid]::NewGuid().ToString('N') + $ext)
                    try { [IO.File]::WriteAllBytes($tmp, $b); $ok += -not (Invoke-AdNative $node.Source @('--check', $tmp) -NoThrow).Code } finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
                }
                if (-not $ok[0]) { $checks += "JS syntax check not applicable to $($j[0]) (the original build fails it too)" }
                elseif (-not $ok[1]) { return @{ Ok = $false; Reason = "node --check rejects the edited $($j[0])" } }
                else { $checks += "js syntax ok ($($j[0]))" }
            }
        }
    }
    @{ Ok = $true; Checks = ($checks -join '; ') }
}
function Add-AdPending([string]$id, [string]$why) {
    $script:Ad.Pending.Add("$id`: $why")
    Say 'PEND' "[$id] pending adaptation to version $($script:Ad.Version): $why"
}
# Build-pinned without a sha check of their own: hooks (unless versionAgnostic) and any action marked buildPinned.
# On a new build of a family they are skipped; vendor edits and stubs are judged per file in the plan instead. A
# vendor edit marked buildPinned is judged per file too: it runs on a pinned sha256 and Test-AdVeditRepin refuses
# every other one, so it moves together with an unpinned edit of the same file pinned to the same sha256.
function Test-AdBuildPinnedAction($a) {
    if (AdGet $a 'buildPinned' $false) { return ($script:AdVeditTypes -notcontains [string](AdGet $a 'type')) }
    ((AdGet $a 'type') -eq 'hook' -and -not (AdGet $a 'versionAgnostic' $false))
}

function Get-AdBackupDir {
    $dir = Join-Path $script:Ad.StateDir 'backup'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
    $dir
}
# The bytes of a file before a vendor edit, kept under their sha256 (one copy per content, shared by every action
# that starts from it) and read back to check the hash.
function Save-AdVeditBackup([byte[]]$raw, [string]$sha, [string]$path) {
    $bk = Join-Path (Get-AdBackupDir) ("vedit-$($sha.Substring(0, 16).ToLowerInvariant()).bin")
    if ((Test-Path -LiteralPath $bk -PathType Leaf) -and (Get-AdSha256 $bk) -eq $sha) { return $bk }
    [IO.File]::WriteAllBytes($bk, $raw)
    if ((Get-AdSha256 $bk) -ne $sha) { throw "backup of $path does not match its hash; nothing changed" }
    $bk
}
# Writes through a temp file and [IO.File]::Replace (the file keeps its ACL); a read-only file stays read-only.
function Write-AdFileBytes([string]$path, [byte[]]$bytes, [switch]$ReadOnly) {
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        $f = Get-Item -LiteralPath $path -Force; $ro = $f.IsReadOnly; if ($ro) { $f.IsReadOnly = $false }
        $tmp = "$path.adtmp"
        try { [IO.File]::WriteAllBytes($tmp, $bytes); [IO.File]::Replace($tmp, $path, [NullString]::Value) }
        catch { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }; if ($ro) { $f.IsReadOnly = $true }; throw }
        if ($ro -or $ReadOnly) { (Get-Item -LiteralPath $path -Force).IsReadOnly = $true }
    } else {
        [IO.File]::WriteAllBytes($path, $bytes)
        if ($ReadOnly) { (Get-Item -LiteralPath $path -Force).IsReadOnly = $true }
    }
}
# noop-exe: a Windows program whose Main returns 0, with no window and no network, for an exe the vendor may start
# through ShellExecute (a placeholder folder named like an exe opens in Explorer there). It is compiled on this
# machine with Add-Type, so no binary ships with the script. A compile is not byte-stable, so the first one is kept
# as noop-stub.exe in the state folder and reused: its sha256 is what the journal pins. A dry run compiles to a
# temp folder and keeps the bytes in memory only.
$script:AdNoopMark = 'app-debloat no-op stub'
$script:AdNoopBytes = $null
function Test-AdNoopStub([string]$path) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $false }
    try { [Diagnostics.FileVersionInfo]::GetVersionInfo($path).ProductName -eq $script:AdNoopMark } catch { $false }
}
function Get-AdNoopBytes {
    if ($null -ne $script:AdNoopBytes) { return , $script:AdNoopBytes }
    $keep = Join-Path $script:Ad.StateDir 'noop-stub.exe'
    if (Test-AdNoopStub $keep) { $script:AdNoopBytes = [IO.File]::ReadAllBytes($keep); return , $script:AdNoopBytes }
    # PowerShell 7 builds a .NET Core program that cannot start on its own and pops an error box.
    if ($PSVersionTable.PSEdition -ne 'Desktop') { throw 'the noop-exe stub needs Windows PowerShell 5.1 (powershell.exe), not PowerShell 7; run the script again from powershell.exe' }
    $persist = $script:Ad.Mode -ne 'Plan'
    if ($persist -and -not (Test-Path -LiteralPath $script:Ad.StateDir)) { Protect-AdStateDir }
    $dir = if ($persist) { $script:Ad.StateDir } else { [IO.Path]::GetTempPath() }
    $tmp = Join-Path $dir ("noop-{0}.exe" -f [guid]::NewGuid().ToString('N'))
    $src = "using System.Reflection;`n[assembly: AssemblyProduct(`"$($script:AdNoopMark)`")]`n[assembly: AssemblyTitle(`"$($script:AdNoopMark)`")]`n" +
        "public static class AppDebloatNoop { public static int Main(string[] args) { return 0; } }"
    try {
        Add-Type -TypeDefinition $src -Language CSharp -OutputType WindowsApplication -OutputAssembly $tmp
        if (-not (Test-AdNoopStub $tmp)) { throw "the noop-exe compile produced no usable program" }
        $script:AdNoopBytes = [IO.File]::ReadAllBytes($tmp)
        if ($persist) { Move-Item -LiteralPath $tmp -Destination $keep -Force }
    } finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force } }
    , $script:AdNoopBytes
}
function Get-AdStubBytes([string]$stub) {
    switch ($stub) {
        'noop-exe' { return , (Get-AdNoopBytes) }
        'empty' { return , (New-Object byte[] 0) }
        'empty-html' { return , [Text.Encoding]::ASCII.GetBytes("<!doctype html><html><head><meta charset=`"utf-8`"><title></title></head><body></body></html>`r`n") }
        'empty-png' { return , [Convert]::FromBase64String('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=') }
    }
    throw "unknown stub '$stub' (one of $($script:AdStubKinds -join ', '))"
}

# ------------------------------------------------------------------ hosts
# Test-only: a script that dot-sources the engine may point hosts-block at a copy of a hosts file. A built per-app
# script never sets it, so it always edits %SystemRoot%\System32\drivers\etc\hosts.
$script:AdTestHostsPath = $null
function Get-AdHostsPath { if ($script:AdTestHostsPath) { return $script:AdTestHostsPath }; Join-Path $env:SystemRoot 'System32\drivers\etc\hosts' }
# Names other software shares: a hosts entry for them breaks more than the app. A brand word matches only as the
# start of the registrable domain (the label before the public suffix: googlesyndication.com, akamaized.net,
# microsoft.com.cn, google.co.uk), so a vendor's own name such as applet.vendor.example.com passes; the suffixes
# match the name or any name under it.
$script:AdSharedBrands = '(^|\.)(microsoft|windowsupdate|google|apple|cloudflare|akamai)[a-z0-9\-]*\.((com|net|org|co|gov|edu|ac)\.)?[a-z]{2,}$'
$script:AdSharedSuffixes = @('windows.com', 'windows.net', 'live.com', 'live.net', 'msn.com', 'bing.com', 'bing.net', 'office.com',
    'office.net', 'office365.com', 'outlook.com', 'hotmail.com', 'skype.com', 'xbox.com', 'xboxlive.com', 'azure.com', 'azure.net',
    'azureedge.net', 'azurefd.net', 'msedge.net', 'msftncsi.com', 'msftconnecttest.com', 'sharepoint.com', 'onedrive.com',
    'visualstudio.com', 'digicert.com', 'verisign.com', 'globalsign.com', 'sectigo.com', 'letsencrypt.org', 'gstatic.com', 'ggpht.com',
    'ytimg.com', 'youtube.com', 'doubleclick.net', 'gvt1.com', 'gvt2.com', '1e100.net', 'icloud.com', 'mzstatic.com', 'akadns.net',
    'edgekey.net', 'edgesuite.net', 'cloudfront.net', 'amazonaws.com', 'fastly.net', 'fastlylb.net', 'llnwd.net', 'edgecastcdn.net',
    'cdn77.org', 'jsdelivr.net', 'unpkg.com', 'github.com', 'githubusercontent.com', 'alicdn.com', 'aliyuncs.com', 'alikunlun.com',
    'myqcloud.com', 'qcloud.com', 'tencent-cloud.net', 'dnsv1.com', 'wscdns.com', 'chinacache.net', 'ksyuncdn.com', 'qiniucdn.com', 'bcebos.com')
function Get-AdHostRefusal($h) {
    if ($h -isnot [string] -or -not $h.Trim()) { return 'an empty name' }
    if ($h -match '[\*\?]') { return "a wildcard ($h): the hosts file maps exact names only" }
    if ($h -match '^\d{1,3}(\.\d{1,3}){3}$' -or $h.Contains(':')) { return "an IP address ($h), not a host name" }
    if ($h -notmatch '^(?i)[a-z0-9]([a-z0-9\-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9\-]{0,61}[a-z0-9])?)+$') { return "not a host name with a domain: '$h'" }
    $l = $h.ToLowerInvariant()
    if ($l -match $script:AdSharedBrands -or $l -match '^(ocsp|crl)\d*\.') { return "a well-known shared domain ($h)" }
    foreach ($s in $script:AdSharedSuffixes) { if ($l -eq $s -or $l.EndsWith(".$s")) { return "a shared domain or CDN ($h, under $s)" } }
    $null
}
function Get-AdHostsMarks([string]$id) { @("# AppDebloat:$($script:Ad.AppId):$id begin", "# AppDebloat:$($script:Ad.AppId):$id end") }
function Find-AdHostsBlock([string]$text, [string[]]$marks) {
    $m = [regex]::Match($text, '(?ms)^' + [regex]::Escape($marks[0]) + '\r?\n.*?^' + [regex]::Escape($marks[1]) + '(\r?\n|\z)')
    if ($m.Success) { $m } else { $null }
}
# Names the hosts file maps outside every AppDebloat block and line (any address): lowercase name -> that line.
function Get-AdHostsOwnerNames([string]$text) {
    $rest = [regex]::Replace($text, '(?ms)^# AppDebloat:\S+ begin\r?\n.*?^# AppDebloat:\S+ end(\r?\n|\z)', '')
    $map = @{}
    foreach ($ln in [regex]::Split($rest, '\r?\n')) {
        if ($ln -match '# AppDebloat:') { continue }      # a line an engine before 1.7 wrote
        $s = ($ln -replace '#.*$', '').Trim(); if (-not $s) { continue }
        $parts = @($s -split '\s+')
        for ($i = 1; $i -lt $parts.Count; $i++) { $k = $parts[$i].ToLowerInvariant(); if (-not $map.ContainsKey($k)) { $map[$k] = $ln.Trim() } }
    }
    $map
}
function Clear-AdDnsCache {
    if ($script:AdTestHostsPath) { return }
    try { Clear-DnsClientCache -ErrorAction Stop } catch { Say 'WARN' "Clear-DnsClientCache failed ($($_.Exception.Message)); names already cached keep resolving until they expire" }
}

# ------------------------------------------------------------------ manifest
$script:AdSchema = 2
$script:AdTypes = @('service-disable', 'task-disable', 'file-placeholder-dir', 'dir-placeholder-file', 'acl-deny-write', 'ifeo-block',
    'reg-set', 'reg-delete-key', 'reg-delete-value', 'browser-ext-block', 'shellext-block', 'toast-off', 'firewall-block-program',
    'hosts-block', 'preboot-file-edit', 'ini-set', 'json-set', 'hook', 'file-text-append', 'xml-attr-set', 'file-text-replace', 'asar-edit',
    'byte-patch', 'file-stub')
$script:AdRegKinds = @('DWord', 'QWord', 'String', 'ExpandString', 'MultiString', 'Binary')
# Why a manifest regex field is unusable, or $null. A pattern that matches the empty string matches every name.
function Get-AdRegexRefusal($rx, [string]$what) {
    if ($rx -isnot [string] -or -not $rx) { return "$what must be a non-empty regex" }
    try { $r = [regex]::new($rx) } catch { return "$what is not a valid regex: $rx" }
    if ($r.IsMatch('')) { return "$what /$rx/ matches an empty string, so it would match everything" }
    $null
}
# Field errors of one text edit (file-text-replace, or one entry edit of asar-edit): exactly one of find, regex or
# append; replace and count with find or regex; a comment style with append unless the name's extension gives one.
function Get-AdTextEditErrors($e, [string]$what, [string]$name, [switch]$NoAppend) {
    $has = @('find', 'regex', 'append' | Where-Object { $null -ne $e.PSObject.Properties[$_] })
    if ($NoAppend -and $has -contains 'append') { return @("$what`: file-text-replace takes find or regex; use file-text-append to add text at the end") }
    if ($has.Count -ne 1) { return @("$what needs exactly one of find, regex or append") }
    $out = @()
    if ($has[0] -eq 'append') {
        $t = AdGet $e 'append'; if ($t -isnot [string] -or -not $t.Trim()) { $out += "$what`: append must be non-empty text" }
        $c = AdGet $e 'comment'
        if ($c -and @('css', 'js', 'html') -notcontains $c) { $out += "$what`: comment must be css, js or html" }
        elseif (-not (Get-AdCommentStyle $name $c)) { $out += "$what`: comment (css, js or html) is needed, since '$name' has no extension that names one" }
        return $out
    }
    if ($has[0] -eq 'find') { $f = AdGet $e 'find'; if ($f -isnot [string] -or -not $f) { $out += "$what`: find must be non-empty text" } }
    else { $why = Get-AdRegexRefusal (AdGet $e 'regex') 'regex'; if ($why) { $out += "$what`: $why" } }
    $rp = $e.PSObject.Properties['replace']; if (-not $rp -or $rp.Value -isnot [string]) { $out += "$what`: replace is required (text; an empty string removes the match)" }
    $out + @(Get-AdCountErrors $e $what)
}
function Get-AdCountErrors($e, [string]$what) {
    $cp = $e.PSObject.Properties['count']
    if ($cp -and (-not ($cp.Value -is [int] -or $cp.Value -is [long]) -or $cp.Value -lt 1)) { return @("$what`: count must be a whole number of 1 or more (the exact number of matches)") }
    @()
}
function Get-AdShaListErrors($a, [string]$id, [bool]$required) {
    $p = $a.PSObject.Properties['expectSha256']
    if (-not $p) { if ($required) { return @("$id`: expectSha256 must list the sha256 of each analysed original of the target (64 hex characters each)") }; return @() }
    $v = $p.Value
    if ($v -isnot [array] -or -not @($v).Count -or @(@($v) | Where-Object { $_ -isnot [string] -or $_ -notmatch '^[0-9A-Fa-f]{64}$' }).Count) { return @("$id`: expectSha256 must be a non-empty list of sha256 values (64 hex characters each)") }
    @()
}
$script:AdCategories = @('ad', 'ai', 'telemetry', 'updater', 'repair', 'promo')
$script:AdEvidence = @('observed', 'anchored', 'inferred', 'hypothesis')
$script:AdEvidenceActive = @('observed', 'anchored')
function Test-AdManifest($m) {
    $err = New-Object System.Collections.Generic.List[string]
    foreach ($f in 'id', 'name', 'taskPrefix', 'installRoot', 'version', 'core', 'actions') { if ($null -eq (AdGet $m $f)) { $err.Add("missing '$f'") } }
    if ((AdGet $m 'schema' 1) -ne $script:AdSchema) { $err.Add("schema must be $($script:AdSchema) (evidence per action, version.supported.versions, installRoot.identity)") }
    if ((AdGet $m 'id' '') -notmatch '^[a-z0-9][a-z0-9-]{1,40}$') { $err.Add('id must be lowercase letters, digits, dashes') }
    if ((AdGet $m 'taskPrefix' '') -notmatch '^[A-Za-z][A-Za-z0-9]{1,30}$') { $err.Add('taskPrefix must be alphanumeric') }
    $ident = AdGet (AdGet $m 'installRoot') 'identity'
    if (-not (AdGet $ident 'signer') -and -not @(AdGet $ident 'text' @()).Count) {
        $err.Add('installRoot.identity needs a vendor check that a look-alike folder cannot pass by file names alone: signer {files, subject} and/or text [{file, regex}]')
    }
    $sg = AdGet $ident 'signer'
    if ($sg -and (-not @(AdGet $sg 'files' @()).Count -or -not (AdGet $sg 'subject'))) { $err.Add('installRoot.identity.signer needs files[] and subject') }
    $sup = AdGet (AdGet $m 'version') 'supported'
    $vers = @(AdGet $sup 'versions' @() | Where-Object { "$_".Trim() })
    $range = (AdGet $sup 'allowRange' $false) -and (AdGet $sup 'min') -and (AdGet $sup 'max')
    if (-not $vers.Count -and -not $range) { $err.Add('version.supported.versions must list the observed versions (a min/max range only with allowRange: true)') }
    $famp = if ($sup) { $sup.PSObject.Properties['families'] } else { $null }
    if ($famp) {
        if ($famp.Value -isnot [array] -or -not @($famp.Value).Count) { $err.Add('version.supported.families must be a non-empty list such as ["12.4.*"] or [{"min": "12.4", "max": "12.9.9999"}]') }
        foreach ($f in @($famp.Value)) {
            $vmin = $null; $vmax = $null
            $okf = ($f -is [string] -and $f -match '^\d+(\.\d+)*\.\*$') -or
                   ($f -isnot [string] -and $null -ne $f -and [version]::TryParse([string](AdGet $f 'min'), [ref]$vmin) -and [version]::TryParse([string](AdGet $f 'max'), [ref]$vmax) -and $vmin -le $vmax)
            if (-not $okf) { $err.Add("version.supported.families entry $(ConvertTo-Json $f -Compress) must be a dotted prefix ending in .* (""8.2.*"") or {min, max} with min <= max") }
        }
    }
    # version.sources is a flat list of {source, ...}. A nested shape such as {file: {path}} silently resolves no
    # version and would make every Apply refuse, so reject anything that is not exactly the documented form.
    $srcs = @(AdGet (AdGet $m 'version') 'sources' @())
    if (-not $srcs.Count) { $err.Add('version.sources must list at least one source, e.g. {"source":"file","path":"{root}\\App.exe"}') }
    foreach ($f in 'files', 'preserve', 'processes', 'restartable', 'services') {
        foreach ($x in @(AdGet (AdGet $m 'core') $f @())) { if ($x -isnot [string] -or -not $x.Trim()) { $err.Add("core.$f entries must be non-empty strings") } }
    }
    $need = @{ registry = @('path'); uninstall = @(); file = @('path'); dirname = @(); text = @('path', 'regex') }
    foreach ($s in $srcs) {
        $k = AdGet $s 'source'
        if (-not $k -or -not $need.ContainsKey("$k")) { $err.Add("version.sources entry $(ConvertTo-Json $s -Compress) must be {""source"": one of $($need.Keys -join '/'), ...}"); continue }
        foreach ($f in $need["$k"]) { if (-not (AdGet $s $f)) { $err.Add("version.sources '$k' entry needs '$f'") } }
    }
    $opts = @(AdGet $m 'options' @()); $optNames = @($opts | ForEach-Object { AdGet $_ 'name' })
    foreach ($o in $optNames) { if ($o -notmatch '^[A-Z][A-Za-z0-9]{1,30}$' -or @('Apply', 'Install', 'Uninstall', 'Auto', 'InstallRoot', 'Force', 'IgnoreUninspectable', 'Interactive') -contains $o) { $err.Add("bad option name '$o'") } }
    foreach ($o in $opts) { foreach ($f in 'help', 'helpZh') { $v = AdGet $o $f; if ($null -ne $v -and $v -isnot [string]) { $err.Add("option $(AdGet $o 'name'): $f must be text") } } }
    foreach ($x in @(AdGet $m 'checkLoadedExempt' @())) {
        if ($x -isnot [string] -or $x -notmatch '^[\w\.\-\*\? ]+$' -or $x -notmatch '[\w]') { $err.Add("checkLoadedExempt entries are process names (wildcards allowed, not only wildcards): '$x'") }
    }
    $ids = @{}
    foreach ($a in @(AdGet $m 'actions' @())) {
        $id = AdGet $a 'id'; $t = AdGet $a 'type'
        if (-not $id) { $err.Add('action without id'); continue }
        if ($ids.ContainsKey($id)) { $err.Add("duplicate action id $id") }; $ids[$id] = 1
        if ($script:AdTypes -notcontains $t) { $err.Add("$id`: unknown type '$t'") }
        if ($script:AdCategories -notcontains (AdGet $a 'category')) { $err.Add("$id`: category must be one of $($script:AdCategories -join '/')") }
        if (-not @(AdGet $a 'rationale' @()).Count) { $err.Add("$id`: rationale (ledger item ids) is required") }
        if ((AdGet $a 'reapply' $false) -and (AdGet $a 'effect' 'block') -eq 'reset') { $err.Add("$id`: reapply must be false for effect=reset") }
        foreach ($f in 'allowRepin', 'buildPinned', 'versionAgnostic') { $v = AdGet $a $f; if ($null -ne $v -and $v -isnot [bool]) { $err.Add("$id`: $f must be true or false") } }
        if ($null -ne (AdGet $a 'allowRepin') -and $t -ne 'byte-patch') { $err.Add("$id`: allowRepin applies to byte-patch only (the other vendor edits re-pin when their anchors match)") }
        if ($null -ne (AdGet $a 'versionAgnostic') -and $t -ne 'hook') { $err.Add("$id`: versionAgnostic applies to hook actions only (other types are classed by the engine)") }
        foreach ($g in 'when', 'unless') { $v = AdGet $a $g; if ($v -and $optNames -notcontains $v) { $err.Add("$id`: $g references unknown option '$v'") } }
        $ev = AdGet $a 'evidence'
        # verifiedBy: ledger ids of the P6 checks in which the core contract held with this action applied. It lets an
        # inferred or hypothesis action be a default; it never changes the evidence itself.
        $verified = $false; $vbp = $a.PSObject.Properties['verifiedBy']   # read directly: AdGet would return [] as $null
        if ($vbp) {
            $vb = $vbp.Value
            if ($vb -isnot [array] -or -not @($vb).Count -or @(@($vb) | Where-Object { $_ -isnot [string] -or $_ -notmatch '^L-VER-\d{3,}$' }).Count) {
                $err.Add("$id`: verifiedBy must be a non-empty list of the ledger ids of the P6 checks (VER entries) in which the core contract held with this action applied (after apply and after the reboot), for example [""L-VER-012"", ""L-VER-013""]")
            } else { $verified = $true }
        }
        if ($script:AdEvidence -notcontains $ev) { $err.Add("$id`: evidence must be one of $($script:AdEvidence -join '/') (the weakest ledger status in its rationale)") }
        elseif ($script:AdEvidenceActive -notcontains $ev -and -not $verified) {
            $w = AdGet $a 'when'
            if (-not $w) { $err.Add("$id`: evidence '$ev' needs 'when' naming the option that enables it (inactive by default), or 'verifiedBy' listing the P6 checks in which the core contract held with it applied") }
            else {
                $opt = @($opts | Where-Object { (AdGet $_ 'name') -eq $w })[0]
                if ($opt -and (AdGet $opt 'default' $false)) { $err.Add("$id`: option '$w' gates $ev evidence and must default to false") }
            }
            if (AdGet $a 'unless') { $err.Add("$id`: an $ev action is enabled only by 'when', not 'unless'") }
        }
        if ($t -eq 'hook' -and -not (AdGet $a 'hook')) { $err.Add("$id`: hook name missing") }
        $kf = AdGet $a 'knownFailure'
        if ($null -ne $kf -and (-not "$(AdGet $kf 'reason' '')".Trim() -or -not "$(AdGet $kf 'ref' '')".Trim())) { $err.Add("$id`: knownFailure needs 'reason' (why it fails) and 'ref' (ledger item or verification note)") }
        $ktp = if ($null -ne $kf) { $kf.PSObject.Properties['targets'] }   # read directly: AdGet would return [] as $null
        if ($ktp) {
            $kt = $ktp.Value
            if ($null -eq $kt -or -not @($kt).Count -or @(@($kt) | Where-Object { $_ -isnot [string] -or -not $_.Trim() }).Count) { $err.Add("$id`: knownFailure.targets must list target names or patterns (leave it out to cover the whole action)") }
            if (@('hosts-block', 'preboot-file-edit') + $script:AdVeditTypes -contains $t) { $err.Add("$id`: $t plans one item per action, so its knownFailure cannot list targets; leave targets out") }
        }
        if ($t -eq 'task-disable') {
            $tp = AdGet $a 'taskPath'
            if ($tp) {
                $why = Get-AdTaskPathRefusal ([string]$tp); if ($why) { $err.Add("$id`: $why") }
                foreach ($x in @(AdGet $a 'target' @())) { if ("$x" -match '\\') { $err.Add("$id`: with taskPath, target lists task name patterns without a folder: '$x'") } }
            } elseif (-not @(AdGet $a 'target' @()).Count) { $err.Add("$id`: task-disable needs target (\Folder\Name*) or taskPath") }
        }
        if ($t -eq 'ini-set' -or $t -eq 'json-set') {
            if (-not (AdGet $a 'path')) { $err.Add("$id`: $t needs 'path'") }
            if ($null -eq $a.PSObject.Properties['value']) { $err.Add("$id`: $t needs 'value'$(if ($t -eq 'ini-set') { ' (null removes the key)' })") }
            foreach ($x in @(AdGet $a 'onlyWhenNotRunning' @())) { if ($x -isnot [string] -or $x -notmatch '\.exe$') { $err.Add("$id`: onlyWhenNotRunning lists exe paths") } }
        }
        if ($t -eq 'ini-set') {
            if (-not (AdGet $a 'section') -or -not (AdGet $a 'key')) { $err.Add("$id`: ini-set needs 'section' and 'key'") }
            $v = AdGet $a 'value'
            if ($null -ne $v -and $v -isnot [string] -and -not ($v -is [int] -or $v -is [long] -or $v -is [double] -or $v -is [decimal])) { $err.Add("$id`: ini-set value must be a string, a number or null") }
            $enc = AdGet $a 'encoding' ''
            if ($enc -and @('auto', 'utf-8', 'utf-16le') -notcontains $enc) {
                try { $cp = 0; if ([int]::TryParse($enc, [ref]$cp)) { [void][Text.Encoding]::GetEncoding($cp) } else { [void][Text.Encoding]::GetEncoding($enc) } }
                catch { $err.Add("$id`: unknown encoding '$enc' (auto, utf-8, utf-16le, or a code page name or number)") }
            }
        }
        if ($t -eq 'json-set') {
            $ptr = AdGet $a 'pointer' ''
            if ($ptr -notmatch '^/.') { $err.Add("$id`: json-set needs 'pointer', a JSON pointer such as /browser/show_ads") }
            elseif (@($ptr.Substring(1).Split('/')) -contains '-') { $err.Add("$id`: json-set pointer may not use '-' (array append)") }
        }
        if ($t -eq 'reg-set') {
            $k = AdGet $a 'kind' 'DWord'
            if ($script:AdRegKinds -notcontains $k) { $err.Add("$id`: kind must be one of $($script:AdRegKinds -join ', ')") }
            elseif ($k -eq 'Binary') {
                $vs = AdGet $a 'values'; $bv = if ($vs) { @($vs.PSObject.Properties | ForEach-Object { $_.Value }) } else { @(, (AdGet $a 'value')) }
                foreach ($v in $bv) { $ok = $v -is [string]; if ($ok) { try { [void](ConvertTo-AdHex $v) } catch { $ok = $false } }; if (-not $ok) { $err.Add("$id`: a Binary value is a hex byte string such as ""03 00 00 00"": '$v'") } }
            }
        }
        if ($t -eq 'reg-delete-key') {
            foreach ($f in 'match', 'matchDefault') { if ($null -ne (AdGet $a $f)) { $why = Get-AdRegexRefusal (AdGet $a $f) $f; if ($why) { $err.Add("$id`: $why") } } }
        }
        if ($t -eq 'reg-delete-value') {
            $tg = @(AdGet $a 'target' @())
            if (-not $tg.Count -or @($tg | Where-Object { $_ -isnot [string] -or $_ -notmatch '^(?i)(HKLM|HKEY_LOCAL_MACHINE|HKLM:|HKCU|HKEY_CURRENT_USER|HKCU:)\\.' }).Count) { $err.Add("$id`: target lists registry keys (HKLM\... or HKCU\..., * and ? allowed in a segment)") }
            $np = $a.PSObject.Properties['names']; $mx = AdGet $a 'match'
            if ([bool]$np -eq ($null -ne $mx)) { $err.Add("$id`: reg-delete-value needs exactly one of names[] or match") }
            if ($np -and (-not @($np.Value).Count -or @(@($np.Value) | Where-Object { $_ -isnot [string] -or -not $_ }).Count)) { $err.Add("$id`: names lists value names (the default value is never deleted)") }
            if ($null -ne $mx) { $why = Get-AdRegexRefusal $mx 'match'; if ($why) { $err.Add("$id`: $why") } }
        }
        if ($t -eq 'browser-ext-block') {
            $xs = @(AdGet $a 'ids' @())
            if (-not $xs.Count -or @($xs | Where-Object { $_ -isnot [string] -or $_ -cnotmatch '^[a-p]{32}$' }).Count) { $err.Add("$id`: ids lists extension ids (32 lowercase letters a to p)") }
            $dup = @($xs | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
            if ($dup.Count) { $err.Add("$id`: ids lists $($dup -join ', ') more than once") }
            $bp = $a.PSObject.Properties['browsers']
            if ($bp -and (-not @($bp.Value).Count -or @(@($bp.Value) | Where-Object { -not $script:AdBrowsers.Contains("$_".ToLowerInvariant()) }).Count)) { $err.Add("$id`: browsers lists $($script:AdBrowsers.Keys -join ' and/or ')") }
        }
        if ($t -eq 'firewall-block-program' -and @('Inbound', 'Outbound') -notcontains (AdGet $a 'direction' 'Outbound')) { $err.Add("$id`: direction must be Inbound or Outbound") }
        if ($t -eq 'hosts-block' -and (AdGet $a 'reapply' $false) -and -not (AdGet $a 'acknowledgeFlagging' $false)) { $err.Add("$id`: hosts-block needs acknowledgeFlagging") }
        if ($t -eq 'hosts-block') {
            $tg = @(AdGet $a 'target' @())
            if (-not $tg.Count) { $err.Add("$id`: hosts-block needs target[], the host names to sink") }
            foreach ($h in $tg) { $why = Get-AdHostRefusal $h; if ($why) { $err.Add("$id`: hosts-block refuses $why") } }
        }
        if ($script:AdVeditTypes -contains $t) {
            $tg = AdGet $a 'target'; $tn = if ($tg -is [string]) { $tg } else { '' }
            if ($tg -isnot [string] -or -not $tg.Trim() -or $tg -match '[\*\?]') { $err.Add("$id`: $t needs 'target', one file path without wildcards (one action edits one file)") }
            foreach ($x in @(Get-AdShaListErrors $a $id $true)) { $err.Add($x) }
            foreach ($x in @(AdGet $a 'onlyWhenNotRunning' @())) { if ($x -isnot [string] -or $x -notmatch '\.exe$') { $err.Add("$id`: onlyWhenNotRunning lists exe paths") } }
            $enc = AdGet $a 'encoding' ''
            if ($enc -and @('auto', 'utf-8', 'utf-16le') -notcontains $enc) { try { [void](Get-AdEncodingByName $enc) } catch { $err.Add("$id`: unknown encoding '$enc' (auto, utf-8, utf-16le, or a code page name or number)") } }
            $nm = '^[A-Za-z_:][\w:.\-]*$'
            switch ($t) {
                'file-text-append' {
                    $tx = AdGet $a 'text'; if ($tx -isnot [string] -or -not $tx.Trim()) { $err.Add("$id`: file-text-append needs 'text', the text to append") }
                    $c = AdGet $a 'comment'
                    if ($c -and @('css', 'js', 'html') -notcontains $c) { $err.Add("$id`: comment must be css, js or html") }
                    elseif (-not (Get-AdCommentStyle $tn $c)) { $err.Add("$id`: comment (css, js or html) is needed, since the target's extension names none") }
                }
                'file-text-replace' { foreach ($x in @(Get-AdTextEditErrors $a $id $tn -NoAppend)) { $err.Add($x) } }
                'xml-attr-set' {
                    $mm = AdGet $a 'match'
                    if (-not $mm -or (AdGet $mm 'attr') -isnot [string] -or (AdGet $mm 'attr') -notmatch $nm -or (AdGet $mm 'value') -isnot [string]) { $err.Add("$id`: xml-attr-set needs match {attr, value} and optionally tag, for example {""attr"": ""Name"", ""value"": ""VipInfo""}") }
                    elseif ((AdGet $mm 'tag') -and "$(AdGet $mm 'tag')" -notmatch $nm) { $err.Add("$id`: match.tag must be an element name") }
                    $names = @(); $set = AdGet $a 'set'
                    if ($set) { foreach ($p in $set.PSObject.Properties) { $names += $p.Name; if ($p.Name -notmatch $nm -or $p.Value -isnot [string]) { $err.Add("$id`: set maps attribute names to text values: '$($p.Name)'") } } }
                    $rm = @(AdGet $a 'remove' @()); foreach ($r in $rm) { if ($r -isnot [string] -or $r -notmatch $nm) { $err.Add("$id`: remove lists attribute names: '$r'") } }
                    if (-not ($names.Count + $rm.Count)) { $err.Add("$id`: xml-attr-set needs set {attr: value} and/or remove [attr]") }
                    $both = @($names | Where-Object { $n = $_; @($rm | Where-Object { "$_" -ieq $n }).Count }); if ($both.Count) { $err.Add("$id`: xml-attr-set both sets and removes $($both -join ', ')") }
                    foreach ($x in @(Get-AdCountErrors $a $id)) { $err.Add($x) }
                }
                'asar-edit' {
                    $ed = $a.PSObject.Properties['edits']
                    if (-not $ed -or $ed.Value -isnot [array] -or -not @($ed.Value).Count) { $err.Add("$id`: asar-edit needs edits [{entry, find or regex, replace, count} or {entry, append, comment}]") }
                    else {
                        $k = 0
                        foreach ($x in @($ed.Value)) {
                            $k++; $en = AdGet $x 'entry'; $sg = @(if ($en -is [string]) { $en.Split('/') })
                            if ($en -isnot [string] -or $en.Contains('\') -or -not $sg.Count -or @($sg | Where-Object { @('', '.', '..') -contains $_ }).Count) { $err.Add("$id`: edits[$k].entry must be a path inside the archive with / separators, such as dist/index.html"); continue }
                            foreach ($y in @(Get-AdTextEditErrors $x "$id`: edits[$k]" $en)) { $err.Add($y) }
                        }
                    }
                }
                'byte-patch' {
                    $fb = $null; $rb = $null
                    try { $fb = ConvertFrom-AdHex (AdGet $a 'find') } catch { }
                    try { $rb = ConvertFrom-AdHex (AdGet $a 'replace') } catch { }
                    if ((AdGet $a 'find') -isnot [string] -or $null -eq $fb -or $fb.Length -eq 0) { $err.Add("$id`: byte-patch needs find, a hex byte string such as ""74 0F E8""") }
                    elseif ((AdGet $a 'replace') -isnot [string] -or $null -eq $rb -or $rb.Length -ne $fb.Length) { $err.Add("$id`: byte-patch needs replace, a hex byte string of the same length as find ($($fb.Length) bytes)") }
                    elseif ((ConvertTo-AdHex $fb) -eq (ConvertTo-AdHex $rb)) { $err.Add("$id`: byte-patch replace equals find") }
                    foreach ($x in @(Get-AdCountErrors $a $id)) { $err.Add($x) }
                }
            }
        }
        if ($t -eq 'file-stub') {
            $tg = @(AdGet $a 'target' @())
            if (-not $tg.Count -or @($tg | Where-Object { $_ -isnot [string] -or -not $_.Trim() }).Count) { $err.Add("$id`: file-stub needs target[], file paths (* and ? allowed)") }
            if ($script:AdStubKinds -notcontains (AdGet $a 'stub')) { $err.Add("$id`: stub must be one of $($script:AdStubKinds -join ', ')") }
            elseif ((AdGet $a 'stub') -eq 'noop-exe' -and @($tg | Where-Object { $_ -is [string] -and $_ -notlike '*.exe' }).Count) { $err.Add("$id`: noop-exe stubs only .exe targets") }
            foreach ($x in @(Get-AdShaListErrors $a $id $false)) { $err.Add($x) }
        }
        if ($t -eq 'acl-deny-write' -and @('write', 'write+protect') -notcontains (AdGet $a 'rights' 'write')) { $err.Add("$id`: rights must be write (default) or write+protect") }
    }
    if ($err.Count) { throw ("invalid manifest: " + ($err -join '; ')) }
}

# ------------------------------------------------------------------ resolution
# Every Uninstall entry matched by displayName / publisher, in lookup order (HKLM 64, HKLM 32, HKCU), each with
# the registry view and key it came from.
function Find-AdUninstallEntries($rule) {
    $dn = AdGet $rule 'displayName'; $pub = AdGet $rule 'publisher'
    $found = New-Object System.Collections.Generic.List[object]
    if (-not $dn) { return $found }
    $sub = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
    foreach ($spec in @(@('HKLM', 64), @('HKLM', 32), @('HKCU', 64))) {
        $b = Open-AdHive $spec[0] $spec[1]; $root = $b.OpenSubKey($sub)
        if ($root) {
            foreach ($n in $root.GetSubKeyNames()) {
                $k = $root.OpenSubKey($n); if (-not $k) { continue }
                $d = [string]$k.GetValue('DisplayName'); $p = [string]$k.GetValue('Publisher')
                if ($d -match $dn -and (-not $pub -or $p -match $pub)) {
                    $view = if ($spec[0] -eq 'HKCU') { '' } elseif ($spec[1] -eq 32) { ' (32-bit view)' } else { ' (64-bit view)' }
                    $found.Add(@{ DisplayName = $d; DisplayVersion = [string]$k.GetValue('DisplayVersion'); InstallLocation = [string]$k.GetValue('InstallLocation')
                                  DisplayIcon = [string]$k.GetValue('DisplayIcon'); UninstallString = [string]$k.GetValue('UninstallString')
                                  Where = "$($spec[0])\$sub\$n$view" })
                }
                $k.Close()
            }
            $root.Close()
        }
        $b.Close()
    }
    $found
}
# The program a command line starts (quoted path, or the text up to the first '.exe'), environment variables expanded.
function Get-AdCommandExe([string]$cmd) {
    if (-not $cmd) { return $null }
    $c = $cmd.Trim()
    if ($c.StartsWith('"')) { $j = $c.IndexOf('"', 1); if ($j -lt 0) { return $null }; $c = $c.Substring(1, $j - 1) } else { $c = ($c -split ',')[0]; if ($c -match '^(.+?\.exe)') { $c = $Matches[1] } }
    [Environment]::ExpandEnvironmentVariables($c)
}
function Get-AdDirFromCommand([string]$cmd) {
    $c = Get-AdCommandExe $cmd
    if (-not $c) { return $null }
    try { [IO.Path]::GetDirectoryName($c) } catch { $null }
}
# Vendor identity of a candidate root. Applies to every source, including -InstallRoot and the environment
# variable, so an override cannot point at a look-alike folder. Returns @{ Refusal = $null or the reason;
# Summary = what passed, for the header }.
function Test-AdRootIdentity($r, [string]$d) {
    $id = AdGet $r 'identity'; $ok = @()
    $no = { param($why) @{ Refusal = $why; Summary = $null } }
    foreach ($f in @(AdGet $id 'files' @())) { if (-not (Test-Path -LiteralPath (Join-Path $d $f))) { return (& $no "expected file $f is missing") } }
    if (@(AdGet $id 'files' @()).Count) { $ok += "files present: $(@(AdGet $id 'files' @()) -join ', ')" }
    foreach ($t in @(AdGet $id 'text' @())) {
        $f = AdGet $t 'file'; $p = Join-Path $d $f
        if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return (& $no "identity file $f is missing") }
        if ([IO.File]::ReadAllText($p) -notmatch (AdGet $t 'regex')) { return (& $no "identity file $f does not match /$(AdGet $t 'regex')/") }
        $ok += "text check $f matches /$(AdGet $t 'regex')/"
    }
    $sg = AdGet $id 'signer'
    if ($sg) {
        $subjects = @()
        foreach ($f in @(AdGet $sg 'files' @())) {
            $p = Join-Path $d $f
            if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return (& $no "signed file $f is missing") }
            $s = Get-AuthenticodeSignature -LiteralPath $p
            if ("$($s.Status)" -ne 'Valid') { return (& $no "$f signature status is $($s.Status)") }
            if ($s.SignerCertificate.Subject -notmatch (AdGet $sg 'subject')) { return (& $no "$f is signed by '$($s.SignerCertificate.Subject)', expected /$(AdGet $sg 'subject')/") }
            $subjects += $s.SignerCertificate.Subject
        }
        $ok += "signer '$(@($subjects | Select-Object -Unique) -join "', '")' on $(@(AdGet $sg 'files' @()) -join ', ')"
    }
    @{ Refusal = $null; Summary = ($ok -join '; ') }
}
function Get-AdRootIdentityRefusal($r, [string]$d) { (Test-AdRootIdentity $r $d).Refusal }
# Returns @(root, how it was found, identity summary). Sets $script:Ad.Uninstall to the Uninstall entry that belongs
# to the chosen root (used by the 'uninstall' version source), or $null when none clearly does.
function Resolve-AdInstallRoot($m, [string]$override) {
    $r = AdGet $m 'installRoot'
    $must = @(AdGet $r 'mustContain' @())
    $cands = New-Object System.Collections.Generic.List[object]
    $mk = { param($src, $path, $explicit, $entry) $cands.Add(@{ Source = $src; Path = $path; Explicit = $explicit; Entry = $entry }) }
    if ($override) { & $mk '-InstallRoot override' $override $true $null }
    $ev = AdGet $r 'envVar'
    if ($ev -and [Environment]::GetEnvironmentVariable($ev)) { & $mk "environment variable $ev" ([Environment]::GetEnvironmentVariable($ev)) $true $null }
    $entries = @()
    $u = AdGet $r 'uninstall'
    if ($u) {
        $entries = @(Find-AdUninstallEntries $u)
        $locs = @($entries | Where-Object { $_.InstallLocation } | ForEach-Object { $_.InstallLocation.Trim().Trim('"').TrimEnd('\') } | Sort-Object -Unique)
        if ($locs.Count -gt 1) {
            Say 'WARN' "uninstall.displayName /$(AdGet $u 'displayName')/ matches $($entries.Count) entries with different InstallLocation values; each is tried in this order and must pass mustContain and identity (narrow the regex or add publisher):"
            foreach ($e in $entries) { Write-Host ("         - '{0}' {1} at '{2}' [{3}]" -f $e.DisplayName, $e.DisplayVersion, $e.InstallLocation, $e.Where) }
        }
        foreach ($e in $entries) {
            $tag = "'$($e.DisplayName)' ($($e.Where))"
            if ($e.InstallLocation) { & $mk "Uninstall InstallLocation of $tag" $e.InstallLocation $false $e }
            $d = Get-AdDirFromCommand $e.DisplayIcon; if ($d) { & $mk "Uninstall DisplayIcon of $tag" $d $false $e }
            $d = Get-AdDirFromCommand $e.UninstallString; if ($d) { & $mk "Uninstall UninstallString of $tag" $d $false $e }
        }
    }
    $sv = AdGet $r 'service'
    if ($sv) {
        $name = AdGet $sv 'name'
        $s = $null; try { $s = Get-AdService $name } catch { Say 'WARN' "service query for $name failed ($($_.Exception.Message)); not used to find the install root" }
        if ($s) {
            $d = Get-AdDirFromCommand $s.PathName
            for ($i = 0; $i -lt [int](AdGet $sv 'levelsUp' 0) -and $d; $i++) { $d = [IO.Path]::GetDirectoryName($d) }
            if ($d) { & $mk "service $name ImagePath" $d $false $null }
        }
    }
    foreach ($c in @(AdGet $r 'candidates' @())) { & $mk "candidate $c" ([Environment]::ExpandEnvironmentVariables($c)) $false $null }
    foreach ($c in $cands) {
        $d = $c.Path.Trim().Trim('"'); $explicit = $c.Explicit
        $missing = @($must | Where-Object { -not (Test-Path -LiteralPath (Join-Path $d $_)) })
        if (-not (Test-Path -LiteralPath $d -PathType Container) -or $missing) {
            # An explicit override that does not fit is an error, never a silent fall-through to another root.
            if ($explicit) { throw "install root '$d' (from $($c.Source)) is not $(AdGet $m 'name'): missing $(if ($missing) { $missing -join ', ' } else { 'the folder' })" }
            continue
        }
        $idr = Test-AdRootIdentity $r $d
        if ($idr.Refusal) {
            if ($explicit) { throw "install root '$d' (from $($c.Source)) fails the vendor identity check: $($idr.Refusal)" }
            Say 'WARN' "candidate root $d (from $($c.Source)) fails the vendor identity check: $($idr.Refusal)"; continue
        }
        $root = Get-AdNormal $d
        $entry = $c.Entry
        if (-not $entry) {
            $own = @($entries | Where-Object { $_.InstallLocation -and $(try { (Get-AdNormal $_.InstallLocation.Trim().Trim('"')) -ieq $root } catch { $false }) })
            if ($own.Count) { $entry = $own[0] } elseif ($entries.Count -eq 1) { $entry = $entries[0] }
        }
        $script:Ad.Uninstall = $entry
        return @($root, $c.Source, $idr.Summary)
    }
    throw "$(AdGet $m 'name') is not installed (no candidate root contains $($must -join ', ') and passes the identity check)."
}
function Resolve-AdVersionDir($m, [string]$root) {
    $vd = AdGet $m 'versionDir'
    if (-not $vd) { return $root }
    $must = AdGet $vd 'mustContain' ''
    $reg = AdGet $vd 'registry'
    if ($reg) {
        $hp = Split-AdRegPath (AdGet $reg 'path')
        $v = Get-AdRegValue $hp[0] (AdGet $reg 'view' 64) $hp[1] (AdGet $reg 'name' 'Version')
        if ($v.exists -and (Test-Path -LiteralPath (Join-Path (Join-Path $root $v.value) $must))) { return (Join-Path $root $v.value) }
    }
    $pat = AdGet $vd 'pattern' '.'
    $d = @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue | Where-Object {
            $_.Name -match $pat -and (-not $must -or (Test-Path -LiteralPath (Join-Path $_.FullName $must))) } |
        Sort-Object { $x = $null; if ([version]::TryParse($_.Name, [ref]$x)) { $x } else { [version]'0.0' } }, Name -Descending)
    if (-not $d) { throw "no version directory matching '$pat' with '$must' under $root" }
    $d[0].FullName
}
function Get-AdVersion($m) {
    $v = AdGet $m 'version'
    foreach ($s in @(AdGet $v 'sources' @())) {
        try {
            switch (AdGet $s 'source') {
                'registry' { $hp = Split-AdRegPath (AdGet $s 'path'); $r = Get-AdRegValue $hp[0] (AdGet $s 'view' 64) $hp[1] (AdGet $s 'name' 'Version'); if ($r.exists -and $r.value) { return "$($r.value)" } }
                'uninstall' { if ($script:Ad.Uninstall -and $script:Ad.Uninstall.DisplayVersion) { return $script:Ad.Uninstall.DisplayVersion } }
                'file' { $p = Expand-AdPath (AdGet $s 'path'); if (Test-Path -LiteralPath $p -PathType Leaf) { $fv = (Get-Item -LiteralPath $p).VersionInfo.FileVersion; if ($fv) { return ($fv -replace ',', '.' -replace '\s', '') } } }
                'dirname' { if ($script:Ad.Ver -ne $script:Ad.Root) { return (Split-Path -Leaf $script:Ad.Ver) } }
                'text' { $p = Expand-AdPath (AdGet $s 'path'); if (Test-Path -LiteralPath $p -PathType Leaf) { $t = [IO.File]::ReadAllText($p); if ($t -match (AdGet $s 'regex')) { return $Matches[1] } } }
            }
        } catch { }
    }
    $null
}
# Supported means: listed in version.supported.versions (the versions actually inspected), or, only when the
# manifest opts in with allowRange, inside min..max. An unknown version is never supported.
function Test-AdVersionSupported([string]$ver, $m) {
    $sup = AdGet (AdGet $m 'version') 'supported'
    if (-not $sup -or -not $ver) { return $false }
    $v = $ver.Trim(); $x = $null; $vx = [version]::TryParse(($v -replace '[^\d\.].*$', ''), [ref]$x)
    foreach ($s in @(AdGet $sup 'versions' @())) {
        $s = "$s".Trim(); if (-not $s) { continue }
        if ($s -ieq $v) { return $true }
        $y = $null; if ($vx -and $s -match '^[\d\.]+$' -and [version]::TryParse($s, [ref]$y) -and $x -eq $y) { return $true }
    }
    if ((AdGet $sup 'allowRange' $false) -and $vx) {
        $min = AdGet $sup 'min'; $max = AdGet $sup 'max'
        if ($min -and $max -and $x -ge [version]$min -and $x -le [version]$max) { return $true }
    }
    $false
}
# A version family is a line of builds the manifest expects to keep working: "8.2.*" (the dotted prefix) or
# {min, max} (inclusive). Text of the family a version falls in, else $null.
function Get-AdVersionFamily([string]$ver, $m) {
    if (-not $ver) { return $null }
    $x = $null; $vx = [version]::TryParse(($ver.Trim() -replace '[^\d\.].*$', ''), [ref]$x)
    foreach ($f in @(AdGet (AdGet (AdGet $m 'version') 'supported') 'families' @())) {
        if ($f -is [string]) {
            $pre = $f.Substring(0, $f.Length - 1)                       # '8.2.' of '8.2.*'
            if ($ver.Trim().StartsWith($pre, [StringComparison]::OrdinalIgnoreCase)) { return $f }
        } elseif ($vx -and (AdGet $f 'min') -and (AdGet $f 'max') -and $x -ge [version](AdGet $f 'min') -and $x -le [version](AdGet $f 'max')) {
            return "$(AdGet $f 'min')..$(AdGet $f 'max')"
        }
    }
    $null
}
# tested (listed, or inside an allowRange), family (a new build of a declared family: version-agnostic actions run,
# build-pinned ones only when their anchors re-pin) or unsupported (refused without -Force).
function Get-AdVersionStatus([string]$ver, $m) {
    if (Test-AdVersionSupported $ver $m) { return @{ Status = 'tested'; Family = $null } }
    $fam = Get-AdVersionFamily $ver $m
    if ($fam) { return @{ Status = 'family'; Family = $fam } }
    @{ Status = 'unsupported'; Family = $null }
}

# ------------------------------------------------------------------ journal
# journal.jsonl is append-only. A 'change' line is written BEFORE the mutation it describes (write-ahead): it
# carries the original state (first line for a key wins) and the state the tool is about to write ('after').
# An 'undone' line closes a key, so an interrupted -Uninstall never replays a finished restore.
function Protect-AdStateDir {
    $d = $script:Ad.StateDir
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    Invoke-AdNative icacls.exe @($d, '/inheritance:r', '/grant:r', '*S-1-5-18:(OI)(CI)F', '*S-1-5-32-544:(OI)(CI)F', '*S-1-5-32-545:(OI)(CI)RX') | Out-Null
}
function Add-AdJournalLine($e) {
    if (-not (Test-Path -LiteralPath $script:Ad.StateDir)) { Protect-AdStateDir }
    [IO.File]::AppendAllText($script:Ad.JournalPath, ((ConvertTo-Json -InputObject $e -Compress -Depth 10) + "`r`n"), (New-Object Text.UTF8Encoding $false))
}
# Active entries, oldest first: one per key, with the first-seen original and the latest after-state.
function Read-AdJournal {
    $active = [ordered]@{}
    if (Test-Path -LiteralPath $script:Ad.JournalPath) {
        foreach ($ln in [IO.File]::ReadAllLines($script:Ad.JournalPath)) {
            if (-not $ln.Trim()) { continue }
            $e = $ln | ConvertFrom-Json
            $k = [string](AdGet $e 'key')
            if ((AdGet $e 'kind' 'change') -eq 'note') { continue }      # a recorded choice, nothing to undo
            if ((AdGet $e 'kind' 'change') -eq 'undone') { if ($active.Contains($k)) { $active.Remove($k) }; continue }
            if ($active.Contains($k)) {
                $active[$k] | Add-Member -NotePropertyName after -NotePropertyValue (AdGet $e 'after') -Force
                $active[$k] | Add-Member -NotePropertyName data -NotePropertyValue (AdGet $e 'data') -Force
                # A later line may change how the object is held (file-stub taking over a placeholder folder under the
                # same fs: key): its prim, action and description win too; the first original never changes.
                foreach ($f in 'prim', 'actionId', 'actionType', 'desc') { $p = $e.PSObject.Properties[$f]; if ($p -and $null -ne $p.Value) { $active[$k] | Add-Member -NotePropertyName $f -NotePropertyValue $p.Value -Force } }
            } else {
                if ($null -eq $e.PSObject.Properties['after']) { $e | Add-Member -NotePropertyName after -NotePropertyValue $null }
                $active[$k] = $e
            }
        }
    }
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($v in $active.Values) { $list.Add($v) }
    $list
}
function Get-AdAfterKey($after) { ConvertTo-Json -InputObject $after -Compress -Depth 10 }
function Write-AdJournal($item) {
    $ak = Get-AdAfterKey $item.After
    if ($script:Ad.JournalKeys.ContainsKey($item.Key) -and $script:Ad.JournalKeys[$item.Key] -eq $ak) { return }
    Add-AdJournalLine ([ordered]@{ kind = 'change'; ts = (Get-Date -Format s); app = $script:Ad.AppId; actionId = $item.ActionId; actionType = $item.ActionType
                                   prim = $item.Prim; key = $item.Key; desc = $item.Desc; reversible = $item.Reversible; evidence = $item.Evidence
                                   version = $script:Ad.Version; data = $item.Data; original = $item.Original; after = $item.After })
    $script:Ad.JournalKeys[$item.Key] = $ak
    # The in-memory view of the active entries follows the same rule as Read-AdJournal: first original, latest after.
    $k = [string]$item.Key
    if ($script:Ad.Journal.Contains($k)) {
        $script:Ad.Journal[$k] | Add-Member -NotePropertyName after -NotePropertyValue $item.After -Force
        $script:Ad.Journal[$k] | Add-Member -NotePropertyName data -NotePropertyValue $item.Data -Force
        foreach ($f in @(@('prim', $item.Prim), @('actionId', $item.ActionId), @('desc', $item.Desc))) { $script:Ad.Journal[$k] | Add-Member -NotePropertyName $f[0] -NotePropertyValue $f[1] -Force }
    } else {
        $script:Ad.Journal[$k] = [pscustomobject]@{ key = $k; actionId = $item.ActionId; prim = $item.Prim; desc = $item.Desc; data = $item.Data; original = $item.Original; after = $item.After }
    }
}

# ------------------------------------------------------------------ planning
function New-AdItem($a, [string]$prim, [string]$key, [string]$desc, $data, $original, $after) {
    [pscustomobject]@{ ActionId = AdGet $a 'id'; ActionType = AdGet $a 'type'; Prim = $prim; Key = $key; Desc = $desc
                       Data = $data; Original = $original; After = $after; Category = AdGet $a 'category'; Reversible = [bool](AdGet $a 'reversible' $true)
                       Reapply = [bool](AdGet $a 'reapply' $false); Evidence = AdGet $a 'evidence'; VerifiedBy = @(AdGet $a 'verifiedBy' @()); Known = $null }
}
# The object an item changes, named the way an action's target list names it: service name, \Folder\TaskName,
# file or folder path, exe name, HKLM\Key\Value (reg-set, reg-delete-value, shellext-block, toast-off), HKLM\Key
# (deleted keys), browser:id (browser-ext-block), program path (firewall), the hook's own item key.
# knownFailure.targets entries are matched against it.
function Get-AdItemSubject($it) {
    $d = $it.Data
    switch ($it.Prim) {
        'service' { return $d.name }
        'task' { return "$($d.path)$($d.name)" }
        'ifeo' { return $d.name }
        { @('regset', 'regval') -contains $_ } { return "$($d.hive)\$($d.sub)\$($d.name)" }
        'extblock' { return "$($d.browser):$($d.id)" }
        'regdel' { return "$($d.hive)\$($d.parent)\$($d.name)" }
        'firewall' { return $d.program }
        'hook' { return $it.Key.Substring($it.Key.IndexOf('|') + 1) }
        { @('file2dir', 'dir2file', 'acl', 'iniset', 'jsonset', 'vedit', 'stub') -contains $_ } { return $d.path }
    }
    $null
}
# Registry names are compared in one spelling, the hive as HKLM\ or HKCU\ and no trailing backslash, so a targets
# entry may copy any spelling Split-AdRegPath accepts (HKEY_CURRENT_USER\, HKCU:\, a trailing \). Others pass as is.
function ConvertTo-AdKnownName([string]$s) {
    if ($s -notmatch '^(?i)(HKEY_LOCAL_MACHINE|HKLM:?|HKEY_CURRENT_USER|HKCU:?)\\') { return $s }
    ($s -replace '^(?i)(HKEY_LOCAL_MACHINE|HKLM:?)\\', 'HKLM\' -replace '^(?i)(HKEY_CURRENT_USER|HKCU:?)\\', 'HKCU\').TrimEnd('\')
}
# The knownFailure that covers this item, or $null. Without targets it covers every item of the action; with
# targets only the items whose subject equals one of them, or matches it when it has wildcards (tokens expanded).
function Get-AdKnownFailure($it) {
    $kf = $script:Ad.KnownFailures[$it.ActionId]
    if (-not $kf) { return $null }
    if (-not $script:Ad.KnownTargets.ContainsKey($it.ActionId)) { return $kf }
    $s = ConvertTo-AdKnownName (Get-AdItemSubject $it)
    if (-not $s) { return $null }
    foreach ($p in @($script:Ad.KnownTargets[$it.ActionId])) {
        if ($p -match '[\*\?]') { if ($s -like $p.Replace('[', '`[').Replace(']', '`]')) { return $kf } }
        elseif ($s -ieq $p) { return $kf }
    }
    $null
}
function Add-AdKnownFailed([string]$id, $kf) {
    $script:Ad.KnownFailed++
    if (-not $script:Ad.KnownBy.Contains($id)) { $script:Ad.KnownBy[$id] = @{ N = 0; Ref = "$(AdGet $kf 'ref')" } }
    $script:Ad.KnownBy[$id].N++
}
# A failed item: a known failure is a WARN counted apart (no diagnostics), anything else a FAIL with diagnostics.
function Write-AdItemFailure($it, $er) {
    $msg = $er.Exception.Message
    if ($it.Known) {
        Add-AdKnownFailed $it.ActionId $it.Known
        Say 'WARN' "[$($it.ActionId)] known failure (ref $(AdGet $it.Known 'ref')): $(AdGet $it.Known 'reason') :: $($it.Desc) :: $msg" -NoCount
    } else {
        Say 'FAIL' "$($it.Desc) :: $msg"
        if (Test-AdAccessDenied $er) { Write-AdDenialDiagnostics $it }
    }
}
function Get-AdRegSetItem($a, [string]$hive, $view, [string]$sub, [string]$name, $value, [string]$kind, [string]$desc) {
    $cur = Get-AdRegValue $hive $view $sub $name
    # The kind counts too: the String '030000' is not the Binary 03 00 00.
    if ($cur.exists -and $cur.kind -eq $kind -and (Test-AdSame $cur.value $value)) { Say 'SKIP' "$desc (already set)"; return }
    if ($cur.kind -eq 'Unknown') { throw "$hive\$sub $name holds data of a kind that cannot be journaled, so it could not be restored; not changed" }
    New-AdItem $a 'regset' "reg:$hive$view\$sub|$name" $desc @{ hive = $hive; view = "$view"; sub = $sub; name = $name; value = $value; kind = $kind } $cur ([ordered]@{ exists = $true; value = $value; kind = $kind })
}
function Get-AdRegDelItem($a, [string]$hive, $view, [string]$parent, [string]$name) {
    $sub = "$parent\$name"
    $why = Get-AdRegKeyRefusal $sub; if ($why) { throw $why }
    if (-not (Test-AdRegKey $hive $view $sub)) { return }
    New-AdItem $a 'regdel' "regkey:$hive$view\$sub" "Delete registry key $hive\$sub$(if ("$view" -eq '32' -and $hive -eq 'HKLM') { ' (32-bit view)' })" @{ hive = $hive; view = "$view"; parent = $parent; name = $name } @{ export = $null } ([ordered]@{ keyExists = $false })
}
function Get-AdTargets($a) {
    $t = @(AdGet $a 'target' @())
    foreach ($x in $t) { Resolve-AdTargets $x }
}
# True when a current target of the action names $path: equal to it, or matching it when the target has wildcards.
function Test-AdTargetNames($a, [string]$path) {
    foreach ($t in @(AdGet $a 'target' @())) {
        $x = Expand-AdPath $t
        if ($x -match '[\*\?]') { if ($path -like $x.Replace('[', '`[').Replace(']', '`]')) { return $true } }
        elseif ($path -ieq $x) { return $true }
    }
    $false
}
# Placeholders this action placed earlier (active journal entries) that are gone now, deleted by a cleaner, an updater
# or the user. A glob target resolves only against items that exist, so the journal finds them, not the target list.
# Each is planned again under its own key, its kind taken from the entry's after-state (the journal keeps its first
# original, and an identical after-state adds no line), while its parent folder exists and a current target still
# names it; otherwise a SKIP line says why. $planned holds the keys the target list already planned.
function Get-AdPlaceholderRedo($a, [string[]]$planned) {
    $id = AdGet $a 'id'; $bk = [bool](AdGet $a 'backup' $true); $chk = [bool](AdGet $a 'checkLoaded' $true)
    foreach ($e in @($script:Ad.Journal.Values)) {
        if ((AdGet $e 'actionId') -ne $id -or @('file2dir', 'dir2file', 'stub') -notcontains (AdGet $e 'prim')) { continue }
        $p = [string](AdGet (AdGet $e 'data') 'path'); $key = "fs:$p"
        if (-not $p -or @($planned) -contains $key -or (Test-Path -LiteralPath $p)) { continue }
        $kind = AdGet (AdGet $e 'after') 'kind'
        if (@('emptyDir', 'placeholderFile', 'stub') -notcontains $kind) { continue }
        if (-not (Test-AdTargetNames $a $p)) { Say 'SKIP' "${p}: the placeholder is gone, but no current target of $id names it; not re-created"; continue }
        # Set-AdPlaceholder creates missing parents, so it would rebuild a version folder the vendor removed.
        $parent = [IO.Path]::GetDirectoryName($p)
        if (-not $parent -or -not (Test-Path -LiteralPath $parent -PathType Container)) { Say 'SKIP' "${p}: parent gone (version moved?)"; continue }
        $why = Get-AdPathRefusal $p
        if ($why) { Say 'WARN' "${p}: the placeholder is gone and is not re-created: $why"; continue }
        if ($kind -eq 'emptyDir') {
            New-AdItem $a 'file2dir' $key "Re-create placeholder directory (deleted since it was placed): $p" @{ path = $p; backup = $bk; stopHosts = @() } @{ existed = $false } ([ordered]@{ kind = 'emptyDir' })
        } elseif ($kind -eq 'stub') {
            $ed = AdGet $e 'data'; $st = [string](AdGet $ed 'stub')
            New-AdItem $a 'stub' $key "Re-create $st stub file (deleted since it was placed): $p" @{ path = $p; stub = $st; backup = $bk; stopHosts = @(); expect = @(AdGet $ed 'expect' @()) } `
                @{ existed = $false } ([ordered]@{ kind = 'stub'; stub = $st; sha256 = (Get-AdShaBytes (Get-AdStubBytes $st)) })
        } else {
            $hosts = @(@(AdGet $a 'stopHosts' @()) | ForEach-Object { Get-AdNormal (Expand-AdPath $_) })
            New-AdItem $a 'dir2file' $key "Re-create read-only placeholder file (deleted since it was placed): $p" @{ path = $p; backup = $bk; checkLoaded = $chk; stopHosts = $hosts } @{ existed = $false } ([ordered]@{ kind = 'placeholderFile' })
        }
    }
}
function Get-AdPrebootIdentity([string]$scr) { "powershell.exe|-NoProfile -ExecutionPolicy Bypass -File `"$scr`"|" }
function Get-AdWatchIdentity([string]$installed) { "conhost.exe|--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$installed`" -Auto|" }
function Get-AdActionPlan($a) {
    $items = New-Object System.Collections.Generic.List[object]
    $type = AdGet $a 'type'; $id = AdGet $a 'id'
    switch ($type) {
        'service-disable' {
            foreach ($n in @(AdGet $a 'target' @())) {
                if ($script:Ad.CoreSvcs -contains $n.ToLowerInvariant()) { throw "core-function contract protects service $n" }
                $s = Get-AdService $n
                if (-not $s) { Say 'SKIP' "service $n not present"; continue }
                if ($s.StartMode -eq 'Disabled') { Say 'SKIP' "service $n already disabled"; continue }
                $items.Add((New-AdItem $a 'service' "svc:$n" "Disable service $n (was $($s.StartMode), $($s.State))" @{ name = $n; stop = [bool](AdGet $a 'stop' $true) } `
                    @{ startMode = "$($s.StartMode)"; state = "$($s.State)"; delayed = [bool](AdGet $s 'DelayedAutoStart' $false) } ([ordered]@{ startMode = 'Disabled' })))
            }
        }
        'task-disable' {
            # target: '\Folder\Name*' (that folder only); or taskPath (a folder, matched with its subfolders) plus
            # target name patterns (default '*'). Every search prints its match count, so a miss is visible.
            $specs = @(); $tpr = AdGet $a 'taskPath'
            if ($tpr) {
                $why = Get-AdTaskPathRefusal ([string]$tpr); if ($why) { throw $why }
                $tf = Get-AdTaskFolder ([string]$tpr); $names = @(AdGet $a 'target' @()); if (-not $names.Count) { $names = @('*') }
                foreach ($n in $names) { $specs += , @($tf, [string]$n, $true) }
            } else {
                foreach ($t in @(AdGet $a 'target' @())) {
                    $i = $t.LastIndexOf('\'); $tp = if ($i -ge 0) { $t.Substring(0, $i + 1) } else { '\' }
                    $specs += , @((Get-AdTaskFolder $tp), $t.Substring($i + 1), $false)
                }
            }
            foreach ($sp in $specs) {
                $found = @(Get-AdTasks $sp[0] $sp[1] -Recurse:$sp[2] | Where-Object { $_.TaskName -notlike "$($script:Ad.Prefix)Debloat-*" -and $_.TaskPath -notlike '\Microsoft\*' })
                $where = if ($sp[2]) { "$($sp[0]) and its subfolders" } else { "$($sp[0]) (this folder only; taskPath also searches subfolders)" }
                Say 'INFO' ("$id`: searched $where for $($sp[1]): $($found.Count) match$(if ($found.Count -ne 1) { 'es' })" + $(if ($found.Count) { " ($((@($found | ForEach-Object { "$($_.TaskPath)$($_.TaskName)" }) | Select-Object -First 5) -join ', '))" } else { '' }) +
                    (Get-AdTaskSearchNote $sp[0] $sp[1] $sp[2]))
                foreach ($f in $found) {
                    if ("$($f.State)" -eq 'Disabled') { Say 'SKIP' "task $($f.TaskPath)$($f.TaskName) already disabled"; continue }
                    $ti = Get-AdTaskIdentity $f
                    $items.Add((New-AdItem $a 'task' "task:$($f.TaskPath)$($f.TaskName)" "Disable scheduled task $($f.TaskPath)$($f.TaskName)" @{ path = $f.TaskPath; name = $f.TaskName } `
                        @{ state = "$($f.State)"; actions = $ti } ([ordered]@{ state = 'Disabled'; actions = $ti })))
                }
            }
        }
        'file-placeholder-dir' {
            $create = [bool](AdGet $a 'createIfMissing' $false); $bk = [bool](AdGet $a 'backup' $true)
            foreach ($f in (Get-AdTargets $a)) {
                Assert-AdPathSafe $f
                if (Test-Path -LiteralPath $f -PathType Container) { Say 'SKIP' "$f is already a placeholder directory"; continue }
                $je = if ($script:Ad.Journal.Contains("fs:$f")) { $script:Ad.Journal["fs:$f"] } else { $null }
                if ($je -and (AdGet $je 'prim') -eq 'stub') { Say 'SKIP' "$f is a stub file that $(AdGet $je 'actionId') (file-stub) placed; not replaced by a folder"; continue }
                if (Test-Path -LiteralPath $f -PathType Leaf) {
                    $fi = Get-Item -LiteralPath $f -Force
                    $items.Add((New-AdItem $a 'file2dir' "fs:$f" "Replace file with placeholder directory: $f" @{ path = $f; backup = $bk; stopHosts = @(@(AdGet $a 'stopHosts' @()) | ForEach-Object { Expand-AdPath $_ }) } `
                        @{ existed = $true; size = $fi.Length; sha256 = (Get-AdSha256 $f); fileVersion = $fi.VersionInfo.FileVersion; backup = $null } ([ordered]@{ kind = 'emptyDir' })))
                } elseif ($create -and $f -notmatch '[\*\?]' -and -not ($script:Ad.Journal.Contains("fs:$f") -and (AdGet $script:Ad.Journal["fs:$f"] 'actionId') -eq $id)) {
                    # A path journaled under this action is re-created by Get-AdPlaceholderRedo (parent check included);
                    # that step reads only this action's entries, so one journaled under another id is pre-created here.
                    $items.Add((New-AdItem $a 'file2dir' "fs:$f" "Pre-create placeholder directory (blocks re-download): $f" @{ path = $f; backup = $false; stopHosts = @() } @{ existed = $false } ([ordered]@{ kind = 'emptyDir' })))
                }
            }
            foreach ($x in @(Get-AdPlaceholderRedo $a @($items | ForEach-Object { $_.Key }))) { $items.Add($x) }
        }
        'dir-placeholder-file' {
            $create = [bool](AdGet $a 'createIfMissing' $false); $bk = [bool](AdGet $a 'backup' $true); $chk = [bool](AdGet $a 'checkLoaded' $true)
            $hosts = @(@(AdGet $a 'stopHosts' @()) | ForEach-Object { Get-AdNormal (Expand-AdPath $_) })
            foreach ($d in (Get-AdTargets $a)) {
                Assert-AdPathSafe $d
                if (Test-Path -LiteralPath $d -PathType Leaf) { Say 'SKIP' "$d is already a placeholder file"; continue }
                if (Test-Path -LiteralPath $d -PathType Container) {
                    $note = ''
                    if ($chk) {
                        # Loaded modules are matched by full path under this folder. Hosts named in stopHosts are left
                        # out here because they are stopped right before the change, where the check runs again.
                        $lu = Get-AdLoadedUnder $d -ExcludeImages $hosts
                        Write-AdModuleExemptions $lu
                        if ($lu.Hits.Count) { Say 'WARN' "$d has modules loaded in running processes ($(@($lu.Hits | Select-Object -First 3) -join '; ')$(if ($lu.Hits.Count -gt 3) { "; +$($lu.Hits.Count - 3) more" })); deferred: close them (or add the host to stopHosts) or reboot, and run again"; continue }
                        if ($lu.Unknown.Count) {
                            if ($script:Ad.Mode -eq 'Plan' -and -not (Test-AdIsAdmin)) { $note = " [loaded-module check incomplete without elevation: $($lu.Unknown.Count) process(es) could not be inspected; -Apply checks again]" }
                            else { Say 'WARN' "${d}: $($lu.Unknown.Count) process(es) could not be inspected for loaded modules ($(@($lu.Unknown | Select-Object -First 3) -join '; ')); deferred, since unknown is never read as not loaded"; continue }
                        }
                    }
                    $files = @(Get-ChildItem -LiteralPath $d -Recurse -File -Force -ErrorAction Stop)
                    $bytes = 0; foreach ($x in $files) { $bytes += $x.Length }
                    $items.Add((New-AdItem $a 'dir2file' "fs:$d" "Replace folder with read-only placeholder file: $d ($($files.Count) files)$note" @{ path = $d; backup = $bk; checkLoaded = $chk; stopHosts = $hosts } `
                        @{ existed = $true; fileCount = $files.Count; bytes = $bytes; backup = $null } ([ordered]@{ kind = 'placeholderFile' })))
                } elseif ($create -and $d -notmatch '[\*\?]' -and -not ($script:Ad.Journal.Contains("fs:$d") -and (AdGet $script:Ad.Journal["fs:$d"] 'actionId') -eq $id)) {
                    $items.Add((New-AdItem $a 'dir2file' "fs:$d" "Pre-create read-only placeholder file (blocks re-download): $d" @{ path = $d; backup = $false; checkLoaded = $false; stopHosts = @() } @{ existed = $false } ([ordered]@{ kind = 'placeholderFile' })))
                }
            }
            foreach ($x in @(Get-AdPlaceholderRedo $a @($items | ForEach-Object { $_.Key }))) { $items.Add($x) }
        }
        'acl-deny-write' {
            $pr = AdGet $a 'principal' 'CurrentUser'
            $sid = switch ($pr) { 'CurrentUser' { [Security.Principal.WindowsIdentity]::GetCurrent().User.Value } 'Users' { 'S-1-5-32-545' } default { $pr } }
            if ($sid -notmatch '^S-1-[\d-]+$') { throw "principal must be CurrentUser, Users or a SID: $pr" }
            $prot = (AdGet $a 'rights' 'write') -eq 'write+protect'
            $want = if ($prot) { $script:AdDenyWriteRights -bor $script:AdDenyProtectRights } else { $script:AdDenyWriteRights }
            $deny = if ($prot) { 'write, delete and permission changes' } else { 'write' }
            foreach ($p in (Get-AdTargets $a)) {
                Assert-AdPathSafe $p
                $exists = Test-Path -LiteralPath $p
                if (-not $exists -and -not (AdGet $a 'createIfMissing' $false)) { Say 'SKIP' "$p not present"; continue }
                $isDir = (-not $exists) -or (Test-Path -LiteralPath $p -PathType Container)
                $inh = if ($isDir) { [int]([Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit') } else { 0 }
                $pre = if ($exists) { Get-AdDenyRights $p $sid $inh } else { 0 }
                $added = $want -band (-bnot $pre)
                if (-not $added) { Say 'SKIP' "$p already denies $deny to $pr"; continue }
                # A folder created by -Apply is checked right after it is created (Invoke-AdItem).
                if ($prot -and $exists) { $why = Get-AdProtectRefusal $p $sid; if ($why) { throw $why } }
                $n = 0; if ($exists -and $isDir) { $n = @(Get-ChildItem -LiteralPath $p -Force -ErrorAction Stop).Count }
                $empty = [bool](AdGet $a 'emptyFirst' $false)
                $what = if ($empty -and $n) { "Empty ($n entries) and deny $deny" } else { "Deny $deny" }
                # after.rights is every right the tool has added for this key, so -Uninstall removes all of them even
                # when a rebuilt manifest added rights to an entry an earlier run made.
                $key = "acl:$p|$sid"; $all = $added
                if ($script:Ad.Journal.Contains($key)) { $all = $all -bor (Get-AdAclAdded $script:Ad.Journal[$key]) }
                $items.Add((New-AdItem $a 'acl' $key "$what to $pr on $p" @{ path = $p; sid = $sid; emptyFirst = $empty; inheritance = $inh; protect = $prot } `
                    @{ existed = $exists; entries = $n; preRights = $pre; addedRights = $added } ([ordered]@{ sid = $sid; rights = $all; inheritance = $inh })))
            }
        }
        'ifeo-block' {
            foreach ($n in @(AdGet $a 'target' @())) {
                $l = $n.ToLowerInvariant()
                if ($n -notmatch '^[\w\.\- ]+\.exe$') { throw "IFEO target must be a bare exe name: $n" }
                if ($script:AdGenericNames -contains $l) { throw "IFEO refuses generic name $n" }
                if ($script:Ad.CoreProcs -contains $l -or $script:Ad.Restartable -contains $l) { throw "core-function contract protects $n" }
                foreach ($sys in "$env:SystemRoot\System32", "$env:SystemRoot\SysWOW64") { if (Test-Path -LiteralPath (Join-Path $sys $n)) { throw "IFEO refuses ${n}: a Windows binary has that name" } }
                $sub = "SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$n"
                $cur = Get-AdRegValue 'HKLM' 64 $sub 'Debugger'
                if ($cur.exists -and $cur.value -eq $script:Ad.IfeoTarget) { Say 'SKIP' "IFEO $n already blocked"; continue }
                if ($cur.exists) { Say 'WARN' "IFEO $n already has Debugger '$($cur.value)'; left alone"; continue }
                $items.Add((New-AdItem $a 'ifeo' "ifeo:$l" "Block $n from starting (IFEO Debugger)" @{ name = $n } @{ keyExisted = $cur.keyExisted } ([ordered]@{ debugger = $script:Ad.IfeoTarget })))
            }
        }
        'reg-set' {
            $hp = Split-AdRegPath (AdGet $a 'target'); $view = AdGet $a 'view' 64; $kind = AdGet $a 'kind' 'DWord'
            $vals = AdGet $a 'values'
            $pairs = @(); if ($vals) { foreach ($p in $vals.PSObject.Properties) { $pairs += , @($p.Name, $p.Value) } } else { $pairs += , @((AdGet $a 'name'), (AdGet $a 'value')) }
            foreach ($p in $pairs) {
                $v = if ($kind -eq 'Binary') { ConvertTo-AdHex $p[1] } else { $p[1] }
                $it = Get-AdRegSetItem $a $hp[0] $view $hp[1] $p[0] $v $kind "Set $($hp[0])\$($hp[1]) $($p[0]) = $(if ($kind -eq 'Binary') { "hex $v" } else { $v })"
                if ($it) { $items.Add($it) }
            }
        }
        'reg-delete-key' {
            foreach ($t in @(AdGet $a 'target' @())) {
                $hp = Split-AdRegPath $t; $view = AdGet $a 'view' 64; $match = AdGet $a 'match'; $md = AdGet $a 'matchDefault'
                if ($match -or $md) {
                    # match tests the subkey name, matchDefault its default value as stored (environment variables not
                    # expanded); with both, a subkey must pass both.
                    $hits = 0
                    foreach ($n in (Get-AdRegSubKeys $hp[0] $view $hp[1])) {
                        if ($match -and $n -notmatch $match) { continue }
                        if ($md -and "$((Get-AdRegValue $hp[0] $view "$($hp[1])\$n" '').value)" -notmatch $md) { continue }
                        $hits++; $it = Get-AdRegDelItem $a $hp[0] $view $hp[1] $n; if ($it) { $items.Add($it) }
                    }
                    if (-not $hits) { Say 'SKIP' "${t}: no subkey matches$(if ($match) { " name /$match/" })$(if ($match -and $md) { ' and' })$(if ($md) { " default value /$md/" }) (view $view)" }
                } else {
                    $i = $hp[1].LastIndexOf('\'); $it = Get-AdRegDelItem $a $hp[0] $view $hp[1].Substring(0, $i) $hp[1].Substring($i + 1)
                    if ($it) { $items.Add($it) } else { Say 'SKIP' "$t not present" }
                }
            }
        }
        'reg-delete-value' {
            # One item per value: names[] (exact, case-insensitive) or match (regex over the value names) in every key
            # target names (* and ? allowed per segment). Each value is checked by Get-AdRegValueRefusal first.
            $view = AdGet $a 'view' 64; $match = AdGet $a 'match'; $names = @(AdGet $a 'names' @())
            foreach ($t in @(AdGet $a 'target' @())) {
                $hp = Split-AdRegPath $t; $hits = 0
                $keys = @(Resolve-AdRegKeys $hp[0] $view $hp[1])
                foreach ($sub in $keys) {
                    $b = Open-AdHive $hp[0] $view; $k = $b.OpenSubKey($sub); $present = @(); if ($k) { $present = @($k.GetValueNames()); $k.Close() }; $b.Close()
                    $pick = if ($match) { @($present | Where-Object { $_ -and $_ -match $match }) } else { @($present | Where-Object { $_ -and $names -contains $_ }) }
                    foreach ($n in $pick) {
                        $cur = Get-AdRegValue $hp[0] $view $sub $n
                        if (-not $cur.exists) { continue }
                        $why = Get-AdRegValueRefusal $sub $n $cur
                        if ($why) { throw "refused value $($hp[0])\$sub $n`: $why" }
                        $hits++
                        $items.Add((New-AdItem $a 'regval' "regval:$($hp[0])$view\$sub|$n" "Delete registry value $($hp[0])\$sub $n (was $(Format-AdRegData $cur.kind $cur.value))" `
                            @{ hive = $hp[0]; view = "$view"; sub = $sub; name = $n } ([ordered]@{ exists = $true; kind = $cur.kind; value = $cur.value }) ([ordered]@{ exists = $false })))
                    }
                }
                if (-not $hits) {
                    $what = if ($match) { "value matching /$match/" } else { "value named $($names -join ', ')" }
                    Say 'SKIP' "${t}: no $what present ($(if ($keys.Count) { "$($keys.Count) key(s) searched" } else { 'key not present' }), view $view)"
                }
            }
        }
        'browser-ext-block' {
            # ExtensionInstallBlocklist is a key of numbered REG_SZ values ("1", "2", ...), each holding one id. The
            # browser takes the list from HKLM when HKLM has one, else from HKCU; the two are never merged, so a new
            # HKLM list would switch off the owner's HKCU list. Ids therefore go into the list in force: HKCU when only
            # HKCU has entries, else HKLM. An id that list already holds is a SKIP; otherwise it goes under the lowest
            # free number, so no entry of the owner's own policy is ever overwritten.
            $brs = @(@(AdGet $a 'browsers' @('chrome', 'edge')) | ForEach-Object { "$_".ToLowerInvariant() })
            $xs = @(AdGet $a 'ids' @())
            Say 'INFO' "$id`: while a policy value is set, $(($brs | ForEach-Object { $script:AdBrowsers[$_].Label }) -join ' and ') show$(if ($brs.Count -eq 1) { 's' }) 'Managed by your organization' (side effect of browser-ext-block)"
            foreach ($br in $brs) {
                $spec = $script:AdBrowsers[$br]; $lists = @{}
                foreach ($p in $spec.Policy, $spec.UserPolicy) {
                    $l = @{ Hive = $p[0]; View = $p[1]; Sub = "$($p[2])\ExtensionInstallBlocklist"; Held = @{}; Taken = @() }
                    $b = Open-AdHive $l.Hive $l.View; $k = $b.OpenSubKey($l.Sub)
                    if ($k) {
                        foreach ($n in $k.GetValueNames()) { $l.Taken += $n; $v = $k.GetValue($n); if ($v -is [string]) { $l.Held[$v.Trim().ToLowerInvariant()] = $n } }
                        $k.Close()
                    }
                    $b.Close(); $lists[$l.Hive] = $l
                }
                $use = if (-not $lists.HKLM.Taken.Count -and $lists.HKCU.Taken.Count) { $lists.HKCU } else { $lists.HKLM }
                $hive = $use.Hive; $view = $use.View; $sub = $use.Sub; $held = $use.Held; $taken = $use.Taken
                if ($hive -eq 'HKLM') {
                    $off = @($lists.HKCU.Held.Keys | Where-Object { -not $held.ContainsKey($_) } | Sort-Object)
                    if ($off.Count) { Say 'WARN' "$($spec.Label) ignores HKCU\$($lists.HKCU.Sub) while HKLM\$sub has entries (the lists are not merged), so these ids held only there are not blocked: $($off -join ', '); add them to the HKLM list" }
                }
                $missing = Get-AdRegMissingFrom $hive $view $sub
                foreach ($x in $xs) {
                    if ($held.ContainsKey($x)) { Say 'SKIP' "$($spec.Label) already blocks $x ($hive\$sub value $($held[$x]))"; continue }
                    $n = 1; while ($taken -contains "$n") { $n++ }
                    $taken += "$n"; $held[$x] = "$n"
                    $items.Add((New-AdItem $a 'extblock' "extblock:$hive$view\$sub|$x" "Block browser extension $x in $($spec.Label): $hive\$sub value $n" `
                        @{ hive = $hive; view = "$view"; sub = $sub; name = "$n"; id = $x; browser = $br } ([ordered]@{ exists = $false; created = $missing }) ([ordered]@{ name = "$n"; value = $x })))
                }
                if (AdGet $a 'removeExternal' $false) {
                    foreach ($loc in $spec.External) { foreach ($x in $xs) { $it = Get-AdRegDelItem $a $loc[0] $loc[1] "$($loc[2])" $x; if ($it) { $items.Add($it) } } }
                }
            }
        }
        'shellext-block' {
            $clsids = @(AdGet $a 'clsids' @()); $label = AdGet $a 'label' "$($script:Ad.Name) shell extension"
            foreach ($g in $clsids) {
                if ($g -notmatch '^\{[0-9A-Fa-f\-]{36}\}$') { throw "bad CLSID $g" }
                $it = Get-AdRegSetItem $a 'HKLM' 64 'SOFTWARE\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked' $g $label 'String' "Block shell extension $g (Shell Extensions\Blocked)"
                if ($it) { $items.Add($it) }
            }
            $parents = @('*', 'Directory', 'Directory\Background', 'Drive', 'Folder', 'AllFilesystemObjects', 'lnkfile') + @(AdGet $a 'handlerParents' @())
            $hm = AdGet $a 'handlerMatch'
            foreach ($h in 'HKLM', 'HKCU') {
                $classes = if ($h -eq 'HKLM') { 'SOFTWARE\Classes' } else { 'Software\Classes' }
                if (AdGet $a 'removeClsid' $true) {
                    foreach ($g in $clsids) { foreach ($c in 'CLSID', 'WOW6432Node\CLSID') { $it = Get-AdRegDelItem $a $h 64 "$classes\$c" $g; if ($it) { $items.Add($it) } } }
                }
                foreach ($p in $parents) {
                    $parent = "$classes\$p\shellex\ContextMenuHandlers"
                    $b = Open-AdHive $h 64; $k = $b.OpenSubKey($parent)
                    $names = @()
                    if ($k) {
                        foreach ($n in $k.GetSubKeyNames()) {
                            $sk = $k.OpenSubKey($n); $dv = if ($sk) { [string]$sk.GetValue('') } else { '' }; if ($sk) { $sk.Close() }
                            # A vendor's own "off" switch often appends '-' to the CLSID; that handler is still this one.
                            $dvN = $dv.Trim().TrimEnd('-'); $nN = $n.Trim().TrimEnd('-')
                            if (($hm -and $n -match $hm) -or ($clsids -contains $dvN) -or ($clsids -contains $nN)) { $names += $n }
                        }
                        $k.Close()
                    }
                    $b.Close()
                    foreach ($n in $names) { $it = Get-AdRegDelItem $a $h 64 $parent $n; if ($it) { $items.Add($it) } }
                }
            }
        }
        'toast-off' {
            $base = 'Software\Microsoft\Windows\CurrentVersion\Notifications\Settings'
            $existing = Get-AdRegSubKeys 'HKCU' 64 $base
            foreach ($t in @(AdGet $a 'target' @())) {
                $ids = if ($t -match '[\*\?]') { @($existing | Where-Object { $_ -like $t }) } else { @($t) }
                foreach ($i in $ids) { $it = Get-AdRegSetItem $a 'HKCU' 64 "$base\$i" 'Enabled' 0 'DWord' "Turn off Windows notifications for $i"; if ($it) { $items.Add($it) } }
            }
        }
        'firewall-block-program' {
            $dir = AdGet $a 'direction' 'Outbound'
            # A rule made for a program that is gone stays until -Uninstall; the SKIP line names it (never removed here).
            $left = "-Uninstall removes it, or drop the target and rebuild"
            $seen = @()
            foreach ($p in (Get-AdTargets $a)) {
                Assert-AdPathSafe $p -NoTouch
                $name = Get-AdFirewallRuleName $id $p; $seen += $name
                if (-not (Test-Path -LiteralPath $p -PathType Leaf)) {
                    Say 'SKIP' "$p not present$(if (@(Get-AdFirewallRules $name).Count) { "; rule $name still present; $left" })"; continue
                }
                $grp = "AppDebloat-$($script:Ad.AppId)"; $rules = @(Get-AdFirewallRules $name); $was = ''
                if ($rules.Count) {
                    # A rebuilt manifest may have changed the direction: the tool's own rule (its group) is replaced.
                    $other = @($rules | Where-Object { "$($_.Direction)" -ne $dir } | ForEach-Object { "$($_.Direction)" } | Select-Object -Unique)
                    if (-not $other.Count) { Say 'SKIP' "firewall rule exists: $name"; continue }
                    if (@($rules | Where-Object { "$($_.Group)" -ne $grp }).Count) { Say 'WARN' "firewall rule $name blocks $($other -join ', ') traffic, not $dir as the manifest asks, and is not in group $grp; left as is"; continue }
                    $was = " (replaces the rule that blocks $($other -join ', ') traffic)"
                }
                $items.Add((New-AdItem $a 'firewall' "fw:$name" "Firewall: block $dir traffic of $p$was" @{ name = $name; program = $p; direction = $dir; group = $grp; replace = [bool]$rules.Count } @{ ruleExisted = $false } `
                    ([ordered]@{ name = $name; program = $p; group = $grp; direction = $dir })))
            }
            # A glob target names nothing once its file is gone; the journal still knows the rules made for it.
            foreach ($e in @($script:Ad.Journal.Values)) {
                if ((AdGet $e 'actionId') -ne $id -or (AdGet $e 'prim') -ne 'firewall') { continue }
                $prog = [string](AdGet (AdGet $e 'data') 'program'); $name = [string](AdGet (AdGet $e 'data') 'name')
                if (-not $prog -or $seen -contains $name -or (Test-Path -LiteralPath $prog -PathType Leaf) -or -not (Test-AdTargetNames $a $prog)) { continue }
                if (@(Get-AdFirewallRules $name).Count) { Say 'SKIP' "$prog not present; rule $name still present; $left" }
            }
        }
        'hosts-block' {
            # One marked block per action: '# AppDebloat:<app>:<action> begin', then '0.0.0.0 <name>' and ':: <name>' for
            # each name, then the end marker. A name the owner already maps outside the tool's lines is left to the owner.
            Say 'WARN' "$id`: hosts-block is discouraged (security products flag hosts edits); prefer firewall-block-program"
            if (-not (AdGet $a 'acknowledgeFlagging' $false)) { Say 'WARN' "$id`: skipped, set acknowledgeFlagging=true to use it"; break }
            Say 'INFO' "$id`: hosts entries reach apps that resolve names through Windows; an app's own resolver or DNS-over-HTTPS, and names a system proxy resolves, bypass them"
            $hp = Get-AdHostsPath
            if (-not (Test-Path -LiteralPath $hp -PathType Leaf)) { throw "hosts file not found at $hp; not created" }
            $text = [Text.Encoding]::GetEncoding(28591).GetString([IO.File]::ReadAllBytes($hp))
            $owner = Get-AdHostsOwnerNames $text; $want = @()
            foreach ($h in @(AdGet $a 'target' @())) {
                $why = Get-AdHostRefusal $h; if ($why) { throw "hosts-block refuses $why" }
                $l = $h.ToLowerInvariant()
                if ($owner.ContainsKey($l)) { Say 'WARN' "$id`: $h is already mapped by a line the tool did not write ('$($owner[$l])'); left to the owner"; continue }
                if ($want -notcontains $l) { $want += $l }
            }
            $marks = Get-AdHostsMarks $id
            $inner = @(); foreach ($l in $want) { $inner += "0.0.0.0 $l"; $inner += ":: $l" }
            $m = Find-AdHostsBlock $text $marks
            if (-not $inner.Count) { Say 'SKIP' "$id`: no host name left to add"; break }
            # Lines an engine before 1.7 wrote for these names ('0.0.0.0 <name> # AppDebloat:<app>', one run at a time,
            # each journaled alone) are found in the file itself and go when the block is written.
            $names = (@(@(AdGet $a 'target' @()) | ForEach-Object { [regex]::Escape("$_") }) -join '|')
            $old = @([regex]::Matches($text, '(?im)^0\.0\.0\.0[ \t]+(?:' + $names + ')[ \t]+# AppDebloat:' + [regex]::Escape($script:Ad.AppId) + '[ \t]*(?=\r?\n|\z)') | ForEach-Object { $_.Value })
            if (-not $old.Count -and $m -and (Test-AdSame @([regex]::Split($m.Value.TrimEnd("`r", "`n"), '\r?\n') | Select-Object -Skip 1 | Select-Object -SkipLast 1) $inner)) { Say 'SKIP' "$id`: hosts entries present"; break }
            $block = @($marks[0]) + $inner + @($marks[1])
            $items.Add((New-AdItem $a 'hosts' "hosts:$id" "hosts: sink $($want -join ', ') (0.0.0.0 and ::) in $hp$(if ($m) { ', replacing the tool''s earlier block' })$(if ($old.Count) { ", replacing $($old.Count) line(s) an older engine wrote" })" `
                @{ domains = $want; lines = $block; path = $hp; format = 'block'; oldLines = $old } @{ existed = $true } ([ordered]@{ format = 'block'; lines = $block })))
        }
        { $script:AdVeditTypes -contains $_ } {
            # Normalized, so two spellings of one file ({root}\a\b, {root}/a/b, {ver}\b) share one journal chain.
            $f = Get-AdNormal (Expand-AdPath ([string](AdGet $a 'target')))
            Assert-AdPathSafe $f -EditInPlace
            if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { Say 'SKIP' "$id`: $f not present"; break }
            $owners = Get-AdOwnerPaths $a
            $expect = @(Get-AdExpect $a)
            $op = [ordered]@{}
            foreach ($k in 'text', 'comment', 'find', 'regex', 'replace', 'count', 'match', 'set', 'remove', 'edits', 'encoding') { $p = $a.PSObject.Properties[$k]; if ($p) { $op[$k] = $p.Value } }
            $raw = [IO.File]::ReadAllBytes($f); $sha = Get-AdShaBytes $raw
            $st = Get-AdVeditState $f $sha $id $expect $type $op
            if ($st.Status -eq 'applied') { Say 'SKIP' "$id`: $f already carries this edit (sha256 $(Get-AdShort $sha))"; break }
            $re = ''
            if ($st.Status -eq 'changed') {
                $b = Get-AdVeditRebase $f $st $id $expect
                $re = "; replaces its earlier write (sha256 $(Get-AdShort $sha)) from the state under it"; $raw = $b.Raw; $sha = $b.Sha; $st = $b.State
            }
            $repin = $null; $rn = ''
            if ($st.Status -eq 'drift') {
                # A buildPinned edit fits only its pinned file: Test-AdVeditRepin refuses it first, on the tested version too.
                $rp = Test-AdVeditRepin $a $type $f $raw $op $id
                if (-not $rp.Ok) {
                    if ($script:Ad.NewVersion) { Add-AdPending $id "$f (sha256 $(Get-AdShort $sha)): $($rp.Reason)"; break }
                    throw "$(Get-AdDriftText $f $sha); re-pin refused: $($rp.Reason)"
                }
                $expect = @($expect) + @($sha); $st.Status = 'fresh'
                $repin = @{ sha256 = $sha; checks = $rp.Checks }; $rn = "; re-pinned for new build ($($rp.Checks))"
            }
            $data = @{ path = $f; type = $type; op = $op; owners = $owners; expect = $expect; base = @{ sha256 = $sha; backup = $null }; repin = $repin }
            $r = Invoke-AdVeditCompute $data $raw $id
            if (-not $r.Changed) { Say 'SKIP' "$id`: $f already has what the edit writes (no byte changes)"; break }
            if ($type -eq 'byte-patch' -and $raw.Length -gt 64 -and $raw[0] -eq 0x4D -and $raw[1] -eq 0x5A) { Say 'INFO' "$id`: $f is a PE file: after the patch its Authenticode signature is invalid, and a loader that checks signatures refuses it" }
            $run = @(Get-AdRunningByPath $owners)
            if ($run.Count) { Say 'WARN' "$id`: $f is not edited while $($run -join ', ') runs (onlyWhenNotRunning); deferred: close it and run again"; break }
            $on = if ($st.Status -eq 'ontop') { ", on top of the tool's edit by $(@($st.Chain)[0])" } else { '' }
            $items.Add((New-AdItem $a 'vedit' "vedit:$f|$id" "Vendor edit ($type) of ${f}: $($r.Note)$on$re$rn (sha256 $(Get-AdShort $sha))" $data `
                ([ordered]@{ sha256 = $sha; size = $raw.Length; backup = $null }) ([ordered]@{ sha256 = $(if ($r.ContainsKey('Bytes')) { Get-AdShaBytes $r.Bytes } else { $null }) })))
        }
        'file-stub' {
            # A whole file swapped for fixed inert content (lever 2 family), read-only. A folder placeholder that
            # file-placeholder-dir journaled at the same path is taken over under its fs: key, keeping its first original.
            $stub = [string](AdGet $a 'stub'); $sb = Get-AdStubBytes $stub; $ssha = Get-AdShaBytes $sb
            $create = [bool](AdGet $a 'createIfMissing' $false); $bk = [bool](AdGet $a 'backup' $true)
            $expect = @(Get-AdExpect $a)
            $hosts = @(@(AdGet $a 'stopHosts' @()) | ForEach-Object { Get-AdNormal (Expand-AdPath $_) })
            $after = [ordered]@{ kind = 'stub'; stub = $stub; sha256 = $ssha }
            foreach ($f in (Get-AdTargets $a)) {
                Assert-AdPathSafe $f
                $key = "fs:$f"; $je = if ($script:Ad.Journal.Contains($key)) { $script:Ad.Journal[$key] } else { $null }
                $data = @{ path = $f; stub = $stub; backup = $bk; stopHosts = $hosts; expect = $expect }
                if (Test-Path -LiteralPath $f -PathType Container) {
                    if (-not ($je -and (AdGet $je 'prim') -eq 'file2dir' -and (AdGet (AdGet $je 'after') 'kind') -eq 'emptyDir')) { Say 'WARN' "$id`: $f is a folder the tool did not place; not replaced"; continue }
                    if (@(Get-ChildItem -LiteralPath $f -Force).Count) { Say 'WARN' "$id`: the tool's placeholder folder $f is not empty; not replaced"; continue }
                    $items.Add((New-AdItem $a 'stub' $key "Replace the tool's placeholder folder with a read-only $stub stub file: $f" $data (AdGet $je 'original') $after))
                    continue
                }
                if (Test-Path -LiteralPath $f -PathType Leaf) {
                    $sha = Get-AdSha256 $f
                    if ($sha -eq $ssha) { Say 'SKIP' "$f is already a $stub stub"; continue }
                    if ($stub -eq 'noop-exe' -and (Test-AdNoopStub $f) -and $je -and (AdGet $je 'prim') -eq 'stub') { Say 'SKIP' "$f is already a noop-exe stub (an earlier compile)"; continue }
                    $first = [string](AdGet (AdGet $je 'original') 'sha256')
                    if ($expect.Count -and $expect -notcontains $sha -and $sha -ne $first) {
                        if ($script:Ad.NewVersion) { Add-AdPending $id "$f is a new build (sha256 $(Get-AdShort $sha)) that expectSha256 does not pin" }
                        else { Say 'FAIL' "${id}: $(Get-AdDriftText $f $sha)" }
                        continue
                    }
                    $fi = Get-Item -LiteralPath $f -Force
                    $items.Add((New-AdItem $a 'stub' $key "Replace file with a read-only $stub stub: $f (sha256 $(Get-AdShort $sha))" $data `
                        ([ordered]@{ existed = $true; size = $fi.Length; sha256 = $sha; fileVersion = $fi.VersionInfo.FileVersion; backup = $null }) $after))
                    continue
                }
                if ($create -and $f -notmatch '[\*\?]' -and -not ($je -and (AdGet $je 'actionId') -eq $id)) {
                    $parent = [IO.Path]::GetDirectoryName($f)
                    if (-not (Test-Path -LiteralPath $parent -PathType Container)) { Say 'SKIP' "${f}: parent folder not present"; continue }
                    $items.Add((New-AdItem $a 'stub' $key "Pre-create a read-only $stub stub (blocks re-download): $f" $data ([ordered]@{ existed = $false }) $after))
                }
            }
            foreach ($x in @(Get-AdPlaceholderRedo $a @($items | ForEach-Object { $_.Key }))) { $items.Add($x) }
        }
        'preboot-file-edit' {
            $triples = @()
            $sec = AdGet $a 'section'; $set = AdGet $a 'set'
            if ($set) { foreach ($p in $set.PSObject.Properties) { $triples += , @($sec, $p.Name, [string]$p.Value) } }
            foreach ($ds in @(AdGet $a 'dropFromSections' @())) { if ($set) { foreach ($p in $set.PSObject.Properties) { $triples += , @($ds, $p.Name, $null) } } }
            $jobs = @(); $orig = @(); $diffs = @()
            foreach ($f in (Get-AdTargets $a)) {
                Assert-AdPathSafe $f -EditInPlace
                if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { continue }
                $r = Update-AdIni $f $triples $false
                if ($r.Diff.Count) { $jobs += [ordered]@{ file = $f; triples = $triples }; $orig += [ordered]@{ file = $f; triples = $r.Original }; $diffs += $r.Diff }
            }
            if (-not $jobs) { Say 'SKIP' "$id`: settings already in place (or no file)"; break }
            $task = "$($script:Ad.Prefix)Debloat-Preboot-$id"
            $body = New-AdPrebootScript $task $jobs $false
            $scr = Join-Path $script:Ad.StateDir "preboot-$id.ps1"
            if ((Test-Path -LiteralPath $scr) -and ([IO.File]::ReadAllText($scr) -eq $body) -and @(Get-AdTasks '\' $task -Exact).Count) {
                Say 'SKIP' "$id`: edit already scheduled for next boot ($task)"; break
            }
            $items.Add((New-AdItem $a 'preboot' "preboot:$id" "Schedule pre-logon edit ($task): $((@($diffs) | Select-Object -Unique) -join ', ')" @{ task = $task; script = $scr; jobs = $jobs } @{ jobs = $orig } `
                ([ordered]@{ task = $task; identity = (Get-AdPrebootIdentity $scr); jobs = $jobs })))
        }
        'ini-set' {
            $sec = [string](AdGet $a 'section'); $key = [string](AdGet $a 'key'); $enc = [string](AdGet $a 'encoding' '')
            $val = AdGet $a 'value'; if ($null -ne $val) { $val = [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0}', $val) }
            $owners = Get-AdOwnerPaths $a
            foreach ($f in @(@(AdGet $a 'path') | ForEach-Object { Resolve-AdTargets $_ })) {
                Assert-AdPathSafe $f -EditInPlace
                if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { Say 'SKIP' "$id`: $f not present"; continue }
                $r = Update-AdIni $f @(, @($sec, $key, $val)) $false $enc
                $was = $r.Original[0][2]
                $show = if ($null -eq $val) { "remove [$sec] $key" } else { "set [$sec] $key=$val" }
                if (-not $r.Diff.Count) { Say 'SKIP' "$id`: $f already has $(if ($null -eq $val) { "no [$sec] $key" } else { "[$sec] $key=$val" })"; continue }
                $run = @(Get-AdRunningByPath $owners)
                if ($run.Count) { Say 'WARN' "$id`: $f is not edited while $($run -join ', ') runs (onlyWhenNotRunning); deferred: close it and run again"; continue }
                $items.Add((New-AdItem $a 'iniset' "ini:$f|$sec|$key" "INI: $show in $f (was $(if ($null -eq $was) { 'absent' } else { "'$was'" }))" `
                    @{ path = $f; section = $sec; key = $key; value = $val; encoding = $enc; owners = $owners } `
                    ([ordered]@{ exists = ($null -ne $was); value = $was; sectionExisted = (@($r.Sections) -contains $sec) }) ([ordered]@{ exists = ($null -ne $val); value = $val })))
            }
        }
        'json-set' {
            $ptr = [string](AdGet $a 'pointer'); $segs = ConvertFrom-AdJsonPointer $ptr
            $want = ConvertTo-AdJsonCanon (AdGet $a 'value')
            $owners = Get-AdOwnerPaths $a
            foreach ($f in @(@(AdGet $a 'path') | ForEach-Object { Resolve-AdTargets $_ })) {
                Assert-AdPathSafe $f -EditInPlace
                if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { Say 'SKIP' "$id`: $f not present"; continue }
                $doc = Read-AdTextFile $f
                try { $loc = [AppDebloat.JsonPtr]::Find($doc.Text, $segs) } catch { throw "$f is not JSON the engine can edit: $($_.Exception.GetBaseException().Message)" }
                if ($loc.Found) {
                    $raw = $doc.Text.Substring($loc.ValStart, $loc.ValEnd - $loc.ValStart)
                    if ([AppDebloat.JsonPtr]::Canon($raw) -eq $want) { Say 'SKIP' "$id`: $f already has $ptr = $want"; continue }
                    $orig = [ordered]@{ exists = $true; raw = $raw }; $after = [ordered]@{ exists = $true; canon = $want }
                    $was = $raw
                } elseif ($loc.ParentIsObject) {
                    $mem = New-AdJsonMember $segs $loc.Depth $want
                    $cptr = '/' + ((@($segs[0..$loc.Depth]) | ForEach-Object { $_.Replace('~', '~0').Replace('/', '~1') }) -join '/')
                    $orig = [ordered]@{ exists = $false; created = $cptr }; $after = [ordered]@{ exists = $true; canon = $want; created = $cptr; createdCanon = $mem.Value }
                    $was = 'absent'
                } else { throw "$f`: $ptr cannot be set, the part after '/$(($segs[0..([Math]::Max(0, $loc.Depth - 1))]) -join '/')' is not an object member (missing array element or scalar parent)" }
                $run = @(Get-AdRunningByPath $owners)
                if ($run.Count) { Say 'WARN' "$id`: $f is not edited while $($run -join ', ') runs (onlyWhenNotRunning); deferred: close it and run again"; continue }
                $items.Add((New-AdItem $a 'jsonset' "json:$f|$ptr" "JSON: set $ptr = $want in $f (was $was)" @{ path = $f; pointer = $ptr; canon = $want; owners = $owners } $orig $after))
            }
        }
        'hook' {
            $hn = AdGet $a 'hook'; $h = $script:Ad.Hooks[$hn]
            if (-not (AdGet $h 'Plan') -or -not (AdGet $h 'Apply')) { throw "hook '$hn' is not defined (needs Plan and Apply)" }
            foreach ($r in @(& $h.Plan $script:Ad $a)) {
                if ($null -eq $r) { continue }
                $items.Add((New-AdItem $a 'hook' "hook:$hn|$($r.Key)" $r.Desc @{ hook = $hn; data = $r.Data } $r.Original (AdGet $r 'After')))
            }
            if (-not $items.Count) { Say 'SKIP' "$id`: hook $hn reports nothing to change" }
        }
    }
    $items
}
function Get-AdSha256Text([string]$s) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($s)) | ForEach-Object { $_.ToString('x2') }) } finally { $sha.Dispose() }
}
function New-AdPrebootScript([string]$task, $jobs, [bool]$restore) {
    $json = (ConvertTo-Json -InputObject @($jobs) -Depth 6 -Compress) -replace "'", "''"
    $log = (Join-Path $script:Ad.StateDir 'preboot.log') -replace "'", "''"
    $tail = if ($restore) {
        # The state folder goes only after a clean -Uninstall (journal gone) and when no other restore is pending.
        "if (-not (Test-Path -LiteralPath '$($script:Ad.JournalPath -replace "'", "''")') -and -not (Get-ScheduledTask -TaskName '$($script:Ad.Prefix)Debloat-Restore-*' -ErrorAction SilentlyContinue)) { Remove-Item -LiteralPath '$($script:Ad.StateDir -replace "'", "''")' -Recurse -Force }"
    } else { '' }
    @"
`$ErrorActionPreference = 'Stop'
function Update-AdIni {${function:Update-AdIni}}
`$jobs = ConvertFrom-Json '$json'
`$ok = `$true
foreach (`$j in @(`$jobs)) {
    try { `$r = Update-AdIni `$j.file @(`$j.triples) `$true; Add-Content -LiteralPath '$log' "`$(Get-Date -Format s) $task `$(`$j.file) :: `$(`$r.Diff -join ', ')" }
    catch { `$ok = `$false; Add-Content -LiteralPath '$log' "`$(Get-Date -Format s) FAILED $task `$(`$j.file) :: `$(`$_.Exception.Message)" }
}
if (`$ok) {
    Unregister-ScheduledTask -TaskName '$task' -Confirm:`$false
    $tail
}
"@
}
function Register-AdPrebootTask([string]$task, [string]$scr, [string]$body) {
    Protect-AdStateDir
    [IO.File]::WriteAllText($scr, $body, (New-Object Text.UTF8Encoding $true))
    $act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$scr`""
    $pri = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    Register-ScheduledTask -TaskName $task -Action $act -Trigger (New-ScheduledTaskTrigger -AtStartup) -Principal $pri -Force `
        -Description "AppDebloat $($script:Ad.AppId): one-shot settings edit before logon, removes itself after success" | Out-Null
}

# ------------------------------------------------------------------ execution
function Get-AdBackupPath([string]$key) {
    $dir = Join-Path $script:Ad.StateDir 'backup'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
    Join-Path $dir (Get-AdSha256Text $key).Substring(0, 16)
}
function Invoke-AdItem($it) {
    $d = $it.Data
    # Backups and exports happen before the journal line, so the journal always points at a real copy.
    $first = -not $script:Ad.JournalKeys.ContainsKey($it.Key)
    # Re-checked right before the change, before anything is journaled: a deferral leaves no trace.
    if ($it.Prim -eq 'dir2file' -and (Test-Path -LiteralPath $d.path -PathType Container)) {
        Assert-AdPathSafe $d.path
        foreach ($h in @($d.stopHosts)) { if ($h) { Stop-AdProcessByPath $h } }
        if ($d.checkLoaded) {
            $lu = Get-AdLoadedUnder $d.path -Fresh
            Write-AdModuleExemptions $lu
            if ($lu.Hits.Count -or $lu.Unknown.Count) {
                $why = if ($lu.Hits.Count) { "modules are loaded ($(@($lu.Hits | Select-Object -First 3) -join '; '))" } else { "$($lu.Unknown.Count) process(es) could not be inspected ($(@($lu.Unknown | Select-Object -First 3) -join '; '))" }
                Say 'WARN' "$($d.path) not replaced: $why; deferred: reboot and run again"; return 'warned'
            }
            # A choice to skip uninspectable processes is recorded next to the change it allowed.
            if ($lu.Ignored.Count) {
                Add-AdJournalLine ([ordered]@{ kind = 'note'; ts = (Get-Date -Format s); app = $script:Ad.AppId; actionId = $it.ActionId; key = $it.Key
                                               note = 'loaded-module check skipped uninspectable processes'; skipped = @($lu.Ignored)
                                               patterns = @(@($script:Ad.IgnoreUninspectable) | ForEach-Object { "$($_.Pattern) ($($_.Source))" }) })
            }
        }
    }
    if ($it.Prim -eq 'iniset' -or $it.Prim -eq 'jsonset') {
        $run = @(Get-AdRunningByPath @($d.owners))
        if ($run.Count) { Say 'WARN' "$($d.path) not edited while $($run -join ', ') runs (onlyWhenNotRunning); deferred: close it and run again"; return 'warned' }
    }
    if ($it.Prim -eq 'extblock' -and (Get-AdRegValue $d.hive $d.view $d.sub $d.name).exists) {
        Say 'WARN' "$($d.hive)\$($d.sub) value $($d.name) was taken after the plan was made; $($d.id) not written; deferred: run again"; return 'warned'
    }
    # Vendor edits are computed again from the file as it is now: an earlier action of this run may have edited it
    # (a chain), and that write is the base this one builds on. The state before the edit goes to backup\ first.
    if ($it.Prim -eq 'vedit') {
        $run = @(Get-AdRunningByPath @($d.owners))
        if ($run.Count) { Say 'WARN' "$($d.path) not edited while $($run -join ', ') runs (onlyWhenNotRunning); deferred: close it and run again"; return 'warned' }
        Assert-AdPathSafe $d.path -EditInPlace
        $raw = [IO.File]::ReadAllBytes($d.path); $sha = Get-AdShaBytes $raw
        $st = Get-AdVeditState $d.path $sha $it.ActionId @($d.expect) ([string]$d.type) $d.op
        if ($st.Status -eq 'applied') { Say 'SKIP' "$($d.path) already carries edit $($it.ActionId)"; return 'warned' }
        if ($st.Status -eq 'changed') { $b = Get-AdVeditRebase $d.path $st $it.ActionId @($d.expect); $raw = $b.Raw; $sha = $b.Sha; $st = $b.State }
        if ($st.Status -eq 'drift') { throw (Get-AdDriftText $d.path $sha) }
        $r = Invoke-AdVeditCompute $d $raw $it.ActionId -Assemble
        if (-not $r.Changed) { Say 'SKIP' "$($d.path) already has what edit $($it.ActionId) writes"; return 'warned' }
        if (-not (Test-Path -LiteralPath $script:Ad.StateDir)) { Protect-AdStateDir }
        $bk = Save-AdVeditBackup $raw $sha $d.path
        $d.base = @{ sha256 = $sha; backup = $bk }
        $it.Original = [ordered]@{ sha256 = $sha; size = $raw.Length; backup = $bk }   # journaled only on first touch
        $it.After = [ordered]@{ sha256 = (Get-AdShaBytes $r.Bytes) }
        $it | Add-Member -NotePropertyName NewBytes -NotePropertyValue $r.Bytes -Force
        $rpn = AdGet $d 'repin'
        if ($rpn -and [string](AdGet $rpn 'sha256') -eq $sha) { Save-AdLearnedPin $it.ActionId $d.path $sha ([string](AdGet $rpn 'checks')) }
    }
    if ($it.Prim -eq 'hosts' -and (AdGet $d 'format') -eq 'block') {
        $hp = [string]$d.path; $enc = [Text.Encoding]::GetEncoding(28591)
        $text = $enc.GetString([IO.File]::ReadAllBytes($hp))
        foreach ($ol in @(AdGet $d 'oldLines' @())) { $text = [regex]::new('(?m)^' + [regex]::Escape([string]$ol) + '(\r?\n|\z)').Replace($text, '', 1) }
        $nl = if (-not $text.Length -or $text.Contains("`r`n")) { "`r`n" } else { "`n" }
        $block = (@($d.lines) -join $nl) + $nl
        $m = Find-AdHostsBlock $text @(@($d.lines)[0], @($d.lines)[-1])
        if ($m) {
            # The tool's own earlier block is replaced in place; a newline the first write added stays recorded.
            $added = [bool](AdGet (AdGet $(if ($script:Ad.Journal.Contains($it.Key)) { $script:Ad.Journal[$it.Key] }) 'after') 'addedNewline' $false)
            $new = $text.Substring(0, $m.Index) + $block + $text.Substring($m.Index + $m.Length)
        } else {
            $added = $text.Length -gt 0 -and -not $text.EndsWith("`n", [StringComparison]::Ordinal)
            $new = $text + $(if ($added) { $nl } else { '' }) + $block
        }
        $it.After = [ordered]@{ format = 'block'; lines = @($d.lines); newline = $(if ($nl -eq "`r`n") { 'crlf' } else { 'lf' }); addedNewline = $added }
        $it | Add-Member -NotePropertyName NewBytes -NotePropertyValue $enc.GetBytes($new) -Force
    }
    if ($first -and -not (Test-Path -LiteralPath $script:Ad.StateDir)) { Protect-AdStateDir }
    if ($first -and $it.Prim -eq 'regdel') {
        $dir = Join-Path $script:Ad.StateDir 'regkeys'; if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
        $file = Join-Path $dir ((Get-AdSha256Text $it.Key).Substring(0, 16) + '.reg')
        Invoke-AdNative reg.exe @('export', "$($d.hive)\$($d.parent)\$($d.name)", $file, '/y', "/reg:$($d.view)") | Out-Null
        $it.Original.export = $file
    }
    if ($first -and @('file2dir', 'stub') -contains $it.Prim -and $d.backup -and (Test-Path -LiteralPath $d.path -PathType Leaf)) {
        $bk = (Get-AdBackupPath $it.Key) + '.bin'
        Copy-Item -LiteralPath $d.path -Destination $bk -Force
        if ((Get-AdSha256 $bk) -ne $it.Original.sha256) { throw "backup of $($d.path) does not match its hash; nothing changed" }
        $it.Original.backup = $bk
    }
    if ($first -and $it.Prim -eq 'dir2file' -and $d.backup -and (Test-Path -LiteralPath $d.path -PathType Container)) {
        $bk = (Get-AdBackupPath $it.Key) + '.dir'
        if (Test-Path -LiteralPath $bk) { Remove-Item -LiteralPath $bk -Recurse -Force }
        Copy-Item -LiteralPath $d.path -Destination $bk -Recurse -Force
        $n = @(Get-ChildItem -LiteralPath $bk -Recurse -File -Force).Count
        if ($n -ne $it.Original.fileCount) { throw "backup of $($d.path) holds $n of $($it.Original.fileCount) files; nothing changed" }
        $it.Original.backup = $bk
    }
    # Re-assert over a file the vendor wrote back: the first backup holds only the build found on first touch, so a
    # build that differs from it is kept as backup\<key16>.<sha8>.bin before it is replaced (an early sign of version
    # drift). The same build as the first original needs no copy.
    if (-not $first -and @('file2dir', 'stub') -contains $it.Prim -and (Test-Path -LiteralPath $d.path -PathType Leaf)) {
        $je = if ($script:Ad.Journal.Contains([string]$it.Key)) { $script:Ad.Journal[[string]$it.Key] } else { $null }
        $was = [string](AdGet (AdGet $je 'original') 'sha256'); $now = Get-AdSha256 $d.path
        if ($now -ne $was -or -not $now) {
            $fv = $null; try { $fv = (Get-Item -LiteralPath $d.path -Force).VersionInfo.FileVersion } catch { }
            $s8 = if ($now) { $now.Substring(0, 8).ToLowerInvariant() } else { 'unreadable' }
            $kept = '; no copy kept (backup: false)'
            if (-not $now) { $kept = '; no copy kept (the file cannot be read)' }
            elseif ($d.backup) {
                $bk = "$(Get-AdBackupPath $it.Key).$s8.bin"
                if (-not ((Test-Path -LiteralPath $bk -PathType Leaf) -and (Get-AdSha256 $bk) -eq $now)) {
                    Copy-Item -LiteralPath $d.path -Destination $bk -Force
                    if ((Get-AdSha256 $bk) -ne $now) { throw "copy of the restored build $($d.path) does not match its hash; nothing changed" }
                }
                $kept = "; copy kept as $bk"
            }
            Say 'WARN' "$($d.path): vendor restored a different build (sha256 $s8, file version $(if ($fv) { $fv.Trim() } else { 'none' }))$kept"
        }
    }
    Write-AdJournal $it
    switch ($it.Prim) {
        'service' {
            # Neither failure is thrown: a security-suite veto of sc.exe is often a known failure (see New-AdFailure).
            $r = Invoke-AdNative sc.exe @('config', $d.name, 'start=', 'disabled') -NoThrow
            if ($r.Code) {
                $it | Add-Member -NotePropertyName FailedAt -NotePropertyValue (Get-Date) -Force   # for the event 7006 lookup
                return (New-AdFailure "sc.exe exit $($r.Code): $($r.Out)" $r.Code)
            }
            if ($d.stop -and $it.Original.state -eq 'Running') {
                $ev = $null; Stop-Service -Name $d.name -Force -ErrorAction SilentlyContinue -ErrorVariable ev
                if (@($ev).Count) { Say 'WARN' "service $($d.name) disabled but did not stop: $(@($ev)[0].Exception.Message)" }
            }
        }
        'task' { Disable-ScheduledTask -TaskPath $d.path -TaskName $d.name | Out-Null }
        'file2dir' {
            Assert-AdPathSafe $d.path
            foreach ($h in @($d.stopHosts)) { if ($h) { Stop-AdProcessByPath $h } }
            if ($d.path -like '*.exe') { Stop-AdProcessByPath $d.path }
            $lift = Enter-AdAclLift $d.path $it.ActionId $it.Key
            try { Set-AdPlaceholder $d.path 'Directory' } finally { Exit-AdAclLift $lift }
        }
        'dir2file' {
            $lift = Enter-AdAclLift $d.path $it.ActionId $it.Key
            try { Set-AdPlaceholder $d.path 'File' } finally { Exit-AdAclLift $lift }
        }
        'iniset' {
            Assert-AdPathSafe $d.path -EditInPlace
            [void](Update-AdIni $d.path @(, @($d.section, $d.key, $d.value)) $true ([string]$d.encoding))
        }
        'jsonset' {
            Assert-AdPathSafe $d.path -EditInPlace
            $doc = Read-AdTextFile $d.path; $segs = ConvertFrom-AdJsonPointer $d.pointer
            $loc = [AppDebloat.JsonPtr]::Find($doc.Text, $segs)
            if ($loc.Found) { $text = $doc.Text.Substring(0, $loc.ValStart) + $d.canon + $doc.Text.Substring($loc.ValEnd) }
            elseif ($loc.ParentIsObject) {
                $mem = New-AdJsonMember $segs $loc.Depth $d.canon
                $sep = if ([AppDebloat.JsonPtr]::IsEmptyObject($doc.Text, $loc.ParentOpen)) { '' } else { ',' }
                $text = $doc.Text.Substring(0, $loc.ParentOpen + 1) + $mem.Key + ':' + $mem.Value + $sep + $doc.Text.Substring($loc.ParentOpen + 1)
            } else { throw "$($d.pointer) cannot be set in $($d.path) (no object to add it to)" }
            Write-AdTextFile $d.path $text $doc
        }
        'acl' {
            Assert-AdPathSafe $d.path
            if (-not (Test-Path -LiteralPath $d.path)) { New-Item -ItemType Directory -Path $d.path -Force | Out-Null }
            if (AdGet $d 'protect' $false) { $why = Get-AdProtectRefusal $d.path $d.sid; if ($why) { throw $why } }
            $isDir = Test-Path -LiteralPath $d.path -PathType Container
            if ($d.emptyFirst -and $isDir) { Get-ChildItem -LiteralPath $d.path -Force | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -Confirm:$false } }
            Set-AdDenyAce $d.path $d.sid ([int]$it.Original.addedRights) ([int]$d.inheritance)
        }
        'ifeo' { Set-AdRegValue 'HKLM' 64 "SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$($d.name)" 'Debugger' $script:Ad.IfeoTarget 'String' }
        'regset' { Set-AdRegValue $d.hive $d.view $d.sub $d.name $d.value $d.kind }
        'regdel' {
            $b = Open-AdHive $d.hive $d.view; $w = $null
            try { $w = $b.OpenSubKey($d.parent, $true) } catch { }
            $done = $false
            if ($w) { try { $w.DeleteSubKeyTree($d.name); $done = $true } catch { } finally { $w.Close() } }
            $b.Close()
            if (-not $done) {
                $r = Invoke-AdNative reg.exe @('delete', "$($d.hive)\$($d.parent)\$($d.name)", '/f', "/reg:$($d.view)") -NoThrow
                if ($r.Code) {
                    # A covered key goes the known-failure way (counted apart); any other key stays a counted WARN.
                    if ($it.Known) { return (New-AdFailure "cannot delete $($d.hive)\$($d.parent)\$($d.name): reg.exe exit $($r.Code): $($r.Out)" $r.Code) }
                    Say 'WARN' "Cannot delete $($d.hive)\$($d.parent)\$($d.name) (likely owned by TrustedInstaller); left in place"
                    Write-AdDenialDiagnostics $it
                    return 'warned'
                }
            }
        }
        { @('regval', 'extblock') -contains $_ } {
            # A failure is handed back, not thrown (see New-AdFailure), so a known failure leaves no TerminatingError.
            $err = $null; $b = Open-AdHive $d.hive $d.view; $k = $null
            try {
                if ($it.Prim -eq 'regval') { $k = $b.OpenSubKey($d.sub, $true); if ($k) { $k.DeleteValue($d.name, $false) } }
                else { Set-AdRegValue $d.hive $d.view $d.sub $d.name $d.id 'String' }
            } catch { $err = $_ } finally { if ($k) { $k.Close() }; $b.Close() }
            if ($err) {
                $what = if ($it.Prim -eq 'regval') { "delete $($d.hive)\$($d.sub) value $($d.name)" } else { "write $($d.hive)\$($d.sub) value $($d.name)" }
                return (New-AdFailure "cannot ${what}: $($err.Exception.GetBaseException().Message)" $(if (Test-AdAccessDenied $err) { 5 } else { 0 }))
            }
        }
        'firewall' {
            if (AdGet $d 'replace' $false) { foreach ($r in @(Get-AdFirewallRules $d.name)) { if ("$($r.Group)" -eq $d.group) { Remove-NetFirewallRule -Name $r.Name -ErrorAction Stop } } }
            New-NetFirewallRule -DisplayName $d.name -Group $d.group -Direction $d.direction -Action Block -Program $d.program | Out-Null
        }
        'hosts' { Write-AdFileBytes ([string]$d.path) $it.NewBytes; Clear-AdDnsCache }
        'vedit' {
            $lift = Enter-AdAclLift $d.path $it.ActionId $it.Key
            try { Write-AdFileBytes $d.path $it.NewBytes } finally { Exit-AdAclLift $lift }
        }
        'stub' {
            Assert-AdPathSafe $d.path
            foreach ($h in @($d.stopHosts)) { if ($h) { Stop-AdProcessByPath $h } }
            if ($d.path -like '*.exe' -and (Test-Path -LiteralPath $d.path -PathType Leaf)) { Stop-AdProcessByPath $d.path }
            $lift = Enter-AdAclLift $d.path $it.ActionId $it.Key
            try {
                if (Test-Path -LiteralPath $d.path -PathType Container) {
                    if (@(Get-ChildItem -LiteralPath $d.path -Force).Count) { throw "placeholder folder $($d.path) is no longer empty; not replaced" }
                    Remove-Item -LiteralPath $d.path -Force
                }
                Write-AdFileBytes $d.path (Get-AdStubBytes $d.stub) -ReadOnly
            } finally { Exit-AdAclLift $lift }
        }
        'preboot' { Register-AdPrebootTask $d.task $d.script (New-AdPrebootScript $d.task $d.jobs $false) }
        'hook' { $h = $script:Ad.Hooks[$d.hook]; return (& $h.Apply $script:Ad $d.data $it) }
    }
}

# Undo one journal entry. Results: 'OK ...', 'SKIP ...' (already in its original state), 'GONE ...' (the object no
# longer exists), 'REINSTALL <path>', 'PENDING ...', 'WARN ...', 'CONFLICT ...'. The original is restored only when
# the current state still equals the state the tool wrote ('after'); anything else is a CONFLICT and is left alone.
function Invoke-AdUndo($e) {
    $d = $e.data; $o = $e.original; $af = AdGet $e 'after'
    if ($null -eq $af -and $e.prim -ne 'hook') { return "CONFLICT no after-state recorded (journal from an older engine): $($e.desc); check and restore it by hand" }
    switch ($e.prim) {
        'service' {
            $s = Get-AdService $d.name
            if (-not $s) { return "GONE service $($d.name) no longer exists" }
            $orig = "$(AdGet $o 'startMode')"
            if ("$($s.StartMode)" -ne 'Disabled') {
                if ("$($s.StartMode)" -eq $orig) { return "SKIP service $($d.name) is already $orig" }
                return "CONFLICT service $($d.name) start mode is now $($s.StartMode), not Disabled as the tool left it; left as is"
            }
            $m = @{ Auto = 'auto'; Manual = 'demand' }[$orig]
            if ($m -eq 'auto' -and (AdGet $o 'delayed' $false)) { $m = 'delayed-auto' }
            if (-not $m) { return "WARN service $($d.name): original start mode '$orig' is not restorable" }
            Invoke-AdNative sc.exe @('config', $d.name, 'start=', $m) | Out-Null
        }
        'task' {
            $t = @(Get-AdTasks $d.path $d.name -Exact) | Select-Object -First 1
            if (-not $t) { return "GONE task $($d.path)$($d.name) no longer exists" }
            if ((Get-AdTaskIdentity $t) -ne (AdGet $af 'actions')) { return "CONFLICT task $($d.path)$($d.name) now runs '$(Get-AdTaskIdentity $t)', not the action it had when disabled; left as is" }
            if ("$($t.State)" -ne 'Disabled') { return "SKIP task $($d.path)$($d.name) is enabled already" }
            if ((AdGet $o 'state') -ne 'Disabled') { Enable-ScheduledTask -TaskPath $d.path -TaskName $d.name | Out-Null }
        }
        'file2dir' {
            # The removal and the restore run with the tool's own deny entries above $p lifted (Enter-AdAclLift).
            $p = $d.path
            if (Test-Path -LiteralPath $p -PathType Leaf) { return "SKIP $p is a file again (restored by the vendor)" }
            $isPh = Test-Path -LiteralPath $p -PathType Container
            if ($isPh -and @(Get-ChildItem -LiteralPath $p -Force).Count) { return "CONFLICT placeholder folder $p is no longer empty; left as is" }
            $bk = AdGet $o 'backup'
            $restore = (AdGet $o 'existed') -and $bk -and (Test-Path -LiteralPath $bk -PathType Leaf) -and (Get-AdSha256 $bk) -eq (AdGet $o 'sha256')
            if ($isPh -or $restore) {
                $lift = Enter-AdAclLift $p (AdGet $e 'actionId') (AdGet $e 'key')
                try {
                    if ($isPh) { Remove-Item -LiteralPath $p -Force }
                    if ($restore) { Copy-Item -LiteralPath $bk -Destination $p }
                } finally { Exit-AdAclLift $lift }
            }
            if (-not (AdGet $o 'existed')) { return }
            if ($restore) { return "OK restored $p from backup" }
            return "REINSTALL $p"
        }
        'dir2file' {
            $p = $d.path
            if (Test-Path -LiteralPath $p -PathType Container) { return "SKIP $p is a folder again (restored by the vendor)" }
            $isPh = Test-Path -LiteralPath $p -PathType Leaf
            if ($isPh -and (Get-Item -LiteralPath $p -Force).Length -ne 0) { return "CONFLICT placeholder file $p now has content; left as is" }
            $bk = AdGet $o 'backup'
            $restore = (AdGet $o 'existed') -and $bk -and (Test-Path -LiteralPath $bk -PathType Container) -and @(Get-ChildItem -LiteralPath $bk -Recurse -File -Force).Count -eq (AdGet $o 'fileCount')
            if ($isPh -or $restore) {
                $lift = Enter-AdAclLift $p (AdGet $e 'actionId') (AdGet $e 'key')
                try {
                    if ($isPh) { $f = Get-Item -LiteralPath $p -Force; $f.IsReadOnly = $false; Remove-Item -LiteralPath $p -Force }
                    if ($restore) { Copy-Item -LiteralPath $bk -Destination $p -Recurse }
                } finally { Exit-AdAclLift $lift }
            }
            if (-not (AdGet $o 'existed')) { return }
            if ($restore) { return "OK restored $p from backup" }
            return "REINSTALL $p\"
        }
        'acl' {
            $p = $d.path
            if (-not (Test-Path -LiteralPath $p)) { return "GONE $p no longer exists" }
            $added = Get-AdAclAdded $e; $inh = [int](AdGet $d 'inheritance' 0)
            $have = (Get-AdDenyRights $p $d.sid $inh) -band $added
            if ($have -eq 0) { $r = "SKIP deny entry on $p already removed" }
            elseif ($have -ne $added) { return "CONFLICT deny entry for $($d.sid) on $p was changed since the tool added it; left as is" }
            else { Set-AdDenyAce $p $d.sid $added $inh -Remove; $r = $null }
            if (-not (AdGet $o 'existed') -and (Test-Path -LiteralPath $p -PathType Container) -and -not @(Get-ChildItem -LiteralPath $p -Force).Count) { Remove-Item -LiteralPath $p -Force }
            $out = @(); if ($r) { $out += $r }
            if ($d.emptyFirst -and (AdGet $o 'entries' 0)) { $out += "REINSTALL contents of $p" }
            return $out
        }
        'ifeo' {
            $ifeo = 'SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options'
            $cur = Get-AdRegValue 'HKLM' 64 "$ifeo\$($d.name)" 'Debugger'
            if ($cur.exists -and $cur.value -ne (AdGet $af 'debugger')) { return "CONFLICT IFEO $($d.name) Debugger is now '$($cur.value)'; left as is" }
            $b = Open-AdHive 'HKLM' 64; $k = $b.OpenSubKey("$ifeo\$($d.name)", $true)
            if ($k) {
                if ($cur.exists) { $k.DeleteValue('Debugger') }
                $empty = ($k.ValueCount -eq 0 -and $k.SubKeyCount -eq 0); $k.Close()
                if ($empty -and -not (AdGet $o 'keyExisted')) { $pk = $b.OpenSubKey($ifeo, $true); $pk.DeleteSubKey($d.name); $pk.Close() }
            }
            $b.Close()
            if (-not $cur.exists) { return "SKIP IFEO $($d.name) Debugger already removed" }
        }
        'regset' {
            $cur = Get-AdRegValue $d.hive $d.view $d.sub $d.name
            $ov = AdGet $o 'value'; if ((AdGet $o 'kind') -eq 'Binary' -or (AdGet $o 'kind') -eq 'None') { $ov = ConvertTo-AdHex $ov }
            $isOrig = if (AdGet $o 'exists') { $cur.exists -and $cur.kind -eq (AdGet $o 'kind') -and (Test-AdSame $cur.value $ov) } else { -not $cur.exists }
            if ($isOrig) { return "SKIP $($d.hive)\$($d.sub) $($d.name) already has its original value" }
            if (-not ($cur.exists -and $cur.kind -eq (AdGet $af 'kind') -and (Test-AdSame $cur.value (AdGet $af 'value')))) {
                $now = if ($cur.exists) { Format-AdRegData $cur.kind $cur.value } else { 'absent' }
                return "CONFLICT $($d.hive)\$($d.sub) $($d.name) is now $now, not '$(@(AdGet $af 'value') -join ',')' as the tool wrote it; left as is"
            }
            if (AdGet $o 'exists') { Set-AdRegValue $d.hive $d.view $d.sub $d.name (AdGet $o 'value') (AdGet $o 'kind') }
            else {
                $b = Open-AdHive $d.hive $d.view; $k = $b.OpenSubKey($d.sub, $true)
                if ($k) { $k.DeleteValue($d.name); $empty = ($k.ValueCount -eq 0 -and $k.SubKeyCount -eq 0); $k.Close()
                          if ($empty -and -not (AdGet $o 'keyExisted')) { $b.DeleteSubKey($d.sub, $false) } }
                $b.Close()
            }
        }
        'regdel' {
            $key = "$($d.hive)\$($d.parent)\$($d.name)"
            if (Test-AdRegKey $d.hive $d.view "$($d.parent)\$($d.name)") { return "CONFLICT $key exists again; the saved export is not imported over it" }
            $f = AdGet $o 'export'
            if (-not $f -or -not (Test-Path -LiteralPath $f)) { return "WARN no export for $key" }
            Invoke-AdNative reg.exe @('import', $f, "/reg:$($d.view)") | Out-Null
        }
        'regval' {
            # The tool deleted the value: it comes back only while it is still absent and its key still exists.
            $key = "$($d.hive)\$($d.sub)"
            if (-not (Test-AdRegKey $d.hive $d.view $d.sub)) { return "GONE $key no longer exists; value $($d.name) not re-created" }
            $cur = Get-AdRegValue $d.hive $d.view $d.sub $d.name
            if ($cur.exists) {
                if ($cur.kind -eq (AdGet $o 'kind') -and (Test-AdSame $cur.value (AdGet $o 'value'))) { return "SKIP $key $($d.name) already has its original value" }
                return "CONFLICT $key $($d.name) now holds $(Format-AdRegData $cur.kind $cur.value), not absent as the tool left it, nor its original $(Format-AdRegData (AdGet $o 'kind') (AdGet $o 'value')); left as is"
            }
            Set-AdRegValue $d.hive $d.view $d.sub $d.name (AdGet $o 'value') (AdGet $o 'kind')
        }
        'extblock' {
            # Only the value the tool wrote goes, while it still holds the id; then the keys the tool created, while empty.
            $key = "$($d.hive)\$($d.sub)"; $n = [string](AdGet $af 'name'); $x = [string](AdGet $af 'value')
            $cur = Get-AdRegValue $d.hive $d.view $d.sub $n; $r = $null
            if (-not $cur.exists) { $r = "SKIP $key value $n ($x) already removed" }
            elseif (@('String', 'ExpandString') -notcontains $cur.kind -or "$($cur.value)".Trim() -ine $x) { return "CONFLICT $key value $n now holds $(Format-AdRegData $cur.kind $cur.value), not '$x' as the tool wrote it; left as is" }
            else { $b = Open-AdHive $d.hive $d.view; $k = $b.OpenSubKey($d.sub, $true); try { $k.DeleteValue($n) } finally { $k.Close(); $b.Close() } }
            $top = AdGet $o 'created'
            if ($top) { Remove-AdEmptyRegKeys $d.hive $d.view $d.sub ([string]$top) }
            return $r
        }
        'firewall' {
            $rules = @(Get-AdFirewallRules $d.name)
            if (-not $rules) { return "SKIP firewall rule $($d.name) already removed" }
            $res = @(); $adir = AdGet $af 'direction'   # older journals do not record it
            foreach ($r in $rules) {
                $prog = (Get-NetFirewallApplicationFilter -AssociatedNetFirewallRule $r -ErrorAction Stop).Program
                if ("$($r.Group)" -eq (AdGet $af 'group') -and $prog -ieq (AdGet $af 'program') -and (-not $adir -or "$($r.Direction)" -eq $adir)) { Remove-NetFirewallRule -Name $r.Name -ErrorAction Stop }
                else { $res += "CONFLICT firewall rule '$($d.name)' ($($r.Name)) now has group '$($r.Group)', program '$prog' and direction $($r.Direction); left as is" }
            }
            return $res
        }
        'hosts' {
            $hosts = [string](AdGet $d 'path'); if (-not $hosts) { $hosts = Get-AdHostsPath }
            if (-not (Test-Path -LiteralPath $hosts)) { return 'GONE hosts file is missing' }
            $enc = [Text.Encoding]::GetEncoding(28591)   # byte-preserving
            $text = $enc.GetString([IO.File]::ReadAllBytes($hosts))
            # Every line an engine before 1.7 wrote for this app ends in '# AppDebloat:<app>'; a run of 1.6 journaled
            # only its own lines, so they are found in the file, not in the journal.
            $legacy = [regex]::new('(?m)^[^\r\n]*# AppDebloat:' + [regex]::Escape($script:Ad.AppId) + '[ \t]*(\r?\n|\z)')
            if ((AdGet $af 'format') -eq 'block') {
                # Only the block the tool wrote goes, and the newline it added before it; every other byte stays.
                $bl = @(AdGet $af 'lines' @()); $bn = if ((AdGet $af 'newline') -eq 'lf') { "`n" } else { "`r`n" }
                $block = ($bl -join $bn) + $bn
                $new = $text; $what = @()
                foreach ($ol in @(AdGet $d 'oldLines' @())) { $new = [regex]::new('(?m)^' + [regex]::Escape([string]$ol) + '(\r?\n|\z)').Replace($new, '', 1) }
                $new = $legacy.Replace($new, '')
                if ($new.Length -ne $text.Length) { $what += "the line(s) an older engine wrote" }
                $i = $new.IndexOf($block, [StringComparison]::Ordinal); $len = $block.Length
                if ($i -lt 0 -and $bl.Count -ge 2) {
                    # The journal names a block that was never written (the write failed after the journal line) or an
                    # earlier version of it: the tool's block between the same markers goes while it holds only the
                    # tool's own kind of line.
                    $m = Find-AdHostsBlock $new @([string]$bl[0], [string]$bl[-1])
                    if ($m) {
                        $body = @([regex]::Split($m.Value.TrimEnd("`r", "`n"), '\r?\n') | Select-Object -Skip 1 | Select-Object -SkipLast 1)
                        if (@($body | Where-Object { $_ -notmatch '^(0\.0\.0\.0|::) [a-z0-9.\-]+$' }).Count) { return "CONFLICT the tool's block in $hosts was changed since it was written; left as is" }
                        $i = $m.Index; $len = $m.Length
                    }
                }
                if ($i -ge 0) {
                    $s = $i; $e2 = $i + $len
                    if ((AdGet $af 'addedNewline' $false) -and $e2 -eq $new.Length -and $s -ge $bn.Length -and $new.Substring($s - $bn.Length, $bn.Length) -eq $bn) { $s -= $bn.Length }
                    $new = $new.Substring(0, $s) + $new.Substring($e2); $what = @("the tool's block") + $what
                }
                if (-not $what.Count) { return 'SKIP hosts lines already removed' }
                Write-AdFileBytes $hosts ($enc.GetBytes($new))
                Clear-AdDnsCache
                return "OK removed $($what -join ' and ') from $hosts"
            }
            $n0 = $legacy.Matches($text).Count
            if (-not $n0) { return 'SKIP hosts lines already removed' }
            Write-AdFileBytes $hosts ($enc.GetBytes($legacy.Replace($text, '')))
            Clear-AdDnsCache
            return "OK removed $n0 line(s) an older engine wrote from $hosts"
        }
        'preboot' {
            $t = @(Get-AdTasks '\' $d.task -Exact) | Select-Object -First 1
            if ($t) {
                if ((Get-AdTaskIdentity $t) -ne (AdGet $af 'identity')) { return "CONFLICT task $($d.task) now runs '$(Get-AdTaskIdentity $t)'; left as is" }
                Unregister-ScheduledTask -TaskName $d.task -Confirm:$false; return 'OK pending pre-logon edit cancelled'
            }
            # The edit ran. Restore only files whose values are still exactly what the tool wrote.
            $jobs = @(); $res = @()
            foreach ($oj in @(AdGet $o 'jobs' @())) {
                $wj = @(@($d.jobs) | Where-Object { $_.file -eq $oj.file }) | Select-Object -First 1
                if (-not (Test-Path -LiteralPath $oj.file -PathType Leaf)) { $res += "SKIP $($oj.file) no longer exists"; continue }
                if (-not $wj) { $res += "CONFLICT no written values recorded for $($oj.file)"; continue }
                $chk = Update-AdIni $oj.file @($wj.triples) $false
                if ($chk.Diff.Count) { $res += "CONFLICT $($oj.file) changed since the edit ($($chk.Diff -join ', ')); left as is"; continue }
                $jobs += $oj
            }
            if ($jobs) {
                $task = "$($script:Ad.Prefix)Debloat-Restore-$($e.actionId)"
                $scr = Join-Path $script:Ad.StateDir "restore-$($e.actionId).ps1"
                Register-AdPrebootTask $task $scr (New-AdPrebootScript $task $jobs $true)
                $script:Ad.KeepState = $true
                $res += "PENDING original settings are restored before the next logon ($task)"
            }
            return $res
        }
        'iniset' {
            $p = $d.path
            if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return "GONE $p no longer exists" }
            $run = @(Get-AdRunningByPath @($d.owners))
            if ($run.Count) { return "WARN $p not restored while $($run -join ', ') runs (onlyWhenNotRunning); close it and run -Uninstall again" }
            $enc = [string]$d.encoding; $ov = AdGet $o 'value'; $av = AdGet $af 'value'
            $vsOrig = Update-AdIni $p @(, @($d.section, $d.key, $ov)) $false $enc
            if (-not $vsOrig.Diff.Count) { return "SKIP [$($d.section)] $($d.key) in $p already has its original value" }
            $vsAfter = Update-AdIni $p @(, @($d.section, $d.key, $av)) $false $enc
            if ($vsAfter.Diff.Count) {
                $now = $vsAfter.Original[0][2]; $nowT = if ($null -eq $now) { 'absent' } else { "'$now'" }
                return "CONFLICT [$($d.section)] $($d.key) in $p is now $nowT, not $(if ($null -eq $av) { 'absent' } else { "'$av'" }) as the tool wrote it; left as is"
            }
            $drop = if ((AdGet $o 'sectionExisted' $true) -or $null -ne $ov) { @() } else { @([string]$d.section) }
            [void](Update-AdIni $p @(, @($d.section, $d.key, $ov)) $true $enc $drop)
        }
        'jsonset' {
            $p = $d.path
            if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return "GONE $p no longer exists" }
            $run = @(Get-AdRunningByPath @($d.owners))
            if ($run.Count) { return "WARN $p not restored while $($run -join ', ') runs (onlyWhenNotRunning); close it and run -Uninstall again" }
            $doc = Read-AdTextFile $p
            if (AdGet $o 'exists') {
                $loc = [AppDebloat.JsonPtr]::Find($doc.Text, (ConvertFrom-AdJsonPointer $d.pointer))
                if (-not $loc.Found) { return "CONFLICT $($d.pointer) in $p is gone, not '$(AdGet $af 'canon')' as the tool wrote it; left as is" }
                $cur = [AppDebloat.JsonPtr]::Canon($doc.Text.Substring($loc.ValStart, $loc.ValEnd - $loc.ValStart))
                if ($cur -eq [AppDebloat.JsonPtr]::Canon((AdGet $o 'raw'))) { return "SKIP $($d.pointer) in $p already has its original value" }
                if ($cur -ne (AdGet $af 'canon')) { return "CONFLICT $($d.pointer) in $p is now $cur, not $(AdGet $af 'canon') as the tool wrote it; left as is" }
                $text = $doc.Text.Substring(0, $loc.ValStart) + (AdGet $o 'raw') + $doc.Text.Substring($loc.ValEnd)
            } else {
                # The tool added the member at 'created' (with any missing parents); remove it only while it is unchanged.
                $loc = [AppDebloat.JsonPtr]::Find($doc.Text, (ConvertFrom-AdJsonPointer (AdGet $o 'created')))
                if (-not $loc.Found) { return "SKIP $(AdGet $o 'created') in $p is already absent" }
                $cur = [AppDebloat.JsonPtr]::Canon($doc.Text.Substring($loc.ValStart, $loc.ValEnd - $loc.ValStart))
                if ($cur -ne (AdGet $af 'createdCanon')) { return "CONFLICT $(AdGet $o 'created') in $p is now $cur, not $(AdGet $af 'createdCanon') as the tool added it; left as is" }
                $cut = [AppDebloat.JsonPtr]::MemberCut($doc.Text, $loc.MemberStart, $loc.ValEnd)
                $text = $doc.Text.Substring(0, $cut[0]) + $doc.Text.Substring($cut[1])
            }
            Write-AdTextFile $p $text $doc
        }
        'vedit' {
            # The state before the edit comes back byte for byte, only while the file is exactly what the tool wrote.
            # With several edits on one file the newest is undone first; an older one under it answers RETRY.
            $p = $d.path
            if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return "GONE $p no longer exists" }
            $run = @(Get-AdRunningByPath @(AdGet $d 'owners' @()))
            if ($run.Count) { return "WARN $p not restored while $($run -join ', ') runs (onlyWhenNotRunning); close it and run -Uninstall again" }
            $sha = Get-AdSha256 $p; $base = AdGet $d 'base'; $bsha = [string](AdGet $base 'sha256'); $expect = @(AdGet $d 'expect' @())
            if ($sha -eq [string](AdGet $af 'sha256')) {
                $bk = [string](AdGet $base 'backup')
                if (-not $bk -or -not (Test-Path -LiteralPath $bk -PathType Leaf) -or (Get-AdSha256 $bk) -ne $bsha) { return "WARN $p`: the backup of its state before the edit (sha256 $(Get-AdShort $bsha)) is missing or damaged; not restored" }
                $lift = Enter-AdAclLift $p (AdGet $e 'actionId') (AdGet $e 'key')
                try { Write-AdFileBytes $p ([IO.File]::ReadAllBytes($bk)) } finally { Exit-AdAclLift $lift }
                return "OK restored $p to sha256 $(Get-AdShort $bsha)$(if ($expect -contains $bsha) { ', the analysed original' } else { ', the state under the next edit' })"
            }
            $st = Get-AdVeditState $p $sha ([string](AdGet $e 'actionId')) $expect
            if ($st.Chain -contains [string](AdGet $e 'actionId')) { return "RETRY $p carries the tool's edit $(@($st.Chain)[0]) on top of this one; it is undone first" }
            if ($sha -eq $bsha -or $expect -contains $sha -or $sha -eq [string](AdGet $o 'sha256')) { return "SKIP $p does not carry this edit (sha256 $(Get-AdShort $sha), an original)" }
            return "CONFLICT $p is now sha256 $(Get-AdShort $sha), not $(Get-AdShort (AdGet $af 'sha256')) as the tool wrote it; left as is"
        }
        'stub' {
            $p = $d.path; $ssha = [string](AdGet $af 'sha256'); $osha = [string](AdGet $o 'sha256'); $bk = AdGet $o 'backup'
            if (Test-Path -LiteralPath $p -PathType Container) { return "CONFLICT $p is a folder now, not the stub the tool wrote; left as is" }
            $restore = (AdGet $o 'existed') -and $bk -and (Test-Path -LiteralPath $bk -PathType Leaf) -and (Get-AdSha256 $bk) -eq $osha
            if (Test-Path -LiteralPath $p -PathType Leaf) {
                $cur = Get-AdSha256 $p
                if ($cur -ne $ssha -and -not ((AdGet $af 'stub') -eq 'noop-exe' -and (Test-AdNoopStub $p))) {
                    if ($cur -eq $osha -or @(AdGet $d 'expect' @()) -contains $cur) { return "SKIP $p holds an original again (restored by the vendor)" }
                    return "CONFLICT $p is now sha256 $(Get-AdShort $cur), not the $(AdGet $af 'stub') stub the tool wrote; left as is"
                }
            }
            $lift = Enter-AdAclLift $p (AdGet $e 'actionId') (AdGet $e 'key')
            try {
                if (Test-Path -LiteralPath $p -PathType Leaf) { (Get-Item -LiteralPath $p -Force).IsReadOnly = $false; if (-not $restore) { Remove-Item -LiteralPath $p -Force } }
                if ($restore) { Write-AdFileBytes $p ([IO.File]::ReadAllBytes($bk)) }
            } finally { Exit-AdAclLift $lift }
            if (-not (AdGet $o 'existed')) { return }
            if ($restore) { return "OK restored $p from backup" }
            return "REINSTALL $p"
        }
        'watchtask' {
            $t = @(Get-AdTasks '\' $d.name -Exact) | Select-Object -First 1
            if (-not $t) { return "GONE task $($d.name) no longer exists" }
            if ((Get-AdTaskIdentity $t) -ne (AdGet $af 'identity')) { return "CONFLICT task $($d.name) now runs '$(Get-AdTaskIdentity $t)', not what -Install registered; left as is" }
            Unregister-ScheduledTask -TaskName $d.name -Confirm:$false
        }
        'hook' {
            $h = $script:Ad.Hooks[$d.hook]
            # AdGet, not $h.Undo: the built script runs under Set-StrictMode 2, where a missing key throws.
            if (-not (AdGet $h 'Undo')) { return "WARN hook $($d.hook) has no Undo: $($e.desc)" }
            return (& $h.Undo $script:Ad $d.data $o $e)
        }
        default { return "WARN unknown journal entry type '$($e.prim)': $($e.desc)" }
    }
}

# ------------------------------------------------------------------ access-denied diagnostics
# True when an error record is an access denial (any language: HRESULT, Win32 code 5, exception type, category).
function Test-AdAccessDenied($er) {
    if ("$($er.CategoryInfo.Category)" -eq 'PermissionDenied') { return $true }
    $ex = $er.Exception
    while ($ex) {
        if ($ex -is [UnauthorizedAccessException] -or $ex -is [Security.SecurityException]) { return $true }
        if ($ex.HResult -eq -2147024891) { return $true }      # 0x80070005 E_ACCESSDENIED
        $nc = $ex.PSObject.Properties['NativeErrorCode']; if ($nc -and "$($nc.Value)" -eq 'AccessDenied') { return $true }
        if ($ex.Message -match '(?i)exit 5:|FAILED 5:|0x80070005|access (is )?denied|\u62D2\u7EDD\u8BBF\u95EE') { return $true }
        $ex = $ex.InnerException
    }
    $false
}
# System log event 7006 of the Service Control Manager within 5 s of $at, oldest first. 'ScRegSetValueExW call failed
# for Start' there means the denial hit the service's Start registry value, not the service's own permissions. The
# event names no service, so the match is by time only. Readable without elevation; never throws.
function Get-AdScmDenialEvents([datetime]$at) {
    $ev = $null; $found = @()
    try {
        $found = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Service Control Manager'; Id = 7006
                                                    StartTime = $at.AddSeconds(-5); EndTime = $at.AddSeconds(5) } -ErrorAction SilentlyContinue -ErrorVariable ev)
    } catch { return "unavailable: $($_.Exception.Message)" }
    foreach ($x in @($ev)) { if ("$($x.FullyQualifiedErrorId)" -notlike 'NoMatchingEventsFound*') { return "unavailable: $($x.Exception.Message)" } }
    if (-not $found.Count) { return "none between $($at.AddSeconds(-5).ToString('HH:mm:ss')) and $($at.AddSeconds(5).ToString('HH:mm:ss'))" }
    foreach ($x in @($found | Sort-Object TimeCreated)) { "$($x.TimeCreated.ToString('HH:mm:ss.fff')) $(("$($x.Message)" -replace '\s+', ' ').Trim())" }
}
function Write-AdDiagLines([string]$label, [scriptblock]$get) {
    try { $out = @(& $get | ForEach-Object { "$_".TrimEnd() } | Where-Object { $_ }) } catch { $out = @("unavailable: $($_.Exception.Message)") }
    if (-not $out.Count) { $out = @('(nothing reported)') }
    Write-Host "  $label" -ForegroundColor Magenta
    foreach ($l in $out) { Write-Host "      $l" }
}
# Read-only facts about a denied change: who protects the object and what on the machine can veto it. The denial
# itself is never worked around (no ownership change, no ACL rewrite, no retry as another account).
function Write-AdDenialDiagnostics($it) {
    $d = $it.Data
    Write-Host "  ---- access denied on $($it.Prim) change: diagnostics (read-only) ----" -ForegroundColor Magenta
    switch ($it.Prim) {
        'service' {
            Write-AdDiagLines "service $($d.name) security descriptor (sc sdshow):" { Get-AdNativeLines sc.exe @('sdshow', $d.name) }
            Write-AdDiagLines "service $($d.name) protection level (sc qprotection):" { Get-AdNativeLines sc.exe @('qprotection', $d.name) }
            $at = AdGet $it 'FailedAt' (Get-Date)
            Write-AdDiagLines 'System log event 7006 (Service Control Manager) within 5 s of the failure (it names no service: matched by time only):' { Get-AdScmDenialEvents $at }
        }
        { @('regset', 'regdel', 'ifeo', 'regval', 'extblock') -contains $_ } {
            $sub = switch ($it.Prim) { 'regdel' { "$($d.parent)\$($d.name)" } 'ifeo' { "SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$($d.name)" } default { $d.sub } }
            $hv = if ($it.Prim -eq 'ifeo') { 'HKLM' } else { $d.hive }; $vw = if ($it.Prim -eq 'ifeo') { 64 } else { $d.view }
            Write-AdDiagLines "registry key $hv\$sub owner and access:" {
                $b = Open-AdHive $hv $vw
                try {
                    $k = $b.OpenSubKey($sub, [Microsoft.Win32.RegistryKeyPermissionCheck]::Default, [Security.AccessControl.RegistryRights]::ReadPermissions)
                    if (-not $k) { 'key not present (the parent key decides)' }
                    else { try { $sd = $k.GetAccessControl(); "owner: $($sd.Owner)"; "sddl: $($sd.Sddl)" } finally { $k.Close() } }
                } finally { $b.Close() }
            }
        }
        { @('file2dir', 'dir2file', 'acl', 'iniset', 'jsonset') -contains $_ } {
            Write-AdDiagLines "file system object $($d.path):" {
                if (-not (Test-Path -LiteralPath $d.path)) { 'not present' }
                else { $acl = Get-Acl -LiteralPath $d.path; "owner: $($acl.Owner)"; "attributes: $((Get-Item -LiteralPath $d.path -Force).Attributes)"; "sddl: $($acl.Sddl)" }
            }
        }
        'task' { Write-AdDiagLines "scheduled task $($d.path)$($d.name):" { $t = @(Get-AdTasks $d.path $d.name -Exact) | Select-Object -First 1; if ($t) { "state: $($t.State)"; "author: $($t.Author)"; "principal: $($t.Principal.UserId) ($($t.Principal.RunLevel))" } else { 'not present' } } }
    }
    # Machine-wide facts, once per run.
    if (-not $script:Ad.Shown.ContainsKey('denial-machine')) {
        $script:Ad.Shown['denial-machine'] = 1
        if (Test-AdIsAdmin) { Write-AdDiagLines 'loaded file system minifilters (fltmc filters):' { Get-AdNativeLines fltmc.exe @('filters') } }
        else { Write-Host '  loaded file system minifilters: not listed (fltmc needs elevation)' -ForegroundColor Magenta }
        Write-AdDiagLines 'installed antivirus (SecurityCenter2):' {
            $ev = $null
            $av = @(Get-CimInstance -Namespace 'root/SecurityCenter2' -ClassName AntiVirusProduct -ErrorAction SilentlyContinue -ErrorVariable ev)
            if (@($ev).Count) { "unavailable: $(@($ev)[0].Exception.Message)" }
            foreach ($x in $av) { "$($x.displayName) (productState 0x$('{0:X6}' -f [int]$x.productState), $($x.pathToSignedProductExe))" }
        }
    } else { Write-Host '  (minifilters and antivirus: listed above)' -ForegroundColor Magenta }
    Write-Host '  A security suite can veto a change per item even when the permissions allow it. Do not work around it:' -ForegroundColor Magenta
    Write-Host '  record it in the manifest as knownFailure {reason, ref} (add targets to cover only this item) and use another' -ForegroundColor Magenta
    Write-Host '  lever (reference/levers.md).' -ForegroundColor Magenta
}

# ------------------------------------------------------------------ install / uninstall
function Register-AdWatchTask([string]$installed) {
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $act = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$installed`" -Auto"
    $logon = New-ScheduledTaskTrigger -AtLogOn -User $user
    $every = New-ScheduledTaskTrigger -Daily -At '00:00'
    $every.Repetition = (New-ScheduledTaskTrigger -Once -At '00:00' -RepetitionInterval (New-TimeSpan -Hours 6) -RepetitionDuration (New-TimeSpan -Days 1)).Repetition
    $pri = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
    $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 15)
    Register-ScheduledTask -TaskName $script:Ad.WatchTask -Action $act -Trigger @($logon, $every) -Principal $pri -Settings $set -Force `
        -Description "AppDebloat $($script:Ad.AppId): re-confirms blocking actions at logon and every 6 hours" | Out-Null
}
# Files this tool writes into its state folder (elevated-tasks.json comes from scripts/elevated_readonly.ps1 -Key);
# anything else found there is left in place.
function Remove-AdStateFiles([switch]$KeepRestore) {
    $dir = $script:Ad.StateDir
    if (-not (Test-Path -LiteralPath $dir)) { return }
    $own = @('journal.jsonl', 'options.json', 'state.json', 'auto.log', 'history.log', 'regkeys', 'backup', 'elevated-tasks.json', 'learned-pins.json', 'notified.txt', "$($script:Ad.Prefix)Debloat.ps1")
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -Force)) {
        $mine = ($own -contains $f.Name) -or ($f.Name -like 'preboot-*.ps1') -or ($f.Name -like '*.adtmp') -or
                (-not $KeepRestore -and ($f.Name -like 'restore-*.ps1' -or $f.Name -eq 'preboot.log'))
        if ($mine) { Remove-Item -LiteralPath $f.FullName -Recurse -Force }
    }
    if ($KeepRestore) { Say 'OK' 'State folder is removed by the restore task after the next boot'; return }
    if (@(Get-ChildItem -LiteralPath $dir -Force).Count) { Say 'INFO' "Left $dir in place: it holds files this tool did not write" }
    else { Remove-Item -LiteralPath $dir -Force; Say 'OK' "Removed $dir" }
}
# Returns the number of entries that were not cleanly undone (WARN, CONFLICT or failure).
function Invoke-AdUninstall {
    $journal = @(Read-AdJournal)
    # Placeholder undo lifts the tool's own deny entries above it (Enter-AdAclLift); one already undone here holds
    # none of its rights any more, so it is not lifted or put back.
    $script:Ad.Journal = [ordered]@{}; foreach ($e in $journal) { $script:Ad.Journal[[string]$e.key] = $e }
    $reinstall = @(); $issues = New-Object System.Collections.Generic.List[string]
    # An undo that answers RETRY (an older vendor edit under a newer one on the same file) waits for a later pass;
    # passes repeat while one of them undoes something, and what still waits is a CONFLICT.
    $todo = @(); for ($i = $journal.Count - 1; $i -ge 0; $i--) { $todo += , $journal[$i] }
    $last = $false
    while ($todo.Count) {
        $wait = @()
        foreach ($e in $todo) {
            $close = [ordered]@{ kind = 'undone'; ts = (Get-Date -Format s); key = $e.key }
            if (-not (AdGet $e 'reversible' $true)) { Say 'INFO' "not reversible, left as is: $($e.desc)"; Add-AdJournalLine $close; continue }
            $bad = $null; $res = @()
            try { $res = @(Invoke-AdUndo $e) } catch {
                $bad = "FAIL $($_.Exception.Message)"; Say 'FAIL' "undo $($e.desc) :: $($_.Exception.Message)"
                if (Test-AdAccessDenied $_) { Write-AdDenialDiagnostics ([pscustomobject]@{ Prim = $e.prim; Data = $e.data; ActionId = $e.actionId }) }
            }
            if (-not $last -and @($res | Where-Object { "$_" -like 'RETRY *' }).Count) { $wait += , $e; continue }
            foreach ($x in $res) {
                $s = "$x"; if (-not $s) { continue }
                if ($s -like 'REINSTALL *') { $reinstall += $s.Substring(10) }
                elseif ($s -like 'WARN *') { Say 'WARN' $s.Substring(5); $bad = $s }
                elseif ($s -like 'CONFLICT *') { Say 'CONFLICT' $s.Substring(9); $bad = $s }
                elseif ($s -like 'RETRY *') { $s = "CONFLICT $($s.Substring(6)), and that edit could not be undone"; Say 'CONFLICT' $s.Substring(9); $bad = $s }
                elseif ($s -like 'PENDING *') { Say 'OK' $s.Substring(8) }
                elseif ($s -like 'OK *') { Say 'OK' $s.Substring(3) }
                else { Say 'INFO' $s }
            }
            if ($bad) { $issues.Add("$($e.desc): $bad") }
            else { Add-AdJournalLine $close; Say 'OK' "undone: $($e.desc)" }
        }
        # No progress in a pass: the next pass reports what still waits instead of waiting again.
        $last = ($wait.Count -eq $todo.Count); $todo = $wait
    }
    if ($issues.Count) {
        Write-Host ''
        Write-Host "Uninstall is NOT complete: $($issues.Count) item(s) were left as they are. The journal and $($script:Ad.StateDir) are kept." -ForegroundColor Red
        foreach ($x in $issues) { Write-Host "  - $x" }
        Write-Host 'Resolve each item by hand (restore the recorded value, or put back the state the tool wrote), then run -Uninstall again.'
        Write-Host 'Items already undone are recorded as such and are not replayed.'
    } else { Remove-AdStateFiles -KeepRestore:$script:Ad.KeepState }
    if ($reinstall) {
        Write-Host ''
        Write-Host "These vendor files were removed without a usable backup and come back only by reinstalling $($script:Ad.Name) over the top:"
        $reinstall | Select-Object -Unique | ForEach-Object { Write-Host "  $_" }
    }
    $issues.Count
}
function Write-AdHistory([string]$text) {
    if (-not (Test-Path -LiteralPath $script:Ad.StateDir)) { return }
    [IO.File]::AppendAllText((Join-Path $script:Ad.StateDir 'history.log'), ("{0} engine {1} {2} {3}`r`n" -f (Get-Date -Format s), $script:AdEngineVersion, $script:Ad.AppId, $text), (New-Object Text.UTF8Encoding $false))
}

# What one option gates: @{ Enables = 'id (evidence[: note][; verified by ids])', ...; Keeps = ... }. Keeps are the
# default blocks a Keep* ('unless') switch skips, which keeps the feature they remove.
function Get-AdOptionGates($m, [string]$name) {
    $en = @(); $sk = @()
    foreach ($a in @(AdGet $m 'actions' @())) {
        $ev = AdGet $a 'evidence'; $note = AdGet $a 'evidenceNote' ''; $vb = @(AdGet $a 'verifiedBy' @())
        $txt = "$(AdGet $a 'id') ($ev$(if ($note -and $script:AdEvidenceActive -notcontains $ev) { ": $note" })$(if ($vb.Count) { "; verified by $($vb -join ', ')" }))"
        if ((AdGet $a 'when') -eq $name) { $en += $txt }
        if ((AdGet $a 'unless') -eq $name) { $sk += $txt }
    }
    @{ Enables = $en; Keeps = $sk }
}
# Every option that was not passed, with the action ids it would switch on or off and their evidence, so an
# option-gated action is never invisible in a plan.
# Options that gate no action (an option left behind when its actions were removed) are listed apart as unused.
function Write-AdOptionsNotSelected($m, [hashtable]$Options) {
    $off = @(); $unused = @()
    foreach ($o in @(AdGet $m 'options' @())) {
        $g = Get-AdOptionGates $m (AdGet $o 'name')
        if (-not ($g.Enables.Count + $g.Keeps.Count)) { $unused += $o } elseif (-not $Options[(AdGet $o 'name')]) { $off += $o }
    }
    if ($off.Count) {
        Write-Host ''
        Write-Host ("Options Not Selected: {0} (pass the switch to select it)" -f $off.Count)
        foreach ($o in $off) {
            $g = Get-AdOptionGates $m (AdGet $o 'name')
            $parts = @()
            if ($g.Enables.Count) { $parts += "enables $($g.Enables -join ', ')" }
            if ($g.Keeps.Count) { $parts += "keeps what these default blocks remove: $($g.Keeps -join ', ')" }
            Write-Host ("  -{0}: {1}" -f (AdGet $o 'name'), ($parts -join '; ')) -ForegroundColor DarkCyan
            $h = AdGet $o 'help' ''; if ($h) { Write-Host "      $h" -ForegroundColor DarkGray }
        }
    }
    if ($unused.Count) {
        Write-Host ''
        Write-Host ("Unused Options: {0} (no action in this manifest uses them; passing them changes nothing)" -f $unused.Count)
        foreach ($o in $unused) { Write-Host ("  unused option -{0}{1}" -f (AdGet $o 'name'), $(if ($Options[(AdGet $o 'name')]) { ' (passed)' } else { '' })) -ForegroundColor DarkGray }
    }
}

# ------------------------------------------------------------------ entry point
# The run context every engine function reads as $script:Ad.
function New-AdContext($m, [hashtable]$Hooks = @{}, [string]$Mode = 'Plan', [hashtable]$Options = @{}) {
    @{ Changes = 0; Failures = 0; Warnings = 0; Conflicts = 0; WarnLines = (New-Object System.Collections.Generic.List[string])
       FailLines = (New-Object System.Collections.Generic.List[string]); Hooks = $Hooks
       Manifest = $m; Vars = @{}; Root = $null; Ver = $null; Uninstall = $null; KeepState = $false; Options = $Options
       Bases = (New-Object System.Collections.Generic.List[string]); RealBases = @{}; CoreFiles = @(); PreserveFiles = @(); CoreProcs = @(); CoreSvcs = @(); Restartable = @()
       JournalKeys = @{}; Journal = [ordered]@{}; Version = $null; AppId = $m.id; Name = $m.name; Prefix = $m.taskPrefix; Mode = $Mode; ModMap = $null
       StateDir = (Join-Path $env:ProgramData "AppDebloat\$($m.id)"); JournalPath = (Join-Path $env:ProgramData "AppDebloat\$($m.id)\journal.jsonl")
       Shown = @{}; IgnoreUninspectable = @(); KnownFailures = @{}; KnownTargets = @{}; KnownFailed = 0; KnownBy = [ordered]@{}
       TaskCacheOn = $false; TaskCache = $null; SavedTasks = $null; IsAdmin = (Test-AdIsAdmin)
       NewVersion = $false; Pending = (New-Object System.Collections.Generic.List[string]); LearnedPins = @{}
       WatchTask = "$($m.taskPrefix)Debloat-Watch"; IfeoTarget = (Join-Path $env:SystemRoot "System32\AppDebloat-blocked\$($m.id).exe")   # never exists
       OutOfProcessOnly = ((AdGet $m 'riskTier' 'normal') -eq 'out-of-process-only') }
}
# Install root, version folder, path variables, allowed roots, core lists. Returns @(root, found-by, identity); throws.
function Resolve-AdContext($m, [string]$InstallRoot) {
    $Ad = $script:Ad
    Initialize-AdForbidden
    $rr = Resolve-AdInstallRoot $m $InstallRoot; $Ad.Root = $rr[0]
    $Ad.RealRoot = Add-AdBase $Ad.Root 'install root'
    $Ad.Ver = Resolve-AdVersionDir $m $Ad.Root
    $pv = AdGet $m 'pathVars'; $pvp = if ($pv) { @($pv.PSObject.Properties) } else { @() }
    foreach ($p in $pvp) {
        $ev = AdGet $p.Value 'envVar'; $val = if ($ev -and [Environment]::GetEnvironmentVariable($ev)) { [Environment]::GetEnvironmentVariable($ev) } else { AdGet $p.Value 'default' }
        $Ad.Vars[$p.Name] = Get-AdNormal (Expand-AdPath $val)
    }
    foreach ($b in @(AdGet $m 'allowedRoots' @())) { [void](Add-AdBase (Get-AdNormal (Expand-AdPath $b)) "allowedRoots entry '$b'") }
    foreach ($k in @($Ad.KnownTargets.Keys)) {
        try { $Ad.KnownTargets[$k] = @($Ad.KnownTargets[$k] | ForEach-Object { ConvertTo-AdKnownName (Expand-AdPath $_) }) } catch { throw "knownFailure.targets of ${k}: $($_.Exception.Message)" }
    }
    $core = AdGet $m 'core'
    $Ad.CoreFiles = @(); foreach ($f in @(AdGet $core 'files' @())) { foreach ($x in (Resolve-AdTargets $f)) { $Ad.CoreFiles += (Get-AdNormal $x) } }
    $Ad.PreserveFiles = @(); foreach ($f in @(AdGet $core 'preserve' @())) { foreach ($x in (Resolve-AdTargets $f)) { $Ad.PreserveFiles += (Get-AdNormal $x) } }
    $Ad.CoreProcs = @(@(AdGet $core 'processes' @()) | ForEach-Object { $_.ToLowerInvariant() })
    $Ad.CoreSvcs = @(@(AdGet $core 'services' @()) | ForEach-Object { $_.ToLowerInvariant() })
    $Ad.Restartable = @(@(AdGet $core 'restartable' @()) | ForEach-Object { $_.ToLowerInvariant() })
    , $rr
}
# First run on a version outside the tested set: one NOTICE line in history.log and, when the owner created
# notify.cmd in the state folder (never shipped), one call of it with the app name and the version. notified.txt
# remembers each version, so neither repeats. The script ships no notification endpoint.
function Invoke-AdVersionNotice([string]$ver, [string]$what) {
    if (-not $ver -or -not (Test-Path -LiteralPath $script:Ad.StateDir)) { return }
    $f = Join-Path $script:Ad.StateDir 'notified.txt'
    $seen = @(); if (Test-Path -LiteralPath $f -PathType Leaf) { $seen = @([IO.File]::ReadAllLines($f) | Where-Object { $_.Trim() }) }
    if ($seen -contains $ver) { return }
    Write-AdHistory "NOTICE: first run on version $ver ($what)"
    $cmd = Join-Path $script:Ad.StateDir 'notify.cmd'
    if (Test-Path -LiteralPath $cmd -PathType Leaf) {
        $nm = "$($script:Ad.Name)" -replace '["%^&|<>]', ''; $vv = $ver -replace '["%^&|<>]', ''
        try {
            $p = Start-Process -FilePath $env:ComSpec -ArgumentList @('/d', '/c', "`"`"$cmd`" `"$nm`" `"$vv`"`"") -WindowStyle Hidden -PassThru
            $null = $p.Handle
            if ($p.WaitForExit(60000)) { Write-AdHistory "NOTICE: notify.cmd ran for $ver (exit $($p.ExitCode))" }
            else { try { $p.Kill() } catch { }; Write-AdHistory "NOTICE: notify.cmd for $ver did not finish in 60 s and was stopped" }
        } catch { Write-AdHistory "NOTICE: notify.cmd for $ver could not run: $($_.Exception.Message)" }
    }
    [IO.File]::AppendAllText($f, "$ver`r`n", (New-Object Text.UTF8Encoding $false))
}
# Mode: Plan | Apply | Install | Uninstall | Auto. Returns the process exit code:
# 0 ok, 1 at least one FAIL (or an Uninstall left items behind), 2 refused before any change (more than one mode,
# not elevated, invalid manifest, not installed, identity check failed, unsupported version).
function Invoke-AppDebloat {
    param([Parameter(Mandatory)][string]$ManifestJson, [hashtable]$Hooks = @{}, [string]$Mode = 'Plan',
          [hashtable]$Options = @{}, [string]$InstallRoot, [switch]$Force, [string]$ScriptPath, [string[]]$IgnoreUninspectable = @())
    if (@('Plan', 'Apply', 'Install', 'Uninstall', 'Auto') -notcontains $Mode) { Write-Host "[FAIL] unknown mode '$Mode'. Nothing was changed." -ForegroundColor Red; return 2 }
    $m = $ManifestJson | ConvertFrom-Json
    $script:Ad = New-AdContext $m $Hooks $Mode $Options
    try { Test-AdManifest $m } catch { Say 'FAIL' $_.Exception.Message; return 2 }
    foreach ($x in @($IgnoreUninspectable | Where-Object { "$_".Trim() })) {
        $x = "$x".Trim() -replace '(?i)\.exe$', ''
        if ($x -notmatch '^[\w\.\-\*\? ]+$' -or $x -notmatch '[\w]') { Say 'FAIL' "-IgnoreUninspectable takes process names (wildcards allowed, not only wildcards): '$x'. Nothing was changed."; return 2 }
        $Ad.IgnoreUninspectable += [pscustomobject]@{ Pattern = $x; Source = '-IgnoreUninspectable' }
    }
    foreach ($x in @(AdGet $m 'checkLoadedExempt' @())) { $Ad.IgnoreUninspectable += [pscustomobject]@{ Pattern = ("$x".Trim() -replace '(?i)\.exe$', ''); Source = 'manifest checkLoadedExempt' } }
    foreach ($a in @(AdGet $m 'actions' @())) {
        $kf = AdGet $a 'knownFailure'; if (-not $kf) { continue }
        $Ad.KnownFailures[(AdGet $a 'id')] = $kf
        $ktp = $kf.PSObject.Properties['targets']
        if ($ktp) { $Ad.KnownTargets[(AdGet $a 'id')] = @(@($ktp.Value) | ForEach-Object { "$_" }) }   # tokens expanded below
    }
    $optFile = Join-Path $Ad.StateDir 'options.json'

    if ($Mode -ne 'Plan' -and -not (Test-AdIsAdmin)) { Say 'FAIL' "-$Mode needs an elevated (Administrator) PowerShell. Nothing was changed."; return 2 }
    $stopLog = { if ($Mode -eq 'Auto') { try { Stop-Transcript | Out-Null } catch { } } }
    if ($Mode -eq 'Auto') {
        if (Test-Path -LiteralPath $optFile) {
            $saved = [IO.File]::ReadAllText($optFile) | ConvertFrom-Json
            foreach ($p in $saved.PSObject.Properties) { $Options[$p.Name] = [bool]$p.Value }
        }
        if (Test-Path -LiteralPath $Ad.StateDir) { try { Start-Transcript -LiteralPath (Join-Path $Ad.StateDir 'auto.log') -Force | Out-Null } catch { } }
    }
    $Ad.LearnedPins = Read-AdLearnedPins
    try {
        $rr = Resolve-AdContext $m $InstallRoot
    } catch {
        if ($Mode -eq 'Uninstall') { Say 'WARN' "$($_.Exception.Message) (continuing: the journal alone drives -Uninstall)" }
        else {
            Say 'FAIL' $_.Exception.Message
            if ($Mode -eq 'Auto') { Write-AdHistory "REFUSED: nothing changed. WARN: $($_.Exception.Message)" }
            & $stopLog; return 2
        }
    }
    if ($Mode -eq 'Uninstall') {
        Write-Host "$($m.name) debloat: UNINSTALL (journal replay in reverse)"
        $left = Invoke-AdUninstall
        if ($left -or $Ad.Failures) { return 1 }
        return 0
    }

    $Ad.Version = Get-AdVersion $m
    $vs = Get-AdVersionStatus $Ad.Version $m
    $supported = ($vs.Status -eq 'tested'); $Ad.NewVersion = -not $supported
    $fingerprint = "$($Ad.Version)|$(Split-Path -Leaf $Ad.Ver)"
    $statePath = Join-Path $Ad.StateDir 'state.json'
    $prevFp = $null; if (Test-Path -LiteralPath $statePath) { $prevFp = AdGet ([IO.File]::ReadAllText($statePath) | ConvertFrom-Json) 'fingerprint' }
    $sup = AdGet (AdGet $m 'version') 'supported'
    $supText = (@(AdGet $sup 'versions' @()) -join ', ') + $(if (AdGet $sup 'allowRange' $false) { " or $(AdGet $sup 'min')..$(AdGet $sup 'max')" } else { '' })
    $famList = @(@(AdGet $sup 'families' @()) | ForEach-Object { if ($_ -is [string]) { $_ } else { "$(AdGet $_ 'min')..$(AdGet $_ 'max')" } })
    if ($famList.Count) { $supText += "; families: $($famList -join ', ')" }

    Write-Host ("App           : {0} ({1})" -f $m.name, $m.id)
    Write-Host ("Install root  : {0}" -f $Ad.Root)
    Write-Host ("Found by      : {0}" -f $rr[1])
    Write-Host ("Identity      : passed ({0})" -f $rr[2])
    if ($Ad.RealRoot -ine $Ad.Root) { Write-Host "Real path     : $($Ad.RealRoot)" }
    if ($Ad.Ver -ne $Ad.Root) { Write-Host "Version dir   : $($Ad.Ver)" }
    Write-Host ("Version       : {0}{1}" -f $(if ($Ad.Version) { $Ad.Version } else { 'unknown' }), $(if ($supported) { '' } elseif ($vs.Status -eq 'family') { "  (new build of family $($vs.Family); tested: $supText)" } else { "  (NOT SUPPORTED; supported: $supText)" }))
    Write-Host ("Mode          : {0}" -f $(if ($Mode -eq 'Plan') { 'dry run (add -Apply to change things)' } elseif ($Mode -eq 'Auto') { 'AUTO (blocking actions only)' } else { $Mode.ToUpper() }))
    $on = @($Options.Keys | Where-Object { $Options[$_] }); if ($on) { Write-Host "Options       : $($on -join ', ')" }
    if (@($Ad.IgnoreUninspectable).Count) { Write-Host "Module check  : skips these processes when they cannot be inspected: $((@($Ad.IgnoreUninspectable) | ForEach-Object { "$($_.Pattern) ($($_.Source))" }) -join ', '); journaled with each change it allows" }
    if (-not $Ad.Version) { Say 'WARN' 'No version.sources entry returned a version, so -Apply/-Install/-Auto will refuse. Check the manifest sources against the installed files before going further.' }
    Write-Host ''
    if ($vs.Status -eq 'family') {
        Say 'INFO' "version $($Ad.Version) is new but inside the declared family $($vs.Family): version-agnostic actions run; build-pinned actions run only where their anchors re-pin on this build, the rest wait as PEND"
        if ($Mode -eq 'Auto') { Invoke-AdVersionNotice $Ad.Version "inside family $($vs.Family)" }
    }
    if ($vs.Status -eq 'unsupported') {
        $vt = if ($Ad.Version) { "version $($Ad.Version)" } else { 'the version could not be read; it' }
        $msg = "$vt is not one this manifest was built from (supported: $supText)"
        if ($Mode -eq 'Plan') { Say 'WARN' "$msg; the plan below may be stale" }
        elseif ($Force) { Say 'WARN' "$msg; continuing because -Force was given" }
        elseif ($Mode -eq 'Auto') {
            Say 'WARN' "$msg. Nothing was changed; re-run inventory (P1 to P3) and rebuild, or run once with -Apply -Force"
            Invoke-AdVersionNotice $Ad.Version 'outside every declared family; refused'
            Write-AdHistory "$fingerprint REFUSED: 0 change(s). WARN: $msg"
            & $stopLog; return 2
        } else {
            Say 'FAIL' "$msg. Nothing was changed: re-run inventory (P1 to P3) and add it to version.supported.versions, or pass -Force"
            return 2
        }
    }
    if ($Mode -eq 'Auto' -and $prevFp -and $prevFp -ne $fingerprint) { Say 'WARN' "version fingerprint changed $prevFp -> ${fingerprint}: only blocking actions are re-applied; re-run inventory (P1 to P3)" }

    # Active journal entries by key: the plan re-creates placeholders and names leftover firewall rules from them, and
    # placeholder changes lift the tool's own deny entries found there. Write-AdJournal keeps it current.
    $Ad.JournalKeys = @{}; $Ad.Journal = [ordered]@{}
    foreach ($e in @(Read-AdJournal)) { $k = [string]$e.key; $Ad.Journal[$k] = $e; $Ad.JournalKeys[$k] = Get-AdAfterKey (AdGet $e 'after') }
    $wkey = "watchtask:$($Ad.WatchTask)"
    if ($Mode -eq 'Install') {
        # Checked before anything changes; the task itself is registered only after a clean apply (see below).
        if (-not $ScriptPath) { Say 'FAIL' '-Install needs the script path'; return 2 }
        if (@(Get-AdTasks '\' $Ad.WatchTask -Exact).Count -and -not $Ad.JournalKeys.ContainsKey($wkey)) {
            Say 'FAIL' "a scheduled task named $($Ad.WatchTask) exists that this tool did not register; not replacing it. Nothing was changed."; return 2
        }
    }

    # Plan: every active action is resolved to concrete items first; the same list is printed and then executed.
    # An action backed only by inferred or hypothesis evidence is inactive unless its 'when' option is given, or
    # verifiedBy names the P6 checks in which the core contract held with it applied.
    $items = New-Object System.Collections.Generic.List[object]
    $inactive = New-Object System.Collections.Generic.List[string]
    $known = New-Object System.Collections.Generic.List[object]; $planFailed = @{}; $planWarned = @{}
    $Ad.TaskCacheOn = $true; $Ad.TaskCache = $null
    foreach ($a in @(AdGet $m 'actions' @())) {
        $w = AdGet $a 'when'; $u = AdGet $a 'unless'; $ev = AdGet $a 'evidence'
        if ($Mode -eq 'Auto' -and -not (AdGet $a 'reapply' $false)) { continue }
        if ($script:AdEvidenceActive -notcontains $ev -and -not @(AdGet $a 'verifiedBy' @()).Count -and -not $Options[$w]) {
            $note = AdGet $a 'evidenceNote' ''
            $inactive.Add(("[{0}] {1}, {2}: evidence is {3}{4}. Enable with -{5}" -f (AdGet $a 'id'), (AdGet $a 'type'), (AdGet $a 'category'), $ev, $(if ($note) { " ($note)" } else { '' }), $w))
            continue
        }
        if ($w -and -not $Options[$w]) { continue }
        if ($u -and $Options[$u]) { continue }
        if ($Ad.NewVersion -and (Test-AdBuildPinnedAction $a)) {
            Add-AdPending (AdGet $a 'id') "$(AdGet $a 'type') action is build-pinned$(if ((AdGet $a 'type') -eq 'hook') { ' (a hook: mark it versionAgnostic: true once it reads this build)' })"
            continue
        }
        $aid = AdGet $a 'id'; $kf = $Ad.KnownFailures[$aid]; if ($kf) { $known.Add($a) }
        # A plan that deferred a target with a WARN (loaded modules, a foreign IFEO Debugger) may yield no item while
        # the knownFailure still applies; $planWarned keeps its WARN header below.
        $w0 = $Ad.Warnings
        try { foreach ($it in (Get-AdActionPlan $a)) { $it.Known = Get-AdKnownFailure $it; $items.Add($it) } }
        catch {
            $planFailed[$aid] = 1
            # A failure before any item exists is known only under the whole-action form: targets cannot name it.
            if ($kf -and -not $Ad.KnownTargets.ContainsKey($aid)) {
                Add-AdKnownFailed $aid $kf
                Say 'WARN' "[$aid] known failure (ref $(AdGet $kf 'ref')): $(AdGet $kf 'reason') :: $($_.Exception.Message)" -NoCount
            }
            else { Say 'FAIL' "${aid}: $($_.Exception.Message)" }
        }
        if ($Ad.Warnings -gt $w0) { $planWarned[$aid] = 1 }
    }
    $Ad.TaskCacheOn = $false; $Ad.TaskCache = $null
    $knownItems = @($items | Where-Object { $_.Known }).Count
    $knownText = if ($knownItems) { ", $knownItems of them known to fail" } else { '' }
    Write-Host ''
    Write-Host ("Plan: {0} change(s){1}" -f $items.Count, $knownText)
    $n = 0
    foreach ($it in $items) {
        $n++
        Write-Host ('  {0,3}. [{1}] {2}' -f $n, $it.ActionId, $it.Desc) -ForegroundColor Yellow
        $vb = @(AdGet $it 'VerifiedBy' @())
        Write-Host ('       {0}, {1}, evidence {2}{3}{4}{5}' -f $it.ActionType, $it.Category, $it.Evidence, $(if ($vb.Count) { ", verified by $($vb -join ', ')" } else { '' }),
            $(if ($it.Reapply) { ', reapply' } else { '' }), $(if ($it.Known) { ", known to fail (ref $(AdGet $it.Known 'ref'))" } else { '' })) -ForegroundColor DarkGray
    }
    if ($inactive.Count) {
        Write-Host ''
        Write-Host ("Inactive: {0} action(s) not backed by observed or anchored evidence or by verifiedBy (they run only with their option)" -f $inactive.Count)
        foreach ($x in $inactive) { Say 'INACTIVE' $x }
    }
    if ($Mode -ne 'Auto') { Write-AdOptionsNotSelected $m $Options }
    # A recorded, explained failure is named on every run, so it is neither forgotten nor mistaken for a new one. One
    # that covers no planned item and saw no plan-time failure or WARN (its targets are gone, as after a vendor removed
    # an old updater) is an INFO that says to drop it instead; not for task-disable without elevation, which cannot see
    # SYSTEM tasks, and not when the plan deferred a target with a WARN.
    if ($known.Count) {
        Write-Host ''
        Write-Host ("Known Failures: {0} action(s) carry a recorded failure (logged as WARN, counted apart from failures and warnings)" -f $known.Count)
        foreach ($a in $known) {
            $aid = AdGet $a 'id'; $kf = $Ad.KnownFailures[$aid]
            $blind = ((AdGet $a 'type') -eq 'task-disable' -and -not $Ad.IsAdmin)
            if (-not $blind -and -not $planFailed.ContainsKey($aid) -and -not $planWarned.ContainsKey($aid) -and -not @($items | Where-Object { $_.ActionId -eq $aid -and $_.Known }).Count) {
                Say 'INFO' "knownFailure $(AdGet $kf 'ref') on $aid covered nothing this run (targets not present or already in place); remove it from the manifest"
                continue
            }
            $for = if ($Ad.KnownTargets.ContainsKey($aid)) { " for $(@(AdGet $kf 'targets') -join ', ')" } else { '' }
            Say 'WARN' "[$aid] knownFailure$for (ref $(AdGet $kf 'ref')): $(AdGet $kf 'reason')" -NoCount
        }
    }
    if ($Ad.NewVersion) {
        $pids = @($Ad.Pending | ForEach-Object { ("$_" -split ':', 2)[0] } | Select-Object -Unique)
        Write-Host ''
        Write-Host ("new version {0}: {1} pinned edit(s) pending adaptation{2}" -f $(if ($Ad.Version) { $Ad.Version } else { 'unknown' }), $pids.Count, $(if ($pids.Count) { " ($($pids -join ', ')); $(if ((Split-Path -Leaf "$script:AdEngineSource") -eq 'DebloatEngine.ps1') { 'run scripts/Update-AppVersion.ps1, adapt only these and rebuild' } else { 'wait for a new release of this script, or regenerate it with app-debloat' })" } else { '' })) -ForegroundColor Cyan
    }
    Write-Host ''
    $apply = ($Mode -ne 'Plan')
    if ($apply -and $items.Count) {
        foreach ($it in $items) {
            # A step reports failure by throwing or by returning New-AdFailure; both end in Write-AdItemFailure.
            $er = $null
            try {
                $r = Invoke-AdItem $it
                $er = Get-AdFailure $r
                if (-not $er) {
                    if (@($r) -contains 'warned') { continue }      # WARN-only steps are not changes
                    $Ad.Changes++; Say 'OK' $it.Desc
                    if ($it.Known) { Say 'INFO' "[$($it.ActionId)] knownFailure (ref $(AdGet $it.Known 'ref')) covers this item but it succeeded; remove it from the manifest once it stays fixed" }
                }
            } catch { $er = $_ }
            if ($er) { Write-AdItemFailure $it $er }
        }
    }
    if ($Mode -eq 'Install') {
        # The watch task re-applies this plan every 6 hours, so it is registered only after an apply without
        # failures; failures recorded as knownFailure do not count.
        Write-Host ''
        if ($Ad.Failures) {
            Write-Host "Watch task NOT registered: the apply above had $($Ad.Failures) failure(s). Fix them, or record a failure that is understood and cannot be fixed as knownFailure {reason, ref} on its action, rebuild the script and run -Install again." -ForegroundColor Red
        } else {
            Protect-AdStateDir
            $installed = Join-Path $Ad.StateDir "$($m.taskPrefix)Debloat.ps1"
            if ($ScriptPath -ne $installed) { Copy-Item -LiteralPath $ScriptPath -Destination $installed -Force }
            $opt = [ordered]@{}; foreach ($o in @(AdGet $m 'options' @())) { $opt[$o.name] = [bool]$Options[$o.name] }
            [IO.File]::WriteAllText($optFile, ($opt | ConvertTo-Json), (New-Object Text.UTF8Encoding $false))
            $wi = [pscustomobject]@{ ActionId = 'install'; ActionType = 'watch-task'; Prim = 'watchtask'; Key = $wkey; Desc = "Scheduled task $($Ad.WatchTask)"
                                     Reversible = $true; Evidence = 'observed'; Data = @{ name = $Ad.WatchTask }; Original = @{ existed = $false }
                                     After = [ordered]@{ identity = (Get-AdWatchIdentity $installed) } }
            try {
                Write-AdJournal $wi
                Register-AdWatchTask $installed
                Say 'OK' "Installed to $installed and registered task $($Ad.WatchTask) (logon + every 6 h)$(if ($Ad.KnownFailed) { "; $($Ad.KnownFailed) known failure(s) stay as WARN" })"
            } catch { Say 'FAIL' "registering $($Ad.WatchTask) :: $($_.Exception.Message)" }
        }
    }
    if ($apply -and (Test-Path -LiteralPath $Ad.StateDir)) {
        [IO.File]::WriteAllText($statePath, ([ordered]@{ fingerprint = $fingerprint; lastRun = (Get-Date -Format s); engine = $script:AdEngineVersion } | ConvertTo-Json), (New-Object Text.UTF8Encoding $false))
    }
    if ($Mode -eq 'Auto') {
        # One compact line: known failures by action id and count (their full text is in auto.log), then the FAIL
        # text (desc :: message, unique, each cut to 200 characters), then other WARNs.
        $kb = if ($Ad.KnownBy.Count) { ' [' + ((@($Ad.KnownBy.Keys) | ForEach-Object { "$_ x$($Ad.KnownBy[$_].N), ref $($Ad.KnownBy[$_].Ref)" }) -join '; ') + ']' } else { '' }
        $fl = @($Ad.FailLines | ForEach-Object { $s = ("$_" -replace '\s+', ' ').Trim(); if ($s.Length -gt 200) { $s.Substring(0, 197) + '...' } else { $s } } | Select-Object -Unique)
        $fail = if ($fl.Count) { ' FAIL: ' + ($fl -join ' | ') } else { '' }
        $warn = if ($Ad.WarnLines.Count) { ' WARN: ' + (($Ad.WarnLines | Select-Object -Unique) -join ' | ') } else { '' }
        $pend = if ($Ad.Pending.Count) { ' PENDING: ' + ((@($Ad.Pending | ForEach-Object { ("$_" -split ':', 2)[0] } | Select-Object -Unique)) -join ', ') } else { '' }
        Write-AdHistory ("{0}: {1} change(s), {2} failure(s), {3} known failure(s){4}{5}{6}{7}" -f $fingerprint, $Ad.Changes, $Ad.Failures, $Ad.KnownFailed, $kb, $fail, $warn, $pend)
        & $stopLog
    }
    if (-not $apply) { Write-Host "$($items.Count) change(s) planned$knownText. Run again with -Apply in an elevated PowerShell to execute exactly this plan." }
    else {
        Write-Host "$($Ad.Changes) change(s) made, $($Ad.Warnings) warning(s), $($Ad.Failures) failure(s), $($Ad.KnownFailed) known failure(s)."
        if (@($items | Where-Object { $_.Prim -eq 'preboot' })) { Write-Host 'Reboot: a pre-logon settings edit is scheduled.' }
    }
    if ($Ad.Failures) { return 1 }
    0
}

# ------------------------------------------------------------------ one-click launchers
# New-AppScript -LauncherDir writes two .cmd files next to the script. They self-elevate once and run the script with
# -Install or -Uninstall plus -Interactive, which lands here: a keep menu (the Keep* options with their Chinese help;
# Enter or 15 s without input keeps none), the app stopped first and restarted afterwards when it was running, and a
# short Chinese summary. Nothing here downloads anything.
function Read-AdKeepChoice([int]$Seconds = 15) {
    if ([Console]::IsInputRedirected) { Write-Host ''; return '' }
    $deadline = (Get-Date).AddSeconds($Seconds); $buf = ''; $typed = $false
    while ($true) {
        if ([Console]::KeyAvailable) {
            $k = [Console]::ReadKey($true); $typed = $true
            if ($k.Key -eq [ConsoleKey]::Enter) { Write-Host ''; return $buf }
            if ($k.Key -eq [ConsoleKey]::Backspace) { if ($buf.Length) { $buf = $buf.Substring(0, $buf.Length - 1); Write-Host "`b `b" -NoNewline }; continue }
            if ("$($k.KeyChar)" -match '^[0-9 ,，、]$') { $buf += $k.KeyChar; Write-Host $k.KeyChar -NoNewline }
            continue
        }
        if (-not $typed -and (Get-Date) -ge $deadline) { Write-Host ''; Write-Host "$Seconds 秒内没有输入，按默认处理：都不保留。"; return '' }
        Start-Sleep -Milliseconds 100
    }
}
# Option names picked by number (1-based, separated by spaces or commas); anything else is ignored.
function ConvertFrom-AdKeepChoice([string]$text, [object[]]$keeps) {
    $out = @()
    foreach ($t in @($text -split '[\s,，、]+' | Where-Object { $_ })) {
        $n = 0; if ([int]::TryParse($t, [ref]$n) -and $n -ge 1 -and $n -le @($keeps).Count) { $out += [string](AdGet @($keeps)[$n - 1] 'name') }
    }
    @($out | Select-Object -Unique)
}
# The app's processes in user sessions: image under the install root. Services (session 0) are left alone.
function Get-AdAppProcesses {
    Initialize-AdNative
    $out = @()
    foreach ($p in @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -ne 0 })) {
        $pp = [AppDebloat.Modules]::ImagePath($p.Id); if (-not $pp) { continue }
        if ((Test-AdUnder $pp $script:Ad.Root) -or ($script:Ad.RealRoot -and (Test-AdUnder $pp $script:Ad.RealRoot))) { $out += [pscustomobject]@{ Id = $p.Id; Path = $pp } }
    }
    $out
}
# What to start again: the stopped exes listed in core.restartable, else the first core.files exe that was running.
function Get-AdRestartList([string[]]$paths) {
    $r = @($paths | Where-Object { $script:Ad.Restartable -contains ([IO.Path]::GetFileName($_)).ToLowerInvariant() })
    if (-not $r.Count) { $r = @(@($script:Ad.CoreFiles | Where-Object { $_ -like '*.exe' -and @($paths) -contains $_ }) | Select-Object -First 1) }
    @($r | Select-Object -Unique)
}
function Get-AdOptionZh($o) { $h = AdGet $o 'helpZh' ''; if (-not $h) { $h = AdGet $o 'help' '' }; $h }
function Invoke-AdInteractive {
    param([Parameter(Mandatory)][string]$ManifestJson, [hashtable]$Hooks = @{}, [string]$Mode, [hashtable]$Options = @{},
          [string]$InstallRoot, [string]$ScriptPath)
    try { [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false } catch { }
    $wait = { if (-not [Console]::IsInputRedirected) { Write-Host ''; Write-Host '按任意键关闭窗口。'; try { [void][Console]::ReadKey($true) } catch { } } }
    $m = $ManifestJson | ConvertFrom-Json
    Write-Host ("{0}：{1}" -f $m.name, $(if ($Mode -eq 'Uninstall') { '撤销' } else { '一键去广告' }))
    if (@('Install', 'Uninstall') -notcontains $Mode) { Write-Host '-Interactive 只能和 -Install 或 -Uninstall 一起用。什么都没改。'; & $wait; return 2 }
    if (-not (Test-AdIsAdmin)) { Write-Host '需要管理员权限。请双击同一文件夹里的 .cmd 文件，弹窗问是否允许时点“是”。什么都没改。'; & $wait; return 2 }
    $kept = @()
    if ($Mode -eq 'Install') {
        $keeps = @(@(AdGet $m 'options' @()) | Where-Object { "$(AdGet $_ 'name')" -like 'Keep*' })
        if ($keeps.Count) {
            Write-Host ''
            Write-Host '下面这些功能默认会被屏蔽。想留下哪几项，输入编号（几项之间用空格或逗号隔开）再回车；直接回车就是都不留。'
            for ($i = 0; $i -lt $keeps.Count; $i++) { Write-Host ("  {0}. {1}" -f ($i + 1), (Get-AdOptionZh $keeps[$i])) }
            Write-Host -NoNewline '要留下的编号（15 秒不输入就都不留）：'
            $kept = @(ConvertFrom-AdKeepChoice (Read-AdKeepChoice 15) $keeps)
            foreach ($k in $kept) { $Options[$k] = $true }
        }
    }
    $restart = @()
    $script:Ad = New-AdContext $m $Hooks $Mode $Options
    $found = $false; try { [void](Resolve-AdContext $m $InstallRoot); $found = $true } catch { }
    if ($found) {
        $procs = @(Get-AdAppProcesses)
        if ($procs.Count) {
            Write-Host ''
            Write-Host "$($m.name) 正在运行，先把它关掉，改完再帮你打开。"
            $restart = @(Get-AdRestartList @($procs | ForEach-Object { $_.Path } | Select-Object -Unique))
            foreach ($p in $procs) { try { Stop-Process -Id $p.Id -Force -ErrorAction Stop } catch { } }
            Start-Sleep -Milliseconds 800
        }
    }
    Write-Host ''
    $code = @(Invoke-AppDebloat -ManifestJson $ManifestJson -Hooks $Hooks -Mode $Mode -Options $Options -InstallRoot $InstallRoot -ScriptPath $ScriptPath)[-1]
    $r = $script:Ad
    $started = @()
    foreach ($exe in $restart) {
        if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { continue }
        # Started through Explorer so that it runs as the signed-in user, not elevated.
        try { Start-Process -FilePath (Join-Path $env:SystemRoot 'explorer.exe') -ArgumentList "`"$exe`""; $started += [IO.Path]::GetFileName($exe) } catch { }
    }
    Write-Host ''
    Write-Host '==== 结果 ===='
    if ($code -eq 2) { Write-Host '这次什么都没改，原因见上面英文日志里标 [FAIL] 的那一行。' }
    elseif ($Mode -eq 'Install') {
        $line = "改了 $($r.Changes) 处"
        if ($r.Failures) { $line += "，有 $($r.Failures) 处失败" }
        $np = @($r.Pending | ForEach-Object { ("$_" -split ':', 2)[0] } | Select-Object -Unique).Count
        if ($np) { $line += "，有 $np 项要等脚本更新后才能适配这个新版本" }
        Write-Host "$line。"
        if ($kept.Count) {
            Write-Host '留下的功能：'
            foreach ($k in $kept) { Write-Host "  $k：$(Get-AdOptionZh @(@(AdGet $m 'options' @()) | Where-Object { (AdGet $_ 'name') -eq $k })[0])" }
        } else { Write-Host '留下的功能：无。' }
        if ($code -eq 0) { Write-Host '已开启自动守护：每次登录和每 6 小时检查一次，软件更新或自我修复后会重新屏蔽。' }
        else { Write-Host '因为有失败项，这次没有开启自动守护。详情见上面英文日志里标 [FAIL] 的行。' }
        Write-Host '想恢复原样，双击同一文件夹里的“撤销.cmd”。'
    } else {
        $left = $r.Failures + $r.Conflicts + $r.Warnings
        if ($code -eq 0) { Write-Host '改动已全部撤销，自动守护任务也删掉了。' }
        else { Write-Host "有 $left 项没能撤销（上面标了 CONFLICT、WARN 或 FAIL）。先关掉 $($m.name)，再双击一次“撤销.cmd”。" }
    }
    if ($started.Count) { Write-Host "已重新打开 $($m.name)。" }
    & $wait
    $code
}

# ------------------------------------------------------------------ build step
# Inlines this engine, the manifest and optional hooks into the template: one self-contained per-app script. Its
# first line is the attribution header (Get-AdScriptHeader); a header already in the template is replaced.
# -LauncherDir also writes the one-click launchers (templates\launcher-install.cmd and launcher-undo.cmd, UTF-8 with
# chcp 65001) there, next to a copy of the script when that folder is not the script's own.
function Get-AdScriptHeader { "# Generated by app-debloat $($script:AdEngineVersion) (https://github.com/SanJerry007/app-debloat), MIT. Do not edit by hand; regenerate from the manifest." }
function New-AppScript {
    param([Parameter(Mandatory)][string]$ManifestPath, [string]$HooksPath, [Parameter(Mandatory)][string]$OutFile,
          [string]$TemplatePath, [string]$EnginePath = $script:AdEngineSource, [string]$LauncherDir)
    if (-not $EnginePath -or (Split-Path -Leaf $EnginePath) -ne 'DebloatEngine.ps1') { throw 'pass -EnginePath (path to DebloatEngine.ps1)' }
    if (-not $TemplatePath) { $TemplatePath = Join-Path (Split-Path (Split-Path $EnginePath -Parent) -Parent) 'templates\app-debloat.template.ps1' }
    $json = [IO.File]::ReadAllText($ManifestPath).Trim()
    $m = $json | ConvertFrom-Json
    Test-AdManifest $m
    if ($json -match "(?m)^'@") { throw "manifest JSON must not contain a line starting with '@" }
    $hooks = if ($HooksPath) { [IO.File]::ReadAllText($HooksPath).Trim() } else { '# (no app-specific hooks)' }
    $engine = ([IO.File]::ReadAllText($EnginePath) -replace '(?m)^#Requires.*\r?\n', '').Trim()
    $optParams = @(); $optHelp = @()
    foreach ($o in @(AdGet $m 'options' @())) {
        $optParams += "    [switch]`$$($o.name),"
        $g = Get-AdOptionGates $m $o.name
        if (-not ($g.Enables.Count + $g.Keeps.Count)) { Write-Host "[WARN] option -$($o.name) gates no action in this manifest (no 'when' or 'unless' names it); the script lists it as an unused option" -ForegroundColor Magenta }
        $h = AdGet $o 'help' ''
        if ($g.Enables.Count) { $h += " Enables: $($g.Enables -join ', ')." }
        if ($g.Keeps.Count) { $h += " Keeps what these default blocks remove: $($g.Keeps -join ', ')." }
        $optHelp += ".PARAMETER $($o.name)", "  $h"
    }
    $t = [IO.File]::ReadAllText($TemplatePath)
    $t = $t.Replace('@@APP_NAME@@', $m.name).Replace('@@APP_PREFIX@@', $m.taskPrefix).Replace('@@APP_ID@@', $m.id)
    $t = $t.Replace('    #@@OPTION_PARAMS@@', ($optParams -join "`r`n"))
    $t = $t.Replace('#@@OPTION_HELP@@', ($optHelp -join "`r`n"))
    $t = $t.Replace('#@@MANIFEST@@', $json)
    $t = $t.Replace('#@@HOOKS@@', $hooks)
    $t = $t.Replace('#@@ENGINE@@', "# ---- inlined DebloatEngine.ps1 $($script:AdEngineVersion) ----`r`n$engine`r`n# ---- end of engine ----")
    $t = (Get-AdScriptHeader) + "`r`n" + ($t -replace '^# Generated by app-debloat [^\r\n]*\r?\n', '')
    $t = $t -replace "(?<!`r)`n", "`r`n"
    [IO.File]::WriteAllText($OutFile, $t, (New-Object Text.UTF8Encoding $true))
    $errs = $null; [void][Management.Automation.Language.Parser]::ParseFile($OutFile, [ref]$null, [ref]$errs)
    if ($errs) { throw "built script does not parse: $($errs[0].Message) (line $($errs[0].Extent.StartLineNumber))" }
    if ($LauncherDir) {
        $tdir = Split-Path -Parent $TemplatePath
        if (-not (Test-Path -LiteralPath $LauncherDir -PathType Container)) { New-Item -ItemType Directory -Path $LauncherDir -Force | Out-Null }
        $leaf = Split-Path -Leaf $OutFile
        $dest = Join-Path $LauncherDir $leaf
        if ([IO.Path]::GetFullPath($dest) -ine [IO.Path]::GetFullPath($OutFile)) { Copy-Item -LiteralPath $OutFile -Destination $dest -Force }
        $nm = $m.name -replace '[%^&|<>"]', ''
        foreach ($pair in @(@('launcher-install.cmd', '一键去广告.cmd'), @('launcher-undo.cmd', '撤销.cmd'))) {
            $c = [IO.File]::ReadAllText((Join-Path $tdir $pair[0]), [Text.Encoding]::UTF8).Replace('@@SCRIPT@@', $leaf).Replace('@@APP_NAME@@', $nm)
            $c = $c -replace "(?<!`r)`n", "`r`n"
            [IO.File]::WriteAllText((Join-Path $LauncherDir $pair[1]), $c, (New-Object Text.UTF8Encoding $false))
        }
    }
    $OutFile
}
