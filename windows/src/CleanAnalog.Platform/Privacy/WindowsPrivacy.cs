using System.Diagnostics;
using CleanAnalog.Core.Privacy;
using CleanAnalog.Core.Services;
using Microsoft.Data.Sqlite;
using Microsoft.Win32;

namespace CleanAnalog.Platform.Privacy;

/// <summary>Counts rows on a temporary copy of the database, so the browser's own file is never opened.</summary>
public sealed class SqliteCopyReader : IBrowserDbReader
{
    public long? Count(string dbPath, string sql)
    {
        var dir = Path.Combine(Path.GetTempPath(), "CleanAnalog-db-" + Guid.NewGuid().ToString("N")[..8]);
        Directory.CreateDirectory(dir);
        try
        {
            var copy = Path.Combine(dir, "db");
            CopyShared(dbPath, copy);
            foreach (var suffix in new[] { "-wal", "-journal" })
                if (File.Exists(dbPath + suffix)) CopyShared(dbPath + suffix, copy + suffix);
            using var c = new SqliteConnection($"Data Source={copy};Mode=ReadOnly;Pooling=False");
            c.Open();
            using var cmd = c.CreateCommand();
            cmd.CommandText = sql;
            return Convert.ToInt64(cmd.ExecuteScalar());
        }
        catch { return null; }
        finally { try { Directory.Delete(dir, true); } catch { } }
    }

    static void CopyShared(string from, string to)
    {
        using var src = new FileStream(from, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        using var dst = new FileStream(to, FileMode.CreateNew, FileAccess.Write);
        src.CopyTo(dst);
    }
}

/// <summary>Edits a closed browser's database in one transaction. Missing tables are skipped; any other error rolls back.</summary>
public sealed class SqliteBrowserEditor : IBrowserDbEditor
{
    public string? Execute(string dbPath, IReadOnlyList<string> statements)
    {
        try
        {
            using var c = new SqliteConnection($"Data Source={dbPath};Mode=ReadWrite;Pooling=False;Default Timeout=2");
            c.Open();
            using var tx = c.BeginTransaction();
            foreach (var s in statements)
            {
                using var cmd = c.CreateCommand();
                cmd.Transaction = tx;
                cmd.CommandText = s;
                try { cmd.ExecuteNonQuery(); }
                catch (SqliteException ex) when (ex.Message.Contains("no such table", StringComparison.OrdinalIgnoreCase) ||
                                                  ex.Message.Contains("no such column", StringComparison.OrdinalIgnoreCase)) { }
            }
            tx.Commit();
            return null;
        }
        catch (SqliteException ex) when (ex.SqliteErrorCode is 5 or 6)
        {
            return "The browser still has its files open. Quit it and try again. Nothing changed.";
        }
        catch (Exception ex) { return ex.Message + " Nothing changed."; }
    }
}

/// <summary>Explorer MRU lists under HKCU. Clearing exports the key with reg.exe first, then removes its values and subkeys.</summary>
public sealed class RegistryRecentLists : IRecentRegistry
{
    public int? Count(string subKey)
    {
        using var k = Registry.CurrentUser.OpenSubKey(subKey);
        if (k == null) return null;
        var values = k.GetValueNames().Count(v => v.Length > 0 && !v.StartsWith("MRUList", StringComparison.OrdinalIgnoreCase));
        int sub = 0;
        foreach (var s in k.GetSubKeyNames())
        {
            using var sk = k.OpenSubKey(s);
            sub += sk?.GetValueNames().Count(v => !v.StartsWith("MRUList", StringComparison.OrdinalIgnoreCase)) ?? 0;
        }
        // RecentDocs keeps the same entries per extension in subkeys; count the top level when it has entries.
        return values > 0 ? values : sub;
    }

    public string? Clear(string subKey, string backupFile)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(backupFile)!);
        var reg = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "reg.exe");
        var psi = new ProcessStartInfo(reg) { UseShellExecute = false, CreateNoWindow = true };
        foreach (var a in new[] { "export", "HKCU\\" + subKey, backupFile, "/y" }) psi.ArgumentList.Add(a);
        using (var p = Process.Start(psi))
        {
            if (p == null || !p.WaitForExit(15000) || p.ExitCode != 0 || !File.Exists(backupFile))
                return "Could not save a backup of the list first, so nothing changed.";
        }
        try
        {
            using var k = Registry.CurrentUser.OpenSubKey(subKey, writable: true);
            if (k == null) return null;
            foreach (var v in k.GetValueNames()) if (v.Length > 0) k.DeleteValue(v, false);
            foreach (var s in k.GetSubKeyNames()) k.DeleteSubKeyTree(s, false);
            return null;
        }
        catch (Exception ex) { return ex.Message; }
    }
}

/// <summary>Windows clipboard history (Win+V) through WinRT.</summary>
public sealed class WindowsClipboardHistory : IClipboardHistory
{
    public bool IsHistoryEnabled
    {
        get { try { return Windows.ApplicationModel.DataTransfer.Clipboard.IsHistoryEnabled(); } catch { return false; } }
    }

    public int? Count()
    {
        try
        {
            if (!IsHistoryEnabled) return null;
            var r = Windows.ApplicationModel.DataTransfer.Clipboard.GetHistoryItemsAsync().AsTask().GetAwaiter().GetResult();
            return r.Status == Windows.ApplicationModel.DataTransfer.ClipboardHistoryItemsResultStatus.Success ? r.Items.Count : null;
        }
        catch { return null; }
    }

    public string? Clear()
    {
        try
        {
            Windows.ApplicationModel.DataTransfer.Clipboard.ClearHistory();
            Windows.ApplicationModel.DataTransfer.Clipboard.Clear();
            return null;
        }
        catch (Exception ex) { return ex.Message; }
    }
}

/// <summary>Saved Wi-Fi networks via netsh (output forced to UTF-8 so non-English names survive).</summary>
public sealed class NetshWifi(ICommandRunner runner)
{
    static string Cmd => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "cmd.exe");

    async Task<string?> Netsh(string args, CancellationToken ct)
    {
        var r = await runner.RunAsync(Cmd, ["/d", "/c", "chcp 65001 >nul & netsh " + args], TimeSpan.FromSeconds(20), ct);
        return r.Ok ? r.StdOut : null;
    }

    /// <summary>Null when the WLAN service is not running (no Wi-Fi adapter).</summary>
    public async Task<IReadOnlyList<WifiProfile>?> ListAsync(CancellationToken ct = default)
    {
        var profiles = await Netsh("wlan show profiles", ct);
        if (profiles == null) return null;
        var connected = await Netsh("wlan show interfaces", ct) ?? "";
        return WifiParser.Merge(WifiParser.ParseProfiles(profiles), WifiParser.ParseConnected(connected));
    }
}
