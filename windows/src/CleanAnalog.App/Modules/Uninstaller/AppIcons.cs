using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using CleanAnalog.Core.Apps;

namespace CleanAnalog.App.Modules.Uninstaller;

/// <summary>Program icons from DisplayIcon or the main executable. Read-only; null when there is none.</summary>
public static class AppIcons
{
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern uint ExtractIconEx(string file, int index, IntPtr[]? large, IntPtr[]? small, uint count);

    [DllImport("user32.dll")]
    static extern bool DestroyIcon(IntPtr handle);

    static readonly string[] Extensions = [".exe", ".ico", ".dll"];

    public static ImageSource? Load(string? displayIcon, string? mainExe)
    {
        foreach (var (path, index) in Candidates(displayIcon, mainExe))
        {
            if (!Extensions.Contains(Path.GetExtension(path), StringComparer.OrdinalIgnoreCase)) continue;
            if (FileProbe.Exists(path) != true) continue;
            var img = Extract(path, index);
            if (img != null) return img;
        }
        return null;
    }

    static IEnumerable<(string Path, int Index)> Candidates(string? displayIcon, string? mainExe)
    {
        if (!string.IsNullOrWhiteSpace(displayIcon))
        {
            var icon = CommandLine.SplitIcon(displayIcon);
            if (!string.IsNullOrWhiteSpace(icon.Path)) yield return (Environment.ExpandEnvironmentVariables(icon.Path), icon.Index);
        }
        if (mainExe != null) yield return (mainExe, 0);
    }

    static ImageSource? Extract(string path, int index)
    {
        var large = new IntPtr[1];
        try
        {
            if (ExtractIconEx(path, index, large, null, 1) == 0 || large[0] == IntPtr.Zero) return null;
            var src = Imaging.CreateBitmapSourceFromHIcon(large[0], Int32Rect.Empty, BitmapSizeOptions.FromEmptyOptions());
            src.Freeze();
            return src;
        }
        catch { return null; }
        finally
        {
            if (large[0] != IntPtr.Zero) DestroyIcon(large[0]);
        }
    }
}
