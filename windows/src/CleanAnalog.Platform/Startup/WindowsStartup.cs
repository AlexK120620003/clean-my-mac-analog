using System.Diagnostics;
using System.Management;
using System.Runtime.InteropServices;
using System.Security.Cryptography.X509Certificates;
using CleanAnalog.Core.Startup;

namespace CleanAnalog.Platform.Startup;

/// <summary>Automatic services from WMI (Win32_Service). Read-only.</summary>
public sealed class WmiServiceSource : IServiceSource
{
    public IReadOnlyList<ServiceInfo> AutoStart()
    {
        var list = new List<ServiceInfo>();
        using var searcher = new ManagementObjectSearcher("SELECT * FROM Win32_Service WHERE StartMode = 'Auto'");
        foreach (ManagementObject o in searcher.Get())
        {
            using (o)
            {
                bool delayed = false;
                try { delayed = o["DelayedAutoStart"] is bool b && b; } catch { }
                list.Add(new ServiceInfo(
                    o["Name"] as string ?? "",
                    o["DisplayName"] as string ?? "",
                    o["StartMode"] as string ?? "Auto",
                    delayed,
                    o["State"] as string,
                    o["PathName"] as string,
                    o["Description"] as string));
            }
        }
        return list;
    }
}

/// <summary>Authenticode check with WinVerifyTrust (no revocation lookups, no UI) and the signer's name.</summary>
public sealed class WindowsSignatureChecker : ISignatureChecker
{
    public SignatureInfo Check(string path)
    {
        if (!File.Exists(path)) return SignatureInfo.Unknown;
        var result = Verify(path);
        string? publisher = null;
        try
        {
#pragma warning disable SYSLIB0057
            using var cert = new X509Certificate2(X509Certificate.CreateFromSignedFile(path));
#pragma warning restore SYSLIB0057
            publisher = cert.GetNameInfo(X509NameType.SimpleName, false);
        }
        catch { }
        if (publisher == null)
        {
            // Catalog-signed Windows files have no embedded signature; the version info still names the company.
            try { publisher = FileVersionInfo.GetVersionInfo(path).CompanyName; } catch { }
            if (string.IsNullOrWhiteSpace(publisher)) publisher = null;
        }
        bool microsoft = publisher?.Contains("Microsoft", StringComparison.OrdinalIgnoreCase) == true;
        return result switch
        {
            0 => new SignatureInfo(microsoft ? SignatureStatus.Microsoft : SignatureStatus.Signed, publisher),
            TRUST_E_NOSIGNATURE or TRUST_E_SUBJECT_FORM_UNKNOWN or TRUST_E_PROVIDER_UNKNOWN =>
                new SignatureInfo(SignatureStatus.Unsigned, publisher),
            TRUST_E_BAD_DIGEST or TRUST_E_CERT_SIGNATURE or CERT_E_REVOKED or TRUST_E_EXPLICIT_DISTRUST =>
                new SignatureInfo(SignatureStatus.Invalid, publisher),
            // Expired or untrusted root: signed, but not valid now.
            _ => new SignatureInfo(SignatureStatus.Invalid, publisher),
        };
    }

    const int TRUST_E_NOSIGNATURE = unchecked((int)0x800B0100);
    const int TRUST_E_SUBJECT_FORM_UNKNOWN = unchecked((int)0x800B0003);
    const int TRUST_E_PROVIDER_UNKNOWN = unchecked((int)0x800B0001);
    const int TRUST_E_BAD_DIGEST = unchecked((int)0x80096010);
    const int TRUST_E_CERT_SIGNATURE = unchecked((int)0x80096004);
    const int CERT_E_REVOKED = unchecked((int)0x800B010C);
    const int TRUST_E_EXPLICIT_DISTRUST = unchecked((int)0x800B0111);

    static readonly Guid GenericVerifyV2 = new("00AAC56B-CD44-11d0-8CC2-00C04FC295EE");

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct WINTRUST_FILE_INFO
    {
        public uint cbStruct;
        public string pcwszFilePath;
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

    [DllImport("wintrust.dll", ExactSpelling = true, SetLastError = false, CharSet = CharSet.Unicode)]
    static extern int WinVerifyTrust(IntPtr hwnd, [MarshalAs(UnmanagedType.LPStruct)] Guid pgActionID, ref WINTRUST_DATA pWVTData);

    static int Verify(string path)
    {
        var file = new WINTRUST_FILE_INFO { cbStruct = (uint)Marshal.SizeOf<WINTRUST_FILE_INFO>(), pcwszFilePath = path };
        var pFile = Marshal.AllocHGlobal(Marshal.SizeOf<WINTRUST_FILE_INFO>());
        try
        {
            Marshal.StructureToPtr(file, pFile, false);
            var data = new WINTRUST_DATA
            {
                cbStruct = (uint)Marshal.SizeOf<WINTRUST_DATA>(),
                dwUIChoice = 2,            // WTD_UI_NONE
                fdwRevocationChecks = 0,   // WTD_REVOKE_NONE
                dwUnionChoice = 1,         // WTD_CHOICE_FILE
                pFile = pFile,
                dwStateAction = 1,         // WTD_STATEACTION_VERIFY
                dwProvFlags = 0x1000 | 0x40, // WTD_CACHE_ONLY_URL_RETRIEVAL | WTD_REVOCATION_CHECK_NONE
            };
            int r = WinVerifyTrust(IntPtr.Zero, GenericVerifyV2, ref data);
            data.dwStateAction = 2; // WTD_STATEACTION_CLOSE
            WinVerifyTrust(IntPtr.Zero, GenericVerifyV2, ref data);
            return r;
        }
        finally
        {
            Marshal.DestroyStructure<WINTRUST_FILE_INFO>(pFile);
            Marshal.FreeHGlobal(pFile);
        }
    }
}
