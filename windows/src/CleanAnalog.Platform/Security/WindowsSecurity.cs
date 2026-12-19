using System.Globalization;
using System.Management;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography.X509Certificates;
using CleanAnalog.Core.Browsers;
using CleanAnalog.Core.Security;
using CleanAnalog.Platform.Browsers;
using Microsoft.Win32;

namespace CleanAnalog.Platform.Security;

/// <summary>Collects the raw security facts from WMI and the registry. Read-only; anything unreadable stays null.</summary>
public sealed class WindowsSecurityFacts
{
    public SecurityFacts Collect()
    {
        bool? svc = null, av = null, rt = null, tamper = null; int? sigAge = null;
        try
        {
            using var s = new ManagementObjectSearcher(@"root\Microsoft\Windows\Defender",
                "SELECT AMServiceEnabled, AntivirusEnabled, RealTimeProtectionEnabled, AntivirusSignatureAge, IsTamperProtected FROM MSFT_MpComputerStatus");
            foreach (ManagementObject o in s.Get())
                using (o)
                {
                    svc = o["AMServiceEnabled"] as bool?;
                    av = o["AntivirusEnabled"] as bool?;
                    rt = o["RealTimeProtectionEnabled"] as bool?;
                    tamper = o["IsTamperProtected"] as bool?;
                    if (o["AntivirusSignatureAge"] != null) sigAge = Convert.ToInt32(o["AntivirusSignatureAge"]);
                }
        }
        catch { }

        var others = new List<(string, bool)>();
        try
        {
            using var s = new ManagementObjectSearcher(@"root\SecurityCenter2", "SELECT displayName, productState FROM AntiVirusProduct");
            foreach (ManagementObject o in s.Get())
                using (o)
                {
                    var name = o["displayName"] as string ?? "Antivirus";
                    var state = Convert.ToUInt32(o["productState"] ?? 0u);
                    others.Add((name, ((state >> 12) & 0xF) == 1));
                }
        }
        catch { }

        var fw = new Dictionary<string, bool?>();
        foreach (var (key, label) in new[] { ("DomainProfile", "Domain"), ("StandardProfile", "Private"), ("PublicProfile", "Public") })
        {
            var policyKey = key == "StandardProfile" ? "PrivateProfile" : key;
            var policy = Dword(Registry.LocalMachine, $@"SOFTWARE\Policies\Microsoft\WindowsFirewall\{policyKey}", "EnableFirewall");
            var local = Dword(Registry.LocalMachine, $@"SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\{key}", "EnableFirewall");
            var v = policy ?? local;
            fw[label] = v == null ? null : v != 0;
        }

        const string uac = @"SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System";
        return new SecurityFacts
        {
            DefenderServiceEnabled = svc,
            DefenderAntivirusEnabled = av,
            DefenderRealTime = rt,
            DefenderSignatureAgeDays = sigAge,
            DefenderTamperProtection = tamper,
            OtherAntivirus = others,
            Firewall = fw,
            UacEnableLua = Dword(Registry.LocalMachine, uac, "EnableLUA"),
            UacConsentPromptBehaviorAdmin = Dword(Registry.LocalMachine, uac, "ConsentPromptBehaviorAdmin"),
            UacPromptOnSecureDesktop = Dword(Registry.LocalMachine, uac, "PromptOnSecureDesktop"),
            BitLockerProtection = BitLockerWmi(),
            BitLockerShellState = BitLockerShell(),
            SmartScreenExplorer = Str(Registry.LocalMachine, @"SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer", "SmartScreenEnabled"),
            SmartScreenPolicy = Dword(Registry.LocalMachine, @"SOFTWARE\Policies\Microsoft\Windows\System", "EnableSmartScreen"),
            LastUpdateInstalled = LastHotfix(),
            SecureBoot = Dword(Registry.LocalMachine, @"SYSTEM\CurrentControlSet\Control\SecureBoot\State", "UEFISecureBootEnabled"),
            MemoryIntegrity = Dword(Registry.LocalMachine, @"SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity", "Enabled"),
        };
    }

    static int? Dword(RegistryKey hive, string path, string name)
    {
        try
        {
            using var b = RegistryKey.OpenBaseKey(hive == Registry.LocalMachine ? RegistryHive.LocalMachine : RegistryHive.CurrentUser, RegistryView.Registry64);
            using var k = b.OpenSubKey(path);
            return k?.GetValue(name) is int i ? i : null;
        }
        catch { return null; }
    }

