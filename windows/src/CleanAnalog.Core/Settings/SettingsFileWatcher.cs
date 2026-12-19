namespace CleanAnalog.Core.Settings;

/// <summary>
/// Calls back (on a thread-pool thread) shortly after settings.json changes on disk, so a process can
/// pick up what another CleanAnalog process saved. Bursts of events (temp file + move) are debounced
/// into one call. The callback should use <see cref="SettingsStore.Reload"/>, which ignores this
/// process's own writes.
/// </summary>
public sealed class SettingsFileWatcher : IDisposable
{
    readonly FileSystemWatcher? _watcher;
    readonly Timer _timer;
    readonly Action _changed;
    readonly int _debounceMs;
    bool _disposed;

    public SettingsFileWatcher(string filePath, Action changed, int debounceMs = 250)
    {
        _changed = changed;
        _debounceMs = debounceMs;
        _timer = new Timer(_ => Fire(), null, Timeout.Infinite, Timeout.Infinite);
        var dir = Path.GetDirectoryName(filePath)!;
        try
        {
            Directory.CreateDirectory(dir);
            _watcher = new FileSystemWatcher(dir, Path.GetFileName(filePath))
            {
                NotifyFilter = NotifyFilters.LastWrite | NotifyFilters.FileName | NotifyFilters.Size | NotifyFilters.CreationTime,
                IncludeSubdirectories = false,
            };
            _watcher.Changed += (_, _) => Poke();
            _watcher.Created += (_, _) => Poke();
            _watcher.Renamed += (_, _) => Poke();
            _watcher.Error += (_, _) => Poke();
            _watcher.EnableRaisingEvents = true;
        }
        catch { _watcher = null; /* no watching (network profile, access denied): settings still work */ }
    }

    public bool IsWatching => _watcher != null;

    void Poke()
    {
        if (_disposed) return;
        try { _timer.Change(_debounceMs, Timeout.Infinite); } catch (ObjectDisposedException) { }
    }

    void Fire()
    {
        if (_disposed) return;
        try { _changed(); } catch { /* a bad reload must not take the process down */ }
    }

    public void Dispose()
    {
        _disposed = true;
        _watcher?.Dispose();
        _timer.Dispose();
    }
}
