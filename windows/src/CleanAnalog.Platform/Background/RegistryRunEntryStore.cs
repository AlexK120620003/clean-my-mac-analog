using System.Diagnostics;
using CleanAnalog.Core.Background;
using Microsoft.Win32;

namespace CleanAnalog.Platform.Background;

/// <summary>HKCU\Software\Microsoft\Windows\CurrentVersion\Run. Written only when the user turns on launch at sign-in.</summary>
public sealed class RegistryRunEntryStore : IRunEntryStore
{
    public string? Read(string name)
    {
        using var key = Registry.CurrentUser.OpenSubKey(BackgroundCommands.RunKeyPath, writable: false);
        return key?.GetValue(name) as string;
    }

    public void Write(string name, string value)
    {
        using var key = Registry.CurrentUser.CreateSubKey(BackgroundCommands.RunKeyPath, writable: true);
        key.SetValue(name, value, RegistryValueKind.String);
    }

    public void Remove(string name)
    {
        using var key = Registry.CurrentUser.OpenSubKey(BackgroundCommands.RunKeyPath, writable: true);
        key?.DeleteValue(name, throwOnMissingValue: false);
    }
}

public static class DetachedProcess
{
    /// <summary>Starts a program without waiting for it (Explorer after a restart).</summary>
    public static bool Start(string fileName, IReadOnlyList<string> args)
    {
        try
        {
            var psi = new ProcessStartInfo(fileName) { UseShellExecute = false };
            foreach (var a in args) psi.ArgumentList.Add(a);
            using var p = Process.Start(psi);
            return true;
        }
        catch { return false; }
    }
}