    static string? Str(RegistryKey hive, string path, string name)
    {
        try
        {
            using var b = RegistryKey.OpenBaseKey(hive == Registry.LocalMachine ? RegistryHive.LocalMachine : RegistryHive.CurrentUser, RegistryView.Registry64);
            using var k = b.OpenSubKey(path);
            return k?.GetValue(name) as string;
        }
        catch { return null; }
    }

    static int? BitLockerWmi()
    {
        try
        {
            var drive = (Path.GetPathRoot(Environment.SystemDirectory) ?? "C:\\").TrimEnd('\\');
            using var s = new ManagementObjectSearcher(@"root\CIMV2\Security\MicrosoftVolumeEncryption",
                $"SELECT ProtectionStatus FROM Win32_EncryptableVolume WHERE DriveLetter='{drive}'");
            foreach (ManagementObject o in s.Get()) using (o) return Convert.ToInt32(o["ProtectionStatus"]);
        }
        catch { }
        return null;
    }

    /// <summary>Explorer's System.Volume.BitLockerProtection property, readable without admin rights.</summary>
    static string? BitLockerShell()
    {
        string? result = null;
        var t = new Thread(() =>
        {
            try
            {
                var type = Type.GetTypeFromProgID("Shell.Application");
                if (type == null) return;
                var shell = Activator.CreateInstance(type)!;
                var drive = Path.GetPathRoot(Environment.SystemDirectory) ?? "C:\\";
                var ns = type.InvokeMember("NameSpace", BindingFlags.InvokeMethod, null, shell, [drive]);
                if (ns == null) return;
                var self = ns.GetType().InvokeMember("Self", BindingFlags.GetProperty, null, ns, null);
                var v = self?.GetType().InvokeMember("ExtendedProperty", BindingFlags.InvokeMethod, null, self, ["System.Volume.BitLockerProtection"]);
                result = v == null ? null : Convert.ToInt32(v) switch
                {
                    1 => "On", 3 => "Encrypting", 5 => "Suspended", 6 => "On",
                    2 => "Off", 4 => "Decrypting", 0 => "Not available",
                    var n => n.ToString(CultureInfo.InvariantCulture),
                };
                Marshal.FinalReleaseComObject(shell);
            }
            catch { }
        });
        t.SetApartmentState(ApartmentState.STA);
        t.Start();
        t.Join(TimeSpan.FromSeconds(10));
        return result;
    }

    static DateTimeOffset? LastHotfix()
    {
        try
        {
            DateTimeOffset? best = null;
            using var s = new ManagementObjectSearcher("SELECT InstalledOn FROM Win32_QuickFixEngineering");
            foreach (ManagementObject o in s.Get())
                using (o)
                {
                    var str = o["InstalledOn"] as string;
                    if (str == null) continue;
                    if (DateTime.TryParseExact(str, ["M/d/yyyy", "MM/dd/yyyy", "yyyyMMdd", "d.M.yyyy", "dd.MM.yyyy"], CultureInfo.InvariantCulture, DateTimeStyles.AssumeLocal, out var d) ||
                        DateTime.TryParse(str, CultureInfo.CurrentCulture, DateTimeStyles.AssumeLocal, out d))
                    {
                        if (d > DateTime.Now.AddDays(2)) continue;
                        if (best == null || d > best.Value.LocalDateTime) best = new DateTimeOffset(d);
                    }
                }
            return best;
        }
        catch { return null; }
    }
}

