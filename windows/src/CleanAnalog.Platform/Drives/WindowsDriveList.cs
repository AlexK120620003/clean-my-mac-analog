using CleanAnalog.Core.Drives;

namespace CleanAnalog.Platform.Drives;

/// <summary>
/// Drives of this PC from <see cref="DriveInfo"/>. Only fixed and removable drives are asked for
/// their size: a disconnected network drive can stall for seconds, so network and CD drives are
/// skipped without touching them. Read-only.
/// </summary>
public sealed class WindowsDriveList : IDriveList
{
    readonly string _systemRoot;

    public WindowsDriveList()
    {
        _systemRoot = Path.GetPathRoot(Environment.GetFolderPath(Environment.SpecialFolder.Windows)) ?? "C:\\";
    }

    public IReadOnlyList<DriveEntry> List()
    {
        var outp = new List<DriveEntry>();
        DriveInfo[] drives;
        try { drives = DriveInfo.GetDrives(); } catch { return outp; }
        foreach (var d in drives)
        {
            try
            {
                var kind = d.DriveType switch
                {
                    DriveType.Fixed => DriveKind.Fixed,
                    DriveType.Removable => DriveKind.Removable,
                    _ => DriveKind.Other,
                };
                if (kind == DriveKind.Other || !d.IsReady) continue;
                var root = d.RootDirectory.FullName;
                outp.Add(new DriveEntry
                {
                    Name = root.TrimEnd('\\'),
                    Root = root,
                    Label = d.VolumeLabel ?? "",
                    FileSystem = d.DriveFormat ?? "",
                    Total = d.TotalSize,
                    Free = d.AvailableFreeSpace,
                    Kind = kind,
                    IsSystem = string.Equals(root, _systemRoot, StringComparison.OrdinalIgnoreCase),
                });
            }
            catch { /* not ready, locked by BitLocker, gone */ }
        }
        return outp;
    }
}
