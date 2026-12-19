using System.ComponentModel;
using System.Runtime.InteropServices;
using CleanAnalog.Core.Email;

namespace CleanAnalog.Platform.Email;

/// <summary>DPAPI (CryptProtectData) for the current user: only this Windows account on this PC can decrypt.</summary>
public sealed class DpapiProtector : ISecretProtector
{
    static readonly byte[] Entropy = "CleanAnalog.Gmail.v1"u8.ToArray();

    public byte[] Protect(byte[] plain) => Run(plain, protect: true);
    public byte[] Unprotect(byte[] protectedData) => Run(protectedData, protect: false);

    static unsafe byte[] Run(byte[] input, bool protect)
    {
        fixed (byte* pIn = input)
        fixed (byte* pEnt = Entropy)
        {
            var inBlob = new DATA_BLOB { cbData = input.Length, pbData = (IntPtr)pIn };
            var entBlob = new DATA_BLOB { cbData = Entropy.Length, pbData = (IntPtr)pEnt };
            var outBlob = new DATA_BLOB();
            bool ok = protect
                ? CryptProtectData(ref inBlob, "CleanAnalog", ref entBlob, IntPtr.Zero, IntPtr.Zero, CRYPTPROTECT_UI_FORBIDDEN, ref outBlob)
                : CryptUnprotectData(ref inBlob, IntPtr.Zero, ref entBlob, IntPtr.Zero, IntPtr.Zero, CRYPTPROTECT_UI_FORBIDDEN, ref outBlob);
            if (!ok) throw new Win32Exception(Marshal.GetLastWin32Error());
            try
            {
                var result = new byte[outBlob.cbData];
                Marshal.Copy(outBlob.pbData, result, 0, outBlob.cbData);
                return result;
            }
            finally { LocalFree(outBlob.pbData); }
        }
    }

    const int CRYPTPROTECT_UI_FORBIDDEN = 0x1;

    [StructLayout(LayoutKind.Sequential)]
    struct DATA_BLOB { public int cbData; public IntPtr pbData; }

    [DllImport("crypt32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool CryptProtectData(ref DATA_BLOB pDataIn, string? szDataDescr, ref DATA_BLOB pOptionalEntropy,
        IntPtr pvReserved, IntPtr pPromptStruct, int dwFlags, ref DATA_BLOB pDataOut);

    [DllImport("crypt32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool CryptUnprotectData(ref DATA_BLOB pDataIn, IntPtr ppszDataDescr, ref DATA_BLOB pOptionalEntropy,
        IntPtr pvReserved, IntPtr pPromptStruct, int dwFlags, ref DATA_BLOB pDataOut);

    [DllImport("kernel32.dll")]
    static extern IntPtr LocalFree(IntPtr hMem);
}