/// <summary>Things set up to start by themselves, from the usual autorun locations. Read-only.</summary>
public sealed class WindowsAutorunSource(ISignatureChecker signatures) : IAutorunSource
{
    public IReadOnlyList<AutorunEntry> Read()
    {
        var list = new List<AutorunEntry>();
        foreach (var (hive, hiveName) in new[] { (RegistryHive.CurrentUser, "HKCU"), (RegistryHive.LocalMachine, "HKLM") })
        {
            foreach (var view in hive == RegistryHive.LocalMachine ? new[] { RegistryView.Registry64, RegistryView.Registry32 } : new[] { RegistryView.Default })
            {
                foreach (var (sub, src) in new[] { (@"SOFTWARE\Microsoft\Windows\CurrentVersion\Run", AutorunSource.RunKey), (@"SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce", AutorunSource.RunOnceKey) })
                {
                    try
                    {
                        using var b = RegistryKey.OpenBaseKey(hive, view);
                        using var k = b.OpenSubKey(sub);
                        if (k == null) continue;
                        var loc = $"{hiveName}\\{sub}{(view == RegistryView.Registry32 ? " (32-bit)" : "")}";
                        foreach (var name in k.GetValueNames())
                        {
                            if (k.GetValue(name) is not string cmd || cmd.Length == 0) continue;
                            list.Add(WithProgram(new AutorunEntry { Source = src, Name = name.Length == 0 ? "(Default)" : name, Location = loc, Command = cmd }));
                        }
                    }
                    catch { }
                }
            }
        }
        // Startup folders.
        foreach (var folder in new[] { Environment.GetFolderPath(Environment.SpecialFolder.Startup), Environment.GetFolderPath(Environment.SpecialFolder.CommonStartup) })
        {
            if (string.IsNullOrEmpty(folder) || !Directory.Exists(folder)) continue;
            foreach (var f in SafeFiles(folder))
            {
                if (Path.GetFileName(f).Equals("desktop.ini", StringComparison.OrdinalIgnoreCase)) continue;
                var target = f.EndsWith(".lnk", StringComparison.OrdinalIgnoreCase) ? ShortcutTarget(f) : f;
                list.Add(WithProgram(new AutorunEntry
                {
                    Source = AutorunSource.StartupFolder, Name = Path.GetFileNameWithoutExtension(f), Location = folder,
                    Command = target ?? f, Program = target ?? f,
                }));
            }
        }
        // Winlogon Shell / Userinit.
        try
        {
            using var b = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64);
            using var k = b.OpenSubKey(@"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon");
            foreach (var name in new[] { "Shell", "Userinit" })
                if (k?.GetValue(name) is string v)
                    list.Add(new AutorunEntry { Source = AutorunSource.Winlogon, Name = name, Location = @"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon", Command = v });
            using var u = Registry.CurrentUser.OpenSubKey(@"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon");
            if (u?.GetValue("Shell") is string us)
                list.Add(new AutorunEntry { Source = AutorunSource.Winlogon, Name = "Shell", Location = @"HKCU\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon", Command = us });
        }
        catch { }
        // Image File Execution Options debuggers.
        try
        {
            using var b = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64);
            using var ifeo = b.OpenSubKey(@"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options");
            foreach (var exe in ifeo?.GetSubKeyNames() ?? [])
            {
                using var k = ifeo!.OpenSubKey(exe);
                if (k?.GetValue("Debugger") is string dbg && dbg.Length > 0)
                    list.Add(new AutorunEntry { Source = AutorunSource.ImageFileExecutionOptions, Name = exe, Location = @"HKLM\...\Image File Execution Options\" + exe, Command = dbg, Program = PersistenceAudit.ProgramOf(dbg) });
            }
        }
        catch { }
        // AppInit_DLLs (only when loading is switched on).
        try
        {
            using var b = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64);
            using var k = b.OpenSubKey(@"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Windows");
            if (k?.GetValue("LoadAppInit_DLLs") is int on && on == 1 && k.GetValue("AppInit_DLLs") is string dlls && dlls.Trim().Length > 0)
                list.Add(new AutorunEntry { Source = AutorunSource.AppInitDlls, Name = "AppInit_DLLs", Location = @"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Windows", Command = dlls });
        }
        catch { }
        // Extensions forced by browser policies.
        var policies = new RegistryExtensionPolicies();
        foreach (var br in BrowserCatalog.All)
            foreach (var id in policies.ForcedIds(br))
                list.Add(new AutorunEntry { Source = AutorunSource.BrowserPolicy, Name = $"{br.Name} extension {id}", Location = $@"SOFTWARE\Policies\{br.PolicyKey}\ExtensionInstallForcelist", Command = id });
        return list;
    }

    AutorunEntry WithProgram(AutorunEntry e)
    {
        var program = e.Program ?? PersistenceAudit.ProgramOf(e.Command, Environment.ExpandEnvironmentVariables);
        if (program != null && !Path.IsPathFullyQualified(program))
        {
            var sys = Path.Combine(Environment.SystemDirectory, program);
            if (File.Exists(sys)) program = sys;
            else if (File.Exists(sys + ".exe")) program = sys + ".exe";
        }
        bool? exists = program != null && Path.IsPathFullyQualified(program) ? File.Exists(program) : null;
        return e with
        {
            Program = program,
            ProgramExists = exists,
            Signature = exists == true && program!.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) ? signatures.Check(program) : null,
        };
    }

    static IEnumerable<string> SafeFiles(string dir)
    {
        try { return Directory.GetFiles(dir); } catch { return []; }
    }

    static string? ShortcutTarget(string lnk)
    {
        string? result = null;
        var t = new Thread(() =>
        {
            try
            {
                var type = Type.GetTypeFromProgID("WScript.Shell");
                if (type == null) return;
                var sh = Activator.CreateInstance(type)!;
                var sc = type.InvokeMember("CreateShortcut", BindingFlags.InvokeMethod, null, sh, [lnk]);
                result = sc?.GetType().InvokeMember("TargetPath", BindingFlags.GetProperty, null, sc, null) as string;
                if (string.IsNullOrEmpty(result)) result = null;
                Marshal.FinalReleaseComObject(sh);
            }
            catch { }
        });
        t.SetApartmentState(ApartmentState.STA);
        t.Start();
        t.Join(TimeSpan.FromSeconds(5));
        return result;
    }
}

/// <summary>Authenticode check with WinVerifyTrust (embedded signatures; no network revocation checks).</summary>
public sealed class WinTrustSignatureChecker : ISignatureChecker
{
    public SignatureInfo? Check(string path)
    {
        try
        {
            var result = Verify(path);
            string? signer = null;
            try
            {
#pragma warning disable SYSLIB0057
                using var cert = new X509Certificate2(X509Certificate.CreateFromSignedFile(path));
#pragma warning restore SYSLIB0057
                signer = cert.GetNameInfo(X509NameType.SimpleName, false);
            }
            catch { }
            // 0x800B0100 TRUST_E_NOSIGNATURE
            if (result == unchecked((int)0x800B0100)) return new SignatureInfo(false, false, null);
            return new SignatureInfo(true, result == 0, signer);
        }
        catch { return null; }
    }

    static int Verify(string path)
    {
        var file = new WINTRUST_FILE_INFO { cbStruct = (uint)Marshal.SizeOf<WINTRUST_FILE_INFO>(), pcwszFilePath = path };
        var filePtr = Marshal.AllocHGlobal(Marshal.SizeOf<WINTRUST_FILE_INFO>());
        try
        {
            Marshal.StructureToPtr(file, filePtr, false);
            var data = new WINTRUST_DATA
            {
                cbStruct = (uint)Marshal.SizeOf<WINTRUST_DATA>(),
                dwUIChoice = 2, // WTD_UI_NONE
                fdwRevocationChecks = 0,
                dwUnionChoice = 1, // WTD_CHOICE_FILE
                pFile = filePtr,
                dwStateAction = 1, // VERIFY
                dwProvFlags = 0x1000 | 0x80, // CACHE_ONLY_URL_RETRIEVAL | REVOCATION_CHECK_NONE
            };
            var action = new Guid("00AAC56B-CD44-11d0-8CC2-00C04FC295EE");
            int r = WinVerifyTrust(new IntPtr(-1), ref action, ref data);
            data.dwStateAction = 2; // CLOSE
            WinVerifyTrust(new IntPtr(-1), ref action, ref data);
            return r;
        }
        finally { Marshal.FreeHGlobal(filePtr); }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct WINTRUST_FILE_INFO
    {
        public uint cbStruct;
        [MarshalAs(UnmanagedType.LPWStr)] public string pcwszFilePath;
        public IntPtr hFile;
        public IntPtr pgKnownSubject;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct WINTRUST_DATA
    {
        public uint cbStruct;
        public IntPtr pPolicyCallbackData;
        public IntPtr pSIPClientData;
        public uint dwUIChoice;
        public uint fdwRevocationChecks;
        public uint dwUnionChoice;
        public IntPtr pFile;
        public uint dwStateAction;
        public IntPtr hWVTStateData;
        public IntPtr pwszURLReference;
        public uint dwProvFlags;
        public uint dwUIContext;
        public IntPtr pSignatureSettings;
    }

    [DllImport("wintrust.dll", CharSet = CharSet.Unicode)]
    static extern int WinVerifyTrust(IntPtr hwnd, ref Guid pgActionID, ref WINTRUST_DATA pWVTData);
}
